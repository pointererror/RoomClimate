"""米家 3 Pro 蓝牙记录器。本机管理，局域网只读。"""
import ipaddress
import json
import re
import os
import signal
import sqlite3
import subprocess
import threading
import time
import webbrowser
from http.server import BaseHTTPRequestHandler
from socketserver import ThreadingTCPServer
from pathlib import Path

from history import HistorySync, prepare

ROOT = Path(__file__).resolve().parent
DATA = ROOT / ".local"
PORT = 8765
URL = f"http://127.0.0.1:{PORT}"
LAN_RANGES = tuple(map(ipaddress.ip_network, ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16")))
lock = threading.RLock()
state = {"status": "starting", "changed": int(time.time()), "seen": 0}
reader = None
sync = HistorySync(DATA)


def mark(status):
    if state["status"] != status:
        state.update(status=status, changed=int(time.time()))


def collect(proc):
    with sqlite3.connect(DATA / "room.db") as db:
        for line in proc.stdout:
            fields = line.split()
            now = int(time.time())
            with lock:
                if reader is not proc:
                    return
                if not fields:
                    continue
                if fields[0] in ("temp", "humidity", "co2"):
                    # 各传感器独立上报。同一秒内合并字段，跨秒不沿用旧值。
                    column = fields[0]
                    value = float(fields[1]) if column == "temp" else int(fields[1])
                    db.execute(f"INSERT INTO readings(ts, {column}) VALUES (?, ?) "
                               f"ON CONFLICT(ts) DO UPDATE SET {column}=excluded.{column}", (now, value))
                    db.commit()
                    state["seen"] = now
                    mark("listening")
                elif fields[0] == "sample":
                    temp, humidity, co2 = float(fields[1]), int(fields[2]), int(fields[3])
                    db.execute("INSERT OR REPLACE INTO readings VALUES (?, ?, ?, ?)",
                               (now, temp, humidity, co2 if co2 >= 0 else None))
                    db.commit()
                    mark("connected")
                elif fields[0] == "battery":
                    db.execute("INSERT OR REPLACE INTO battery VALUES (1, ?, ?)", (now, int(fields[1])))
                    db.commit()
                    state["seen"] = now
                elif fields[0] == "seen":
                    state["seen"] = now
                else:
                    mark(fields[0])
    proc.wait()
    with lock:
        if reader is proc and state["status"] != "keychain":
            mark("error")


def run_sensor(active):
    global reader
    with lock:
        if reader and reader.poll() is None:
            if active:
                return
            reader.terminate()
            reader.wait(timeout=5)
        reader = None
        if not active:
            mark("paused")
            return
        mark("starting")
        reader = subprocess.Popen([str(DATA / "room-sensor")], stdout=subprocess.PIPE, text=True)
        threading.Thread(target=collect, args=(reader,), daemon=True).start()


def lan_interfaces():
    """只选 Mac 物理网卡上的私网 IPv4 地址，排除 VPN、回环和公网地址。"""
    config = subprocess.check_output(["/sbin/ifconfig"], text=True, timeout=4)
    for section in re.split(r"(?m)(?=^\w+: flags=)", config):
        if not re.match(r"en[0-9]+:", section) or "status: active" not in section:
            continue
        for ip, mask in re.findall(r"inet ([0-9.]+) netmask (0x[0-9a-fA-F]+)", section):
            interface = ipaddress.IPv4Interface(f"{ip}/{ipaddress.IPv4Address(int(mask, 16))}")
            if any(interface.network.subnet_of(private) for private in LAN_RANGES):
                yield interface


class LocalServer(ThreadingTCPServer):
    daemon_threads = True
    allow_reuse_address = True
    lan = None

    def verify_request(self, request, client_address):
        if self.lan is None:
            return client_address[0] == "127.0.0.1"
        return ipaddress.ip_address(client_address[0]) in self.lan.network


class Dashboard(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def respond(self, body, mime="application/json"):
        self.send_response(200)
        self.send_header("Content-Type", mime + "; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Frame-Options", "DENY")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        try:
            self.wfile.write(body)
        except (ConnectionResetError, BrokenPipeError):
            pass

    def do_GET(self):
        host, port = self.server.server_address
        if self.headers.get("Host") != f"{host}:{port}":
            return self.send_error(403)
        if self.path == "/":
            return self.respond((ROOT / "index.html").read_bytes(), "text/html")
        if self.path == "/sync":
            if self.server.lan is not None:
                return self.send_error(403)
            return self.respond(json.dumps(sync.snapshot()).encode())
        if self.path != "/api":
            return self.send_error(404)
        with lock, sqlite3.connect(DATA / "room.db") as db:
            cutoff = int(time.time()) - 7 * 86400
            hourly = db.execute("SELECT * FROM hourly WHERE ts >= ? ORDER BY ts", (cutoff,)).fetchall()
            rows = db.execute("SELECT * FROM readings WHERE ts >= ? ORDER BY ts",
                              (cutoff,)).fetchall()
            latest = rows[-1] if rows else db.execute("SELECT * FROM readings ORDER BY ts DESC LIMIT 1").fetchone()
            battery = db.execute("SELECT ts, percent FROM battery").fetchone()
            body = dict(state, hourly=hourly, rows=rows, latest=latest, battery=battery)
        previous = DATA / "previous.json"
        if not latest and previous.exists():
            body["previous"] = json.loads(previous.read_text())
        self.respond(json.dumps(body).encode())

    def do_POST(self):
        # 局域网监听器只读，即使客户端伪造本机 Host 和 Origin 也不能执行操作。
        if self.server.lan is not None or self.headers.get("Origin") != URL or self.headers.get("Host") != URL[7:]:
            return self.send_error(403)
        if self.path in ("/sync", "/sync/cancel"):
            if self.path == "/sync":
                sync.start()
            else:
                sync.cancel()
            return self.respond(json.dumps(sync.snapshot()).encode())
        if self.path not in ("/pause", "/resume"):
            return self.send_error(404)
        run_sensor(self.path == "/resume")
        self.respond(b"{}")


def serve_lan():
    """单独绑定局域网地址，局域网不可用时保留本机服务。"""
    listeners = []
    try:
        interfaces = list(lan_interfaces())
    except (OSError, subprocess.SubprocessError, ValueError) as error:
        print("无法获取局域网地址", type(error).__name__, flush=True)
        return listeners
    for interface in interfaces:
        try:
            listener = LocalServer((str(interface.ip), PORT), Dashboard)
        except OSError as error:
            print("局域网端口不可用", error.errno, flush=True)
            continue
        listener.lan = interface
        listeners.append(listener)
        threading.Thread(target=listener.serve_forever, daemon=True).start()
        print(f"局域网只读 http://{interface.ip}:{PORT}/", flush=True)
    return listeners


if __name__ == "__main__":
    os.umask(0o077)
    DATA.mkdir(exist_ok=True)
    if not (DATA / "room-sensor").is_file():
        subprocess.run([str(ROOT / "build.sh")], check=True)
    if not (DATA / "history-sync").is_file():
        subprocess.run([str(ROOT / "build-history.sh")], check=True)
    try:
        server = LocalServer(("127.0.0.1", PORT), Dashboard)
    except OSError:
        print("端口已占用，请检查", URL)
        raise SystemExit(1)
    with sqlite3.connect(DATA / "room.db") as conn:
        conn.executescript("""
        CREATE TABLE IF NOT EXISTS readings(ts INTEGER PRIMARY KEY, temp REAL, humidity INTEGER, co2 INTEGER);
        CREATE TABLE IF NOT EXISTS battery(id INTEGER PRIMARY KEY, ts INTEGER, percent INTEGER);
        """)
        prepare(conn)
    listeners = serve_lan()
    signal.signal(signal.SIGTERM, lambda *_: exit(0))
    try:
        run_sensor(True)
        print(URL, flush=True)
        if os.getenv("OPEN_ROOM"):
            webbrowser.open(URL)
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        sync.cancel()
        run_sensor(False)
        server.server_close()
        for listener in listeners:
            listener.shutdown()
            listener.server_close()
