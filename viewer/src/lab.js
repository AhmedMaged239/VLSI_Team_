// =====================================================================================================
// lab.js -- the image lab: a picture of any size through the simulated chip
// -----------------------------------------------------------------------------------------------------
// The picture is cut into 64 x 64 tiles that overlap by K-1 pixels (one job per tile, colour channel and
// kernel).  sim_core.js runLanes simulates all jobs on the gate netlist, 128 chips at once, in several
// workers; the outputs are joined, and filters that need a subtraction are finished here (post).
// The chip view replays one real job, recorded with the full trace, while the tiles appear.
// =====================================================================================================
"use strict";
// ================================================================ filters
const outer = a => a.flatMap(x => a.map(y => x * y));
const disc = (K, r2) => Array.from({ length: K * K }, (_, i) => { const y = Math.floor(i / K) - (K >> 1), x = i % K - (K >> 1); return x * x + y * y <= r2 ? 1 : 0; });
const gauss = (K, s) => { const c = (K - 1) / 2; return Array.from({ length: K * K }, (_, i) => Math.round(255 * Math.exp(-((Math.floor(i / K) - c) ** 2 + (i % K - c) ** 2) / (2 * s * s)))); };
const clamp = v => v < 0 ? 0 : v > 255 ? 255 : v;
const SX = [0, 0, 1, 0, 0, 2, 0, 0, 1], SXm = [1, 0, 0, 2, 0, 0, 1, 0, 0], SY = [0, 0, 0, 0, 0, 0, 1, 2, 1], SYm = [1, 2, 1, 0, 0, 0, 0, 0, 0];
const slope = (o, s, i) => Math.min(255, 1.5 * Math.hypot(o[0][i] - o[1][i], o[2][i] - o[3][i]));
const DG = [0, 0, 0, 0, 0, 1, 0, 1, 2], DGm = [2, 1, 0, 1, 0, 0, 0, 0, 0];                  // lower right, upper left
const direction = (o, s, i, c) => {                        // angle of the change -> hue, its strength -> brightness
  const x = o[0][i] - o[1][i], y = o[2][i] - o[3][i], h = (Math.atan2(y, x) / Math.PI + 1) % 1 * 6, k = (h + [0, 4, 2][c]) % 6;
  return Math.min(255, 2.5 * Math.hypot(x, y)) * clamp(255 * (Math.abs(k - 3) - 1)) / 255;
};
// kernels: list of weight sets.  ch "rgb": every kernel runs on red, green and blue; "y": on brightness only.
// post(o, src, i, c): value of pixel i, channel c, from the chip outputs o (default: the chip output itself)
const CARDS = [                                            // the filter cards, with the headings between them
  { group: "Photo" },
  { id: "blur", name: "Soft blur", short: "removes grain and noise", K: 5, ch: "rgb", ker: [outer([1, 4, 6, 4, 1])],
    does: "Mixes each pixel with its neighbours, the nearest ones the most (Gaussian weights).", used: "Cleaning noisy photos, and the first step before edge detection or shrinking a picture." },
  { id: "strong", name: "Strong blur", short: "smooth backgrounds", K: 15, ch: "rgb", ker: [gauss(15, 3.4)],
    does: "The same idea over a 15 × 15 window: 225 multiplications for every output pixel.", used: "Soft backgrounds behind text, glow effects, removing small details." },
  { id: "lens", name: "Lens blur", short: "out-of-focus look", K: 15, ch: "rgb", ker: [disc(15, 50)],
    does: "Averages a round disc of pixels, so bright points spread into circles.", used: "The out-of-focus look of a camera lens (bokeh), portrait mode." },
  { id: "motion", name: "Motion blur", short: "a feeling of speed", K: 15, ch: "rgb", ker: [Array.from({ length: 225 }, (_, i) => i % 15 + Math.floor(i / 15) === 14 ? 1 : 0)],
    does: "Averages 15 pixels along a diagonal line, as if the camera moved during the shot.", used: "Showing speed, and testing algorithms that remove camera shake." },
  { id: "sharpen", name: "Sharpen", short: "brings out detail", K: 5, ch: "rgb", ker: [outer([1, 4, 6, 4, 1])], pt: "original + 1.4 × (original − blur)",
    post: (o, s, i, c) => clamp(s[c][i] + 1.4 * (s[c][i] - o[c][i])),
    does: "The chip makes a blurred copy; what the blur removed is the fine detail, and it is added back stronger.", used: "Making text and edges crisp, after scanning or shrinking a photo (unsharp mask)." },
  { id: "clarity", name: "Clarity", short: "stronger local contrast", K: 15, ch: "rgb", ker: [gauss(15, 4)], pt: "original + 0.9 × (original − blur)", post: (o, s, i, c) => clamp(s[c][i] + .9 * (s[c][i] - o[c][i])),
    does: "Like sharpen, but with a wide blur: it lifts whole shapes and textures out of their surroundings, not only thin edges.", used: "The Clarity or Structure slider of photo editors, hazy pictures, X-ray and satellite images." },
  { id: "glow", name: "Glow", short: "bright areas shine", K: 15, ch: "rgb", ker: [gauss(15, 4)], pt: "original + the bright part of the blur", post: (o, s, i, c) => clamp(s[c][i] + Math.max(0, o[c][i] - 110) * .8 * (1 - s[c][i] / 400)),
    does: "Blurs the picture and adds only the bright part back, so light spreads over its surroundings.", used: "Bloom in video games and films, dreamy portraits, neon signs." },
  { id: "sketch", name: "Pencil sketch", short: "a drawing of the photo", K: 3, ch: "y", ker: [SX, SXm, SY, SYm], pt: "255 − edge strength", post: (o, s, i) => 255 - slope(o, s, i),
    does: "The same four edge jobs, shown as dark lines on white paper.", used: "Artistic effects, colouring pages." },
  { id: "emboss", name: "Emboss", short: "looks carved in stone", K: 3, ch: "y", ker: [[2, 1, 0, 1, 0, 0, 0, 0, 0], [0, 0, 0, 0, 0, 1, 0, 1, 2]], pt: "128 + 2 × (upper left − lower right)", post: (o, s, i) => clamp(128 + 2 * (o[0][i] - o[1][i])),
    does: "Subtracts the lower right side from the upper left side of every point, so slopes look lit from one corner.", used: "Relief effects, showing surface texture such as scratches or fabric." },
  { group: "Computer vision and AI" },
  { id: "edges", name: "Edge detection", short: "finds outlines", K: 3, ch: "y", ker: [SX, SXm, SY, SYm], pt: "√((right − left)² + (below − above)²) × 1.5", post: slope,
    does: "Compares the pixels on the two sides of every point, across and down (Sobel). Flat areas turn black, outlines white.", used: "The first step of finding objects: lane detection in cars, document scanning, robot vision." },
  { id: "direction", name: "Edge directions", short: "colour = angle", K: 3, ch: "y", ker: [SX, SXm, SY, SYm], pt: "angle of (right − left, below − above) → colour, its length → brightness", post: direction,
    does: "The same four jobs as edge detection, but the colour shows which way each outline runs: red for upright lines, cyan for flat ones, other colours for slopes.", used: "Finding people and reading digits (HOG features), fingerprints, straightening scanned pages." },
  { id: "scan", name: "Document scan", short: "clean black on white", K: 15, ch: "y", ker: [gauss(15, 5)], pt: "white where a pixel is about as bright as its surroundings, black where it is darker", post: (o, s, i) => clamp(1700 * ((s[3][i] + 1) / (o[0][i] + 1) - .78)),
    does: "Compares every pixel with the average around it, so shadows and uneven light disappear and the ink stays (adaptive threshold).", used: "Phone scanner apps, reading text (OCR), QR and bar codes. Try a photo of a page." },
  { id: "spots", name: "Spot finder", short: "finds dots and details", K: 15, ch: "y", ker: [gauss(15, 1.5), gauss(15, 3.2)], pt: "128 + 4 × (small blur − large blur)", post: (o, s, i) => clamp(128 + 4 * (o[0][i] - o[1][i])),
    does: "Subtracts a large blur from a small one, which keeps only details of one size: bright spots turn white, dark spots black (difference of Gaussians).", used: "Key points for panorama stitching (SIFT), counting cells under a microscope, finding stars." },
  { id: "cnn", name: "Neural network layer", short: "three feature maps", K: 3, ch: "y", ker: [SX, SXm, SY, SYm, DG, DGm], pt: "each pair subtracted, negative results set to 0 (ReLU); the three maps are shown as red, green and blue", post: (o, s, i, c) => clamp(3 * (o[2 * c][i] - o[2 * c + 1][i])),
    does: "Three filters look for a change to the right (red), downwards (green) and along the diagonal (blue), the way the first layer of a convolutional network does. Here the weights are set by hand; a real network learns them.", used: "Face unlock, object recognition, medical images: such networks stack many of these layers." },
  { id: "custom", name: "Your own", short: "type the weights", K: 3, ch: "rgb", ker: [Array(9).fill(1)],
    does: "Type any weights from 0 to 255. The scale is set so that the picture keeps its brightness.", used: "Trying out how convolution kernels work." },
], FILTERS = CARDS.filter(f => f.id);
const autoScale = w => { const sum = w.reduce((a, b) => a + b, 0); if (!sum) return { M: 1, S: 0 }; const S = Math.min(31, Math.floor(Math.log2(255.5 * sum))); return { M: Math.max(1, Math.min(255, Math.round(2 ** S / sum))), S }; };

