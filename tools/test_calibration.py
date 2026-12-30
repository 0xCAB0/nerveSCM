"""Synthetic host metadata only. Tests never contact a host."""

import csv
import errno
import hashlib
import io
import json
import subprocess
import tempfile
import unittest
from contextlib import nullcontext, redirect_stdout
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


# --- S05/S06 (follow-up review V5-V7, D33): synthetic journal helpers --------
#
# Everything below is constructed synthetic test material. The verifier tests
# hand-build journals in the recorder's on-disk format so the verifier is
# exercised independently of the recorder that produced the format.

UTC = "2026-12-30T12:00:00.000Z"


def synth_row(instance, rx, tx, quality, epoch=1, active=True, rates=None, errors=None):
    row = {"instance": instance, "rx": rx, "tx": tx, "quality": quality,
           "epoch": epoch, "active": active}
    if rates is not None:
        row["rx_per_s"], row["tx_per_s"] = rates
    if errors:
        row.update(errors)
    return row


def synth_sample(elapsed, rx1, tx1, rx2=3, tx2=5, quality="approximate_host_rate",
                 epoch=1, active1=True, active2=True, rates1=None, rates2=None):
    def raw_for(rx, tx, name, active):
        text = snapshot(rx, tx, name)
        if active is None:
            text = text.replace("Active=TRUE\r\r\n", "")
        elif active is False:
            text = text.replace("Active=TRUE", "Active=FALSE")
        return text

    raw = (raw_for(rx1, tx1, "Synthetic-A", active1) +
           raw_for(rx2, tx2, "Synthetic-B", active2)).encode()
    # Rows mirror the raw reply exactly (counters, errors, Active), so the
    # verifier's raw-to-row equality holds by construction.
    parsed = host.parse(raw, 0)
    rows = []
    for i, name in enumerate(sorted(parsed), 1):
        row = dict(parsed[name], instance=f"P{i}", quality=quality, epoch=epoch)
        rates = rates1 if i == 1 else rates2
        if rates is not None:
            row["rx_per_s"], row["tx_per_s"] = rates
        row["_elapsed"] = elapsed
        rows.append(row)
    return raw, rows


def write_journal(folder, samples, markers=(), mode="counters", closed=True,
                  reason="operator_stop", polling_stop=None, partial=None,
                  schema="host-diagnostics.journal.v1",
                  classification="field_metadata_only_not_serial_payload"):
    """samples: [(raw_bytes, [rows with _elapsed])]; markers: [(elapsed_ms, name)]."""
    events = [{"utc": UTC, "elapsed_ms": elapsed, "kind": "operator", "marker": name}
              for elapsed, name in markers]
    for number, (raw, rows) in enumerate(samples, 1):
        (folder / f"sample-{number:03d}.bin").write_bytes(raw)
        for row in rows:
            events.append({"utc": UTC, "elapsed_ms": row["_elapsed"], "kind": "host_counters",
                           "sample": number, "received_ms": row["_elapsed"],
                           "query_ms": 100, "query_start_ms": row["_elapsed"] - 100,
                           **{k: v for k, v in row.items() if not k.startswith("_")}})
    events.sort(key=lambda e: e["elapsed_ms"])
    (folder / "events.jsonl").write_text("".join(json.dumps(e) + "\n" for e in events))
    with (folder / "timeline.csv").open("w", newline="") as output:
        writer = csv.DictWriter(output, fieldnames=cal.FIELDS, extrasaction="ignore")
        writer.writeheader()
        for event in events:
            writer.writerow(event)
    data = {"schema": schema, "classification": classification, "id": folder.name,
            "mode": mode, "closed": closed, "reason": reason, "started_utc": UTC,
            "clock": "Linux UTC and monotonic elapsed milliseconds",
            "clock_sync_verified": False, "markers": len(markers), "samples": len(samples),
            "files": {}, "partial_sample": partial}
    if polling_stop:
        data["polling_stop"] = polling_stop
    if mode != "markers":
        data["discontinuities"] = 0
    for path in folder.iterdir():
        if path.is_file() and path.name != "manifest.json":
            body = path.read_bytes()
            data["files"][path.name] = {"bytes": len(body), "sha256": hashlib.sha256(body).hexdigest()}
    (folder / "manifest.json").write_text(json.dumps(data, indent=2))
    return data


