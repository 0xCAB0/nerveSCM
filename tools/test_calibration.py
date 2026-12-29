"""Synthetic host metadata only. Tests never contact a host."""

import csv
import hashlib
import json
import subprocess
import tempfile
import unittest
from contextlib import nullcontext
from pathlib import Path
from unittest.mock import Mock, patch

import calibration as cal
import host_counters as host


def setUpModule():
    if cal.PRIVATE.is_symlink():
        raise RuntimeError("Refusing a redirected private directory")
    cal.PRIVATE.mkdir(mode=0o700, exist_ok=True)


def snapshot(rx=20, tx=30, name="Synthetic-A"):
    return (f"Active=TRUE\r\r\nInstanceName={name}\r\r\nParityErrorCount=0\r\r\n"
            f"ReceivedCount={rx}\r\r\nTransmittedCount={tx}\r\r\n\r\r\n")


class MarkerTest(unittest.TestCase):
    def test_local_is_default_and_events_survive_until_finalize(self):
        with tempfile.TemporaryDirectory(dir=cal.PRIVATE) as tmp:
            with patch.object(cal, "RUNS", Path(tmp)), patch("subprocess.Popen") as ssh:
                with cal.Journal("markers") as journal:
                    self.assertFalse(journal.key("?"))
                    self.assertFalse(journal.key("1"))
                    self.assertFalse(journal.key("h"))
                    self.assertTrue(journal.key("q"))
                    folder = journal.folder
                    events = (folder / "events.jsonl").read_text().splitlines()
                    self.assertEqual(len(events), 2)
                    self.assertEqual([json.loads(r)["marker"] for r in events], ["start", "hold"])
                    self.assertFalse(json.loads((folder / "manifest.json").read_text())["closed"])
                ssh.assert_not_called()
                self.assertEqual(folder.stat().st_mode & 0o777, 0o700)
                manifest = json.loads((folder / "manifest.json").read_text())
                self.assertTrue(manifest["closed"])
                self.assertEqual(manifest["samples"], 0)
                self.assertEqual(manifest["markers"], 2)
                for name, info in manifest["files"].items():
                    path = folder / name
                    self.assertEqual(path.stat().st_mode & 0o077, 0)
                    self.assertEqual(info["sha256"], hashlib.sha256(path.read_bytes()).hexdigest())
                with (folder / "timeline.csv").open() as f:
                    rows = list(csv.DictReader(f))
                self.assertEqual(rows[1]["marker"], "hold")
                self.assertTrue(rows[1]["utc"].endswith("Z"))
                self.assertGreaterEqual(int(rows[1]["elapsed_ms"]), int(rows[0]["elapsed_ms"]))

    def test_interruption_finalizes_without_a_completion_marker(self):
        with tempfile.TemporaryDirectory(dir=cal.PRIVATE) as tmp:
            with patch.object(cal, "RUNS", Path(tmp)), self.assertRaises(KeyboardInterrupt):
                with cal.Journal("markers") as journal:
                    journal.key("a")
                    raise KeyboardInterrupt
            data = json.loads((journal.folder / "manifest.json").read_text())
            self.assertEqual(data["reason"], "interrupted")
            self.assertEqual(data["markers"], 1)

    def test_arrow_keys_do_not_record_events(self):
        with tempfile.TemporaryDirectory(dir=cal.PRIVATE) as tmp:
            with patch.object(cal, "RUNS", Path(tmp)), cal.Journal("markers") as journal:
                for char in "\x1b[A\x1b[B\x1b[C\x1b[15~":
                    journal.key(char)
                self.assertEqual(journal.data["markers"], 0)


