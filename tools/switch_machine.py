"""Switch Acorn-1 from machine to machine with the Pico's 'machine' command and time each switch.

The Pico restarts at every step of the chain, so the Bluetooth link drops and is opened again until the wanted
machine answers. The time includes finding the Pico and connecting, so it is an upper bound for the switch itself."""
import asyncio, sys, time
from bleak import BleakClient, BleakScanner

A = "2C:CF:67:EC:50:E2"
RX = "6e400002-b5a3-f393-e0a9-e50e24dcca9e"
TX = "6e400003-b5a3-f393-e0a9-e50e24dcca9e"


class Gone(Exception):
    pass


async def ask(cmds, find=15):
    """The answers to cmds over a fresh connection; Gone if the Pico isn't there or drops out."""
    try:
        d = await BleakScanner.find_device_by_address(A, timeout=find)
        if not d:
            raise Gone("not found")
        buf = bytearray()
        async with BleakClient(d, timeout=15) as c:
            await c.start_notify(TX, lambda h, x: buf.extend(x))

            async def answer(t=5):
                end = time.time() + t
                while not buf.endswith(b"> "):
                    if time.time() > end or not c.is_connected:
                        raise Gone("no answer")
                    await asyncio.sleep(0.02)
                s = buf.decode("latin-1")
                buf.clear()
                return s[:-2].strip()
            await answer()
            out = []
            for q in cmds:
                await c.write_gatt_char(RX, (q + "\r\n").encode(), response=False)
                out.append(await answer())
            return out
    except Gone:
        raise
    except Exception as e:
        raise Gone(repr(e))


async def settle(limit, want=None):
    """Ask until a machine answers (the wanted one, if given); returns its answer, or the last one at the limit."""
    end = time.time() + limit
    last = "no answer"
    while time.time() < end:
        try:
            last = (await ask(["machine"]))[0]
            if want is None or f"running: {want}" in last:
                return last
        except Gone as e:
            last = last if last != "no answer" else f"({e})"
    return last


async def main():
    print("at the start:", (await settle(60)).replace("\r\n", ", "), flush=True)
    bad = 0
    for m in sys.argv[1:]:
        t = time.time()
        try:
            r = (await ask([f"machine {m}"]))[0]
        except Gone as e:
            r = f"({e})"
        got = await settle(75, m)
        good = f"running: {m}" in got and f"saved: {m}" in got
        bad += not good
        print(f"machine {m}: {r!r} -> {'ok ' if good else 'BAD'} {got!r} after {time.time() - t:.0f} s", flush=True)
        if not good:
            break
    print("bad:", bad)

asyncio.run(main())
