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
- FPGA: `MSYS_NO_PATHCONV=1 wsl -d Ubuntu-24.04 -- bash /mnt/c/Users/david/source/repos/acorn-tango/fpga/build_core.sh
  beeb|master|electron|atom [--baseline|--slot0]` -> `fpga/out/<core>[-baseline|-slot0].bin` (1 MB, git-ignored). Copies upstream
  to `~/acorn-build/`,
  applies upstream build.sh's patches, then `fpga/patch_top.py` makes the copied top's Dock ports internal and adds
  `fpga/common/acorn_tango_bridge.vhd`; our `fpga/<core>/*.cst` replaces upstream's. A wrapper *above* upstream's top
  broke Gowin's SDRAM inference (data bus tied to GND), hence the patch. Menu: edit `fpga/common/acorn_menu.xml`, then
  `python tools/xml2vhd.py`. Timing: `fpga/build-win/<core>/.../impl/pnr/tang20k_tr_content.html`.
  **Use Gowin 1.9.11.03** (Windows, `C:\Gowin`, the script's default): cores built with 1.9.12.04 don't start on the
  board. `DEBUG_LEDS=1` adds a status report on the Tang's UART (`fpga/common/acorn_dbg_uart.vhd`).

## Current state (2026-12-22)

- `upstream/TangNano20KMultiboot` submodule at `release_11` (`5bef5e6`); design in `docs/design.md` (route agreed by
  the user: a bridge in each core speaking the FPGA-Companion protocol, patched into a copy of upstream's top).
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
- **Acorn-1's Pico runs our firmware** (`acorn9`, git `7854b6b`), so it drives the SPI pins and is **not** in BOOTSEL after a
  power-on. Release and `--baseline` cores drive the same pins (41/54/56): run them only with the Pico in BOOTSEL, and
  check that (RP2350 drive D:, serial `98B507D04D7C9155`) immediately before loading one. While it runs its firmware
  the Pico isn't on the PC's USB. The UF2 goes on by copying it to D: in BOOTSEL; `flash_nuke.uf2` in git-ignored
  `downloads/pico/` erases it again. Its Amiga firmware and the name "Amiga-4" are gone.
- **Power: the PSU or USB, never both.** The shield ties the Pico's USB 5 V (VBUS) to the board's 5 V, so the user's PSU
  and the PC's USB would be tied together. With the PSU, the USB cables come out; for work from the PC, the Tang's USB
  alone powers the board and the Pico (checked 2026-12-19); the Pico's USB can be in as well, both from the PC.
- BL616 console: COM7, 115200, type slowly (^X then ^C, then Enter) or it ignores input. COM7 is
  often refused ("Access is denied", cause unknown); a PC reboot freed it once, a replug didn't.

- **Phase 1: the bridged Electron and Atom work on Acorn-1 (2026-12-19):** built with Gowin 1.9.11.03 and loaded into
  the FPGA's RAM, both start, and a USB keyboard on the Pico types on the Electron. A USB joystick and pad work on the Electron
  (2026-12-19); a 9-pin joystick works in both DB9 ports, all directions and fire
  (2026-12-20; the shield's port 1 is joystick 1). Electron test addresses: `?&FCC0` / `?&FCD0`,
  1 up, 2 down, 4 left, 8 right, 16 fire. Bridge: SPI link (system control: status,
  set value, IRQ, menu XML; HID: PS/2 keyboard FIFO, joysticks, DB9), PS/2 keyboard sender, 74LV165 emulation (Dock
  v1.00 layout, two joysticks: Pico pad 1 OR DB9 A, pad 2 OR DB9 B), power-up reset held until the Pico releases `R`
  (6 s timeout without a Pico, then the core stays where it is). Fits, timing met, all pins locked as the shield needs. The Pico
  sees generic core ID 0 and reads the menu from the core. No SD-through-FPGA yet, so the Pico's
  ini files (WiFi) can't be read or saved.
  Test images for RAM are `--slot0` builds (core ID 0, next 0, never hand over).

- **Beeb and Master bridged (`--slot0`, Gowin 1.9.11.03, timing met), run from RAM on Acorn-1:** the Beeb starts and a USB
  keyboard types on it. The Master starts ("Acorn MOS ... MMFS ... BASIC") and a USB keyboard types on it (after a power cycle;
  before that it was dead because of the Pico bug below). Their bridge runs on `clock_48`; `fpga/common/ps2_dev.vhd` answers the keyboard commands these cores send.
  `patch_top.py` also makes the Master copy the co-processor setting to its CMOS RAM at the end of the reset
  (before that it always started in the co-processor).

- **Pico bug fixed (`5d54db2`, our first change to FPGA-Companion):** `sys_get_config()` returned with the SPI bus locked when the
  core was replaced while the Pico was reading its settings (the Pico restarts itself at each core load). Bluetooth went on
  working but no key or joystick reached the core until a power cycle; `version` then shows no `core:` line. With the old
  firmware a Beeb load followed at once by a Master load triggered it; with `acorn1`, 10 of 10 such loads were fine.
- Diagnostic builds (`DEBUG_LEDS=1`) of the Beeb/Master report `c=` = reset released, memory ready, then the keyboard
  controller's state (8 = ready for keys, 10 = gave up); `s=` = bytes received from the Pico.

- **Four-core image on Acorn-1 (2026-12-20):** flash 0-4 MB = `acorn_cores.bin` (md5 3bc9e4e2..., copy on the NAS: `\\DS1621plus\Development\acorn-tango\backup\acorn1-cores-2026-12-20.bin`, Electron and Atom from git `bce806b`, Beeb and Master from `616c885`, read back identical;
  the ROMs match the release), Pico then = `acorn5` (git `6e28cde`). Switched master, electron, atom, beeb, electron with
  `python tools/switch_machine.py <machine> ...` (Bluetooth): all 5 reached, each within 18 s including the Bluetooth reconnects.
  The choice survives a power cycle (the Electron came back by itself). The cores built without `--slot0` follow the machine chosen on the
  Pico; `python tools/make_image.py` joins them into `fpga/out/acorn_cores.bin` (4 MB, for flash address 0; the ROMs from
  0x500000 stay upstream's). **Never load one of these cores into RAM on a board whose slots 1-3 hold the release cores**: it could hand
  over to them. New Pico command `machine [beeb|master|electron|atom]` (`rp2040/acorn.c`): kept in the Pico's flash, in the
  sector below the Bluetooth pairings, and sent to each core before it leaves its reset. To identify Acorn-1 before a flash: compare the first 64 KB with `acorn_cores.bin`.

- **On-screen menu works on all four machines (2026-12-20, checked by the user):** `fpga/common/acorn_osd.vhd`; `patch_top.py --osd`
  puts `acorn_osd_mix` in front of the HDMI encoder (the same `hdmi.vhd` in all four cores) and passes its signals down through
  the levels above. 128x64 at 3x3 screen pixels, white on dark blue. Opens with F12, which is **Shift+Help** on the user's A500
  keyboard adapter (Ctrl+Help = Shift+F12 = the Companion's system menu). Menu > Machine has a button per machine; an action that sets `M`
  also saves it in the Pico's flash (`acorn_choose`). The shell's `key` command goes straight to the core and can't open the menu.
  Co-pro and Video are kept in the Pico's flash too (`rp2040/acorn.c`, checked by the user 2026-12-20): saved when changed and by
  "Save settings"; Co-pro per machine (it only acts on the Beeb and Master), Video shared. DVI mode itself hasn't been tried.
  **Keyboard: Typing/Games and PC keys: UK/US** in the menu too (2026-12-21, checked by the user): letters K and U, which the core ignores; the Pico
  applies and saves them (`acorn_keys_from_menu`) and keeps them in step with Ctrl + right Alt + K and `keyboard`. **A pad's Options button opens the
  menu** (`hid_gamepad_trigger()`: button 7 on an Acorn core unless an ini sets `[menu] gamepad_trigger`; D-pad, Cross = select, Circle = back).
- **The Pico reads the SD card (2026-12-21, checked on Acorn-1):** while the machine is held in reset the bridge gives the card to
  `fpga/common/acorn_sdc.vhd`, which answers FPGA-Companion's SDC target (status, MCU read/write) as NanoMig does, so the Pico's own
  `sdc.c`/FatFs work unchanged (keeps the Amiga merge possible); the rest of the time the core has it (status then says busy). Simulation:
  `bash fpga/sim/run_sdc_tb.sh` in WSL (GHDL installed there). At its start the Pico renews the hold (`R=1`), mounts the card, reads `config.ini`
  (WiFi) and BEEB.MMB's catalogue (`acorn_disks.c`; `machine` reports "card: 628 disks ... read in 311 ms") and skips the Amiga-only
  steps (title list, disk images, WHDLoad pad maps, a card `config.xml`). MMFS afterwards checked by the user: `*DCAT`, Chuckie Egg, Beeb games.
- **Disks in the on-screen menu (2026-12-21, used by the user: "works great"):** `<fileselector ext="mmbdisk">` lists the disks read at the start, by letter
  then name, only the running machine's (Electron: 511 on or ELK); choosing one does the launcher's sequence (full reset, `*DIN 0 <n>`, the second side
  in drive 2 by `web/library.py`'s rule (119 pairs, Bad Apple included: played to the end from the menu by the user), Shift+Break with Shift held 2 s).
  **On the Atom** (2026-12-21, a game started by the user): the Atom Software Archive's 1105 titles (`ASA/MNUG/MENU2`, read at the start with
  BEEB.MMB: 547 ms together), by letter; choosing one does the full reset, then `*CWD /ASA/MNUG`, `*RUN <number>` (150 ms between keys).
- **Cold start fixed (2026-12-21):** after a power-on the Beeb's/Master's bridge clock (PLL on the board's clock chip, set up by the BL616 then) is not
  settled when the FPGA first answers: about 200 ms of status replies with wrong bits, the menu read failed (no menu, no Options). The Pico now waits for
  five identical status replies (`acorn_status_settle`, ~0.3 s). `machine trace` shows the start step by step with times.
  Flash 0-4 MB = `acorn_cores.bin` md5 252a5e75... (Beeb and Master with the CMOS, 2026-12-22; Electron and Atom from `ac5ce42`; read back
  identical; the one before: `fpga/out/acorn_cores-before-cmos.bin`), Pico = `clock1` (with `menu1`'s Machine menu mark).
- **The Master's CMOS RAM survives a power-off (2026-12-22, checked by the user: `*CONFIGURE MODE 3`, core reloaded, it came up in mode 3):**
  `fpga/common/acorn_cmos.vhd` (SPI target 0x41, simulation `fpga/sim/run_cmos_tb.sh`) watches the core's RTC RAM through its second port;
  the Pico asks once a second, saves CMOS 0-49 in its flash 2 s after the last change, and writes them back at each start before the reset
  ends (`machine trace`: "cmos restored"; `machine cmos [forget]`). `patch_rtc` now changes only the co-processor bits at the end of the
  reset (upstream wrote whole bytes 10/15/16 from the Dock's DIP switches).
  **The Master's clock (2026-12-22, `PRINT TIME$` right, checked by the user):** the core's RTC doesn't tick (the Dock's PCF8583 fed it); the
  Pico writes its network time (SNTP) into RTC registers 0-9 once a second, BCD, via the same target (`cmos_clock`; ~40 us a second).
  Local time from `config.ini`'s `[NTP] TIMEZONE=0, DST=1` (added to the card 2026-12-22; it had none; old copy `downloads/sdcard/config.ini.before-ntp`,
  holds the WiFi password, never commit). A time set on the Master is overwritten within a second; no network = clock stays put.
  RAM loads take the `.fs` file (`-m fpga/out/<core>-slot0.fs`): the `.bin` fails ("FAIL" after "Done") and the board starts from flash.
- **AMX mouse on the Beeb and Master (2026-12-21, checked by the user on both):** a USB (or Bluetooth) mouse on the Pico; the Pico already sent
  its reports (HID CMD 2), the bridge now plays a PS/2 mouse (`acorn_mouse.vhd`, `ps2_dev` MOUSE) to the core's own AMX block on the user port
  (`quadrature_controller`: CB1/PB0 = X, CB2/PB2 = Y, PB5-7 = buttons). Simulated against upstream's controller (`fpga/sim/run_mouse_tb.sh`).
  Checked with a machine-code loop drawing with the mouse (a BASIC loop is too slow to read the direction). AMX software needs the AMX ROM, not
  in the collection (disk 913 AMX Art has the Electron one). The Atom's mouse is a pointer for the GODIL video, not done.

- **WiFi (2026-12-21):** the Pico joins the network in the card's `config.ini` by itself (`davesoffice`, DHCP, was 192.168.1.90; `wifi status` over
  Bluetooth tells). Telnet and FTP work over it. While the machine runs, any card access by the Pico holds the machine in reset (the FPGA then gives
  the card to the Pico); 4 s after the last sector the Pico re-reads its disk lists if it wrote, and lets the machine go (it starts afresh).
  FTP: listing 0.9 s, 200 KB written in 2.6 s. Core ID: the Pico knows our cores by the status reply's fifth byte, A0-A3 (NanoMig sends 00
  there, so the Acorn code stays off with an Amiga core); the generic core-ID byte stays 0, nothing to change for the merge.
- **Add disk (launcher, 2026-12-21):** `web/adddisk.py` (page: Add disk on the start page; also a command) writes an .ssd/.dsd into free slots of
  `BEEB.MMB` on the card over WiFi (FTP REST+STOR, in place) and into the PC's copy; Beeb below 511, Electron from 511, a .dsd's sides as `...0`/`...1`
  side by side (the second-side rule). Added disks: `web/added.json` (in git), listed in their machine's games list. Podd added as disk 5 by the user.
- **Fast switching (2026-12-20):** `acorn_hop()` steps through the chain to the saved machine first thing after the Pico's start (it
  used to restart itself at every core, about 3 s a step) and there is no 2 s wait for an SD card. Measured with `machine`: 50 ms
  from the Pico's start without steps, 0.5 s with two; `switch_machine.py`'s 16-17 s is the PC's Bluetooth reconnect.
- **Dead Electron with a blank screen, cause found and fixed in the core (2026-12-20; fixed Electron and Atom are in Acorn-1's flash, checked by the user from the menu):** the memory controller ignores a write that comes
  during a refresh, and the Electron and Atom refresh in step with the processor clock also while their ROMs are copied from the flash, so on some starts the copy
  was damaged (21 of 100 resets; with the fix 0 of 100). `patch_refresh()` in `patch_top.py` stops the refresh during the copy. The Beeb and Master don't refresh that way. The weak spot is upstream's: write-up and draft pull requests in `docs/upstream-rom-copy-refresh.md` (nothing sent; the user decides). A start
  with `DEBUG_LEDS=1` reports two checksums of the ROMs (from the flash, read back from memory; both F38E when right) and what the processor runs.
  COM7 can go silent after loader use: replug the Nano's cable.

- **Start-up sounds: left as they are (user, 2026-12-20), details in `docs/startup-sounds.md`.** The very short or missing second beep is
  in hoglet67's unmodified cores too; our Master's is high-pitched for an unknown reason, but `VDU 7` is right. Look again if a
  program plays wrong notes.

- **SD card (2026-12-20): one card for Amiga and Acorn; games load with MMFS on Acorn-1 (checked by the user: `*DCAT` = 627 disks, `*DIN <n>` then Shift+Break);
  the Master, the Atom's files and NanoMig with this card not confirmed.** The user wants both on one card, and later the Nano to
  switch between Amiga and BBC: **never format this card** (64 GB, FAT32, label AMIGA4, the Amiga files are the user's). The files of hoglet67's
  `multi_disk_image.img` (git-ignored `downloads/sdcard/`) were added beside the Amiga ones: `BEEB.MMB` (Beeb, Master, Electron: MMFS is in their
  ROMs; must lie in one piece **and in the card's first 4 GB**: MMFS counts 256-byte blocks in 24 bits, beyond that it
  reads, and would write, inside other files. So 226 ADFs of `Games\A` and `Games\B` were moved up the card; backup in `downloads/sdcard/amiga-moved/`.
  Don't delete and copy `BEEB.MMB` again without checking its place: `downloads/sdcard/place_beeb.py` put it there) and `MENU`, `LIB`, `MANPAGES`, `ASA` (Atom). The Master's ADFS partition of that image is not on it.
- **Web launcher (`web/`, 2026-12-20; looks like amiga-tango's, its own code):** `python web/server.py` -> http://localhost:8082/ (`--lan` for phones). Needs `bleak`.
  It types on the machine through the Pico's `key` command over this PC's Bluetooth (`pico.py`; holds the Pico's only link until 4 idle
  minutes, so `tools/*.py` can't connect meanwhile): machine switch, Ctrl+Break, `*DIN`, then `CHAIN`/`*RUN` or Shift+Break. Titles
  (`library.py`) come from the menu indexes inside the disk collection on this PC: 1215 Beeb titles from disk 0's packed `D.GAMES` (format described there), 603
  Electron ones from `GAMDATA`, 1105 Atom ones from the archive's own menu (`atom.py`; format described there).
  Zalaga started from the page with the Electron running (22 s, checked by the user); a second-side Beeb title too (Missile Strike); an Electron title too (Chuckie Egg: Shift has to stay down about 2 s after Break there); an Atom title loads (so the Atom reads this card), Galaxians played (keys in its note).
  All commands go in one BASIC line (`OS."DIN 0 161":...:PA.=&1900:CH."..."`), and the keys in groups of up to about 15 per Bluetooth message (only Beeb and Master: on the Electron that lost letters, "No such variable", shown in the simulation too; there it also waits 40 ms before each key: key messages less than about 10 ms apart lose keys, "Bad command"), so nothing waits
  between lines. The reason it used to:
  after `*DIN` it waited 1.2 s: typed 0.3 s later, the next line lost its first letters (Citadel: "Mistake"; the wait fixed it, checked by the user).
  **"Language ?" on the Beeb (2026-12-20, after Citadel):** no BASIC found at a reset; Ctrl+Break didn't cure it, a full reset (the Pico's `reset`: ROMs copied from the
  flash again) did (checked by the user). So the launcher does one before each Beeb or Master title and on "Reset Acorn". Cause not found: the core should block writes to BASIC's
  slot, and nothing in Citadel's files was seen to write there. If it comes back, note the game played before; after various games, suspect the core's memory.
  The Electron gets the full reset before each title too (since 2026-12-20: Elite gave "Bad command" after it had been played; not reproduced in the
  simulation; the core keeps the F1-F4 speed and memory-board mode through Ctrl+Break, only the power-up reset clears them). With it Elite loaded again (user); the cause itself wasn't seen.
  On the Electron a disk's own start is typed (`OS."EXEC !BOOT"`, or RUN/LOAD as its boot option says) instead of Shift+Break: Elite on 912 ended at `>` twice with Shift+Break (more likely the garbled typing below); runs now (user, 2026-12-20)
  on the board (cause not seen); in an Electron simulation (6502, this core's ROMs, MMFS, the card image) all 251 such disks start the same either way.
  Disks from 511 on are for the Electron (the launcher had some under Beeb: Elite on 912 crashed after its title picture on the Beeb and Master, 2026-12-20).
  The full reset needs no Ctrl+Break after it (BASIC after 3 s on the Beeb, 4 s on the Master).
  Before a Beeb or Master title it also switches the co-processor off (`set C 0`, then the full reset); the setting saved in the Pico stays.
  **MMFS answers OSWORD &7F only while FILEV is its own** (`SERVICE08` checks &212 = &FF1B): a loader that takes FILEV and then reads
  with OSWORD &7F gets nothing back, result 0. Airlift (disk 196, its `INIT`, the only such file in the collection) gave "Bad program"; the launcher now
  `*LOAD`s it and runs it without line 0 (`SKIP_LINE_0` in `server.py`; played by the user 2026-12-21). Write-up, scan of the whole
  collection and a draft upstream issue: `docs/upstream-mmfs-osword7f.md` (nothing sent; Revs, Firetrack and Red Arrows, the other suspects, run: user 2026-12-21).
  Same document, second issue: a game that calls service 2 and then `*DISC` makes MMFS put its default disks back after the launcher's full reset or
  Ctrl+Break (Cholo froze at a door); `*FX253,0` for those disks (`SOFT_BREAK_DISKS` in `server.py`; Cholo, Firetrack's second world and
  the Electron Pipe Mania checked by the user 2026-12-21). **Electron core: F1-F4 set the CPU speed** (1/2/4/8 MHz, kept through Ctrl+Break):
  games that use function keys freeze; the Electron Pipe Mania's joystick options can't work here (Plus 1 ADC, BBC user port).
  Stryker's Run on the Master (Machine: Master on its page; better graphics than on the Beeb) checked by the user 2026-12-20.
  Before `CHAIN` it types `PAGE=&1900` (or the title's own address, from the table in `D.GAMES`), as the disks' menus do: BASIC starts lower here, and machine code
  kept behind a BASIC program is called at fixed addresses (Mr Ee: error at line 50).
  The Atom's ROM takes a key only after all others are up (and 0.1 s more): fast typing loses letters (the T of LIST), as on a real one.
  Atom: `*CWD /ASA/MNUG`, `*RUN <number>`, after a plain Break: **Ctrl+Break leaves the Atom's card interface off**; Shift+Break opens the archive's menu.
  No Master section: the collection has two Master versions (Elite, Dunjunz: they start on the Master), its ADFS partition only Panos tools.
  The A500's Caps Lock counts as held while its light is on, and Break doesn't clear held keys in the Beeb core: typed lines then came out in lower
  case without shifted characters. So the launcher taps Caps Lock, Shift and Ctrl before each Ctrl+Break (checked by the user).
  **Test joystick** button: shows on the Beeb's or Master's screen what it sees (`ADVAL`). Checked by the user on the Beeb, left port: fire and all directions right.
  Each title has an editable note on how to start it (`web/notes.json`, in git: commit it when the user has added some).
  **Controls** page per title (`web/controls.json`, in git): the buttons of a USB or Bluetooth pad as Acorn keys or joystick actions, through the Pico's `padmap` command
  (amiga-tango's, live mapping only: the Pico can't read the card here). Play clears the old mapping and sends the title's at the end; the Pico forgets it when it
  restarts ("Send to the controller now"). Not for 9-pin joysticks, whose signals don't go through the Pico. Played with the PS4 pad (USB) by the user 2026-12-20.
  What the launcher did on the board, with times: `web/data/actions.log` (look there first when a game "resets by itself": the Play button kept the browser's focus
  until 2026-12-20, so Space or Enter on the PC's keyboard pressed it again).
  **Pictures, descriptions, instructions (2026-12-20):** `tools/fetch_media.py pictures|wikipedia` fills git-ignored `web/media/` (copyrighted: PC only): 1,383 Beeb and Electron
  titles have a screenshot from the GitHub project `stardot/bbcmicro.co.uk` (never from that web site: its robots.txt forbids it; Electron titles show the BBC version, labelled), 300 an introduction
  from Wikipedia. The Atom has no picture source. `web/instructions.py` reads instructions from the disks when a title's page opens (nothing stored). The user's own
  descriptions: `web/descriptions.json` (in git); own or removed pictures: `web/data/` (not in git).
  Zalaga with the joystick: Space, then J on the game's own title screen (not before), then fire (checked by the user).
- **Bad Apple (Bitshifters demo, disk 360; 2026-12-20): the whole film is on the card and in the PC's image (compared: identical, `BEEB.MMB` still in one piece at its place); plays very well on Acorn-1 (user, 2026-12-20).** The collection has only side 1 (it crashed after 1:41). `tools/bad_apple.py
  <BEEB.MMB or .img> [--write]` puts side 2 into the empty disk 361 in place and changes two bytes of the player; it was run on the card's `BEEB.MMB` **and** on
  `downloads/sdcard/multi_disk_image.img`, and the launcher types `DIN 0 360` and `DIN 2 361`. Uneven music, cause (found in a 6502 simulation; the fix works on the
  board): the player's sound routine ends with `CLI`, so the picture's timer can interrupt the music routine; if the timer starts at an unlucky moment of the screen's
  cycle, up to 34 of 50 beats a second are left out. With the two bytes changed (`PHP`/`PLP`) none were, over the whole film, at any moment tried.
- **Tools over Bluetooth** (Acorn-1's Pico is `2C:CF:67:EC:50:E2`, named **Acorn-1** since 2026-12-21 (`name Acorn-1`: `[NETWORK] NAME` in the
  card's `config.ini`, it was Amiga-4 there), `acorn-1.local` on WiFi; other Picos nearby belong to the Amigas, never use those): `tools/pico_cmd.py <command> ...`, `tools/type_keys.py 'text\n'` (Electron layout), `tools/switch_machine.py`.
- New Pico firmware: both USB cables out, hold BOOTSEL, Pico cable in; check the serial, copy the UF2 to the RP2350 drive;
  then the Nano's cable. (The Nano's cable powers the Pico too, so it must come out first.)
- **Keyboard layouts (`rp2040/acorn_keys.c`; checked by the user 2026-12-20: symbols on the Master and Electron, Break, Ctrl+Break, games mode; Beeb and Atom not tried):**
  a key types the symbol printed on it, on every machine. The user's keyboard is an A500 one (UK shape, **US symbols**, two blank keys: pound
  beside Return, `\` `|` beside left Shift) on a USB adapter (amiga-tango `firmware/amigakb`, USB 2341:8036); any other keyboard is a PC one, UK
  or US (`keyboard uk|us`). Break = **Del** on the A500 keyboard (user's choice), Pause on a PC's; Copy = Help or left Amiga. Left Alt (Shift Lock on the Beeb/Master) does nothing while typing by label: new in `acorn7`, not tried by the user yet.
  Games mode (keys by position): Ctrl + right Alt + K or `keyboard positions|labels`. Kept in the Pico's flash.
  The A500's Caps Lock can't be held (its keyboard reports only the light), so since `acorn9` it is a 50 ms tap, and in games mode the A500's Ctrl = Caps Lock
  and left Alt = Ctrl (Atom: left Alt stays REPT, left Amiga = Ctrl); Ctrl+Del stays Ctrl+Break. Played by the user 2026-12-20 ("at least playable").

## To do

1. The AMX ROM for the Beeb/Master (the user's to find) and AMX software to try; the Atom's GODIL pointer mouse if any software wants it.
2. The ICE-6502 debugger: only when a fault needs it
   (user, 2026-12-21), then as a build option (`DEBUGGER=1`, like `DEBUG_LEDS`) for a test core in RAM (check it fits with the bridge and menu).
3. Later, with the combined Acorn/Amiga/C64 system: updating a board from a USB stick without a PC, design in `docs/usb-stick-updates.md` (nothing built; measure the
   rescue core's size before fixing that system's flash layout).
