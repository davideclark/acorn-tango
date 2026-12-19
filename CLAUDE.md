# acorn-tango

Read this file's "Current state" first, then `docs/design.md`. Keep "Current state" and "To do" up to date (replace,
don't append) at each milestone.

## Rules

- **Standalone.** Nothing here depends on the `../amiga-tango` repo, and nothing here changes it or its boards. The Pico
  firmware is our own copy (`pico/FPGA-Companion`, git subtree). Later integration is planned in `docs/design.md`
  section 8: keep Acorn changes to FPGA-Companion in their own commits, keyed on the core ID, and keep telnet commands
  compatible with amiga-tango's.
- **Test board: Acorn-1** (was Amiga-4). Flash nothing else. Every Tang reports the same USB serial, so before a flash
  read the core back, and check the Pico's `name`. Only one Tang on USB at a time.
- `upstream/` submodules are never edited in place. Changes are applied at build time (as upstream's build.sh does) or
  kept as patches in this repo.
- ROM images and disk images (.ssd/.dsd/.mmb/.img) are copyrighted: never commit them.
- amiga-tango's HANDOFF.md and `docs/mac-build-and-flash.md` are still useful reading for the toolchain (Gowin
  1.9.12.04 in WSL, openFPGALoader, USB-port flash failures) and board handling.

## Build

- Pico 2 W: `python tools/build_pico.py --board pico2 --name <suffix>` -> `firmware/acorn_companion_PICO2W+<suffix>.uf2`.
  It fetches pico-sdk 2.2.0 and BTstack into `toolchain/` (git-ignored) on first use. It needs the ARM GCC 12.2 install,
  cmake, ninja and a host gcc (WinLibs) on the PC.
- FPGA: not yet (phase 1).

## Current state (2026-12-19)

- `upstream/TangNano20KMultiboot` submodule at `release_11` (`5bef5e6`); design in `docs/design.md` (route agreed by
  the user: a wrapper per core speaking the FPGA-Companion protocol).
- `pico/FPGA-Companion`: imported from amiga-tango's `local/ble` at `bfcf5d0` (= Amiga-1's `ble2b66`), no Acorn
  changes yet. Its submodules (FreeRTOS x2, u8g2, tusb_xinput) are registered in the top-level `.gitmodules`.
- Standalone Pico build checked 2026-12-19: `tools/build_pico.py --board pico2` fetched its own toolchain and built a
  valid UF2, the same size as amiga-tango's `ble2b66` (not flashed). The version string is this repo's `git describe`.
- Acorn-1: still exactly as Amiga-4 (NanoMig v0.22, Pico `ble2b64` named "Amiga-4", 64 GB Amiga card). Not touched.

## To do

1. Phase 0 board check on Acorn-1: back up its flash first, program the MS5351, flash the `release_11` image with the
   joysticks unplugged and the Pico in BOOTSEL, separate SD card with the multiboot sample image. Expect the Beeb's
   boot screen on HDMI.
2. Phase 1: the Atom wrapper (`sr165_emu`, reset hold, MiSTle SPI, PS/2 keyboard device) and an Acorn core ID in
   `pico/FPGA-Companion`. Rename the Pico to Acorn-1 when it gets our firmware.
