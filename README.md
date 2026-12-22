# acorn-tango

Acorn 8-bit machines (BBC Micro, BBC Master, Electron, Atom) on the **Amiga Tango hardware**: a Sipeed Tang Nano 20K on
the dual-DB9 shield, with a Raspberry Pi **Pico 2 W** as companion.

It runs hoglet67's [TangNano20KMultiboot](https://github.com/hoglet67/TangNano20KMultiboot) (BeebFpga, ElectronFpga,
AtomFpga). The Pico takes over the job of the [TangNano20K Dock](https://github.com/hoglet67/TangNano20KDock):
keyboard, mouse, joysticks, config jumpers and core switching, plus an on-screen menu (machine, settings, disks), the SD
card and WiFi through the Pico, and the Master's CMOS settings and clock kept by the Pico. A web launcher (`web/`) picks
and starts games from a PC or phone.

- `upstream/TangNano20KMultiboot`: the multiboot project as a submodule (clone with `--recursive`).
- `docs/design.md`: the hardware comparison, the architecture and the plan. **Start here.**
- `CLAUDE.md`: current state, to-do list and working rules.

Sister project: [amiga-tango](https://github.com/davideclark/amiga-tango) (same board, NanoMig Amiga core,
FPGA-Companion firmware on the Pico).
