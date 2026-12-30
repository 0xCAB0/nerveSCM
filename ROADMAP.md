# SCM Record 132 TV implementation roadmap

**30 December 2026 · Tasks S01–S04 of the independent review of
`4f22053` (30 Dec, kept with the owner's material, not in Git) are executed
offline. Owner acceptance (G02) is still open. Sprint 3B is
blocked:** there is no authorized timestamped recording of the serial bytes,
so the wire protocol and machine state remain unverified.

The Elixir/Phoenix application replays data offline. The separate Linux
notebook records operator observations and optional Windows host counters.
Neither is connected to a machine.

## Completed milestones

Test counts are historical suite totals at each milestone; review status is
separate from test results. See the [decision log](docs/decisions.md) and
[verification log](docs/verification.md).

| Milestone | Status | Implementation and evidence |
|---|---|---|
| Sprint 1 · D1–D12 | Reviewed, amendments applied | Replay, candidate link and application decoders, session-scoped state, synthetic fixtures. `7379bd9` · 74 tests. |
| Sprint 2 · D13–D14 | Reviewed baseline | Supervised replay sessions and loopback LiveView with deterministic cursor controls. `9f1bbb0` · 97 tests. |
| Sprint 3A · D15–D22 | Implemented; owner review pending | [R1–R6](sprint3_readiness_review.md) addressed with regressions. Bounded import, private manifests, source spans, gap isolation, candidate eligibility, correlation and session checks. `10a2b7a` · 151 tests. |
| Sprint 3A continuation · D23–D26 | Implemented; owner review pending | Separate configured, software-reported and electrically measured settings. Host counter epochs and private evidence consolidation. `e3d573c` · 174 tests. |
| Host documentation · D27–D28 | Recorded separately | Reviewed existing host files and a dated parameter backup. The backup's currency is unknown. `f65d83d`, `ba38d0c`. |
| Sprint 3A.1 · D29 | Implemented; owner review pending | Ranked channel hypotheses, anchored the private import directory and required independent measurement evidence. `086d532` · 179 tests. |
| Calibration notebook · D30 | Implemented; owner review pending | Separate keyboard journal and bounded XP counter sampling. One short operator-marked run reviewed offline. `4f22053` · 14 standalone tests. |
| Review tasks S01–S04 · D31 | Implemented; owner review pending | Evidence admission, recorded pairing, one measurement policy and a failing-closed storage boundary. `d58b352`, `8be3abb`, `ff140cb` · 224 tests, 44 browser checks. |

The manufacturer-tool link is the leading **channel hypothesis**; its wire
format is undocumented. UNI-TELWAY framing and UNI-TE services remain
candidates. The host journal showed no increase in cumulative errors and
overlapping activity ranges, so traffic volume cannot identify calibration.

## Independent review tasks (30 December 2026)

| Task | Status | Result |
|---|---|---|
| S01 · Reproduce `4f22053` and check the browser | Done | Clean locked x86_64 build of `4f22053` and of the fixed code: both suites green, locks unchanged. Real headless Chromium on loopback: 44 checks (banner, synthetic-only list, cursor, withdrawal, gap, stale, last-known, two sessions, disconnect/reconnect). |
| S02 · Validate the raw bytes behind replay (V1) | Done · `d58b352` | Versioned evidence map binds raw and derived digests, transform version, spans, channels, times and losses; every raw byte accounted once; raw rechecked at the end. 17 regressions failed first. |
| S03 · Verify recorded request/reply pairs (V2) | Done · `8be3abb` | Capture-level resolver: earlier, unreused, compatible request in the same uninterrupted session with evidenced directions and eligible link evidence. 12 regressions failed first. |
| S04 · Measurement and storage boundaries (V3–V4) | Done · `ff140cb` | One shared measured-provenance policy; legacy documents downgrade instead of gaining measured status. Root discovery fails clearly; absolute approved root; no path or symlink escape; bounded raw reads. 13 regressions failed first. |
| S05 · Verifiable journal completion (V5) | Open | Committed-sample accounting and an offline journal verifier for the Python notebook. |
| S06 · Qualify host counters and uncertainty (V6–V7) | Open | `Active` and instance qualification, missing-error policy, query bounds and indeterminate intervals. |
| S07–S09 · Account for, compare and validate a recording | Blocked | Requires an admitted recording (G05). |
| S10–S13 · Native build, candidate, pilot scoring, replacement design | Deferred | Separately approved bench and scope; no live CNC access follows from this roadmap. |

## Review this update

From the repository root, using the [locked development environment](README.md#development-environment).
These checks use synthetic data and need no XP account, serial access or
owner files:

```sh
git diff --stat 4f22053..HEAD
nix develop
cd app
mix regression                              # 224 tests
python3 -B ../tools/test_calibration.py -b   # 14 tests
node ../tools/s01_browser_check.mjs "$PWD"   # 44 checks; needs host chromium + node
```

- [ ] Review [evidence admission](app/lib/scm_record/capture/evidence.ex) and
  its [regressions](app/test/scm_record/capture_evidence_test.exs): empty,
  unrelated, altered, duplicated, reordered, unaccounted and gap-spanning
  exports must all fail, and host journals must stay a different class.
- [ ] Review the [pairing resolver](app/lib/scm_record/replay/pairing.ex) and
  its [regressions](app/test/scm_record/pairing_test.exs): a label is never
  correlation, and an unvalidated reply must not revive a value.
- [ ] Review the [shared policy](app/lib/scm_record/capture/provenance.ex),
  the [boundary regressions](app/test/scm_record/boundary_test.exs) and the
  [R1–R6 mapping](docs/verification.md#r1r6-regression-mapping).
- [ ] Record findings and owner disposition (G02) against one SHA.

Known limits of this update: raw verification is bounded, not streamed (the
library keeps its no-open-handle guard); measurement independence is checked
by identifier, so a reviewer must still confirm that two identifiers denote
different instruments; the browser check drives headless Chromium, not a
human operator; the notebook findings V5–V7 are untouched.

## Open decisions (owner, technician, reviewer)

- **G01** — name the smallest useful display: fields, operator decision,
  ground truth, update/expiry limits and acceptable error. No field has
  passed that test yet.
- **G02** — record the 3A / 3A.1 / D30 / D31 disposition with test results,
  open limits and a named reviewer against one SHA.
- **G03** — decide whether more host counter data is worth collecting
  (after S05, S06). WMI never unlocks Sprint 3B.
- **F01–F04** — site work: locate an existing authorized recording, obtain
  attributable current controller records, reconcile labels and drawings,
  review the temporary XP access. No new machine query is authorized here.

## Sprint 3B · Evidence required before starting

- [ ] **G04** — an observation plan covering the installed connection,
  evidence source, timing, direction, loss, privacy, custody and stop
  conditions, with explicit owner approval and an experienced CNC
  technician's review.
- [ ] **F05 / G05** — one small, authorized serial recording with original
  bytes, clock and resolution, channel evidence, byte count, source hash,
  tool version and a [capture manifest](README.md#real-recordings-capture-rules),
  admitted for offline analysis. A host counter journal fails this gate.

### Exit criteria for offline analysis

- [ ] Verify raw size and hash before and after import; account for all
  supplied bytes exactly once through the evidence map; preserve reported
  losses; show that no reconstructed frame crosses a gap.
- [ ] Report timing and direction uncertainty, framing, roles, addresses
  and both checksum candidates (D4), with denominators, exclusions and
  counterexamples.
- [ ] Trace every interpreted value to source spans and a resolved
  request/reply pair. Keep byte order, application context and status
  semantics (D6–D7) open wherever the recording cannot distinguish them.
- [ ] Deliver a reproducible private report, sanitized conclusions and
  synthetic regressions for any fixes. Record inconclusive results explicitly.

## Sprint 4 · Deferred feasibility work

Verify the locked build and offline suite on native aarch64 (S10) before
evaluating Pi packaging. Hardware work requires a separately approved plan
and a qualified CNC engineer's validation. This roadmap authorizes no live
CNC transport, control changes, replacement operator panel or production
deployment.
