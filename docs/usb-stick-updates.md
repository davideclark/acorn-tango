# Updating a board from a USB stick (design)

**Status 2026-12-20: an idea written down, nothing built or tested.** Wanted by the user for remote updates: somebody with a board
elsewhere should be able to update it without a computer. It belongs to the combined Acorn, Amiga and C64 system (one flash
layout, one Pico firmware), because the flash layout has to leave room for it from the start.

Words used: the *Tang* is the Tang Nano 20K with the FPGA and an 8 MB flash chip; a *core* is one machine's FPGA design in that
flash; the *Pico* is the Pico 2 W on the shield (the "hat"); the *rescue core* is the small core proposed here.

## 1. What the user does

1. Gets an update file (by mail or download) and copies it to a USB stick.
2. Plugs the stick into the hat's USB socket (or its hub) and chooses **Update**, in the on-screen menu or in a launcher (web, phone, control screen).
3. The menu or launcher shows what the file is: version, what it changes, and whether it suits this board. The user confirms.
4. The machine's screen shows progress (a launcher too, as far as it stays connected) and "don't switch off". The board checks what it wrote, restarts, and shows the new version.

No PC, no opening the case, no BOOTSEL button. If something goes wrong the board must still be able to start and try again.

## 2. How it works, in short

```
 USB stick --USB--> Pico --SPI link we already have--> rescue core --> Tang's flash chip
                     |
                     +--> the Pico's own flash (its firmware)
```

The FPGA is wired to the flash chip it starts from, and can read and write it like any SPI flash: the Acorn cores already read their
ROMs from it at start-up. So the Pico hands the file's contents to a core, and the core writes them. **The Tang's USB isn't used, and
there are no new wires.**

