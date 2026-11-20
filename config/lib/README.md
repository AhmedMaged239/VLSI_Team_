# Patched SRAM Liberty files

Copy from the PDK, then patch **before** any LibreLane run:

```text
$PDK_ROOT/sky130A/libs.ref/sky130_sram_macros/lib/sky130_sram_2kbyte_1rw1r_32x512_8_TT_1p8V_25C.lib
```

into this folder.

On pins `addr0`, `addr1`, and `wmask0`, change `max_transition : 0.04;` to `max_transition : 0.5;`.

This avoids LibreLane error **RSZ-0090**. Document the side effect in `docs/design.md`: timing tables still end at 0.04 ns, so slower slews are **extrapolated**.
