#!/usr/bin/env python3
"""Read-only offline verifier for host-diagnostics journals (S05/V5, S06/V6-V7).

Certifies structural completeness and internal consistency of one journal
directory: schema, required file set, exact sizes and hashes, row cardinality,
raw-to-row equality, instance continuity, timing, rate recomputation, CSV
agreement and termination status. A clean marker-only run is valid as markers.

It never writes, moves or repairs anything and never contacts a host. Host
counters remain diagnostic metadata — never serial payload, message role or
calibrated machine state. A passing verification is not a calibration claim.

Usage:  python3 tools/verify_journal.py <journal-dir> [--json]
Exit:   0 qualified complete journal, 1 findings (see report).
"""

import argparse
import csv
import hashlib
import json
import sys
from pathlib import Path

import calibration as cal
import host_counters as host

SCHEMA = "host-diagnostics.journal.v1"
CLASSIFICATION = "field_metadata_only_not_serial_payload"
REASONS = {"operator_stop", "interrupted", "check_ok", "check_failed"}
RATE_QUALITIES = {"approximate_host_rate"}
NO_RATE_QUALITIES = {"baseline", "counter_decrease", "clock_discontinuity"}


def verify(folder):
    folder = Path(folder)
    findings = []
    intervals = []
    epochs = {}

    def fail(message):
        findings.append(message)

    manifest_path = folder / "manifest.json"
    if not manifest_path.is_file():
        return {"ok": False, "findings": ["missing manifest.json"], "intervals": [], "epochs": {}}
    try:
        manifest = json.loads(manifest_path.read_text())
    except (OSError, ValueError) as error:
        return {"ok": False, "findings": [f"unreadable manifest: {error}"],
                "intervals": [], "epochs": {}}

    if manifest.get("schema") != SCHEMA:
        fail(f"unsupported schema: {manifest.get('schema')!r}")
    if manifest.get("classification") != CLASSIFICATION:
        fail(f"not a host-diagnostics journal: {manifest.get('classification')!r}")
    mode = manifest.get("mode")
    samples = manifest.get("samples", 0)
    markers = manifest.get("markers", 0)
    partial = manifest.get("partial_sample")

    # --- termination status -------------------------------------------------
    if not manifest.get("closed"):
        fail("journal is not closed (unfinished run)")
    reason = manifest.get("reason")
    if reason not in REASONS:
        fail(f"unknown termination reason: {reason!r}")
    if reason == "interrupted":
        fail("run was interrupted; completeness is not certified")
    if partial:
        fail(f"partial sample attempt {partial.get('attempt')}: "
             f"raw_written={partial.get('raw_written')} "
             f"rows_written={partial.get('rows_written')}/{partial.get('expected_rows')}")
    polling_stop = manifest.get("polling_stop")
    if polling_stop and reason == "operator_stop":
        fail(f"polling ended by failure (polling_stop={polling_stop}); "
             "operator_stop describes the journal exit only, not the polling outcome")

    # --- events -------------------------------------------------------------
    events_path = folder / "events.jsonl"
    events = []
    if not events_path.is_file():
        fail("missing events.jsonl")
    else:
        for number, line in enumerate(events_path.read_text().splitlines(), 1):
            try:
                events.append(json.loads(line))
            except ValueError:
                fail(f"events.jsonl line {number} is not valid JSON (truncated?)")

    operator_rows = [e for e in events if e.get("kind") == "operator"]
    host_rows = [e for e in events if e.get("kind") == "host_counters"]
    if len(operator_rows) != markers:
        fail(f"marker count mismatch: manifest {markers}, events {len(operator_rows)}")

    elapsed = [e.get("elapsed_ms") for e in events]
    if any(a is not None and b is not None and b < a for a, b in zip(elapsed, elapsed[1:])):
        fail("elapsed_ms is not non-decreasing in file order")

    by_sample = {}
    for row in host_rows:
        by_sample.setdefault(row.get("sample"), []).append(row)
    if mode == "markers":
        if samples != 0 or host_rows:
            fail("marker-only journal must have zero samples")
    else:
        if set(by_sample) != set(range(1, samples + 1)):
            fail(f"sample numbering mismatch: manifest {samples}, events {sorted(by_sample)}")

    # --- files: required set, exact sizes and hashes ------------------------
    present = {p.name for p in folder.iterdir() if p.is_file()}
    required = {"manifest.json", "events.jsonl", "timeline.csv"}
    required |= {f"sample-{n:03d}.bin" for n in range(1, samples + 1)}
    if partial and partial.get("raw_written"):
        required.add(f"sample-{partial.get('attempt'):03d}.bin")
    for name in sorted(required - present):
        fail(f"missing required file: {name}")
    listed = manifest.get("files", {})
    for name in sorted(present - {"manifest.json"} - set(listed)):
        fail(f"file present but not listed in manifest: {name}")
    for name, info in listed.items():
        path = folder / name
        if not path.is_file():
            fail(f"listed file missing: {name}")
            continue
        body = path.read_bytes()
        if len(body) != info.get("bytes"):
            fail(f"size mismatch for {name}: manifest {info.get('bytes')}, actual {len(body)}")
        if hashlib.sha256(body).hexdigest() != info.get("sha256"):
            fail(f"sha256 mismatch for {name}")

    # --- raw-to-row equality and instance continuity ------------------------
    instance_sets = []
    sample_received = {}
    for number in sorted(by_sample):
        rows = sorted(by_sample[number], key=lambda r: r.get("instance", ""))
        raw_path = folder / f"sample-{number:03d}.bin"
        if not raw_path.is_file():
            continue
        try:
            parsed = host.parse(raw_path.read_bytes(), 0)
        except host.Failure as error:
            fail(f"sample {number} raw reply does not parse: {error}")
            continue
        names = sorted(parsed)
        instance_sets.append(tuple(names))
        if len(rows) != len(names):
            fail(f"sample {number} row cardinality: {len(rows)} rows, {len(names)} instances")
        received = [r.get("received_ms") for r in rows]
        sample_received[number] = received[0] if received else None
        for row, name in zip(rows, names):
            expected = parsed[name]
            label = f"P{names.index(name) + 1}"
            if row.get("instance") != label:
                fail(f"sample {number} instance label {row.get('instance')} != {label}")
            for key in ("rx", "tx", "active"):
                if row.get(key) != expected.get(key):
                    fail(f"sample {number} {label} {key} disagrees with raw reply")
            for key in host.ERRORS.values():
                if key in expected:
                    if row.get(key) != expected[key]:
                        fail(f"sample {number} {label} {key} disagrees with raw reply")
                elif key in row:
                    fail(f"sample {number} {label} {key} present in row but absent in raw")
            if row.get("query_start_ms") != row.get("received_ms") - row.get("query_ms"):
                fail(f"sample {number} {label} query bounds inconsistent")
    if len(set(instance_sets)) > 1:
        fail("instance set changed across samples")

    received_sequence = [sample_received[n] for n in sorted(sample_received)]
    if any(a is not None and b is not None and b < a
           for a, b in zip(received_sequence, received_sequence[1:])):
        fail("sample receipt times are not non-decreasing")

    # --- rate recomputation, intervals and epoch totals ---------------------
    ordered = sorted(by_sample)
    previous_rows = {}
    prev_first = None
    epoch_totals = {}
    for number in ordered:
        rows = {r.get("instance"): r for r in by_sample[number]}
        cur_first = by_sample[number][0]
        if prev_first is not None:
            intervals.append(_interval_label(prev_first, cur_first, operator_rows))
        for label, row in rows.items():
            quality = row.get("quality")
            epoch = str(row.get("epoch"))
            prev = previous_rows.get(label)
            has_rate = "rx_per_s" in row or "tx_per_s" in row
            if quality in NO_RATE_QUALITIES:
                if has_rate:
                    fail(f"sample {number} {label}: {quality} must carry no rate")
            elif quality in RATE_QUALITIES and prev is not None:
                eligible = (row.get("active") is True and prev.get("active") is True
                            and row.get("epoch") == prev.get("epoch")
                            and row.get("received_ms") > prev.get("received_ms"))
                if eligible:
                    span = row["received_ms"] - prev["received_ms"]
                    for key in ("rx", "tx"):
                        want = round((row[key] - prev[key]) * 1000 / span, 3)
                        if row.get(key + "_per_s") != want:
                            fail(f"sample {number} {label} {key}_per_s != recomputed {want}")
                    totals = epoch_totals.setdefault(epoch, {}).setdefault(
                        label, {"rx_delta": 0, "tx_delta": 0, "ms": 0, "eligible_intervals": 0})
                    totals["rx_delta"] += row["rx"] - prev["rx"]
                    totals["tx_delta"] += row["tx"] - prev["tx"]
                    totals["ms"] += span
                    totals["eligible_intervals"] += 1
                else:
                    if has_rate:
                        fail(f"sample {number} {label}: rate present without Active=TRUE on both endpoints")
                    elif row.get("rate_withheld") != "active_not_true":
                        fail(f"sample {number} {label}: withheld rate not marked")
            elif quality in RATE_QUALITIES and prev is None:
                if has_rate:
                    fail(f"sample {number} {label}: rate without a previous sample")
        previous_rows = rows
        prev_first = cur_first

    for epoch, ports in epoch_totals.items():
        for label, totals in ports.items():
            if totals["ms"] > 0:
                totals["rx_per_s"] = round(totals["rx_delta"] * 1000 / totals["ms"], 3)
                totals["tx_per_s"] = round(totals["tx_delta"] * 1000 / totals["ms"], 3)
    epochs = epoch_totals

    # --- CSV agreement ------------------------------------------------------
    csv_path = folder / "timeline.csv"
    if csv_path.is_file():
        with csv_path.open(newline="") as handle:
            csv_rows = list(csv.DictReader(handle))
        if len(csv_rows) != len(events):
            fail(f"timeline.csv row count {len(csv_rows)} != events {len(events)}")
        for csv_row, event in zip(csv_rows, events):
            for field in cal.FIELDS:
                value = event.get(field)
                want = "" if value is None else str(value)
                if csv_row.get(field, "") != want:
                    fail(f"timeline.csv disagrees with events.jsonl on {field}")
                    break
    else:
        fail("missing timeline.csv")

    return {"ok": not findings, "findings": findings, "intervals": intervals, "epochs": epochs}


