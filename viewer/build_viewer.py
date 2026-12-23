#!/usr/bin/env python3
"""build_viewer.py -- build the conv_accel chip viewer: ONE self-contained HTML page.

usage (from the repository root, outside the LibreLane nix-shell):
    python3 viewer/build_viewer.py [out.html] [--keep-json DIR]

    out.html     default viewer/conv_accel_viewer.html
    --keep-json  keep (and reuse, if present) the Yosys netlists net_main.json / net_overlapped.json in DIR

What it does
  1. Yosys turns each design into a flat gate netlist (AND/OR/XOR/MUX ... + flip-flops):
       main        rtl/files.f            (p5n, 85 clock gates)
       overlapped  rtl/files_overlapped.f (bonus version, two job slots)
     The SRAM macros stay black boxes.  Every named wire is kept, so the viewer can show internal signals.
  2. Clock gates: ca_icg is read as a black box.  A flip-flop or SRAM port clocked by the gated clock of
     ca_icg(clk, en) is turned into a flip-flop / port on clk with the extra enable 'en'.  This is exactly
     what the gate does (gclk = clk & en latched while clk is low: a whole clock pulse when en = 1 just
     before the rising edge, none when en = 0), so the cycle behaviour is unchanged.
  3. Each netlist is written as a list of gates in topological order.  In the browser,
     viewer/src/gate_engine.js turns the list into WebAssembly (one instruction group per gate).
  4. viewer/src/sim_core.js (testbench twin of tb/tb_conv_accel.v, PDK SRAM models, gold model, trace
     recorder) and viewer/src/app.html (the user interface) are put together with both netlists, the
     public tests and a set of team tests into one page that works offline.

Check the simulator against Icarus after any RTL change:
    node viewer/check_sim.js [viewer/conv_accel_viewer.html]
"""
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
HERE = os.path.dirname(os.path.abspath(__file__))
YOSYS = os.environ.get("YOSYS") or shutil.which("yosys") or ""
if not YOSYS:                                         # LibreLane's Yosys in the nix store
    import glob
    c = sorted(glob.glob("/nix/store/*-yosys-0.*/bin/yosys"))
    YOSYS = c[-1] if c else "yosys"

# ======================================================================================================
# The two designs and what the viewer records of each (key, group, net, description)
#   scalar probes: up to 32 bits, one number per cycle
#   vector probes (key starts with '@'): 'count' elements of 'width' bits each, one array per cycle
# ======================================================================================================
COMMON_PORTS = [
    ("start", "Ports", "start", "testbench asks for a new job (held until accepted)"),
    ("ready", "Ports", "ready", "the accelerator can accept a job now"),
    ("done", "Ports", "done", "one-cycle pulse after the last output word of a job"),
    ("cfg_image_size", "Ports", "cfg_image_size", "N, sampled at accept"),
    ("cfg_kernel_size", "Ports", "cfg_kernel_size", "K, sampled at accept"),
    ("cfg_scale", "Ports", "cfg_scale", "M, sampled at accept"),
    ("cfg_shift", "Ports", "cfg_shift", "s, sampled at accept"),
    ("in_valid", "Ports", "in_valid", "input word offered"),
    ("in_ready", "Ports", "in_ready", "input word taken this cycle if in_valid = 1"),
    ("in_data", "Ports", "in_data", "input word (4 bytes; kernel words, then image words)"),
    ("out_valid", "Ports", "out_valid", "output word offered"),
    ("out_ready", "Ports", "out_ready", "testbench takes the output word"),
    ("out_data", "Ports", "out_data", "output word (4 output pixels, row-major)"),
]


