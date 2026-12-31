# scm-recorder — standalone receive-only serial recorder

**Status:** implemented and tested offline (D36). **Bench only.** Machine
connection requires the approved G04 observation plan (owner approval +
experienced CNC technician review); nothing in this project grants it.
See `../ROADMAP.md` and the draft plan in
`../.private/reports/g04-observation-plan-draft-2026-12-31.md`.

This is a standalone Mix project, deliberately **outside `app/`**: the
replay application keeps its reviewed dependency set and its no-transport
architecture (`ArchitectureTest`, `PrivacyTest`). The recorder's only
dependency is `circuits_uart` (locked in `mix.lock`).

## Hard properties

| Requirement | How it is met |
|---|---|
| Device identification | `DeviceSelector` matches the **FTDI serial number** (plus manufacturer/VID/PID when given); zero or multiple matches fail closed. Never `ttyUSB*` name alone. |
| Reception only | The `Transport` behaviour has **no write callback**; `NoTransmitTest` scans every lib source for transmit-capable calls. The test transmitter is a separate script (`bench/transmitter.exs`). |
| Data integrity | Received chunks are appended verbatim to `raw.bin`; the export's evidence spans must equal the raw bytes at their offsets (checked by the existing admission pipeline). |
| Timing | `time_us` = monotonic microseconds elapsed from session start — **application receive time** (when the recorder read the OS/UART buffer), not wire time; USB/buffering/read-timeout latency is unquantified. UTC is kept separately in `receive-log.jsonl` and the manifest. |
| Provenance | `acquisition.json`: adapter identity, port configuration, bounds, tool/Elixir/OTP versions, digests. Manifest line settings: the port config is `configured` only; `measured` stays empty — this tool measures nothing electrically. |
| Error handling | Read error/disconnect → **zero-byte loss** (discontinuity of unknown quantity; no byte count invented) + gap record with `context.loss_ref`, then stop. Crash → partial preserved, `closed: false`. Abrupt kill → raw + log without manifest (unfinished). |
| Storage | Bounds: duration (default 300 s), raw bytes (default 512 KiB), records (≤ 10 000), export budget (< 4 MiB importer bound). SHA-256 of raw and export verified by re-reading after write. Fresh output directory only — never overwritten. **Every open/write/sync/close is checked (D37)**: a storage failure preserves durable evidence, marks the capture `closed: false` and returns an error — never a successful-finalize report. |
| Compatibility | Export + manifest + `nerveSCM.evidence-map.v1` accepted by `ScmRecord.Capture.import/1`; recorded replay consumes `Capture.Qualification.qualify/1`. |

**Provenance is bench-only by default (D37).** Hardware recordings are
labelled `bench-recording` ("DB9 disconnected from CNC … not machine
evidence"). Field provenance requires the explicit approved-plan workflow
`--field --plan-ref <approved G04 plan reference>`; the reference is
recorded in `acquisition.json`. The flag records a claim for review — it
does **not** grant machine access; the approved observation plan remains
the gate.

**Single channel ⇒ direction `unknown`.** One USB UART is not a
bidirectional protocol analyzer; no request/reply correlation is claimed.
Software receive-only is also not electrical passivity: opening a UART may
assert DTR/RTS, so the G04 wiring review must ensure the adapter cannot
load or drive the existing PC–NUM link.

## Output layout (private — never commit)

```
<out>/
├── raw.bin                 # exact received bytes, in order
├── receive-log.jsonl       # per-event UTC + monotonic time, offsets, sizes
├── export.json             # schema-1 replay stream (derived view)
├── capture.manifest.json   # schema-1 manifest + evidence map
└── acquisition.json        # full provenance
```

`origin: "recorded"` in the export describes the acquisition path, not
machine provenance: synthetic bench sessions carry an explicit synthetic
`scope`/`source` label and must never be presented as machine evidence.

## Commands (from `recorder/`, inside `nix develop`)

```bash
mix deps.get                     # respects mix.lock; never update silently
mix test                         # 34 synthetic tests, no device involved
mix compile --warnings-as-errors

# Hardware-free demo (synthetic transport, includes a simulated disconnect):
mix record --synthetic --out /tmp/opencode/recorder-demo --duration 2

# Real adapter, BENCH ONLY (DB9 disconnected from the CNC; bench provenance):
mix record --out /tmp/opencode/bench-rec --serial BG00Y1S3 --duration 10

# Field provenance: only with an approved G04 plan (records the claim):
mix record --out DIR --field --plan-ref <approved-plan-ref>

# Separate test transmitter (BENCH ONLY, never toward the machine):
mix run bench/transmitter.exs -- --serial BG00Y1S3

# Single-adapter loopback check (DB9 TX->RX jumper, NOT the CNC):
mix run bench/loopback.exs -- --out /tmp/opencode/loopback-check
```

Options: `--speed` (default 115200), `--parity odd|even|none` (default odd),
`--data-bits`, `--stop-bits`, `--capture-id`, `--duration` seconds,
`--max-bytes`, `--read-timeout` ms, `--scope`. The 115200 8O1 default is
the **host-reported** profile from the XP measurements (D23), not a wire
measurement; the G04 plan requires electrical bit-time measurement before
any machine recording.

## Nerves compatibility

The modules are plain Elixir over `circuits_uart` (present in the Nerves
Livebook firmware) and OTP `:json`; they compile and run inside the
Livebook IEx shell. **`bench/loopback.livmd`** is a self-contained Livebook
notebook (recorder sources embedded; regenerate with
`elixir bench/make_loopback_notebook.exs`): import it into the Pi's
Livebook UI and run the cells for the full hardware loopback check —
identity by serial, separate transmitter, 548-byte payload, exact byte
comparison, SHA-256, zero discontinuities. Attempt 1 (2026-12-31, remote
SSH) found the **loopback plug not fitted** (floating-RX noise); fit and
verify the TX→RX plug (pins 2–3) before re-running. See
`../docs/verification.md` (D36/D37 entries).

## Tests

All tests use the scripted `Transport.Synthetic` and a deterministic fake
clock — no device, no network, no machine. `NoTransmitTest` guards the
receive-only property; `SessionTest` covers byte-exactness, chunk
splitting, discontinuities, crashes, bounds, fail-closed selection and
byte-identical determinism. Admission compatibility is additionally
verified against the real `app/` pipeline (synthetic captures under
`.private/captures/`, report under `.private/reports/`).