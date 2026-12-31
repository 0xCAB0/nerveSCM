# SCM Record 132 TV implementation roadmap

**30 December 2026 · Tasks S01–S04 of the independent review of
`4f22053`, the residual findings V8–V11 of the follow-up review of
`1d5a01c`, and the owner-authorized notebook repairs S05–S06 (V5–V7) are
executed offline (D31, D32, D33). Owner acceptance (G02) is still open.
Sprint 3B is blocked:** there is no authorized timestamped recording of the serial bytes,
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
| Calibration notebook · D30 | Repaired (D33); owner review pending | Separate keyboard journal and bounded XP counter sampling. One short operator-marked run reviewed offline. `4f22053` · 14 standalone tests. |
| Review tasks S01–S04 · D31 | Implemented; owner review pending | Evidence admission, recorded pairing, one measurement policy and a failing-closed storage boundary. `d58b352`, `8be3abb`, `ff140cb` · 224 tests, 44 browser checks. |
| Residual findings V8–V11 · D32 | Implemented; owner review pending | Global loss scope, an admission-to-qualification path, non-message pairing rules and containment-before-read with single-read digest binding. `1c05247` · 247 tests, 44 browser checks. |
| Notebook repairs S05–S06 · D33 | Implemented; owner review pending | Committed-sample accounting, a read-only journal verifier, Active/instance/rate qualification and error-gap/query-bound visibility. `93c6439` · 33 notebook tests. |
| Receive-only recorder · D36 | Implemented; bench-only, owner review pending | Standalone `recorder/` project outside `app/`: FTDI-serial selection, no transmit API, monotonic µs + separate UTC, zero-byte losses, bounded capture, SHA-256, admission-compatible exports (verified incl. a Pi-generated capture under Nerves). 24 recorder tests; app suite unchanged at 247. G04/G05 not advanced. |
| Recorder hardening · D37 | Implemented; owner review pending | Owner-review findings fixed with regressions: bench-only default provenance + explicit `--field --plan-ref` workflow, checked storage operations (failures never report success), application-receive-time semantics, Livebook loopback notebook, GenServer cleanup. 34 recorder tests. Pi clock checked (+0.035 s ± 0.057 s vs host). Attempt-1 diagnosis superseded by D38. |
| Record correction + bench safeguards · D38 | Implemented; owner review pending | Attempt 1 was machine-connected (NUM powered, W35A1 attached, XP disconnected; 548-byte write attempted, delivery unknown) — D37 diagnosis withdrawn, incident note + hash-preserved evidence, technician review required. Hardware-free bench default, fresh single-use confirmation, readiness-synced transmitter, abort-on-failure, shared pass criteria. 43 recorder tests. W35A1 absent from corpus (sheet 64/P36 + cable-schedule leads); no existing trace on disk (F01 → service contact). G02 package + G01 proposal prepared; gates open. |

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
| V8–V11 · Residual findings of the follow-up review of `1d5a01c` (D32) | Done · `1c05247` | Unproven loss scope is global (admission rejects directional gaps; recorded gaps close every parser); `Capture.Qualification` gates replay and excludes uncertain records; gaps and empty payloads never pair; containment precedes every read, listing reports candidates only, and the export digest binds the single parsed read. 21 regressions failed first. |
| S05 · Verifiable journal completion (V5) | Done · `93c6439` | Committed-sample accounting with a preserved, marked partial attempt; read-only `tools/verify_journal.py` checks schema, files, hashes, cardinality, raw-to-row equality, continuity, timing, rates, CSV and termination. 10 regressions failed first. |
| S06 · Qualify host counters and uncertainty (V6–V7) | Done · `93c6439` | Active validated and rate-gated; run-relative instance policy with optional approved-plan expectation; error-evidence gaps marked; query bounds recorded; recorder failure modes covered. 9 regressions failed first. |
| S07–S09 · Account for, compare and validate a recording | Blocked | Requires an admitted recording (G05). |
| S10–S13 · Native build, candidate, pilot scoring, replacement design | Deferred | Separately approved bench and scope; no live CNC access follows from this roadmap. |

## Next steps

Solid green: done and committed. Amber: open software work. Blue: owner /
site decisions and evidence. Grey: deferred, separately approved. Dashed
edges are prerequisites, not authorizations — no step grants live CNC access.

