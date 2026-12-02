#!/usr/bin/env python3
"""Preview server for the health page with fake, moving data.

Usage: python3 -I dev/preview.py   then open http://127.0.0.1:8099/
Pick a scenario with the page URL: /?s=ok (default), /?s=warn, /?s=bad, /?s=stale, /?s=nossd
"""
import json, random, time
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlparse, parse_qs

WWW = Path(__file__).resolve().parent.parent / "www"
GB = 1024 ** 3
BOOT = time.time() - (4 * 86400 + 7 * 3600 + 12 * 60)
walk = {"cpu": 12.0, "mem": 1.4 * GB, "temp": 48.0, "rx": 900e3, "tx": 60e3}


def step(key, lo, hi, jitter):
    walk[key] = min(hi, max(lo, walk[key] + random.uniform(-jitter, jitter)))
    return walk[key]


def status(scenario):
    now = time.time()
    t = int(now)
    today_2am = time.mktime(time.localtime(now)[:3] + (2, 0, 0, 0, 0, -1))
    d = {
        "time": t - (150 if scenario == "stale" else 0),
        "host": "alpine",
        "kernel": "Linux 6.12.61-rpi",
        "uptime": int(now - BOOT),
        "cpu": {"pct": round(step("cpu", 2, 40, 8), 1), "load": [0.21, 0.18, 0.15]},
        "mem": {"total": int(3.8 * GB), "used": int(step("mem", 1.2 * GB, 1.7 * GB, 0.05 * GB))},
        "swap": {"total": 8 * GB, "used": 0},
        "temp": round(step("temp", 45, 53, 0.8), 1),
        "throttled": "0x0",
        "net": {"rx": int(step("rx", 1e3, 3e6, 4e5)), "tx": int(step("tx", 1e3, 3e5, 3e4))},
        "disks": [
            {"name": "SSD /srv", "mounted": True, "used": 46 * GB, "total": 220 * GB},
            {"name": "SD card", "mounted": True, "used": int(0.31 * 0.5 * GB), "total": int(0.5 * GB)},
            {"name": "RAM root /", "mounted": True, "used": int(0.08 * GB), "total": int(1.9 * GB)},
        ],
        "services": [
            {"name": "Caddy", "running": True},
            {"name": "Docker", "running": True},
            {"name": "crond", "running": True},
            {"name": "sshd", "running": True},
        ],
        "containers": [
            {"name": "dufs", "state": "running", "started": int(BOOT + 40), "restarts": 0, "answering": True},
        ],
        "backup": {"ok": True, "time": int(today_2am if today_2am < now else today_2am - 86400)},
        "lbu": {"changes": 0},
        "updates": 3,
        "clock": {"synced": True},
    }
    if scenario == "warn":
        d["lbu"]["changes"] = 2
        d["swap"]["used"] = int(1.1 * GB)
        d["temp"] = 73.4
        d["throttled"] = "0x50000"
        d["containers"][0]["restarts"] = 3
    elif scenario == "bad":
        d["cpu"]["pct"] = 97.2
        d["cpu"]["load"] = [9.4, 6.1, 3.2]
        d["disks"][0]["used"] = int(0.93 * 220 * GB)
        d["throttled"] = "0x50005"
        d["containers"][0] = {"name": "dufs", "state": "exited", "started": 0, "restarts": 7, "answering": False}
        d["backup"] = {"ok": False, "time": t - 30 * 3600}
    elif scenario == "nossd":
        d["disks"][0] = {"name": "SSD /srv", "mounted": False}
        d["services"][1]["running"] = False
        d["containers"] = None
    return d


class Handler(SimpleHTTPRequestHandler):
    def do_GET(self):
        if urlparse(self.path).path.endswith("/status.json"):
            ref = parse_qs(urlparse(self.headers.get("Referer", "")).query)
            body = json.dumps(status(ref.get("s", ["ok"])[0])).encode()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Cache-Control", "no-store")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
        else:
            super().do_GET()

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    print("Preview on http://127.0.0.1:8099/  (scenarios: ?s=ok|warn|bad|stale|nossd)")
    ThreadingHTTPServer(("127.0.0.1", 8099), partial(Handler, directory=str(WWW))).serve_forever()
