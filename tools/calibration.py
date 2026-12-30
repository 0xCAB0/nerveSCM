#!/usr/bin/env python3
"""Linux field notes. Default: local keypresses only. Independent of the replay app."""

import argparse
import csv
import hashlib
import json
import os
import secrets
import select
import signal
import sys
import termios
import time
import tty
from contextlib import contextmanager
from datetime import datetime, timezone
from pathlib import Path

if __name__ == "__main__":
    sys.dont_write_bytecode = True

import host_counters as host


PRIVATE = Path(__file__).resolve().parents[1] / ".private"
RUNS = PRIVATE / "captures"
KEYS = {
    "b": "baseline", "1": "start", "x": "axis_x", "y": "axis_y", "z": "axis_z",
    "h": "hold", "a": "alarm", "w": "white_button", "c": "complete", "m": "mark",
}
HELP = ("b baseline | 1 start | x y z axes | h HOLD | a alarm | w white button\n"
        "c complete | m other marker | q save and quit  (single keys, no Enter)")
FIELDS = ("utc", "elapsed_ms", "kind", "marker", "reason", "sample", "instance",
          "epoch", "quality", "rx", "tx", "rx_per_s", "tx_per_s", *host.ERRORS.values(),
          "received_ms", "query_ms", "query_start_ms", "active", "rate_withheld", "error_gap")


def utc():
    return datetime.now(timezone.utc).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def sync(file):
    file.flush()
    os.fsync(file.fileno())


def counter_line(row):
    keys = ("serial_overruns", "buffer_overruns", "frame_errors", "parity_errors")
    errors = " ".join(f"{key}={row.get(key, '—')}" for key in keys)
    return (f"{row['instance']} {row['quality']} "
            f"RX/s {row.get('rx_per_s', '—')} TX/s {row.get('tx_per_s', '—')} "
            f"| cumulative errors: {errors}")


class Journal:
    """Write the primary event log immediately; derive a CSV and seal on exit."""

    def __init__(self, mode, expected=None):
        if PRIVATE.is_symlink() or RUNS.is_symlink():
            raise OSError("Refusing a redirected private directory")
        RUNS.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.started = time.monotonic_ns()
        self.escape = None
        self.expected = expected
        self._attempt = None
        self.folder = RUNS / ("calibration-" + time.strftime("%Y%m%dT%H%M%SZ", time.gmtime()) +
                              "-" + secrets.token_hex(4))
        self.folder.mkdir(mode=0o700)
        self.data = {
            "schema": "host-diagnostics.journal.v1",
            "classification": "field_metadata_only_not_serial_payload",
            "id": self.folder.name, "mode": mode, "closed": False,
            "started_utc": utc(), "clock": "Linux UTC and monotonic elapsed milliseconds",
            "clock_sync_verified": False, "markers": 0, "samples": 0, "files": {},
            "partial_sample": None,
        }
        if mode != "markers":
            self.data.update(source="XP host MSSerial_PerformanceInformation via OpenSSH",
                             interval_min_s=host.INTERVAL, duration_limit_s=host.LIMIT,
                             rate="approximate characters/s between Linux receipts",
                             instance_ids="P1... in sorted WMI instance name order; DOS ports unknown",
                             discontinuities=0)
        self.manifest()
        self.log = (self.folder / "events.jsonl").open("x", encoding="utf-8")
        os.fchmod(self.log.fileno(), 0o600)

    def manifest(self):
        tmp = self.folder / "manifest.tmp"
        with tmp.open("x", encoding="utf-8") as file:
            os.fchmod(file.fileno(), 0o600)
            json.dump(self.data, file, indent=2)
            sync(file)
        tmp.replace(self.folder / "manifest.json")

    def elapsed_ms(self):
        return (time.monotonic_ns() - self.started) // 1_000_000

    def event(self, kind, **values):
        row = dict(utc=utc(), elapsed_ms=self.elapsed_ms(), kind=kind, **values)
        self.log.write(json.dumps(row) + "\n")
        sync(self.log)
        return row

    def snapshot(self, raw, rows, received, duration, query_start=None):
        # S05 (V5): the sample is committed only after the raw reply and every
        # instance row are durable. An interruption leaves a marked partial
        # attempt, preserved for diagnosis — never a counted sample.
        number = self.data["samples"] + 1
        self._attempt = {"attempt": number, "raw_written": False,
                         "rows_written": 0, "expected_rows": len(rows)}
        with (self.folder / f"sample-{number:03d}.bin").open("xb") as file:
            os.fchmod(file.fileno(), 0o600)
            file.write(raw)
            sync(file)
        self._attempt["raw_written"] = True
        start = query_start if query_start is not None else received - duration
        for values in rows:
            row = self.event("host_counters", sample=number, received_ms=received,
                             query_ms=duration, query_start_ms=start, **values)
            self._attempt["rows_written"] += 1
            print(row["utc"], counter_line(row), flush=True)
        if rows[0]["quality"] == "counter_decrease":
            self.data["discontinuities"] += 1
        self.data["samples"] = number
        self.data["partial_sample"] = None
        self._attempt = None

    def key(self, key):
        # Arrow/function keys can contain the same characters as our shortcuts.
        if key == "\x1b":
            self.escape = "prefix"
            return False
        if self.escape:
            if self.escape == "prefix" and key in ("[", "O"):
                self.escape = "sequence"
            elif "@" <= key <= "~" or self.escape == "prefix":
                self.escape = None
            return False
        if key in KEYS:
            row = self.event("operator", marker=KEYS[key])
            self.data["markers"] += 1
            print(row["utc"], row["marker"], flush=True)
        elif key == "?":
            print(HELP, flush=True)
        return key == "q"

    def __enter__(self):
        return self

    def __exit__(self, exc, *_):
        self.log.close()
        if self._attempt is not None:
            self.data["partial_sample"] = self._attempt
        with (self.folder / "events.jsonl").open() as source, (
            self.folder / "timeline.csv"
        ).open("x", newline="") as output:
            os.fchmod(output.fileno(), 0o600)
            writer = csv.DictWriter(output, fieldnames=FIELDS, extrasaction="ignore")
            writer.writeheader()
            for line in source:
                writer.writerow(json.loads(line))
            sync(output)
        for path in self.folder.iterdir():
            if path.is_file() and path.name != "manifest.json":
                body = path.read_bytes()
                self.data["files"][path.name] = {
                    "bytes": len(body), "sha256": hashlib.sha256(body).hexdigest()
                }
        reason = "interrupted" if exc else self.data.get("reason", "operator_stop")
        self.data.update(closed=True, reason=reason, finished_utc=utc())
        self.manifest()
        print(f"Saved {self.data['markers']} markers, {self.data['samples']} snapshots: "
              f"{self.folder}", flush=True)


