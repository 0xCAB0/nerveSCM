# Verification — SCM Record 132 TV

Evidence log for the [implementation roadmap](../ROADMAP.md). Application
regressions run offline. The separate XP host inspections and field notebook
checks below identify their scope explicitly. No test opened a serial port,
executed a legacy binary or sent a CNC request.

> **Reading note:** the Sprint 1 section describes the project as it was
> then (74 tests, zero dependencies, empty supervision tree). Those counts
> and statements are historical; the Sprint 2 and Sprint 3A sections below
> supersede them (97 and 151 tests respectively, reviewed viewer stack,
> supervised replay sessions).

**Review status (2026-12-25):** the owner reviewed `docs/decisions.md` and
approved it with four amendments — D5 (recovery metadata, bounded buffering
evidence, provenance preservation and a trust gate), D8 (provenance-aware,
session-scoped invalidation with separately preserved last-known values),
D10 (Observer deferred until Sprint 2) and D12 (photographic verification
recorded as outstanding). The amendments are implemented and verified below.

## Environment

| Item | Recorded value |
|---|---|
| Date | 2026-12-25 |
| Host | NixOS, x86_64-linux |
| Nix | 2.35.6 (`nix --version`) |
| Erlang/OTP | 28 (ERTS 16.4.0.10) — `elixir --version` |
| Elixir | 1.19.7 (compiled with Erlang/OTP 28) — `elixir --version`, `mix --version` |
| rebar3 | 3.28.1 on Erlang/OTP 28 — `rebar3 version` |
| flake.lock | Generated on this host, nixpkgs rev `cdaea047fcab…` (`nixos-unstable`), committed in the initial commit. Not silently updated afterwards. |

`nix flake check` result on this host: `all checks passed!` for
`devShells.x86_64-linux.default` and `checks.x86_64-linux.toolchain`
(derivation evaluated to the toolchain smoke check). The check reports
`aarch64-linux` as an incompatible, **not checked**, system on this host.
No ARM/Pi build is claimed.

## Research package integrity

`sha256sum -c SHA256SUMS` inside the extracted evidence package: all 95
listed files `OK`, exit status 0. The root `SCM-Record-132TV-Session.md` is
byte-identical to `…/SCM-Record-132TV-Evidence/SCM-Record-132TV-Session.md`
(SHA-256 `eb33052f63138da83cefdac9c81d6b7a0cbdb73504eaa966f77790dae1edadba`).

Read and used as the technical reference: the session document, SOURCES.md,
FIRST-SPRINT.md, `indexes/research.json`, `fixtures/examples.json`, and the
OCR search aids for 938880 (§5.3 frame coding, pp. 40–45) and 938914
(pp. 11, 17–18, 24, 29–30). Per D12, photos were reviewed via the session's
transcriptions and concordance, not visually by this agent.

## Commands run (repository root / app)

```bash
nix flake check                  # all checks passed (x86_64-linux only)
git check-ignore -v docs/SCM-Record-132TV-Evidence/SOURCES.md   # ignored
cd app
mix format --check-formatted    # clean
mix compile --warnings-as-errors # clean, no warnings
mix test                        # 74 tests, 0 failures
```

Full suite output: `74 tests, 0 failures` (async suites; ExUnit seeds vary,
results deterministic). All tests run offline; no serial device, port,
socket or dependency download is involved (enforced by
`ScmRecord.PrivacyTest`).

## The five supplied fixtures (FIRST-SPRINT acceptance)

Driven from the verbatim copy of `fixtures/examples.json`:

| Fixture | Required behavior | Verified result |
|---|---|---|
| `programme-83` | 83 only with documented context, assumed little-endian order, illustrative quality | `programme_number = 83`, quality `:illustrative`, `byte_order = :little` recorded as an explicit assumption, source `938914.pdf p. 18` |
| `uncorrelated-reply` | Same bytes → unknown programme; previous value not current | quality `:unknown_context`, values empty; end-to-end the displayed 83 is withdrawn to `:unknown`/`nil` with an explanatory note, and preserved only in the separate last-known record |
| `short-word` | Truncation → incomplete, no invented zero | quality `:incomplete`, raw fragment preserved `<<0x53>>`, no programme value |
| `ambiguous-small-sum` | 249 → equal residues, no distinction | `mod_250 = 249`, `mod_256 = 249`, `distinguishing? = false` |
| `distinct-residues` | 261 → 11 vs 5 | `mod_250 = 11`, `mod_256 = 5`, `distinguishing? = true` |

## Remaining FIRST-SPRINT acceptance checks

| Check | Verified behavior |
|---|---|
| Chunk boundaries | `ScmRecord.LinkTest` feeds one stream whole, byte-by-byte, and at **every** split point; events are identical (kind, status, raw, offsets, BCC verdicts, recovery metadata) |
| Escapes and corrupted length | Doubled `<DLE>` unescapes and counts twice in the BCC sum; a lying length byte yields `:length_mismatch` with raw retained; an invalid escape yields `:malformed` with raw retained plus explicit recovery metadata (`policy: :rescan_from_next_input_byte`, retained bytes, resumed offset), and the parser resynchronizes; an oversized frame is bounded (`:max_frame_bytes`) and surfaced with the same metadata |
| Malformed/ambiguous events never reach trusted state | `Link.frame_trusted?/1` admits only complete frames with an agreeing declared length that pass at least one BCC hypothesis; unit tests cover every disqualifying kind, and a replay-level test feeds a length-damaged frame whose BCC still passes the modulo-250 hypothesis (constructed: length patched 14→17, BCC recomputed to 0x7F) and verifies it is surfaced, reported untrusted, and never routed into state; link events never become state events in this sprint |
| Direction gap / stale data, scoped by session | A gap marker marks the affected session's displayed facts `:stale` with their last reliable timestamp; unknown facts stay `:unknown`; observations of other sessions are untouched; no fresh sample is invented |
| Uncorrelated replies, scoped by session | A generic read-object reply withdraws only observations dependent on the same communication session, with an explanatory note; the withdrawn value is preserved separately via `State.fetch_last_known/2` and never shown as current |
| Unit status mask | Only mask-valid bits interpreted; unmasked bits `:not_significant`; the 32-byte data section and 16-byte specific field kept raw (opaque) |
| Privacy | Committed fixtures are synthetic/derived only, with document locators and no owner paths (test-enforced); the evidence package and all owner material are git-ignored |
| Isolation | Zero deps; no transport references in `lib/` (test-enforced); empty supervision tree; the suite runs entirely offline |

## Demonstration run (constructed, synthetic data only)

`ScmRecord.observe("test/fixtures/stream-application.json")` produced:

```text
book-example-18 | quality=:illustrative corr=:correlated values=%{programme_number: 83}
synthetic-uncorrelated-reply | quality=:unknown_context corr=:uncorrelated values=%{}
synthetic-gap-marker | gap marker
synthetic-short-word | quality=:incomplete corr=:correlated values=%{}
current programme_number: value=nil quality=:unknown
last-known programme_number: value=83 quality=:illustrative session="synthetic-replay-1"
```

The withdrawn value survives only in the separately preserved last-known
record, never as a current value.

`ScmRecord.Protocol.Link.summarize/1` over the synthetic link stream
(a candidate frame completing across a record boundary, a poll, EOT/ACK/NAK):

```text
%{complete: 1, events: 5, frames: 1, polls: 1, controls: 3,
  bcc_pass_mod_250: 1, bcc_pass_mod_256: 0, bcc_pass_both: 0,
  bcc_pass_neither: 0, bcc_distinguishing: 1, length_mismatch: 0,
  malformed: 0, noise: 0, incomplete: 0}
```

## Explicitly not verified / open questions

1. **No captured PC–CNC bytes exist.** The link parser is tested only
   against constructed streams derived from the printed candidate framing.
   Nothing validates the actual installation's framing, addressing, byte
   order, BCC rule or field semantics.