// ================================================================ the picture
const LAB = { src: null, name: "", W: 0, H: 0, pl: null, f: FILTERS[0], tile: null, run: 0, res: null, m: null, anim: 0, custom: null };
function examplePicture() {                                // a lake at sunset, drawn here
  const c = document.createElement("canvas"), W = c.width = 1600, H = c.height = 1067, g = c.getContext("2d"), r = rng(5), hz = 640;
  const grad = (y0, y1, ...s) => { const G = g.createLinearGradient(0, y0, 0, y1); s.forEach((x, i) => G.addColorStop(i / (s.length - 1), x)); return G; };
  g.fillStyle = grad(0, hz, "#27418c", "#6f6bb5", "#e98a8f", "#ffd08a"); g.fillRect(0, 0, W, hz);
  const sun = g.createRadialGradient(1080, 520, 10, 1080, 520, 420); sun.addColorStop(0, "#fffbe0"); sun.addColorStop(.13, "#fff0b8"); sun.addColorStop(.15, "#ffdf9a99"); sun.addColorStop(1, "#ffcf8a00"); g.fillStyle = sun; g.fillRect(0, 0, W, hz);
  for (let i = 0; i < 26; i++) { g.fillStyle = `rgba(255,${190 + r(50)},${190 + r(50)},.16)`; const x = r(W), y = 90 + r(330); for (let q = 0; q < 6; q++) { g.beginPath(); g.ellipse(x + q * 34 - 90, y + r(16), 60 + r(50), 9 + r(12), 0, 0, 7); g.fill(); } }
  const ridge = (base, amp, step, a, b) => { g.fillStyle = grad(base - amp, hz, a, b); g.beginPath(); g.moveTo(0, hz); let y = base; const top = []; for (let x = 0; x < W + step; x += step) { y = Math.max(base - amp, Math.min(base + amp * .3, y + (r(200) - 100) / 100 * step * .75)); top.push([x, y]); g.lineTo(x, y); } g.lineTo(W, hz); g.fill(); return top; };
  ridge(470, 170, 26, "#7f78a8", "#c79aa6");
  const near = ridge(520, 120, 18, "#4b4f80", "#7d6d92");
  g.strokeStyle = "#ffffff55"; g.lineWidth = 3; for (const [x, y] of near) if (y < 465) { g.beginPath(); g.moveTo(x, y); g.lineTo(x + 9, y + 16 + r(26)); g.stroke(); }
  ridge(600, 45, 12, "#2c3a57", "#34405c");
  g.save(); g.translate(0, 2 * hz); g.scale(1, -1); g.globalAlpha = .75; g.drawImage(c, 0, 0, W, hz, 0, 0, W, hz); g.restore();          // the lake mirrors the sky
  g.fillStyle = grad(hz, H, "#1c2f5a44", "#0d1f45cc"); g.fillRect(0, hz, W, H - hz);
  for (let i = 0; i < 900; i++) { const y = hz + 4 + r(H - hz), d = (y - hz) / (H - hz); g.fillStyle = `rgba(255,${200 + r(55)},${170 + r(80)},${.05 + r(22) / 100})`; g.fillRect((i % 3 ? 1080 + (r(1000) - 500) * (.25 + d) : r(W)), y, 14 + d * 80 * r(100) / 100, 1.5 + 3 * d); }
  g.fillStyle = "#3a1f1c"; g.beginPath(); g.moveTo(560, 800); g.quadraticCurveTo(690, 868, 830, 796); g.lineTo(806, 842); g.quadraticCurveTo(690, 872, 586, 842); g.fill();                    // boat
  g.strokeStyle = "#2a1512"; g.lineWidth = 7; g.beginPath(); g.moveTo(690, 846); g.lineTo(690, 540); g.stroke();
  g.fillStyle = "#fff4e2"; g.beginPath(); g.moveTo(700, 552); g.quadraticCurveTo(826, 690, 812, 780); g.lineTo(700, 780); g.fill();
  g.fillStyle = "#d9383a"; g.beginPath(); g.moveTo(680, 580); g.quadraticCurveTo(600, 700, 588, 780); g.lineTo(680, 780); g.fill();
  g.fillStyle = "#ffffff"; g.font = "700 34px Segoe UI,system-ui,sans-serif"; g.fillStyle = "#23406f"; g.fillText("8×8", 718, 745);
  const pine = (x, y, h) => { g.fillStyle = "#101d2c"; g.fillRect(x - 5, y - 20, 10, 30); for (let q = 0; q < 9; q++) { const w = h * .05 + q * h * .028, yy = y - h + q * h * .105; g.beginPath(); g.moveTo(x, yy - h * .08); for (let s = 0; s <= 6; s++) g.lineTo(x - w + s * w / 3, yy + h * .09 + (s & 1 ? 0 : 9)); g.fill(); } };
  g.fillStyle = "#101d2c"; g.beginPath(); g.moveTo(0, 900); g.quadraticCurveTo(260, 905, 430, 1067); g.lineTo(0, 1067); g.fill();
  [[60, 930, 520], [165, 950, 400], [255, 985, 300], [330, 1020, 210], [1520, 1090, 460], [1410, 1100, 300]].forEach(a => pine(...a));
  for (let i = 0; i < 150; i++) { const x = r(420), y = 1067 - r(90); g.strokeStyle = i % 4 ? "#1d3242" : "#48566a"; g.lineWidth = 2; g.beginPath(); g.moveTo(x, y + 30); g.quadraticCurveTo(x + 6, y, x + r(24) - 6, y - 24 - r(34)); g.stroke(); }
  return c;
}
function setPicture(src, name) { LAB.src = src; LAB.name = name; LAB.tile = null; LAB.res = null; stopAnim(); LAB.run++; $("stage").hidden = true; $("labMsg").textContent = ""; $("labBar").style.width = "0"; $("lRun").disabled = false; preparePicture(); }
function preparePicture() {
  const s = LAB.src, sw = s.naturalWidth || s.width, sh = s.naturalHeight || s.height, long = Math.max(sw, sh);
  const q = long < 480 ? Math.min(4, 480 / long) : Math.min(1, +$("lSize").value / long);      // small pictures are enlarged, at most 4 times (more would wash out the edges)
  const W = LAB.W = Math.max(16, Math.round(sw * q)), H = LAB.H = Math.max(16, Math.round(sh * q)), c = LAB.pic = document.createElement("canvas"); c.width = W; c.height = H;
  const g = c.getContext("2d", { willReadFrequently: true }); g.fillStyle = "#fff"; g.fillRect(0, 0, W, H); g.imageSmoothingQuality = "high"; g.drawImage(s, 0, 0, W, H);
  const d = g.getImageData(0, 0, W, H).data, pl = LAB.pl = [0, 1, 2, 3].map(() => new Uint8Array(W * H));
  for (let i = 0; i < W * H; i++) { const r = pl[0][i] = d[4 * i], e = pl[1][i] = d[4 * i + 1], b = pl[2][i] = d[4 * i + 2]; pl[3][i] = Math.round(.299 * r + .587 * e + .114 * b); }
  LAB.at = LAB.tile || [W * .45, H * .62];
  $("srcSub").textContent = `${LAB.name}, ${W} × ${H} pixels${q !== 1 ? ` (${q > 1 ? "enlarged " : ""}from ${sw} × ${sh})` : ""}`;
  $("smallHint").hidden = long >= 300;
  $("smallHint").textContent = `This file has only ${sw} × ${sh} pixels, so the result will look soft. For a sharp result, use the original photo instead of a thumbnail.`;
  $("src").style.width = `min(100%, ${Math.round(560 * W / H)}px)`;                             // shown large, whatever its pixel size
  $("after").parentElement.style.width = `min(100%, ${(78 * W / H).toFixed(2)}vh)`;
  drawSource(); previews();
}
function plan(f = LAB.f) {                                 // tiles and jobs of the picture for a filter
  const K = f.K, No = 65 - K, nx = Math.ceil(LAB.W / No), ny = Math.ceil(LAB.H / No), pass = f.ker.flatMap(w => { const a = autoScale(w); return (f.ch === "rgb" ? [0, 1, 2] : [3]).map(ch => ({ ch, kernel: w, ...a })); });
  return { K, No, nx, ny, pass, off: (K - 1) >> 1, jobs: nx * ny * pass.length };
}
const tileAt = p => Math.min(p.ny - 1, Math.floor(LAB.at[1] / p.No)) * p.nx + Math.min(p.nx - 1, Math.floor(LAB.at[0] / p.No));
function drawSource() {
  const cv = $("src"), p = plan(), t = tileAt(p); cv.width = LAB.W; cv.height = LAB.H;
  const g = cv.getContext("2d"), x = t % p.nx * p.No - p.off, y = Math.floor(t / p.nx) * p.No - p.off, u = Math.max(LAB.W, LAB.H) / 420; g.drawImage(LAB.pic, 0, 0);
  g.lineWidth = u * 2.4; g.strokeStyle = "#fff"; g.strokeRect(x, y, 64, 64); g.lineWidth = u * 1.3; g.strokeStyle = P.acc; g.strokeRect(x, y, 64, 64);
  $("pick").title = "The red square is the 64 × 64 tile you will see inside the chip. Click to move it.";
}
$("src").onclick = e => { const r = $("src").getBoundingClientRect(); LAB.at = LAB.tile = [(e.clientX - r.left) / r.width * LAB.W, (e.clientY - r.top) / r.height * LAB.H]; drawSource(); };
const upMsg = (t, bad) => { $("upMsg").textContent = t; $("upMsg").className = "upmsg" + (bad ? " err" : ""); };
const PIC = /^image\/(jpeg|png|webp|gif|bmp|x-ms-bmp|avif)$/, PIC_EXT = /\.(jpe?g|png|webp|gif|bmp|avif)$/i;
function openFile(f) {                                     // only pictures that every browser can turn into pixels
  if (!f) return;
  if (!(f.type ? PIC.test(f.type) : PIC_EXT.test(f.name))) {
    upMsg(/hei[cf]/i.test(f.type + f.name) ? "This is an iPhone HEIC photo. Save it as JPG first, then upload it." : `“${f.name}” cannot be used here. Choose a JPG, PNG, WebP, GIF, BMP or AVIF picture.`, true); return;
  }
  const img = new Image(), url = URL.createObjectURL(f);
  img.onload = () => { setPicture(img, "your picture"); URL.revokeObjectURL(url); upMsg("✓ Your picture is ready. Pick a filter, then press “Run on the chip”."); };
  img.onerror = () => { URL.revokeObjectURL(url); upMsg(`“${f.name}” is damaged or is not really a picture. Try another one.`, true); };
  img.src = url;
}
$("choose").onclick = () => $("imgFile").click();
$("imgFile").onchange = e => { openFile(e.target.files[0]); e.target.value = ""; };
$("v-image-lab").ondragover = e => { e.preventDefault(); $("pick").classList.add("over"); };
$("v-image-lab").ondragleave = e => { if (!e.relatedTarget || !$("v-image-lab").contains(e.relatedTarget)) $("pick").classList.remove("over"); };
$("v-image-lab").ondrop = e => { e.preventDefault(); $("pick").classList.remove("over"); openFile(e.dataTransfer.files[0]); };
addEventListener("paste", e => { if (view() === "image-lab") { const f = [...e.clipboardData.files].find(x => x.type.startsWith("image/")); if (f) openFile(f); else if (e.clipboardData.files.length) openFile(e.clipboardData.files[0]); } });
$("lSize").onchange = () => { store("size", $("lSize").value); LAB.run++; stopAnim(); LAB.tile = null; $("stage").hidden = true; $("lRun").disabled = false; preparePicture(); };