def array_probes(pixel_used):
    """the 8x8 array: per-PE vectors (64 elements, PE i = row i/8, column i%8)"""
    pe = lambda f: [f"u_array.g_row[{i // 8}].g_col[{i % 8}].u_pe.{f}" for i in range(64)]
    return [
        ("@pe_valid", "Array", "u_array.v_bus", "PE does a MAC this cycle (valid_out)", 1, 64),
        ("@pe_first", "Array", "u_array.f_bus", "first MAC of a tile: the sum restarts", 1, 64),
        ("@pe_last", "Array", "u_array.l_bus", "last MAC of a tile: the sum is parked in result", 1, 64),
        ("@pe_chain", "Array", "u_array.ch_bus", "the weight's pixel is on chain B (else A)", 1, 64),
        ("@pe_weight", "Array", "u_array.w_bus", "weight register (moves down one row per cycle)", 8, 64),
        ("@pe_pixA", "Array", "u_array.p_bus", "pixel register of chain A (moves left one column per cycle)", 8, 64),
        ("@pe_pixB", "Array", "u_array.pb_bus", "pixel register of chain B (moves left one column per cycle)", 8, 64),
        ("@pe_mult", "Array", pe(pixel_used), "pixel the multiplier uses this cycle", 8, 64),
        ("@pe_acc", "Array", pe("acc"), "running sum of the PE's output pixel", 24, 64),
        ("@pe_result", "Array", "u_array.res_bus", "finished sum (parked, then drained down)", 24, 64),
        ("@row_shift", "Array", "u_array.row_shift", "drain: this array row takes the result of the row above", 1, 8),
        ("@result_row", "Array", "u_array.result_row", "array exit: the 8 sums leaving row 7", 24, 8),
        ("@laneA", "Loader", "u_array.pixels_to_array", "pixel lane r of chain A, into PE(r,7)", 8, 8),
        ("@laneB", "Loader", "u_array.pixels_b_to_array", "pixel lane r of chain B, into PE(r,7)", 8, 8),
        ("result_row_valid", "Array", "u_array.result_row_valid", "an array row leaves through row 7 this cycle"),
        ("dr_active", "Array", "u_array.dr_active", "drain in progress"),
        ("weight_valid", "Loader", "u_array.weight_valid", "a weight enters array row 0"),
        ("weight_to_array", "Loader", "u_array.weight_to_array", "the weight entering row 0"),
        ("weight_chain", "Loader", "u_array.weight_chain", "its pixel is on chain B"),
        ("weight_first", "Loader", "u_array.weight_first", "first weight of a tile"),
        ("weight_last", "Loader", "u_array.weight_last", "last weight of a tile"),
    ]


