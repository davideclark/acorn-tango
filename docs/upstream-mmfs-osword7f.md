# MMFS ignores OSWORD &7F once a program has taken FILEV

Found 2026-12-21 with Superior's **Airlift** on Acorn-1 (Beeb core, MMFS from `BEEB.MMB`). Nothing has been sent upstream:
the user decides. Upstream: hoglet67/MMFS.

## What happens

Airlift's line 0 runs `*/INIT`, a fast loader (706 bytes at &1200). It

1. reads the catalogue (track 0, sectors 0-1) with OSWORD &7F, command &53;
2. saves FILEV and FSCV and points them at itself (&1288, &12C6);
3. from then on loads every `*LOAD`, `*RUN` and `CHAIN` by reading sectors with OSWORD &7F, and checks only the result byte.

On a real Beeb with Acorn DFS that works. With MMFS, step 1 works and every read after step 2 does nothing: memory is left as
it was and the result byte stays 0, so INIT carries on and BASIC stops at "Bad program" (`CHAIN"AIR3"` after the title page).
Measured on the board: after the failure `?&2900` was &80 (AIR3 would start &0D); the same OSWORD &7F read typed by hand
(AIR3's sectors to &3000, &3000 preset to &AA) left &AA there and result 0. With FILEV put back to MMFS's value, `CHAIN"AIR3"` worked.

## Why

`SERVICE08_unrec_OSWORD` in `mmfs100.asm` decides whether MMFS is the current filing system by looking at FILEV:

```
LDA &213 : CMP #&FF : BNE notMMFS     \ FILEV must point at the extended vector &FF1B
LDA &212 : CMP #&1B : BNE notMMFS
LDA &0DBC : CMP &F4 : BNE exit        \ and that must be this ROM
```

A program that has hooked FILEV fails the test, so the service call isn't claimed. No other ROM claims it, so the OSWORD
returns with the control block untouched: the result byte keeps whatever the program put there, usually 0 = success. That
is the worst outcome: no error, no data.

Two smaller points in the same emulation (`OSWORD7F.asm`), seen while looking at this; they did not cause the failure:

- Commands other than &53/&57/&4B (seek &69, write special register &7A, read ID &5B) are ignored and their result byte set
  to 0. A loader that uses read ID on track 4 to tell 40- from 80-track drives (INIT does) then reads whatever was in its
  buffer. In MMFS that only changes which seeks it makes, which are ignored too.
- Copy protection can rely on that: Revs presets the read ID result to &18 and accepts it unchanged.

## Workaround in this repo

`web/server.py`, `SKIP_LINE_0`: the launcher `*LOAD`s AIRLIFT, sets TOP, turns line 0 into a REM and RUNs it, so INIT never
runs and MMFS loads the files itself. AIR4 restores FSCV from where INIT keeps it (&12CF), so that is set to the current FSCV
first. Played on Acorn-1 by the user, 2026-12-21.

## Other titles in the collection (`downloads/sdcard/multi_disk_image.img`)

Scanned 2026-12-21: all 13,849 files, for OSWORD &7F calls (`LDA #&7F` then `JSR`/`JMP &FFF1`, or `A%=&7F ... &FFF1` in
BASIC) and for writes to FILEV (`STA`/`STX`/`STY &0212/&0213`, `STA &0200,X/Y`, `?&212=` in BASIC).

- 65 files call OSWORD &7F. Only reads made while FILEV isn't MMFS's are at risk, so a call alone is fine.
- 5 files do both:

| Disk | File | Title(s) | Verdict |
|---|---|---|---|
| 196 | `$.INIT` | Airlift | Affected; worked around (above) |
| 693 | `$.INIT` | (Superior "Play It Again Sam", Electron) | Same loader at &1400, but nothing on the disk runs it (`!BOOT` chains `MENU`; no file names INIT) |
| 119 | `$.!FTRACK` | Firetrack | Resets all vectors from the MOS table, but before its next OSWORD &7F it calls OSBYTE &8F, service &12, Y=4 (select DFS), which gives FILEV back to MMFS: **works** (played by the user on Acorn-1, 2026-12-21) |
| 110 | `$.REDARW2` | Red Arrows | The vector-page copy is in what looks like dead data; its two OSWORD &7F calls run with FILEV untouched: **works** (played by the user on Acorn-1, 2026-12-21) |
| 42 | `$.REVSGo` | Revs (`REVSldr` -> `*RevsGO`) | Points FILEV/FSCV at &0900/&0907, then has code that loads with OSWORD &7F &57 (read deleted data) and retries until the result is 0 or &20, which an ignored call leaves as it is. Looked likely to be affected, but **loads and runs** (user on Acorn-1, 2026-12-21), so that code path isn't taken here |

All five checked. Not covered by the scan: code that is packed or encrypted on the disk, and OSWORD &7F called through an address built at run
time. A title that ends in "Bad program", a blank screen or a hang right after its loader runs is worth checking for this.

## Draft issue for hoglet67/MMFS

> **OSWORD &7F is ignored once a program has hooked FILEV**
>
> `SERVICE08_unrec_OSWORD` only emulates OSWORD &7F while FILEV points at MMFS's extended vector. Loaders that hook FILEV
> and then read sectors with OSWORD &7F (e.g. the `INIT` fast loader on Superior's Airlift) get no data and no error: the
> call isn't claimed by anyone, so the result byte is left as the program set it, typically 0. On Acorn DFS the same
> loader works. Seen with the MMFS in hoglet67's BBC Model B FPGA core (Tang Nano 20K multiboot, release 11).
>
> Possible fix: decide "MMFS is the current filing system" from MMFS's own state instead of FILEV, e.g. a flag set when
> MMFS is selected (`*DISC`/`*DISK`/`*CARD`, Break, service &12 with its FS number) and cleared on OSFSC 6 (another
> filing system is about to take over). A program hooking FILEV doesn't issue OSFSC 6, so MMFS would keep answering;
> selecting tape or ADFS would still hand OSWORD &7F over as now.

# Second issue: a game that re-initialises the filing system loses the inserted disks

Found 2026-12-21 with Firebird's **Cholo** (disk 121) on Acorn-1: the game froze when the robot went through a door.

At each change of area Cholo's `O.c` calls OSBYTE &8F with service calls 1 and 2 (the game had used the filing system's
workspace), then `*DI.` (`*DISC`) and `*LOAD :0.D.Sn`, `*LOAD :0.O.O`. In the sideways RAM build of MMFS,
`SERVICE02_claim_privworkspace` reads the last Break type (OSBYTE &FD) and stores it in `ForceReset`; after a power-up or
hard Break the following `*DISC` resets the filing system to its defaults, which also puts the card's default disks back in
the drives. The disk inserted with `*DIN` is gone, `D.Sn` isn't found and the game hangs. On a real Beeb with DFS there is
nothing to lose. The launcher always starts a title after a full reset (power-up) or Ctrl+Break, so this hit every time.

Workaround (`SOFT_BREAK_DISKS` in `web/server.py`): `*FX253,0` after the `*DIN`s makes the last Break a soft one, so MMFS
keeps the disks. Cholo goes through doors with it (user, 2026-12-21).

Scan of the collection for that call (OSBYTE &8F with X=2): disk 121 (Cholo), disk 604 (`E.PMANIA2`, Pipe Mania / Paperboy
for the Electron: workaround applied too; works, played with the keyboard by the user 2026-12-21), disk 119 (Firetrack: its first level works without it, but it makes the call again later in its code (&47D7), so it gets the
workaround too; with it the user reached the next world, Cygni, 2026-12-21).

Possible fix upstream: keep the drive table across a reset that a program caused through service call 2, e.g. take the
Break type only on a real Break (service 2 issued by the MOS during reset), or don't reload the default disks when the
MMB file and card haven't changed.
