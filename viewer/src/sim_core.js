// =====================================================================================================
// sim_core.js -- cycle-exact simulation of one conv_accel gate netlist (runs in a Web Worker or in Node)
// -----------------------------------------------------------------------------------------------------
// runBatch(D, request): one chip, full trace.   runLanes(D, request): up to 128 chips side by side, no trace.
// D is an engine of gate_engine.js: {net, s, W, LANES, comb, edge, areset}.
//   * comb()     all gates in topological order (s = the value of every net)
//   * edge()     the rising edge of clk: every flip-flop (clock-gated ones with their enable) updates
//   * areset()   asynchronous resets while rst_n = 0
// Cycle numbers: cycle 1 is the first cycle after reset (the 3 reset cycles before it are not shown).
// Testbench: a twin of tb/tb_conv_accel.v.  The input thread, the output thread and the monitor are
// written like the Verilog (generators that wait for edges), and $random is the IEEE 1364 algorithm that
// Icarus uses, so stalls, start delays, accept and done cycles are the same as in the kit simulation.
// SRAM: the PDK model sky130_sram_*_1rw1r.  Inputs are registered on the rising edge of the port clock,
// the write and the read happen at the falling edge, dout holds until the port is clocked again.  A port
// whose clock is gated off (clock gate enable 0) does nothing and keeps its dout.  x is read as 0.
// Trace: every probe of D.PROBE, sampled just before each rising edge (what the registers capture), and
// every SRAM write and read.  Gold model: the exact convolution, rescaled like model/gold.py.
// =====================================================================================================
"use strict";

// ---------------------------------------------------------------- IEEE 1364 $random (as in Icarus)
function vrandom(st) {
  let seed = st.seed | 0;
  if (seed === 0) seed = 259341593;
  seed = (Math.imul(69069, seed) + 1) | 0;
  st.seed = seed;
  const f = new Float32Array(1), u = new Uint32Array(f.buffer);
  u[0] = ((seed >>> 9) | 0x3f800000) >>> 0;
  let c = f[0];
  c = c + c * 0.00000011920928955078125;
  c = 4294967295 * (c - 1.0) - 2147483648;
  let r = (c + 2147483648.0) / 4294967295.0;
  r = r * 4294967296.0 - 2147483648.0;
  return (r >= 0 ? Math.trunc(r) : Math.trunc(r - 1)) | 0;
}
const rndMod = (st, n) => ((vrandom(st) & 0x7fffffff) >>> 0) % n;

// ---------------------------------------------------------------- tests and the gold model
const words = n => Math.ceil(n / 4);
function packBytes(bytes) {
  const w = [];
  for (let i = 0; i < bytes.length; i += 4) {
    let v = 0;
    for (let j = 0; j < 4; j++) v += (bytes[i + j] || 0) * 2 ** (8 * j);
    w.push(v);
  }
  return w;
}
function unpackBytes(ws, count) {
  const b = [];
  for (let p = 0; p < count; p++) b.push(Math.floor(ws[p >> 2] / 2 ** (8 * (p & 3))) & 255);
  return b;
}

// a .in test file (model/gold.py format) -> {tb, jobs}
function parseTest(text) {
  const tok = text.split(/\s+/).filter(x => x.length);
  const tb = { stallIn: [0, 1], stallOut: [0, 1], startDelay: 0, seedIn: 1, seedOut: 2 };
  const jobs = [];
  let i = 0, njobs = -1;
  while (i < tok.length) {
    const t = tok[i++];
    if (t === "stall_in") tb.stallIn = [+tok[i++], +tok[i++]];
    else if (t === "stall_out") tb.stallOut = [+tok[i++], +tok[i++]];
    else if (t === "start_delay") tb.startDelay = +tok[i++];
    else if (t === "seed") { tb.seedIn = +tok[i++]; tb.seedOut = +tok[i++]; }
    else if (t === "jobs") njobs = +tok[i++];
    else if (t === "job") {
      const N = +tok[i++], K = +tok[i++], M = +tok[i++], S = +tok[i++];
      const nin = words(K * K) + words(N * N), ws = [];
      for (let w = 0; w < nin; w++) ws.push(parseInt(tok[i++], 16));
      if (ws.some(v => !Number.isFinite(v))) throw new Error(`job ${jobs.length}: fewer than ${nin} input words`);
      const kw = words(K * K);
      jobs.push({ N, K, M, S, kernel: unpackBytes(ws.slice(0, kw), K * K), image: unpackBytes(ws.slice(kw), N * N) });
    } else throw new Error(`unknown word '${t}' in the test file`);
  }
  if (!jobs.length) throw new Error("no 'job' in the test file");
  if (njobs >= 0 && njobs !== jobs.length) throw new Error(`'jobs ${njobs}' but ${jobs.length} job lines`);
  return { tb, jobs };
}

