# SCM Record 132 TV — offline NUM protocol observer

**Machine:** SCM Record 132 TV woodworking CNC with a NUM Power 1040W.
The existing operator PC (Windows XP SP3, Xilog Plus 1.09.002, PanelMac)
and all machine safety functions stay untouched.

**What this project is now:** an offline, replay-only Elixir/Phoenix
application that explains *synthetic, derived or previously recorded*
NUM UNI-TELWAY / UNI-TE data. It is **not** connected to any machine:
there is no serial port, UART, socket-to-device, discovery, transmit
path, PLC/NC write or device configuration in the application
(enforced by `ScmRecord.PrivacyTest` and `ScmRecord.ArchitectureTest`).
The separate [field notebook](#calibration-field-notes) runs on Linux.
It defaults to local keypresses; its optional XP host counters stay outside
the application and replay pipeline.

**Status:** Sprints 1 and 2 reviewed; Sprint 3A, 3A.1, the calibration
notebook (D30), the independent review's tasks S01–S04 (D31: evidence
admission, recorded pairing, measurement and storage boundaries) and the
follow-up review's residual findings V8–V11 (D32: global loss scope, a
qualification path, non-message pairing rules, containment before reads)
and the owner-authorized notebook repairs S05–S06 (D33: verifiable journal
completion and host-counter qualification) are implemented and awaiting
owner review. No timestamped serial byte
recording from this machine has validated the protocol candidates. Sprint 3B
remains blocked. See the [implementation roadmap](ROADMAP.md) for the review
checklist, supporting evidence and remaining prerequisites.

> Historical note: this README originally described an empty Sprint 1
> starter (generate the lock, `mix new app`, zero dependencies, import the
> research into `.private/research`). Those steps are **superseded**: the
> lock is committed, the app exists with the reviewed local-viewer
> dependencies, and the private evidence was kept under `docs/`
> (decision D1) — since D26 (2026-12-28) it is consolidated under
> `.private/` only. The original instructions remain in Git history.

## Repository layout (actual)

```text
├── flake.nix / flake.lock      # pinned BEAM toolchain (never update silently)
├── README.md / AGENTS.md
├── ROADMAP.md                  # sprint status, review checklist and next steps
├── sprint3_readiness_review.md # independent Sprint 3 readiness review
├── app/                        # Mix app :scm_record (engine + local viewer)
│   ├── lib/scm_record/         # pure replay/protocol/state engine + Observer
│   ├── lib/scm_record_web/     # replay-only Phoenix LiveView (loopback)
│   ├── test/                   # ExUnit suites; synthetic fixtures only
│   ├── mix.exs / mix.lock      # locked viewer dependencies
│   └── config/                 # dev/test only; no production config
├── recorder/                   # standalone receive-only recorder (D36, bench-only)
├── tools/                      # standalone calibration notes and XP host metadata
├── docs/                       # tracked engineering logs ONLY (D1/D26):
│   └── decisions.md / verification.md
└── .private/                   # never commit: ALL private material (D26)
    ├── docs/                   # research corpus: evidence package, Schneider
    │                           # docs, SCM/Xilog setup, legacy driver (ref only)
    ├── context-2026-12-27/     # signed 27-Dec field bundle (SHA256-verified)
    ├── reports/                # generated private analyses
    ├── captures/               # private field journals and recording sources
    └── …                       # raw pastes, bundle archive
```

## Development environment

NixOS host, `x86_64-linux` (aarch64 shell supported by the flake but not
verified on this host). The flake pins Erlang/OTP 28 + Elixir 1.19 from one
BEAM package family; `flake.lock` is committed and must not be updated
silently.

```bash
nix develop          # or: direnv allow (the .envrc uses the flake)
elixir --version     # record actual versions before claiming verification
```

**Hex bootstrap (recorded dependency):** the Nix-bundled Hex 2.7.0 is
incompatible with Elixir 1.19.7. The locked dependencies were fetched with
**Hex 2.8.0**, installed user-level outside the repository:

