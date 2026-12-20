# Upstream issue: memory refresh can damage the ROM copy (Electron and Atom, Tang Nano 20K)

Written 2026-12-20. **Nothing has been sent upstream.** This has everything needed to decide later on a pull request; draft
text is at the end. Our own builds already have the fix (`patch_refresh()` in `fpga/patch_top.py`, commit `bce806b`).

## Summary

At every power-up reset the Electron and Atom cores copy their ROMs from the flash to the SDRAM. SDRAM refresh stays enabled during
that copy. The SDRAM controller ignores a write that arrives while it is refreshing, so if the two line up, bytes of the ROMs
are never written. Nothing checks the copy, and the machine starts with damaged ROMs.

**What it looks like:** a blank screen, or a start message and then nothing. No beep from `VDU 7`, no reaction to Break. Break and Ctrl+Break don't
help, because they don't repeat the copy; a power-up reset does, and usually cures it. HDMI output itself goes on working.

**Fix:** no refresh while the copy runs. One line in each core's `mem_tang_20k.vhd`:

```vhdl
-- before
ctl_rfsh_i   <= core_rfsh_stb;
-- after
ctl_rfsh_i   <= core_rfsh_stb and not i_bootstrap_busy;
```

## Where

| | ElectronFpga | AtomFpga |
|---|---|---|
| Repository | https://github.com/hoglet67/ElectronFpga | https://github.com/hoglet67/AtomFpga |
| Branch used by TangNano20KMultiboot | `dev` | `master` |
| Commit we looked at (`release_11`, `5bef5e6`) | `bed9140` | `7798c46` |
| File to change | `gowin/ElectronFpga_TangNano20K/src/mem_tang_20k.vhd`, line 162 | `gowin/AtomFpga_TangNano20K/src/mem_tang_20k.vhd`, line 162 |
| Refresh strobe made | `ElectronFpga_TangNano20K.vhd`, line 1053 | `AtomFpga_TangNano20K.vhd`, line 1056 |
| Other branches with the same line (2026-12-20) | `refactor`, `new_irq_timing` | `test_gowin_1_9_12_04` |

On 2026-12-20 no branch that has this file had a fix, and neither repository had an issue or pull request about it.

**Not affected: the Beeb and Master** (BeebFpga). Their `mem_tang_20k.vhd` has `ctl_rfsh_i => '0'`, so they never use this refresh.
Other boards' versions of the Electron and Atom were not looked at.

## How it goes wrong