DESIGNS = {
    "main": {
        "title": "Main design (p5n)",
        "filelist": "rtl/files.f",
        "clock_ns": 10.486, "power_mw": 25.92, "area_mm2": 1.812,
        "srams": [("IMG0", "g_img[0].u_img", 256), ("IMG1", "g_img[1].u_img", 256),
                  ("IMG2", "g_img[2].u_img", 256), ("IMG3", "g_img[3].u_img", 256), ("AUX", "u_aux", 512)],
        "probes": COMMON_PORTS + array_probes("psel") + [
            ("job_running", "Controller", "u_controller.job_running", "a job is in the accelerator"),
            ("job_accept", "Controller", "u_controller.job_accept", "start and ready: the job is accepted"),
            ("N", "Controller", "u_controller.latched_image_size_N", "N of the job (latched at accept)"),
            ("K", "Controller", "u_controller.kernel_size", "K of the job"),
            ("No", "Controller", "u_controller.output_size", "No = N-K+1"),
            ("R0", "Controller", "u_controller.tile_row_origin", "tile origin row R0 of the stream being issued"),
            ("C0", "Controller", "u_controller.tile_col_origin", "tile origin column C0"),
            ("kernel_row", "Controller", "u_controller.kernel_row", "kernel row i of the stream being issued"),
            ("period", "Controller", "u_controller.period", "P: a new stream every P cycles (two chains)"),
            ("packed_tile", "Controller", "u_controller.packed_tile", "C2 packed last band (No mod 8 = 1): one tile computes the whole row"),
            ("last_col_tile", "Controller", "u_controller.last_col_tile", "C3 short last-column tile"),
            ("a_valid", "Controller", "u_controller.a_valid", "stream step on chain A"),
            ("a_row", "Controller", "u_controller.a_row", "chain A: image row of the step"),
            ("a_col", "Controller", "u_controller.a_col", "chain A: image column of the step"),
            ("b_valid", "Controller", "u_controller.b_valid", "stream step on chain B"),
            ("b_row", "Controller", "u_controller.b_row", "chain B: image row of the step"),
            ("b_col", "Controller", "u_controller.b_col", "chain B: image column of the step"),
            ("w_valid", "Controller", "u_controller.w_valid", "the step carries a weight"),
            ("w_index", "Controller", "u_controller.w_index", "weight index i*K+u"),
            ("image_rows_stored", "Controller", "u_controller.image_rows_stored", "image rows already in the banks"),
            ("row_need", "Controller", "u_controller.row_need", "C1: rows the next stream needs"),
            ("row_ok", "Controller", "u_controller.row_ok", "C1: the next stream's rows are stored"),
            ("half_in_use", "Controller", "u_controller.half_in_use", "output band halves A/B being filled or read"),
            ("band_ready", "Controller", "u_controller.band_ready", "band half finished, the output side may read it"),
            ("all_tiles_issued", "Controller", "u_controller.all_tiles_issued", "every stream of the job is issued"),
            ("in_xfer", "Input side", "u_in.xfer", "input word transferred"),
            ("in_kphase", "Input side", "u_in.kphase", "kernel words phase"),
            ("in_row", "Input side", "u_in.RowOfPixel", "image row of the next pixel"),
            ("in_col", "Input side", "u_in.ColOfPixel", "image column of the next pixel"),
            ("in_rows_done", "Input side", "u_in.rows_done", "complete image rows written"),
            ("in_kernel_done", "Input side", "u_in.kernel_done", "kernel stored"),
            ("in_asm_v", "Input side", "u_in.assemblyReg_v", "assembly register holds bytes"),
            ("in_asm_data", "Input side", "u_in.assemblyReg_data", "assembly register (re-aligns rows to words)"),
            ("in_q0v", "Input side", "u_in.q0_valid", "write queue entry 0 full"),
            ("in_q1v", "Input side", "u_in.q1_valid", "write queue entry 1 full"),
            ("ld_p1_en", "Loader", "u_loader.loader_port1_read_enable", "bank read on port 1 (one bit per bank)"),
            ("ld_p0_en", "Loader", "u_loader.loader_port0_read_enable", "second bank read on port 0"),
            ("ld_need", "Loader", "u_loader.l_need", "lanes that need a new SRAM word (A 0..7, B 8..15)"),
            ("ld_ok", "Loader", "u_loader.l_ok", "lanes inside the image"),
            ("ld_wread", "Loader", "u_loader.weight_read_enable", "weight word read from AUX"),
            ("ld_active", "Loader", "u_loader.pixels_active", "pixel window open (clock gate of the array pixel registers)"),
            ("os_r0", "Output stage", "u_out_stage.cur_r0", "tile row origin of the results arriving"),
            ("os_c0", "Output stage", "u_out_stage.cur_c0", "tile column origin"),
            ("os_we", "Output stage", "u_out_stage.aux_we", "quantised word written to AUX"),
            ("os_waddr", "Output stage", "u_out_stage.aux_waddr", "AUX word address"),
            ("os_wdata", "Output stage", "u_out_stage.aux_wdata", "4 quantised pixels"),
            ("os_wmask", "Output stage", "u_out_stage.aux_wmask", "byte enables (outside the output: 0)"),
            ("os_band_done", "Output stage", "u_out_stage.band_done_set", "band half complete"),
            ("osd_rd", "Output side", "u_out_side.rd_en", "AUX read of a finished band word"),
            ("osd_addr", "Output side", "u_out_side.rd_addr", "AUX read address"),
            ("osd_y", "Output side", "u_out_side.y", "output row being read"),
            ("osd_w", "Output side", "u_out_side.w", "word in the row"),
            ("osd_cnt", "Output side", "u_out_side.cnt", "bytes waiting in the aligner"),
            ("osd_words", "Output side", "u_out_side.wcount", "output words sent"),
            ("osd_all_sent", "Output side", "u_out_side.all_sent", "last word of the job leaves"),
            ("osd_band_free", "Output side", "u_out_side.band_free", "band half read completely"),
        ],
    },
    "overlapped": {
        "title": "Overlapped version (bonus)",
        "filelist": "rtl/files_overlapped.f",
        "clock_ns": 25.292, "power_mw": 29.08, "area_mm2": 1.986,
        "srams": [("IMG0", "g_img[0].u_img", 256), ("IMG1", "g_img[1].u_img", 256),
                  ("IMG2", "g_img[2].u_img", 256), ("IMG3", "g_img[3].u_img", 256),
                  ("AUX_KERNEL", "u_aux_kernel", 256), ("AUX_OUT", "u_aux_out", 512)],
        "probes": COMMON_PORTS + array_probes("pixel_sel") + [
            ("boot", "Controller", "u_controller.boot", "out of reset"),
            ("job_accept", "Controller", "u_controller.job_accept", "start and ready: the job is accepted"),
            ("slot_valid", "Controller", "u_controller.slot_valid", "job slots in use (bit t: slot t)"),
            ("slot_pending", "Controller", "u_controller.slot_pending", "slots whose streams are not all issued"),
            ("in_tag", "Controller", "u_controller.in_tag", "slot of the job the input side loads"),
            ("sched_tag", "Controller", "u_controller.sched_tag", "slot of the job the scheduler computes"),
            ("out_tag", "Controller", "u_controller.out_tag", "slot of the job the output side sends"),
            ("slot0_N", "Controller", "u_controller.slot_image_size_q[0]", "N of slot 0"),
            ("slot1_N", "Controller", "u_controller.slot_image_size_q[1]", "N of slot 1"),
            ("slot0_K", "Controller", "u_controller.slot_kernel_size_q[0]", "K of slot 0"),
            ("slot1_K", "Controller", "u_controller.slot_kernel_size_q[1]", "K of slot 1"),
            ("slot0_cm", "Controller", "u_controller.slot_column_tile_q[0]", "slot 0 computes its last column with a cm tile"),
            ("slot1_cm", "Controller", "u_controller.slot_column_tile_q[1]", "slot 1 computes its last column with a cm tile"),
            ("R0", "Controller", "u_controller.next_r0", "tile origin row R0 of the next stream"),
            ("C0", "Controller", "u_controller.next_c0", "tile origin column C0 of the next stream"),
            ("kernel_row", "Controller", "u_controller.next_i", "kernel row i of the next stream"),
            ("packed_tile", "Controller", "u_controller.stream_packed_row", "pk tile: the one-row last band in one tile"),
            ("column_tile", "Controller", "u_controller.stream_column_tile", "cm tile: one transposed tile computes the last column of all bands"),
            ("last_col_tile", "Controller", "u_controller.next_is_short", "short last-column tile"),
            ("a_valid", "Controller", "u_controller.a_valid", "stream step on chain A"),
            ("a_row", "Controller", "u_controller.a_row", "chain A: image row of the step"),
            ("a_col", "Controller", "u_controller.a_col", "chain A: image column of the step"),
            ("b_valid", "Controller", "u_controller.b_valid", "stream step on chain B"),
            ("b_row", "Controller", "u_controller.b_row", "chain B: image row of the step"),
            ("b_col", "Controller", "u_controller.b_col", "chain B: image column of the step"),
            ("w_valid", "Controller", "u_controller.w_valid", "the step carries a weight"),
            ("w_index", "Controller", "u_controller.w_idx", "weight index"),
            ("image_rows_stored", "Controller", "u_controller.image_rows_stored", "image rows of the in_tag job stored"),
            ("row_floor", "Controller", "u_controller.row_floor", "lowest image row the older job still reads: the next job may overwrite rows below it"),
            ("half_in_use", "Controller", "u_controller.half_in_use", "output band halves being filled or read"),
            ("band_ready", "Controller", "u_controller.band_ready", "band half finished, the output side may read it"),
            ("in_xfer", "Input side", "u_in.xfer", "input word transferred"),
            ("in_kphase", "Input side", "u_in.kernel_phase", "kernel words phase"),
            ("in_kslot", "Input side", "u_in.kernel_slot", "kernel slot being written (AUX_KERNEL words 0..63 / 64..127)"),
            ("in_row", "Input side", "u_in.RowOfPixel", "image row of the next pixel"),
            ("in_col", "Input side", "u_in.ColOfPixel", "image column of the next pixel"),
            ("in_rows_done", "Input side", "u_in.rows_done", "complete image rows written"),
            ("in_kernel_done", "Input side", "u_in.kernel_done", "kernel stored"),
            ("in_active", "Input side", "u_in.active", "the input side is loading a job"),
            ("in_asm_v", "Input side", "u_in.assemblyReg_v", "assembly register holds bytes"),
            ("in_asm_data", "Input side", "u_in.assemblyReg_data", "assembly register (re-aligns rows to words)"),
            ("in_q0v", "Input side", "u_in.q0_valid", "write queue entry 0 full"),
            ("in_q1v", "Input side", "u_in.q1_valid", "write queue entry 1 full"),
            ("ld_p1_en", "Loader", "u_loader.loader_port1_read_enable", "bank read on port 1 (one bit per bank)"),
            ("ld_p0_en", "Loader", "u_loader.loader_port0_read_enable", "second bank read on port 0"),
            ("ld_need", "Loader", "u_loader.l_need", "lanes that need a new SRAM word (A 0..7, B 8..15)"),
            ("ld_ok", "Loader", "u_loader.l_ok", "lanes inside the image"),
            ("ld_wread", "Loader", "u_loader.weight_read_enable", "weight word read from AUX_KERNEL"),
            ("ld_tag", "Loader", "u_loader.step_tag", "slot of the steps in the loader"),
            ("os_tag", "Output stage", "u_out_stage.walk_tag", "slot of the results arriving"),
            ("os_r0", "Output stage", "u_out_stage.walk_band_row8", "band row / 8 of the tile"),
            ("os_c0", "Output stage", "u_out_stage.walk_tile_col8", "tile column / 8"),
            ("os_cm", "Output stage", "u_out_stage.walk_is_column_tile", "the tile is the cm tile (writes the column store)"),
            ("os_pk", "Output stage", "u_out_stage.walk_is_packed_row", "the tile is a pk tile"),
            ("os_we", "Output stage", "u_out_stage.write_enable", "quantised word written to AUX_OUT"),
            ("os_waddr", "Output stage", "u_out_stage.write_address", "AUX_OUT word address"),
            ("os_wdata", "Output stage", "u_out_stage.write_data", "4 quantised pixels"),
            ("os_wmask", "Output stage", "u_out_stage.write_mask", "byte enables"),
            ("os_band_done", "Output stage", "u_out_stage.band_done_set", "band half complete"),
            ("osd_tag", "Output side", "u_out_side.tag", "slot of the job being sent"),
            ("osd_rd", "Output side", "u_out_side.read_enable", "AUX_OUT read"),
            ("osd_addr", "Output side", "u_out_side.read_address", "AUX_OUT read address"),
            ("osd_y", "Output side", "u_out_side.read_row", "output row being read"),
            ("osd_w", "Output side", "u_out_side.read_word", "word in the row"),
            ("osd_cnt", "Output side", "u_out_side.align_count", "bytes waiting in the aligner"),
            ("osd_words", "Output side", "u_out_side.words_sent", "output words sent"),
            ("osd_all_sent", "Output side", "u_out_side.all_sent", "last word of the job leaves"),
            ("osd_band_free", "Output side", "u_out_side.band_free", "band half read completely"),
        ],
    },
}