2. **BCC contradiction unresolved** (250 vs 256). Both are computed and
   reported; no production profile may silently pick either.
3. **Unit-status section contradiction unresolved** (declared 32 bytes vs
   listed components summing to 29). The section stays opaque.
4. **Effective line settings unknown** (9600 vs 19200, parity, roles,
   addresses, P110/P111, firmware/options). No sprint code depends on them.
5. **Photographic verification outstanding** (amendment D12). The photos
   have not been inspected as images; the session's transcriptions were used
   as unverified secondary aids only. Visual confirmation remains open work
   for the owner or a session with image support.
6. **ARM/Pi not verified.** The flake checks pass on x86_64 only; a native
   aarch64 run is required before any ARM claim.
7. **`ScmRecord.Observer` deferred until Sprint 2** (amendment D10). The
   pure pipeline is fully tested without it; the OTP wrapper is planned for
   the next sprint, replay-only and still transport-free.
   **Updated:** implemented in Sprint 2 — see the Sprint 2 section below.

## Sprint 2 — local offline Phoenix LiveView viewer (2026-12-25)

Status: implemented, tested and demonstrated locally on loopback; decisions
D13–D14 are recorded in `docs/decisions.md` and **pending owner review**.
No database, no serial/UART/network path to any machine, no control actions.

### Dependencies (locked in `app/mix.lock`, committed separately)

`phoenix` 1.8.19, `phoenix_live_view` 1.2.18, `phoenix_html` 4.4.0,
`phoenix_pubsub` 2.4.1, `phoenix_template` 1.1.0, `jason` 1.4.5, `bandit`
1.16.0, `plug` 1.21.0, `plug_crypto` 2.2.1, `mime` 2.0.7, `telemetry`
1.4.3, `thousand_island` 1.6.0, `websock` 0.5.4, `websock_adapter` 0.7.2,
`hpax` 1.1.1; test-only: `lazy_html`, `cc_precompiler`, `elixir_make`,
`fine`.

Toolchain note: the Nix-bundled Hex 2.7.0 crashes under Elixir 1.19.7
(`Enum.__in__/2` undefined). Hex 2.8.0 was installed user-level with
`mix local.hex --force` (outside the repository). Network was used once to
fetch the locked Hex packages. The flake was extended with `gcc` only
(`lazy_html` builds a test-only NIF); `nix flake check --offline` passes
for `x86_64-linux`.

### Commands run

```bash
cd app
mix format --check-formatted      # clean
mix compile --warnings-as-errors  # clean
mix test                          # 97 tests, 0 failures
```

New automated coverage:

| Suite | Verifies |
|---|---|
| `ScmRecord.ObserverTest` | supervised session start / duplicate / stop; deterministic cursor commands with clamping; state reconstruction on step-back (exact equality); session isolation; invalid stream refused; damaged-fixture diagnostics (bcc pass, trust gate, incomplete buffered bytes) |
| `ScmRecordWeb.ObserverLiveTest` | endpoint dispatch (`/`, `/observer`), stylesheet and vendored LiveView JS served; replay-only banner; fixture form creates supervised sessions; switching preserves each session's cursor; playback controls (`next`/`back`/`reset`/`last`), timeline seek; current vs last-known observations; BCC comparison details; recovery/error diagnostics; unknown fixture error |
| `ScmRecord.ArchitectureTest` | engine sources never reference `ScmRecordWeb`/Phoenix/Plug/LiveView; web layer is presentation over engine + Observer; no Ecto/database references |
| `ScmRecord.PrivacyTest` (updated) | dependency allow-list has no transport/DB packages; supervision tree contains only Registry, Observer, PubSub and the Endpoint |

### Local demonstration worked (dev server, loopback only)

Started with `cd app && mix phx.server` (dev config binds `127.0.0.1:4100`):

```text
GET /            -> 200
GET /observer    -> 200   (contains "REPLAY ONLY — NOT CONNECTED TO ANY MACHINE.")
GET /assets/app.css      -> 200 (3449 bytes)
GET /assets/vendor/phoenix/phoenix.js -> 200 (64981 bytes)
GET /assets/vendor/live_view/phoenix_live_view.js -> 200 (289704 bytes)
fixture options rendered: stream-application, stream-damaged, stream-link
listening socket: LISTEN 127.0.0.1:4100 (loopback only, verified with ss)
WebSocket upgrade /live/websocket?vsn=2.0.0 (Origin http://127.0.0.1:4100)
  -> HTTP/1.1 101 Switching Protocols
```

Interactive behaviour (playback, selection, switching, observations) is
covered by the in-process LiveView tests above.

### Sprint 2 limitations added

1. The browser-side JavaScript was verified at the protocol level (assets
   served with 200, WebSocket upgrade 101) and the LiveView server-side
   behaviour by `LiveViewTest`, but no real browser was executed by this
   agent — a human should open `http://127.0.0.1:4100/observer` once to
   confirm the client script renders interactively.
2. LiveView's JavaScript is served from `deps/` in development, so the dev
   server must be started from `app/`; bundling those files into
   `priv/static` for packaging is deferred (no production deployment).
3. `lazy_html` is test-only and builds a NIF; the flake now supplies `gcc`
   for it.
4. Photographic verification (D12) and a native aarch64 toolchain run
   remain outstanding exactly as before.

## Sprint 3A — capture-ingestion hardening (2026-12-27)

Status: implemented on top of the reviewed Sprint 2 snapshot (9f1bbb0);
decisions D15–D22 recorded in `docs/decisions.md`, **pending owner review**.
Driven by the independent readiness review (`sprint3_readiness_review.md`):
findings R1–R6 addressed with targeted regressions; no redesign, no live
transport, no machine contact, no legacy binary executed.

### Environment (actual)

| Item | Recorded value |
|---|---|
| Date | 2026-12-27 |
| Host | NixOS, x86_64-linux |
| Nix | 2.35.6 |
| Erlang/OTP | 28 [erts-16.4.0.10] |
| Elixir | 1.19.7 (compiled with Erlang/OTP 28) |
| Hex bootstrap | 2.8.0 user-level (`mix hex.info`); pinned in README |
| Locks | `flake.lock` and `app/mix.lock` unchanged this sprint |

### Commands run (repository root / app, inside the locked shell)

```bash
nix flake check                   # all checks passed (x86_64-linux;
                                  # aarch64-linux reported incompatible, not checked)
cd app
mix deps.get --check-locked       # "All dependencies have been fetched" (lock respected)
mix regression                    # format --check-formatted + compile --warnings-as-errors
                                  # + test: 151 tests, 0 failures
mix test --seed 0 / 31 / 777      # 151 tests, 0 failures each (determinism spot-checks)
```

`mix regression` is the new one-command offline synthetic regression
(`preferred_cli_env: :test`). Baseline before the sprint: 97 tests,
0 failures (reproduced at the start). After: **151 tests, 0 failures**.

### R1–R6 regression mapping