Only the rescue core can write. The Pico restarts the FPGA into it for an update; the five machine cores don't need any change for this
except what they need anyway to hand over. (The first version of the idea had every core able to write. One writer is less logic in full
cores, one thing to test, and a faulty game machine can't damage the flash.)

## 3. Why not the other ways

| Way | Why not |
|---|---|
| **The Tang's USB plugged into the hat's USB** (the original idea) | The Tang would appear as a USB programmer (its BL616 chip). The Pico's firmware has no driver for that: we would have to write one and repeat what openFPGALoader does. It also joins the 5 V of both sockets; the shield already ties the Pico's USB 5 V to the board's, so this needs checking before anybody plugs it in |
| **Four wires from the Pico to the Tang's JTAG pads** | The Pico firmware has the code (`gowin.c`, `jtag.c`, pinout in `src/rp2040/README.md`), but it means soldering on every board. The README warns that the standard BL616 firmware blocks those pads, so that chip would have to be changed or held in reset. Whether GP12-GP15 are free on our shield isn't checked |
| **Every core able to write the flash** | See section 2 |

JTAG is worth another look only if more cores are wanted than fit in the flash.

## 4. What is already there, and what isn't

Checked in the code and images on 2026-12-20:

- The Pico firmware has USB mass storage switched on (`CFG_TUH_MSC 1`): one stick at a time, 512-byte sectors, as FatFs drive 1, **read
  only** (`disk_write` refuses). Not tried on our boards.
- The SPI link to the core runs at 20 MHz. It has commands to write to the core for disks and ROM images (`SPI_TARGET_SDC`), none
  for the flash.
- The Acorn cores copy their ROMs, and NanoMig its Kickstart, from flash to SDRAM after a reset and then run from there.
- The Pico 2 W has 4 MB of flash; the firmware takes 1.07 MB, so two copies fit. Its settings (`acorn.c`) and the Bluetooth pairings are in the last
  sectors of that flash.
- The Pico writes its own flash already (settings), so writing while the rest of the firmware is running is solved for small amounts.

Missing: the rescue core, flash commands on the link, the update code in the Pico, the tool that makes update files, a safe way to
replace the Pico's firmware, and the space (section 5).

## 5. Space in the Tang's flash: to be solved first

A core is 908,019 bytes whatever it contains (0.87 MB; 0xE0000 when rounded up to 64 KB), unless it is compressed. The combined plan's layout:

| From | To | What |
|---|---|---|
| 0x000000 | 0x460000 | Beeb, Master, Electron, Atom, Amiga, packed at 0xE0000 each |
| 0x460000 | 0x480000 | free, 128 KB |
| 0x480000 | 0x500000 | Kickstart 3.1 |
| 0x500000 | 0x600000 | Acorn ROMs (Beeb and Master 0x500000, Atom 0x580000, Electron 0x5A0000) |
| 0x600000 | 0x6E0000 | C64 |
| 0x6E0000 | 0x700000 | free, 128 KB |
| 0x700000 | 0x780000 | Kickstart 1.3, the same 256 KB twice |
| 0x780000 | 0x800000 | Kickstart 2.04 |

So **an ordinary seventh core does not fit**: 256 KB is free, in two pieces. The rescue core must also be at address 0, where the FPGA
starts at power-on, which moves the others up. Ways out, to be tried in this order:

1. **A compressed rescue core.** Gowin can compress bitstreams, and a nearly empty design should shrink a lot. To measure: how small, and
   whether a compressed core starts and hands over properly on this board.
2. **Kickstart 1.3 stored once** (the Amiga core reads the same 256 KB twice): frees 256 KB more. Needs a change in our Amiga core.
3. **Compressed machine cores**, if 1 works but there is still too little room. They are fuller, so they gain less, and their size then changes with every build.

Ruled out by the user (2026-12-20): letting the first machine core do the rescue core's job, as that core could then only be changed with a PC.
Updating has to be self-contained. If 1 to 3 together don't give enough room, stop and decide again before the layout is fixed.

No machine or Kickstart is to be dropped for this (the user's decision in the combined plan).

## 6. The rescue core

- At address 0, so it runs at every power-on. **Updates never touch it**; changing it needs a PC.
- Small and simple: the Pico link, the flash writer, and a plain HDMI picture for progress and errors. No SDRAM if that can be avoided.
- Normal start: it asks the Pico what to do, gets "go on", and hands over to the first machine core. Cost: one more step in the chain, about a
  quarter of a second.
- It stays and shows the update screen when the Pico says an update is wanted or unfinished.
- **It refuses by itself** to erase or write below its own end, whatever the Pico asks. If the flash chip can lock its first blocks
  (most can, through its status register), use that as well. To check: which chip is fitted, and that the lock doesn't upset start-up or a PC flash.
- Without a Pico it waits a moment (6 s in today's cores), then hands over as normal.
- Flash commands needed on the link: identify chip, erase a block, write a page, read back or give a checksum of a range, status. Every
  command that changes something carries a length and checksum of its own, and the answer says what was done.

Getting there from a running machine: the chain goes round (the last core hands over to address 0), so the Pico steps through it as it does
to change machines. If a core in the chain is damaged, a power cycle always starts at address 0.

**Started from a launcher:** the Pico gets new commands, the same over Bluetooth and telnet, so every launcher can use them: is there a stick with an update file and what is in it, start, how far, result.
The on-screen menu uses the same code. The Pico restarts when a core is replaced, so a launcher loses its connection for a moment: it must
reconnect and ask again, and the update must go on without it. Starting needs the file's release number, so that a launcher can't start something other than
what it showed.

## 7. The update file

One file, for example `tango-update-12.tup`, with a short readable header and the parts after it.

| In the header | For |
|---|---|
| Format version | An old Pico must refuse a file it doesn't understand |
| Release number and a line of text | Shown before confirming |
| Boards it suits (hardware type and flash layout version) | Never write one layout's parts over another's |
| Needed before: lowest Pico firmware, rescue core version | Refuse with a clear message and not half-way through |
| List of parts: kind (core, ROM, Pico firmware), name, address, length, SHA-256 | What to write where; parts that are already right are skipped |
| Signature over all of it | Only files we made are accepted |

- **Checked before anything is erased:** the whole file is read once, every part's checksum and the signature are verified, and all
  addresses are compared with the layout the board really has.
- **Signature:** a file from the internet or a stranger's stick must not be able to replace the firmware. The private key stays with
  the user, outside the repos; the public key is in the Pico's firmware. Losing the private key means a PC visit to every board: keep a backup.
- **Small updates:** only parts that differ. One core instead of everything is quicker and puts less at stake.
- **ROMs:** a file may contain Kickstarts and Acorn ROMs, so that changing one doesn't need a PC either. The boards go only to the user's close friends and
  family, who have their own machines and licensed ROMs (the user, 2026-12-20). Such a file is sent to them directly and never published or put in git;
  the PC tool marks it "contains ROMs, private" in the header and in its name. Files without ROMs are the normal case.
- A PC tool (`tools/make_update.py`) builds the file from the build outputs, signs it, and can list and check one.

## 8. Writing the cores, step by step

1. Pico: read and check the whole file from the stick (section 7). Show it; the user confirms.
2. Pico: note in its own flash "update N started", with the list of parts. From now until it is finished every start stops in the rescue core.
3. Pico: step to the rescue core. It shows the progress.
4. For each part that differs: erase, write, read back, compare the SHA-256, note the part as done.
5. Compare all parts once more, note "finished", restart into the machine that was chosen before.
6. The menu and the `version` command show the release number, and the result of the last update.

The file stays on the stick throughout: 8 MB doesn't fit in the Pico, and an interrupted update needs it again.

## 9. When something goes wrong

| What happens | What the board does |
|---|---|
| Power lost while a core is written | Next start: the rescue core runs (untouched), the Pico's note says which parts are done, the screen asks for the stick and goes on |
| Stick pulled out | Same, without the restart |
| Bad or incomplete file | Refused in step 1, nothing changed |
| A part doesn't compare after writing | Try again a few times, then stop in the rescue core with a message |
| File for another board or layout | Refused in step 1 |
| New core starts but is faulty | Update again with the previous release. So every release file is kept, and a "go back" file can be sent |
| New core doesn't start at all | Power cycle: the rescue core runs. The Pico noted that the new core never answered, so it stays there and asks for a stick |
| Pico's note lost | The rescue core can't know; the Pico checks the installed parts against the checksums it keeps and repairs from a stick |
| The rescue core itself damaged | Only a PC can fix it. Nothing in an update writes there |

What isn't known: what the FPGA does when a bitstream in flash is damaged (whether it stops, or falls back to another). Gowin's configuration guide
(UG290) has to be read for that, and it must be tried on Acorn-1. The design only relies on a power cycle starting at address 0.

## 10. Updating the Pico's own firmware

Rule: **never replace the only working copy before the new one has proved itself.**

- The Pico 2 W's chip (RP2350) supports two firmware copies, A and B, in its start-up ROM: the new one goes in the unused half, is started once as a trial, and only
  stays if it confirms that it works ("explicit buy" in the Pico SDK); otherwise the next restart goes back to the old one.
- "Works" should mean at least: it talks to the core, and USB is running. Not just that it started.
- This needs a partition table in the Pico's flash, put there once by PC. The settings and Bluetooth pairings must be outside both halves
  and keep their place, or an update loses them. Two halves of 1.5 MB or more fit beside them.
- Order when a file has both: **the Pico first**, then the cores. So a new Pico firmware must always be able to work with older cores and with every
  rescue core ever installed: the flash commands may be added to, never changed.
- As now, the last resort is BOOTSEL and a PC. A failed Pico update must never need it.
- To check: that the BLE, WiFi and FreeRTOS firmware runs unchanged from either half, and how the once-only start behaves with our own restarts at every
  core change (the Pico restarts when a core is replaced, which must not count as a failed trial).

## 11. The same over WiFi, later

The Pico could fetch the same file over WiFi, so that no stick is needed, or be told to by a launcher. Everything after the download is the same. It needs:

- WiFi settings the Pico can read on every machine: today they are on the SD card, which it can't read while an Acorn core runs. The combined plan
  moves them to the Pico's flash.
- Somewhere to keep the file while it is being written: 8 MB doesn't fit in the Pico. Either the stick stays in as the store, or parts are
  fetched one at a time, each checked before its place is erased, and fetched again after an interruption. Then the rescue state needs WiFi too.
- An update never starts by itself: somebody confirms it, in the on-screen menu or in a launcher, as with the stick.

## 12. What this can't update

- The rescue core (on purpose), the BL616's firmware, and the clock chip's settings (set through the BL616).
- The SD card's contents: possible in principle on the Amiga core, where the Pico shares the card; not on the Acorn cores.
- The control screens (ESP32): they have their own way.

**Each board needs a PC one last time** to get the new layout: whole flash backed up, clock chip set, rescue core, cores and ROMs written, and the Pico's
partition table and firmware installed. The other boards get that together with the combined system (step 7 of the plan), so plan it as one visit.

## 13. Order of work

Each step tested on Acorn-1 before the next; nothing on other boards until all of it works.

1. **Measure the space** (section 5): build a nearly empty core with the Pico link, compressed; see how large it is and whether it starts and hands over. This
   decides the flash layout, so it comes **before** the combined system's layout is fixed.
2. **USB stick:** does the Pico read one in our hat's socket and hub, with a keyboard and a pad connected, and how fast?
3. **Flash writer**, tried on an unused part of the flash: erase, write, read back. Measure the time per MB.
4. **Rescue core** at address 0 with the own-area protection, and the normal start through it.
5. **Update file and its tool**, with all the refusals of section 9 tested with deliberately bad files.
6. **A whole core update**, then cut the power on purpose at every stage, many times, and see that it always recovers.
7. **The Pico's own update** with two copies, including a firmware that deliberately doesn't work.
8. **A rehearsal as the remote user:** only the file, a stick and written instructions.
9. Later: WiFi.

Before step 4 the whole 8 MB is backed up, as before every change of layout. The PC route (openFPGALoader over the Tang's USB, the UF2 in BOOTSEL) stays and
must always work.

## 14. Decided by the user (2026-12-20)

1. An update can be started from the on-screen menu **and** from the launchers.
2. Updating must be self-contained: every machine core can be updated without a PC (see section 5). The rescue core is the one exception, on purpose: it is what
   makes a failed update recoverable.
3. The boards and update files go only to close friends and family, not for sale. They have their own BBC Micro and Amiga with licensed ROMs.

## 15. Where things are

- The combined system: `docs/design.md` section 8, and the plan `plan-for-review.md` (kept outside the repo, in the user's Claude plans folder).
- Flash contents now and how the chain works: `CLAUDE.md`, `tools/make_image.py`, `docs/design.md` sections 1 and 3.
- The Pico's parts: `pico/FPGA-Companion/src/`: `sdc.c` and `rp2040/mcu_hw.c` (USB stick), `spi.h` (link commands), `rp2040/acorn.c` (settings in flash, stepping through the chain).
- Background: [Gowin documents](https://www.gowinsemi.com/en/document/main/database/1846/) (UG290 for start-up and multiboot),
  [explicit buy](https://docs.embassy.dev/embassy-rp/0.3.1/rp235xa/rom_data/fn.explicit_buy.html) (RP2350 datasheet, section 5.5.12.3).
