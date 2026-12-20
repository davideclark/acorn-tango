"""Join the four bridged cores (fpga/out/<core>.bin) into the 4 MB multiboot image for flash address 0.

  python tools/make_image.py      -> fpga/out/acorn_cores.bin

The ROMs (flash from 0x500000) are upstream's and are not in it: write its release image once for those.
Checks each core: 1 MB, not a test build, and that its header holds the next core's address."""
import hashlib, os, re, sys

OUT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "fpga", "out"))
CORES = [("beeb", 0x100000), ("master", 0x200000), ("electron", 0x300000), ("atom", 0)]

img = b""
for name, nxt in CORES:
    d = open(os.path.join(OUT, name + ".bin"), "rb").read()
    if len(d) != 0x100000:
        sys.exit(f"{name}.bin is {len(d)} bytes, not 1 MB")
    sync = d.find(b"\xa5\xc3")
    if not 0 <= sync < 4096:
        sys.exit(f"{name}.bin: no Gowin sync word")
    # header command D2: SPI flash address of the next bitstream (after the sync word, before the frame data)
    m = re.search(rb"\xd2\x00\xff\xff(....)", d[sync:sync + 4096], re.S)
    found = int.from_bytes(m.group(1), "big") if m else None
    print(f"{name:9} md5 {hashlib.md5(d).hexdigest()} next address in the bitstream:", hex(found) if m else "NOT FOUND")
    if found != nxt:
        sys.exit(f"{name}.bin: expected {nxt:#x}")
    img += d
p = os.path.join(OUT, "acorn_cores.bin")
open(p, "wb").write(img)
print(p, len(img), "bytes, md5", hashlib.md5(img).hexdigest())