def clean_samples(n=2):
    samples = []
    for i in range(n):
        quality = "baseline" if i == 0 else "approximate_host_rate"
        rates1 = None if i == 0 else (2.0, 0.0)
        rates2 = None if i == 0 else (0.0, 0.0)
        samples.append(synth_sample(10000 + 5000 * i, 20 + 10 * i, 30,
                                    quality=quality, rates1=rates1, rates2=rates2))
    return samples


class CommitAccountingTest(unittest.TestCase):
    """S05 (V5): a snapshot is committed only after every row is durable."""

    def _rows(self):
        return [synth_row("P1", 20, 30, "baseline"), synth_row("P2", 3, 5, "baseline")]

    def test_interrupted_snapshot_is_partial_and_preserved(self):
        raw = (snapshot() + snapshot(3, 5, "Synthetic-B")).encode()
        for point, expected_rows, raw_expected in (
            ("before_raw", 0, False),
            ("before_first_row", 0, True),
            ("before_second_row", 1, True),
        ):
            with self.subTest(point=point), tempfile.TemporaryDirectory(dir=cal.PRIVATE) as tmp:
                with patch.object(cal, "RUNS", Path(tmp)):
                    journal = cal.Journal("counters")
                    error = OSError(errno.ENOSPC, "synthetic disk full")
                    if point == "before_raw":
                        ctx = patch.object(Path, "open", side_effect=error)
                    else:
                        original = journal.event
                        calls = []

                        def flaky(*args, **kwargs):
                            calls.append(1)
                            if len(calls) == (1 if point == "before_first_row" else 2):
                                raise error
                            return original(*args, **kwargs)

                        ctx = patch.object(journal, "event", flaky)
                    with self.assertRaises(OSError):
                        with journal:
                            with ctx:
                                journal.snapshot(raw, self._rows(), 6000, 100, query_start=5900)
                    manifest = json.loads((journal.folder / "manifest.json").read_text())
                    self.assertEqual(manifest["samples"], 0)
                    self.assertEqual(manifest["reason"], "interrupted")
                    partial = manifest["partial_sample"]
                    self.assertEqual(partial["expected_rows"], 2)
                    self.assertEqual(partial["rows_written"], expected_rows)
                    self.assertEqual(partial["raw_written"], raw_expected)
                    if raw_expected:
                        self.assertTrue((journal.folder / "sample-001.bin").exists())

    def test_successful_snapshot_commits_after_all_rows(self):
        with tempfile.TemporaryDirectory(dir=cal.PRIVATE) as tmp:
            with patch.object(cal, "RUNS", Path(tmp)), cal.Journal("counters") as journal:
                raw = (snapshot() + snapshot(3, 5, "Synthetic-B")).encode()
                journal.snapshot(raw, self._rows(), 6000, 100, query_start=5900)
                self.assertEqual(journal.data["samples"], 1)
            manifest = json.loads((journal.folder / "manifest.json").read_text())
            self.assertEqual(manifest["samples"], 1)
            self.assertIsNone(manifest["partial_sample"])
            events = [json.loads(line) for line in
                      (journal.folder / "events.jsonl").read_text().splitlines()]
            self.assertEqual(len(events), 2)
            self.assertTrue(all(e["query_start_ms"] == 5900 for e in events))

    def test_disk_full_during_raw_sync_marks_partial(self):
        with tempfile.TemporaryDirectory(dir=cal.PRIVATE) as tmp:
            with patch.object(cal, "RUNS", Path(tmp)):
                journal = cal.Journal("counters")
                raw = (snapshot() + snapshot(3, 5, "Synthetic-B")).encode()
                with patch.object(cal, "sync", side_effect=OSError(errno.ENOSPC, "full")), \
                        self.assertRaises(OSError):
                    journal.snapshot(raw, self._rows(), 6000, 100, query_start=5900)
                journal.__exit__(None, None, None)
                manifest = json.loads((journal.folder / "manifest.json").read_text())
                self.assertEqual(manifest["samples"], 0)
                self.assertFalse(manifest["partial_sample"]["raw_written"])


