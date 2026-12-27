nerveSCM — Sprint 3 readiness review
Reviewed: GitHub ZIP nerveSCM-main.zip, archive commit marker 9f1bbb09cb6a278f8e910ff06a4e153981f4e62b · 26 December 2026
Method: independent static review of application code, configuration, locks, tests and decision/verification logs. The ZIP passed its integrity check. No code was changed, no legacy program was executed, and no machine was contacted.
Verdict
Conditional GO for Sprint 3A: capture-ingestion hardening, offline analysis and preparation of an independently reviewed observation plan. NO-GO for treating real data as validated machine observations, replacing PanelMac, or implementing live transport/control.

The project has a solid Sprint 2 prototype. Do not redesign it or spend another sprint polishing the UI. Fix the data-integrity issues below first, then use an authorized real recording to test the protocol hypotheses. This is a software readiness review, not a CNC safety or commissioning assessment.
What was independently checked
Area	Assessment
Archive	ZIP intact; code, docs and both dependency locks present; no Git history or workflow definitions supplied
Architecture	Pure parser/reducer, OTP replay sessions and Phoenix LiveView remain separated; link events do not feed current observations
Fixtures	4 JSON fixture files; existing examples SHA-256 ba12dc592b8add7a166e09f84fcaf94ee02d842f04ed5523ef30c2f8167467b9 matches the documented hash prefix; committed streams labelled synthetic/derived
Scope	No CNC transport implementation found in the reviewed code; local endpoint binds 127.0.0.1:4100 in dev, disabled under test
Testing	97 test declarations across 9 suites, matching the developer's reported 97 tests / 0 failures; no explicit skips found in the scan
Reproducibility	Nixpkgs revision cdaea047fcab9e534ffff5011e32872ec500665d and Mix dependencies locked. The supplied verification log reports successful x86_64 smoke check, compilation and test run
D5/D8/D10/D12	Recovery metadata added, session-aware withdrawal implemented, replay Observer implemented, photo limitation acknowledged; refinements below still needed
Privacy	Private research is absent from the archive, and docs/ is ignored except decisions and verification. Full Git history and all original evidence were not included
Runtime limitation: this review environment has no Nix, Elixir, Mix or Erlang executable. The reported tests and live endpoint results are the development host's results, not independently rerun. No native ARM build or real browser demonstration was performed here. The underlying machine protocol still has no measured validation.
Blocking findings
Paths and line references are relative to the extracted repository and refer to this snapshot. P0 means fix before relying on real-capture replay results; P1 means fix before evidence-based protocol interpretation or state promotion. They are data-integrity priorities, not claims that the offline application presently controls equipment.
R1 — P0: a gap can be bridged into a false frame
Where: app/lib/scm_record/replay.ex:95–125.

When record.gap is true, the code emits the gap event but returns the unchanged link_states. A partial link frame remains buffered and can be completed using bytes received after a recording loss/disconnection. A gap must end a contiguous capture segment, not merely stale displayed state.

Regression: take the two halves of the existing stream-link.json synthetic frame, insert a gap between them and replay. The code path currently permits a complete frame across the gap. After the fix, the earlier buffer must be finalized as incomplete/discontinuous, subsequent bytes must start a new segment, and no frame may span it. Preserve valid direction-relative offsets and raw bytes before and after the gap. Unknown-scope gaps must invalidate all affected parsers and pending correlations. Unknown direction must not silently concatenate traffic from possibly different channels.
R2 — P0: structurally impossible candidate can pass the trust gate
Where: app/lib/scm_record/protocol/link.ex:162–170, 336–398.

The frame status only checks declared length against actual body length. split_header/1 recognizes a body shorter than six bytes as undersized, but that is merely a detail, not a gate condition. For example, an empty body with a matching declared length and BCC can be classified as complete and accepted by frame_trusted?/1.

Fix: separate closure, candidate structural validity and checksum match. An unsupported/undersized header must never be eligible for application interpretation. Rename or document the gate clearly as candidate eligibility, not trust in a real machine. Record recovery-tainted status on recovered candidates, not only on damage events. Keep recovered/ambiguous frames out of qualified observations until independently corroborated.