```bash
mix local.hex 2.8.0 --force   # one-time bootstrap, outside the repo
cd app && mix deps.get        # respects app/mix.lock; never update silently
```

### Commands (from `app/`, inside the shell)

```bash
mix format --check-formatted
mix compile --warnings-as-errors
mix test                 # full deterministic offline suite
mix regression           # alias: all three of the above, one command (247 tests)
mix phx.server           # local viewer on http://127.0.0.1:4100/observer
python3 -B ../tools/test_calibration.py -b   # standalone notebook suite (33 tests)
node ../tools/s01_browser_check.mjs "$PWD"   # real-browser viewer check (44 checks;
                                           # host chromium + node; starts/stops the viewer)
python3 ../tools/verify_journal.py <dir>     # read-only verifier for one host journal
```

`mix regression` is the offline synthetic-regression command: no network,
device or browser is involved. `nix flake check` verifies the toolchain
only — it does not run the application suite.

The dev viewer binds loopback only; tests run with `server: false`. The
config secrets are explicit dev/test placeholders, not credentials. There
is no production deployment.

## Calibration field notes

Use a separate observer at the Linux terminal. From `app/` in the development
shell, run `python3 ../tools/calibration.py`. This starts **local markers only**
without SSH. Use lowercase single keys without Enter:

| Key | Observation |
|---|---|
| `b`, `1` | Baseline, calibration started |
| `x`, `y`, `z` | Axis observed |
| `h`, `a`, `w` | HOLD, alarm, white button |
| `m`, `c` | Other marker, calibration complete |
| `?`, `q` | Show help, save and quit |

`c` records an observation; `q` ends the journal. Nothing here operates the
machine. Each marker is timestamped in Linux UTC and monotonic elapsed time
and flushed to `events.jsonl` in a fresh `.private/captures/calibration-…/`
directory. A normal stop or Ctrl-C also writes `timeline.csv` and finalizes
`manifest.json` with counts and SHA-256 hashes. `closed: false` indicates
an unfinished journal. Keep these records private and out of replay.

**Optional host diagnostics (D30):** A 29 Dec preflight and a short
operator-marked run returned valid XP host counters. The full 15-minute
limit and host load remain unverified on XP. Use local markers unless an
authorized preflight has succeeded. A working `cmd.exe` and exit code 0
alone are insufficient. Do not change privileges or install software for a
calibration run.

Only with owner approval and technician review of the specific action:

* `python3 ../tools/calibration.py --check --reviewed` requests **one** idle
  host snapshot and exits. Check for “One valid host snapshot”.
* `python3 ../tools/calibration.py --counters --reviewed` manually starts
  host sampling plus markers. One foreground OpenSSH connection uses the
  existing `xp` alias and known host keys. Enter credentials only at the
  OpenSSH prompt. Each fixed Windows WMI query gets a separate command
  channel on that connection. There is no interactive administrator shell,
  keypress forwarding or SSH login hook.
* Queries run sequentially, at least 5 seconds after the preceding reply,
  for at most 15 minutes. A denial, timeout, invalid response, instance
  change or disconnect stops polling without retry. Local markers remain
  available until `q`. Stop the observer immediately if requested or if PC
  responsiveness changes. Never rely on this tool for safety decisions.

`P1`, `P2`, … identify WMI instances in sorted name order within a run;
they imply no COM numbering. RX/TX are cumulative host character counts.
Rates use Linux receipt intervals and include query latency uncertainty.
A counter decrease starts a fresh epoch with no rate across the break.
Error counts are cumulative. A nonzero baseline cannot date an error.
A dash on screen or blank error field in CSV means unobserved.
Raw successful WMI replies are preserved privately as `sample-NNN.bin`.
No serial messages are collected. These
journals have their own metadata schema; do not use them as replay manifests.