function checkJob(j, n) {
  const e = m => { throw new Error(`job ${n}: ${m}`); };
  if (!(j.N >= 16 && j.N <= 64)) e("N must be 16 … 64");
  if (!(j.K >= 2 && j.K <= 16 && j.K <= j.N)) e("K must be 2 … 16 and K ≤ N");
  if (!(j.M >= 1 && j.M <= 255)) e("M must be 1 … 255");
  if (!(j.S >= 0 && j.S <= 31)) e("s must be 0 … 31");
  if (j.kernel.length !== j.K * j.K || j.image.length !== j.N * j.N) e("wrong data size");
}

// exact sums and rescaled outputs (row-major), as model/gold.py
function gold(j) {
  const { N, K, M, S } = j, No = N - K + 1, sums = new Array(No * No), out = new Array(No * No);
  for (let r = 0; r < No; r++)
    for (let c = 0; c < No; c++) {
      let a = 0;
      for (let i = 0; i < K; i++) {
        const row = (r + i) * N + c, kr = i * K;
        for (let u = 0; u < K; u++) a += j.image[row + u] * j.kernel[kr + u];
      }
      sums[r * No + c] = a;
      const p = a * M;                                              // < 2^32, exact in a double
      out[r * No + c] = Math.min(S === 0 ? p : Math.floor((p + 2 ** (S - 1)) / 2 ** S), 255);
    }
  return { No, sums, out, words: packBytes(out) };
}

// ---------------------------------------------------------------- the simulation
const RESET_CYCLES = 3;                              // rst_n = 0 for 3 rising edges, as in tb_conv_accel.v

