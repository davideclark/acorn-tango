# Acorn Tango: design (draft, 2026-12-19)

Goal: run hoglet67's **TangNano20KMultiboot** (Beeb, Master, Electron, Atom) on the **Amiga Tango hardware** (Tang Nano 20K
plus Pico 2 W on the dual-DB9 shield). The Pico takes over everything the **TangNano20K Dock** board
(https://github.com/hoglet67/TangNano20KDock) does for the multiboot cores.

Upstream is pinned as a submodule: `upstream/TangNano20KMultiboot` at `5bef5e6` (tag `release_11`), with its own submodules
BeebFpga `49c63cc`, MasterFpga (= BeebFpga, same commit), ElectronFpga `bed9140`, AtomFpga `7798c46`.

## 1. What the multiboot cores expect from the Dock

All four cores' top levels have the same Dock-facing ports:

| Port | Dock function | Tang pin |
|---|---|---|
| `sys_clk` | Beeb/Master: MS5351 CLK2 **135 MHz**; Electron/Atom: 27 MHz crystal | 13 / 4 |
| `audio_clk` | MS5351 CLK1 **24.576 MHz** | 11 |
| `btn1`, `btn2` | Tang S1 (power-up reset), S2 (config modifier / HDMI-DVI) | 88, 87 |
| `key_conf` | UPDATE button / KeyConfig jumper: core switch (long = next core, short = default core) | 75 |
| `reconfig_n` | multiboot: jump to the next core's bitstream | 9 |
| `ps2_clk`, `ps2_data` | PS/2 keyboard | 73, 74 |
| `ps2_mouse_clk`, `ps2_mouse_data` | PS/2 mouse (Beeb: AMX mouse) | 85, 80 |
| `js_clk`, `js_load_n`, `js_data` | 17-bit 74LV165 chain: switched joystick(s), fire, light-pen strobe **and the config jumpers** | 71, 72, 76 |
| `vga_*` | VGA/sRGB DSub **or** the PiTube bus (build flavour) | 25-31, 77 |
| `audiol`, `audior` | 1-bit PWM audio, or I2C to the ADS1115 (analog joysticks) and the RTC | 42, 41 |
| `i2s_*`, `pa_en`, `audio_spdif` | I2S DAC, amplifier enable, SPDIF | 48, 56, 55, 54, 51, 86 |
| `uart_tx`, `uart_rx` | USB UART (Beeb serial or the ICE-6502 debugger) | 69, 70 |
| `tf_*` | SD card in **SPI mode** (MMFS / AtoMMC) | 81-84 |
| HDMI, LEDs, WS2812, SPI flash, SDRAM | on the Tang itself | |

The jumpers matter most. `multiboot.vhd` reads `jumper(1:0)` at the end of power-up reset and, if it differs from the
core's own ID, pulses `reconfig_n` to load the next core in the flash chain (Beeb, Master, Electron, Atom, Beeb ...).
That is how the default core is chosen. The other jumpers set the co-processor, HDMI/DVI, the VGA format, the UART
routing and analog vs switched joysticks (see the multiboot wiki).

## 2. What our hardware has on those pins

The shield wires the Tang like NanoMig's `nanomig_hdmi.cst` (amiga-tango `src/NanoMig-up/src/tang/nano20k/`):

| Tang pin | Dock / multiboot | Our shield | Conflict? |
|---|---|---|---|
| 41 | `audior` (PWM / I2C SDA) | Pico GP19 MOSI -> FPGA (`companion_din`) | **yes** |
| 42 | `audiol` (PWM / I2C SCL) | FPGA -> Pico GP16 MISO (`companion_dout`) | **yes** |
| 51 | `pa_en` | FPGA -> Pico GP22 IRQ (`companion_intn`) | **yes** |
| 54 | `i2s_din` | Pico GP18 SCK (`companion_clk`) | **yes** |
| 56 | `i2s_bclk` | Pico GP17 CSn (`companion_ss`) | **yes** |
| 25-30 | VGA / PiTube | DB9 port A (`joya[5:0]`) via 2N7002 shifters | **yes** |
| 31, 77, 73, 74 | VGA vs, VGA hs, PS/2 keyboard | DB9 port B (`joyb[3]`, `joyb[2]`, `joyb[0]`, `joyb[1]`) | **yes** |
| 49, 52 | unused | DB9 port B (`joyb[4]`, `joyb[5]`) | no |
| 71, 72, 76 | joystick shift register | (NanoMig: MIDI out/in; 76 goes to the BL616) | not on the shield (to confirm against the netlist) |
| 80, 85 | PS/2 mouse | the Tang's SD slot DAT2/DAT1 (unused in SPI mode) | no PS/2 mouse there |
| 53 | unused | buzzer | no |
| everything else | HDMI, SD, flash, LEDs, buttons, clocks, UART | same | no |

So **the release images can't be used as they are**. They drive the Pico's SPI lines and the DB9 shifter lines. There is
no PS/2 keyboard or mouse, and no 74LV165 chain, so the jumpers read as all "off" and only the Beeb (core 0) boots. We
lose nothing we need: audio goes over HDMI, and there's no VGA or PiTube on this board.

## 3. Architecture (recommended)

> **As built (2026-12-20), where it differs from the plan below:** there is no wrapper. `fpga/patch_top.py` patches a copy of
> upstream's top and adds `fpga/common/acorn_tango_bridge.vhd` inside it (a wrapper broke Gowin's SDRAM inference). The reset
> timeout without a Pico is 6 s, and the core then stays where it is. The shift register image is the Dock's v1.00 layout (two
> joysticks). The machine choice and the menu's settings are kept in the Pico's own flash (`rp2040/acorn.c`). The Dock's
> KeyConfig link is tied on inside the cores (`btn3 => '0'`), or they would ignore the machine choice. Added since (2026-12-21/22):
> the Pico reads the SD card while the machine is held in reset (`acorn_sdc.vhd`), the AMX mouse (`acorn_mouse.vhd`, Beeb and
> Master), and the Master's CMOS RAM and clock (`acorn_cmos.vhd`, SPI target 0x41: the Pico keeps CMOS 0-49 in its flash and
> writes its network time into the RTC registers once a second, standing in for the Dock's battery-backed PCF8583).

