# Handoff: Acorn multiboot on the Amiga Tango hardware

## Current state (2026-12-19)

- Repo started: `upstream/TangNano20KMultiboot` submodule at `release_11` (`5bef5e6`), design written
  (`docs/design.md`). No hardware touched, nothing built or flashed yet.
- Findings: every multiboot core has the same Dock interface (PS/2 keyboard and mouse, a 74LV165 chain for joysticks and
  the config jumpers, the KeyConfig button). The default core comes from `jumper(1:0)`, read at power-up, and is reached
  through the reconfig chain. The release images clash with the shield on the Pico's SPI pins (41, 42, 51, 54, 56) and
  the DB9 pins (25-31, 73, 74, 77).
- Recommended route: a wrapper per core that speaks the FPGA-Companion (MiSTle) SPI protocol, so the Pico runs
  FPGA-Companion. It already sends PS/2 Set-2 scancodes (`ps2helper.c`), mouse and joystick data.

## To do

1. User: pick the test board, and agree the route in `docs/design.md` section 3 (and the FPGA-Companion fork question).
2. Phase 0 board check: program the MS5351, flash the `release_11` image with the joysticks unplugged and the Pico in
   BOOTSEL, then look for the Beeb's boot screen on HDMI.
3. Phase 1: the Atom wrapper (`sr165_emu`, reset hold, MiSTle SPI, PS/2 keyboard device).