// req = {jobs:[{N,K,M,S,kernel,image}], tb:{stallIn,stallOut,startDelay,seedIn,seedOut}, maxTrace}
function runBatch(D, req, progress) {
  const jobs = req.jobs, tb = req.tb;
  jobs.forEach(checkJob);
  const s = D.s;
  s.fill(0); s[1] = 1;
  const P = D.net.PORT;
  const fld = (b, lo, n) => { let v = 0; for (let i = lo + n - 1; i >= lo; i--) v = v * 2 + s[b[i]]; return v; };
  const get = name => fld(P[name], 0, P[name].length);
  const put = (b, v) => { for (let i = 0; i < b.length; i++) if (b[i] > 1) s[b[i]] = Math.floor(v / 2 ** i) & 1; };
  const set = (name, v) => put(P[name], v);

  // ---- SRAM macros
  const SR = D.net.SRAM;
  const mem = SR.map(m => new Uint32Array(m.words));
  const lat = SR.map(() => ({ a0: false, a1: false, csb0: 1, web0: 1, addr0: 0, din0: 0, wmask0: 0, csb1: 1, addr1: 0 }));
  const wlog = [], rlog = [];                      // [cycle, macro, addr, data, mask] / [cycle, macro, port, addr]
  let tracing = true, cycle = -RESET_CYCLES;
  function sramRise() {
    for (let i = 0; i < SR.length; i++) {
      const p = SR[i], l = lat[i];
      l.a0 = p.en0 === null || s[p.en0] === 1;
      l.a1 = p.en1 === null || s[p.en1] === 1;
      if (l.a0) {
        l.csb0 = s[p.csb0[0]]; l.web0 = p.web0 ? s[p.web0[0]] : 1;
        l.addr0 = fld(p.addr0, 0, p.addr0.length);
        l.din0 = p.din0 ? fld(p.din0, 0, 32) : 0; l.wmask0 = p.wmask0 ? fld(p.wmask0, 0, 4) : 0;
        if (tracing && !l.csb0) {
          if (!l.web0) wlog.push([cycle, i, l.addr0, l.din0, l.wmask0]);
          else rlog.push([cycle, i, 0, l.addr0]);
        }
      }
      if (l.a1) {
        l.csb1 = s[p.csb1[0]]; l.addr1 = fld(p.addr1, 0, p.addr1.length);
        if (tracing && !l.csb1) rlog.push([cycle, i, 1, l.addr1]);
      }
    }
  }
  function sramFall() {
    for (let i = 0; i < SR.length; i++) {
      const p = SR[i], l = lat[i], m = mem[i];
      if (l.a0) {
        if (!l.csb0 && !l.web0) {
          let v = m[l.addr0];
          for (let j = 0; j < 4; j++)
            if ((l.wmask0 >> j) & 1) v = (v & ~(255 << (8 * j))) | (l.din0 & (255 << (8 * j)));
          m[l.addr0] = v >>> 0;
        }
        if (p.dout0) put(p.dout0, (!l.csb0 && l.web0) ? m[l.addr0] : 0);
      }
      if (l.a1) put(p.dout1, !l.csb1 ? m[l.addr1] : 0);
      l.a0 = l.a1 = false;
    }
  }

  // ---- trace buffers
  const scal = D.net.PROBE.filter(p => !p.count), vec = D.net.PROBE.filter(p => p.count);
  const maxTrace = req.maxTrace || 60000;
  const CH = 2048;                                 // cycles per chunk
  const tr = { first: 0, n: 0, scal: {}, vec: {}, chunks: 0 };
  const sbuf = scal.map(() => []), vbuf = vec.map(() => []);
  function sample() {
    const k = tr.n, c = k % CH;
    if (c === 0) {
      scal.forEach((p, i) => sbuf[i].push(new Uint32Array(CH)));
      vec.forEach((p, i) => vbuf[i].push(p.width <= 8 ? new Uint8Array(CH * p.count) : new Uint32Array(CH * p.count)));
    }
    const ci = Math.floor(k / CH);
    for (let i = 0; i < scal.length; i++) sbuf[i][ci][c] = fld(scal[i].bits, 0, scal[i].bits.length);
    for (let i = 0; i < vec.length; i++) {
      const p = vec[i], a = vbuf[i][ci], o = c * p.count, w = p.width, b = p.bits;
      for (let e = 0; e < p.count; e++) a[o + e] = fld(b, e * w, w);
    }
    tr.n++;
  }

  // ---- testbench: the input thread (initial block of tb_conv_accel.v) as a generator
  const sIn = { seed: tb.seedIn | 0 }, sOut = { seed: tb.seedOut | 0 };
  const [pIn, lIn] = tb.stallIn, [pOut, lOut] = tb.stallOut, dStart = tb.startDelay | 0;
  const inw = [], base = [];
  jobs.forEach(j => { base.push(inw.length); inw.push(...packBytes(j.kernel), ...packBytes(j.image)); });
  let rst = 0;
  function* inputThread() {
    set("in_data", vrandom(sIn) >>> 0);
    yield "reset";                                   // #32 rst_n = 1
    yield "neg";
    for (let i = 0; i < jobs.length; i++) {
      const j = jobs[i];
      if (dStart > 0) { const n = rndMod(sIn, dStart + 1); for (let q = 0; q < n; q++) yield "neg"; }
      set("cfg_image_size", j.N); set("cfg_kernel_size", j.K); set("cfg_scale", j.M); set("cfg_shift", j.S);
      set("start", 1);
      yield "pos";
      while (get("ready") !== 1) yield "pos";
      yield "neg";
      set("start", 0);
      for (const port of ["cfg_image_size", "cfg_kernel_size", "cfg_scale", "cfg_shift"]) set(port, vrandom(sIn) >>> 0);
      const nin = words(j.K * j.K) + words(j.N * j.N);
      for (let w = 0; w < nin; w++) {
        if (pIn > 0 && rndMod(sIn, 100) < pIn) {
          set("in_valid", 0); set("in_data", vrandom(sIn) >>> 0);
          const n = 1 + rndMod(sIn, lIn);
          for (let q = 0; q < n; q++) yield "neg";
        }
        set("in_valid", 1); set("in_data", inw[base[i] + w]);
        yield "pos";
        while (get("in_ready") !== 1) yield "pos";
        yield "neg";
      }
      set("in_valid", 0); set("in_data", vrandom(sIn) >>> 0);
    }
    for (;;) yield "neg";
  }
  let stOut = 0;
  function outputThread() {                          // always @(negedge clk)
    if (stOut > 0) { set("out_ready", 0); stOut--; }
    else if (pOut > 0 && rndMod(sOut, 100) < pOut) { set("out_ready", 0); stOut = rndMod(sOut, lOut); }
    else set("out_ready", 1);
  }

  // ---- monitor (always @(posedge clk) of the testbench)
  const nj = jobs.length;
  const res = jobs.map(() => ({ accept: -1, done: -1, last: -1, words: [] }));
  const errors = [];
  let nAcc = 0, nDone = 0, oj = 0, held = false, heldData = 0, rstBad = false;
  const err = m => { if (errors.length < 20) errors.push(`cycle ${cycle}: ${m}`); };
  const ev = [];                                     // [cycle, kind, job]: accept / firstout / lastin / done
  let inCount = 0, curInJob = 0;
  const nin = jobs.map(j => words(j.K * j.K) + words(j.N * j.N));
  function monitor() {
    if (!rst) {
      if (!rstBad && (get("ready") || get("done") || get("in_ready") || get("out_valid"))) {
        rstBad = true; err("ready, done, in_ready and out_valid must be 0 during reset");
      }
      return;
    }
    if (get("start") && get("ready") === 1) { if (nAcc < nj) { res[nAcc].accept = cycle; ev.push([cycle, "accept", nAcc]); } nAcc++; }
    if (get("in_valid") && get("in_ready") === 1) {
      inCount++;
      if (curInJob < nj && inCount === nin[curInJob]) { ev.push([cycle, "lastin", curInJob]); curInJob++; inCount = 0; }
    }
    const ov = get("out_valid"), od = get("out_data");
    if (held && (ov !== 1 || od !== heldData)) err("out_valid lowered or out_data changed before the word was transferred");
    if (ov === 1 && get("out_ready")) {
      if (oj >= nj || oj >= nAcc) err("output word with no job waiting for it");
      else {
        if (!res[oj].words.length) ev.push([cycle, "firstout", oj]);
        res[oj].words.push(od);
        res[oj].last = cycle;
        if (res[oj].words.length === words(gs[oj].No * gs[oj].No)) oj++;
      }
    }
    held = ov === 1 && !get("out_ready");
    heldData = od;
    if (get("done") === 1) {
      if (nDone >= nj || nDone >= nAcc) err("done with no job running");
      else {
        const r = res[nDone];
        if (r.words.length !== words(gs[nDone].No * gs[nDone].No) || r.last >= cycle)
          err("done before the last output word of its job was transferred, or longer than one cycle");
        r.done = cycle;
        ev.push([cycle, "done", nDone]);
      }
      nDone++;
    }
  }

  // ---- main loop: rising edge (cycle c) at 10c-5 ns, falling edge at 10c ns
  const gs = jobs.map(gold);
  const thread = inputThread();
  let waitFor = thread.next().value;                 // "reset"
  const resume = () => { waitFor = thread.next().value; };
  set("rst_n", 0); set("start", 0); set("in_valid", 0); set("out_ready", 0);
  comb(); D.areset();
  let after = -1, idle = 0;
  const LIMIT = req.maxCycles || 3000000;
  function comb() { D.comb(); if (!rst) { D.areset(); D.comb(); } }
  const t0 = Date.now();
  for (;;) {
    // rising edge
    cycle++;
    if (rst && tracing) {                            // trace: cycles after reset, up to maxTrace
      if (tr.n === 0) tr.first = cycle;
      sample();
      if (tr.n >= maxTrace) tracing = false;
    }
    if (waitFor === "pos") resume();
    const before = nAcc + nDone + oj;
    monitor();
    sramRise();
    D.edge();
    if (!rst) D.areset();
    if (nDone >= nj && after < 0) after = 50;
    if (after >= 0 && --after < 0) break;
    idle = (nAcc + nDone + oj !== before || (get("in_valid") && get("in_ready"))) ? 0 : idle + 1;
    if (cycle > LIMIT || idle > 1000000) { err(`stopped: no done after ${cycle} cycles`); break; }
    // falling edge
    sramFall();
    outputThread();
    if (waitFor === "neg") resume();
    if (waitFor === "reset" && cycle === 0) { rst = 1; set("rst_n", 1); resume(); }
    comb();
    if (progress && (cycle & 1023) === 0) progress(cycle, nDone);
  }
  const simMs = Date.now() - t0;

  // ---- results
  const jobsOut = jobs.map((j, i) => {
    const g = gs[i], r = res[i];
    let bad = 0, firstBad = -1;
    for (let w = 0; w < g.words.length; w++)
      if (r.words[w] !== g.words[w]) { bad++; if (firstBad < 0) firstBad = w; }
    return { N: j.N, K: j.K, M: j.M, S: j.S, No: g.No, accept: r.accept, done: r.done,
             cycles: r.accept >= 0 && r.done >= 0 ? r.done - r.accept : -1, words: r.words, expWords: g.words,
             gold: g.out, sums: g.sums, bad, firstBad, pass: bad === 0 && r.words.length === g.words.length && r.done >= 0 };
  });
  const flat = a => { const n = a.length ? a.reduce((x, y) => x + y.length, 0) : 0; const o = new (a[0] ? a[0].constructor : Uint32Array)(n); let k = 0; for (const x of a) { o.set(x, k); k += x.length; } return o; };
  const trace = { first: tr.first, n: tr.n, scal: {}, vec: {} };
  scal.forEach((p, i) => { trace.scal[p.key] = flat(sbuf[i]).subarray(0, tr.n); });
  vec.forEach((p, i) => { trace.vec[p.key] = flat(vbuf[i]).subarray(0, tr.n * p.count); });
  const firstAcc = jobsOut.length ? jobsOut[0].accept : -1, lastDone = jobsOut.length ? jobsOut[jobsOut.length - 1].done : -1;
  return {
    jobs: jobsOut, errors, events: ev, cycles: cycle, simMs,
    batch: firstAcc >= 0 && lastDone >= 0 ? lastDone - firstAcc : -1,
    pass: errors.length === 0 && jobsOut.every(j => j.pass),
    trace, wlog, rlog, tb, mems: mem.map(m => m.length),
  };
}