**Speak the FPGA-Companion (MiSTle) SPI protocol on the FPGA side of each Acorn core**, so the Pico runs the
FPGA-Companion firmware we already have, as our own copy in `pico/FPGA-Companion` (section 8), with an Acorn profile.

Why: the Pico side already does almost everything the Dock did, and more:
- USB keyboard -> **PS/2 Set-2 scancodes** are already sent over SPI: `ps2helper.c` (`kbd_tx_hid_ps2_make/break`,
  `SPI_TARGET_HID / SPI_HID_KEYBOARD`, HID code followed by the PS/2 bytes).
- USB mouse and the PS4 pad's right stick -> `SPI_HID_MOUSE` (buttons, dx, dy).
- USB and Bluetooth pads (PS4 incl. cable+Bluetooth handover, Xbox, padmap) -> `SPI_HID_JOYSTICK`.
- `SPI_TARGET_SYS`: core ID/status, buttons, `SETVAL` for menu options, reading the core's menu config, LEDs, IRQ.
- An on-screen menu, WiFi, telnet, FTP, and the BLE link to the control screens.

The FPGA side gets a **wrapper top level** per core, `acorn_tango_<core>.vhd`. It instantiates the unchanged upstream top
entity and adds:

```
 Pico 2 W  ==SPI (41,42,54,56) + IRQ (51)==>  mcu_spi + sysctrl + hid     (MiSTle Verilog, as in NanoMig)
                                                 |  PS/2 bytes   -> ps2_kbd_dev  -> core ps2_clk/ps2_data
                                                 |  mouse dx/dy  -> ps2_mouse_dev -> core ps2_mouse_clk/data
                                                 |  joysticks + DB9 A/B pins  -+
                                                 |  jumpers (menu options) ----+-> sr165_emu -> core js_clk/js_load_n/js_data
                                                 |  reset / core switch        -> core btn1 / key_conf
 DB9 A (25-30), DB9 B (73,74,77,31,49,52) -------+
```

- **`sr165_emu`**: an emulated 74LV165 in the FPGA, clocked by the core's own `js_clk`/`js_load_n` and shifting out
  the 17-bit image the core expects (the v1.01+ board layout, `sr_mirror(0)=1`). That gives joystick, fire 1/2, the
  light-pen strobe and the 8 jumpers.