# ======================================================================================================
# Yosys
# ======================================================================================================
ICG_STUB = "(* blackbox *) module ca_icg(input clk, input en, output gclk); endmodule\n"


def run_yosys(design, out_json):
    pdk = os.popen("ls -d ~/.ciel/ciel/sky130/versions/*/sky130A | head -1").read().strip()
    mac = f"{pdk}/libs.ref/sky130_sram_macros/verilog"
    files = [l.strip() for l in open(os.path.join(ROOT, DESIGNS[design]["filelist"])) if l.strip()
             and not l.strip().startswith("#")]
    tmp = tempfile.mkdtemp()
    stub = os.path.join(tmp, "ca_icg_stub.v")
    open(stub, "w").write(ICG_STUB)
    rtl = [os.path.join(ROOT, f) for f in files if not f.endswith("ca_icg.v")]
    if any(f.endswith("ca_icg.v") for f in files):
        rtl.append(stub)
    script = f"""
read_verilog -lib {mac}/sky130_sram_1kbyte_1rw1r_32x256_8.v {mac}/sky130_sram_2kbyte_1rw1r_32x512_8.v
read_verilog -DSYNTHESIS {' '.join(rtl)}
hierarchy -top conv_accel
setattr -set keep 1 w:* w:$* %d
proc; flatten; opt_clean
synth -run coarse
techmap; opt -fast
abc -g AND,NAND,OR,NOR,XOR,XNOR,ANDNOT,ORNOT,MUX
opt_clean
write_json {out_json}
"""
    print(f"yosys: {design} ({DESIGNS[design]['filelist']}) -> gate netlist ...", flush=True)
    subprocess.run([YOSYS, "-q", "-p", script], check=True)
    shutil.rmtree(tmp)