Since D33 a snapshot is counted only after its raw reply and every instance
row are durable; an interruption leaves a marked `partial_sample`, preserved
for diagnosis. `Active` is validated (TRUE/FALSE); rates require `Active=TRUE`
on both endpoint samples and are withheld across any change. The
expected-instance policy is run-relative by default; an approved plan may
tighten it with `--expect-count N` or `--expect-instance NAME`. An error
counter that disappears is marked (`error_gap`), never dated or caused.
Verify one journal read-only with `python3 ../tools/verify_journal.py <dir>`:
it checks schema, files, hashes, cardinality, raw-to-row equality, continuity,
timing, rates, CSV and termination, and reports epoch-total rates and
indeterminate intervals. A passing verification is structural, not a
calibration claim; pre-D33 journals are not certified by it. The exclusive
lock is per capture parent (not cross-laptop), and the 15-minute budget is
not a tested maximum Windows workload.

Run the standalone synthetic tests with `python3 -B ../tools/test_calibration.py -b`.
They require no SSH connection or field bundle.

## Using the viewer

The fixture selector lists **synthetic/derived streams only** from
`test/fixtures` (configurable `:fixture_dir`). Recorded streams are
deliberately excluded from the selector. Playback is deterministic and
timer-free: cursor commands only (`reset/back/next/last/seek`), paginated
timeline rows, per-event raw hex and capture spans, BCC hypothesis
comparison (all-candidate vs qualifying statistics), parser diagnostics,
current observations and separately preserved last-known values.

## Receive-only recorder (bench only, D36)

`recorder/` is a standalone Mix project (outside `app/`, whose no-transport
architecture and dependency set are unchanged). It records one bounded,
receive-only serial session — device selected by FTDI serial number, exact
raw bytes, monotonic µs timestamps with UTC kept separately, explicit
zero-byte loss markers for discontinuities, SHA-256 verification — and
exports a manifest + evidence map accepted by the capture import pipeline.
**Machine connection still requires the approved G04 observation plan**;
until then the DB9 stays disconnected from the CNC. See
[recorder/README.md](recorder/README.md) for commands, bench scripts and
limits.

## Real recordings (capture rules)

No serial byte recording exists in this project yet. When one is authorized:

1. Raw captures and manifests live **only** in the git-ignored private
   capture directory (default `<repository root>/.private/captures`, located
   from the application's own position so it does not depend on the working
   directory; an explicit absolute `:capture_dir` overrides it) — never in
   `test/fixtures`, logs or CI artifacts.
2. A capture manifest (`ScmRecord.Capture.Manifest`, schema version 1)
   identifies the pseudonymous capture id, the untouched raw source
   (path + SHA-256 + size), acquisition tool/version, and — since D31 — a
   versioned **evidence map** (`nerveSCM.evidence-map.v1`,
   `ScmRecord.Capture.Evidence`) binding the raw and derived digests and
   mapping every record onto raw spans, channels, times and declared losses,
   so every observed byte is accounted for exactly once. Import refuses
   empty, unrelated, altered, duplicated, reordered, unaccounted or
   gap-spanning exports, rechecks the raw source at the end, and accepts
   only paths inside the approved capture root (no symlink redirection;
   raw sources are size-bounded). Since D32 a gap marker may not claim a
   direction — the v1 loss schema has no channel contract, so an unproven
   loss scope is global — and uncertain bytes are counted as the union of
   their ranges. Import returns the full **diagnostic** stream;
   `ScmRecord.Capture.Qualification.qualify/1` is the separate path that
   turns excluded (uncertain) records into gap markers before any recorded
   replay, so they never become current or serve as pairing evidence.
   Recorded request/reply pairing is resolved at capture level
   (`ScmRecord.Replay.Pairing`): a `request_ref` label alone never
   establishes correlation, gaps and empty payloads are never endpoints,
   and a resolved pair is a structural candidate, not a validated field.
   Measured settings pass one shared provenance policy
   (`ScmRecord.Capture.Provenance`). The manifest
   also carries **three strictly separated line-setting tiers** —
   `configured` (registry/INI),
   `software_reported` (host-reported active, e.g. WMI; optional) and
   `measured` (electrical wire measurement only) — each with optional
   validated evidence (source/time/confidence), direction-channel
   mapping, timebase/resolution, loss indicators and separately
   timestamped operator observations with privacy-safe ids. Unknown
   fields stay unknown. Host counter/settings metadata is handled by
   `ScmRecord.Capture.FieldDiagnostics` (read-only, never payload); it fills
   the `measured` tier only from an independent `electrical_measurement`
   section whose evidence sources differ from the software-reported and
   configured ones (D29); since D31 an unusable measurement leaves the tier
   empty and is reported as `measured_downgrade` rather than rejecting the
   legacy document.
