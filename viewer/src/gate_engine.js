// =====================================================================================================
// gate_engine.js -- turns a gate netlist into executable code (in the page, in a Web Worker or in Node)
// -----------------------------------------------------------------------------------------------------
// The netlist object NET is written by viewer/build_viewer.py:
//   NNET       number of nets (net 0 = constant 0, net 1 = constant 1)
//   GATES      flat list [op, y, a, b, s, ...] in topological order (op = index into OPS)
//   FFS        list of [D, Q, G, E, Ep, R, Rp, Rv, sync]; -1 = not there; G = clock-gate enable
//   PORT, SRAM, PROBE, INFO   net numbers of the ports, macros and recorded signals
// Two shapes of the same netlist:
//   byte  one simulated chip, one byte (0/1) per net: used for the cycle viewer (sim_core.js runBatch)
//   wide  many chips side by side, one BIT per chip in every net: 128 chips with WebAssembly SIMD,
//         32 chips in plain JavaScript.  Used by the image lab (sim_core.js runLanes): every gate is
//         evaluated for all chips with one instruction.
// WebAssembly is generated here, byte by byte, from GATES and FFS; jsSource() writes the same functions
// as JavaScript text for browsers without WebAssembly SIMD.
// Every engine has: s (typed array over the nets), W (array elements per net), LANES, comb(), edge(), areset()
// =====================================================================================================
"use strict";
const OPS = ["AND", "NAND", "OR", "NOR", "XOR", "XNOR", "ANDNOT", "ORNOT", "NOT", "BUF", "MUX"];
const AND = 0, NAND = 1, OR = 2, NOR = 3, XOR = 4, XNOR = 5, ANDNOT = 6, ORNOT = 7, NOT = 8, BUF = 9, MUX = 10;
const CHUNK = 600;                                          // gates per function (keeps the compilers fast)

// ---------------------------------------------------------------- WebAssembly
const leb = (o, v) => { do { let b = v & 127; v >>>= 7; if (v) b |= 128; o.push(b); } while (v); };
const sleb = (o, v) => { for (;;) { const b = v & 127; v >>= 7; if ((v === 0 && !(b & 64)) || (v === -1 && (b & 64))) { o.push(b); return; } o.push(b | 128); } };
const section = (o, id, body) => { o.push(id); leb(o, body.length); for (const x of body) o.push(x); };