Regression: empty and 1–5-byte bodies with self-consistent BCC must be ineligible; a valid candidate following damage must carry recovery provenance; incorrect length or BCC remains visible and excluded.
R3 — P0: emission order and buffering break the forensic guarantees
Where: app/lib/scm_record/protocol/link.ex:73–82, 194–218, 336–360, 406–430, 471–489.
- In push/2, events ++ acc followed by reversing the entire accumulator reverses multiple events returned by one byte consumer. For synthetic input AA 06, noise followed by the control byte is emitted in the opposite order. The existing chunk-invariance test does not assert absolute order for this case.
- Unclassified noise grows indefinitely until a delimiter or finalization; the frame limit does not limit noise.
- The final BCC append completes the frame without rechecking the configured size bound.
Regression: before/after any chunk partition, events have ascending non-overlapping offsets and reconstruct the exact byte stream; long unclassified runs have bounded memory and deterministic flush behavior; every parser mode obeys documented frame/noise bounds, including the last byte. Preserve evidence via offsets and references to immutable raw sources if full raw material is kept outside the parser.
R4 — P0: recording importer lacks a strict real-capture contract
Where: app/lib/scm_record/replay.ex:50–75, 232–265, app/lib/scm_record/replay/record.ex:63–86, 96–138, 182–205.
- Any integer schema version is accepted; a non-map record can crash at Record.new/1.
- Missing session identity silently becomes nil; source IDs need not be unique, source provenance and gap fields are not strictly validated.
- A gap record can carry payload that the replay loop subsequently ignores.
- The entire JSON file is read and decoded before limits; hex is converted through a potentially large integer before enforcing the payload bound.
Fix: define a versioned import schema and enforce limits before expensive conversions/loading. Require validated capture identity and record identity for real data; explicitly handle/forbid payload on gap markers, duplicates, incompatible versions, malformed records, bad metadata and oversized files. For recorded data distinguish acquisition settings from inferred settings, distinguish unknown direction/time from measured direction/time, and preserve the original raw file unchanged. Add regression tests for rejected inputs with actionable errors, without crashing a replay process. An intentionally limited small-capture importer is acceptable for the first empirical sprint if limits are clear.
R5 — P1: frame attribution and BCC statistics are not reliable enough for real evidence
Where: app/lib/scm_record/replay.ex:116–140, app/lib/scm_record_web/observer_live.ex:216–236, app/lib/scm_record/protocol/link.ex:130–148.

A frame spanning several records is tagged only with the record that completes it; the UI presents that record's source and time as the frame attribution. At end-of-stream, trailing events are appended in direction order, not original time order. This can confuse actual capture position with parser emission position.

The BCC counters are over all closed frame candidates, including length-invalid and undersized frames. The “distinguishing” count means residues differ, including when neither hypothesis passes. This is useful raw diagnostics, but not a sufficient set of qualifying observations for choosing the installed BCC rule.

