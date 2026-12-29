# SCM Record 132 TV implementation roadmap

**29 December 2026 · Next decision: review Sprint 3A, 3A.1 and the calibration notebook.**
The Elixir/Phoenix application replays data offline. The separate Linux
notebook records operator observations and optional Windows host counters.
**Sprint 3B is blocked:** there is no authorized timestamped recording of
the serial bytes. The wire protocol and machine state remain unverified.

## What has shipped for review

Test counts are historical suite totals at each milestone. Review status
is separate from test results. See the [decision log](docs/decisions.md)
and [verification log](docs/verification.md) for supporting evidence.

| Milestone | Status | Implementation and evidence |
|---|---|---|
| Sprint 1 · D1–D12 | Reviewed, amendments applied | Replay, candidate link and application decoders, session-scoped state, synthetic fixtures. `7379bd9` · 74 tests. |
| Sprint 2 · D13–D14 | Reviewed baseline | Supervised replay sessions and loopback LiveView with deterministic cursor controls. `9f1bbb0` · 97 tests. |
| Sprint 3A · D15–D22 | Implemented; owner review pending | [R1–R6](sprint3_readiness_review.md) addressed with regressions. Bounded import, private manifests, source spans, gap isolation, candidate eligibility, correlation and session checks. `10a2b7a` · 151 tests. |
| Sprint 3A continuation · D23–D26 | Implemented; owner review pending | Separate configured, software-reported and electrically measured settings. Host counter epochs and private evidence consolidation. `e3d573c` · 174 tests. |
| Host documentation · D27–D28 | Recorded separately | Reviewed existing host files and a dated parameter backup. The backup's currency is unknown. `f65d83d`, `ba38d0c`. |
| Sprint 3A.1 · D29 | Implemented; owner review pending | Ranked channel hypotheses, anchored the private import directory and required independent measurement evidence. `086d532` · 179 tests. |
| Calibration notebook · D30 | Ready for review | Separate keyboard journal and bounded XP counter sampling. One short operator-marked run reviewed offline. 14 standalone synthetic tests. |

The manufacturer-tool link is the leading **channel hypothesis**. The
available documents do not establish its wire format. UNI-TELWAY framing
and UNI-TE services remain candidates. The host journal showed no increase
in cumulative errors, and activity ranges overlapped before and during the
marked window. A traffic threshold cannot establish calibration state.

## Review this update

From the repository root, use the [locked development environment](README.md#development-environment).
These checks use synthetic data and require no XP account, serial access
or owner files:

```sh
git diff --stat 086d532..HEAD
nix develop
cd app
mix regression
python3 -B ../tools/test_calibration.py -b
```

- [ ] Review the [journal](tools/calibration.py), [host adapter](tools/host_counters.py)
  and [tests](tools/test_calibration.py). Verify local-only defaults, explicit
  opt-in, failure handling even on exit code zero, cleanup, and private output.
- [ ] Check the [R1–R6 regression mapping](docs/verification.md#r1r6-regression-mapping),
  [capture tests](app/test/scm_record/capture_test.exs) and
  [field diagnostics tests](app/test/scm_record/field_diagnostics_test.exs).
  Confirm host metadata cannot enter replay or count as a wire measurement.
- [ ] Record review findings and owner disposition. Reproduce the locked
  setup from a clean checkout and manually check browser interaction on the
  local replay viewer. Prior HTTP and LiveView tests do not cover a real browser.

The Git checkout contains only the sanitized field findings. The raw journals,
operator material and derived reports stay in `.private/`. Any further host
observation needs its own review. The full sampling duration and XP load
remain unverified. A future approved comparison should include a longer
baseline and several complete intervals after the completion marker.

## Sprint 3B · Evidence required before starting

- [ ] Document an observation plan covering the installed connection, evidence
  source, timing, direction, possible loss, privacy, and stop conditions.
  Obtain explicit owner approval and an experienced CNC technician's review.
- [ ] Obtain one small, authorized serial recording, preferably an existing
  one, with the original bytes and [capture manifest](README.md#real-recordings-capture-rules).
  Keep the original unchanged and the derived replay traceable to it.
  Host counter journals cannot substitute for this recording.

In parallel, seek an attributable current parameter backup, firmware/options
identification and vendor documentation of the tool link. Reconcile drawings
and remaining photographs before changing any input labels. These gaps
limit what can be inferred from a future recording.

### Exit criteria for offline analysis

- [ ] Verify raw size and hash before and after import. Account for all
  supplied bytes exactly once, preserve reported losses and show that no
  reconstructed frame crosses a gap.
- [ ] Report timing and direction uncertainty, framing, roles, addresses,
  and both checksum candidates (D4). Include sample counts, qualifying
  evidence, exclusions and counterexamples.
- [ ] Trace every interpreted value to source spans and documented
  request/reply evidence. Keep byte order, application context and status
  semantics (D6–D7) open wherever the recording cannot distinguish them.
- [ ] Deliver a reproducible private report, sanitized conclusions and
  synthetic regressions for any fixes. Record inconclusive results explicitly.

## Sprint 4 · Deferred feasibility work

Verify the locked build and offline suite on native aarch64 before evaluating
Pi packaging. Hardware work requires a separately approved plan and a
qualified CNC engineer's validation. This roadmap authorizes no live CNC
transport, control changes, replacement operator panel or production deployment.