// ---------------------------------------------------------------- many chips side by side (image lab)
// req = {N, K, rounds: [[{M, S, kernel, image}, ...], ...]}.  Round r is one job on every chip; the rounds run
// back to back without reset, like a host that streams job after job (no stalls).  All chips get the same N and
// K, so their control signals are equal; data, weights, M and s are free.  A net is W words of 32 bits, bit L
// of it = chip L.  The SRAMs are stored the same way (one bit column per chip), so a read or write copies
// whole nets; the addresses must be the same on every chip, which is checked in every access.
// Returns {rounds: [[pixels of job, ...], ...], done: [cycle of every round's done], accept, cycles, bad}:
// bad = output pixels that differ from the gold model.
function transpose32(a) {                            // a[i] bit j <-> a[j] bit i
  for (let j = 16, m = 0x0000ffff; j; j >>= 1, m ^= m << j)
    for (let k = 0; k < 32; k = ((k | j) + 1) & ~j) { const t = ((a[k] >>> j) ^ a[k | j]) & m; a[k | j] ^= t; a[k] ^= t << j; }
}
function runLanes(D, req, progress) {
  const { s, W, LANES } = D, P = D.net.PORT, SR = D.net.SRAM, { N, K, rounds } = req, ALL = 0xffffffff;
  s.fill(0); for (let i = 0; i < W; i++) s[W + i] = ALL;
  const No = N - K + 1, nk = words(K * K), nin = nk + words(N * N), nout = words(No * No);
  const all = (net, v) => { if (net > 1) for (let i = 0; i < W; i++) s[net * W + i] = v ? ALL : 0; };
  const same = net => { const v = s[net * W]; for (let i = 0; i < W; i++) if (s[net * W + i] !== v) throw new Error("the chips' control signals differ"); if (v !== 0 && v !== ALL) throw new Error("the chips' control signals differ"); return v ? 1 : 0; };
  const num = b => { let v = 0; for (let i = b.length - 1; i >= 0; i--) v = v * 2 + same(b[i]); return v; };
  const setAll = (name, v) => P[name].forEach((n, i) => all(n, Math.floor(v / 2 ** i) & 1));
  const tmp = new Uint32Array(32);
  function putLanes(bits, val) {                     // val(L) = the word of chip L
    for (let w = 0; w < W; w++) {
      for (let i = 0; i < 32; i++) tmp[i] = val(w * 32 + i);
      transpose32(tmp);
      for (let b = 0; b < bits.length; b++) if (bits[b] > 1) s[bits[b] * W + w] = tmp[b];
    }
  }
  function getLanes(bits, put) {
    for (let w = 0; w < W; w++) {
      for (let b = 0; b < 32; b++) tmp[b] = s[bits[b] * W + w];
      transpose32(tmp);
      for (let i = 0; i < 32; i++) put(w * 32 + i, tmp[i]);
    }
  }
  // jobs: a round with fewer jobs than chips repeats its first job on the free chips
  const R = rounds.map(r => { const j = Array.from({ length: LANES }, (_, L) => r[L < r.length ? L : 0]); return { n: r.length, j, w: r.map(x => Uint32Array.from([...packBytes(x.kernel), ...packBytes(x.image)])), out: r.map(() => new Uint32Array(nout)) }; });
  const mem = SR.map(m => new Uint32Array(m.words * 32 * W)), lat = SR.map(() => ({}));
  function sramRise() {
    SR.forEach((p, i) => {
      const l = lat[i];
      l.a0 = p.en0 === null || same(p.en0) === 1; l.a1 = p.en1 === null || same(p.en1) === 1;
      if (l.a0) {
        l.csb0 = same(p.csb0[0]); l.web0 = p.web0 ? same(p.web0[0]) : 1;
        if (!l.csb0) {
          l.addr0 = num(p.addr0);
          if (!l.web0) { l.mask = num(p.wmask0); l.din = l.din || new Uint32Array(32 * W); for (let b = 0; b < 32; b++) for (let w = 0; w < W; w++) l.din[b * W + w] = s[p.din0[b] * W + w]; }
        }
      }
      if (l.a1) { l.csb1 = same(p.csb1[0]); if (!l.csb1) l.addr1 = num(p.addr1); }
    });
  }
  function sramFall() {
    SR.forEach((p, i) => {
      const l = lat[i], m = mem[i], S = 32 * W;
      const read = (dout, on, a) => { for (let b = 0; b < 32; b++) if (dout[b] > 1) for (let w = 0; w < W; w++) s[dout[b] * W + w] = on ? m[a * S + b * W + w] : 0; };
      if (l.a0) {
        if (!l.csb0 && !l.web0) for (let b = 0; b < 32; b++) if ((l.mask >> (b >> 3)) & 1) for (let w = 0; w < W; w++) m[l.addr0 * S + b * W + w] = l.din[b * W + w];
        if (p.dout0) read(p.dout0, !l.csb0 && l.web0, l.addr0);
      }
      if (l.a1) read(p.dout1, !l.csb1, l.addr1);
    });
  }
  let rst = 0, cycle = -RESET_CYCLES;
  const comb = () => { D.comb(); if (!rst) { D.areset(); D.comb(); } };
  const startJob = r => { all(P.start[0], 1); setAll("cfg_image_size", N); setAll("cfg_kernel_size", K); putLanes(P.cfg_scale, L => R[r].j[L].M); putLanes(P.cfg_shift, L => R[r].j[L].S); };
  const driveWord = (r, k) => { all(P.in_valid[0], 1); putLanes(P.in_data, L => R[r].w[L < R[r].n ? L : 0][k]); };
  let ir = 0, iw = -1, or_ = 0, ow = 0, nd = 0;       // input round and word (-1: start raised), output round and word, dones
  const accept = [], done = [];
  comb(); D.areset();
  while (nd < R.length) {
    cycle++;
    if (cycle > 40000 * R.length) throw new Error("no done from the chip");
    const go = rst && ir < R.length, acc = go && iw < 0 && same(P.start[0]) && same(P.ready[0]);
    const took = go && iw >= 0 && same(P.in_ready[0]);
    if (acc) accept.push(cycle);
    if (rst && same(P.out_valid[0]) && or_ < R.length) {
      const o = R[or_]; getLanes(P.out_data, (L, v) => { if (L < o.n) o.out[L][ow] = v; });
      if (++ow === nout) { ow = 0; or_++; }
    }
    if (rst && same(P.done[0])) { done.push(cycle); nd++; }
    sramRise(); D.edge(); if (!rst) D.areset();
    sramFall();
    if (cycle === 0) { rst = 1; all(P.rst_n[0], 1); all(P.out_ready[0], 1); startJob(0); }
    if (acc) { all(P.start[0], 0); iw = 0; driveWord(ir, 0); }
    else if (took) {
      if (++iw < nin) driveWord(ir, iw);
      else { all(P.in_valid[0], 0); iw = -1; if (++ir < R.length) startJob(ir); }
    }
    comb();
    if (progress && (cycle & 255) === 0) progress(cycle, nd);
  }
  let bad = 0;
  const res = R.map((r, i) => r.out.map((o, L) => {
    const px = Uint8Array.from(unpackBytes(o, No * No));
    if (req.check !== false) { const g = gold({ N, K, ...rounds[i][L] }).out; for (let p = 0; p < px.length; p++) if (px[p] !== g[p]) bad++; }
    return px;
  }));
  return { rounds: res, accept, done, cycles: cycle, bad };
}