Fix: provide source spans (capture ID, segment, direction, start/end offsets, contributing record IDs, time ranges or unknown time), distinguish event emission order from capture-time order, and expose separate all-candidate versus qualifying-candidate statistics. For qualifying candidates count mod-250-only, mod-256-only, both and neither, and report excluded/recovered/ambiguous candidates separately. Never silently pick a winner.
R6 — P1: application/state evidence gates need tightening
Where: app/lib/scm_record/protocol/application.ex:112–153, 160–215, 253–274, app/lib/scm_record/replay.ex:180–227, app/lib/scm_record/state.ex:139–183, 251–283.
- The negative-answer branch is decoded but never mapped by observation_target/1 into a state event. Direct state-reducer tests therefore do not establish end-to-end negative invalidation.
- Any supplied context map can be called correlated; application decoding does not itself establish wire request/reply association, direction, integrity or the origin of the context.
- A one-byte prefix of a known reply may be classified as unsupported rather than incomplete. A single-word reply with unexpected trailing bytes still produces a displayable value.
- Gap quality changes are scoped by session, but note_gap/2 appends the affected-session note to all observations; note_current/3 also does not verify session.
- The state maps are keyed by field alone, so observations of the same field from multiple communication sessions cannot coexist in a combined reducer; the existing per-session Observer isolates this in ordinary use.
- The documented ScmRecord.observe(decoded_events) path calls Replay.to_state_events/1 without the session identity (app/lib/scm_record.ex:58–69), unlike the path-based API and Observer. Require session-aware provenance consistently.
Fix: never equate a manual context or user-supplied annotation with verified observed correlation. Keep raw link candidates diagnostic in Sprint 3A. For actual application decoding, model candidate versus verified context independently and require trace-backed request/reply pairing evidence. Resolve negative, truncated, unexpected trailing-data and provenance behavior with end-to-end tests, retaining last-known values separately. Define whether same-key multi-session state is supported; if so namespace by session, otherwise constrain reducer inputs. Do not add a link→state promotion shortcut.
Additional work before scaling captures
Issue	Recommended action
Replay scaling (observer/session.ex:54–63, observer/snapshot.ex:35–56, observer_live.ex:159–163, 548–562)	Whole streams and every timeline row are held/rendered in memory; every cursor movement refolds state. Begin with explicit file/record/event/session limits and paginated rows; only optimize further based on measured needs.
Recorded versus synthetic mode (scm_record_web/fixtures.ex:38–54, observer_live.ex:376–412)	The selector accepts any valid stream, including recorded, despite saying synthetic only. Enforce synthetic-only fixtures and introduce a distinct, explicit private recorded-analysis source; label origin throughout.
Confidentiality	Keep raw captures in a dedicated ignored private directory, not test/fixtures, log output or CI artifacts. Review staged files. Use hashes and pseudonymous capture IDs; do not copy private machining designs into Git.
Documentation	Root README and AGENTS still describe an empty Sprint 1 project and the unused private research layout. Revise them to the actual project and capture rules. Clarify superseded Sprint 1 statements in decisions/verification.
Reproducibility	The developer installed a compatible Hex version outside the repo. Record or pin that bootstrap dependency, validate a clean setup, and add an offline synthetic regression CI/test command. Nix flake check currently checks only the toolchain.
UI / ARM	Manually verify actual browser interactivity on NixOS; run native aarch64 tests later before Pi integration. No need to gate desktop offline capture analysis on the Pi build.
Proposed Sprint 3
3A — Hardening and private import (start now)
1. Fix R1–R4, and regression-test their exact scenarios before processing real recordings.
2. Implement the R5 source-span/diagnostic distinctions and R6 context gate so inference is traceable. Keep application correlation explicitly provisional.
3. Add a private capture manifest and read-only import path. A manifest should identify the capture session, raw-source hash, measured and configured line settings (clearly distinguished), acquisition tool/version, direction-channel mapping, timebase/resolution, framing/parity or loss indicators where available, and separately timestamped operator observations with privacy-safe identifiers. Unknown fields remain unknown. Retain the original recording; derived exports identify transformation and source.
4. Add capture-size/event bounds and paginated diagnostics. Update README, AGENTS, decisions and verification. Verify no real captures or private assets are staged.
5. On the NixOS host, rerun the full suite with the locked environment; report actual results, a commit reference and failures/limitations. Run a local browser smoke test.
3B — Empirical analysis (after hardening)
Prepare the recording plan in parallel, with the owner's explicit approval and an experienced CNC technician's review of the installed connection and acquisition method. Obtain any existing NUM firmware/options and parameter backup (P110/P111, relevant P98), verify machine drawings against the installed system, and prefer authorized existing recordings if available. Preserve the existing PC/PanelMac and machine safety functions. This sprint does not authorize transmitting requests, changing CNC settings, attaching equipment to an unverified interface or reproducing production jobs.

Import a small authorized recording offline. Start by measuring evidence quality and identifying gaps, timing/direction uncertainty, framing candidates, candidate roles/addresses and checksum results. Correlate with independently documented operator observations only where evidence permits. Keep multiple hypotheses open unless qualifying recorded evidence resolves them. Save a private analysis report with exact source locators, counts, exceptions, and reproducible conclusions.
Exit gate
- All blocking regressions pass on a clean locked development setup.
- A recording can be loaded with no mutation of the raw source, no loss/duplication of supplied bytes, explicit reporting of recording losses and no constructed frame crossing a gap.
- Diagnostic statistics are reproducible and include eligibility/exclusion reasons.
- Every interpreted claim can be traced to source bytes and explicit assumptions; no generic reply becomes a confirmed state value without correlation.
- Test data and real captures remain separated and private.
- At least one real authorized recording has been analyzed, OR the sprint is explicitly blocked on capture availability. Do not call the protocol validated based on simulated streams.
- No live CNC transport, machine commands or production replacement is included. Hardware integration remains a later, separately approved phase.
Handoff instruction
Keep the existing Elixir/Phoenix architecture. Do not rewrite the application. Start Sprint 3A with targeted regression tests for R1–R6 and make small, reviewable commits. Add the capture importer, provenance and summary improvements under the existing offline replay boundary. Keep D4 and D6–D7 unresolved until empirical evidence justifies a documented conclusion. Update the decisions and verification logs, and hand back the new commit, test output and remaining blockers. Do not start Sprint 3B until the observation plan is approved and evidence is available.
