// =====================================================================================================
// app.js -- the page: design switch, workers, the recorded run (makeRun), the drawings, the Simulate view
// (the image lab is in lab.js; the simulator itself in gate_engine.js and sim_core.js)
// =====================================================================================================
"use strict";
const $ = id => document.getElementById(id);
const esc = t => String(t).replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
const fmt = n => n < 0 || n === null || n === undefined ? "–" : Number(n).toLocaleString("en-US");
const hex = (v, w) => v === null || v === undefined ? "–" : Number(v).toString(16).padStart(Math.ceil(w / 4), "0");
const META = JSON.parse($("meta").textContent);
const TESTS = JSON.parse($("tests").textContent);
// the colours of the drawings
const P = { ink: "#1f2633", mute: "#5a6478", faint: "#8b95a7", grid: "#dde3ec", empty: "#e6eaf1", acc: "#e03131", rd: "#1c7ed6", wr: "#2f9e44",
  ex: "#ae3ec9", ctl: "#c99700", mac: "#fcc419", macBg: "#fff3bf", macTxt: "#6b4e00", idle: "#f6f8fb", lane: "#e64980", weight: "#c92a2a",
  kernel: "#e03131", halfA: "#15aabf", halfB: "#7950f2", store0: "#f783ac", store1: "#a9e34b", unused: "#f1f3f6", inW: "#2f9e44", imgW: "#12b886", auxW: "#0ca678" };
const BANK = ["#339af0", "#40c057", "#fa5252", "#be4bdb"];
const calm = matchMedia("(prefers-reduced-motion:reduce)");

// ================================================================ design + views
let design = "main";
const store = (k, v) => { try { localStorage.setItem("cav_" + k, v); } catch (e) {} };
const recall = k => { try { return localStorage.getItem("cav_" + k); } catch (e) { return null; } };
function setDesign(d) {
  design = d; store("design", d);
  document.querySelectorAll("#dsel button").forEach(b => { b.classList.toggle("on", b.dataset.d === d); b.setAttribute("aria-pressed", b.dataset.d === d); });
}
const view = () => { const v = location.hash.slice(1); return ["simulate", "image-lab", "how-it-works"].includes(v) ? v : "simulate"; };
document.querySelectorAll("#dsel button").forEach(b => b.onclick = () => { setDesign(b.dataset.d); if (view() === "simulate") runSelected(); else if (view() === "image-lab") labDesign(); });
function showView() {
  const v = view();
  document.querySelectorAll(".view").forEach(e => e.classList.toggle("on", e.id === "v-" + v));
  document.querySelectorAll("#tabs a").forEach(a => a.classList.toggle("on", a.dataset.v === v));
  if (v !== "simulate") play(false);
  if (v === "image-lab") labInit();  if (v === "simulate") { if (!V) runSelected(); else draw(); }
}
addEventListener("hashchange", showView);

// ================================================================ workers
const WASM = wasmOK(), urls = {};
function workerURL(d) {
  if (!urls[d]) {
    const net = $("net-" + d).textContent, eng = $("gate-engine").textContent, core = $("sim-core").textContent;
    const make = WASM ? "function makeEngine(wide){return wasmEngine(NET,wide)}" : `const JS=[${jsSource(JSON.parse(net), false)},${jsSource(JSON.parse(net), true)}];function makeEngine(wide){return JS[wide?1:0](NET)}`;
    urls[d] = URL.createObjectURL(new Blob(["const NET=", net, ";\n", eng, "\n", core, "\n", make], { type: "text/javascript" }));
  }
  return urls[d];
}
// one worker = one simulator; it stays alive, so the netlist is compiled once
function newWorker(d) {
  const w = new Worker(workerURL(d)), o = { busy: false, d };
  o.run = (msg, onProgress) => new Promise((ok, bad) => {
    o.busy = true;
    w.onmessage = e => { const m = e.data; if (m.type === "progress") onProgress && onProgress(m.cycle, m.jobsDone); else { o.busy = false; m.type === "done" ? ok(m.result) : bad(new Error(m.msg)); } };
    w.onerror = e => { o.busy = false; bad(new Error(e.message || "the simulator stopped")); };
    w.postMessage(msg);
  });
  o.stop = () => w.terminate();
  return o;
}
let simW = null;
function simulate(d, msg, onProgress) {                    // one chip, full trace; a new call cancels the old one
  if (simW && (simW.busy || simW.d !== d)) { simW.stop(); simW = null; }
  if (!simW) simW = newWorker(d);
  return simW.run(msg, onProgress);
}

// ================================================================ one recorded run
const words = n => Math.ceil(n / 4);
const rowOf = (b, a) => 4 * (a >> 4) + ((b - 2 * (a >> 4)) & 3);          // image row stored in bank b, word a
function makeRun(R, d, title) {
  const m = { R, d, title, n: R.trace.n, meta: META[d], ovl: d === "overlapped", probe: {} };
  m.meta.probes.forEach(p => m.probe[p.key] = p);
  m.sc = (key, k) => { const a = R.trace.scal[key]; return a && k >= 0 && k < m.n ? a[k] : null; };
  m.vc = (key, k) => { const p = m.probe[key], a = R.trace.vec[key]; return a && k >= 0 && k < m.n ? a.subarray(k * p.count, (k + 1) * p.count) : null; };
  m.cyc = k => R.trace.first + k;
  const n = m.n, S = R.trace.scal;
  m.inIdx = new Int32Array(n).fill(-1); m.outIdx = new Int32Array(n).fill(-1); m.macs = new Uint8Array(n);
  let a = 0, b = 0; const outCyc = [];
  for (let k = 0; k < n; k++) {
    if (S.in_valid[k] && S.in_ready[k]) m.inIdx[k] = a++;
    if (S.out_valid[k] && S.out_ready[k]) { m.outIdx[k] = b++; outCyc.push(m.cyc(k)); }
    const pv = m.vc("pe_valid", k); let t = 0; for (let i = 0; i < 64; i++) t += pv[i]; m.macs[k] = t;
  }
  m.wordAt = R.jobs.map(() => []);                         // cycle of every output word, per job
  let j = 0;
  for (const c of outCyc) { while (j < R.jobs.length && m.wordAt[j].length >= R.jobs[j].expWords.length) j++; if (j >= R.jobs.length) break; m.wordAt[j].push(c); }
  let cnt = 0;
  m.inJob = R.jobs.map(q => { const kw = words(q.K * q.K), t = kw + words(q.N * q.N), o = [cnt, cnt + t, kw]; cnt += t; return o; });
  const by = L => { const M = new Map(); for (const e of L) { const x = M.get(e[0]); if (x) x.push(e); else M.set(e[0], [e]); } return M; };
  m.wAt = by(R.wlog); m.rAt = by(R.rlog);
  m.mem = m.meta.srams.map(s => ({ data: new Uint32Array(s.words), seen: new Uint8Array(s.words) }));
  m.memC = -1; m.wptr = 0;
  m.memAt = c => {                                         // SRAM contents before the rising edge of cycle c
    if (c < m.memC) { m.mem.forEach(x => { x.data.fill(0); x.seen.fill(0); }); m.wptr = 0; }
    while (m.wptr < R.wlog.length && R.wlog[m.wptr][0] < c) {
      const [, i, ad, da, msk] = R.wlog[m.wptr++], x = m.mem[i]; let v = x.data[ad];
      for (let q = 0; q < 4; q++) if ((msk >> q) & 1) v = (v & ~(255 << (8 * q))) | (da & (255 << (8 * q)));
      x.data[ad] = v >>> 0; x.seen[ad] |= msk;
    }
    m.memC = c;
  };
  // the job a cycle belongs to: loading ("input") or computing ("compute")
  m.jobAt = (c, what) => {
    let acc = -1, done = -1;
    for (const [cc, kind, jj] of R.events) { if (cc > c) break; if (kind === "accept") acc = jj; if (kind === "done") done = jj; }
    return Math.max(0, m.ovl && what === "compute" ? Math.min(acc, done + 1) : acc);
  };
  return m;
}
const quant = (a, M, S) => Math.min(S === 0 ? a * M : Math.floor((a * M + 2 ** (S - 1)) / 2 ** S), 255);