1. The top level makes two strobes from the processor clock: `mem_strobe` on the rising edge of `phi2` (the processor's memory access) and
   `mem_refresh` on the falling edge. In normal running they are half a processor cycle apart and can't collide.
2. During the copy, `bootstrap.vhd` drives the memory with its own strobe, `bs_A_stb`: one pulse of one 48 MHz clock for each byte, a byte every
   16 clocks (about 0.33 us). It has no fixed relation to `phi2`. `mem_refresh` still reaches the controller.
3. `sdramctl.vhd` looks at `ctl_cyc_i` only in its `idle` state (lines 343-345). A refresh (line 360, then `refresh_auto`, line 400) takes it out of
   `idle` for `T_RFC` = 63 ns, 7 clocks of 96 MHz, plus the change of state. The request isn't kept: a `ctl_cyc_i` pulse (2 clocks of 96 MHz) that falls
   wholly inside a refresh is lost. `ctl_stall_o` says the controller is busy, but the bootstrap uses it only to wait for the SDRAM's
   initialisation, not for each byte.
4. Refreshes come at most every 1.8 us (`trfsh`). The processor's cycle is 24 or 48 clocks of 48 MHz (2 or 1 MHz), and the copy repeats every 16, so the two
   keep the same one or two relations for the whole copy. A start is therefore either clean or damaged in many places; which one is decided by the moment the
   reset ends.
5. The ROM area is set to zero before the copy, so a lost byte normally reads as 00.

Clock figures and line numbers in this section are the Electron's. Points 2 to 5 are from reading the code. That memory, not the flash, is what goes wrong, and that the one-line change cures it, was measured (below).

### Why upstream users may never have seen it

At power-up the original cores start their reset counter as soon as the FPGA is configured, together with everything else, so the relation should
be nearly the same at every start, and probably a good one. In acorn-tango a Pico ends the reset over SPI at a moment that varies, so every start is a new
throw of the dice.

`btn1` (pin 88, "Powerup reset") also restarts the copy at an arbitrary moment in the original cores, so pressing it should be able to trigger the
fault there. **Not tried.**

### Why switching the refresh off is safe

The copy writes addresses in order, and the low 10 address bits are the SDRAM row (`i_sdram_addr`, with the comment about the BBC refresh address). So every row that is used
is opened every 1024 bytes, about 0.34 ms, which refreshes it; an SDRAM row typically needs that only every 32 to 64 ms. `i_bootstrap_busy` goes low at the end of the copy, before the machine
leaves its reset, and refresh then works as before.

The contents of the main RAM aren't at risk either: it is in the same rows (the upper address bits are the column).

## Evidence

All on one board (Tang Nano 20K on our shield, Gowin 1.9.11.03), 2026-12-20, with a diagnostic build of **our** Electron core. After the copy it read all 256 KB
back and reported two checksums over the UART: of the bytes as they came from the flash, and of the bytes read back from the SDRAM. It also reported
the address the processor was running at.

| Test | Starts | Bad | What was wrong |
|---|---|---|---|
| Without the fix: switching from the Beeb to the Electron | 20 | 4 | SDRAM checksum wrong in all 4, flash checksum right |
| Without the fix: power-up resets from the Pico | 100 | 21 | SDRAM checksum wrong in all 21, flash checksum right |
| **With the fix:** power-up resets from the Pico | 100 | **0** | - |

- Every start with a right SDRAM checksum ended in the operating system's wait for a key; every start with a wrong one did not.
- The right checksum is `F38E` (release_11's Electron ROMs, 256 KB at flash 0x5C0000). Wrong ones differed each time, for example `F9CE`, `9447`, `2378`, `18D2`.
- The same diagnostic build with only the one-line change was used for the last row. Setup and hold had no violations in any of these builds.
- The normal (not diagnostic) Electron and Atom with the fix were then written to the flash; the user switched to them repeatedly from the menu and they
  started every time.

### Not tested

- The fault on the **unmodified** upstream cores, at power-up or with `btn1`.
- The **Atom without the fix**: it has the same design, but no failure was seen or counted. It only got the "starts every time" check with the fix.
- Other boards, and other Gowin versions.

## Repeating the test

**With our build:** `DEBUG_LEDS=1` with `fpga/build_core.sh electron` builds the diagnostic core (`patch_romcheck()` in `patch_top.py` adds the read-back). It reports on
the Tang's USB serial port, 115200 baud, 20 lines a second:

```
AT b=XX s=XX c=XX x=FFFFMMMMLLAAAAEEEEEEOO
```

`FFFF` = checksum from the flash, `MMMM` = read back from memory, `LL` = the loader's own self-check (ignore it: it reads 24 also on good starts),
`AAAA` = processor address + 1, then the external memory address and the opcode. For the failing version, take the `patch_refresh()` call out of `patch_top.py`. The Pico's
shell command `reset` does one power-up reset.

The checksum is 16 bits, starting at 0; for each byte: rotate left by one, then add the byte.

**With an unmodified upstream core** (worth doing before a pull request): press `btn1` about 50 times and count the starts that stay blank. At our rate about 10 would
fail. The Pico must be in BOOTSEL if this is done on our shield (see `CLAUDE.md`).

## Draft pull request

To be adapted for each repository; two separate pull requests, against `dev` (ElectronFpga) and `master` (AtomFpga).

> **Tang Nano 20K: no SDRAM refresh while the ROMs are copied from flash**
>
> `sdramctl` only looks at `ctl_cyc_i` when it is idle, so a write that arrives during an auto-refresh is lost. In normal running the refresh strobe (phi2 falling)
> and the memory strobe (phi2 rising) are kept apart, but during the bootstrap the writes are timed by the bootstrap state machine, with no fixed
> relation to phi2. Depending on when the reset ends, the two can collide and leave holes in the ROMs.
>
> This blocks the refresh while `i_bootstrap_busy` is high. The copy itself opens every row it uses about every 0.34 ms, so the data stays refreshed.
>
> I found this on a modified Electron core, where an external controller ends the power-up reset at a varying moment. With a read-back checksum after the
> bootstrap, 21 of 100 resets had wrong data in the SDRAM (the data from the flash was right each time); with this change, 0 of 100. I haven't seen it on the
> unmodified core, where the timing at power-up is probably the same each time, but btn1 might trigger it.

For the Atom, replace the last paragraph:

> I found this on a modified ElectronFpga core (21 of 100 resets had wrong data in the SDRAM, 0 of 100 with this change). AtomFpga has the same memory code. I haven't measured
> a failure on the Atom itself; with the change it starts reliably here.

## If upstream fixes it

`patch_refresh()` looks for the exact original line and stops the build with "the refresh signal was not found" if it has changed. After moving the submodule
to a version with the fix, remove that function and its call.
