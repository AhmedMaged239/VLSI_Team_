#!/usr/bin/env node
// check_sim.js -- runs the simulator of the built viewer page in Node and checks it against the kit flow
//
// usage (from the repository root):
//   node viewer/check_sim.js [page.html] [--ref DIR] [--design main|overlapped] [--js] [--lanes] [test ...]
//     page.html  default viewer/conv_accel_viewer.html
//     test       test paths without .in (default: tests/public/p1 .. p6)
//     --ref DIR  Icarus results to compare the cycle counts with: DIR/<main|ovl>_<test name>.out,
//                written by  vvp -n sim.vvp +test=<test> +out=DIR/main_<name>.out
//     --js       use the JavaScript engine instead of WebAssembly (what a browser without WebAssembly runs)
//     --lanes    also check the many-chips engine of the image lab: every K, random jobs, the pixels against
//                the gold model and the accept / done cycles against the one-chip simulation
// For each design and test: every output word against <test>.exp (the gold model), and the cycles of
// every job (done - accept) against the Icarus .out file when --ref is given.
"use strict";
const fs = require("fs"), path = require("path"), vm = require("vm");

const args = process.argv.slice(2);
let page = "viewer/conv_accel_viewer.html", ref = null, only = null, useJs = false, lanes = false;
const tests = [];
for (let i = 0; i < args.length; i++) {
  if (args[i] === "--ref") ref = args[++i];
  else if (args[i] === "--design") only = args[++i];
  else if (args[i] === "--js") useJs = true;
  else if (args[i] === "--lanes") lanes = true;
  else if (args[i].endsWith(".html")) page = args[i];
  else tests.push(args[i].replace(/\.in$/, ""));
}
if (!tests.length) for (let p = 1; p <= 6; p++) tests.push(`tests/public/p${p}`);

const html = fs.readFileSync(page, "utf8");
const block = id => {
  const m = html.match(new RegExp(`<script id="${id}"(?: type="text/plain")?>([\\s\\S]*?)</script>`));
  if (!m) throw new Error(`no ${id} in ${page}`);
  return m[1].replace(/<\\\/script/g, "</script");
};

function load(design) {
  const ctx = { module: { exports: {} }, console, Date, Math, WebAssembly };
  vm.createContext(ctx);
  vm.runInContext(`const NET = ${block("net-" + design)};\n${block("gate-engine")}`, ctx, { filename: "gate_engine" });
  const G = ctx.module.exports, net = vm.runInContext("NET", ctx);
  vm.runInContext(block("sim-core"), ctx, { filename: "sim_core" });
  const make = wide => useJs ? vm.runInContext(G.jsSource(net, wide), ctx, { filename: "netlist" })(net) : G.wasmEngine(net, wide);
  return { ...ctx.module.exports, net, make };
}

function readExp(file) {
  if (!fs.existsSync(file)) return null;
  const out = [];
  let cur = null;
  for (const line of fs.readFileSync(file, "utf8").split(/\r?\n/)) {
    const t = line.trim();
    if (!t || t.startsWith("#")) continue;
    const m = t.match(/^job\s+(\d+)/);
    if (m) { cur = []; out.push(cur); continue; }
    if (/^[0-9a-fA-F]+$/.test(t) && cur) cur.push(parseInt(t, 16));
  }
  return out;
}
function readOut(file) {
  if (!fs.existsSync(file)) return null;
  return fs.readFileSync(file, "utf8").split(/\r?\n/).filter(l => /^job \d+ cycles/.test(l))
    .map(l => +l.match(/cycles (-?\d+)/)[1]);
}

let fails = 0;
for (const design of ["main", "overlapped"]) {
  if (only && only !== design) continue;
  const S = load(design), D = S.make(false);
  console.log(`== ${design}: ${S.net.INFO.gates} gates, ${S.net.INFO.ffs} flip-flops (${D.kind})`);
  for (const t of tests) {
    const name = path.basename(t);
    const { tb, jobs } = S.parseTest(fs.readFileSync(t + ".in", "utf8"));
    const r = S.runBatch(D, { jobs, tb, maxTrace: 1 });
    const exp = readExp(t + ".exp");
    let ok = r.pass && r.errors.length === 0;
    const notes = [];
    if (exp) r.jobs.forEach((j, i) => {
      const e = exp[i] || [];
      if (e.length !== j.words.length || e.some((v, k) => v !== j.words[k])) { ok = false; notes.push(`job ${i}: words differ from .exp`); }
    });
    const cyc = r.jobs.map(j => j.cycles);
    let refTxt = "";
    if (ref) {
      const rc = readOut(path.join(ref, `${design === "main" ? "main" : "ovl"}_${name}.out`));
      if (rc) {
        const same = rc.length === cyc.length && rc.every((v, i) => v === cyc[i]);
        refTxt = same ? "  = Icarus" : `  Icarus: ${rc.join(" ")}  <-- DIFFERENT`;
        if (!same) ok = false;
      } else refTxt = "  (no Icarus result)";
    }
    if (!ok) fails++;
    console.log(`${ok ? "PASS" : "FAIL"} ${name.padEnd(6)} jobs ${r.jobs.length}  cycles ${cyc.join(" ")}  batch ${r.batch}` +
      `${refTxt}  (${(r.simMs / 1000).toFixed(1)} s, ${r.cycles} cycles simulated)` +
      (r.errors.length ? `\n     ${r.errors.join("\n     ")}` : "") + (notes.length ? `\n     ${notes.join("\n     ")}` : ""));
  }
  if (lanes) {
    const L = S.make(true);
    console.log(`-- many chips (${L.kind})`);
    const rnd = n => Math.floor(Math.random() * n), tb = { stallIn: [0, 1], stallOut: [0, 1], startDelay: 0, seedIn: 1, seedOut: 2 };
    for (let K = 2; K <= 16; K++) {
      const N = K % 3 ? 64 : 41, S0 = Math.round(Math.log2(K * K * 128));
      const job = () => ({ M: 1 + rnd(255), S: S0 + rnd(8), kernel: Array.from({ length: K * K }, () => rnd(256)), image: Array.from({ length: N * N }, () => rnd(256)) });
      const rounds = [0, 1, 2].map(() => Array.from({ length: L.LANES }, job));
      const t0 = Date.now(), r = S.runLanes(L, { N, K, rounds }), ms = Date.now() - t0;
      const one = S.runBatch(D, { jobs: rounds.map(x => ({ N, K, ...x[0] })), tb, maxTrace: 1 });
      const ok = r.bad === 0 && one.pass && one.jobs.every((j, i) => j.done === r.done[i] && j.accept === r.accept[i]);
      if (!ok) fails++;
      console.log(`${ok ? "PASS" : "FAIL"} N=${N} K=${K}: ${3 * L.LANES} jobs, ${r.bad} wrong pixels, done at ${r.done.join(" ")}, one chip ${one.jobs.map(j => j.done).join(" ")}  (${(ms / 1000).toFixed(2)} s)`);
    }
  }
}
console.log(fails ? `${fails} FAILED` : "all passed");
process.exit(fails ? 1 : 0);