class VerifierTest(unittest.TestCase):
    """S05 (V5): the read-only offline verifier certifies complete journals only."""

    def _verify(self, folder):
        import verify_journal
        return verify_journal.verify(folder)

    def test_clean_counters_journal_verifies(self):
        with tempfile.TemporaryDirectory(dir=cal.PRIVATE) as tmp:
            folder = Path(tmp)
            write_journal(folder, clean_samples(), markers=[(5000, "start"), (50000, "complete")])
            result = self._verify(folder)
            self.assertTrue(result["ok"], result["findings"])

    def test_marker_only_journal_is_valid_as_markers(self):
        with tempfile.TemporaryDirectory(dir=cal.PRIVATE) as tmp:
            folder = Path(tmp)
            write_journal(folder, [], markers=[(1000, "start"), (2000, "complete")], mode="markers")
            result = self._verify(folder)
            self.assertTrue(result["ok"], result["findings"])

    def test_corruptions_are_rejected(self):
        def corrupt_hash(folder):
            data = json.loads((folder / "manifest.json").read_text())
            data["files"]["sample-001.bin"]["sha256"] = "0" * 64
            (folder / "manifest.json").write_text(json.dumps(data))

        def corrupt_size(folder):
            data = json.loads((folder / "manifest.json").read_text())
            data["files"]["sample-001.bin"]["bytes"] += 1
            (folder / "manifest.json").write_text(json.dumps(data))

        def truncate_jsonl(folder):
            path = folder / "events.jsonl"
            path.write_text(path.read_text()[:-10])

        def missing_sample(folder):
            (folder / "sample-002.bin").unlink()

        def extra_file(folder):
            (folder / "sample-003.bin").write_bytes(b"extra")

        def drop_row(folder):
            path = folder / "events.jsonl"
            lines = path.read_text().splitlines()
            path.write_text("\n".join(lines[:-1]) + "\n")

        def tamper_raw(folder):
            path = folder / "sample-001.bin"
            body = path.read_bytes().replace(b"ReceivedCount=20", b"ReceivedCount=21", 1)
            path.write_bytes(body)
            data = json.loads((folder / "manifest.json").read_text())
            data["files"]["sample-001.bin"]["sha256"] = hashlib.sha256(body).hexdigest()
            (folder / "manifest.json").write_text(json.dumps(data))

        def csv_mismatch(folder):
            path = folder / "timeline.csv"
            path.write_text(path.read_text().replace("P1", "P9", 1))

        def non_monotonic(folder):
            path = folder / "events.jsonl"
            rows = [json.loads(line) for line in path.read_text().splitlines()]
            rows[-1]["elapsed_ms"] = 0
            path.write_text("".join(json.dumps(r) + "\n" for r in rows))

        for name, mutate in (
            ("hash", corrupt_hash), ("size", corrupt_size), ("truncated_jsonl", truncate_jsonl),
            ("missing_sample", missing_sample), ("extra_file", extra_file), ("drop_row", drop_row),
            ("tamper_raw", tamper_raw), ("csv_mismatch", csv_mismatch),
            ("non_monotonic", non_monotonic),
        ):
            with self.subTest(corruption=name), tempfile.TemporaryDirectory(dir=cal.PRIVATE) as tmp:
                folder = Path(tmp)
                write_journal(folder, clean_samples())
                mutate(folder)
                self.assertFalse(self._verify(folder)["ok"], name)

    def test_incomplete_termination_is_rejected(self):
        for kwargs in ({"reason": "interrupted"}, {"closed": False},
                       {"partial": {"attempt": 3, "raw_written": True,
                                    "rows_written": 1, "expected_rows": 2}},
                       {"schema": "other.v1"},
                       {"classification": "serial_payload"}):
            with self.subTest(kwargs=kwargs), tempfile.TemporaryDirectory(dir=cal.PRIVATE) as tmp:
                folder = Path(tmp)
                samples = clean_samples()
                if "partial" in kwargs:
                    samples = samples[:1]
                write_journal(folder, samples, **kwargs)
                self.assertFalse(self._verify(folder)["ok"], kwargs)

    def test_polling_failure_hidden_by_operator_stop_is_surfaced(self):
        with tempfile.TemporaryDirectory(dir=cal.PRIVATE) as tmp:
            folder = Path(tmp)
            write_journal(folder, clean_samples(), reason="operator_stop",
                          polling_stop="access_denied")
            result = self._verify(folder)
            self.assertTrue(any("polling_stop" in f for f in result["findings"]),
                            result["findings"])

    def test_verifier_is_read_only(self):
        with tempfile.TemporaryDirectory(dir=cal.PRIVATE) as tmp:
            folder = Path(tmp)
            write_journal(folder, clean_samples())
            before = {p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                      for p in folder.iterdir() if p.is_file()}
            self._verify(folder)
            after = {p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                     for p in folder.iterdir() if p.is_file()}
            self.assertEqual(before, after)