| Finding | Fix (decision) | Regression evidence |
|---|---|---|
| R1 gap bridging | D17: gap finalizes affected parsers; new segment; unknown-direction records isolated | `ReplayTest` "R1 capture segmentation": frame halves + gap produce no frame; incomplete marked `:capture_gap_boundary`; unknown-scope vs scoped gaps; unaffected channel continuity; no-gap control |
| R2 impossible candidate | D16: `frame_eligible?/1` = closure + six-byte header + exactly-one BCC + untainted | `LinkTest` "R2": 0–5-byte bodies ineligible despite passing BCC; both-pass ambiguous; recovery provenance after invalid escape and lying length; segment-scoped taint reset |
| R3 order/buffering | D15: per-consumer event reversal; `:max_noise_bytes` flush; BCC-byte bound | `LinkTest` "R3": noise+control absolute order; exact byte coverage, ascending non-overlapping offsets; 100-byte noise run flushes deterministically across every split; BCC bound oversized + exact-bound |
| R4 importer contract | D18: version pin, pre-conversion bounds, unique ids, gap purity, recorded bases | `ReplayTest` "R4 strict import contract": every rejection path with actionable errors; leading-zero hex; SHA-256 immutability of the source file |
| R5 attribution/stats | D19: source spans; capture-order trailing; qualifying vs all-candidate stats | `ReplayTest` "R5": multi-record span with time range; untimed nil range; post-gap segment ids; trailing capture order. `LinkTest` seven-category summary accounting. LiveView span/statistics rendering |
| R6 evidence gates | D20: pairing evidence, negative mapping, truncation/trailing, session scoping, multi-session constraint, `observe/2` | `ApplicationTest`/`StateTest`/`ReplayTest` R6 suites: provisional vs evidenced correlation; truncated prefixes; trailing-data gating; session-wide negative invalidation; scoped gap/annotation notes; constrained cross-session values; end-to-end negative/provisional paths |

Additional Sprint 3A coverage: `ScmRecord.CaptureTest` (manifest validation,
read-only import, hash/size tamper detection, recorded-origin and session
matching, selector exclusion of recorded streams), LiveView pagination and
`:max_session_events` bounds, synchronous `stop_session`.

### Local smoke (dev server, loopback only)

`cd app && mix phx.server`, then:

```text
GET /observer            -> 200 (contains "REPLAY ONLY — NOT CONNECTED TO ANY MACHINE")
GET /                    -> 200
GET /assets/app.css      -> 200
fixture options rendered: stream-application, stream-damaged, stream-link
listening socket: LISTEN 127.0.0.1:4100 (loopback only, verified with ss)
server stopped afterwards; port 4100 closed
```

Interactive behaviour is covered by the in-process LiveView tests (including
the new pagination tests). **No real browser was executed** — a human should
open `http://127.0.0.1:4100/observer` once on the NixOS host to confirm
client-side interactivity, as in Sprint 2.

### Privacy handling this sprint

- The review document arrived pasted together with unrelated private
  ChatGPT session data (including an access token). The raw paste was moved
  to `.private/sprint3_review_raw_paste.txt` (git-ignored, verified with
  `git check-ignore`); only the sanitized review text was committed
  (`sprint3_readiness_review.md`). The exposed token should be considered
  compromised and rotated by its owner.
- All new test material is constructed synthetic data in temporary
  directories; committed fixtures remain synthetic/derived only
  (`PrivacyTest` still passes). No real capture exists or was staged.
- `git status --untracked-files=all` reviewed before each commit: no owner
  documents, captures or private paths staged.

### Sprint 3A limitations / outstanding

1. **No real recording analyzed.** The exit gate's empirical branch is
   explicitly blocked on capture availability and an approved observation
   plan (Sprint 3B). The protocol is still not validated; D4/D6–D7 open.
2. **No real browser demonstration** (in-process LiveView tests + HTTP
   smoke only); **no native aarch64 run** — both remain owner/host work.
3. One transient suite failure was observed once early in the sprint
   (session stop/list race); `stop_session` was made synchronous (D22) and
   the failure has not reproduced across all subsequent runs and seeds.
4. Sprint 3A commits are **unsigned**: the host SSH signing agent refused
   operations; the existing history is unsigned as well. Owner to decide
   whether to re-sign; no history was rewritten.
5. The small-capture importer bounds (4 MiB / 10 000 records / 512-byte
   payloads / 50 000 events per session) are deliberate; larger captures
   need a streaming importer with measured justification.

## Sprint 3A continuation — field findings incorporated (2026-12-28)

Status: implemented on top of `10a2b7a`; decisions D23–D25 recorded in
`docs/decisions.md`, **pending owner review**. Driven by the 27 December
field-visit context bundle. No machine contact, no serial port, no legacy
binary executed, no network beyond the previously recorded dependency fetch.

### Field bundle integrity and photographic verification (D12 partial)

* Bundle extracted to `.private/context-2026-12-27/` (git-ignored;
  `git check-ignore` verified for the archive, the extracted tree and the
  generated report). `sha256sum -c SHA256SUMS` inside the extraction:
  **all 54 listed files OK**.
* This agent rendered and visually verified six key WebP photos:
  Y07 (sheet 28 "INPUT CNC", drawing 2930880617B 01.8, RECORD 132 TV,
  30SP1 under PRESENZA ARIA, input labels %I1505.0…%I1505.7 with 95.2
  cross-references), Y08 ("Visualización entradas y salidas", typed
  `%i1505.0`, format H, no returned value, PLC26 alarm text), Y16 (Portmon
  "could not attach to Serial0" verbatim), Y25 (DUNTLW service/parameters
  exact values incl. Speed=0x4b00, AutoSpeed=0x1, ComConf=0xb), Y29 (WMI
  COM1 115200/8/parity 1 busy, COM2 1200/7/parity 0 idle) and Y33 (S05
  17:50:04,78 → 4345935/1097716; S06 17:55:51,37 → 326859/91815; S07
  17:57:11,67 → 426090/121596; COM2 zero; XP 5.1.2600 banner). All match
  the bundle transcriptions. The remaining new-visit photos and the
  original atlas remain un-audited (D12 stays open for them).

### R1–R6 reconciliation against the readiness review

All six findings were already fixed before this continuation: R3 `c320f34`,
R2 `5782284`, R1 `4895dc7`, R4 `c370ccc`, R5 `1435c2a`, R6 `c4a4d21`,
private import/selector `1ede02b`, docs `10a2b7a`. Re-verified at the start
of this session: baseline `mix regression` = **151 tests, 0 failures**.
No finding required re-opening.

### Environment (actual) and commands run

| Item | Recorded value |
|---|---|
| Date | 2026-12-28 |
| Host | NixOS, x86_64-linux |
| Erlang/OTP | 28 [erts-16.4.0.10] |
| Elixir | 1.19.7 (compiled with Erlang/OTP 28) |
| Hex bootstrap | 2.8.0 user-level (README-pinned) |
| Locks | `flake.lock` and `app/mix.lock` **unchanged** |

```bash
nix develop                     # locked shell
cd app
mix regression                  # 151 tests, 0 failures (baseline, warnings present)
# after fd23eb8 (warning hygiene), 53295a8 (three-tier manifest),
# bfea888 (field diagnostics):
mix regression                  # format + warnings-as-errors + 174 tests, 0 failures
mix test --seed 0 / 31 / 777    # 174 tests, 0 failures each
```

### Private field report (generated, not committed)

A `mix run` script loaded the real
`.private/context-2026-12-27/measurements/field-findings.json` read-only
through `ScmRecord.Capture.FieldDiagnostics.load/1` and saved the report to
`.private/reports/field-diagnostics-2026-12-27.json` (git-ignored). Results:

* detected epochs: 1 = S01–S05, 2 = S06–S07; discontinuity S05→S06 with
  `cause: nil`; **no declared-epoch mismatches**;
* S01→S02 and S02→S03 untimed → no rate; S05→S06 discontinuity → no rate;
* S03–S04, S04–S05 and S06–S07 computed deltas, B/s rates, totals and
  RX/TX ratios **match `measurements/serial-intervals.csv` to all five
  printed decimals** (cross-checked programmatically);
* error observations only for S02 (both ports, four zero counters);
* extracted tiers: configured 19200 (registry evidence), software-reported
  COM1 115200 8O1 busy / COM2 1200 7N1 idle (WMI evidence), measured `%{}`.

### New automated coverage (23 tests)