// ================================================================ drawings (shared by both views)
function fit(cv, ratio, px) {                              // canvas at device resolution, height = width x ratio (or px)
  const w = cv.clientWidth || 600, h = px || Math.round(w * ratio), r = Math.min(2, devicePixelRatio || 1);
  if (cv.width !== Math.round(w * r) || cv.height !== Math.round(h * r)) { cv.width = Math.round(w * r); cv.height = Math.round(h * r); cv.style.height = h + "px"; }
  const g = cv.getContext("2d"); g.setTransform(r, 0, 0, r, 0, 0); g.clearRect(0, 0, w, h);
  return { g, w, h };
}
function txt(g, t, x, y, col, size, align, bold) { g.fillStyle = col; g.font = `${bold ? "700 " : ""}${size}px Consolas,ui-monospace,monospace`; g.textAlign = align || "center"; g.textBaseline = "middle"; g.fillText(t, x, y); }

function drawArray(cv, m, k, sel) {
  const small = (cv.clientWidth || 600) < 520, { g, w, h } = fit(cv, small ? .86 : .68), top = 26, bot = 30, right = small ? 58 : 86, left = 4;
  const bw = (w - left - right) / 8, bh = (h - top - bot) / 8, fs = Math.max(8.5, Math.min(13, bw / 6.6));
  const v = m.vc("pe_valid", k), f = m.vc("pe_first", k), l = m.vc("pe_last", k), ch = m.vc("pe_chain", k), wt = m.vc("pe_weight", k), mu = m.vc("pe_mult", k),
    ac = m.vc("pe_acc", k), rs = m.vc("pe_result", k), sh = m.vc("row_shift", k), la = m.vc("laneA", k), lb = m.vc("laneB", k), rr = m.vc("result_row", k);
  const wv = m.sc("weight_valid", k);
  txt(g, wv ? `weight ${m.sc("weight_to_array", k)} ↓ into all 8 columns of row 0` : "no weight this cycle", left + 4 * bw, 12, wv ? P.weight : P.faint, small ? 11 : 13, "center", !!wv);
  for (let r = 0; r < 8; r++) {
    for (let c = 0; c < 8; c++) {
      const i = r * 8 + c, x = left + c * bw, y = top + r * bh, on = v[i];
      g.beginPath(); g.roundRect(x + 1.5, y + 1.5, bw - 3, bh - 3, 5); g.fillStyle = on ? P.macBg : P.idle; g.fill(); g.lineWidth = on ? 1.5 : 1; g.strokeStyle = on ? P.mac : P.grid; g.stroke();
      if (on && f[i]) { g.fillStyle = P.wr; g.fillRect(x + 2, y + 5, 4, bh - 10); }
      if (on && l[i]) { g.fillStyle = P.acc; g.fillRect(x + bw - 6, y + 5, 4, bh - 10); }
      if (sh[r]) { g.fillStyle = P.rd; g.fillRect(x + 6, y + bh - 6, bw - 12, 3.5); }
      if (i === sel) { g.strokeStyle = P.ink; g.lineWidth = 2.5; g.strokeRect(x + 1, y + 1, bw - 2, bh - 2); }
      const cx = x + bw / 2;
      if (bw < 46) { if (on) txt(g, `×${wt[i]}`, cx, y + bh / 2, P.macTxt, 10, "center", true); continue; }      // phones: colours and weights only
      if (on) txt(g, `${wt[i]}×${mu[i]}`, cx, y + bh * .28, ch[i] ? "#862e9c" : P.macTxt, fs, "center", true);
      txt(g, on && f[i] ? "0" : String(ac[i]), cx, y + bh * (on ? .56 : .38), on ? P.ink : P.faint, fs * .95);
      if (bh > 34) txt(g, String(rs[i]), cx, y + bh * .78, sh[r] ? P.rd : P.faint, fs * .85);
    }
    const y = top + (r + .5) * bh, x = left + 8 * bw + 4, on = la[r] || lb[r];
    txt(g, "←", x + 6, y, on ? P.lane : P.grid, 15, "center", true);
    txt(g, `A ${la[r]}`, x + 16, y - 7, la[r] ? P.macTxt : P.faint, small ? 9 : 11, "left", true);
    txt(g, `B ${lb[r]}`, x + 16, y + 7, lb[r] ? "#862e9c" : P.faint, small ? 9 : 11, "left", true);
  }
  const ex = m.sc("result_row_valid", k);
  if (ex && bw >= 46) for (let c = 0; c < 8; c++) txt(g, "↓" + rr[c], left + (c + .5) * bw, h - 14, P.ex, fs * .92, "center", true);
  else txt(g, m.sc("dr_active", k) ? "draining: finished sums move down" : "no sums leave this cycle", left + 4 * bw, h - 14, P.faint, small ? 11 : 12.5);
  return i => ({ x: left + (i & 7) * bw, y: top + (i >> 3) * bh, bw, bh, left, top });
}
function pickPE(cv, e) {
  const r = cv.getBoundingClientRect(), small = r.width < 520, bw = (r.width - 4 - (small ? 58 : 86)) / 8, bh = (r.height - 56) / 8;
  const c = Math.floor((e.clientX - r.left - 4) / bw), q = Math.floor((e.clientY - r.top - 26) / bh);
  return c >= 0 && c < 8 && q >= 0 && q < 8 ? q * 8 + c : -1;
}

