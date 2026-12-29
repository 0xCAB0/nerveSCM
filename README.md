# SCM Record 132 TV — offline NUM protocol observer

**Machine:** SCM Record 132 TV woodworking CNC with a NUM Power 1040W.
The existing operator PC (Windows XP SP3, Xilog Plus 1.09.002, PanelMac)
and all machine safety functions stay untouched.

**What this project is now:** an offline, replay-only Elixir/Phoenix
application that explains *synthetic, derived or previously recorded*
NUM UNI-TELWAY / UNI-TE data. It is **not** connected to any machine:
there is no serial port, UART, socket-to-device, discovery, transmit
path, PLC/NC write or device configuration anywhere in the codebase
(enforced by `ScmRecord.PrivacyTest` and `ScmRecord.ArchitectureTest`).

**Status:** Sprint 3A (capture-ingestion hardening) implemented on top of
the reviewed Sprint 2 prototype, plus the 2026-12-28 continuation that
incorporates the 27 December field findings (three-tier line settings,
host-counter diagnostic metadata with epoch handling). The protocol
structures are *candidates* transcribed from the printed manuals
(NUM 938880/2, en-938914/0); no timestamped byte capture from this machine
has validated them yet — host WMI activity counters are metadata, not
traffic. Sprint 3B (empirical analysis of an authorized recording) is
blocked until the observation plan is approved and a recording is
available. See `docs/decisions.md`, `docs/verification.md` and
`sprint3_readiness_review.md`.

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
├── sprint3_readiness_review.md # independent Sprint 3 readiness review
├── app/                        # Mix app :scm_record (engine + local viewer)
│   ├── lib/scm_record/         # pure replay/protocol/state engine + Observer
│   ├── lib/scm_record_web/     # replay-only Phoenix LiveView (loopback)
│   ├── test/                   # ExUnit suites; synthetic fixtures only
│   ├── mix.exs / mix.lock      # locked viewer dependencies
│   └── config/                 # dev/test only; no production config
├── docs/                       # tracked engineering logs ONLY (D1/D26):
│   └── decisions.md / verification.md
└── .private/                   # never commit: ALL private material (D26)
    ├── docs/                   # research corpus: evidence package, Schneider
    │                           # docs, SCM/Xilog setup, legacy driver (ref only)
    ├── context-2026-12-27/     # signed 27-Dec field bundle (SHA256-verified)
    ├── reports/                # generated private analyses
    ├── captures/               # reserved recorded-analysis source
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
mix regression           # alias: all three of the above, one command
mix phx.server           # local viewer on http://127.0.0.1:4100/observer
```

`mix regression` is the offline synthetic-regression command: no network,
device or browser is involved. `nix flake check` verifies the toolchain
only — it does not run the application suite.

The dev viewer binds loopback only; tests run with `server: false`. The
config secrets are explicit dev/test placeholders, not credentials. There
is no production deployment.

## Using the viewer

The fixture selector lists **synthetic/derived streams only** from
`test/fixtures` (configurable `:fixture_dir`). Recorded streams are
deliberately excluded from the selector. Playback is deterministic and
timer-free: cursor commands only (`reset/back/next/last/seek`), paginated
timeline rows, per-event raw hex and capture spans, BCC hypothesis
comparison (all-candidate vs qualifying statistics), parser diagnostics,
current observations and separately preserved last-known values.

## Real recordings (capture rules)

No real capture exists in this project yet. When one is authorized:

1. Raw captures and manifests live **only** in the git-ignored private
   capture directory (default `<repository root>/.private/captures`, located
   from the application's own position so it does not depend on the working
   directory; an explicit absolute `:capture_dir` overrides it) — never in
   `test/fixtures`, logs or CI artifacts.
2. A capture manifest (`ScmRecord.Capture.Manifest`, schema version 1)
   identifies the pseudonymous capture id, the untouched raw source
   (path + SHA-256 + size), acquisition tool/version, **three strictly
   separated line-setting tiers** — `configured` (registry/INI),
   `software_reported` (host-reported active, e.g. WMI; optional) and
   `measured` (electrical wire measurement only) — each with optional
   validated evidence (source/time/confidence), direction-channel
   mapping, timebase/resolution, loss indicators and separately
   timestamped operator observations with privacy-safe ids. Unknown
   fields stay unknown. Host counter/settings metadata is handled by
   `ScmRecord.Capture.FieldDiagnostics` (read-only, never payload); it fills
   the `measured` tier only from an independent `electrical_measurement`
   section whose evidence sources differ from the software-reported and
   configured ones (D29).
3. `ScmRecord.Capture.import/1` is the read-only import path: it verifies
   the raw source hash/size without modifying it, then loads the derived
   replay stream under the strict import contract (`ScmRecord.Replay`):
   schema version 1, file ≤ 4 MiB, ≤ 10 000 records, ≤ 512-byte payloads,
   unique record ids, no payload on gap markers, recorded streams require
   a capture session identity and measured/inferred direction/time bases.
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

| Phase | Result | Status |
| --- | --- | --- |
| 1 | Pure replay/decoder/state engine + fixtures | done, reviewed |
| 2 | Local replay-only LiveView observer | done, reviewed |
| 3A | Capture-ingestion hardening (R1–R6), private import, provenance, field-findings metadata | done + 2026-12-28 continuation, pending owner review |
| 3A.1 | Offline protocol identification from the XP documentary extraction (D29): hypotheses ranked, none selected; two ingestion fixes | done, pending owner review |
| 3B | Empirical analysis of one authorized recording | blocked: needs approved observation plan + recording |
| 4 | Pi packaging / production feasibility | later, separately approved; qualified commissioning required |

Hardware work requires a separately approved plan and a qualified CNC
engineer's validation. Do not add Circuits.UART, serial transmission,
connection logic, machine controls, PLC writes, program transfer or
production services. The eventual UI is not a safety controller.

## Reference links

- [Nixpkgs BEAM package-set documentation](https://nixos.org/manual/nixpkgs/unstable/)
- [Elixir 1.19 release notes](https://elixir.hexdocs.pm/1.19.2/changelog.html)
- [Nix flake lock](https://nix.dev/manual/nix/2.31/command-ref/new-cli/nix3-flake-lock.html)
- [Nix develop](https://nix.dev/manual/nix/2.32/command-ref/new-cli/nix3-develop.html)