| Suite | Verifies |
|---|---|
| `ScmRecord.CaptureTest` "three-tier line settings" (5) | tier separation on import; optional `software_reported` back-compat; non-map rejection; evidence validation errors (source/observed_at/confidence/unknown fields); wire measurement kept in `measured` only |
| `ScmRecord.FieldDiagnosticsTest` (17) | epoch rates; counter-decrease epoch split with no negative delta or cross-epoch rate; declared-epoch cross-check; untimed/backwards-clock/port-set-change → no rate; error counters only where measured; three-tier extraction + manifest-contract integration; strict rejections (schema, classification, samples, clocks, epochs, ports); read-only load with hash immutability, oversized/malformed/missing errors; report carries no bytes/hex/records |
| `ScmRecord.ArchitectureTest` (1) | field-diagnostics source never references the protocol engine or constructs payload |

All new test values are constructed synthetic data; no real field sample,
photo or registry byte is committed (`PrivacyTest` still passes).

### Sprint 3A continuation limitations / outstanding

1. **No raw byte recording exists.** Portmon failed to attach to Serial0
   (Y16); PortSniffer was researched but never installed/tested; no
   approved passive tap. The protocol is still unvalidated; D4/D6–D7 open.
   Sprint 3B remains blocked on an approved observation plan, the owner's
   approval, a technician's review and an authorized recording.
2. **Wire settings unmeasured.** 115200 8O1 is a host software observation,
   not an electrical measurement; the 9600/19200/115200 divergence is
   unresolved (self-adaptation hypothesis unlogged).
3. **No real browser demonstration** and **no native aarch64 run** — both
   remain owner/host work, as in Sprint 3A.
4. Sheet 95 high-resolution re-check is required before any input-dictionary
   change from the %I1505.0 candidate (D25); P110/P111/P98 backup missing.
5. Commits remain **unsigned** (D22 note continues); owner to decide.
6. The field report and bundle are private; only this sanitized log and the
   decision entries are tracked.

## Private-layout consolidation (2026-12-28, D26)

All ignored private material was consolidated under the single root
`.private/`; `docs/` now contains only the two tracked engineering logs.
Executed on the development host; no file content was altered by the move.

### What moved

| From (ignored) | To |
|---|---|
| `docs/SCM-Record-132TV-Evidence/` | `.private/docs/SCM-Record-132TV-Evidence/` |
| `docs/Doc Schneider Electric/` | `.private/docs/Doc Schneider Electric/` |
| `docs/Setup SCM/` | `.private/docs/Setup SCM/` |
| `docs/DuntlwNT.sys` (legacy binary, reference only) | `.private/docs/DuntlwNT.sys` |
| root `SCM-Record-132TV-Session.md` (redundant duplicate) | **removed** after dedup verification |

`.private/captures/` (reserved recorded-analysis source) was created.
The signed field bundle, reports, raw paste and bundle archive were left
untouched.

### Integrity and dedup evidence (actual)

* Evidence corpus `sha256sum -c SHA256SUMS`: **95/95 OK before the move
  and 95/95 OK after** (internal locators preserved by moving the tree as
  a unit).
* Session document triple copy proven byte-identical
  (SHA-256 `eb33052f63138da83cefdac9c81d6b7a0cbdb73504eaa966f77790dae1edadba`
  for root, corpus and signed-bundle baseline copies); only the root
  redundant copy was removed — corpus and bundle copies retained.
* The bundle's baseline readiness snapshot
  (`4867b2df…`) differs from the sanitized tracked review (`17eb06d1…`):
  it is a historical original inside the signed bundle and was kept.
* `git check-ignore -v` confirms `.private/docs/…`, `.private/captures`
  and every moved path are ignored via `.private/`;
  `git ls-files docs` shows exactly `decisions.md` and `verification.md`;
  `git status --short --untracked-files=all` clean before commit.
* `.gitignore` updated: root-session duplicate entry removed; `docs/*`
  whitelist kept as a safety net; AGENTS.md working rules now assert the
  single-private-root behavior, bundle/corpus integrity and
  byte-identity-before-dedup.
* `mix regression` after the consolidation: **174 tests, 0 failures**
  (the engine never depended on private paths; `PrivacyTest` and
  `ArchitectureTest` still pass).

## XP documentary extraction (2026-12-29, D28)

Executed the private extraction order (revision 1) over the D27 access path;
read-only SFTP with the existing virtual account. Sanitized decision in D28;
all evidence, the inventory and the reports stay in the git-ignored run
directory `.private/reports/xp-20261229T155405Z-tiEWpQ/`. No code was changed.

### Preparation and identity (actual)

* Local revision at start: `f65d83d372adfec53b9a04e6e7ede242a982e458` —
  identical to the order's reviewed base; working tree clean; no
  checkout/pull/reset/cleanup performed.
* Run directory created with the order's Bash block (umask 077);
  `git check-ignore -v` confirmed `.private/` coverage for the manifest and
  the run dir; `git ls-files -- .private/` empty; no symlinks in `.private`
  or `.private/reports`.
* Server host keys compared programmatically against the private 28-Dec
  reference (RSA and ECDSA both matched); only the match result was logged,
  no key material reproduced. Strict host-key checking kept enabled.

### Integrity evidence (actual)

* Evidence corpus `sha256sum -c SHA256SUMS`: **95/95 OK before and 95/95 OK
  after** the session. Signed 27-Dec bundle: **53/53 OK before and after**.
* Historical driver-parameter export F01 identified by the order's reference:
  621 bytes, SHA-256 `1fbd8a87…` — local bundle copy matches; used only as a
  historical identifier, no new registry export was made.
* **48/48 copies stable**: remote size before == after == local bytes
  (programmatic check of the transfer logs); SHA-256 computed locally for
  every copy; no unstable copy, incidents directory empty.
* Byte comparisons (`cmp`) against the corpus: the four configurations match
  the prior copies (one without prior reference matches the private
  installation copies); the four indexed components and the service-location
  driver match the private static index hashes; an older corpus variant is a
  different build. Details and field-level diffs are in the private
  `analysis/comparacion.md`.
* Parameter decodings cross-checked against the corpus parameter manual
  (edition verified on the title page); the communication-parameter bit
  layout was additionally verified visually on the printed diagram page.

### Closing verification (actual)

* `manifest.tsv`: 70 rows, exact required header; states — copiado 48,
  solo_listado 10, excluido 6, no_localizado 2, pendiente 4; one row per
  copy, every copy hashed, raw inventory in exact correspondence.
* The order's Python inventory checker passed ("Inventario verificado");
  delivery `SHA256SUMS` generated and re-checked: **80/80 OK**; `end-utc.txt`
  written; sealed directory left intact afterwards.
* Privacy scan of copied texts for credentials/users/licenses/customer
  strings: no matches; production reports and the complete database were
  excluded by content; the shareable summary carries no paths, names,
  access data, designs, serials, private values or configuration fragments.
* `git check-ignore -v` on the run manifest, `git ls-files -- .private/`
  empty and `git status --short --untracked-files=all` reviewed before
  commit; only the two tracked engineering logs change.
* `mix regression` after the docs update: **174 tests, 0 failures**
  (Elixir 1.19.7 / Erlang/OTP 28, pinned toolchain; locks unchanged).

### Limitations / outstanding (carried to D28)

1. Remote originals have no independent server-side hash; equality rests on
   direct transfer, size and before/after stability.
2. Remote timestamps are as presented (zone unverified; year inferred for
   recent dates from the listing format); acquisition UTC is per batch
   window.
3. The parameter backup is dated Sept 2025 and is not a live read; firmware,
   options and current parameter currency remain outstanding (on-site/SCM
   existing backup). Loaded modules, current service parameters and COM1
   ownership remain pending an existing execution report or a separately
   authorized query.
4. The counter-discontinuity window has no saved-report coverage; cause
   unknown. The event trace was documented but not imported; Sprint 3B gates
   unchanged. D4 and D6–D7 stay open.

## Sprint 3A.1 — offline protocol identification (2026-12-29, D29)