const off = document.createElement("canvas");
function blit(cv, id, W, H) {                              // small image data -> the whole canvas, sharp pixels
  off.width = W; off.height = H; off.getContext("2d").putImageData(id, 0, 0);
  const g = cv.getContext("2d"); g.imageSmoothingEnabled = false; g.drawImage(off, 0, 0, W, H, 0, 0, cv.width, cv.height); return g;
}
const NOT_YET = [243, 226, 196];                           // beige: no grey pixel can look like it
// pixels in their true grey values; the strip on the left shows the bank that stores each row
function drawImgMem(cv, m, k) {
  const c = m.cyc(k), G = Math.max(16, ...m.R.jobs.map(j => j.N)), E = Math.max(1, Math.round(G / 21)), S = cv.width / (G + E), H = Math.round(G * S); m.memAt(c);
  if (cv.height !== H) cv.height = H;
  const id = new ImageData(G + E, G);
  for (let y = 0; y < G; y++) for (let x = 0; x < G; x++) {
    const b = (y + 2 * (y >> 2)) & 3, a = (y >> 2) * 16 + (x >> 2), o = (y * (G + E) + x + E) * 4, M = m.mem[b];
    const v = (M.data[a] >>> (8 * (x & 3))) & 255, p = (M.seen[a] >> (x & 3)) & 1 ? [v, v, v] : NOT_YET;
    id.data[o] = p[0]; id.data[o + 1] = p[1]; id.data[o + 2] = p[2]; id.data[o + 3] = 255;
  }
  const g = blit(cv, id, G + E, G), box = (b, a, col) => { g.strokeStyle = col; g.lineWidth = Math.max(2, S / 3); g.strokeRect((E + 4 * (a & 15)) * S + 1, rowOf(b, a) * S + 1, 4 * S - 2, S - 2); };
  for (let y = 0; y < G; y++) { g.fillStyle = BANK[(y + 2 * (y >> 2)) & 3]; g.fillRect(0, y * S, (E - .4) * S, S); }
  for (const e of m.rAt.get(c) || []) if (e[1] < 4) box(e[1], e[3], P.mac);
  for (const e of m.wAt.get(c) || []) if (e[1] < 4) box(e[1], e[2], P.wr);
  return G;
}
function drawOutImg(cv, m, k, ji) {
  const c = m.cyc(k), jb = m.R.jobs[ji], No = jb.No, at = m.wordAt[ji], id = new ImageData(No, No); let got = 0;
  for (let p = 0; p < No * No; p++) {
    const w = p >> 2, o = p * 4; let q = NOT_YET;
    if (w < at.length && at[w] <= c) { const v = Math.floor(jb.words[w] / 2 ** (8 * (p & 3))) & 255; q = v === jb.gold[p] ? [v, v, v] : [224, 49, 49]; got++; }
    id.data[o] = q[0]; id.data[o + 1] = q[1]; id.data[o + 2] = q[2]; id.data[o + 3] = 255;
  }
  blit(cv, id, No, No);
  return got;
}

// ================================================================ test picker
let selected = recall("test") || "p1", customReq = null;
$("groups").innerHTML = Object.entries(TESTS.reduce((g, t) => ((g[t.group] = g[t.group] || []).push(t), g), {})).map(([name, ts]) =>
  `<div><h3>${esc(name)}</h3><div class="tests">` + ts.map(t => `<button data-t="${esc(t.id)}"><b>${esc(t.title)}</b><span>${esc(t.desc)}</span></button>`).join("") + "</div></div>").join("");
const markTest = () => document.querySelectorAll("#groups button").forEach(x => x.classList.toggle("on", !customReq && x.dataset.t === selected));
$("groups").onclick = e => {
  const b = e.target.closest("button[data-t]"); if (!b) return;
  selected = b.dataset.t; customReq = null; store("test", selected);
  if (selected[0] === "o" && design !== "overlapped") setDesign("overlapped");
  runSelected();
};
$("run").onclick = () => runSelected();
function rng(seed) { let a = seed >>> 0 || 1; return n => { a = (a + 0x6D2B79F5) >>> 0; let t = a; t = Math.imul(t ^ (t >>> 15), t | 1); t ^= t + Math.imul(t ^ (t >>> 7), t | 61); return ((t ^ (t >>> 14)) >>> 0) % n; }; }
const FORM = ["cN", "cK", "cM", "cS", "cData", "cJobs", "cPin", "cLin", "cPout", "cLout", "cDelay", "cSeed"];
try { const f = JSON.parse(recall("form") || "{}"); FORM.forEach(i => { if (f[i] !== undefined) $(i).value = f[i]; }); } catch (e) {}
function showForm() {                                      // slider values and a plain summary of the job
  const N = +$("cN").value, K = +$("cK").value, n = +$("cJobs").value, o = N - K + 1;
  $("oN").textContent = `${N} × ${N}`; $("oK").textContent = `${K} × ${K}`; $("oJobs").textContent = n;
  $("cSum").innerHTML = `The chip will turn ${n > 1 ? `<b>${n} images</b> of ` : "an image of "}<b>${N} × ${N}</b> pixels into <b>${o} × ${o}</b> pixels${n > 1 ? " each" : ""}, with <b>${fmt(n * o * o * K * K)}</b> multiplications.`;
}
$("custom").oninput = () => { showForm(); store("form", JSON.stringify(Object.fromEntries(FORM.map(i => [i, $(i).value])))); };
$("cReset").onclick = () => { FORM.forEach(i => { const e = $(i); if (e.tagName === "SELECT") e.selectedIndex = 0; else e.value = e.defaultValue; }); $("custom").oninput(); };
showForm();
function customJobs() {
  const N = +$("cN").value, K = +$("cK").value, n = Math.max(1, Math.min(8, +$("cJobs").value || 1)), data = $("cData").value, seed = +$("cSeed").value || 1, jobs = [];
  const aM = Math.max(1, Math.min(255, Math.round(255 * 2 ** 16 / (2 * 16256 * K * K)))), scaled = data === "random" || data === "small";
  for (let i = 0; i < n; i++) {
    const r = rng(seed * 977 + i * 131 + N * 7 + K);
    const gen = c => Array.from({ length: c }, (_, p) => data === "random" ? r(256) : data === "small" ? r(8) : data === "ones" ? 1 : data === "max" ? 255 : p % 256);
    jobs.push({ N, K, M: $("cM").value ? +$("cM").value : data === "random" ? aM : data === "small" ? Math.min(255, aM * 30) : 1, S: $("cS").value !== "" ? +$("cS").value : scaled ? 16 : 0, kernel: gen(K * K), image: gen(N * N) });
  }
  return { jobs, tb: { stallIn: [+$("cPin").value || 0, Math.max(1, +$("cLin").value || 1)], stallOut: [+$("cPout").value || 0, Math.max(1, +$("cLout").value || 1)], startDelay: +$("cDelay").value || 0, seedIn: seed, seedOut: seed + 7919 } };
}
const runOwn = async () => { $("runMsg").scrollIntoView({ block: "center" }); if (await runSelected()) $("res").scrollIntoView(); };     // show the progress, then the result
$("cRun").onclick = () => { const q = customJobs(); customReq = { title: `your job: ${q.jobs.length > 1 ? `${q.jobs.length} jobs, ` : ""}N=${q.jobs[0].N}, K=${q.jobs[0].K}`, msg: q }; return runOwn(); };
async function openTest(f) {
  if (!f) return;
  if (!/\.(in|txt)$/i.test(f.name)) { $("runMsg").textContent = `“${f.name}” is not a test file. Choose a .in file.`; $("runMsg").className = "hint err"; $("runMsg").scrollIntoView({ block: "center" }); return; }
  customReq = { title: f.name, msg: { text: await f.text() } }; return runOwn();
}
$("cDrop").onclick = () => $("cFile").click();
$("cFile").onchange = e => { openTest(e.target.files[0]); e.target.value = ""; };
$("cDrop").ondragover = e => { e.preventDefault(); $("cDrop").classList.add("over"); };
$("cDrop").ondragleave = () => $("cDrop").classList.remove("over");
$("cDrop").ondrop = e => { e.preventDefault(); $("cDrop").classList.remove("over"); openTest(e.dataTransfer.files[0]); };
function inFile(jobs, tb) {
  const pack = b => { const o = []; for (let i = 0; i < b.length; i += 4) { let v = 0; for (let j = 3; j >= 0; j--) v = v * 256 + (b[i + j] || 0); o.push(v.toString(16).padStart(8, "0")); } return o; };
  const L = [`stall_in ${tb.stallIn[0]} ${tb.stallIn[1]}`, `stall_out ${tb.stallOut[0]} ${tb.stallOut[1]}`, `start_delay ${tb.startDelay}`, `seed ${tb.seedIn} ${tb.seedOut}`, `jobs ${jobs.length}`];
  for (const j of jobs) L.push(`job ${j.N} ${j.K} ${j.M} ${j.S}`, ...pack(j.kernel), ...pack(j.image));
  return L.join("\n") + "\n";
}
let runNo = 0;
async function runSelected() {
  const t = TESTS.find(x => x.id === selected) || TESTS[0], me = ++runNo, d = design;
  const title = customReq ? customReq.title : t.title, msg = { ...(customReq ? customReq.msg : { text: t.in }), maxTrace: 60000 };
  play(false); markTest();
  $("runMsg").className = "hint"; $("runBar").style.width = "3%"; $("runMsg").textContent = `${title}: starting ${fmt(META[d].info.gates)} gates …`;
  const t0 = performance.now();
  try {
    const R = await simulate(d, msg, (c, nd) => { if (me === runNo) { $("runMsg").textContent = `${title}: cycle ${fmt(c)}, ${nd} job(s) done …`; $("runBar").style.width = Math.min(96, 4 + c / 200) + "%"; } });
    if (me !== runNo) return;
    $("runBar").style.width = "100%";
    $("runMsg").textContent = `${title}: ${fmt(R.cycles)} cycles simulated in ${((performance.now() - t0) / 1000).toFixed(1)} s`;
    load(makeRun(R, d, title)); return true;
  } catch (e) { if (me === runNo) { $("runMsg").textContent = e.message; $("runMsg").className = "hint err"; } }
}