class CounterTest(unittest.TestCase):
    def test_terminal_shows_cumulative_errors_and_unknowns_on_baseline(self):
        raw = snapshot().replace("ParityErrorCount=0", "ParityErrorCount=0\r\nSerialOverrunErrorCount=7")
        row, = host.Counters().add(host.parse(raw.encode(), 0), 1200)
        line = cal.counter_line(row)
        self.assertIn("P1 baseline", line)
        self.assertIn("RX/s — TX/s —", line)
        self.assertIn("cumulative errors: serial_overruns=7", line)
        self.assertIn("parity_errors=0", line)
        self.assertIn("frame_errors=—", line)
        self.assertIn("buffer_overruns=—", line)

    def test_denial_despite_exit_zero_and_no_partial_rows(self):
        for reply in [b"", b"XP_TIME=01:02:03,45\r\n", b"Error de Win32: Acceso denegado.",
                      snapshot(-1).encode(), snapshot("foo").encode(),
                      (snapshot() + snapshot()).encode(),
                      (snapshot() + "InstanceName=Missing\r\nReceivedCount=2").encode(),
                      (snapshot() + "ERROR: Access denied").encode()]:
            with self.subTest(reply=reply), self.assertRaises(host.Failure):
                host.parse(reply, 0)
        with self.assertRaises(host.Failure):
            host.parse(snapshot().encode(), 1)

    def test_reordered_ports_unknown_errors_and_clock(self):
        counters = host.Counters()
        first = (snapshot() + snapshot(3, 5, "Synthetic-B")).encode("utf-16")
        rows = counters.add(host.parse(first, 0), 1000)
        self.assertEqual(rows[0]["parity_errors"], 0)
        self.assertNotIn("frame_errors", rows[0])
        self.assertNotIn("rx_per_s", rows[0])
        next_sample = snapshot(5, 6, "Synthetic-B") + snapshot(30, 45)
        rows = counters.add(host.parse(next_sample.encode(), 0), 6000)
        self.assertEqual(rows[0]["rx_per_s"], 2)
        self.assertEqual(rows[0]["tx_per_s"], 3)
        self.assertEqual(rows[1]["rx_per_s"], 0.4)
        rows = counters.add(host.parse(next_sample.encode(), 0), 6000)
        self.assertTrue(all("rx_per_s" not in row for row in rows))
        with self.assertRaises(host.Failure):
            counters.add(host.parse(snapshot().encode(), 0), 11000)

    def test_one_decrease_restarts_epoch_for_all_ports(self):
        counters = host.Counters()
        for i, rx in enumerate([20, 1, 21]):
            data = snapshot(rx) + snapshot(30 + i, 7, "Synthetic-B")
            rows = counters.add(host.parse(data.encode(), 0), 1000 + 5000 * i)
            if i == 1:
                self.assertTrue(all(row["epoch"] == 2 and "rx_per_s" not in row for row in rows))
                self.assertEqual(rows[0]["quality"], "counter_decrease")
        self.assertEqual(rows[0]["rx_per_s"], 4)

    def test_review_required_before_any_connection(self):
        for mode in ("--check", "--counters"):
            with patch("sys.argv", ["calibration", mode]), patch("subprocess.Popen") as ssh:
                with self.assertRaises(SystemExit) as exc:
                    cal.main()
                self.assertEqual(exc.exception.code, 2)
                ssh.assert_not_called()

    def test_one_check_only_and_private_report(self):
        with tempfile.TemporaryDirectory(dir=cal.PRIVATE) as tmp:
            with patch.object(cal, "RUNS", Path(tmp)), cal.Journal("check") as journal:
                with patch.object(host, "query", return_value=(snapshot().encode(), 0)) as query:
                    cal.sample(journal, None)
                    query.assert_called_once()
            self.assertEqual(journal.data["samples"], 1)
            self.assertEqual(journal.data["reason"], "check_ok")
            self.assertEqual((journal.folder / "sample-001.bin").read_bytes(), snapshot().encode())
            text = (journal.folder / "timeline.csv").read_text()
            self.assertNotIn("Synthetic-A", text)
            self.assertIn("baseline", text)

    def test_denial_stops_polling_and_preserves_local_keys(self):
        with tempfile.TemporaryDirectory(dir=cal.PRIVATE) as tmp:
            with patch.object(cal, "RUNS", Path(tmp)), cal.Journal("counters") as journal:
                with (
                    patch.object(host, "session", return_value=nullcontext()),
                    patch.object(host, "query", return_value=(b"Acceso denegado.", 0)) as query,
                    patch.object(cal, "keyboard", return_value=nullcontext(123)),
                    patch("select.select", return_value=([123], [], [])),
                    patch("os.read", side_effect=[b"h", b"q"]),
                ):
                    self.assertEqual(cal.record(journal), 1)
                    query.assert_called_once()
            self.assertEqual(journal.data["polling_stop"], "access_denied")
            self.assertEqual(journal.data["samples"], 0)
            self.assertEqual(journal.data["markers"], 1)

    def test_sampling_delay_and_deadline_no_real_clock_or_host(self):
        now = 0
        requests = []

        def fake_query(folder, read_keys, timeout):
            nonlocal now
            requests.append((now, timeout))
            now += 1
            return snapshot().encode(), 0

        def wait(fd, journal, delay):
            nonlocal now
            now += delay

        self.assertEqual((host.INTERVAL, host.LIMIT), (5, 900))
        with tempfile.TemporaryDirectory(dir=cal.PRIVATE) as tmp:
            with (
                patch.object(cal, "RUNS", Path(tmp)),
                cal.Journal("counters") as journal,
                patch("time.monotonic", side_effect=lambda: now),
                patch.object(host, "LIMIT", 14),
                patch.object(host, "query", side_effect=fake_query),
                patch.object(cal, "read_key", side_effect=wait),
            ):
                cal.sample(journal, None)
            self.assertEqual(requests, [(0, 10), (6, 8), (12, 2)])
            self.assertEqual(journal.data["polling_stop"], "time_limit")

    def test_only_one_ssh_session_per_capture_root(self):
        with tempfile.TemporaryDirectory(dir=cal.PRIVATE) as tmp:
            folder = Path(tmp)
            with host.exclusive(folder), patch("subprocess.Popen") as ssh:
                with self.assertRaisesRegex(host.Failure, "already_running"), host.session(folder):
                    self.fail("second connection was allowed")
                ssh.assert_not_called()

    def test_read_only_request_and_no_reconnect(self):
        with patch.object(host, "process") as process:
            proc = process.return_value.__enter__.return_value
            proc.communicate.return_value = (snapshot().encode(), None)
            proc.returncode = 0
            host.query(Path("."), lambda: None, 10)
            args = process.call_args.args
            self.assertIn("ProxyCommand=false", args)
            self.assertIn("BatchMode=yes", args)
            self.assertEqual(args[-1], r"cmd.exe /d /c wmic /namespace:\\root\wmi path MSSerial_PerformanceInformation get /value")

    def test_stop_during_query_terminates_process(self):
        with patch("subprocess.Popen") as popen:
            proc = popen.return_value
            proc.poll.return_value = None
            proc.communicate.side_effect = subprocess.TimeoutExpired("synthetic", 0.1)
            stop = Mock(side_effect=[None, cal.Stop])
            with self.assertRaises(cal.Stop):
                host.query(Path("."), stop, 10)
            proc.terminate.assert_called_once()
            proc.wait.assert_called_once()
            self.assertEqual(popen.call_args.kwargs["stdin"], subprocess.DEVNULL)
            self.assertEqual(popen.call_args.kwargs["env"]["SSH_ASKPASS_REQUIRE"], "never")


if __name__ == "__main__":
    unittest.main()