Baseline `ba38d0c01151ca2ea3cab4efe1d208e9eb335090`. Entirely offline; no SSH
reconnection, no legacy binary executed or loaded, no serial/CNC interaction, no
trace import. Private report and working files:
`.private/reports/sprint3a1-protocol-identification-2026-12-29/` (git-ignored).

### Parameter re-validation (actual)

* Every decoded value of the D28 backup was re-derived by hand from the
  **rendered** pages of the parameter manual (edition /C): printed 9-26 (PDF
  290) and 10-14 (PDF 310) viewed as images in this session, 10-24 (PDF 320)
  in the previous one; remaining words checked against the extracted text.
  All previous decodings confirmed; page references match those in the
  extraction order. New nuance recorded in D29: the communication-parameter
  byte does not select word order in this edition.
* The real private field document still loads under the stricter measurement
  rule: `measured` = empty, software-reported baud unchanged (read-only
  `mix run` check; nothing written).

### Static analysis (actual)

* PE import/export tables and byte strings of the five indexed components
  (sealed copies, byte-identical to the private snapshot) and of five further
  libraries from the private snapshot were parsed with a local Python script
  that only reads bytes (`analysis/xp-pe-imports.txt`). Findings (load-time
  dependency chain down to the driver's device-path literal, the tool-link
  selection export, UNI-TE-style service names, a second direct-serial import)
  are stated in the private report; D29 carries the sanitized form.
* Limits stated: import tables are not runtime evidence; ordinal imports hide
  names; non-indexed libraries were analysed from snapshot copies.

### Regression (actual)

| Item | Recorded value |
|---|---|
| Environment | Elixir 1.19.7 / Erlang/OTP 28 (pinned); locks unchanged |
| `mix regression` after the changes | **179 tests, 0 failures** (174 before) |
| `mix test --seed 1…20` | **20/20 runs, 179 tests, 0 failures** |
| New tests | 2 (capture-directory anchoring, explicit override) + 4 (measurement provenance: software-section rejection, independent measurement, non-independent source, incomplete provenance) |

Defects found and fixed by the new tests:

1. The first implementation of the measurement-independence check had an
   over-broad `%{}` clause that matched every measurement map and skipped the
   check; its test failed and the clause was narrowed.
2. The first version of the capture-directory test changed the working
   directory inside an async test. The full suite then failed intermittently
   in an unrelated async test that reads a working-directory-relative fixture
   (2 failures in 12 seed runs with the change, 0 in 12 without). The test was
   rewritten to prove the same property without changing the working
   directory; 20 consecutive seed runs pass.

### Incident during this sprint (sealed delivery)

While moving this sprint's working files out of the sealed extraction
directory, a sort-locale mismatch made a comparison script treat **every**
sealed file as unsealed, and the script moved all 80 files out of it
(flattened into a sibling folder). No file was deleted or overwritten. All 80
files were moved back to their sealed paths, each hash-checked against the
seal's `SHA256SUMS` before the move; the seal verifies **80/80 OK** afterwards,
and the directory now contains exactly the sealed files plus `SHA256SUMS`.
Side effects that could not be undone: the modification times of the two
parent folders inside the sealed directory changed; the files' own contents,
names, paths and modification times are unchanged. The working files from this
sprint live only in the new sprint directory. Cause: the comparison used
differently sorted inputs under different locales; the restore used the seal
file as the single authority.

### Outstanding

1. No recorded bytes; the wire format of the manufacturer-tool link is not
   documented in the corpus. No protocol selected; D4 and D6–D7 open.
2. Parameter evidence is a backup dated 2025-09; a newer attributable backup
   and vendor documentation for the tool link are on-site/SCM requests.
3. Current driver service parameters, loaded modules and the owner of the
   serial port remain pending an existing execution report or a separately
   authorized query.
4. Sprint 3B stays on hold: approved observation plan, owner approval,
   CNC-technician review and an authorized recording are still required.

## 2026-12-29 · Calibration notebook and XP preflights (D30)

* The operator confirmed Windows command execution. Local SSH configuration
  and known-host fingerprints were checked against the private reference.
  Three separately authorized, one-shot host checks were made. The first
  returned only a clock line on stdout; its stderr was not retained. The
  standalone WMIC request returned no counters and a Windows administrator
  requirement on stderr. A fresh, non-multiplexed login after the operator
  reported a group change returned the same denial. All three statuses were
  zero. The guard rejects the clock-only and permission-denied responses.
* After a subsequent operator-reported security context update, one more
  authorized idle check succeeded. The existing Linux authentication helper
  was restricted to its owner with approval. A foreground OpenSSH master
  used that helper for this check only; the recorder's fixed command ran
  through the control socket. Two instances returned both character counts
  and all four error fields. One baseline included a nonzero cumulative
  serial overrun count. Timing and cause unknown. The master exited and its
  socket was removed. No sampling loop or interactive remote shell was left
  open. This check alone did not exercise repeated queries.
* Private preflight artifacts and manifests were checked for Git exclusion
  and SHA-256 integrity. No effective group verification, current port
  mapping, clock synchronization or host-load validation. No serial port
  opened, device request, software installation or XP privilege change by
  the recorder.
* `python3 -B ../tools/test_calibration.py -b` from `app/`: **14 tests
  passed**. Synthetic cases cover cumulative error display and unknowns,
  partial and denied responses, multiple instances, missing errors,
  decreases, monotonic timing, one-shot and
  bounded sampling, exclusion of concurrent sessions, cancellation,
  failure fallback and private journal integrity. Separate pseudo-terminal
  exercises with local, simulated-denied and simulated-valid inputs each
  verified ten keyboard markers, ignored an arrow key, finalized on `q`
  and restored terminal settings.
* Elixir 1.19.7 / Erlang/OTP 28: `mix regression` **179 tests, 0 failures**.
  Application sources, dependencies and lockfiles unchanged. The separate
  Python utility is outside the Mix test suite. No serial payload or
  protocol inference was produced.

### Offline review of the subsequent operator-marked journal

The closed short run contained 15 successful XP host snapshots and two
operator markers. All 17 artifacts matched their manifest sizes and hashes.
An independent offline read compared every WMI counter with the JSONL
records, checked all CSV rows, and recomputed the rates from receipt
intervals. Both instances remained present. The prior nonzero overrun
count stayed constant; no other error count changed and no counter
decrease was observed. No new XP connection was made for this review.

Three intervals were entirely before the start marker, nine entirely
inside, two crossed markers and none lay entirely after completion.
The short baseline, uncertain query timing and lack of post-run intervals
limit the comparison. Sampling for the full time limit, host load, current
port mapping, payload integrity and calibration success remain unverified.
The private report and derived interval table are under `.private/reports/`
in the directory named for the source journal. No input files were changed.

## 2026-12-30 · Review tasks S01–S04 (D31)

Baseline `4f22053`, fixed by `d58b352` (S02), `8be3abb` (S03), `ff140cb` (S04).
Entirely offline; no XP or CNC contact, no device request, no installation.

### Reproduction (S01)

* Clean detached worktree of `4f22053` outside the repository; Erlang/OTP 28
  (erts 16.4.0.10), Elixir 1.19.7 from the committed flake; dependencies
  fetched with the network blocked (proxy pointed at a dead port) and
  resolved from the local Hex cache against `mix.lock`. `mix regression`:
  **179 tests, 0 failures**; notebook suite **14 tests, 0 failures**;
  `git diff --exit-code -- flake.lock app/mix.lock` clean; working tree clean.
* The same commands on the fixed code: **224 tests, 0 failures** in the full
  suite and in 8 consecutive seeded runs (`--seed 1…8`), format check and
  warning-free compile included; locks unchanged.

### Failing regressions before each correction