// ================================================================ Simulate view: load a run
let V = null, K0 = 0, selPE = -1, pinJob = -1;
function load(m) {
  V = m; K0 = 0; selPE = -1; pinJob = -1;
  $("res").hidden = false;
  $("slider").max = m.n - 1; $("slider").value = 0;
  buildMarks(); summary(); buildChip(); buildAux(); buildSigs();
  $("outJob").innerHTML = m.R.jobs.map((q, i) => `<option value="${i}">${i + 1}: N=${q.N}, K=${q.K}</option>`).join("");
  $("inText").value = m.R.inputJobs ? inFile(m.R.inputJobs, m.R.tb) : "";
  draw();
}
function buildMarks() {
  const m = V, S = m.R.trace.scal, L = m.R.events.map(([c, kind, j]) => [c, `job ${j + 1} ${{ accept: "accepted", lastin: "last input word", firstout: "first output word", done: "done" }[kind]}`]);
  const first = m.macs.findIndex(x => x > 0); if (first >= 0) L.push([m.cyc(first), "first MAC in the array"]);
  const rising = (key, label, max) => { const a = S[key]; if (!a) return; for (let k = 1, c = 0; k < m.n && c < max; k++) if (a[k] && !a[k - 1]) { L.push([m.cyc(k), label]); c++; } };
  rising("result_row_valid", "first sums leave the array", 1);
  rising("packed_tile", "pk tile (packed last band) issued", 4);
  rising("column_tile", "cm tile (column tile) issued", 4);
  rising("os_cm", "cm tile results reach the output stage", 4);
  rising("os_band_done", "a band of 8 rows is finished", 4);
  L.sort((x, y) => x[0] - y[0]);
  $("marks").innerHTML = `<option value="">Jump to an event</option>` + L.map(([c, t]) => `<option value="${c}">cycle ${fmt(c)}: ${esc(t)}</option>`).join("");
}
function summary() {
  const { R, meta: { info }, ovl } = V, jobs = R.jobs, sum = jobs.reduce((a, j) => a + Math.max(0, j.cycles), 0);
  const cyc = ovl ? R.batch : sum, us = cyc * info.clock_ns / 1000, uJ = us * info.power_mw / 1000;
  $("figs").innerHTML = [
    [R.pass ? "PASS" : "FAIL", R.pass ? "every output word equals the gold model" : `${R.errors.length} interface error(s), ${jobs.filter(j => !j.pass).length} wrong job(s)`, R.pass ? "ok" : "bad"],
    [fmt(cyc), ovl ? "batch cycles, first accept to last done" : `cycles, sum of ${jobs.length} job${jobs.length > 1 ? "s" : ""}`],
    [us.toFixed(us < 10 ? 2 : 1) + " µs", `at the signed-off ${info.clock_ns} ns clock`],
    [uJ >= 1 ? uJ.toFixed(2) + " µJ" : (uJ * 1000).toFixed(uJ < .1 ? 1 : 0) + " nJ", `at ${info.power_mw} mW (sign-off estimate)`],
    ...(ovl && jobs.length > 1 ? [[fmt(sum - R.batch), "cycles during which two jobs overlap"]] : []),
  ].map(([b, s, c]) => `<div class="${c || ""}"><b>${b}</b><span>${esc(s)}</span></div>`).join("");
  $("jobs").innerHTML = `<tr><th>Job</th><th class="n">N</th><th class="n">K</th><th class="n">M</th><th class="n">s</th><th class="n">Output</th><th class="n">Accept</th><th class="n">Done</th><th class="n">Cycles</th><th>Check</th></tr>` +
    jobs.map((j, i) => `<tr><td>${i + 1}</td>${[j.N, j.K, j.M, j.S].map(x => `<td class="n">${x}</td>`).join("")}<td class="n">${j.No}×${j.No}</td><td class="n">${fmt(j.accept)}</td><td class="n">${fmt(j.done)}</td><td class="n">${fmt(j.cycles)}</td><td>${j.pass ? '<span class="ok">✔ gold</span>' : `<span class="no">✗ ${j.bad} word(s)</span>`}</td></tr>`).join("") +
    (R.errors.length ? `<tr><td colspan="10" class="no">${R.errors.map(esc).join("<br>")}</td></tr>` : "");
  const c0 = R.trace.first, pct = c => Math.max(0, (c - c0) / V.n * 100), ev = {};
  R.events.forEach(([c, kind, j]) => { (ev[j] = ev[j] || {})[kind] = c; });
  $("gantt").innerHTML = jobs.map((j, i) => {
    const e = ev[i] || {}, end = c0 + V.n, a = e.accept ?? c0, d = e.done ?? end, bar = (c, x, y, t) => `<i class="${c}" style="left:${pct(x)}%;width:max(2px,${pct(y) - pct(x)}%)" title="${t}: cycles ${x} to ${y}"></i>`;
    return `<div class="gr"><span>job ${i + 1} <small>N${j.N} K${j.K}</small></span><div class="tr">${bar("all", a, d, "accept to done")}${bar("inp", a, e.lastin ?? a, "input words")}${bar("out", e.firstout ?? d, d, "output words")}<b class="cur"></b></div></div>`;
  }).join("");
}
$("gantt").onclick = e => { const t = e.target.closest(".tr"); if (!t) return; const r = t.getBoundingClientRect(); setK(Math.round((e.clientX - r.left) / r.width * V.n)); };

