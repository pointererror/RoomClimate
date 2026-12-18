import sqlite3
import unittest

from history import RECORD, decode_record, prepare, save_records


class HistoryTests(unittest.TestCase):
    def setUp(self):
        self.db = sqlite3.connect(":memory:")
        self.addCleanup(self.db.close)
        prepare(self.db)
        self.db.executescript("""
            CREATE TABLE readings(ts INTEGER PRIMARY KEY, temp REAL, humidity INTEGER, co2 INTEGER);
            CREATE TABLE battery(id INTEGER PRIMARY KEY, ts INTEGER, percent INTEGER);
        """)

    def test_ranges_and_missing_co2(self):
        ts = 1796241600
        idx, row = decode_record(RECORD.pack(0, ts, 285, 57, 799, 238, 28, 452), ts)
        self.assertEqual((idx, row), (0, (ts, 23.8, 28.5, 28, 57, 452, 799)))
        _, row = decode_record(RECORD.pack(1, ts, -20, 15, 0, -31, 13, 0), ts)
        self.assertEqual(row, (ts, -3.1, -2, 13, 15, None, None))

    def test_invalid_record(self):
        for hi, lo in [(300, 450), (500, 0), (750, 801)]:
            with self.assertRaises(ValueError):
                decode_record(RECORD.pack(1, 1796241600, 233, 30, hi, 231, 25, lo), 1796241600)

    def test_duplicate_and_same_second(self):
        self.db.execute("INSERT INTO readings VALUES(1,25,NULL,NULL)")
        records = [(1, 20, 28, 14, 17, None, None)]
        self.assertEqual(save_records(self.db, records, (1, 24, 15, 647), (1, 100)), 1)
        self.assertEqual(save_records(self.db, records), 0)
        self.assertEqual(self.db.execute("SELECT * FROM readings").fetchall(), [(1, 25, 15, 647)])
        self.assertEqual(self.db.execute("SELECT count(*) FROM hourly").fetchone(), (1,))

    def test_rollback(self):
        with self.assertRaises(sqlite3.ProgrammingError):
            save_records(self.db, [(1, 20, 28, 14, 17, None, None), (2,)])
        self.assertEqual(self.db.execute("SELECT count(*) FROM hourly").fetchone(), (0,))


class SyncFlowTests(unittest.TestCase):
    def run_flow(self, lines, returncode=0):
        import io
        import tempfile
        from pathlib import Path
        from unittest.mock import Mock, patch
        from history import HistorySync

        with tempfile.TemporaryDirectory() as path:
            sync = HistorySync(Path(path))
            db = sqlite3.connect(Path(path)/"room.db")
            prepare(db)
            proc = Mock(stdout=io.StringIO(lines))
            proc.wait.return_value = proc.poll.return_value = returncode
            sync.info = {"phase": "starting"}
            with patch("history.subprocess.Popen", return_value=proc):
                sync._run()
            count = db.execute("SELECT count(*) FROM hourly").fetchone()[0]
            db.close()
            return sync.snapshot(), count

    def test_complete_and_interrupted(self):
        import base64
        frame = RECORD.pack(2, 1796241600, 241, 18, 0, 228, 15, 0)
        lines = "waiting\nconnecting\nrange 2 2\nrecord " + base64.b64encode(frame).decode() + "\n"
        status, saved = self.run_flow(lines+"done\n")
        self.assertEqual((status["phase"], saved, status["missing"]), ("done", 1, 1))
        for sample in [lines, lines+"error disconnect\n", lines.replace("2 2","1 2")+"done\n"]:
            status, saved = self.run_flow(sample)
            self.assertEqual((status["phase"], saved), ("error", 0))

    def test_timeout_and_concurrent_start(self):
        from history import HistorySync
        status, saved = self.run_flow("waiting\nerror timeout\n", 1)
        self.assertEqual((status["error"], saved), ("timeout", 0))
        sync = HistorySync(None)
        sync.info = {"phase":"waiting"}
        self.assertFalse(sync.start())
        sync.cancel()
        sync._run()
        self.assertEqual(sync.snapshot()["phase"], "cancelled")
