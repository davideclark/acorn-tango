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
- **Phase 0 done on Acorn-1 (2026-12-19).** Board identified first: Pico answered `name: Amiga-4` (`ble2b64`), Tang
  core read back = `nanomig_v0.22-1-g9c75220+rtc.bin`. Whole 8 MB flash backed up to
  `backups/acorn1-was-amiga4-flash-8MB-2026-12-19.bin` (md5 137b2406..., git-ignored; copied to `\\DS1621plus\Development\acorn-tango\backup\` 2026-12-19, md5 checked).
  MS5351 programmed and saved with hoglet67's `pll P0:35,1217,3125 D0@P0:32,96,125 D1@P0:36,0,1 D2@P0:6,346,625 O0@D0
  O1@D1 O2@D2` + `pll_clk -s` (27 / 24.576 / 135 MHz). Before that all three outputs were **disabled** (at 27 MHz,
  `P0/P1: 32,0,1`, `D0-2: 29,660213,1048575`), so NanoMig doesn't use them; to go back to Amiga, disable them again.
  Flashed `release_11` `tang20k_nodebugger_pitube/multiboot_cores_and_roms.bin` (md5 812edebe...), read back identical,
  with the Pico in BOOTSEL and no joysticks. Result on HDMI: **"Acorn Electron 96K ... Electron MMFS SWRAM MM RH Plus 1
  BASIC"**. So the reconfig chain (Beeb -> Master -> Electron), the 135 MHz clock, HDMI, SDRAM and ROMs all work on
  the shield. Which core it lands on depends on how it started, because `js_data` (pin 76) goes to the BL616 here,
  not to a Dock: after `openFPGALoader --reset` it read as jumpers = core 2 (Electron); after a real power-on it reads
  all "off" = core 0, and the **Beeb** boots ("BBC Computer 32K ... Model B MMFS SWRAM MM BASIC"). No keyboard yet
  (expected).
- **Acorn-1's Pico flash erased (2026-12-19)** with Raspberry Pi's universal `flash_nuke.uf2` (md5 b85aa164..., in
  git-ignored `downloads/pico/`). It now always comes up in BOOTSEL (checked after a power-cycle: RP2350 drive, serial
  `98B507D04D7C9155`), so its pins stay inputs and the board is **safe to power-cycle** while it runs the release image.
  Its Amiga firmware (`ble2b64`) and the name "Amiga-4" are gone. Phase 1 firmware goes on by copying the UF2 to D:.
  (While it ran its Amiga firmware it drove pins 41/54/56 against the core's audio/I2S outputs.)
- **Power: the PSU or USB, never both.** The shield ties the Pico's USB 5 V (VBUS) to the board's 5 V, so the user's PSU
  and the PC's USB would be tied together. With the PSU, the USB cables come out; for work from the PC, the Pico's USB
  powers the board (the Tang's USB can be in as well, both from the PC).
- BL616 console: COM7, 115200, type slowly (^X then ^C, then Enter) or it ignores input. On 2026-12-19 something
  outside this session held COM7 after a replug (not the user's Python processes).

## To do

1. Phase 1: the Atom wrapper (`sr165_emu`, reset hold, MiSTle SPI, PS/2 keyboard device) and an Acorn core ID in
   `pico/FPGA-Companion`. Rename the Pico to Acorn-1 when it gets our firmware.