// ================================================================ player
function setK(k) { if (!V) return; K0 = Math.max(0, Math.min(V.n - 1, k | 0)); $("slider").value = K0; draw(); }
$("slider").oninput = e => setK(+e.target.value);
document.querySelectorAll("#player [data-j]").forEach(b => b.onclick = () => setK(K0 + +b.dataset.j));
$("bFirst").onclick = () => setK(0);
$("bLast").onclick = () => setK(V.n - 1);
$("marks").onchange = e => { if (e.target.value) setK(+e.target.value - V.R.trace.first); e.target.value = ""; };
let playing = false, lastT = 0, acc = 0;
function play(on) {
  if (on && V && K0 >= V.n - 1) setK(0);
  playing = !!(on && V); $("bPlay").textContent = playing ? "Pause" : "Play";
  if (playing) { lastT = performance.now(); acc = 0; requestAnimationFrame(tick); }
}
function tick(t) {
  if (!playing) return;
  const sp = $("speed").value; acc += Math.max(0, t - lastT) / 1000 * (sp === "auto" ? Math.max(6, V.n / 20) : +sp); lastT = t;
  if (acc >= 1) { const s = Math.floor(acc); acc -= s; setK(K0 + s); if (K0 >= V.n - 1) { play(false); return; } }
  requestAnimationFrame(tick);
}
$("bPlay").onclick = () => play(!playing);
addEventListener("keydown", e => {
  if (!V || view() !== "simulate" || /INPUT|SELECT|TEXTAREA|BUTTON|SUMMARY/.test(e.target.tagName)) return;
  const j = { ArrowRight: e.shiftKey ? 10 : 1, ArrowLeft: e.shiftKey ? -10 : -1 }[e.key];
  if (j) { setK(K0 + j); e.preventDefault(); } else if (e.key === " ") { play(!playing); e.preventDefault(); } else if (e.key === "Home") setK(0); else if (e.key === "End") setK(V.n - 1);
});
function drawOv(k) {
  const m = V, { g, w } = fit($("ov"), 0, 54), n = m.n, LANES = [[m.inIdx, 0, P.wr, 13], [m.macs, 16, P.mac, 20], [m.outIdx, 39, P.rd, 13]];
  for (const [, y, , h] of LANES) { g.fillStyle = "#eef1f5"; g.fillRect(0, y, w, h); }
  for (let x = 0; x < w; x++) {
    const a = Math.floor(x / w * n), b = Math.max(a + 1, Math.floor((x + 1) / w * n));
    for (const [arr, y, col, h] of LANES) { let s = 0; for (let q = a; q < b && q < n; q++) s += arr === m.macs ? arr[q] / 64 : arr[q] >= 0 ? 1 : 0; if (s) { const u = Math.max(.15, Math.min(1, s / (b - a))); g.fillStyle = col; g.fillRect(x, y + h * (1 - u), 1, h * u); } }
  }
  g.font = "600 11px Segoe UI,system-ui,sans-serif"; g.textAlign = "left"; g.textBaseline = "middle"; g.lineWidth = 3; g.strokeStyle = "#fff"; g.fillStyle = P.ink;
  for (const [t, y] of [["input words", 7], ["MACs", 27], ["output words", 46]]) { g.strokeText(t, 5, y); g.fillText(t, 5, y); }
  g.fillStyle = P.acc; g.fillRect(k / n * w - 1, 0, 2.5, 54);
}
$("ov").onclick = e => { const r = e.target.getBoundingClientRect(); setK(Math.round((e.clientX - r.left) / r.width * V.n)); };

// ================================================================ chip diagram
const BL = { in: [60, 120, 190, 130, "Input side"], img: [320, 120, 200, 130, "Image SRAM × 4"], ctl: [320, 14, 640, 66, "Controller"], ld: [590, 120, 170, 130, "Loader"],
  arr: [830, 120, 130, 200, "Array 8 × 8"], ost: [1010, 120, 170, 130, "Output stage"], aux: [320, 340, 440, 86, "AUX SRAM"], osd: [60, 320, 190, 106, "Output side"] };
const WIRES = [["w_in", "M2,185 H60", 30, 176, P.inW, "in"], ["w_img", "M250,185 H320", 285, 176, P.imgW, "pixels"], ["w_kin", "M200,250 V290 H400 V340", 300, 282, P.kernel, "kernel"], ["w_rd", "M520,185 H590", 555, 176, P.rd, "words"],
  ["w_wt", "M675,340 V250", 710, 300, P.weight, "weights"], ["w_st", "M675,80 V120", 706, 101, P.ctl, "steps"], ["w_arr", "M760,185 H830", 795, 176, P.lane, "lanes"], ["w_ex", "M960,185 H1010", 985, 176, P.ex, "sums"],
  ["w_os", "M1095,250 V383 H760", 930, 374, P.auxW, "output pixels"], ["w_osd", "M320,383 H250", 285, 374, P.rd, "bands"], ["w_out", "M60,383 H2", 30, 374, P.rd, "out"]];