| Task | New tests | Result before the fix | After |
|---|---|---|---|
| S02 · `CaptureEvidenceTest` | 17 | 17 failures (empty/unrelated/altered/duplicated/reordered/unaccounted/gap-spanning exports accepted or unchecked; no evidence-map contract) | 17 pass |
| S03 · `PairingTest` | 14 | 12 failures (label-only correlation, dangling/future/reused/ambiguous/cross-gap references accepted, example label on recorded data illustrative, no resolver API) | 14 pass |
| S04 · `BoundaryTest` | 14 | 13 failures (measured tier without evidence accepted; two policies disagreed; relative capture dir accepted; root discovery guessed; no containment, symlink or raw bound checks) | 14 pass |

Existing suites were adjusted only where the reviewed behaviour deliberately
changed: capture tests now carry an evidence map and an approved temporary
root (they run synchronously because the approved root is application
environment); the field-diagnostics measurement tests now assert downgrades
with reported reasons instead of rejections; one capture test asserts the
normalized one-element source list. R1–R6 regressions are unchanged and pass.

### Real browser (S01)

`node tools/s01_browser_check.mjs app` drove headless Chromium 158 through
the DevTools protocol against `127.0.0.1:4100`: **44/44 checks passed** on
the fixed code, including: replay banner before, during and after a
disconnect; only the three synthetic fixtures listed; the viewer unreachable
on the host's non-loopback address; cursor next/back/reset/end/seek; an
uncorrelated reply withdrawing the current value while last-known history
keeps it; a gap marking a displayed value stale (labelled synthetic
construction outside the repository; the committed fixture interleaves a
withdrawal, so its gap correctly leaves the already-unknown value unknown);
two independent sessions with their own cursors; disconnect by stopping the
viewer process group, reconnect after restart with the page returning to the
empty state and no stale session value shown. The script starts and stops
everything itself; no listener remained afterwards. Log kept privately
(`.private/reports/s01-browser-20261230/`). Two earlier script errors (an
expectation that contradicted D9, and killing the wrong process) were fixed
in the script, not in the product.

### Limits and outstanding

* V5–V7 (notebook completion accounting, counter qualification, timing
  visibility) untouched — S05–S06 open; no new XP observation was made.
* Raw verification is bounded, not streamed; identifier-based independence
  is not instrument independence; the browser check is automated, not a
  human operator session; native aarch64 remains untested.
* Owner disposition (G02) pending; Sprint 3B still blocked on an admitted
  recording. No protocol claim was made or selected; D4/D6–D7 open.

## 2026-12-30 · Residual findings V8–V11 (D32)

Baseline `1d5a01c` — HEAD was verified equal to the reviewed SHA before any
change. Entirely offline: no XP or CNC contact, no device request, no
installation, no network. Environment: Erlang/OTP 28 (ERTS 16.4.0.10),
Elixir 1.19.7, Nix 2.35.6, Chromium 158.0.8127.36, Node v24.22.2,
Python 3.14.11. The follow-up review document and the previous review are
kept under `.private/reports/` (SHA-256 `65fab660…` and `434ff346…`); the
root duplicate of the 29-Dec extraction order was removed only after
byte-identity with its `.private/reports/` copy was proven (`59fa6a4d…`).

### Failing regressions before each correction

23 new synthetic tests; **21 failed on the unfixed baseline**. Two controls
(unknown-direction gap admission; ambiguous-candidate rejection) passed by
design. Full failing output: `.private/reports/v8-v11-20261230/failing-before.txt`.

| Finding | New tests | Failed before the fix | After |
|---|---|---|---|
| V8 · gap direction / recorded loss scope | 5 (3 admission, 2 replay) | 4 — directional gaps admitted; a complete 21-byte frame bridged a loss attributed to the opposite direction; a recorded directional gap left the other direction's parser alive | 5 pass |
| V9 · qualification + union accounting | 6 (5 qualification, 1 union) | 6 — no qualification path existed; excluded records decoded, paired and became current; overlapping uncertain ranges double-counted (28 instead of 26) | 6 pass |
| V10 · non-message pairing | 4 | 3 — a gap served as the request endpoint with `:correlated`; a gap consumed the request so the real reply was rejected as "reused"; an empty request payload was accepted | 4 pass |
| V11 · containment / single read | 8 | 8 — an outside manifest was read before the boundary check (its invalid-JSON error proved the read); a redirected manifest was followed to its missing target; directories reached the read step; listing read outside-root and symlinked candidates; no `parse_stream` API; export/raw file types unchecked | 8 pass |

### Suites after the corrections

* `mix regression` (format check + warning-free compile + full suite):
  **247 tests, 0 failures**; 8 consecutive seeded runs (`--seed 1…8`) each
  247/0. Output: `.private/reports/v8-v11-20261230/passing-after.txt`.
* `python3 -B ../tools/test_calibration.py -b`: **14 tests, OK** (notebook
  untouched; V5–V7 remain open as S05–S06).
* `node ../tools/s01_browser_check.mjs "$PWD"` from `app/`: **44/44 checks
  passed** — headless Chromium 158 on loopback, including the replay banner,
  synthetic-only list, cursor/seek, withdrawal with preserved last-known,
  gap staleness, two sessions and disconnect/reconnect. The script starts
  and stops the viewer itself; no listener remained on 4100 afterwards.
  Log: `.private/reports/v8-v11-20261230/browser-check.txt`.
* `git diff --exit-code -- flake.lock app/mix.lock`: clean. R1–R6
  regressions unchanged and passing; privacy and architecture guards green.

### Behaviour changes deliberately made

* Recorded gap markers may not claim a direction at admission; recorded
  gaps close every parser in replay. Synthetic/derived R1 semantics are
  unchanged.
* `Capture.list/1` now requires the listed directory to lie inside the
  approved root and skips redirected candidates; it reports candidates,
  never certified captures. One existing boundary test was adjusted to
  approve its temporary root accordingly.
* Import rejects non-regular files and stat/read size disagreements with
  explicit reasons; the export digest binds the single parsed read.

### Limits and outstanding

* The stat/read and parse/hash race windows are closed by construction
  (one bounded read per file, final raw rehash); a deterministic
  concurrent-mutation test against real source files was not attempted.
* Qualification is structural, not semantic: no field is validated, and the
  pairing resolver stays candidate-only for actual observations (S07–S09).
* V5–V7 (notebook) untouched; native aarch64 untested; the browser check is
  automated, not a human operator session.
* G02 owner disposition pending against the new SHA; Sprint 3B still
  blocked on an admitted recording. D4/D6–D7 open; no protocol claim was
  made or selected.

## 2026-12-30 · Notebook repairs S05–S06 (D33)

Owner-authorized (Alvaro Cabo, Paso4) on 2026-12-30; D30 repaired rather
than deferred. Entirely offline: no XP or CNC contact, no device request, no
installation, no network beyond the authorized push of the focused change.
Environment unchanged: Erlang/OTP 28 (ERTS 16.4.0.10), Elixir 1.19.7,
Python 3.14.11, Nix 2.35.6.

### Failing regressions before each correction

19 new synthetic tests in `tools/test_calibration.py`; **29 failed on the
unfixed notebook** (3 assertion failures + 26 errors). Four recorder
failure-mode coverage tests (failed login, lost master, late last reply, bad
data after a valid prefix) passed by design. Full output:
`.private/reports/v8-v11-20261230/s05-s06-failing-before.txt`.

| Task | New tests | Failed before the fix | After |
|---|---|---|---|
| S05 · committed-sample accounting | 3 | 3 — a snapshot interrupted before the raw file, before the first row, or before the second row still counted `samples=1` with no partial marker; disk-full during raw sync counted a sample | 3 pass |
| S05 · read-only verifier | 7 | 7 — no verifier existed; clean/marker-only journals, nine corruptions, five incomplete-termination cases, hidden polling failure and read-only guarantee all unchecked | 7 pass |
| S06 · Active / instance / rate gating | 4 | 4 — malformed Active accepted and discarded; a rate produced across TRUE→FALSE; no expected-instance policy; error-evidence gap unmarked | 4 pass |
| S06 · recorder failures + check evidence | 5 | 1 — check mode did not report instance evidence separately (four failure-mode tests were coverage of existing behaviour) | 5 pass |