function wasmBytes(net, wide) {
  const { NNET, GATES, FFS } = net, NG = GATES.length / 5, sh = wide ? 4 : 0, tBase = NNET << sh;
  // nets that must be in memory: everything read outside the function that computes it
  const where = new Int32Array(NNET).fill(-1), keep = new Uint8Array(NNET);
  for (let i = 0; i < NG; i++) where[GATES[i * 5 + 1]] = (i / CHUNK) | 0;
  for (let i = 0; i < NG; i++) for (let j = 2; j < 5; j++) { const n = GATES[i * 5 + j]; if (n >= 0 && where[n] !== ((i / CHUNK) | 0)) keep[n] = 1; }
  for (const f of FFS) for (const n of [f[0], f[1], f[2], f[3], f[5]]) if (n >= 0) keep[n] = 1;
  const mark = v => { if (Array.isArray(v)) v.forEach(mark); else if (typeof v === "number" && v >= 0) keep[v] = 1; };
  Object.values(net.PORT).forEach(mark);
  net.SRAM.forEach(m => { for (const k in m) if (k !== "words") mark(m[k]); });
  net.PROBE.forEach(p => mark(p.bits));

  const load = (o, off) => { o.push(0x41, 0); if (wide) o.push(0xfd, 0, 4); else o.push(0x2d, 0); leb(o, off); };
  const storeOp = (o, off) => { if (wide) o.push(0xfd, 0x0b, 4); else o.push(0x3a, 0); leb(o, off); };
  const and = o => wide ? o.push(0xfd, 0x4e) : o.push(0x71), or = o => wide ? o.push(0xfd, 0x50) : o.push(0x72);
  const xor = o => wide ? o.push(0xfd, 0x51) : o.push(0x73), not = o => wide ? o.push(0xfd, 0x4d) : o.push(0x41, 1, 0x73);
  const cst = (o, v) => { if (wide) { o.push(0xfd, 0x0c); for (let i = 0; i < 16; i++) o.push(v ? 255 : 0); } else o.push(0x41, v ? 1 : 0); };
  const pick = o => wide ? o.push(0xfd, 0x52) : o.push(0x1b);         // [if1, if0, cond] -> cond ? if1 : if0
  const vt = wide ? 0x7b : 0x7f, bodies = [];
  const fn = (nloc, code) => { const b = nloc ? [1] : [0]; if (nloc) { leb(b, nloc); b.push(vt); } const out = []; leb(out, b.length + code.length + 1); return out.concat(b, code, [0x0b]); };

  const nComb = Math.ceil(NG / CHUNK);
  for (let c = 0; c < nComb; c++) {
    const o = [], loc = new Map();
    const get = n => { const l = loc.get(n); if (l !== undefined) { o.push(0x20); leb(o, l); } else load(o, n << sh); };
    for (let i = c * CHUNK; i < Math.min(NG, (c + 1) * CHUNK); i++) {
      const op = GATES[i * 5], y = GATES[i * 5 + 1], a = GATES[i * 5 + 2], b = GATES[i * 5 + 3], s = GATES[i * 5 + 4], kp = keep[y];
      if (kp) o.push(0x41, 0);
      if (op === MUX) { get(b); get(a); get(s); pick(o); }
      else {
        get(a);
        if (op === NOT) not(o);
        else if (op !== BUF) {
          get(b);
          if (op === ANDNOT || op === ORNOT) not(o);
          if (op === AND || op === NAND || op === ANDNOT) and(o); else if (op === XOR || op === XNOR) xor(o); else or(o);
          if (op === NAND || op === NOR || op === XNOR) not(o);
        }
      }
      const l = loc.size; loc.set(y, l);
      o.push(kp ? 0x22 : 0x21); leb(o, l);
      if (kp) storeOp(o, y << sh);
    }
    bodies.push(fn(loc.size, o));
  }
  // flip-flops: next values into the t area, then commit (two passes, like the hardware)
  const nF = Math.ceil(FFS.length / CHUNK);
  const cond = (o, n, pol) => { load(o, n << sh); if (!pol) not(o); };
  for (let c = 0; c < nF; c++) {
    const o = [];
    for (let i = c * CHUNK; i < Math.min(FFS.length, (c + 1) * CHUNK); i++) {
      const [D, Q, G, E, Ep, R, Rp, Rv, sync] = FFS[i];
      o.push(0x41, 0);
      // innermost first: value, then enable, sync reset, clock gate, async reset
      const wrap = [];
      if (R >= 0 && !sync) wrap.push("ar");
      if (G >= 0) wrap.push("g");
      if (R >= 0 && sync) wrap.push("sr");
      if (E >= 0) wrap.push("e");
      const rec = k => {
        if (k === wrap.length) { load(o, D << sh); return; }
        const w = wrap[k];
        if (w === "ar" || w === "sr") { cst(o, Rv); rec(k + 1); cond(o, R, Rp); pick(o); }
        else { rec(k + 1); load(o, Q << sh); if (w === "g") cond(o, G, 1); else cond(o, E, Ep); pick(o); }
      };
      rec(0);
      storeOp(o, tBase + (i << sh));
    }
    bodies.push(fn(0, o));
  }
  for (let c = 0; c < nF; c++) {
    const o = [];
    for (let i = c * CHUNK; i < Math.min(FFS.length, (c + 1) * CHUNK); i++) { o.push(0x41, 0); load(o, tBase + (i << sh)); storeOp(o, FFS[i][1] << sh); }
    bodies.push(fn(0, o));
  }
  { const o = [];
    for (const [, Q, , , , R, Rp, Rv, sync] of FFS) if (R >= 0 && !sync) { o.push(0x41, 0); cst(o, Rv); load(o, Q << sh); cond(o, R, Rp); pick(o); storeOp(o, Q << sh); }
    bodies.push(fn(0, o)); }
  const call = (from, n) => { const o = []; for (let i = 0; i < n; i++) { o.push(0x10); leb(o, from + i); } return fn(0, o); };
  const iReset = nComb + 2 * nF, iComb = iReset + 1, iEdge = iReset + 2;
  bodies.push(call(0, nComb), call(nComb, 2 * nF));

  const head = [0, 0x61, 0x73, 0x6d, 1, 0, 0, 0];
  section(head, 1, [1, 0x60, 0, 0]);                                                    // type () -> ()
  { const b = []; leb(b, bodies.length); for (let i = 0; i < bodies.length; i++) b.push(0); section(head, 3, b); }
  { const b = [1, 0]; leb(b, Math.ceil(((NNET + FFS.length) << sh) / 65536) + 1); section(head, 5, b); }
  { const b = [4]; const ex = (name, kind, i) => { b.push(name.length, ...[...name].map(x => x.charCodeAt(0)), kind); leb(b, i); };
    ex("mem", 2, 0); ex("comb", 0, iComb); ex("edge", 0, iEdge); ex("areset", 0, iReset); section(head, 7, b); }
  const cnt = []; leb(cnt, bodies.length);
  let size = cnt.length; for (const b of bodies) size += b.length;
  head.push(10); leb(head, size); head.push(...cnt);
  const out = new Uint8Array(head.length + size - cnt.length);
  out.set(head, 0); let p = head.length;
  for (const b of bodies) { out.set(b, p); p += b.length; }
  return out;
}

