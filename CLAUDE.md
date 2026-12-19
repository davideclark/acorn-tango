# acorn-tango

Read `HANDOFF.md` ("Current state" at the top) first, then `docs/design.md`.

- Same hardware as `../amiga-tango` (Tang Nano 20K + Pico 2 W, dual-DB9 shield). That repo's HANDOFF.md and
  `docs/mac-build-and-flash.md` hold the toolchain notes (Gowin 1.9.12.04, pico-sdk 2.2, openFPGALoader) and the board
  rules: identify a board before flashing it, and never flash anything but the test board.
- `upstream/` submodules are never edited in place. Changes are applied at build time (as upstream's build.sh does) or
  kept as patches in this repo.
- ROM images, disk images (.ssd/.dsd/.mmb/.img) are copyrighted: never commit them.
