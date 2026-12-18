"""米家 3 Pro 历史同步。小时极值独立存放，不参与实测均值。"""
import base64
import sqlite3
import struct
import subprocess
import threading
import time

RECORD = struct.Struct("<IIhBHhBH")
ACTIVE = {"starting", "waiting", "connecting", "reading", "cancelling"}


def prepare(db):
    db.execute("""CREATE TABLE IF NOT EXISTS hourly (
        ts INTEGER PRIMARY KEY, tmin REAL, tmax REAL, hmin INTEGER, hmax INTEGER,
        cmin INTEGER, cmax INTEGER)""")


def decode_record(raw, now):
    index, ts, thi, hhi, chi, tlo, hlo, clo = RECORD.unpack(raw)
    if not (946684800 <= ts <= now + 300 and -300 <= tlo <= thi <= 1000 and hlo <= hhi <= 100):
        raise ValueError("invalid history")
    if clo == chi == 0:
        clo = chi = None
    elif not 400 <= clo <= chi <= 5000:
        raise ValueError("invalid CO2 range")
    return index, (ts, tlo / 10, thi / 10, hlo, hhi, clo, chi)


def save_records(db, records, live=None, battery=None):
    # 仅在全部索引接收并校验完成后提交。重复同步不会覆盖同秒实测或生成重复记录。
    with db:
        before = db.total_changes
        db.executemany("INSERT INTO hourly VALUES (?,?,?,?,?,?,?) ON CONFLICT(ts) DO NOTHING", records)
        added = db.total_changes - before
        if live:
            db.execute("""INSERT INTO readings VALUES (?,?,?,?) ON CONFLICT(ts) DO UPDATE SET
                       temp=coalesce(temp,excluded.temp),humidity=coalesce(humidity,excluded.humidity),
                       co2=coalesce(co2,excluded.co2)""", live)
        if battery:
            db.execute("""INSERT INTO battery VALUES (1,?,?) ON CONFLICT(id) DO UPDATE SET
                       ts=excluded.ts,percent=excluded.percent WHERE battery.ts<=excluded.ts""", battery)
    return added


class HistorySync:
    def __init__(self, directory):
        self.directory = directory
        self.lock = threading.Lock()
        self.process = None
        self.info = {"phase": "idle"}

    def snapshot(self):
        with self.lock:
            return self.info.copy()

    def start(self):
        with self.lock:
            if self.info["phase"] in ACTIVE:
                return False
            self.info = dict(phase="starting", received=0, total=0)
            threading.Thread(target=self._run, daemon=True).start()
            return True

    def cancel(self):
        with self.lock:
            if self.info["phase"] in ACTIVE:
                self.info["phase"] = "cancelling"
                if self.process and self.process.poll() is None:
                    self.process.terminate()

    def _run(self):
        error = "read"
        proc = None
        watchdog = None
        records = []
        expected = total = live = battery = None
        completed = False
        try:
            with self.lock:
                if self.info["phase"] == "cancelling":
                    return
                proc = subprocess.Popen([str(self.directory / "history-sync")],
                                        stdout=subprocess.PIPE, text=True)
                self.process = proc
            watchdog = threading.Timer(180, proc.kill)
            watchdog.start()
            for line in proc.stdout:
                kind, _, payload = line.strip().partition(" ")
                with self.lock:
                    if self.info["phase"] == "cancelling":
                        return
                    if kind in ("waiting", "connecting"):
                        self.info.update(phase=kind, deadline=int(time.time())+(60 if kind == "waiting" else 15))
                    elif kind == "range":
                        expected, last = map(int, payload.split())
                        total = last - expected + 1
                        if not 0 <= total <= 10000:
                            raise ValueError()
                        self.info.update(phase="reading", total=total)
                    elif kind == "record":
                        idx, sample = decode_record(base64.b64decode(payload, validate=True), time.time())
                        if idx != expected or (records and sample[0] <= records[-1][0]):
                            error = "gap"
                            return
                        expected += 1
                        records.append(sample)
                        self.info["received"] = len(records)
                    elif kind == "live":
                        temp, rh, _, co2 = struct.unpack("<hBHH", base64.b64decode(payload, validate=True))
                        if -3000 <= temp <= 10000 and rh <= 100:
                            live = (int(time.time()), temp / 100, rh, co2 if 400 <= co2 <= 5000 else None)
                    elif kind == "battery":
                        cell, = struct.unpack("B", base64.b64decode(payload, validate=True))
                        if cell <= 100:
                            battery = (int(time.time()), cell)
                    elif kind in ("error", "keychain"):
                        error = payload or "keychain"
                        return
                    elif kind == "done":
                        completed = True
            if proc.wait() != 0 or not completed or len(records) != total:
                if self.info["phase"] == "starting":
                    error = "authorization"
                return
            with self.lock:
                if self.info["phase"] == "cancelling":
                    return
                with sqlite3.connect(self.directory / "room.db") as db:
                    added = save_records(db, records, live, battery)
                self.info.update(phase="done", added=added, missing=sum(r[5] is None for r in records))
        except (struct.error, ValueError):
            error = "format"
        except sqlite3.Error:
            error = "storage"
        except OSError:
            error = "launch"
        finally:
            if watchdog:
                watchdog.cancel()
            if proc:
                if proc.poll() is None:
                    proc.terminate()
                try:
                    proc.wait(timeout=2)
                except subprocess.TimeoutExpired:
                    proc.kill()
                    proc.wait()
                proc.stdout.close()
            with self.lock:
                if self.process is proc:
                    self.process = None
                    if self.info["phase"] == "cancelling":
                        self.info.update(phase="cancelled")
                    elif self.info["phase"] in ACTIVE:
                        self.info.update(phase="error", error=error)