class ActiveQualificationTest(unittest.TestCase):
    """S06 (V6): Active syntax, instance qualification and rate gating."""

    def test_active_syntax_validated_and_unknowns_preserved(self):
        with self.assertRaisesRegex(host.Failure, "invalid_active_value"):
            host.parse(snapshot().replace("Active=TRUE", "Active=MAYBE").encode(), 0)
        absent = host.parse(snapshot().replace("Active=TRUE\r\r\n", "").encode(), 0)
        self.assertIsNone(absent["Synthetic-A"]["active"])
        false = host.parse(snapshot().replace("Active=TRUE", "Active=FALSE").encode(), 0)
        self.assertIs(false["Synthetic-A"]["active"], False)
        true = host.parse(snapshot().encode(), 0)
        self.assertIs(true["Synthetic-A"]["active"], True)

    def test_rates_require_active_true_on_both_endpoints(self):
        counters = host.Counters()
        counters.add(host.parse(snapshot().encode(), 0), 1000)
        rows = counters.add(host.parse(snapshot(30, 40).encode(), 0), 6000)
        self.assertEqual(rows[0]["rx_per_s"], 2)
        # TRUE -> FALSE: no rate across the change.
        rows = counters.add(host.parse(snapshot(40, 50).replace("Active=TRUE", "Active=FALSE").encode(), 0), 11000)
        self.assertNotIn("rx_per_s", rows[0])
        self.assertEqual(rows[0]["rate_withheld"], "active_not_true")
        # FALSE -> TRUE: still no rate across the change.
        rows = counters.add(host.parse(snapshot(50, 60).encode(), 0), 16000)
        self.assertNotIn("rx_per_s", rows[0])
        # TRUE -> TRUE again: rates resume.
        rows = counters.add(host.parse(snapshot(60, 70).encode(), 0), 21000)
        self.assertEqual(rows[0]["rx_per_s"], 2)
        # Unknown Active also withholds rates.
        rows = counters.add(host.parse(snapshot(70, 80).replace("Active=TRUE\r\r\n", "").encode(), 0), 26000)
        self.assertNotIn("rx_per_s", rows[0])

    def test_expected_instance_policy(self):
        single = host.parse(snapshot().encode(), 0)
        pair = host.parse((snapshot() + snapshot(3, 5, "Synthetic-B")).encode(), 0)
        # Run-relative default: a single instance is allowed to baseline.
        host.Counters().add(single, 1000)
        # Plan expectation: count.
        with self.assertRaises(host.Failure):
            host.Counters(expected={"count": 2}).add(single, 1000)
        host.Counters(expected={"count": 2}).add(pair, 1000)
        # Plan expectation: names.
        with self.assertRaises(host.Failure):
            host.Counters(expected={"names": ["Synthetic-A", "Synthetic-C"]}).add(pair, 1000)
        host.Counters(expected={"names": ["Synthetic-A", "Synthetic-B"]}).add(pair, 1000)

    def test_error_evidence_gap_is_marked_not_dated(self):
        counters = host.Counters()
        with_error = snapshot().replace("ParityErrorCount=0", "SerialOverrunErrorCount=7")
        counters.add(host.parse(with_error.encode(), 0), 1000)
        rows = counters.add(host.parse(snapshot(30, 40).encode(), 0), 6000)
        self.assertIn("serial_overruns", rows[0]["error_gap"])
        self.assertEqual(rows[0]["epoch"], 1)
        self.assertEqual(rows[0]["rx_per_s"], 2)
        rows = counters.add(host.parse(snapshot(40, 50).replace(
            "ParityErrorCount=0", "ParityErrorCount=0\r\r\nSerialOverrunErrorCount=3").encode(), 0), 11000)
        self.assertEqual(rows[0]["epoch"], 1)
        self.assertNotIn("error_gap", rows[0])


