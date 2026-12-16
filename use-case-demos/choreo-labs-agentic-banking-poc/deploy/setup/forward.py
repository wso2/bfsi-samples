"""Forwards ports inside the engine's network namespace: 0.0.0.0:18000 → 127.0.0.1:8000 (API) and
0.0.0.0:18001 → 127.0.0.1:8001 (agents). The engine's static-token mode only listens on loopback, so this makes it
reachable from the other containers on the Docker network (nothing is published to the host)."""
import asyncio

PAIRS = {18000: 8000, 18001: 8001}


async def pipe(r, w):
    try:
        while data := await r.read(65536):
            w.write(data)
            await w.drain()
    except ConnectionError:
        pass
    finally:
        w.close()


def handler(target):
    async def handle(cr, cw):
        try:
            sr, sw = await asyncio.open_connection("127.0.0.1", target)
        except OSError:
            cw.close()
            return
        await asyncio.gather(pipe(cr, sw), pipe(sr, cw))
    return handle


async def main():
    servers = [await asyncio.start_server(handler(t), "0.0.0.0", p) for p, t in PAIRS.items()]
    print("forwarding", PAIRS, flush=True)
    await asyncio.gather(*(s.serve_forever() for s in servers))


asyncio.run(main())
