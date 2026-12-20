"""python tools/type_keys.py 'print 1\\n'  (needs bleak). Types text on the Electron through Acorn-1's Pico (BLE 'key' command). Stops unless the Pico runs an acorn build."""
import asyncio, sys, time
from bleak import BleakClient, BleakScanner
ADDR="2C:CF:67:EC:50:E2"
RX="6e400002-b5a3-f393-e0a9-e50e24dcca9e"; TX="6e400003-b5a3-f393-e0a9-e50e24dcca9e"
K={chr(97+i):(4+i,0) for i in range(26)}
K.update({c:(0x1e+i,0) for i,c in enumerate("1234567890")})
K.update({"\n":(0x28,0),"\x1b":(0x29,0)," ":(0x2c,0),";":(0x33,0),",":(0x36,0),".":(0x37,0),"/":(0x38,0)})
K.update({"?":(0x38,1),"(":(0x25,1),")":(0x26,1)})   # Electron layout: shift+8 = (, shift+9 = )
TEXT=sys.argv[1].encode().decode("unicode_escape") if len(sys.argv)>1 else ""
async def main():
    d=await BleakScanner.find_device_by_address(ADDR,timeout=12)
    if not d: print("not found"); return 1
    buf=bytearray(); ev=asyncio.Event()
    def on(_h,x): buf.extend(x); ev.set()
    async def prompt(t=5):
        end=time.time()+t
        while not buf.endswith(b"> "):
            ev.clear()
            if buf.endswith(b"> "): break
            try: await asyncio.wait_for(ev.wait(),max(0.01,end-time.time()))
            except asyncio.TimeoutError: raise SystemExit("no prompt; got %r"%bytes(buf))
        s=buf.decode("latin-1"); buf.clear(); return s
    async with BleakClient(d,timeout=20) as c:
        await c.start_notify(TX,on); print("banner:",(await prompt()).strip())
        async def cmd(s):
            await c.write_gatt_char(RX,(s+"\r\n").encode(),response=False); return await prompt()
        v=await cmd("version"); print("version:",v.strip())
        if "acorn" not in v.lower(): print("STOP: not an acorn build"); return 2
        try:
            for ch in TEXT.lower():
                u,sh=K[ch]
                seq=(["key e1 down"] if sh else [])+["key %02x down"%u,"key %02x up"%u]+(["key e1 up"] if sh else [])
                for s in seq:
                    r=await cmd(s)
                    if "OK" not in r: print("STOP:",s,"->",r); return 3
                    await asyncio.sleep(0.04)
                if ch in "\n\x1b": await asyncio.sleep(0.25)
        finally: print("release:",(await cmd("key release")).strip())
    print("typed",len(TEXT),"keys"); return 0
sys.exit(asyncio.run(main()))