def _interval_label(prev, row, operator_rows):
    # Conservative uncertainty window: first query start through second receipt.
    start = prev.get("query_start_ms", prev.get("received_ms"))
    stop = row.get("received_ms")
    markers = {m.get("marker"): m.get("elapsed_ms") for m in operator_rows}
    for elapsed in markers.values():
        if elapsed is not None and start < elapsed < stop:
            return {"label": "indeterminate", "from_ms": start, "to_ms": stop}
    begin, complete = markers.get("start"), markers.get("complete")
    if complete is not None and start >= complete:
        label = "after"
    elif begin is not None and stop <= begin:
        label = "before"
    elif begin is not None and complete is not None and start >= begin and stop <= complete:
        label = "inside"
    else:
        label = "crossing"
    return {"label": label, "from_ms": start, "to_ms": stop}


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("folder", help="one journal directory under the private capture root")
    parser.add_argument("--json", action="store_true", help="machine-readable report")
    args = parser.parse_args()
    result = verify(args.folder)
    if args.json:
        print(json.dumps(result, indent=2))
    else:
        for finding in result["findings"]:
            print("FINDING:", finding)
        print("QUALIFIED: complete and internally consistent" if result["ok"]
              else "NOT QUALIFIED: see findings above")
        print("Host counters are diagnostic metadata only; this is not a calibration claim.")
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    sys.dont_write_bytecode = True
    sys.exit(main())