# ======================================================================================================
# Netlist -> JSON (the page turns it into WebAssembly)
# ======================================================================================================
def bit(b):
    """net index; constants: 0 -> net 0, 1 -> net 1 (x/z read as 0)"""
    if isinstance(b, int):
        return b
    return 1 if b == "1" else 0


# gate types, in the order of OPS in viewer/src/gate_engine.js
OPS = ["$_AND_", "$_NAND_", "$_OR_", "$_NOR_", "$_XOR_", "$_XNOR_", "$_ANDNOT_", "$_ORNOT_", "$_NOT_", "$_BUF_", "$_MUX_"]
GATE = {t: i for i, t in enumerate(OPS)}
FF_RE = re.compile(r"^\$_(S?)DFF(E?)_([NP])([NP]?)([01]?)([NP]?)_$")


def build_netlist(net_json, design):
    d = json.load(open(net_json))
    m = d["modules"]["conv_accel"]
    clk = bit(m["ports"]["clk"]["bits"][0])
    gates, ffs, srams, icg = [], [], {}, {}
    for name, c in m["cells"].items():                         # clock gates first: gclk net -> en net
        if c["type"] == "ca_icg":
            cn = c["connections"]
            if bit(cn["clk"][0]) != clk:
                sys.exit(f"{name}: clock gate not driven by clk")
            icg[bit(cn["gclk"][0])] = bit(cn["en"][0])

    def clock_enable(net, who):
        if net == clk:
            return None
        if net in icg:
            return icg[net]
        sys.exit(f"{who}: clocked by a net that is neither clk nor a ca_icg output")

    for name, c in m["cells"].items():
        t, cn = c["type"], c["connections"]
        if t in GATE:
            ins = {k: bit(v[0]) for k, v in cn.items() if k != "Y"}
            gates.append((bit(cn["Y"][0]), [GATE[t], bit(cn["Y"][0]), ins["A"], ins.get("B", -1), ins.get("S", -1)],
                          list(ins.values())))
        elif t.startswith("$_") and "DFF" in t:
            mt = FF_RE.match(t)
            if not mt:
                sys.exit(f"unsupported flip-flop {t}")
            sync, has_e, cpol, p2, val, p3 = mt.groups()
            if cpol != "P":
                sys.exit(f"negative-edge flip-flop {t}")
            ff = {"D": bit(cn["D"][0]), "Q": bit(cn["Q"][0]), "G": clock_enable(bit(cn["C"][0]), name)}
            if has_e and not val:
                ff["E"], ff["Ep"] = bit(cn["E"][0]), int(p2 == "P")
            elif val:
                ff["R"], ff["Rp"], ff["Rv"], ff["sync"] = bit(cn["R"][0]), int(p2 == "P"), int(val), bool(sync)
                if has_e:
                    ff["E"], ff["Ep"] = bit(cn["E"][0]), int(p3 == "P")
            ffs.append(ff)
        elif t.startswith("sky130_sram"):
            p = {k: [bit(b) for b in v] for k, v in cn.items() if k not in ("clk0", "clk1")}
            p["en0"] = clock_enable(bit(cn["clk0"][0]), name)
            p["en1"] = clock_enable(bit(cn["clk1"][0]), name)
            srams[name] = p
        elif t in ("$scopeinfo", "ca_icg"):
            pass
        else:
            sys.exit(f"unsupported cell {t}")

    drv = {g[0]: i for i, g in enumerate(gates)}             # topological order of the gates
    order, state = [], [0] * len(gates)
    for i0 in range(len(gates)):
        if state[i0]:
            continue
        stack = [(i0, 0)]
        while stack:
            i, j = stack.pop()
            if j == 0:
                if state[i] == 2:
                    continue
                state[i] = 1
            ins = gates[i][2]
            if j < len(ins):
                stack.append((i, j + 1))
                k = drv.get(ins[j])
                if k is not None and state[k] == 0:
                    stack.append((k, 0))
                elif k is not None and state[k] == 1:
                    sys.exit("combinational loop in the netlist")
            else:
                state[i] = 2
                order.append(i)
    nn = max([g[0] for g in gates] + [f["Q"] for f in ffs] +
             [b for s in srams.values() for k, v in s.items() if isinstance(v, list) for b in v] +
             [b for p in m["ports"].values() for b in p["bits"] if isinstance(b, int)]) + 1
    return m, [gates[i] for i in order], ffs, srams, nn, len(icg)