```mermaid
flowchart TD
    subgraph done["Done · committed on main"]
        S01["S01 reproduce + browser<br/>44 checks · de7c4a8"]
        S02["S02 evidence admission<br/>d58b352 · V8/V9 at 1c05247"]
        S03["S03 recorded pairing<br/>8be3abb · V10 at 1c05247"]
        S04["S04 boundaries<br/>ff140cb · V11 at 1c05247"]
    end

    S01 --> G02["G02 owner disposition<br/>3A / 3A.1 / D30 / D31 / D32 / D33 · one SHA"]
    S02 --> G02
    S03 --> G02
    S04 --> G02

    subgraph parallel["In parallel · no new machine access"]
        G01["G01 name the first useful field<br/>owner + operator"]
        F01["F01 locate an existing recording<br/>site lead + SCM / NUM"]
        F02["F02 current controller records<br/>CNC technician"]
        F03["F03 labels vs drawings<br/>technician + operator"]
        F04["F04 review temporary XP access<br/>site IT + owner"]
        S05["S05 verifiable journal completion<br/>V5 · 93c6439"]
        S06["S06 qualify host counters<br/>V6–V7 · 93c6439"]
    end

    S05 --> G03["G03 more host data?<br/>owner + technician"]
    S06 --> G03
    F04 -.-> G03

    F01 --> G04["G04 approve observation plan<br/>owner + CNC technician"]
    F02 -.-> G04
    G04 --> F05["F05 deliver sealed original trace<br/>custodian + engineer"]
    F05 --> G05["G05 admit the trace to 3B<br/>owner + reviewer"]
    G02 -.-> S07
    G05 --> S07["S07 account for the recording"]
    S07 --> S08["S08 compare wire interpretations<br/>D4 kept open"]
    S08 --> S09["S09 validate proposed fields<br/>held-out material"]
    G01 -.-> S09
    F02 -.-> G06
    F03 -.-> G06
    S09 --> G06["G06 approve supported fields<br/>reviewer + operator"]

    subgraph later["Sprint 4+ · separately approved bench and scope"]
        F06["F06 inventory disconnected Pi bench"]
        S10["S10 native aarch64 suite"]
        S11["S11 read-only candidate image"]
        F07["F07 isolation design review"]
        G07["G07 disconnected acceptance + rollback"]
        G08["G08 approve limited site pilot"]
        F08["F08 independent pilot observations"]
        S12["S12 score the pilot"]
        G09["G09 release a named version"]
        G10["G10 first operating review"]
    end

    S01 -.-> S10
    F06 --> S10 --> S11
    G06 -.-> S11
    F07 -.-> G07
    S11 --> G07 --> G08 --> F08 --> S12 --> G09 --> G10

    subgraph separate["Separate program · never implied by monitoring"]
        G11["G11 replacement assessment"] --> S13["S13 supported replacement design"] --> F09["F09 cutover plan + safety validation"]
    end

    classDef doneNode fill:#d3f9d8,stroke:#2b8a3e,color:#000
    classDef openNode fill:#fff3bf,stroke:#e67700,color:#000
    classDef decisionNode fill:#d0ebff,stroke:#1971c2,color:#000
    classDef deferredNode fill:#e9ecef,stroke:#868e96,color:#000
    class S01,S02,S03,S04,S05,S06 doneNode
    class S07,S08,S09 openNode
    class G01,G02,G03,G04,G05,G06,F01,F02,F03,F04,F05 decisionNode
    class F06,S10,S11,F07,G07,G08,F08,S12,G09,G10,G11,S13,F09 deferredNode
```

The critical path to Sprint 3B is **F01 → G04 → F05 → G05** (evidence), with
**G02** (software disposition) required before S07. If no original timed
bytes exist, the search closes with a documented negative result and 3B
stays on hold — another calibration or WMI run cannot substitute.

## Review this update

From the repository root, using the [locked development environment](README.md#development-environment).
These checks use synthetic data and need no XP account, serial access or
owner files:

```sh
git diff --stat 1d5a01c..HEAD
nix develop
cd app
mix regression                              # 247 tests
python3 -B ../tools/test_calibration.py -b   # 33 tests
node ../tools/s01_browser_check.mjs "$PWD"   # 44 checks; needs host chromium + node
python3 ../tools/verify_journal.py <journal-dir>   # read-only journal verifier
```

- [ ] Review [evidence admission](app/lib/scm_record/capture/evidence.ex) and
  its [regressions](app/test/scm_record/capture_evidence_test.exs): empty,
  unrelated, altered, duplicated, reordered, unaccounted and gap-spanning
  exports must all fail; host journals must stay a different class; a gap
  may not claim a direction without a verified channel contract (V8), and
  overlapping uncertain ranges count once (V9).
- [ ] Review the [qualification path](app/lib/scm_record/capture/qualification.ex)
  and its [regressions](app/test/scm_record/capture_qualification_test.exs):
  excluded records never become current, never pair, and break continuity;
  the diagnostic view stays intact (V9).
- [ ] Review the [pairing resolver](app/lib/scm_record/replay/pairing.ex) and
  its [regressions](app/test/scm_record/pairing_test.exs): a label is never
  correlation, an unvalidated reply must not revive a value, and gaps or
  empty payloads are never endpoints (V10). Resolution is structural, not
  field qualification.
- [ ] Review the [shared policy](app/lib/scm_record/capture/provenance.ex),
  the [boundary regressions](app/test/scm_record/boundary_test.exs) and the
  [R1–R6 mapping](docs/verification.md#r1r6-regression-mapping): containment
  precedes every read, listing reports candidates only, and the export
  digest binds the single parsed read (V11).
- [ ] Review the [journal verifier](tools/verify_journal.py) and the
  [notebook regressions](tools/test_calibration.py): a snapshot counts only
  when fully durable, partial material is preserved and marked, Active and
  instance policy gate rates, and error gaps are never dated (V5–V7, D33).
- [ ] Record findings and owner disposition (G02) against one SHA.

Known limits of this update: raw verification is bounded, not streamed (the
library keeps its no-open-handle guard); measurement independence is checked
by identifier, so a reviewer must still confirm that two identifiers denote
different instruments; the browser check drives headless Chromium, not a
human operator; qualification and pairing are structural, not semantic — no
field is validated before S07–S09; the journal verifier certifies structure,
not calibration, and does not certify pre-D33 journals; the notebook lock is
per capture parent, not cross-laptop.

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
