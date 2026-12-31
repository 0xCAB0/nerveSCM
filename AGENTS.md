# Agent instructions — SCM Record 132 TV

Start with the root README.md, then [ROADMAP.md](ROADMAP.md) for the current
status and the next decision. This is an **implemented** offline-only
Elixir/Phoenix project for a specific woodworking CNC: an SCM Record 132 TV
with a NUM Power 1040W. Sprints 1–2 are reviewed; Sprint 3A, 3A.1 (D29), the
calibration notebook (D30), the review tasks S01–S04 (D31), the follow-up
review's residual findings V8–V11 (D32) and the owner-authorized notebook
repairs S05–S06 (D33) are implemented and await owner
review (G02). The pure engine lives in `app/lib/scm_record/`,
the replay-only LiveView in `app/lib/scm_record_web/`, and the standalone
field tools in `tools/`, and the standalone receive-only recorder
(bench-only, D36) in `recorder/`.

All private owner material lives under `.private/` only (decision D26,
supersedes D1's location choice): the research corpus `.private/docs/`
(evidence package, Schneider documents, SCM/Xilog setup, and the legacy
`DuntlwNT.sys` binary — reference only, **never execute**), the signed
27-Dec field bundle `.private/context-2026-12-27/`, generated reports
`.private/reports/`, raw pastes, and the reserved recorded-analysis
source `.private/captures/`. `docs/` contains only the two tracked
engineering logs (`decisions.md`, `verification.md`). Treat private
material as the technical reference, never as software to execute.

## Current state and where to look

- [ROADMAP.md](ROADMAP.md) — milestone status, the review task register
  (S01–S06 done, pending owner review), owner decisions and Sprint 3B entry criteria.
- `docs/decisions.md` — D1–D14 (Sprints 1–2, reviewed), Sprint 3A D15–D22,
  field findings D23–D25, layout D26, host work D27–D28, protocol ranking D29,
  the notebook D30, the evidence/pairing/boundary decisions D31, the
  residual-finding decisions D32 (V8–V11) and the notebook-repair decisions
  D33 (S05–S06);
  `docs/verification.md` — executed evidence and limitations.
- `sprint3_readiness_review.md` — the independent review that drove
  Sprint 3A (findings R1–R6, all addressed with regression tests). The
  30-Dec review (V1–V7) drove D31 and its follow-up (V8–V11, baseline
  `1d5a01c`) drove D32; both documents stay with the owner's material under
  `.private/reports/`. V5–V7 (the Python notebook) were repaired by S05–S06
  (D33), owner-authorized on 2026-12-30.
- `.private/context-2026-12-27/` — the 27 Dec field-visit bundle (private,
  git-ignored): context, photos, registry export, counter CSVs and
  `field-findings.json`. Host WMI settings/counters are **diagnostic
  metadata, never serial payload**; `ScmRecord.Capture.FieldDiagnostics`
  analyzes them read-only and must never feed the protocol engine.
- `app/test/fixtures/` — committed **synthetic/derived** streams only.
- Real evidence enters only through `ScmRecord.Capture.import/1`, which since
  D31 requires a versioned **evidence map** accounting for every raw byte
  (`ScmRecord.Capture.Evidence`), resolves recorded request/reply pairs
  (`ScmRecord.Replay.Pairing`), applies one measured-provenance policy
  (`ScmRecord.Capture.Provenance`) and refuses any path outside the approved
  capture root (containment is enforced before any read since D32). Import
  returns the diagnostic stream; recorded replay must consume
  `ScmRecord.Capture.Qualification.qualify/1`, which excludes uncertain
  records (D32). Host counter journals are a different evidence class.
- Run everything from `app/` inside `nix develop` (or direnv):
  `mix regression` = format check + warning-free compile + full suite
  (247 tests); `python3 -B ../tools/test_calibration.py -b` = the standalone
  notebook suite (33 tests); `node ../tools/s01_browser_check.mjs "$PWD"` =
  the real-browser viewer check (44 checks, needs host chromium and node,
  starts and stops the loopback viewer itself).
  `python3 ../tools/verify_journal.py <dir>` verifies one host journal
  read-only (D33). The standalone recorder (D36) is tested from
  `recorder/` with `mix test` (24 synthetic tests, no device); see
  recorder/README.md.
  Hex 2.8.0 bootstrap is recorded in the README; never update committed
  locks silently.

## Hard scope boundary (unchanged)

- No live CNC connection, serial port opening, discovery, UART
  transmission, read requests, write commands, PLC or NC changes, or
  device configuration. Sole bench exception (D35/D36, owner-directed):
  the receive-only recorder and bench scripts may open the USB adapter
  **with the DB9 disconnected from the CNC**; machine connection of any
  kind still requires the approved G04 observation plan. The recorder has
  no transmit API; the bench transmitter is separate, bench-only, and
  gated by a fresh single-use typed confirmation after a physical
  checklist (D38) — it must never run toward machine wiring.
- Do not execute legacy binaries, load the Windows driver, start
  CNC-related network services, or bypass safety mechanisms.
- Do not commit the owner's documents, raw captures, configuration, or
  Job designs. Use only synthetic, explicitly labelled project fixtures.
  Real captures belong exclusively in the git-ignored private capture
  directory with a manifest (see README capture rules).
- Do not select one BCC algorithm, byte order, address, baud rate or live
  machine state as confirmed merely because a manual or screenshot
  suggests it. D4 and D6–D7 stay unresolved until empirical evidence
  justifies a documented conclusion.
- Do not build a replacement control panel or production deployment.
  The local viewer must remain clearly marked as replay.

## Working rules

- Keep the existing architecture: pure parser/reducer, OTP replay
  sessions, Phoenix LiveView presentation. Do not rewrite the app.
- Keep domain logic independent of Phoenix, UART and OS-specific code
  (enforced by tests). Prove behavior with deterministic tests; add
  targeted regressions before behavior changes.
- Keep dependencies at the reviewed viewer set unless a concrete need is
  documented and approved.
- Keep ALL private/ignored material under `.private/` only (D26). Never
  place owner documents, captures, configuration or raw pastes in `docs/`,
  the app tree or fixtures. Verify `git check-ignore -v` and
  `git status --short --untracked-files=all` before every commit.
- Never modify the signed field bundle (`.private/context-2026-12-27/`,
  SHA256SUMS-verified) or the evidence corpus
  (`.private/docs/SCM-Record-132TV-Evidence/`, own SHA256SUMS); re-verify
  checksums after any move. Remove duplicate files only after proving
  byte-identity (SHA-256) with a copy retained in a stable location
  (corpus or signed bundle). Historical snapshots inside the signed
  bundle are kept even when they resemble tracked logs.
- Log evidence, assumptions and unresolved hypotheses in
  `docs/decisions.md` / `docs/verification.md` without confidential data.
  Report anything you could not verify rather than assuming success.
- Sprint 3B (empirical analysis) requires an approved observation plan,
  the owner's explicit approval and an experienced CNC technician's
  review. Hardware work requires a separately approved plan and a
  qualified CNC engineer's validation.