def net_bits(m, srams, name):
    nn = m["netnames"]
    if isinstance(name, list):
        out = []
        for n in name:
            out += net_bits(m, srams, n)
        return out
    if name in m["ports"]:
        return [bit(x) for x in m["ports"][name]["bits"]]
    if name not in nn:
        sys.exit(f"signal {name} not in the netlist")
    return [bit(x) for x in nn[name]["bits"]]


def emit_net(design, m, gates, ffs, srams, nn):
    """the design as one JSON object, read by viewer/src/gate_engine.js"""
    # one flip-flop = [D, Q, G, E, Ep, R, Rp, Rv, sync]: G = clock-gate enable, E = enable, R = reset, -1 = none
    ff = [[f["D"], f["Q"], -1 if f["G"] is None else f["G"], f.get("E", -1), f.get("Ep", 0),
           f.get("R", -1), f.get("Rp", 0), f.get("Rv", 0), int(f.get("sync", False))] for f in ffs]
    cfg = DESIGNS[design]
    ports = {p: [bit(b) for b in v["bits"]] for p, v in m["ports"].items()}
    sram = []
    for label, inst, words in cfg["srams"]:
        p = srams[inst]
        sram.append({"name": label, "inst": inst, "words": words,
                     **{k: v for k, v in p.items() if k in ("csb0", "web0", "wmask0", "addr0", "din0", "dout0",
                                                            "csb1", "addr1", "dout1", "en0", "en1")}})
    probes = []
    for pr in cfg["probes"]:
        key, group, name, desc = pr[:4]
        b = net_bits(m, srams, name)
        if key.startswith("@"):
            width, count = pr[4], pr[5]
            if len(b) != width * count:
                sys.exit(f"{design} {key}: {len(b)} bits, expected {width} x {count}")
            probes.append({"key": key[1:], "group": group, "desc": desc, "bits": b, "width": width, "count": count,
                           "net": name if isinstance(name, str) else name[0].replace("[0]", "[i]")})
        else:
            if len(b) > 32:
                sys.exit(f"{design} {key}: {len(b)} bits (scalar probes are at most 32 bits)")
            probes.append({"key": key, "group": group, "desc": desc, "bits": b, "net": name})
    info = {"title": cfg["title"], "clock_ns": cfg["clock_ns"], "power_mw": cfg["power_mw"],
            "area_mm2": cfg["area_mm2"], "gates": len(gates), "ffs": len(ffs)}
    js = json.dumps({"NNET": nn, "GATES": [x for g in gates for x in g[1]], "FFS": ff, "PORT": ports, "SRAM": sram,
                     "PROBE": probes, "INFO": info}, separators=(",", ":"))
    # what the page needs to label the trace (no net numbers)
    meta = {"info": info, "srams": [{"name": x["name"], "inst": x["inst"], "words": x["words"]} for x in sram],
            "probes": [{k: v for k, v in p.items() if k != "bits"} | {"bitsN": len(p["bits"])} for p in probes]}
    return js, meta


