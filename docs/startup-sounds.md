# Start-up sounds of the Beeb and Master (2026-12-20, Acorn-1)

**Decision (user, 2026-12-20): left as it is**, as nothing points to a fault. Look again if a game or program plays wrong notes.

## What was heard

"Long tone" is the first sound, "beep" the second.

| Machine | Our core | hoglet67's unmodified core on the same board |
|---|---|---|
| Beeb | long tone; beep very short or missing, right pitch when heard | the same |
| Master | long tone; beep high-pitched, every time | long tone; beep very short, right pitch |
| Electron | both sounds right, every time | not compared |

`VDU 7` on our Master, once it is running, sounds right.

## What is known

- The long tone is the sound chip's power-up state: channel A at full level with period 0, which counts as 1024 = 122 Hz. It plays
  while the machine is held in reset and until the OS silences it. Ours was longer because the reset is held until the Pico
  is ready; since the fast switching (`acorn5`) that wait is much shorter.
- The OS ROMs of the Beeb, Master and Electron hold the same default beep: channel 3, pitch 100 (516 Hz), duration 6 (0.3 s). So the
  Master's beep should not be higher than the Beeb's.
- The routine that writes to the sound chip is the same, with the same delays, in the Beeb and Master ROMs. `sn76489.vhd` is
  the same file in both cores, and we don't change it.
- The short or missing beep is therefore not ours.

## Not explained

Why our Master's start-up beep is high-pitched. The two Masters compared differed in more than our changes: ours had Co-pro **on**,
the original had it fixed to **off**. Comparing ours with Co-pro off is the first thing to try. An untested idea: a note's
period goes to the chip in two bytes, and losing the second leaves a very small period, i.e. a very high note or silence.

## Repeating the test

1. Build the original cores so that they never hand over, with HDMI sound on and the co-processor off (without a Dock the settings
   can't be read, and the sound was off): `CORE_ID=-1 BASE_SOUND=1` in the environment (through `env` inside the `wsl` command),
   `build_core.sh beeb|master --baseline` -> `fpga/out/<core>-baseline-standalone.fs`.
2. These drive the Pico's pins: **only with the Pico in BOOTSEL**, checked immediately before loading, and into RAM only (`-m`).
3. Hold **S1** on the Nano for about 3 seconds and let go: the core restarts with the monitor awake. After loading a core the
   monitor needs longer to unmute than the core takes to start, so the sounds are missed.
4. Load one of our cores again before the Pico leaves BOOTSEL.
