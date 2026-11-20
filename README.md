# CMPG307 Convolution Accelerator — Team `<TEAM_ID>`

RTL-to-GDS 2D convolution accelerator: an **8×8 systolic array** of 8-bit MACs, SkyWater 130 nm SRAM macros (≤ 8 KB), LibreLane **3.0.14**.

Deadlines: GitHub + TA access **23 Nov 2026**; zip **20 Dec 2026 23:59**; discussion **21 Dec 2026**.

## What this chip does

For each job `(N, K, M, s)`:

1. Accept on `start && ready`, latch config.
2. Stream in `K×K` kernel then `N×N` image (32-bit words, LSB byte first).
3. Compute every output pixel as an unflipped 2D convolution (stride 1, no pad).
4. Rescale `out = min(round(acc * M / 2^s), 255)` with half-up rounding.
5. Stream out `(N-K+1)^2` pixels packed into 32-bit words.
6. Pulse `done` for **one cycle** after the last output word transfers.

## Quick commands (after the course kit is copied into `model/`, `tests/`, `scripts/`, `tb/`)

```bash
# Behavioral sim (PDK SRAM model is added by the kit / grader, not listed in rtl/files.f)
iverilog -g2005 -o conv.vvp -f rtl/files.f tb/tb_conv_accel.v
vvp conv.vvp

# Check against gold
python scripts/check.py

# LibreLane (from repo root; versions must match the Course Guide)
librelane config/config.json
```

Copy the winning run’s `runs/<tag>/final/` into `final/` before zip. Never commit `runs/`.

## Folder map

See Table 2 of `project.pdf`. RTL lives in `rtl/`, unit tests in `tb/`, flow in `config/`, write-up in `docs/design.md`.

Free (not fixed) design choices and **three options for each** are in [`docs/DESIGN_CHOICES.md`](docs/DESIGN_CHOICES.md).
