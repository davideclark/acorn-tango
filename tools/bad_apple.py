"""Put the whole Bad Apple demo (Bitshifters) into a disk collection, in place: the collection has only its first side.

    python tools/bad_apple.py <BEEB.MMB or card image> [--write]

Without --write it only checks. Side 2 goes into the empty disk 361, beside disk 360. Two bytes of the player on disk 360 change:
its sound routine ended with CLI, which let the picture's timer interrupt into the middle of the music routine; when the timer
happened to start at an unlucky moment of the screen's cycle, up to 34 of the 50 music beats a second were then left out.
SEI ... CLI become PHP ... PLP (interrupts are off already whenever the music calls it).
Nothing moves and the file keeps its size. The old bytes are kept in downloads/badapple/. Needs downloads/badapple/bs-badappl.dsd
(https://bitshifters.github.io/content/bs-badappl.dsd; copyrighted, not in git).
"""
import hashlib
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(HERE, "..", "web"))
import mmb

FOLDER = os.path.join(HERE, "..", "downloads", "badapple")
FIRST, SECOND, NAME = 360, 361, b"BAD APPLE 2"
TRACK = 2560
STROBE = 0x200 + 0x1838 - 0x1100                # the sound routine on the disk: !BOOT starts at sector 2 and loads at &1100
PATCH = ((STROBE, 0x78, 0x08), (STROBE + 25, 0x58, 0x28))
READ_SIZE = 18011                               # sectors per read on fast drives: 1 in the collection's copy, 2 in the official one


def stop(text):
    sys.exit("STOP, nothing written: " + text)


def main():
    path, write = sys.argv[1], "--write" in sys.argv[2:]
    dsd = open(os.path.join(FOLDER, "bs-badappl.dsd"), "rb").read()
    if hashlib.md5(dsd).hexdigest() != "e4545541aafdcb4f4842442decb50acd":
        stop("bs-badappl.dsd is not the expected file")
    sides = [b"".join(dsd[(2 * t + s) * TRACK:(2 * t + s + 1) * TRACK] for t in range(80)) for s in (0, 1)]
    with open(path, "r+b" if write else "rb") as f:
        base, size = mmb.in_image(f) if path.lower().endswith(".img") else (0, f.seek(0, 2))
        if size < mmb.PART:
            stop(f"the collection is too short ({size} bytes)")
        place = lambda n: base + 0x2000 + n * mmb.DISK
        entry = base + 16 + 16 * SECOND

        def read(at, n):
            f.seek(at)
            return f.read(n)

        old = read(place(FIRST), mmb.DISK)
        want = bytearray(sides[0])
        want[READ_SIZE] = old[READ_SIZE]
        before = bytes(want)
        for at, was, now in PATCH:
            if want[at] != was:
                stop("the player is not as expected")
            want[at] = now
        if read(base + 16 + 16 * FIRST, 9) != b"BAD APPLE" or old[READ_SIZE] not in (1, 2) or old not in (before, bytes(want)):
            stop(f"disk {FIRST} is not the Bad Apple this was made for")
        e, d = read(entry, 16), read(place(SECOND), mmb.DISK)
        full = NAME.ljust(15, b"\0") + b"\x0F"
        if e == full and d == sides[1] and old == want:
            print("already done")
            return
        if not ((e[15] == 0xF0 and not any(e[:15]) or e == full) and (not any(d) or d == sides[1])):
            stop(f"disk {SECOND} is not empty")
        print(f"checked: disk {FIRST} is the known first side, disk {SECOND} is empty")
        if not write:
            return
        with open(os.path.join(FOLDER, "before-" + os.path.basename(path) + ".txt"), "a") as log:
            log.write(f"{path}: collection at {base}; disk {FIRST} bytes {[(at, was) for at, was, _ in PATCH]}; entry {SECOND} {e.hex()}; disk {SECOND} all zero: {not any(d)}\n")
        # the table entry last: until then the collection is as it was for every program
        for at, data in [(place(SECOND), sides[1])] + [(place(FIRST) + at, bytes([now])) for at, _, now in PATCH] + [(entry, full)]:
            f.seek(at)
            f.write(data)
            f.flush()
            os.fsync(f.fileno())
        if read(entry, 16) != full or read(place(SECOND), mmb.DISK) != sides[1] or read(place(FIRST), mmb.DISK) != want:
            sys.exit("WRITTEN BUT WRONG: reading it back gives something else")
        print(f"written and read back: disks {FIRST} and {SECOND}")


main()
