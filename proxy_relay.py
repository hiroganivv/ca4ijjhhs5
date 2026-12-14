#!/usr/bin/env python3
"""Switchable proxy front-end.

Chromium always talks to :8118. This process pipes each new connection to
either the tor leg (privoxy -> socks5h -> tor) or the direct leg (privoxy
-> direct), depending on the mode file. Flipping the mode does not restart
the browser and does not drop existing connections.
"""

import asyncio
import json
import os
import subprocess

MODE_FILE = "/run/torbox/mode"
APPLY = "/usr/local/bin/apply-mode.sh"
UPSTREAMS = {"tor": 8119, "direct": 8120}
LISTEN_PORT = 8118
CONTROL_PORT = 8081

PAGE = """<!doctype html>
<html><head><meta charset="utf-8"><title>torbox switch</title>
<style>
body{{font-family:system-ui,-apple-system,sans-serif;background:#0b0b0c;color:#e8e8ea;
margin:0;height:100vh;display:flex;align-items:center;justify-content:center}}
.card{{text-align:center;padding:40px 56px;border:1px solid #26262b;border-radius:18px}}
.big{{font-size:56px;font-weight:600;margin:0 0 6px;letter-spacing:.02em}}
.sub{{color:#8a8a93;margin:0 0 30px;font-size:15px}}
a{{display:inline-block;padding:14px 30px;border-radius:11px;text-decoration:none;
background:#2f6fed;color:#fff;font-size:17px}}
a.off{{background:#c0392b}}
</style></head><body><div class="card">
<p class="big">{mode}</p>
<p class="sub">{hint}</p>
<a class="{cls}" href="/toggle">{action}</a>
</div></body></html>"""


def read_mode():
    try:
        with open(MODE_FILE) as fh:
            mode = fh.read().strip()
    except OSError:
        return "tor"
    return mode if mode in UPSTREAMS else "tor"


def write_mode(mode):
    os.makedirs(os.path.dirname(MODE_FILE), exist_ok=True)
    with open(MODE_FILE, "w") as fh:
        fh.write(mode + "\n")


async def pipe(reader, writer):
    try:
        while True:
            data = await reader.read(65536)
            if not data:
                break
            writer.write(data)
            await writer.drain()
    except (ConnectionResetError, BrokenPipeError, asyncio.IncompleteReadError):
        pass
    except asyncio.CancelledError:
        pass
    finally:
        try:
            writer.close()
        except Exception:
            pass


async def handle_proxy(creader, cwriter):
    port = UPSTREAMS[read_mode()]
    try:
        sreader, swriter = await asyncio.wait_for(
            asyncio.open_connection("127.0.0.1", port), timeout=10
        )
    except Exception:
        cwriter.close()
        return
    await asyncio.gather(pipe(creader, swriter), pipe(sreader, cwriter))


async def handle_control(reader, writer):
    try:
        raw = await asyncio.wait_for(reader.readuntil(b"\r\n\r\n"), timeout=5)
        path = raw.split(b"\r\n", 1)[0].split(b" ")[1].decode("latin1")
    except Exception:
        writer.close()
        return

    extra = ""
    if path.startswith("/toggle"):
        nxt = "direct" if read_mode() == "tor" else "tor"
        write_mode(nxt)
        subprocess.run([APPLY, nxt], check=False)
        status, ctype = "302 Found", "text/plain"
        body = ("mode=" + nxt + "\n").encode()
        extra = "Location: /\r\n"
    elif path.startswith("/status"):
        status, ctype = "200 OK", "application/json"
        body = json.dumps({"mode": read_mode()}).encode()
    else:
        mode = read_mode()
        status, ctype = "200 OK", "text/html; charset=utf-8"
        body = PAGE.format(
            mode="TOR" if mode == "tor" else "DIRECT",
            hint="全部网页流量经 Tor 出口" if mode == "tor" else "直连，不走 Tor",
            cls="" if mode == "tor" else "off",
            action="切到直连" if mode == "tor" else "切到 Tor",
        ).encode()

    head = (
        "HTTP/1.1 {}\r\nContent-Type: {}\r\nContent-Length: {}\r\n"
        "Cache-Control: no-store\r\n{}Connection: close\r\n\r\n".format(
            status, ctype, len(body), extra
        )
    ).encode()
    try:
        writer.write(head + body)
        await writer.drain()
    except Exception:
        pass
    writer.close()


async def main():
    write_mode(read_mode())
    proxy = await asyncio.start_server(handle_proxy, "0.0.0.0", LISTEN_PORT)
    control = await asyncio.start_server(handle_control, "127.0.0.1", CONTROL_PORT)
    print("relay on {} control on {}".format(LISTEN_PORT, CONTROL_PORT), flush=True)
    async with proxy, control:
        await asyncio.gather(proxy.serve_forever(), control.serve_forever())


if __name__ == "__main__":
    asyncio.run(main())