class RecorderFailureTest(unittest.TestCase):
    """S06 (V7): recorder failure modes stay visible; no real host is contacted."""

    def test_failed_login_reports_reason(self):
        with tempfile.TemporaryDirectory(dir=cal.PRIVATE) as tmp:
            folder = Path(tmp)
            with patch.object(host, "process") as process, \
                    patch.object(Path, "is_socket", return_value=False):
                process.return_value.__enter__.return_value.poll.return_value = 1
                with self.assertRaisesRegex(host.Failure, "login_failed_or_timed_out"):
                    with host.session(folder):
                        self.fail("session opened without a master")

    def test_lost_master_fails_locally(self):
        with patch.object(host, "process") as process:
            proc = process.return_value.__enter__.return_value
            proc.communicate.return_value = (b"", 255)
            proc.returncode = 255
            raw, status = host.query(Path("."), lambda: None, 10)
            self.assertEqual(status, 255)
            with self.assertRaisesRegex(host.Failure, "ssh_or_command_failed"):
                host.parse(raw, status)

    def test_late_last_reply_is_accepted(self):
        with patch.object(host, "process") as process:
            proc = process.return_value.__enter__.return_value
            proc.communicate.side_effect = [
                subprocess.TimeoutExpired("synthetic", 0.1),
                subprocess.TimeoutExpired("synthetic", 0.1),
                (snapshot().encode(), 0),
            ]
            proc.returncode = 0
            raw, status = host.query(Path("."), lambda: None, 10)
            self.assertEqual(status, 0)
            self.assertIn("Synthetic-A", raw.decode())

    def test_bad_data_after_valid_prefix_rejected(self):
        with self.assertRaises(host.Failure):
            host.parse(snapshot().encode() + b"\x00garbage", 0)

    def test_check_reports_instance_evidence_separately(self):
        with tempfile.TemporaryDirectory(dir=cal.PRIVATE) as tmp:
            output = io.StringIO()
            with patch.object(cal, "RUNS", Path(tmp)), cal.Journal("check") as journal, \
                    patch.object(host, "query", return_value=(snapshot().encode(), 0)), \
                    redirect_stdout(output):
                cal.sample(journal, None)
            self.assertEqual(journal.data["reason"], "check_ok")
            self.assertIn("Instances observed", output.getvalue())


class VerifierAnalysisTest(unittest.TestCase):
    """S06 (V7): epoch-total rates and indeterminate intervals against markers."""

    def test_epoch_totals_and_indeterminate_intervals(self):
        import verify_journal
        with tempfile.TemporaryDirectory(dir=cal.PRIVATE) as tmp:
            folder = Path(tmp)
            samples = [synth_sample(10000 + 5000 * i, 20 + 10 * i, 30,
                                    quality="baseline" if i == 0 else "approximate_host_rate",
                                    rates1=None if i == 0 else (2.0, 0.0),
                                    rates2=None if i == 0 else (0.0, 0.0))
                       for i in range(4)]
            write_journal(folder, samples, markers=[(5000, "start"), (22000, "complete")])
            result = verify_journal.verify(folder)
            self.assertTrue(result["ok"], result["findings"])
            labels = [interval["label"] for interval in result["intervals"]]
            self.assertEqual(labels, ["inside", "inside", "indeterminate"])
            epoch = result["epochs"]["1"]["P1"]
            self.assertEqual(epoch["rx_per_s"], 2.0)
            self.assertEqual(epoch["eligible_intervals"], 3)


if __name__ == "__main__":
    unittest.main()