function buildChip() {
  BL.aux[4] = V.ovl ? "AUX_KERNEL + AUX_OUT" : "AUX SRAM (kernel + output bands)";
  $("chip").innerHTML = WIRES.map(([id, d, x, y, c, t]) => `<path id="${id}" d="${d}" style="--c:${c}"/><text class="wl" id="l${id}" x="${x}" y="${y}" style="--c:${c}">${t}</text>`).join("") +
    Object.entries(BL).map(([id, [x, y, w, h, t]]) => `<g id="b_${id}"><rect class="box" x="${x}" y="${y}" width="${w}" height="${h}" rx="9"/><text class="t" x="${x + 10}" y="${y + 21}">${t}</text>` +
      [0, 1, 2, 3, 4].map(i => `<text id="t_${id}${i}" x="${x + 10}" y="${y + (id === "arr" ? 152 : 40) + i * 17}"></text>`).join("") + "</g>").join("") +
    Array.from({ length: 64 }, (_, i) => `<rect id="mp${i}" x="${842 + (i & 7) * 13.5}" y="${152 + (i >> 3) * 13.5}" width="11.5" height="11.5" rx="2"/>`).join("");
  const f = V.meta.info; $("chipSub").textContent = `${f.title}: ${fmt(f.gates)} gates, ${fmt(f.ffs)} flip-flops; a moving line carries data in this cycle`;
}
function drawChip(m, k) {
  const c = m.cyc(k), ovl = m.ovl, W = m.wAt.get(c) || [], Rd = m.rAt.get(c) || [], S = m.meta.srams, s = key => m.sc(key, k);
  const iW = W.filter(e => e[1] < 4), iR = Rd.filter(e => e[1] < 4), kW = W.some(e => ovl ? S[e[1]].name === "AUX_KERNEL" : e[1] === 4 && !s("os_we"));
  const xin = s("in_valid") && s("in_ready"), xout = s("out_valid") && s("out_ready"), step = s("a_valid") || s("b_valid"), mac = m.macs[k];
  const lanes = m.vc("laneA", k).some(x => x) || m.vc("laneB", k).some(x => x);
  const wires = { w_in: xin, w_img: iW.length, w_kin: kW, w_rd: iR.length, w_wt: s("ld_wread"), w_st: step, w_arr: s("weight_valid") || lanes, w_ex: s("result_row_valid"), w_os: s("os_we"), w_osd: s("osd_rd"), w_out: xout };
  for (const id in wires) { $(id).classList.toggle("on", !!wires[id]); $("l" + id).classList.toggle("on", !!wires[id]); }
  const act = { in: xin || iW.length || kW, img: iW.length || iR.length, ctl: step || s("job_accept"), ld: iR.length || s("weight_valid"), arr: mac || s("dr_active"), ost: s("os_we") || s("result_row_valid"), aux: s("os_we") || s("osd_rd") || kW || s("ld_wread"), osd: s("osd_rd") || xout };
  for (const id in act) $("b_" + id).classList.toggle("act", !!act[id]);
  const T = (id, ...t) => { for (let i = 0; i < 5; i++) $("t_" + id + i).textContent = t[i] || ""; };
  T("in", xin ? `word ${m.inIdx[k]}: ${hex(s("in_data"), 32)}` : s("in_valid") ? "waits, in_ready = 0" : "no input word", s("in_kphase") ? "loading the kernel" : `next pixel (${s("in_row")}, ${s("in_col")})`, `rows stored: ${s("in_rows_done")}`, `write queue: ${s("in_q0v") + s("in_q1v")} of 2`);
  T("img", ...[0, 1, 2, 3].map(b => `IMG${b} ` + ([...iW.filter(e => e[1] === b).map(e => `write [${e[2]}]`), ...iR.filter(e => e[1] === b).map(e => `read [${e[3]}]`)].join(" ") || "–")));
  T("ctl", (ovl ? `job slots ${s("slot_valid").toString(2).padStart(2, "0")} · in ${s("in_tag")} · compute ${s("sched_tag")} · out ${s("out_tag")}` : s("ready") ? "IDLE, ready" : "RUN") + ` · tile (${s("R0")}, ${s("C0")}) · kernel row ${s("kernel_row")}` + (s("packed_tile") ? " · pk tile" : "") + (s("column_tile") ? " · cm tile" : ""),
    `chain A ${s("a_valid") ? `image (${s("a_row")}, ${s("a_col")})` : "–"}   chain B ${s("b_valid") ? `image (${s("b_row")}, ${s("b_col")})` : "–"}` + (ovl ? `   row_floor ${s("row_floor")}` : ""));
  const la = m.vc("laneA", k), lb = m.vc("laneB", k);
  T("ld", s("weight_valid") ? `weight ${s("weight_to_array")} (chain ${s("weight_chain") ? "B" : "A"})` : "no weight", "A " + Array.from(la.slice(0, 4)).join(" "), "B " + Array.from(lb.slice(0, 4)).join(" "), `${iR.length} SRAM reads`);
  T("arr", `${mac} of 64 MACs`, s("dr_active") ? "draining" : "");
  T("ost", s("result_row_valid") ? "8 sums arrive" : "–", s("os_we") ? `write AUX [${s("os_waddr")}]` : "", s("os_we") ? hex(s("os_wdata"), 32) : "", (s("os_cm") ? "cm tile" : "") + (s("os_pk") ? "pk tile" : ""));
  T("aux", [kW && "kernel write", s("ld_wread") && "weight read", s("os_we") && "band write", s("osd_rd") && "band read"].filter(Boolean).join(" · ") || "idle");
  T("osd", xout ? `word ${m.outIdx[k]}: ${hex(s("out_data"), 32)}` : s("out_valid") ? "held, out_ready = 0" : "no output word", `row ${s("osd_y")}, word ${s("osd_w")}`, `sent: ${s("osd_words")}`, s("done") ? "DONE" : "");
  const v = m.vc("pe_valid", k), f = m.vc("pe_first", k), l = m.vc("pe_last", k), sh = m.vc("row_shift", k);
  for (let i = 0; i < 64; i++) $("mp" + i).setAttribute("fill", v[i] ? f[i] ? P.wr : l[i] ? P.acc : P.mac : sh[i >> 3] ? P.rd : P.empty);
}