// ================================================================ filter cards and explanation
$("filters").innerHTML = CARDS.map(f => f.group ? `<h4>${f.group}</h4>` : `<button data-f="${f.id}"><canvas width="210" height="140" id="pv_${f.id}"></canvas><b>${f.name}</b><span>${f.short}</span></button>`).join("");
$("filters").onclick = e => { const b = e.target.closest("button"); if (b) setFilter(b.dataset.f); };
function setFilter(id) {
  LAB.f = FILTERS.find(f => f.id === id) || FILTERS[0]; store("filter", LAB.f.id);
  document.querySelectorAll("#filters button").forEach(b => { b.classList.toggle("on", b.dataset.f === LAB.f.id); b.setAttribute("aria-pressed", b.dataset.f === LAB.f.id); });
  explain(); if (LAB.pic) drawSource();
}
function explain() {
  const f = LAB.f, a = autoScale(f.ker[0]), cust = f.id === "custom", max = Math.max(1, ...f.ker.flat()), cell = f.K > 8 ? 20 : f.K > 3 ? 32 : 40;
  $("fName").textContent = f.name;
  const rows = [["What it does", f.does], ["Used for", f.used], ["On the chip", `${f.K} × ${f.K} weights${f.ker.length > 1 ? `, ${f.ker.length} kernels` : ""}, ${f.K * f.K} multiplications per output pixel. Output = sum × ${a.M} / 2^${a.S}, rounded, at most 255.`],
    ["On the page", f.post ? `Final step: ${f.pt}. The chip's weights cannot be negative, so the subtraction happens here.` : "Nothing: the picture you see is the chip's output, tiles joined."],
    ["Jobs", ""]];
  $("fTxt").innerHTML = rows.map(([x, y]) => `<dt>${x}</dt><dd${x === "Jobs" ? ' id="fJobs"' : ""}>${esc(y)}</dd>`).join("");
  $("kers").innerHTML = f.ker.map((w, q) => `<div class="ker">${f.ker.length > 1 ? `kernel ${q + 1}` : cust ? `<label class="row" style="flex-direction:row">weights, size <select id="cuK">${[2, 3, 4, 5, 6, 7, 8, 9].map(k => `<option ${k === f.K ? "selected" : ""}>${k}</option>`).join("")}</select></label>` : `the ${f.K} × ${f.K} weights`}
    <div class="kg" style="grid-template-columns:repeat(${f.K},${cust ? 44 : f.ker.length > 1 && f.K < 9 ? 30 : cell}px)">${w.map(v => cust ? `<input type="number" min="0" max="255" value="${v}" aria-label="weight">` : `<i style="background:rgba(224,49,49,${v ? .08 + .8 * v / max : .03});color:${v / max > .6 ? "#fff" : P.ink}">${v || f.K < 9 ? v : ""}</i>`).join("")}</div></div>`).join("");
  jobsText();
  if (cust) {
    $("cuK").onchange = e => { f.K = +e.target.value; f.ker = [Array(f.K * f.K).fill(1)]; explain(); preview(f); drawSource(); };
    $("kers").querySelector(".kg").oninput = () => { f.ker = [[...$("kers").querySelectorAll("input")].map(i => Math.max(0, Math.min(255, Math.round(+i.value) || 0)))]; const b = autoScale(f.ker[0]); $("fTxt").querySelectorAll("dd")[2].textContent = `${f.K} × ${f.K} weights, ${f.K * f.K} multiplications per output pixel. Output = sum × ${b.M} / 2^${b.S}, rounded, at most 255.`; preview(f); };
  }
}
function jobsText() { if (!LAB.pic) return; const p = plan(); $("fJobs").textContent = `${fmt(p.nx * p.ny)} tile${p.nx * p.ny > 1 ? "s" : ""} × ${p.pass.length} ${LAB.f.ch === "rgb" ? "colours" : "kernels"} = ${fmt(p.jobs)} jobs of 64 × 64 pixels, each giving ${p.No} × ${p.No}.`; }
function preview(f) {                                      // the same arithmetic in plain JavaScript, on a small cut-out
  const { W, H, pl } = LAB, cv = $("pv_" + f.id), w = cv.width = Math.max(3, Math.floor(Math.min(210, W, H * 1.5))), h = cv.height = Math.round(w / 1.5), p = plan(f), x0 = Math.round(Math.max(0, Math.min(W - w, W * .43 - w / 2))), y0 = Math.round(Math.max(0, Math.min(H - h, H * .66 - h / 2)));
  const outs = p.pass.map(q => {
    const o = new Uint8Array(w * h), nz = []; q.kernel.forEach((v, i) => { if (v) nz.push([Math.floor(i / f.K) - p.off, i % f.K - p.off, v]); });
    for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) { let a = 0; for (const [dy, dx, v] of nz) a += v * pl[q.ch][Math.max(0, Math.min(H - 1, y0 + y + dy)) * W + Math.max(0, Math.min(W - 1, x0 + x + dx))]; o[y * w + x] = quant(a, q.M, q.S); }
    return o;
  });
  const src = [0, 1, 2, 3].map(c => { const o = new Uint8Array(w * h); for (let y = 0; y < h; y++) for (let x = 0; x < w; x++) o[y * w + x] = pl[c][Math.min(H - 1, y0 + y) * W + Math.min(W - 1, x0 + x)]; return o; });
  cv.getContext("2d").putImageData(finish(f, outs, src, w, h), 0, 0);
}
function previews() { const me = LAB.pic; jobsText(); FILTERS.forEach((f, i) => setTimeout(() => { if (LAB.pic === me) preview(f); }, 20 * i)); }
function finish(f, outs, src, W, H) {                      // chip outputs -> picture
  const id = new ImageData(W, H), d = id.data, rgb = f.ch === "rgb";
  for (let i = 0; i < W * H; i++) {
    for (let c = 0; c < 3; c++) d[4 * i + c] = f.post ? f.post(outs, src, i, c) : outs[rgb ? c : 0][i];
    d[4 * i + 3] = 255;
  }
  return id;
}