function wasmEngine(net, wide) {
  const x = new WebAssembly.Instance(new WebAssembly.Module(wasmBytes(net, wide))).exports;
  const s = wide ? new Uint32Array(x.mem.buffer, 0, net.NNET * 4) : new Uint8Array(x.mem.buffer, 0, net.NNET);
  const W = wide ? 4 : 1;
  for (let i = 0; i < W; i++) s[W + i] = wide ? 0xffffffff : 1;                         // net 1 = constant 1
  return { net, s, W, LANES: wide ? 128 : 1, kind: wide ? "WebAssembly SIMD, 128 chips at once" : "WebAssembly", comb: x.comb, edge: x.edge, areset: x.areset };
}

// a 1-instruction SIMD module: does this browser (and the page's security policy) run WebAssembly SIMD?
function wasmOK() {
  try {
    new WebAssembly.Module(new Uint8Array([0, 0x61, 0x73, 0x6d, 1, 0, 0, 0, 1, 5, 1, 0x60, 0, 1, 0x7b, 3, 2, 1, 0, 10, 22, 1, 20, 0, 0xfd, 0x0c,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x0b]));
    return true;
  } catch (e) { return false; }
}

// ---------------------------------------------------------------- the same netlist as JavaScript text
function jsSource(net, wide) {
  const { NNET, GATES, FFS } = net, NG = GATES.length / 5, N1 = wide ? "~" : "1^", fns = [];
  const mux = (c, x, y) => wide ? `((${c})&(${x})|~(${c})&(${y}))` : `((${c})?(${x}):(${y}))`;
  const v = n => `s[${n}]`;
  let calls = "";
  for (let c = 0; c * CHUNK < NG; c++) {
    let t = "";
    for (let i = c * CHUNK; i < Math.min(NG, (c + 1) * CHUNK); i++) {
      const [op, y, a, b, q] = GATES.slice(i * 5, i * 5 + 5), A = v(a), B = v(b);
      t += v(y) + "=" + [`${A}&${B}`, `${N1}(${A}&${B})`, `${A}|${B}`, `${N1}(${A}|${B})`, `${A}^${B}`, `${N1}(${A}^${B})`, `${A}&(${N1}${B})`, `${A}|(${N1}${B})`, `${N1}${A}`, A, op === MUX ? mux(v(q), B, A) : ""][op] + ";";
    }
    fns.push(`function g${c}(){${t}}`); calls += `g${c}();`;
  }
  let e = "", u = "", ar = "", ecalls = "", ucalls = "", k = 0;
  const flush = () => { fns.push(`function e${k}(){${e}}`, `function u${k}(){${u}}`); ecalls += `e${k}();`; ucalls += `u${k}();`; k++; e = u = ""; };
  FFS.forEach(([D, Q, G, E, Ep, R, Rp, Rv, sync], i) => {
    const pol = (n, p) => p ? v(n) : `${N1}${v(n)}`, rv = Rv ? (wide ? "-1" : "1") : "0";
    let d = v(D);
    if (E >= 0) d = mux(pol(E, Ep), d, v(Q));
    if (R >= 0 && sync) d = mux(pol(R, Rp), rv, d);
    if (G >= 0) d = mux(v(G), d, v(Q));
    if (R >= 0 && !sync) { d = mux(pol(R, Rp), rv, d); ar += `${v(Q)}=${mux(pol(R, Rp), rv, v(Q))};`; }
    e += `t[${i}]=${d};`; u += `${v(Q)}=t[${i}];`;
    if (i % CHUNK === CHUNK - 1) flush();
  });
  flush();
  return `(function(net){const s=new ${wide ? "Uint32Array" : "Uint8Array"}(${NNET}),t=new ${wide ? "Uint32Array" : "Uint8Array"}(${FFS.length});s[1]=${wide ? "0xffffffff" : "1"};\n${fns.join("\n")}\n` +
    `return{net,s,W:1,LANES:${wide ? 32 : 1},kind:"JavaScript${wide ? ", 32 chips at once" : ""}",comb(){${calls}},edge(){${ecalls}${ucalls}},areset(){${ar}}};})`;
}
if (typeof module !== "undefined") module.exports = { OPS, wasmBytes, wasmEngine, wasmOK, jsSource };