// ================================================================ arithmetic + events of the cycle
$("cArr").onclick = e => { selPE = pickPE($("cArr"), e); draw(); };
function drawCalc(m, k) {
  const v = m.vc("pe_valid", k), f = m.vc("pe_first", k), l = m.vc("pe_last", k), ch = m.vc("pe_chain", k), w = m.vc("pe_weight", k), mu = m.vc("pe_mult", k), ac = m.vc("pe_acc", k), rs = m.vc("pe_result", k);
  const i = selPE >= 0 ? selPE : Array.from(v).indexOf(1); let t;
  if (i < 0) t = "No PE multiplies in this cycle. Click a PE to see its registers.";
  else if (v[i]) {
    const nx = m.vc("pe_acc", k + 1), want = ((f[i] ? 0 : ac[i]) + w[i] * mu[i]) % 16777216;
    t = `PE(${i >> 3},${i & 7}): acc = ${f[i] ? "0 (new tile)" : ac[i]} + ${w[i]} × ${mu[i]} = ${want}${nx ? nx[i] === want ? "  ✔ next cycle" : `  ✗ next cycle: ${nx[i]}` : ""}   pixel on chain ${ch[i] ? "B" : "A"}` + (l[i] ? "\nlast MAC of the tile: the sum is parked in result" : "");
  } else t = `PE(${i >> 3},${i & 7}) is idle: acc = ${ac[i]}, result = ${rs[i]}`;
  if (m.sc("result_row_valid", k)) { const q = m.R.jobs[m.jobAt(m.cyc(k), "compute")]; t += `\nsums out, × ${q.M} / 2^${q.S}: ` + Array.from(m.vc("result_row", k)).map(a => `${a}→${quant(a, q.M, q.S)}`).join("  "); }
  $("calc").textContent = t;
}
const WHO = { Job: P.ink, Input: P.wr, Image: "#0b7285", Controller: "#7a5a00", Loader: "#a61e4d", Array: "#5f3dc4", "Output stage": "#862e9c", AUX: "#c92a2a", Output: "#1864ab" };
function events(m, k) {
  const c = m.cyc(k), L = [], S = m.meta.srams, s = key => m.sc(key, k), by = d => [0, 1, 2, 3].map(b => (d >>> (8 * b)) & 255);
  for (const [cc, kind, j] of m.R.events) if (cc === c) L.push(["Job", `job ${j + 1}: ${{ accept: "accepted, the chip latches N, K, M and s", lastin: "last input word taken", firstout: "first output word sent", done: "done" }[kind]}`]);
  if (s("in_valid") && s("in_ready")) {
    const w = m.inIdx[k]; let j = 0; while (j < m.inJob.length - 1 && w >= m.inJob[j][1]) j++;
    const q = w - m.inJob[j][0], kw = m.inJob[j][2];
    L.push(["Input", q < kw ? `kernel word ${q} of job ${j + 1}: weights ${by(s("in_data")).join(", ")}` : `image word ${q - kw} of job ${j + 1}: pixels ${by(s("in_data")).join(", ")}`]);
  } else if (s("in_valid")) L.push(["Input", "in_ready = 0: the word waits"]);
  for (const [, i, a, d, msk] of m.wAt.get(c) || []) {
    if (i < 4) L.push(["Image", `${S[i].name}[${a}] written: row ${rowOf(i, a)}, columns ${4 * (a & 15)}–${4 * (a & 15) + 3} = ${by(d).map((x, b) => (msk >> b) & 1 ? x : "·").join(", ")}`]);
    else if (!s("os_we") || S[i].name === "AUX_KERNEL") L.push(["AUX", `${S[i].name}[${a}] written: ${hex(d, 32)}`]);
  }
  const rd = m.rAt.get(c) || [];
  if (rd.length) L.push(["Image", "reads " + rd.map(([, i, p, a]) => `${S[i].name}[${a}]`).join(", ")]);
  if (s("a_valid")) L.push(["Controller", `chain A step: image (${s("a_row")}, ${s("a_col")})${s("w_valid") && !s("b_valid") ? `, weight ${s("w_index")}` : ""}`]);
  if (s("b_valid")) L.push(["Controller", `chain B step: image (${s("b_row")}, ${s("b_col")})${s("w_valid") && !s("a_valid") ? `, weight ${s("w_index")}` : ""}`]);
  if (s("weight_valid")) L.push(["Loader", `weight ${s("weight_to_array")} enters row 0, pixels on chain ${s("weight_chain") ? "B" : "A"}${s("weight_first") ? ", first of the tile" : ""}${s("weight_last") ? ", last of the tile" : ""}`]);
  if (m.macs[k]) L.push(["Array", `${m.macs[k]} of 64 PEs multiply and add`]);
  const v = m.vc("pe_valid", k), fin = m.vc("pe_last", k).reduce((a, x, i) => a + (x && v[i] ? 1 : 0), 0);
  if (fin) L.push(["Array", `${fin} PEs finish their output pixel`]);
  if (s("result_row_valid")) L.push(["Array", `a row of sums leaves: ${Array.from(m.vc("result_row", k)).join(", ")}`]);
  if (s("os_we")) L.push(["Output stage", `pixels ${by(s("os_wdata")).map((x, b) => (s("os_wmask") >> b) & 1 ? x : "·").join(", ")} into the band buffer, word ${s("os_waddr")}${s("os_cm") ? " (cm tile, column store)" : ""}`]);
  if (s("os_band_done")) L.push(["Output stage", "a band of 8 output rows is complete"]);
  if (s("osd_rd")) L.push(["Output", `reads output row ${s("osd_y")}, word ${s("osd_w")} from AUX`]);
  if (s("out_valid") && s("out_ready")) L.push(["Output", `word ${m.outIdx[k]} leaves the chip: pixels ${by(s("out_data")).join(", ")}`]);
  else if (s("out_valid")) L.push(["Output", "out_ready = 0: the word is held"]);
  return L;
}
const evHTML = L => L.map(([w, t]) => `<li><span class="who" style="background:${WHO[w]}">${w}</span>${esc(t)}</li>`).join("") || '<li class="mute">Nothing moves in this cycle.</li>';