### Suites after the corrections

* `python3 -B ../tools/test_calibration.py -b`: **33 tests, OK** (was 14).
  Output: `.private/reports/v8-v11-20261230/s05-s06-passing-after.txt`.
* `mix regression`: **247 tests, 0 failures** — the Elixir application was
  not changed by D33; guards and R1–R6 remain green.
* Verifier CLI smoke test: a clean synthetic journal verifies (exit 0) with
  correct epoch-total rates; a tampered counter is rejected. Run read-only
  against the real 29-Dec journal it reports 88 findings and declines to
  certify — expected, because pre-D33 rows lack `active`/`query_start_ms`.
  That journal is untouched historical evidence (D30); report:
  `.private/reports/v8-v11-20261230/verifier-on-preD33-journal.json`.

### Limits and outstanding

* The verifier certifies structural completeness and internal consistency,
  not calibration; host counters stay diagnostic metadata.
* Pre-D33 journals are not certified by the stricter verifier (missing new
  fields); they remain valid under D30's separate review.
* The lock is per capture parent (not cross-laptop); the 15-minute budget is
  not a tested Windows workload maximum; bounded reads were not adopted.
* G02 owner disposition pending against the final SHA (D32 + D33); Sprint 3B
  still blocked on an admitted recording. D4/D6–D7 open; no protocol claim
  made or selected.

## 2026-12-31 · Disconnected Pi bench: USB-serial enumeration (D35)

Owner-directed bench step, **no machine access**: the Waveshare USB-to-
RS232/485/422/TTL adapter (SKU 23996, FT232RNL, galvanic isolation) was moved
from the machine vicinity to the bench Raspberry Pi (Nerves Livebook), with
the **DB9 left disconnected from the CNC**. No serial port was opened, no
byte was sent or received, and no machine-side discovery was performed.

* Method: `ssh livebook@192.168.77.101` (firmware-default credentials as
  documented in `tools/pi_wifi.livmd`), then `Circuits.UART.enumerate()` in
  the firmware's Elixir shell. Enumeration lists devices only; it opens no
  port and transmits nothing. Circuits.UART ran **only inside the Pi's
  firmware** — it was not added to `app/`, whose dependencies, locks and
  no-transport architecture guards are unchanged.
* Result (verbatim): `%{"ttyAMA1" => %{}, "ttyS0" => %{}, "ttyUSB0" =>
  %{description: "FT232R USB UART", serial_number: "BG00Y1S3",
  manufacturer: "FTDI", vendor_id: 1027, product_id: 24577}}`.
  `ttyUSB0` is the adapter (FTDI VID 0x0403 / PID 0x6001, consistent with
  FT232RNL); `ttyAMA1`/`ttyS0` are the Pi's onboard UARTs, not the adapter.
* Vendor documentation check: Waveshare's wiki confirms the 3.3 V/5 V
  selector switches only the TTL-side level translator; the RS232 DB9 is
  unaffected. The selector was left at 3.3 V (TTL side unused).

### What this does and does not establish

* Proves: the adapter enumerates on the Pi, the FTDI driver binds, and the
  device is addressable as `ttyUSB0` for a future receive-only recorder.
* Does **not** prove: RS232 wiring/crossover correctness (F03 open), any
  baud/framing on the wire, or machine connectivity. 115200 8O1 remains
  software-reported only (D23); no electrical measurement exists.
* G04 remains unapproved; the draft plan
  (`.private/reports/g04-observation-plan-draft-2026-12-31.md`) now carries
  the adapter identification. No recording is authorized by this step.

## 2026-12-31 · Receive-only recorder (D36): offline tests, admission compatibility, Nerves bench run

Owner-directed development; **no machine access**. All recorder tests use a
scripted synthetic transport and a deterministic fake clock; the only
hardware involved was the disconnected bench Pi (DB9 unplugged from the
CNC). Environment: host Elixir 1.19.7 / OTP 28 (nix shell); bench Pi Nerves
Livebook Elixir 1.20.4 / OTP 29.

### Executed checks

* `recorder/`: `mix format --check-formatted`, `mix compile
  --warnings-as-errors`, `mix test` — **24 tests, 0 failures** (device
  selection by serial, byte-exactness, 512-byte chunk splitting, zero-byte
  loss + gap on read error, crash preservation, open-failure fail-closed,
  duration/size/record/export bounds, non-empty-dir refusal, byte-identical
  determinism, no-transmit source scan and behaviour check).
* `app/`: `mix regression` — **247 tests, 0 failures**; the application,
  its dependencies and both of its lockfiles are unchanged by D36.
* `python3 -B tools/test_calibration.py -b` — 33 tests, OK (unchanged).
* **Admission compatibility** (script and output:
  `.private/reports/recorder-20261231/`): two synthetic recorder captures
  (clean; with a simulated disconnect) under `.private/captures/` import
  through `ScmRecord.Capture.import/1` with every raw byte accounted
  (289/289 and 256/256), qualify, and decode (the gap capture yields a gap
  marker event). Tamper checks on copies: altered export →
  `evidence_derived_digest_mismatch`; appended raw byte → `raw_size_mismatch`;
  unrelated export → `capture_session_mismatch`. Originals untouched.
* **Nerves compatibility**: recorder modules compiled and ran inside the
  Pi's Livebook shell (`Code.compile_string/1`); a synthetic session
  produced a 281-byte capture with one gap. That **Pi-generated capture was
  copied to the host and admitted** by the real pipeline (281/281 bytes,
  1 gap marker). No port was opened on the Pi; the adapter stayed
  disconnected from the CNC.

### Limits and outstanding

* No hardware loopback or transmitter run was executed yet (physical-team
  tasks 2–3); `recorder/bench/loopback.exs` and `bench/transmitter.exs` are
  provided for that check, BENCH ONLY.
* No electrical wire measurement exists; 115200 8O1 remains host-reported
  (D23). The recorder's port settings are `configured` evidence only.
* Software receive-only ≠ electrical passivity: opening a UART may assert
  DTR/RTS; the G04 wiring review must prevent interference with the PC–NUM
  link. One USB UART channel cannot establish direction; all records are
  `unknown` and no pairing is claimed.
* `Capture.list/1` reports manifests at the capture-root level only
  (pre-existing behaviour); per-capture subdirectories are imported by
  explicit manifest path, which is the admission path used here.
* The owner-reported "native ARM64 parser tests 8/8" is separate from this
  entry; the app's parser suite was not built for ARM in this session.
* G04/G05 remain open; Sprint 3B is still blocked on an admitted machine
  recording. D4/D6–D7 unchanged.

## 2026-12-31 · Recorder hardening (D37) and first physical bench attempts

Owner review of `d0636e1` (static inspection) raised two P1 and two P2
findings plus a resource-cleanup question. All were addressed with
failing-before regressions; **no machine access**; the adapter stayed
disconnected from the CNC and the XP PC throughout.

### Corrections (regressions added first)

* **P1 provenance**: CLI hardware recordings now default to
  `bench-recording` with a "DB9 disconnected from CNC … not machine
  evidence" source label. Field provenance requires
  `--field --plan-ref <approved G04 reference>`; the reference is recorded
  in `acquisition.json` (`approved_plan_ref`). The flag records a claim for
  review; it does not grant machine access. `--field` is incompatible with
  `--synthetic`. 6 CLI tests.
