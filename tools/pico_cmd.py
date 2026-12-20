"""Send commands to Acorn-1's Pico over Bluetooth: python tools/pico_cmd.py version machine "set C 1"  (needs bleak)"""
import asyncio,sys,time
from bleak import BleakClient,BleakScanner
A="2C:CF:67:EC:50:E2"; RX="6e400002-b5a3-f393-e0a9-e50e24dcca9e"; TX="6e400003-b5a3-f393-e0a9-e50e24dcca9e"
async def main():
    d=await BleakScanner.find_device_by_address(A,timeout=20)
    if not d: print("not found"); return
    buf=bytearray()
    async with BleakClient(d,timeout=20) as c:
        await c.start_notify(TX,lambda h,x: buf.extend(x))
        async def wait(t):
            end=time.time()+t
            while time.time()<end and not buf.endswith(b"> "): await asyncio.sleep(0.02)
            s=buf.decode("latin-1"); buf.clear(); return s
        print("banner:",repr(await wait(5)))
        for q in sys.argv[1:]:
            await c.write_gatt_char(RX,(q+"\r\n").encode(),response=False)
            print("###",q); r=await wait(8); print(r if r else "(no answer)")
            if not r: break
asyncio.run(main())