// ================================================================ AUX, waveform, signals
function region(m, name) {
  if (!m.ovl) return a => a < 64 ? ["kernel", P.kernel] : a < 192 ? ["output band A", P.halfA] : a < 320 ? ["output band B", P.halfB] : ["unused", "#adb5bd"];
  if (name === "AUX_KERNEL") return a => a < 64 ? ["kernel, slot 0", P.kernel] : a < 128 ? ["kernel, slot 1", P.store0] : ["unused", "#adb5bd"];
  return a => a < 128 ? ["output band 0", P.halfA] : a < 256 ? ["output band 1", P.halfB] : a < 272 ? ["column store 0", P.kernel] : a < 288 ? ["column store 1", P.store1] : ["unused", "#adb5bd"];
}
function buildAux() {
  $("auxWrap").innerHTML = V.meta.srams.map((s, i) => i < 4 ? "" : `<div><div class="hint">${s.name}, ${s.words} words</div><canvas class="px" id="aux${i}" width="768" height="${s.words / 32 * 24}"></canvas><div class="leg">` +
    [...new Map(Array.from({ length: s.words }, (_, a) => region(V, s.name)(a)))].map(([t, c]) => `<span><i style="background:${c}"></i>${t}</span>`).join("") + "</div></div>").join("");
}
function drawAux(m, k) {
  const c = m.cyc(k);
  m.meta.srams.forEach((s, i) => {
    if (i < 4) return;
    const g = $("aux" + i).getContext("2d"), reg = region(m, s.name); g.fillStyle = "#fff"; g.globalAlpha = 1; g.fillRect(0, 0, 768, 768);
    for (let a = 0; a < s.words; a++) { g.globalAlpha = m.mem[i].seen[a] ? .95 : .16; g.fillStyle = reg(a)[1]; g.fillRect((a & 31) * 24 + 1, (a >> 5) * 24 + 1, 22, 22); }
    g.globalAlpha = 1; g.lineWidth = 4;
    const mark = (a, col) => { g.strokeStyle = col; g.strokeRect((a & 31) * 24 + 2, (a >> 5) * 24 + 2, 20, 20); };
    for (const e of m.rAt.get(c) || []) if (e[1] === i) mark(e[3], P.mac);
    for (const e of m.wAt.get(c) || []) if (e[1] === i) mark(e[2], P.ink);
  });
}
const WAVE = ["start", "ready", "in_valid", "in_ready", "in_data", "a_valid", "b_valid", "weight_valid", "kernel_row", "R0", "C0", "result_row_valid", "os_we", "osd_rd", "out_valid", "out_ready", "out_data", "done"];
const WG = { lw: 128, n: 48, k0: 0, cw: 1 };
function drawWave(m, k) {
  const rows = WAVE.filter(x => m.R.trace.scal[x]), RH = 22, { g, w, h } = fit($("wave"), 0, rows.length * RH + 20), n = WG.n, k0 = Math.max(0, Math.min(m.n - n, k - n / 2)), cw = (w - WG.lw) / n;
  WG.k0 = k0; WG.cw = cw;
  g.fillStyle = "#ffe3e3"; g.fillRect(WG.lw + (k - k0) * cw, 0, cw, h);
  for (let i = 0; i < n; i += 8) txt(g, fmt(m.cyc(k0 + i)), WG.lw + i * cw + 2, h - 8, P.faint, 11, "left");
  rows.forEach((key, r) => {
    const y = r * RH + 4, bits = m.probe[key].bitsN; txt(g, key, 2, y + 9, P.ink, 12, "left");
    for (let i = 0; i < n && k0 + i < m.n; i++) {
      const v = m.sc(key, k0 + i), pv = i ? m.sc(key, k0 + i - 1) : v, x = WG.lw + i * cw; g.lineWidth = 1.6; g.beginPath();
      if (bits === 1) { g.strokeStyle = v ? P.wr : "#adb5bd"; const yy = v ? y + 2 : y + 16; if (v !== pv) { g.moveTo(x, y + 2); g.lineTo(x, y + 16); } g.moveTo(x, yy); g.lineTo(x + cw, yy); g.stroke(); continue; }
      g.strokeStyle = P.rd; const s0 = i === 0 || v !== pv, q = s0 ? 2 : 0;
      if (s0) { g.moveTo(x + 2, y + 2); g.lineTo(x, y + 9); g.lineTo(x + 2, y + 16); }
      g.moveTo(x + q, y + 2); g.lineTo(x + cw, y + 2); g.moveTo(x + q, y + 16); g.lineTo(x + cw, y + 16); g.stroke();
      if (s0) { const t = bits > 8 ? hex(v, bits) : String(v); let run = 1; while (i + run < n && m.sc(key, k0 + i + run) === v) run++; if (run * cw > t.length * 6.6 + 4) txt(g, t, x + 4, y + 9.5, P.ink, 11, "left"); }
    }
  });
}
$("wave").onclick = e => { const x = e.clientX - e.target.getBoundingClientRect().left; if (x > WG.lw) setK(WG.k0 + Math.floor((x - WG.lw) / WG.cw)); };
function buildSigs() {
  const g = {}; V.meta.probes.filter(p => !p.count).forEach(p => (g[p.group] = g[p.group] || []).push(p));
  $("sigs").innerHTML = `<tr><th>Signal</th><th>Value</th><th>Meaning</th><th>RTL net</th></tr>` + Object.entries(g).map(([name, ps]) => `<tr class="g"><td colspan="4">${esc(name)}</td></tr>` +
    ps.map(p => `<tr data-f="${esc((p.key + " " + p.desc + " " + p.net).toLowerCase())}"><td>${esc(p.key)}</td><td class="v" id="sv_${esc(p.key)}"></td><td>${esc(p.desc)}</td><td class="mono mute">${esc(p.net)}</td></tr>`).join("")).join("");
  $("sigFilter").oninput();
}
$("sigFilter").oninput = () => { const f = $("sigFilter").value.toLowerCase(); document.querySelectorAll("#sigs tr[data-f]").forEach(r => r.hidden = !!f && !r.dataset.f.includes(f)); };
function drawSigs(m, k) {
  for (const p of m.meta.probes) if (!p.count) {
    const e = $("sv_" + p.key), v = m.sc(p.key, k); e.textContent = p.bitsN > 8 ? `0x${hex(v, p.bitsN)} (${v})` : v;
    e.parentElement.classList.toggle("ch", k > 0 && v !== m.sc(p.key, k - 1));
  }
}
$("outJob").onchange = e => { pinJob = +e.target.value; draw(); };
$("copyIn").onclick = async () => { try { await navigator.clipboard.writeText($("inText").value); $("copyMsg").textContent = "Copied"; } catch (e) { $("inText").select(); $("copyMsg").textContent = "Selected: press Ctrl+C"; } };

// ================================================================ draw the current cycle
let raf = 0;
function draw() {
  if (!V || raf) return;
  raf = requestAnimationFrame(() => {
    raf = 0; if (view() !== "simulate") return;
    const m = V, k = K0, c = m.cyc(k);
    $("cyc").textContent = `cycle ${fmt(c)} / ${fmt(m.cyc(m.n - 1))}`;
    document.querySelectorAll("#gantt .cur").forEach(b => b.style.left = k / m.n * 100 + "%");
    drawOv(k); drawChip(m, k); drawArray($("cArr"), m, k, selPE); drawCalc(m, k); $("ev").innerHTML = evHTML(events(m, k));
    const G = drawImgMem($("cImg"), m, k); $("imgSub").textContent = `${G} × ${G} pixels in true greys; the strip shows the bank of each row`;
    let j = pinJob; if (j < 0) { j = 0; m.wordAt.forEach((a, x) => { if (a.length && a[0] <= c) j = x; }); $("outJob").value = j; }
    const got = drawOutImg($("cOut"), m, k, j), q = m.R.jobs[j]; $("outSub").textContent = `${fmt(got)} of ${fmt(q.No * q.No)} pixels sent`;
    drawAux(m, k); drawWave(m, k); drawSigs(m, k);
  });
}
new ResizeObserver(() => draw()).observe($("res"));