// ---------------------------------------------------------------- Web Worker entry
// messages: {text | jobs, tb, maxTrace} -> one traced run;  {lanes: {N, K, rounds}} -> many chips
if (typeof self !== "undefined" && typeof self.postMessage === "function" && typeof makeEngine !== "undefined") {
  const eng = {}, engine = wide => eng[wide] || (eng[wide] = makeEngine(wide));
  self.onmessage = e => {
    try {
      const q = e.data;
      if (q.lanes) {
        const D = engine(true), r = runLanes(D, q.lanes, (c, nd) => self.postMessage({ type: "progress", id: q.id, cycle: c, jobsDone: nd }));
        r.kind = D.kind;
        self.postMessage({ type: "done", id: q.id, result: r }, r.rounds.flat().map(x => x.buffer));
        return;
      }
      const D = engine(false);
      let req;
      if (q.text) { const t = parseTest(q.text); req = { jobs: t.jobs, tb: t.tb, maxTrace: q.maxTrace }; }
      else req = { jobs: q.jobs, tb: q.tb, maxTrace: q.maxTrace };
      const r = runBatch(D, req, (c, nd) => self.postMessage({ type: "progress", cycle: c, jobsDone: nd }));
      const tl = [];
      for (const k in r.trace.scal) tl.push(r.trace.scal[k].buffer);
      for (const k in r.trace.vec) tl.push(r.trace.vec[k].buffer);
      r.inputJobs = req.jobs;
      self.postMessage({ type: "done", result: r }, tl.filter((b, i, a) => a.indexOf(b) === i));
    } catch (err) {
      self.postMessage({ type: "error", msg: err && err.message ? err.message : String(err) });
    }
  };
}
if (typeof module !== "undefined") module.exports = { runBatch, runLanes, parseTest, gold, vrandom, packBytes, unpackBytes };