# ======================================================================================================
# Tests embedded in the page
# ======================================================================================================
PRESETS = [
    # (group, file without .in, title, what it shows)
    ("Public tests (kit)", "tests/public/p1", "p1: N=16, K=3", "the smallest job: 2 x 2 tiles"),
    ("Public tests (kit)", "tests/public/p2", "p2: N=20, K=4", "No = 17: partial tiles, odd sizes"),
    ("Public tests (kit)", "tests/public/p3", "p3: N=32, K=13", "a large kernel: K x P cycles per tile"),
    ("Public tests (kit)", "tests/public/p4", "p4: 3 jobs, K=2", "three jobs back to back"),
    ("Public tests (kit)", "tests/public/p5", "p5: stalls", "random stalls on both streams (30 %/4, 50 %/8)"),
    ("Public tests (kit)", "tests/public/p6", "p6: reference workload", "N=64/K=3 then N=64/K=16: the graded batch"),
    ("Team tests: optimizations", "tests/custom/c36", "c36: O = 8k and 8k+1", "C2 packed last band (pk) next to full tiles"),
    ("Team tests: optimizations", "tests/custom/c106", "c106: packed rows + stalls", "O = 9, 17 .. 57: every pk last band, with stalls"),
    ("Team tests: optimizations", "tests/custom/c05", "c05: O mod 8 = 0..7", "8 jobs: every partial-tile size, C3 short last-column tiles"),
    ("Team tests: optimizations", "tests/custom/c101", "c101: input freezes", "input stops for up to 75 cycles: clock-gated blocks sleep and wake"),
    ("Team tests: optimizations", "tests/custom/c105", "c105: K=16 / K=2 alternating", "slow and fast jobs back to back: two chains at both ends"),
    ("Team tests: optimizations", "tests/custom/c01", "c01: N=16, K=16", "O = 1: one output pixel, all 64 kernel words"),
    ("Team tests: optimizations", "tests/custom/c07", "c07: 33-bit rounding", "all-255, M=255, s=31: acc*M + 2^30 needs 33 bits"),
]