@contextmanager
def keyboard():
    fd = sys.stdin.fileno()
    saved = termios.tcgetattr(fd)
    try:
        tty.setcbreak(fd)
        yield fd
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, saved)


class Stop(Exception):
    """Local operator ended the entire session."""


def read_key(fd, journal, timeout=0):
    if select.select([fd], [], [], timeout)[0]:
        char = os.read(fd, 1)
        if not char or journal.key(char.decode("ascii", "ignore")):
            raise Stop


def sample(journal, fd):
    counters = host.Counters(expected=journal.expected)
    deadline = time.monotonic() + host.LIMIT
    while (left := deadline - time.monotonic()) > 0:
        started = journal.elapsed_ms()
        raw, status = host.query(journal.folder, lambda: read_key(fd, journal), min(left, host.TIMEOUT))
        received = journal.elapsed_ms()
        rows = counters.add(host.parse(raw, status), received)
        journal.snapshot(raw, rows, received, received - started, query_start=started)
        if journal.data["mode"] == "check":
            journal.data["reason"] = "check_ok"
            active_true = sum(1 for row in rows if row.get("active") is True)
            print(f"One valid host snapshot. Instances observed: {len(rows)} "
                  f"(Active=TRUE: {active_true}). Polling stopped.", flush=True)
            return
        # Delay starts after the last reply. Never queue a catch-up request.
        due = min(deadline, time.monotonic() + host.INTERVAL)
        while (wait := due - time.monotonic()) > 0:
            read_key(fd, journal, wait)
    journal.event("polling_stopped", reason="time_limit")
    journal.data["polling_stop"] = "time_limit"


def record(journal):
    mode = journal.data["mode"]
    failed = False
    print(HELP, flush=True)
    try:
        if mode != "markers":
            print("Requesting XP host counters only. Enter credentials only at the SSH prompt.",
                  flush=True)
            try:
                with host.session(journal.folder), keyboard() as fd:
                    sample(journal, fd)
            except host.Failure as error:
                failed = True
                journal.event("polling_stopped", reason=str(error))
                journal.data["polling_stop"] = str(error)
                print("XP counters stopped:", error, "— no retries.", file=sys.stderr)
            if mode == "check":
                if failed:
                    journal.data["reason"] = "check_failed"
                return int(failed)
        with keyboard() as fd:
            print("LOCAL MARKERS ONLY — no XP connection.", flush=True)
            while True:
                read_key(fd, journal, 1)
    except Stop:
        return int(failed or mode == "check")


def interrupt(*_):
    raise KeyboardInterrupt


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--check", action="store_true", help="one XP WMI check, then exit")
    modes.add_argument("--counters", action="store_true",
                       help="XP WMI counters for up to 15 minutes plus local markers")
    parser.add_argument("--reviewed", action="store_true",
                        help="confirm owner approval and technician review for this action")
    parser.add_argument("--expect-count", type=int,
                        help="approved plan: expected WMI instance count")
    parser.add_argument("--expect-instance", action="append",
                        help="approved plan: expected InstanceName (repeatable)")
    args = parser.parse_args()
    mode = "check" if args.check else "counters" if args.counters else "markers"
    if mode != "markers" and not args.reviewed:
        parser.error("XP diagnostics require an approved, technician-reviewed plan (--reviewed).")
    if args.expect_count is not None and args.expect_instance:
        parser.error("use --expect-count or --expect-instance, not both")
    expected = None
    if args.expect_count is not None:
        expected = {"count": args.expect_count}
    elif args.expect_instance:
        expected = {"names": args.expect_instance}
    if expected is not None and mode == "markers":
        parser.error("instance expectations apply to host diagnostics only")
    if not sys.stdin.isatty():
        parser.error("Use an interactive Linux terminal.")
    os.umask(0o077)
    signal.signal(signal.SIGTERM, interrupt)
    signal.signal(signal.SIGHUP, interrupt)
    with Journal(mode, expected=expected) as journal:
        print("Private session:", journal.folder, flush=True)
        return record(journal)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(130)
    except OSError as error:
        sys.exit(f"Recorder stopped: {error}")