3. `ScmRecord.Capture.import/1` is the read-only import path: the approved
   root is resolved and containment enforced **before any file is read**
   (D32); every file must be regular and size-bounded; the export is read
   once and the same bytes are parsed (`ScmRecord.Replay.parse_stream/1`)
   and hashed, so the digest binds exactly what was parsed. It verifies
   the raw source hash/size without modifying it, then loads the derived
   replay stream under the strict import contract (`ScmRecord.Replay`):
   schema version 1, file ≤ 4 MiB, ≤ 10 000 records, ≤ 512-byte payloads,
   unique record ids, no payload on gap markers, recorded streams require
   a capture session identity and measured/inferred direction/time bases.
   `Capture.list/1` reports candidates inside the approved root only —
   never certified captures; admission happens exclusively at import.
4. Derived exports must declare their transformation and source. Use
   hashes and pseudonymous ids; never copy private machining designs,
   owner names or raw configurations into Git. Review staged files.

## Open questions (do not resolve by assumption)

- Three line-setting tiers coexist (27 Dec field visit): Xilog3.ini
  `com1:9600,o,8,1` / prior 9600 8N1 default; DUNTLW configured 19200 with
  AutoSpeed enabled; WMI-reported **active COM1 115200 8O1, busy** (leading
  observational profile, host software only). No electrical wire
  measurement exists; the divergence/self-adaptation sequence is unlogged.
  COM2 (1200 7N1) was idle in all samples.
- The PC-to-CNC crossover drawing has not been independently confirmed
  against the installed cable.
- Both printed BCC formulations (mod 250 / mod 256) remain parallel
  candidates; neither is selected (D4). The eligibility gate is candidate
  eligibility, never machine trust.
- Addresses, framing mode, word order, correlation, firmware/options, PLC
  semantics and field scaling are installation-specific and unverified.
- Photographic verification (D12): six key 27-Dec photos visually verified
  on 2026-12-28 (sheet 28 input labels, registry, WMI, counters, Portmon);
  the original atlas and remaining photos are still outstanding.
- Air-input label: candidate correction %I505.0 → %I1505.0 (30SP1, sheet 28,
  cross-ref 95.2); sheet 95 high-resolution re-check required before any
  input-dictionary change. PLC bit/polarity unverified.

## Roadmap

See [ROADMAP.md](ROADMAP.md) for completed sprints, the current review,
Sprint 3B evidence requirements and deferred Pi feasibility work.

Hardware work requires a separately approved plan and a qualified CNC
engineer's validation. Do not add Circuits.UART, serial transmission,
connection logic, machine controls, PLC writes, program transfer or
production services. The eventual UI is not a safety controller.

## Reference links

- [Nixpkgs BEAM package-set documentation](https://nixos.org/manual/nixpkgs/unstable/)
- [Elixir 1.19 release notes](https://elixir.hexdocs.pm/1.19.2/changelog.html)
- [Nix flake lock](https://nix.dev/manual/nix/2.31/command-ref/new-cli/nix3-flake-lock.html)
- [Nix develop](https://nix.dev/manual/nix/2.32/command-ref/new-cli/nix3-develop.html)