def make_overlap_tests():
    """tests for the overlapped version's cm tile and job overlap (written with model/gold.py)"""
    out = []
    specs = [
        ("o1", "o1: cm tile, N=32 K=16", "No = 17 (mod 8 = 1, 3 bands): the last column of all bands in one cm tile",
         "N=32,K=16,M=2,s=16,seed=11"),
        ("o2", "o2: cm + pk, two jobs", "No = 25 and 33: cm tile, pk row, and the second job overlapping the first",
         "N=32,K=8,M=8,s=16,seed=12;N=40,K=8,M=8,s=16,seed=13"),
        ("o3", "o3: 4 back-to-back jobs", "small and big jobs: ready rises before done, outputs stay in order",
         "N=24,K=3,M=57,s=16,seed=14;N=48,K=5,M=21,s=16,seed=15;N=16,K=2,M=128,s=16,seed=16;N=40,K=4,M=32,s=16,seed=17"),
    ]
    # M, s: random data has a mean sum of about 16256 K^2; M = 255 * 2^16 / (2 * 16256 K^2) maps twice the
    # mean to 255, so the outputs use the whole 0..255 range instead of saturating
    tmp = tempfile.mkdtemp()
    for key, title, desc, jobs in specs:
        base = os.path.join(tmp, key)
        cmd = [sys.executable, os.path.join(ROOT, "model", "gold.py"), "make", base]
        for j in jobs.split(";"):
            cmd += ["--job", j]
        r = subprocess.run(cmd, capture_output=True, text=True)
        if r.returncode != 0 or not os.path.exists(base + ".in"):
            print(f"  (skipped {key}: gold.py {r.stderr.strip()[:200]})")
            continue
        out.append(("Overlapped version: cm tile and job overlap", key, title, desc,
                    open(base + ".in").read(), open(base + ".exp").read()))
    shutil.rmtree(tmp)
    return out


def tests_json():
    tests = []
    for group, f, title, desc in PRESETS:
        p = os.path.join(ROOT, f)
        if os.path.exists(p + ".in"):
            tests.append({"group": group, "id": os.path.basename(f), "title": title, "desc": desc,
                          "in": open(p + ".in").read(), "exp": open(p + ".exp").read() if os.path.exists(p + ".exp") else ""})
    for group, key, title, desc, tin, texp in make_overlap_tests():
        tests.append({"group": group, "id": key, "title": title, "desc": desc, "in": tin, "exp": texp})
    return tests


# ======================================================================================================
def main():
    args = [a for a in sys.argv[1:]]
    keep = None
    if "--keep-json" in args:
        i = args.index("--keep-json")
        keep = args[i + 1]
        del args[i:i + 2]
    out_html = args[0] if args else os.path.join(HERE, "conv_accel_viewer.html")
    work = keep or tempfile.mkdtemp()
    os.makedirs(work, exist_ok=True)
    nets, metas = {}, {}
    for design in DESIGNS:
        j = os.path.join(work, f"net_{design}.json")
        if not (keep and os.path.exists(j)):
            run_yosys(design, j)
        m, gates, ffs, srams, nn, nicg = build_netlist(j, design)
        print(f"  {design}: {len(gates)} gates, {len(ffs)} flip-flops ({nicg} clock gates -> enables), "
              f"{len(srams)} SRAM macros", flush=True)
        nets[design], metas[design] = emit_net(design, m, gates, ffs, srams, nn)
    if not keep:
        shutil.rmtree(work)
    core = open(os.path.join(HERE, "src", "sim_core.js")).read()
    engine = open(os.path.join(HERE, "src", "gate_engine.js")).read()
    app = open(os.path.join(HERE, "src", "app.html")).read()
    esc = lambda t: t.replace("</script", "<\\/script")
    page_js = [open(os.path.join(HERE, "src", f)).read() for f in ("app.js", "lab.js")]
    # gate_engine.js is also run by the page itself (it checks what the browser supports)
    blobs = (f'<script id="gate-engine">{esc(engine)}</script>\n' +
             f'<script id="sim-core" type="text/plain">{esc(core)}</script>\n' +
             "".join(f'<script id="net-{d}" type="text/plain">{esc(nets[d])}</script>\n' for d in DESIGNS) +
             '<script id="meta" type="application/json">' + json.dumps(metas).replace("</", "<\\/") + "</script>\n" +
             '<script id="tests" type="application/json">' + json.dumps(tests_json()).replace("</", "<\\/") + "</script>\n" +
             "".join(f"<script>\n{esc(j)}</script>\n" for j in page_js))
    marker = "<!--EMBED-->"
    if marker not in app:
        sys.exit("viewer/src/app.html: <!--EMBED--> marker missing")
    page = app.replace(marker, blobs, 1)
    open(out_html, "w").write(page)
    print(f"page: {os.path.getsize(out_html) / 1e6:.1f} MB -> {out_html}")


if __name__ == "__main__":
    main()
