#!/usr/bin/env python3
"""Register-level model of ca_loader + ca_array (mirrors the planned RTL, cycle by cycle).
Checks: (1) sums == gold, (2) never >2 lane reads per bank per cycle, (3) downward drain: row 7 leaves first, exits 2 cycles apart."""
import random, sys, itertools
import gold

def descriptors(N, K, gap_fn):
    """controller-like generator: list of per-cycle descriptors (None = invalid slot)."""
    No = N - K + 1
    out = []
    R0 = 0
    first_tile = True
    tiles = []
    while R0 < No:
        C0 = 0
        while C0 < No:
            tiles.append((R0, C0)); C0 += 8
        R0 += 8
    out += [None] * 3                       # arbitrary start offset
    for (R0, C0) in tiles:
        if tiles.index((R0, C0)) != 0:
            out += [None] * gap_fn()
        k = 0
        for i in range(K):
            for v in range(K + 7):
                wv = v < K
                d = dict(y=R0 + i, x=C0 + v, wv=wv, k=(i * K + v) if wv else 0,
                         first=(i == 0 and v == 0), last=(i == K - 1 and v == K - 1))
                out.append(d)
    return out, tiles

def run(N, K, kernel, image, gap_fn=lambda: 0, check_banks=True):
    No = N - K + 1
    descs, tiles = descriptors(N, K, gap_fn)
    # ---- SRAM contents
    img = {}
    for y in range(N):
        for x in range(N):
            b = (y + (y >> 2)) & 3
            a = ((y >> 2) << 4) | (x >> 2)
            w = img.get((b, a), [0, 0, 0, 0]); w[x & 3] = image[y * N + x]; img[(b, a)] = w
    aux = {}
    for k in range(K * K):
        w = aux.get(k >> 2, [0, 0, 0, 0]); w[k & 3] = kernel[k]; aux[k >> 2] = w
    # ---- loader state
    chain = [None] * 8                       # chain[1..7] registered stages (chain[0] unused)
    lane = [dict(fetch=0, port=0, bank=0, ok=0, sel=0, word=[0]*4) for _ in range(8)]
    wst = dict(fetch=0, sel=0, valid=0, first=0, last=0, word=[0]*4)
    dout1 = [None]*4; dout0 = [None]*4; aux_dout = None
    # ---- array state: per PE
    P = [[dict(w=0, v=0, f=0, l=0, p=0, acc=0, res=0) for _ in range(8)] for _ in range(8)]
    dr_active, dr_pc = 0, 0                  # drain controller (inside ca_array)
    sums = {}                                # (tile_index, row) -> list of 8
    exits = []                               # (cycle, row0 values, valid)
    maxload = 0
    T = len(descs) + 8 + 8 + 8 + 16 + 40
    for t in range(T):
        step = descs[t] if t < len(descs) else None
        D = [step] + chain[1:]
        # ---------------- loader combinational
        req = [[] for _ in range(4)]         # per bank: list of (lane, addr)
        lane_next = []
        for r in range(8):
            d = D[r]
            ok = bool(d) and (d['y'] + r < N) and (d['x'] < N)
            need = ok and (d['x'] & 3) == 0
            row = (d['y'] + r) if d else 0
            bank = ((row & 3) + ((row >> 2) & 3)) & 3
            addr = (((row >> 2) & 15) << 4) | ((d['x'] >> 2) & 15) if d else 0
            sel = d['x'] & 3 if d else 0
            if need: req[bank].append((r, addr))
            lane_next.append(dict(ok=ok, need=need, bank=bank, addr=addr, sel=sel))
        port = [None]*8
        new1 = [None]*4; new0 = [None]*4
        for b in range(4):
            maxload = max(maxload, len(req[b]))
            if check_banks and len(req[b]) > 2:
                raise AssertionError(f"3 lanes on bank {b} at cycle {t}: {req[b]}")
            for n, (r, a) in enumerate(req[b]):
                if n == 0: port[r] = 1; new1[b] = a
                elif n == 1: port[r] = 0; new0[b] = a
        # weight read
        dw = D[7]
        wneed = bool(dw) and dw['wv'] and (dw['k'] & 3) == 0
        waddr = (dw['k'] >> 2) if wneed else 0
        # ---------------- loader outputs (this cycle, from registers + SRAM dout)
        ext_pix = []
        for r in range(8):
            L = lane[r]
            if L['fetch']:
                word = (dout0 if L['port'] == 0 else dout1)[L['bank']]
                assert word is not None
            else:
                word = L['word']
            ext_pix.append(word[L['sel']] if L['ok'] else 0)
        if wst['fetch']:
            assert aux_dout is not None
            wword = aux_dout
        else:
            wword = wst['word']
        ext_w = wword[wst['sel']] if wst['valid'] else 0
        ext_v, ext_f, ext_l = wst['valid'], wst['first'], wst['last']
        # ---------------- array: outputs / next state
        newP = [[None]*8 for _ in range(8)]
        # drain control: row r (>=1) shifts in pulses 1..r only (pulse s at pc = 2s-1)
        shift = [0] + [int(bool(dr_active) and (dr_pc & 1) == 1 and dr_pc < 2 * r) for r in range(1, 8)]
        exit_valid = bool(dr_active) and (dr_pc & 1) == 0
        finish7 = bool(P[7][0]['v'] and P[7][0]['l'])
        for r in range(8):
            for c in range(8):
                pe = P[r][c]
                w_in = (ext_w, ext_v, ext_f, ext_l) if r == 0 else (P[r-1][c]['w'], P[r-1][c]['v'], P[r-1][c]['f'], P[r-1][c]['l'])
                p_in = ext_pix[r] if c == 7 else P[r][c+1]['p']
                n = dict(pe)
                n['w'], n['v'], n['f'], n['l'] = w_in
                n['p'] = p_in
                finish = bool(pe['v'] and pe['l'])
                if pe['v']:
                    new = (0 if pe['f'] else pe['acc']) + pe['w'] * pe['p']
                    n['acc'] = new
                if finish:
                    n['res'] = new
                elif shift[r]:
                    n['res'] = P[r-1][c]['res']
                newP[r][c] = n
        if exit_valid:
            exits.append((t, [P[7][c]['res'] for c in range(8)]))
        if finish7:
            dr_active, dr_pc = 1, 0
        elif dr_active:
            if dr_pc == 14: dr_active = 0
            dr_pc = (dr_pc + 1) & 15
        # ---------------- clock edge: update loader regs
        for r in range(8):
            L = lane[r]
            if L['fetch']:
                L['word'] = list((dout0 if L['port'] == 0 else dout1)[L['bank']])
            ln = lane_next[r]
            L['fetch'] = int(ln['need']); L['port'] = port[r] if port[r] is not None else 0
            L['bank'] = ln['bank']; L['ok'] = int(ln['ok']); L['sel'] = ln['sel']
        if wst['fetch']:
            wst['word'] = list(aux_dout)
        wst['fetch'] = int(wneed); wst['sel'] = (dw['k'] & 3) if dw else 0
        wst['valid'] = int(bool(dw) and dw['wv']); wst['first'] = int(bool(dw) and dw['first'] and dw['wv'])
        wst['last'] = int(bool(dw) and dw['last'] and dw['wv'])
        # SRAM: data for requests of this cycle valid next cycle
        dout1 = [img[(b, new1[b])] if new1[b] is not None else None for b in range(4)]
        dout0 = [img[(b, new0[b])] if new0[b] is not None else None for b in range(4)]
        aux_dout = aux[waddr] if wneed else None
        # shift chain
        chain = [None] + [step] + chain[1:7]
        P = newP
    # ---------------- collect: each tile gives 8 exits spaced 2 cycles
    assert len(exits) == 8 * len(tiles), (len(exits), len(tiles))
    gsum = gold.conv_sums(N, K, kernel, image)
    for ti, (R0, C0) in enumerate(tiles):
        for r in range(8):
            cyc, vals = exits[ti * 8 + (7 - r)]          # downward drain: row 7 leaves first
            if r < 7:
                assert exits[ti*8 + (7 - r)][0] - exits[ti*8 + (7 - r) - 1][0] == 2, "drain spacing"
            for c in range(8):
                if R0 + r < No and C0 + c < No:
                    exp = gsum[(R0 + r) * No + C0 + c]
                    assert vals[c] == exp, f"N{N} K{K} tile({R0},{C0}) r{r} c{c}: {vals[c]} != {exp}"
    return maxload, len(tiles)

if __name__ == "__main__":
    rng = random.Random(1)
    cases = [(19, 3), (16, 2), (16, 16), (64, 3), (64, 16), (23, 5), (30, 7), (64, 2), (17, 15), (40, 9)]
    for (N, K) in cases:
        kern = [rng.randrange(256) for _ in range(K*K)]; im = [rng.randrange(256) for _ in range(N*N)]
        ml, nt = run(N, K, kern, im)
        print(f"N={N:2d} K={K:2d} tiles={nt:2d} max lanes/bank={ml}  OK")