* **P1 storage errors**: every open/write/sync/close/re-read result in the
  session is checked. A failed storage operation preserves durable
  evidence, marks the manifest `closed: false` with a `storage_error` stop
  reason when writable, and returns `{:error, {:storage_error, …}}` —
  never a successful-finalize report. Regressions: unwritable output
  directory (`eacces` on open) and a mid-session sabotaged export path
  (raw preserved byte-exact, manifest marked unfinished).
* **P2 timing semantics**: `acquisition.json` timebase now states that
  `time_us` is **application receive time** (recorder read from the OS/UART
  buffer), not wire time; `resolution_us` is the clock unit, not wire-time
  precision; USB/buffering/read-timeout latency is unquantified. The
  manifest's `loss_indicators` carries the same caveat.
* **P2 Livebook loopback**: `recorder/bench/loopback.livmd` (generated by
  `bench/make_loopback_notebook.exs`, recorder sources embedded) runs the
  whole check in the Pi's Livebook UI: identity by serial, separate
  transmitter task, 548-byte payload, exact comparison, SHA-256, zero
  discontinuities, then host-admission instructions.
* **Cleanup review**: `Transport.UART.close/1` now closes the port **and**
  stops the GenServer started by `open/2` (tolerant of a dead pid), so
  repeated sessions do not leak processes. `Transport.Handle.close/1`
  closes the port only — the harness owns that GenServer and stops it
  (`bench/loopback.exs` updated accordingly).

### Suites

* `recorder/`: format check, warning-free compile, `mix test` —
  **34 tests, 0 failures** (was 24; +6 CLI, +4 session/storage).
* `app/`: `mix regression` — **247 tests, 0 failures**; application,
  dependencies and locks unchanged.

### Physical bench attempts (checklist items 1–2 done; 3–6 open)

* **Pi UTC vs host clock** (item 1): round-trip measurement, RTT 0.113 s;
  Pi offset from host midpoint **+0.035 s ± 0.057 s** — consistent within
  uncertainty (host assumed NTP-trusted). Output:
  `.private/reports/recorder-20261231/pi-clock-check.txt`.
* **Adapter identity** (item 2): re-confirmed on the Pi — `ttyUSB0`,
  FTDI FT232R, serial **BG00Y1S3**, VID 0x0403 / PID 0x6001.
* **Hardware loopback attempt 1** (items 3–5): executed remotely over SSH
  with the updated recorder (115200 8O1, 548-byte synthetic payload,
  transmitter separate). Result: **FAIL — loopback plug not fitted.**
  *[SUPERSEDED by D38: the setup description was wrong. The owner reports
  the NUM was powered, W35A1 was attached to the Waveshare and the XP
  serial port was disconnected; the 548-byte write went toward the
  controller. The "floating RX / plug not fitted" diagnosis is withdrawn.
  The timing facts below stand; the source of the 14 bytes is
  unidentified. See the D38 entry and
  `.private/reports/recorder-20261231/incident-note-20261231.md`.]*
  Received 14 bytes of a repeating noise pattern
  (`00 00 10 05 01 10 05 01 …`), first chunk at 15.5 ms — *before* the
  150 ms transmit — at irregular intervals: a floating RX line, not the
  payload. The session itself finalized cleanly (`duration_limit`,
  `closed: true`, 0 losses): the recorder correctly preserved what it saw
  without filtering. Diagnostic preserved at
  `.private/reports/recorder-20261231/loopback-attempt-1/`.
  **Next physical action: fit and verify the TX→RX (pins 2–3) loopback
  plug, then re-run `bench/loopback.livmd` or `bench/loopback.exs`.**
* Items 6–7 (admit the loopback capture; record results) remain open until
  a PASS exists. This entry records the attempt, not a validation.

### Limits

* A floating RX producing spurious bytes reinforces the G04 requirement:
  observation wiring must be technician-verified before any machine
  capture; the recorder never silently discards received bytes.
* The bench 115200 8O1 setting validates the adapter only; it is not
  evidence of CNC settings (D23 tiers unchanged). Single-channel data
  keeps direction `unknown`; no pairing implied.
* G04/G05 not advanced; Sprint 3B still blocked. D4/D6–D7 unchanged.

## 2026-12-31 · D38: attempt-1 record corrected, bench safeguards, offline searches

**Offline only** (no SSH, no serial, no transmission this session).
Supersedes the D37 loopback diagnosis; the original entries are marked,
not erased.

### Corrected circumstances (owner report)

During attempt 1 the NUM was powered, W35A1 was attached to the Waveshare
and the XP serial port was disconnected; the harness attempted a 548-byte
write toward the controller. Delivery/interpretation unknown; no
unexpected movement observed; successful calibration after XP restore.
Incident note with hash-preserved evidence and byte-level analysis:
`.private/reports/recorder-20261231/incident-note-20261231.md`. Originals
unchanged (SHA256SUMS written; working copy verified). The 14 bytes stay
source-unidentified; chunk 1 (+15.5 ms) preceded the *programmed* +150 ms
write; the actual write timestamp was unrecorded (harness gap, now fixed).
The incident is excluded from traffic analysis, loopback qualification,
pairing and G05. Technician review of the unintended transmission is a
blocking physical action before production use.

### Safeguards implemented (regressions first)

* Hardware-free default: `bench/loopback.exs`, `bench/transmitter.exs`
  and the regenerated `bench/loopback.livmd` require a **fresh single-use
  typed confirmation** after a physical checklist; opening/evaluating the
  notebook never arms the transmitter; non-interactive EOF aborts.
* `Session` gained an optional `on_ready` hook (after open, before first
  read); `bench/harness.ex` (outside `lib/`) starts the transmitter task
  only on that signal — never a timer — and aborts it on any session
  failure; `try/after` closes the port and stops the GenServer on every
  exit; a failed open never starts a transmitter.
* Shared pass criteria `ScmRecorder.BenchCheck.evaluate/1` (pure, in
  `lib/`, no transport): transmitter completed; session closed with
  `duration_limit`; 548 byte-exact bytes; **independently recomputed**
  SHA-256 match; zero gaps/losses. Host import stays a separate check.
* 9 new fake-transport regressions: unarmed run (zero opens/writes),
  stale confirmation, setup failure (process stopped, no write), failed
  session open aborts the pending transmitter, clean success,
  exact-bytes-then-crash = FAIL, gap = FAIL, hash mismatch = FAIL,
  readiness signal timing.

### Executed results

* `recorder/`: format check, warning-free compile, `mix test` —
  **43 tests, 0 failures** (34 + 9).
* `app/`: `mix regression` — **247 tests, 0 failures**; app sources,
  dependencies and locks untouched.
* `python3 -B tools/test_calibration.py -b` — **33 tests, OK**.
* Lockfile diffs vs `4ec507a`: `app/mix.lock`, `flake.lock`,
  `recorder/mix.lock` all unchanged.

### Offline searches (report: .private/reports/d38-20261231/evidence-searches.md)

* **W35A1**: absent from the corpus text and from every PDF text layer
  (SCM ×3, NUM ×18, Photo-atlas). NUM "W35" hits are %W35.x PLC words.
  Leads for photography: sheet 64/P36 (PC↔CNC crossover), sheet 1 index,
  sheets 63/89, and the W30SQx cable-schedule family (sheets 92–93) — the
  W35A1 schedule sheet is not yet in the corpus. No cabinet opening needed.
* **Existing traces (F01 local)**: negative — Portmon attach failed (Y16),
  no raw capture or successful PortSniffer test; XP extractions excluded
  serial tooling. The service contact/archive custodian must be asked.

### Gates

G02 package prepared (`.private/reports/d38-20261231/g02-review-package.md`)
with the tested commit, results, limits and an owner-decision slot —
**open until recorded**. G01 proposal drafted (programme number, segment
181 candidate, independent-verification questions) — open. G04/G05 not
advanced; Sprint 3B blocked; D4/D6–D7 unchanged.