// ================================================================ run every job on the gates
const pools = {};
function pool(d) {                                         // several workers, each a 128-chip simulator
  for (const x in pools) if (x !== d) { pools[x].forEach(w => w.stop()); delete pools[x]; }
  if (!pools[d]) pools[d] = Array.from({ length: Math.max(1, Math.min(5, (navigator.hardwareConcurrency || 4) - 2)) }, () => newWorker(d));
  return pools[d];
}
function labDesign() { $("labMsg").className = "hint"; $("labMsg").textContent = `Now using the ${META[design].info.title.toLowerCase()}. Run again to compare the times.`; }
$("lRun").onclick = async () => {
  const me = ++LAB.run, d = design, f = { ...LAB.f, ker: LAB.f.ker.map(x => x.slice()) }, p = plan(f), { W, H, pl } = LAB, K = p.K, LN = WASM ? 128 : 32, t0 = performance.now();
  stopAnim(); $("lRun").disabled = true; $("labMsg").className = "hint"; $("labBar").style.width = "2%"; $("stage").hidden = true;
  const say = t => { if (me === LAB.run) $("labMsg").textContent = t; };
  say("Starting the simulated chips …");
  const cut = (t, q) => { const o = new Uint8Array(4096), x0 = t % p.nx * p.No - p.off, y0 = Math.floor(t / p.nx) * p.No - p.off, s = pl[q.ch]; for (let y = 0; y < 64; y++) { const r = Math.max(0, Math.min(H - 1, y0 + y)) * W; for (let x = 0; x < 64; x++) o[y * 64 + x] = s[r + Math.max(0, Math.min(W - 1, x0 + x))]; } return o; };
  const job = i => { const q = p.pass[i % p.pass.length]; return { M: q.M, S: q.S, kernel: q.kernel, image: cut(Math.floor(i / p.pass.length), q) }; };
  // rounds of up to 128 jobs; at least two rounds in one worker, to measure the job-to-job interval
  const size = Math.min(LN, Math.max(1, Math.ceil(p.jobs / 2))), nr = Math.ceil(p.jobs / size), ws = pool(d);
  if (ws.some(w => w.busy)) { ws.forEach(w => w.stop()); delete pools[d]; }
  const wk = pool(d), nt = Math.max(1, Math.min(wk.length, nr >> 1)), prog = Array(nt).fill(0), outs = p.pass.map(() => new Uint8Array(W * H));
  let bad = 0, timing = null, kind = "";
  try {
    const tIdx = tileAt(p), pi = f.ch === "rgb" ? 1 : 0, q0 = p.pass[pi];
    const traced = simulate(d, { jobs: [{ N: 64, K, M: q0.M, S: q0.S, kernel: q0.kernel, image: Array.from(cut(tIdx, q0)) }], tb: { stallIn: [0, 1], stallOut: [0, 1], startDelay: 0, seedIn: 1, seedOut: 2 }, maxTrace: 60000 });
    traced.catch(() => {});
    await Promise.all(prog.map(async (_, w) => {
      const r0 = Math.floor(w * nr / nt), r1 = Math.floor((w + 1) * nr / nt), rounds = [];
      for (let r = r0; r < r1; r++) rounds.push(Array.from({ length: Math.min(size, p.jobs - r * size) }, (_, i) => job(r * size + i)));
      const est = 1100 + Math.max(1000, Math.ceil(p.No / 8) ** 2 * K * Math.max(6, K + (K & 1)));
      const R = await wk[w].run({ lanes: { N: 64, K, rounds } }, c => { if (me !== LAB.run) return; prog[w] = Math.min(.98, c / (est * rounds.length)); const s = prog.reduce((a, b) => a + b, 0) / nt; $("labBar").style.width = 2 + 98 * s + "%"; say(`${fmt(p.jobs)} jobs on the gates, ${Math.round(100 * s)} % …`); });
      if (me !== LAB.run) return;
      prog[w] = 1; bad += R.bad; kind = R.kind;
      if (w === 0) timing = { first: R.done[0] - R.accept[0], next: R.done.length > 1 ? R.done[R.done.length - 1] - R.done[R.done.length - 2] : 0 };
      R.rounds.forEach((jobs, r) => jobs.forEach((px, i) => {
        const n = (r0 + r) * size + i, t = Math.floor(n / p.pass.length), o = outs[n % p.pass.length], x0 = t % p.nx * p.No, y0 = Math.floor(t / p.nx) * p.No;
        for (let y = 0; y < p.No && y0 + y < H; y++) o.set(px.subarray(y * p.No, y * p.No + Math.min(p.No, W - x0)), (y0 + y) * W + x0);
      }));
    }));
    if (me !== LAB.run) return;
    const T = await traced; if (me !== LAB.run) return;
    const cyc = timing.first + (p.jobs - 1) * timing.next, info = META[d].info, ms = cyc * info.clock_ns / 1e6, macs = p.jobs * p.No * p.No * K * K;
    LAB.m = makeRun(T, d, `image lab: ${f.name}, one tile`);
    const pic = document.createElement("canvas"); pic.width = W; pic.height = H; pic.getContext("2d").putImageData(finish(f, outs, pl, W, H), 0, 0);
    LAB.res = { pic, f, p, tIdx, d, before: LAB.pic };
    $("labBar").style.width = "100%"; $("lRun").disabled = false;
    say(`${fmt(p.jobs)} jobs simulated in ${((performance.now() - t0) / 1000).toFixed(1)} s (${kind}).`);
    $("lFigs").innerHTML = [[bad ? fmt(bad) : "PASS", bad ? "pixels differ from the gold model" : `all ${fmt(p.jobs * p.No * p.No)} job output pixels equal the gold model`, bad ? "bad" : "ok"], [fmt(cyc), `chip cycles for ${fmt(p.jobs)} jobs, one after another`],
      [ms < 1 ? (ms * 1000).toFixed(0) + " µs" : ms < 10 ? ms.toFixed(2) + " ms" : ms.toFixed(1) + " ms", `on the real chip at ${info.clock_ns} ns: ${ms < 1000 ? fmt(Math.floor(1000 / ms)) + " pictures per second" : "one picture"}`], [macs < 1e7 ? fmt(macs) : fmt(Math.round(macs / 1e6)) + " M", "multiply-accumulates"], [ms * info.power_mw < 1000 ? (ms * info.power_mw).toFixed(ms * info.power_mw < 10 ? 2 : 0) + " µJ" : (ms * info.power_mw / 1000).toFixed(2) + " mJ", `energy at ${info.power_mw} mW`]]
      .map(([b, s, c]) => `<div class="${c || ""}"><b>${b}</b><span>${esc(s)}</span></div>`).join("");
    startAnim();
  } catch (e) { if (me === LAB.run) { $("labMsg").textContent = e.message; $("labMsg").className = "hint err"; $("lRun").disabled = false; } }
};