- **Jumpers come from the Pico** (menu options saved in the Pico's ini). After every reconfiguration the FPGA starts
  fresh, so the wrapper **holds the core in power-up reset (`btn1`) until the Pico has sent the jumpers**, with a
  timeout of about 1 s that falls back to defaults (Beeb, HDMI) so it still boots without a Pico. Choosing a core is then
  setting `jumper(1:0)` and pulsing reset: the existing multiboot chain does the rest.
- **PS/2 device emulators**: the cores' keyboard (`keyboard.vhd`/`ps2_intf.vhd`) and mouse (`mouse/ps2interface.vhd`)
  interfaces are PS/2 *hosts*. The mouse host sends commands (reset, enable streaming) and waits for `FA` acks. So the
  wrapper needs small device-side PHYs: send bytes from a FIFO, receive host bytes, and ack them (`FF` -> `FA AA 00`,
  others -> `FA`).
- **Unused Dock ports** are tied off inside the wrapper (VGA/PiTube, I2S, PWM, SPDIF). With the I2C pins tied high the
  analog-joystick detection stays off (`enable_i2c <= audiol or audior` happens at power-up: needs checking, see risks).
  As built: `IncludeAnalogJS` is off, so no analogue joysticks and no Dock RTC/CMOS over I2C; the CMOS RAM's second port
  goes to the bridge instead (see the note at the start of this section).

Phase 2 (later): an OSD overlay on HDMI. That needs a hook into each core's video path, a small upstream patch rather
than a wrapper. Until then the menu can live on the control screens, the web page or telnet, which all reach the Pico.

### Alternative considered: our own small protocol and our own Pico firmware
Simpler FPGA side, but it rebuilds USB host, Bluetooth pads, WiFi, padmap and the screen link from scratch. Rejected
unless the MiSTle modules don't fit in the larger cores.

## 4. Build

Same approach as upstream's `build.sh`: copy each core's Gowin project and patch it at build time. We add the wrapper,
the MiSTle files and our `.cst` (the shield pin map). The upstream submodules stay untouched. The toolchain is Gowin
**V1.9.12.04**, already installed for amiga-tango (WSL `~/gowin-1.9.12.04` and Windows `C:\Gowin\Gowin_V1.9.12.04_x64`).
Upstream's build forces `place_option 1` only for 1.9.10. The flash image layout stays upstream's: cores at 0, 1, 2 and
3 MB, ROMs at 5 MB, 6 MB in all.

## 5. Risks and checks

1. **Logic space.** The Beeb/Master cores are large. Check upstream's utilisation in the build reports first. The
   `nodebugger` flavour frees the ICE-6502, and PiTube/VGA logic can be dropped (`IncludeCoProExt`, `IncludeVGA`
   generics) to make room for the MiSTle modules.
2. **Internal tri-states.** The core tops have `inout` PS/2 and audio/I2C ports. Wrapping them unchanged depends on
   GowinSynthesis resolving internal tri-states. If it won't, use a small build-time patch that splits those ports into
   in/out. Prototype on the Atom first (smallest core, quickest build).
3. **MS5351 clock generator.** The Beeb/Master need CLK2 = 135 MHz and CLK1 = 24.576 MHz, set once through the BL616
   (BeebFpga wiki, "Programming the MS5351 clock generator"); the setting persists. Check it doesn't upset NanoMig
   before doing it on a board that goes back to being an Amiga (NanoMig uses the 27 MHz crystal on pin 4; pin 13 is its
   unused BL616 SPI clock).
4. **The flash is shared.** A 6 MB multiboot image overwrites the Amiga core and its Kickstart. Use the test board only,
   and identify the board before flashing (amiga-tango rule).
5. **SD card.** The Acorn cores own the card (SPI mode, MMFS `BEEB.MMB`, AtoMMC, ADFS partition). The Pico can't share it
   the way NanoMig does, so FTP-to-card through the Pico doesn't apply. Copy files by card reader for now.
6. **Release images on this board** (phase 0 only): they drive pins 25-31, 77 (DB9 shifters) and 41, 42, 51, 54, 56
   (the Pico's SPI pins). Safe only with **the joysticks unplugged and the Pico in BOOTSEL** (all its pins inputs).

## 6. Plan

> **Status 2026-12-22:** phases 0-3 done: all four machines bridged, joysticks, AMX mouse, OSD menu with machine, settings
> and disk choice, SD access for the Pico, WiFi (telnet, FTP, Add disk), the web launcher, and the Master's CMOS RAM and
> clock. Current state and to-do list: `CLAUDE.md`.

- **Phase 0, board check (no new code):** on the test board, joysticks unplugged, Pico held in BOOTSEL: program the
  MS5351, flash `release_11`'s `tang20k_nodebugger_pitube/multiboot_cores_and_roms.bin`, write the sample SD image to a
  card. Expected: the Beeb's boot screen and sound on HDMI, MMFS reading the card (no keyboard yet). This proves the
  clocks, HDMI, SDRAM and SD on our board.
- **Phase 1, Atom with the wrapper:** `sr165_emu` plus the reset hold, then `mcu_spi`/`sysctrl`/`hid` and
  `ps2_kbd_dev`. The Pico on FPGA-Companion with an Acorn core ID: typing on a USB keyboard reaches the Atom.
- **Phase 2:** the same wrapper on the Electron, Beeb and Master. Joysticks (USB, Bluetooth, DB9), mouse (AMX), and
  jumpers as Pico menu options. Core switching from the Pico. Full 4-core multiboot image built by our `build.sh`.
- **Phase 3:** the launcher side (screens, web, phones: choose the machine and the disk), and the OSD overlay.

## 7. The test board: Acorn-1 (was Amiga-4)

The user's test board for this project (decided 2026-12-19). It was **Amiga-4**, built 2026-12-16 for the rehearsal of
Steve's visit (amiga-tango `docs/steve-visit-2026-12-17-rehearsal.md`): Tang with NanoMig v0.22 and Kickstarts (factory
demo backed up as `amiga4-*`), Pico 2 W `ble2b64` named "Amiga-4" (WiFi davesoffice, 192.168.1.90), a 64 GB card with
Steve's title list v3694. Its debugger reports serial `2025030317`, which is the newer BL616 firmware with the
pull-down: no 15K resistor needed on KeyConfig.

- Rename the Pico to "Acorn-1" (`name` command) the first time it runs our firmware.
- Before every flash, make sure the board on USB is Acorn-1. Every Tang reports the same USB serial, so read the core
  back and compare, and check the Pico's `name` reply (`ble_shell.py` talks to the first Pico it hears).
- Its 64 GB card is an Amiga card. As built, the Acorn files were added beside the Amiga ones (one card for both; never
  format it): see `CLAUDE.md`.

## 8. Standalone now, integration later

Everything here is standalone, so a dead end can't break the Amiga systems:

- **Pico firmware:** `pico/FPGA-Companion` is our own copy of amiga-tango's FPGA-Companion fork, imported with full
  history by `git subtree` from `local/ble` at `bfcf5d0` (the build on Amiga-1 as `ble2b66`). Acorn changes are made
  here only, never in amiga-tango's `src/FPGA-Companion`.
- **Build:** `tools/build_pico.py` (copied from amiga-tango with its helpers `bin2uf2.py`, `picotool_shim.c` and
  `patches/`) builds from this repo. It fetches pico-sdk 2.2.0 and BTstack into this repo's git-ignored `toolchain/`.
  Only the ARM GCC and the host tools (cmake, ninja, a host gcc) are shared with the PC.
- **FPGA:** the upstream cores come from the `upstream/` submodule, and our wrappers and build scripts live in this
  repo. Nothing is taken from amiga-tango's NanoMig trees: the MiSTle Verilog we need will be copied in.

**How to integrate later (when both work):**

1. **One Pico firmware for both.** Keep Acorn changes to FPGA-Companion as separate commits, behind the core ID the
   FPGA reports (`SPI_SYS_STATUS`), so Amiga behaviour is unchanged when an Amiga core is loaded. Then
   `git subtree split --prefix=pico/FPGA-Companion` gives a branch with the same history as amiga-tango's `local/ble`,
   which can be merged or cherry-picked there (and amiga-tango's later commits pulled here with `git subtree pull`).
2. **One flash for both.** The Tang's flash is 8 MB: the multiboot image uses 6 MB and NanoMig plus Kickstart need
   their own space, so an Amiga core can't simply join the chain as a fifth core. To be worked out then: a smaller set
   of Acorn cores, a separate SD-loaded core, or the Pico choosing what to flash.
3. **One launcher.** The screens, web page and phones would offer "Acorn" machines next to Amiga titles. The Pico's
   `name`, telnet and BLE link work the same, so the launchers only need a machine type.

4. **Updates without a PC.** A board should be updatable from a USB stick, later over WiFi: design in
   [usb-stick-updates.md](usb-stick-updates.md). It needs room for a small rescue core at the start of the flash, so settle that
   before fixing the shared flash layout of point 2.

Keep the two Pico firmwares' telnet commands compatible (same names, same reply formats) so that merge stays easy.
