# Agent instructions — SCM Record 132 TV

Start with the root README.md. This is an **implemented** offline-only
Elixir/Phoenix project (Sprint 3A hardening complete plus the 2026-12-28
field-findings continuation, pending owner review) for a specific
woodworking CNC: an SCM Record 132 TV with a NUM Power 1040W. The pure
engine lives in `app/lib/scm_record/`, the replay-only LiveView in
`app/lib/scm_record_web/`.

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

- `docs/decisions.md` — D1–D14 (Sprints 1–2, reviewed), Sprint 3A decisions
  D15–D22 and the 2026-12-28 field-findings decisions D23–D25;
  `docs/verification.md` — executed evidence and limitations.
- `sprint3_readiness_review.md` — the independent review that drove
  Sprint 3A (findings R1–R6, all addressed with regression tests).
- `.private/context-2026-12-27/` — the 27 Dec field-visit bundle (private,
  git-ignored): context, photos, registry export, counter CSVs and
  `field-findings.json`. Host WMI settings/counters are **diagnostic
  metadata, never serial payload**; `ScmRecord.Capture.FieldDiagnostics`
  analyzes them read-only and must never feed the protocol engine.
- `app/test/fixtures/` — committed **synthetic/derived** streams only.
- Run everything from `app/` inside `nix develop` (or direnv):
  `mix regression` = format check + warning-free compile + full suite.
  Hex 2.8.0 bootstrap is recorded in the README; never update committed
  locks silently.

## Hard scope boundary (unchanged)

- No live CNC connection, serial port opening, discovery, UART
  transmission, read requests, write commands, PLC or NC changes, or
  device configuration.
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