// ================================================================ the chip view: plays by itself until the output is complete
function stopAnim() { cancelAnimationFrame(LAB.anim); clearTimeout(LAB.wait); LAB.anim = LAB.wait = 0; }
function startAnim() {
  const { pic, f, p, tIdx, before } = LAB.res, m = LAB.m, A = $("after"), B = $("before"), W = pic.width, H = pic.height;
  stopAnim(); $("stage").hidden = false; $("stage").classList.remove("done"); $("resBtns").hidden = $("lFigs").hidden = true;
  for (const e of [B, $("cmpL"), $("cmpR"), $("tagA"), $("tagB")]) e.hidden = true;
  A.width = B.width = W; A.height = B.height = H; B.getContext("2d").drawImage(before, 0, 0);
  const g = A.getContext("2d"); g.drawImage(before, 0, 0); g.fillStyle = "#ffffffb0"; g.fillRect(0, 0, W, H);
  if (calm.matches) return endAnim();
  $("tSub").textContent = `the job of the marked tile, ${f.ch === "rgb" ? "green channel" : "kernel 1"}, slowed down about ${fmt(Math.round(14 / (m.n * META[m.d].info.clock_ns * 1e-9) / 1000) * 1000)} times`;
  $("tOutSub").textContent = f.ker.length > 1 ? `Output: kernel 1 of ${f.ker.length}, before combining` : f.post ? "Output, before the final step" : "Output: green channel";
  $("stage").scrollIntoView({ behavior: "smooth", block: "start" });
  const n = p.nx * p.ny, end = Math.min(m.n - 1, m.R.jobs[0].done - m.R.trace.first + 1), ms = 9000 + Math.min(6000, end), hot = p.No; let t0 = 0, shown = 0, lastText = 0;
  const step = t => {
    if (!t0) t0 = t;
    const u = Math.min(1, (t - t0) / ms), k = Math.floor(u * end), upTo = Math.floor(u * n);
    for (; shown < upTo; shown++) { const x = shown % p.nx * p.No, y = Math.floor(shown / p.nx) * p.No; g.drawImage(pic, x, y, hot, hot, x, y, hot, hot); }
    drawArray($("tArr"), m, k, -1); drawImgMem($("tImg"), m, k); drawOutImg($("tOut"), m, k, 0);
    $("tBar").style.width = u * 100 + "%"; $("resSub").textContent = `tile ${fmt(Math.min(n, shown + 1))} of ${fmt(n)}`;
    if (t - lastText > 450) { lastText = t; const L = events(m, k); $("tNow").innerHTML = `<b>cycle ${fmt(m.cyc(k))}</b> ` + (L.length ? L.slice(-2).map(([w, x]) => `<span class="who" style="background:${WHO[w]}">${w}</span>${esc(x)}`).join("<br>") : ""); }
    if (u < 1) LAB.anim = requestAnimationFrame(step); else LAB.wait = setTimeout(endAnim, 700);
  };
  LAB.anim = requestAnimationFrame(step);
}
function endAnim() {
  stopAnim(); const { pic, f } = LAB.res;
  $("after").getContext("2d").drawImage(pic, 0, 0);
  $("stage").classList.add("done"); $("resBtns").hidden = $("lFigs").hidden = false;
  for (const e of [$("before"), $("cmpL"), $("cmpR"), $("tagA"), $("tagB")]) e.hidden = false;
  $("resSub").textContent = `${f.name}, ${pic.width} × ${pic.height} pixels; drag the line to compare`;
  $("cmpR").value = 500; compare();
}
function compare() { const v = $("cmpR").value / 10; $("cmpL").style.left = v + "%"; $("before").style.clipPath = `inset(0 ${100 - v}% 0 0)`; $("tagB").style.opacity = v > 12 ? 1 : 0; $("tagA").style.opacity = v < 88 ? 1 : 0; }
$("cmpR").oninput = compare;
$("tSkip").onclick = endAnim;
$("lReplay").onclick = startAnim;
$("lOpen").onclick = () => { stopAnim(); runNo++; customReq = null; selected = ""; markTest(); location.hash = "#simulate"; load(LAB.m); setDesign(LAB.m.d); $("runMsg").className = "hint"; $("runMsg").textContent = LAB.m.title; $("res").scrollIntoView(); };
if (self !== top) { $("lSave").hidden = true; $("saveHint").textContent = "To keep the picture, right-click it and choose “Save image as”."; }
$("lSave").onclick = () => LAB.res.pic.toBlob(b => { const a = document.createElement("a"); a.href = URL.createObjectURL(b); a.download = `conv_accel_${LAB.res.f.id}.png`; a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 5000); });

function labInit() {
  if (LAB.src) return;
  if (!WASM) $("lSize").value = "480";                      // the JavaScript engine is about 50 times slower
  if ([...$("lSize").options].some(o => o.value === recall("size"))) $("lSize").value = recall("size");
  setFilter(recall("filter") || "blur"); setPicture(examplePicture(), "example picture");
}

// ================================================================ start
setDesign(recall("design") === "overlapped" ? "overlapped" : "main");
if (!TESTS.find(t => t.id === selected)) selected = "p1";
markTest(); showView();
