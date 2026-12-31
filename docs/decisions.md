# Decisions — SCM Record 132 TV

Engineering decisions for the offline replay/decoder library, with their
evidence. Anything not verified is recorded as open, never as assumed fact.
Source locators are document IDs and page numbers; the private evidence
package itself stays outside version control.

> **Reading note (Sprint 3A):** the Sprint 1 sections below describe the
> project as it was then (empty app, zero dependencies, trust gate named
> `frame_trusted?`). Statements superseded by later work are marked in the
> Sprint 2 and Sprint 3A sections: D3's zero-dependency rule was superseded
> by D13's reviewed viewer stack; D5's trust gate was renamed and tightened
> by D16; D10's deferral was fulfilled by D14; D1's private-material
> location was consolidated under `.private/` by D26. The original text is
> kept unaltered as the historical record.

## Review record (2026-12-25)

The owner reviewed this log and approved all decisions, with four
amendments applied in this sprint:

- **D5 amended** — maximal-visibility resynchronization retained; explicit
  recovery metadata, bounded-buffer evidence, provenance preservation and a
  trust gate (`Link.frame_trusted?/1`) added, with tests proving malformed or
  ambiguous link events never update trusted replay state.
- **D8 replaced** — unconditional global invalidation replaced by
  provenance-aware, session-scoped invalidation; last-known observations are
  preserved separately from current values.
- **D10 confirmed** — `ScmRecord.Observer` deferred until Sprint 2.
- **D12 amended** — photographic verification is recorded as **outstanding**,
  not as satisfied by transcriptions.

All remaining decisions were approved as written.

## Sprint 2 decisions (2026-12-25) — implemented, pending owner review

The owner asked to begin Sprint 2 (README roadmap phase 2: local replay-only
viewer, optionally Phoenix LiveView). The following decisions are recorded
for review alongside the implementation; the protocol engine stays
framework-independent.

### D13 · Local Phoenix LiveView viewer, same Mix app, no database, no asset pipeline

* **Location**: the viewer lives in the same `:scm_record` OTP application
  under the `ScmRecordWeb` namespace. The protocol engine remains under
  `ScmRecord` and is framework-free — enforced by `ArchitectureTest`
  (engine sources never reference `ScmRecordWeb`, `Phoenix`, `Plug` or
  `LiveView`; only the OTP composition root `ScmRecord.Application` wires
  them together). The web layer depends on the engine; never the reverse.
* **Dependencies** (`app/mix.lock`, committed separately): `phoenix` 1.8,
  `phoenix_live_view` 1.2, `jason` 1.4, `bandit` 1.0 (pure-Elixir adapter),
  and `lazy_html` (test-only LiveView DOM parser). No serial, UART, Nerves
  or Circuits packages; no Ecto/Postgrex/SQLite.
* **No database** (justified omission): replay sessions are ephemeral
  in-memory folds of fixture files; there is nothing to persist, query or
  migrate. Fixtures remain validated files selected by the viewer.
* **No asset pipeline**: no esbuild, no node, no tailwind. The stylesheet is
  a hand-written `priv/static/app.css`; LiveView's shipped `phoenix.js` and
  `phoenix_live_view.js` are served directly from `deps/` via `Plug.Static`
  in local development (the dev server must be started from `app/`). A
  packaged deployment would copy those two files into `priv/static`; that
  is out of scope for this sprint and no production deployment exists.
* **Nix flake extension**: only `gcc` was added — the test-only `lazy_html`
  package builds a small NIF through `elixir_make`/`cc_precompiler`. No
  node/esbuild packages are needed because of the no-asset-pipeline choice.
  `nix flake check --offline` still passes (x86_64).
* **Local only**: dev listener binds `127.0.0.1:4100` (loopback); tests run
  with `server: false` so the suite opens no socket. The dev/test
  `secret_key_base` and salts in `config/` are explicitly placeholder
  values, not credentials, and no production config is supplied.
* **No control surface**: the router exposes one LiveView at `/` and
  `/observer` — no APIs, no write actions, no machine commands.
* **Hex note**: the Nix-bundled Hex 2.7.0 is incompatible with Elixir
  1.19.7 (`Enum.__in__/2` undefined); Hex 2.8.0 was installed user-level via
  `mix local.hex --force` (outside the repository) to fetch the locked
  dependencies once.

### D14 · Supervised replay sessions with deterministic, timer-free playback

* `ScmRecord.Observer` is a `DynamicSupervisor` over `ScmRecord.Observer.Session`
  GenServers, named through `ScmRecord.Observer.Registry` (decision D10
  fulfilled: replay-only OTP wrapper — no transport, no timers, no device).
  Invalid streams fail to start with the loader's reason instead of
  producing an empty session; sessions are isolated and listable/switchable.
* Playback is a cursor over the precomputed decoded event timeline.
  Commands: `:reset`, `:next`, `:back`, `:last`, `{:seek, i}`; the cursor
  clamps into `0..total` and only affects the view position. There are no
  wall-clock ticks, keeping replay deterministic.
* `ScmRecord.Observer.Snapshot` builds every view state purely: the applied
  prefix (`events` before the cursor) is folded through the same
  `Replay.to_state_events/2` + `State.apply_event/2` pipeline, so stepping
  back reconstructs the earlier state exactly. Snapshots include current
  observations and the separately preserved last-known values, plus a
  stream-wide BCC/diagnostics summary.
* Fixture selection scans the configured directory (default
  `test/fixtures`) and lists only files accepted by
  `Replay.load_stream/1`; ids are file stems (`stream-application`,
  `stream-link`, `stream-damaged`).
* `Replay.decode_events/1` now finalizes each direction's link parser at
  stream end so a trailing partial frame surfaces as an `:incomplete` event
  (attributed to the last record of that direction, bounded bytes, no
  repair) — required for honest diagnostics in the viewer.
* A new committed synthetic fixture `stream-damaged.json` demonstrates
  parser errors and recovery (length-mismatched frame whose BCC still passes
  modulo 250, invalid escape, trailing truncation). Labelled synthetic like
  all other fixtures.

## Sprint 3A decisions (2026-12-27) — implemented, pending owner review

The independent readiness review (`sprint3_readiness_review.md`, snapshot
9f1bbb0) gave a conditional GO for Sprint 3A hardening. Findings R1–R6
were addressed with targeted regression tests; the architecture was not
redesigned. D4 and D6–D7 remain unresolved: nothing here validates the
installation's protocol.

### D15 · R3 — emission order, bounded noise, BCC-byte bound

`Link.push/2` prepends each byte consumer's events reversed *individually*
(`Enum.reverse(events) ++ acc`); previously a multi-event consumer (noise
flush + control byte) came out backwards. Unclassified noise flushes
deterministically every `:max_noise_bytes` (default 1024) — content-based,
chunk-invariant. The frame bound is rechecked when the closing BCC byte is
appended: total raw size including BCC must fit `:max_frame_bytes`.
Regressions assert absolute stream order, exact byte coverage with
ascending non-overlapping offsets, bounded flushes across every split,
and both BCC-bound cases. One pre-existing test relied on the unchecked
BCC append (a 21-byte "clean" frame under a 20-byte bound) and was updated
to use a recovery frame that fits the bound.

### D16 · R2 — candidate eligibility, not trust; recovery taint

`frame_trusted?/1` is renamed `frame_eligible?/1` and documented as
**candidate eligibility** (supersedes D5's gate name). Eligible = closed
with agreeing declared length + interpretable six-byte header (empty/1–5
byte bodies never eligible, even with self-consistent BCC) + **exactly
one** BCC hypothesis passes (both-pass is ambiguous) + not
recovery-tainted. Damage (malformed/oversized structures, length-mismatched
frames) taints the rest of the capture segment: later candidates carry
`recovery_tainted` provenance and stay out of qualified observations until
independently corroborated. The taint is segment-scoped (gap or finalize
starts clean). Noise alone does not taint: it is classified as outside any
recognized structure without sync loss.

### D17 · R1 — gaps end capture segments

A gap marker finalizes the affected direction parsers: buffered partial
structures surface as `:incomplete` events marked `:capture_gap_boundary`
with the gap record id; post-gap bytes start a fresh parser in a new
segment. No frame spans a gap. Unknown-direction gaps finalize all active
parsers; known-direction gaps affect only that channel. Unknown-direction
link records are parsed in isolation (each record its own segment):
continuity between possibly different channels is never assumed. Offsets
are segment-relative; the source span (D19) identifies capture position.

### D18 · R4 — strict versioned import contract

`Replay.load_stream/1` enforces: file ≤ 4 MiB (stat before read), schema
version exactly 1, ≤ 10 000 records, unique `source_id`s, non-map
documents/records rejected with actionable errors. Hex payload bounds are
checked on the digit count before conversion; conversion is byte-pair at
a time (no large intermediate integer). Gap flags must be boolean and gap
markers must carry no payload. Recorded streams require a capture session
identity; recorded records require provenance and explicit
`direction_basis`/`time_basis` (`measured`/`inferred`) when direction/time
are stated — unknown stays unknown and needs no basis. Session/label/source
metadata strictly validated. This is an intentionally limited small-capture
importer; larger captures need a streaming importer with measured
justification. Loading never modifies the file (SHA-256 regression).

### D19 · R5 — source spans and two-level statistics

Every link event carries `source_span`: capture session, segment,
direction, offsets, **all contributing record ids** and their known time
range (nil when untimed). A frame spanning records is attributed to every
feeder, not only the completer. Trailing end-of-stream events follow the
file position of their last contributing record (capture order), not
alphabetical direction order; the UI labels emission order vs capture
position. `Link.summarize/1` keeps all-closed-candidate diagnostics and
adds `qualifying` (closed, length-agreeing, six-byte header, untainted):
mod-250-only / mod-256-only / both / neither / eligible counts, plus
mutually exclusive primary exclusion reasons (length mismatch, undersized
header, recovery taint, failed BCC, ambiguous both-pass). No winner between
the hypotheses is ever selected (D4 unchanged).

### D20 · R6 — correlation evidence and session-scoped state

Correlation requires pairing evidence: a documented manual example (the
book prints request/reply together) or a trace-backed `request_ref`. Any
other supplied context is `:provisional` — never displayed, recorded for
review only. Negative answers map end-to-end: evidenced pairing with
segment 181 invalidates `:programme_number`; unknown scope withdraws the
session's displayed values (`:all`). One-byte prefixes of known reply
codes (and unit-status missing its mask) are `:incomplete`, not
`:unsupported`; a lone 0xFD remains a complete negative answer. Unexpected
trailing bytes after the modelled single word make the fragment
non-displayable (`:unsupported`), value kept as diagnostic. Gap notes and
`note_current` annotations are session-scoped. **Combined multi-session
state is not supported**: a value event from another identified session
never overwrites a key; it is annotated and kept in history — use one
reducer/observer per session. `ScmRecord.observe/2` accepts `:session` and
attaches it consistently with the path API and the Observer.

### D21 · Private capture manifest, read-only import, synthetic-only selector

`ScmRecord.Capture.Manifest` (schema 1) keeps configured vs measured line
settings strictly apart, with acquisition tool/version, direction mapping,
timebase (unknown stays unknown), loss indicators and separately
timestamped operator observations with privacy-safe ids.
`ScmRecord.Capture.import/1` verifies the raw source size + SHA-256
read-only, loads the derived stream under D18, and requires recorded
origin plus session identity equal to the capture id. The private capture
directory (default `.private/captures`, git-ignored) is the distinct
recorded-analysis source; `Fixtures.available/1` now excludes recorded
streams so the synthetic selector can never open real captures. Replay
sessions reject timelines over `:max_session_events` (default 50 000); the
LiveView timeline paginates 50 rows per page (view-only navigation).

### D22 · Reproducibility and robustness notes

- Hex bootstrap pinned in README/verification: **Hex 2.8.0** installed
  user-level (`mix local.hex 2.8.0 --force`); Nix-bundled 2.7.0 is
  incompatible with Elixir 1.19.7. `mix deps.get --check-locked` passes.
- `mix regression` alias = format check + warning-free compile + full
  suite: the offline synthetic-regression command.
- `Observer.stop_session/1` is synchronous (waits for process exit and
  registry deregistration), fixing an observed stop/list race.
- Sprint 3A commits are unsigned: the host SSH signing agent refused
  operations during this sprint, and the entire existing history is
  unsigned. Flagged for the owner; no history was rewritten.

## Sprint 3A continuation decisions (2026-12-28) — field findings incorporated

The 27 December field-visit bundle (private, git-ignored
`.private/context-2026-12-27/`, SHA-256 manifest verified) supplements the
26 December readiness review. R1–R6 were already addressed in commits
`c320f34`…`10a2b7a` and re-verified before this continuation; the new work
adds the acquisition-metadata model the field findings require. D4 and
D6–D7 remain unresolved: host software activity is not protocol validation.

### D23 · Three-tier line settings; the field observation profile

`Capture.Manifest` (schema 1, backward compatible) now keeps three strictly
separated tiers: `configured` (registry/INI/UI configuration),
`software_reported` (optional; what the host software reports as *active*,
e.g. WMI/driver queries — never an electrical measurement) and `measured`
(electrical/independent wire measurement only; empty means nothing was
measured). Each tier may carry a validated, normalized `evidence` map
(`source`, `observed_at`, `confidence`); unknown fields become `nil`.

Field profile recorded from the visit (host-reported, **not** electrical):

* COM1 (`\Device\Serial0`, `ACPI\PNP0501\1_0`): active, busy, **115200 8O1**,
  parity checking enabled — the leading observational profile (WMI
  `MSSerial_CommInfo`, photos Y28/Y29, visually verified).
* COM2: 1200 7N1, idle; RX=TX=0 in every supplied sample.
* Configured: DUNTLW `Speed=0x4b00` (19200), `AutoSpeed=1`, `ComConf=0xb`,
  `PortName=0x0` (exact registry export F01, photo Y25); Xilog3.ini
  `com1:9600,o,8,1`; prior Device Manager default 9600 8N1.
* Wire measurement: **none**. The three rates coexist in the model; driver
  self-adaptation is a hypothesis whose sequence was not logged. Baud
  identifies neither framing, master/slave roles, addresses, BCC rule nor
  byte order. No P110/P111 or P98 export exists yet.

### D24 · Field-diagnostics metadata: counter epochs, never payload

`ScmRecord.Capture.FieldDiagnostics` loads `nerveSCM.field-diagnostics.v1`
documents read-only (1 MiB metadata bound) and analyzes host driver
character counters as **diagnostic metadata only**:

* a decrease of any port counter starts a new counter epoch; no negative
  delta and no rate is ever inferred across the discontinuity; the cause
  stays unknown. On 27 Dec both COM1 counters fell between S05 and S06
  (epoch 1 → 2); close/reopen or stats clear are plausible, not proven, and
  the white pushbutton is not established as the cause.
* rates are computed only between consecutive timed samples inside one
  detected epoch — approximate window averages, not frame/command evidence.
  Observed: S03–S04 ≈ 998.27 RX / 250.59 TX B/s; S06–S07 ≈ 1235.75 /
  370.87 B/s (+28.65% total). The increase correlates with the operator's
  calibration context only; it establishes no command, polling period or
  position value.
* declared epochs are cross-checked against detected epochs; error counters
  are reported only where measured (S02 zeros); absent stays `nil`.
* the module never references the protocol engine and constructs no bytes
  (`ArchitectureTest` guard); counter samples never become replay records
  or payload. Tests use constructed synthetic values only — real field
  samples stay in the git-ignored bundle.
* the ~108–139 MB/day volume figure is a planning extrapolation from the two
  observed aggregate rates, not a measured daily traffic amount.
* a private report was generated at
  `.private/reports/field-diagnostics-2026-12-27.json` (git-ignored); its
  computed intervals match the bundle's `serial-intervals.csv` exactly.

### D25 · Field documentation candidates and operator annotations

* **Air-input label correction (candidate):** drawing 2930880617B rev 01.8,
  sheet 28 "INPUT CNC" traces **30SP1** (PRESENZA ARIA / PRESSURE AIR GAUGE)
  through interface marking 123AI2 (I/1 uncertain at photo resolution) to
  **%I1505.0**, cross-reference 95.2; the PanelMac typed entry `%i1505.0`
  (Y08) is typed, not accepted by software. Both photos were visually
  verified by this agent. The earlier `%I505.0` transcription is preserved
  in the historical files; re-check sheet 95 at high resolution before
  changing any input dictionary, and do not bulk-correct unseen symbols.
  No verified wire-to-protocol numeric address or bit polarity exists.
* `PLC26 PRESSOSTATO ARIA INTERVENUTO` (MSG8.6 diagnostic locator) is
  candidate documentation evidence, not live state. The operator resolved
  the incident by powering on the machine; no sensor failure, replacement,
  recalibration or bypass is established. Y06's **Record 142 TV** footer
  mismatch is preserved; Y10 is the machine-specific 132 TV installation
  page (6.5–8 bar inlet, qualified personnel required).
* PanelMac's I/O dialog help says "Para editar un valor y enviarlo al PLC":
  the dialog is **not established read-only**; it must never be used to
  force the pressure signal, write outputs or bypass interlocks.
* HOLD / white pushbutton / "Calibrado completo" and the 28 Dec P2P SSH
  success are **operator annotations**, not machine-state evidence; SSH
  connection details were not provided and are not invented.
* The Intel PRO/100 VM XP driver archive is archival reference only
  (generic PCI ID match statically verified); no legacy binary was
  executed, and the installed driver version remains unverified.

### D26 · Private-layout consolidation under `.private/` (2026-12-28)

Supersedes D1's location choice (D1's historical text is kept below).
All private/ignored material now lives under the single git-ignored root
`.private/`, matching the layout the field-context bundle expects and
removing cross-tree duplication:

* `.private/docs/` — the former ignored `docs/` content, moved as a unit
  so internal source locators (SOURCES.md, FIRST-SPRINT.md, the evidence
  package's own SHA256SUMS) stay valid: `SCM-Record-132TV-Evidence/`,
  `Doc Schneider Electric/`, `Setup SCM/`, and the legacy `DuntlwNT.sys`
  (reference only, never executed). Corpus integrity re-verified after
  the move: 95/95 files OK.
* `.private/context-2026-12-27/` — the signed 27-Dec field bundle,
  **never modified** (its SHA256SUMS must keep verifying); its historical
  baseline snapshots are kept even where they resemble tracked logs.
* `.private/reports/`, `.private/captures/` (reserved), raw pastes and the
  bundle archive stay as they were.
* `docs/` now contains **only** the tracked `decisions.md` and
  `verification.md`; the `docs/*` ignore whitelist remains as a safety net.
* Deduplication: the root `SCM-Record-132TV-Session.md` was removed only
  after proving SHA-256 byte-identity (`eb33052f…`) with the corpus copy
  and the signed-bundle baseline copy, both retained. No other duplicate
  was removed.
* The behavior is asserted in AGENTS.md working rules: single private
  root, pre-commit ignore/status checks, bundle/corpus integrity, and
  byte-identity-before-dedup.

## Operational / host-access decision (2026-12-28) — outside engine scope

### D27 · Read-only SSH host inspection (sanitized; operational detail stays private)

**Operational, not an engine/sprint decision.** To gather environment context
about the CNC host, a read-only SSH inspection path was established. This does
not change the engine's offline guarantees and is not part of any sprint; D4
and D6–D7 remain unresolved and unaffected.

* **Server choice:** freeSSHd authenticated but could not launch a shell
  ("Failed to execute process"). It was replaced with **Bitvise SSH Server
  9.66**, the last release supporting Windows XP (free for personal
  non-commercial use).
* **Shell limitation:** the SSH login is a Bitvise **virtual account**, served
  by **BvShell**, Bitvise's built-in virtual shell. BvShell can read/list files
  but **cannot execute Windows binaries** (`cmd.exe`, `systeminfo` are
  unavailable). A real `cmd.exe` session would require a real Windows account
  with the terminal shell set accordingly; that was not configured.
* **Sanitized findings:** the host runs **32-bit Windows XP SP3**. The NUM
  PCToolKT PC tool kit and a UNITELWAY/XWAY driver are present, consistent with
  the evidence corpus. No paths, configuration contents, versions or
  addressing are recorded here.
* **Scope compliance:** inspection was **read-only file/listing over SSH
  only**. No CNC binary was executed, no serial/UART/protocol interaction, no
  writes, no PLC/NC or device configuration. The legacy-driver rule (reference
  only, never execute) was respected.
* **Data handling (D26):** operational detail — addressing, credential
  location, host keys and the full reconnaissance — is kept in the git-ignored
  `.private/reports/ssh-xp-access-2026-12-28.md`, readable on disk by a local
  reviewer. This tracked note is intentionally redacted so nothing confidential
  enters git or the GitHub remote.
* **Outstanding:** live system queries (exact build, running services, IP
  configuration, installed programs) need a real `cmd.exe` account and were not
  performed.

## Operational / documentary-extraction decision (2026-12-29) — outside engine scope

### D28 · XP documentary extraction (sanitized; evidence and inventory stay private)

**Operational, not an engine/sprint decision.** Executed the owner's private
extraction order of 29-Dec-2026 (revision 1, reviewed base `f65d83d`) over the
D27 access path: collection of *already existing* technical files on the
operator PC, read-only, to answer XP-01…XP-06. No new export from the control,
no disk image, no live traffic. D4 and D6–D7 remain unresolved and unaffected.

* **Method and identity:** SFTP with the existing virtual account (the D27
  shell limitation was not extended or reconfigured). Server identity was
  verified against the private 28-Dec reference before any transfer; each
  batch opened and closed its own connection. No write was attempted or
  tested, nothing was uploaded to the PC, no Windows program, console, tunnel
  or service was touched, no serial port or CNC interface was opened, no
  legacy binary was executed, loaded or registered.
* **Coverage:** 48 technical files copied one at a time with neutral ids;
  remote size before == after == local size for all 48 (stable). 70 manifest
  candidates in total: the remainder are listing-only, excluded by rule
  (designs, production reports, a complete database), not-located or pending,
  each with its reviewed scope declared. Listings were limited to product and
  export locations already identified in the private access note and corpus;
  the disk was never traversed wholesale.
* **Sanitized findings:** (1) an attributable NC parameter backup exists in
  the PC tool's machine directory (dated Sept 2025; a backup, **not** a live
  read): it records the built-in PLC language selection and the serial-link
  parameter blocks. In that backup the UNI-TELWAY master and slave functions
  have **no line assigned** (factory defaults), while the manufacturer-tool
  link is configured on the COM line at the same rate and format as the
  host-reported active profile of the 27-Dec visit — the first configured
  CNC-side source consistent with that observation. (2) The four on-disk
  application configurations are byte-identical to the corpus prior copies
  (one lacked a prior reference and matches the private installation copies);
  an older corpus variant differs and does not represent the live installation.
  (3) The indexed application components and the communication driver at its
  service location are byte-identical to the private static references;
  version resources were read locally, statically, without execution.
  (4) A pre-existing communication event trace covers the visit day but ends
  **before** the counter-discontinuity window; no saved report covers that
  window, so the cause of the counter drop remains **unknown**. The trace was
  documented, not imported into the engine. (5) No firmware/options
  identification report exists in the authorized scope; recorded tool
  metadata fields are preserved uninterpreted.
* **Hypotheses kept open:** the backup's unassigned master neither confirms
  nor refutes the earlier "CNC as polling master" hypothesis; both are
  retained until an authorized recording or a newer attributable backup
  distinguishes them. The backup's currency against the current controller
  state is unproven. Screen PLC application version is not firmware.
* **Limits declared:** equality with remote originals rests on direct
  transfer + size + stability (the server offers no independent remote hash);
  remote dates are as presented, zone unverified; acquisition UTC is recorded
  per batch window, not per file; parameter decodings were cross-checked
  against the corpus parameter manual (edition verified) including a visual
  check of the printed bit diagram.
* **Data handling (D26):** the sealed delivery — raw copies, manifest,
  comparison, private report, shareable summary and SHA256SUMS — lives only in
  the git-ignored run directory `.private/reports/xp-20261229T155405Z-tiEWpQ/`,
  readable on disk by a local reviewer. This tracked note is intentionally
  redacted (no paths, configuration contents, versions, addressing or
  credentials) so nothing confidential enters git or the GitHub remote.
* **Outstanding:** firmware/options and current parameter currency need an
  existing, dated, attributable technical backup from the on-site team or
  SCM; current service parameters, loaded modules and COM1 ownership need an
  existing execution report or a separately authorized query; the
  discontinuity cause and protocol validation stay behind the Sprint 3B
  gates (approved observation plan, owner approval, CNC technician review,
  authorized recording with provenance and timing); trace import awaits the
  same authorization. The order's §9 engineering notes (relative capture-dir
  root; independent provenance for electrical measurements in
  FieldDiagnostics) are separate follow-ups and did not block this collection.
  No code was changed and no private material was committed by this session.

## Sprint 3A.1 decisions (2026-12-29) — offline protocol identification

### D29 · Protocol hypotheses re-ranked, none selected; channel hypothesis leads

Implemented on baseline `ba38d0c`. Entirely offline: sealed extraction delivery
read only (seal re-verified), manuals and private snapshots re-read, PE
import/export tables parsed **as data**. No SSH reconnection, no legacy binary
executed, no serial/CNC interaction, no trace import. Private technical report:
`.private/reports/sprint3a1-protocol-identification-2026-12-29/` (git-ignored).

* **Parameter interpretation re-validated.** Every decoded value of the D28
  backup was re-derived from the rendered manual pages (edition /C, printed
  pages 9-26 and 10-12…10-25). All confirmations hold: PLC language selection,
  both UNI-TELWAY roles without an assigned line, and the manufacturer-tool
  link on the COM line at the rate/format of the host-reported active profile.
  Two nuances are recorded: the communication-parameter byte does **not**
  select Intel/Motorola word order in this edition (the diagram marks the
  remaining bit as not significant), so D6–D7 stay unresolved; and the 115 kB
  rates are documented for the Power family only from the 2002 parameter
  manual (the 1998 tool readme limits them to another model).
* **Channel identified and documented.** The link is the controller parameter
  named for the manufacturer's PLC tool; the installation manual describes a
  dedicated RS-232 cable for the manufacturer's tools; the PC-side tool readme
  documents the selection string, that the line is the "console line", and that
  the PC serial line is configured through the communication driver's
  management utility (default rate below the active one, with driver
  self-adaptation). The on-wire format of this link is **not documented** in
  the corpus.
* **Static dependency chain (files only).** Import tables show the operator
  application loading, transitively, its CNC-interface library, a request
  library with UNI-TE-style service names (identification, object read,
  program status, file transfer), a block-decoding library, a unit API that
  exports the tool-link selection function, a transport library of the
  UNI-TELWAY family, and a network layer holding the installed driver's device
  path. The application also imports a second, direct serial library. This
  proves load-time dependency and text presence — not runtime behaviour.
* **Hypothesis status (evidence matrix in the private report):**
  * Manufacturer-tool link as the channel — **leading hypothesis**;
    supported by configuration on both ends, no direct contradiction, limited
    by the backup's age and the absence of recorded bytes.
  * UNI-TELWAY bus framing on the line — **kept, no longer the default
    reading**: the PC stack is of that family, but the backup assigns the
    controller's bus roles no line and the integration manual calls an RS-232
    connection point-to-point. PC-side stack, channel and application services
    are compatible layers, not rivals.
  * UNI-TE application services on the link — **candidate**, named in the
    application's request library; the UNI-TE manual is scoped to another
    model, and export names are not wire codes.
  * Block-decoding library as a separate protocol — **reclassified as a
    sub-layer**, not a competing wire hypothesis.
  * FIPWAY/XIP, HSL, DNC1, direct serial — unset or undocumented in the
    material read; recorded as open.
* **No protocol selected.** The existing candidate parser is unchanged; D4 and
  D6–D7 remain open. The D28 "both kept open" wording is superseded by this
  ranking; the Sprint 3B hold is unchanged.
* **Pending inventory items.** Two tool-kit directories and the remaining
  application directories are closed as not required for protocol
  identification (development/resource material); the legacy tool-kit item is
  closed by proxy (install log plus corpus installer members) with the
  on-PC binaries left uncopied; current driver service parameters stay
  pending on-site. Coverage gaps are listed in the private report.
* **Engineering fixes (D28 §9 follow-ups).** (1) `capture_dir/0` defaults to
  `<repository root>/.private/captures`, the root being located from the
  application's own position, so it no longer depends on the working
  directory; an explicit setting still wins. (2) The `measured` line-settings
  tier is filled only from an independent document section carrying its own
  source list, observation time and confidence, with sources disjoint from
  the software-reported and configured sources; a measurement declared inside
  the host-software section is rejected. Both covered by regression tests.
* **Sprint 3B recommendation: not ready.** The channel hypothesis gives the
  observation plan a concrete target, but no recorded bytes exist and the
  link's wire format is undocumented. Prerequisites are unchanged (approved
  plan, owner approval, CNC-technician review, authorized recording with
  provenance, direction and timing), ideally preceded by a newer attributable
  parameter backup and vendor documentation for the tool link. No hardware
  purchase is justified yet.

### D30 · Calibration field notes and host diagnostic limits (2026-12-29)

The operator demonstrated Windows command execution through the existing
host account. This updates D27's historical shell finding. Two authorized
idle preflights and one explicitly requested retry after an operator-reported
group change produced no valid counters. XP reported an administrator-group
requirement for WMIC despite returning status 0. The effective Windows
identity and membership remain unverified. The recorder made no permission
changes, tried no alternate accounts and started no polling run.

After the operator reported changing the login's Windows security context,
a separately authorized check returned one valid set of host counters.
This confirms access to that WMI class for that session. The notebook keeps
one authenticated connection during sampling, with a fixed command per
channel and no open interactive shell. Display cumulative error counts even
on the baseline; an existing count cannot be attributed to calibration.

For the first completed host journal, compare only full intervals within
each operator-marked window. Keep boundary intervals separate and use
total character deltas divided by elapsed monotonic time. The observed
rate ranges overlap, including a pre-start peak. This evidence does not
justify a rate threshold for identifying calibration or a claim about
machine state. Unchanged cumulative errors give no time of occurrence.

The standalone Linux notebook defaults to operator markers only. Manual
start prevents unrelated logins from initiating work. An explicitly
reviewed host-only mode permits one check or bounded sampling over the
existing SSH alias. One foreground connection, one fixed WMI query at a
time, at least five seconds between reply and next request, ten-second
query timeout, fifteen-minute ceiling, no reconnect. Review applies to
each action; a preflight does not authorize a calibration run.

Keep operator annotations and host counters in a private journal with
an independent metadata manifest. Timestamps use Linux UTC and monotonic
elapsed time; XP synchronization and instance-to-port mapping remain
unknown. Counter decreases suppress rates across the boundary (D24).
Errors absent from a sample stay unknown. No serial handles, protocol
requests, device configuration, application transport or replay ingestion.
No actual serial bytes have been acquired. Sprint 3B and the hardware
gates remain unchanged.

## Review-task decisions (2026-12-30, D31) — S01–S04 of the independent review

Executed offline on the reviewed baseline `4f22053`. Each correction was
preceded by failing synthetic regressions (17 + 12 + 13). The application
architecture, dependency set and both lockfiles are unchanged.

### D31a · S02 (V1) — a versioned evidence map binds export to raw recording

`Capture.import/1` now requires `evidence` in the manifest
(`nerveSCM.evidence-map.v1`, `ScmRecord.Capture.Evidence`). The map binds the
raw and derived digests and the transform version, and maps each record to
one raw span with channel and time. Admission rules: every non-gap record
owns exactly one span and vice versa; payload bytes must equal the raw bytes
at the span; records follow ascending raw order without overlapping spans; a
known direction must map to the span channel through `direction_mapping`;
span time equals record time; payload, declared losses and container
header/trailer tile the raw recording exactly once; every loss is marked by
one gap record placed between its neighbours, and every gap record sits on
one loss; bytes declared uncertain after a loss are reported as excluded
record ids. The raw source is rehashed at the end of import. Generic fixture
loading (`Replay.load_stream`, the synthetic selector) stays permissive. A
manifest declaring a host-journal schema or a `…not_serial_payload`
classification is rejected as a different evidence class, whatever its
filename. Empty exports of intact recordings are rejected.

### D31b · S03 (V2) — recorded pairs are resolved, labels never correlate

`ScmRecord.Replay.Pairing` resolves a reply's `request_ref` at capture level:
the referenced record must exist, precede the reply, be a request (not
another reply), be unreused, share the origin, have a known opposite
direction (measured basis for recorded data), declare a service and object
that the reply's own declarations agree with, have no gap record between
them, and — for link-layer request evidence — parse in isolation into
eligible frames only. A rejected reference decodes with no context, so the
reply is uncorrelated and withdraws the session's values instead of reviving
a previous one; the reason is recorded in the decoded notes and exposed via
`Replay.pairings/1`. An `example` label on recorded data is an annotation,
never an illustrative machine value. Documented manual examples on
derived/synthetic records stay illustrative. No transaction rules beyond
these were invented (the wire is unobserved).

### D31c · S04 (V3–V4) — one measurement policy and a failing-closed boundary

`ScmRecord.Capture.Provenance` is the single policy for a measured setting,
used by the manifest tier and the field-diagnostics section: empty measured
maps stay valid; a measurement needs a positive baud and complete non-blank
evidence whose sources do not appear among configured or software-reported
sources (compared trimmed, case-folded, whitespace-collapsed, so re-spelled
aliases are still shared). Manifests reject violations; legacy field
documents stay readable and report `measured_downgrade` with the tier left
empty. Identifier distinctness is not instrument independence: a reviewer
must still confirm that. Storage: root discovery requires a Git marker plus
the project's `app/mix.exs` signature and otherwise fails with
`{:capture_root_unresolved, …}` (an archive or foreign build tree is never
guessed to `/`); an explicit `:capture_dir` must be absolute; the manifest,
raw source and export must lie inside the approved root and no component
below it may be a symlink (redirection is refused, not followed); raw
sources are size-bounded (`:max_raw_bytes`, default 64 MiB) before reading.
Streaming was not adopted: it would need an open file handle, which the
library's no-write-path guard forbids. Larger recordings need a separately
reviewed importer.

### D31d · S01 — reproduction and real-browser evidence

Clean locked worktree of `4f22053`: dependencies resolved offline from the
Hex cache (network blocked), 179 + 14 tests green, locks unchanged. The fixed
code was re-verified the same way. A real headless Chromium drove the
loopback viewer through the DevTools protocol (`tools/s01_browser_check.mjs`,
host tools only, no project dependency): 44 checks covering the replay
banner, synthetic-only fixture list, cursor commands and seek, withdrawal to
unknown with preserved last-known history, the gap marking a displayed value
stale (a labelled synthetic construction outside the repository, since the
committed fixture interleaves a withdrawal), two independent sessions, and
disconnect/reconnect by stopping and restarting the viewer — after which no
stale session value is displayed. Findings V5–V7 (the Python notebook) are
deliberately untouched and remain open as S05–S06.

## Residual-finding decisions (2026-12-30, D32) — V8–V11 of the follow-up review

Executed offline on the reviewed baseline `1d5a01c` (the follow-up review of
the five-commit D31 delta; the review documents are kept with the owner's
material under `.private/reports/`, not in Git). Each correction was
preceded by failing synthetic regressions: 23 new tests, 21 failures before
the fixes (two controls passed by design). The application architecture,
dependency set, both lockfiles and every protocol hypothesis (D4, D6–D8)
are unchanged. G02 stays open pending owner disposition of the new SHA.

### D32a · V8 — unproven loss scope is global

The v1 evidence map binds losses to offsets and lengths, not to channels.
A gap record therefore may not claim a known direction: admission rejects
any directional gap with `{:gap_direction_not_evidenced, id, direction}`
(`Evidence.place_gap`). As defence in depth, `Replay.decode_events` closes
**every** active parser at a recorded-origin gap regardless of its claimed
direction; synthetic/derived demonstrations keep the direction-specific R1
semantics. A narrower loss scope requires an explicitly defined, verified
channel contract in a future evidence-map version — never an annotation.
Regressions: a candidate frame split across two same-direction records with
the loss attributed to the opposite direction (and to its own direction) is
rejected at admission; a recorded directional gap never bridges a frame nor
leaves another direction's parser alive.

### D32b · V9 — admission is structural; qualification gates replay

`Capture.import/1` keeps returning the full diagnostic stream plus
`evidence.excluded_record_ids`; the new pure
`ScmRecord.Capture.Qualification.qualify/1` is the separate
admission-to-qualification interface. It replaces every excluded record in
place with an unknown-direction gap marker (id, time and provenance
preserved; context marked `"excluded" => true`), so an excluded record can
never become current, never serves as qualified pairing evidence, and
continuity across it is unknown. The diagnostic view is preserved
untouched. Uncertain-byte accounting now counts the **union** of the
uncertain ranges (overlaps counted once) and can never exceed the observed
raw bytes. Regressions: an excluded reply, an uncertain request followed by
a clean reply, an uncertain contributor to a multi-record frame, both
endpoints excluded, and the unchanged no-exclusion case.

### D32c · V10 — non-message records never pair

A gap marker can be neither endpoint of a recorded pair: a reference
written on a gap is rejected explicitly (`{:reference_on_gap, id}`) and
never consumes the referenced request; a gap referenced as a request fails
`{:gap_request_endpoint, ref}`; an empty request payload fails
`{:empty_request_payload, ref}`. Ambiguous candidates (a "request" that is
itself a reply) stay rejected. The resolver's outcome is documented as
**structural/candidate-only** for actual observations: a resolved pair is
not a decoded request proven to match its response until the export format,
channel assignment, time basis, request identity and transaction rule are
independently supported (S07–S09). Illustrative synthetic/manual examples
are untouched.

### D32d · V11 — containment before every read; one bounded read per file

`Capture.import/1` resolves the approved root and enforces the manifest's
containment **before reading it**; raw and export paths are checked before
their reads. `list/1` enforces the same root/symlink boundary before
reading candidates and reports **candidates, never certified captures**
(manifest shape only; byte admission stays exclusive to `import/1`). Every
file must be a regular file; the stat size is rechecked against the bytes
actually read. The export is read once: the new pure `Replay.parse_stream/1`
parses the same binary that is hashed, so the derived digest binds exactly
the parsed bytes — the previous parse-then-rehash window is gone by
construction. Captures are immutable private evidence; a raw source changed
during import is caught by the final rehash. No write-path, open-handle or
device guard was broadened.

### Qualification limit — consistency is not semantic proof

Matching annotations prove internal consistency, not independent channel
identity or clock accuracy; compatible role/service/family declarations in
two records are not a decoded transaction. D4 (both BCC candidates), D6
(explicit word order), D7 (opaque status section) and D8 (session-scoped
invalidation) stay open and unchanged. No production field is validated;
Sprint 3B remains blocked on an admitted recording (G04/F05/G05), and G02
requires the owner's disposition of this work against one SHA.

## Notebook-repair decisions (2026-12-30, D33) — S05–S06 (V5–V7), owner-authorized

The owner (Alvaro Cabo, Paso4) authorized S05–S06 on 2026-12-30, so D30 is
repaired rather than deferred; G02 covers D32 plus the repaired D30 against
one final SHA. Executed entirely offline with failing-before synthetic
regressions (19 new tests; 29 failures before the fixes, four coverage tests
passing by design). The Elixir application, its 247 tests, both lockfiles and
every protocol hypothesis are unchanged. The named reviewer for G02 is
Alvaro Cabo (Paso4); pushing the focused change to `origin/main` for review
was explicitly authorized.

### D33a · S05 (V5) — a snapshot is committed only when fully durable

`Journal.snapshot` writes and fsyncs the raw reply, then every instance row,
and only then increments the committed `samples` count. An interruption
leaves a marked `partial_sample` (attempt number, raw_written, rows_written,
expected_rows) in the manifest; the partial raw file and rows are preserved
for diagnosis, never deleted, and never counted. `closed=true` with matching
hashes alone still does not certify completeness — the committed count and
the partial marker do. A clean marker-only run is valid as markers.

### D33b · S05 — a read-only offline verifier

New `tools/verify_journal.py` (no writes, no host contact) certifies one
journal directory: schema and classification, required file set, exact sizes
and SHA-256, row cardinality, raw-to-row equality (counters, errors, Active),
instance continuity, monotonic timing and query bounds, rate recomputation,
CSV agreement and termination status. It surfaces a polling failure hidden
behind `reason=operator_stop` (V7), recomputes epoch-total rates as total
delta over total eligible elapsed time (never an average of unequal-window
rates), and labels each inter-sample interval against the operator markers
using the conservative window from the first query start through the second
receipt — an interval whose uncertainty crosses a marker is `indeterminate`.
Exit 0 only for a complete, internally consistent journal. A passing
verification is structural, not a calibration claim. Pre-D33 journals lack
the new row fields and are not certified by this stricter verifier; they
remain historical evidence under D30's separate offline review.

### D33c · S06 (V6) — Active, instance policy and rate gating

`Active` is validated (TRUE/FALSE); a missing value stays unknown (`None`),
a malformed value rejects the reply. Access success, expected-instance
evidence and comparison suitability are separate results; `--check` reports
the observed instance count and Active=TRUE count without certifying
identity. The expected-instance policy is **run-relative by default** (the
first successful sample defines the set); an approved plan may tighten it
with `--expect-count N` or `--expect-instance NAME` (repeatable), enforced by
`Counters(expected=…)`. No COM port is ever inferred from a P-label. Rates
require `Active=TRUE` on both endpoint samples and are withheld across any
TRUE/FALSE/unknown change (`rate_withheld="active_not_true"`).

### D33d · S06 (V7) — error gaps, query bounds and failure visibility

An error counter present in one sample and absent in the next breaks error
comparability: the gap is marked (`error_gap`), never silently bridged, and
no reset time or cause is inferred; a decrease is detected only between
adjacent samples sharing the key. Rows record `query_start_ms` alongside
`received_ms`/`query_ms`. Recorder failure modes (failed login, lost master,
late last reply, denial, timeout, bad data after a valid prefix, interrupt,
one recorder per capture parent) are covered by synthetic tests; no real
host is contacted.

### Limits recorded (unchanged operational restrictions)

The exclusive lock is per capture parent and cannot coordinate two laptops.
The 15-minute polling budget starts after connection setup and local marking
can continue afterwards; it is not a tested maximum Windows workload. The
reply limit checks accumulated output on timeout or after the read; bounded
reads were not adopted (no strict memory limit was required). No new XP
observation, serial handle, protocol request or machine change is implied;
Sprint 3B and the hardware gates are unchanged.

## D34 · USB-serial attachment reported; G04 observation plan drafted, no access (2026-12-31)

The owner reported a USB-serial adapter connected to the machine and asked
for a connectivity check. **No port was opened, no byte was sent or received,
and no discovery was performed**: live connection, port opening, discovery
and transmission remain outside the hard scope boundary, and Sprint 3B is
still blocked (no admitted recording). A draft G04 observation plan was
written for owner approval and CNC technician review at
`.private/reports/g04-observation-plan-draft-2026-12-31.md` (git-ignored).
It proposes one bounded, passive, receive-only tap recording with electrical
bit-time measurement first (no baud selected by assumption), a receive-only
recorder that does not exist yet and must be bench-tested offline, and the
F05/G05 custody and admission path. The adapter's attachment point is
unverified; the plan requires technician verification (and removal if it
loads the live link) before anything else. D4, D6–D7, G01–G05 and all
hardware gates are unchanged. This entry records the draft only; it is not
an approval and authorizes no machine access.

## D35 · Adapter identified; disconnected Pi bench enumeration only (2026-12-31)

The owner identified the adapter as a Waveshare USB-to-RS232/485/422/TTL
(SKU 23996, FT232RNL, galvanic isolation), originally attached to the RS232
interface that normally runs to the XP operator PC. Per the owner's
direction it was moved to the bench Raspberry Pi (Nerves Livebook) with the
**DB9 disconnected from the CNC**, and `Circuits.UART.enumerate()` was run
there: `ttyUSB0` = FTDI FT232R (VID 0x0403 / PID 0x6001, serial BG00Y1S3).
This is a disconnected-bench step (F06 territory), not machine access: no
port was opened, nothing was transmitted, and Circuits.UART was used only
inside the Pi firmware — never added to the replay application, whose
no-transport guards and locks are unchanged. The 3.3 V selector affects only
the unused TTL side (vendor wiki verified); RS232 DB9 levels are unaffected.
Enumeration proves USB presence and driver binding only — not wiring, baud,
framing or connectivity. 115200 8O1 stays software-reported (D23); D4/D6–D7
and every G04/F05/G05 gate are unchanged. Evidence: `docs/verification.md`
(2026-12-31 entry); adapter identity added to the draft G04 plan.

## D36 · Standalone receive-only recorder implemented; bench-only (2026-12-31)

Owner-directed development task, executed entirely offline and on the
disconnected bench. New standalone Mix project `recorder/` (app
`:scm_recorder`, version 0.1.0) **outside `app/`**: the replay application,
its reviewed dependency set, locks and no-transport architecture guards are
unchanged (247 tests still green). The recorder's only dependency is
`circuits_uart` 1.7.0, locked in `recorder/mix.lock` — the concrete,
owner-approved need for a receive-only transport.

* **No transmission API**: the `Transport` behaviour has no write callback;
  `NoTransmitTest` scans every lib source for transmit-capable calls. The
  test transmitter is a separate bench script (`recorder/bench/`), never
  referenced by the recorder.
* **Identity by FTDI serial** (BG00Y1S3 for the Waveshare 23996), never by
  `ttyUSB*` name; zero/multiple matches fail closed.
* **Exact bytes** in `raw.bin`; **monotonic µs** `time_us` elapsed from
  session start, UTC kept separately (`receive-log.jsonl`, manifest);
  provenance in `acquisition.json` (adapter identity, port config, bounds,
  versions, digests). Port settings are the `configured` tier only; the
  `measured` tier stays empty — the tool measures nothing electrically.
* **Discontinuities**: a read error/disconnect becomes a **zero-byte loss**
  (unknown quantity — no byte count invented) plus a gap record with
  `context.loss_ref`, then the session stops (no retry). Crashes preserve
  the partial recording marked `closed: false`; an abrupt kill leaves raw +
  log without a manifest.
* **Bounds**: duration (default 300 s), raw bytes (default 512 KiB),
  records (≤ 10 000) and an export budget under the importer's 4 MiB bound;
  SHA-256 of raw and export verified by re-reading; fresh output directory
  only. **Single channel ⇒ direction `unknown`**; no pairing is claimed.
* **Admission compatibility**: exports carry `origin: "recorded"` (the
  acquisition path, not machine provenance) with explicit synthetic
  scope/source labels for bench material. Verified against the real
  pipeline: clean and gap captures import, qualify and decode; altered
  export/raw and unrelated exports are rejected; a capture **generated on
  the Pi under Nerves Livebook** (OTP 29, Elixir 1.20.4) imports on the host
  with all 281 raw bytes accounted. 24 recorder tests, deterministic
  scripted transport and fake clock; no device opened in any test.

G04/G05 are **not** closed or advanced by this work: no machine recording
exists, no wire measurement was made, and machine connection still requires
the approved observation plan. Software receive-only is not electrical
passivity (UART open may assert DTR/RTS); the wiring review remains a G04
blocking item. Evidence: `docs/verification.md` (2026-12-31, D36) and
`.private/reports/recorder-20261231/`.

## D37 · Recorder hardening after owner review; first bench attempts (2026-12-31)

Owner static review of `d0636e1` raised two P1 and two P2 findings and a
cleanup question; all addressed with failing-before regressions, entirely
offline/disconnected-bench. (1) **Provenance**: hardware recordings default
to `bench-recording` ("DB9 disconnected from CNC … not machine evidence");
field provenance requires `--field --plan-ref <approved G04 reference>`,
recorded in `acquisition.json` — the flag records a claim, it grants no
machine access. (2) **Storage errors**: every open/write/sync/close/re-read
is checked; failures preserve durable evidence, mark the manifest
`closed: false` with a `storage_error` reason and return an error — never a
successful-finalize report. (3) **Timing semantics**: `time_us` is
application receive time (OS/UART buffer read), not wire time;
`resolution_us` is the clock unit; USB/buffering latency is unquantified —
stated in `acquisition.json` and the manifest's loss indicators.
(4) **Livebook loopback notebook** (`recorder/bench/loopback.livmd`,
generated with embedded sources) provides the Pi-side hardware check.
(5) **Cleanup**: `Transport.UART.close/1` closes the port and stops its
GenServer (no process leak across sessions); `Transport.Handle` closes the
port only — the harness owns and stops that GenServer.

Suites: recorder **34 tests** (was 24), app **247** unchanged, locks
untouched. Physical bench: Pi UTC within +0.035 s ± 0.057 s of the host
(round-trip measurement); adapter identity re-confirmed (BG00Y1S3);
**loopback attempt 1 FAILED — plug not fitted**: 14 noise bytes on a
floating RX arrived before the transmit, session finalized cleanly with 0
losses (recorder preserved what it saw, no filtering).
*[Superseded by D38: the setup description was wrong — the NUM was powered
and W35A1 attached to the adapter; the write went toward the controller.
The diagnosis "plug not fitted / floating RX" is withdrawn; see D38 and
the incident note.]* Diagnostic kept
under `.private/reports/recorder-20261231/loopback-attempt-1/`. Next
physical action: fit/verify the TX→RX plug and re-run. G04/G05 not
advanced; single-channel direction stays `unknown`; D4/D6–D7 unchanged.

## D38 · Attempt-1 record corrected; bench safeguards; evidence searches (2026-12-31)

**Supersedes D37's loopback diagnosis.** The owner reports that during
"loopback attempt 1" the **NUM was powered, W35A1 was attached to the
Waveshare, and the XP serial port was disconnected**: the harness
attempted a 548-byte write toward the controller, not a disconnected
loopback. Delivery and interpretation by the NUM are unknown; the owner
observed no unexpected movement and reported a successful calibration
after restoring XP. The "plug not fitted / floating RX" diagnosis is
withdrawn; the timing facts stand (first chunk at +15.5 ms preceded the
*programmed* +150 ms write; the actual write timestamp was not recorded —
a harness gap now fixed). The 14 bytes (`00 00 10 05 01 …`) remain
**source-unidentified and uninterpreted**; the incident is excluded from
normal traffic, loopback qualification, pairing and G05. A CNC technician
must review the unintended transmission before production use. Original
evidence hash-preserved and unchanged; incident note:
`.private/reports/recorder-20261231/incident-note-20261231.md`.

**Safeguards (regressions first, 9 new fake-transport tests):** bench
scripts and the regenerated Livebook notebook are hardware-free by
default; a fresh single-use typed confirmation follows a physical
checklist (software cannot verify wiring); the transmitter waits for the
session's `on_ready` signal (never a timer); failed setup aborts pending
writes; every exit releases the port and stops the GenServer; script and
notebook share `BenchCheck.evaluate/1` pass criteria (transmitter
completed, closed `duration_limit` session, 548 byte-exact bytes,
independently computed SHA-256 match, zero gaps/losses). Transmit code
stays in `bench/`, outside `lib/` and `app/`. Recorder suite: **43 tests**;
app 247 and notebook 33 unchanged; locks unchanged.

**Offline searches:** W35A1 is absent from the corpus (the NUM-manual
"W35" hits are %W35.x PLC words); best leads are sheet 64/P36 (PC↔CNC
crossover) and the W30SQx cable-schedule family (sheets 92–93) — the
W35A1 schedule sheet is not yet photographed. No existing serial trace on
disk (Portmon attach failed, Y16); F01 must ask the SCM/NUM service
contact. G02 package and G01 proposal prepared
(`.private/reports/d38-20261231/`); both gates stay open. G04/G05 not
advanced; single-channel direction stays `unknown`.

## D1 · Private material location

The README's proposed layout (`.private/originals`, `.private/research`) was
not used. The owner keeps the extracted evidence package, the Xilog Plus
setup, the Schneider documents and the Windows driver under `docs/`. Decision:
leave the files where the owner placed them (nothing moved, nothing deleted)
and make `docs/` **ignore-by-default**: `.gitignore` whitelists only
`docs/decisions.md` and `docs/verification.md`. The duplicate session document
at the repository root is byte-identical (SHA-256 `eb33052f…`) to the copy
inside the evidence package and is ignored as well. `git check-ignore` was
verified against each private path before the first commit.

*Superseded in part by D26 (2026-12-28):* the private corpus was moved
from `docs/` to `.private/docs/` (single private root); `docs/` now holds
only the two tracked logs, and the root session duplicate was removed
after byte-identity verification. The ignore-by-default whitelist remains
as a safety net.

## D2 · Toolchain pinning

`flake.lock` was generated on the development host (nixpkgs `cdaea047`,
`nixos-unstable`) and committed before any code. The lock is never updated
silently. `nix flake check` passes for `x86_64-linux`; `aarch64-linux` is
**not** verified on this host (see `verification.md`).

## D3 · Zero dependencies

`app/mix.exs` keeps `deps: []`. Fixture JSON is parsed with the Erlang/OTP 28
stdlib `:json` module. Note for future readers: on this OTP release
`:json.decode/1` returns the decoded term directly and raises on malformed
input (no `{:ok, _}` tuple); `Replay.decode_json/1` wraps both behaviors.
A Hex package (e.g. a JSON library) may be introduced later only when a
concrete need is documented.

## D4 · Both BCC hypotheses are kept, neither is selected

NUM 938880 §5.3.1 (printed p. 40) prints "sum modulo 250"; the Télémécanique
reference §6.2 (printed p. 36) prints "somme modulo 256". Both count the
second `<DLE>` of a doubled escape pair. `ScmRecord.Protocol.Link.Checksum`
always evaluates both residues and every frame event reports
`pass_mod_250`, `pass_mod_256`, `pass_both`, `pass_neither` and whether the
sum *distinguishes* the two hypotheses (`Link.summarize/1`). A frame passing
one hypothesis is a property of a printed formula, not of the machine. The
arithmetic fixtures (249 indistinguishable, 261 → 11 vs 5) are implemented
exactly as supplied and gate this behavior.

## D5 · Candidate link framing, recovery metadata and the trust gate

The parser follows the candidate structure of 938880 §5.3 (pp. 40–45):
`<DLE><ENQ><addr>` polls, standalone EOT/ACK/NAK, data frames
`<DLE><STX> … <DLE><ETX><BCC>` with doubled `<DLE>` escaping. The frame close
is `<DLE><ETX><BCC>`; the **declared length is a consistency check, not the
scan terminator**: the printed relation "length = TPDU + 6" reconciles with
type (1) + distant address (5), so the parser compares the declared length
with the observed unescaped body size and reports disagreement as
`:length_mismatch` while retaining the raw bytes. A corrupted length can
therefore never truncate or extend a frame silently.

*Amended after review:* the resynchronization policy is **maximal
visibility** — on damage the parser emits the malformed event with its raw
bytes and explicit recovery metadata (`policy: :rescan_from_next_input_byte`,
`damaged_bytes_retained`, `resumed_scan_at_offset`), then resumes scanning;
the damaged structure's tail surfaces as noise until the next recognized
delimiter, never silently discarded or repaired. Buffering stays bounded
(`:max_frame_bytes`, default 512; overflow surfaced as `:oversized` with the
same recovery metadata) and `:incomplete` events report
`{:buffered_bytes, n}` against that bound, so partial input can always be
traced back to its recording offsets (provenance preserved end to end).

`Link.frame_trusted?/1` is the eligibility gate for any future routing of
link events into trusted replay state: only structurally complete frames
whose declared length agrees **and** which pass at least one printed BCC
hypothesis are eligible; malformed, incomplete, length-mismatched and
BCC-failing events never are. Tests prove it at two levels: unit tests over
every disqualifying event kind, and a replay-level test in which a
length-damaged frame whose BCC still passes one hypothesis is surfaced,
reported untrusted, and never reaches state. In this sprint link events are
diagnostic only and never become state at all.

## D6 · Application decoding requires explicit context

Following FIRST-SPRINT and 938914 pp. 11, 17–18: a positive read-object reply
(`0x66`) alone does not identify its object. Decoding needs an explicit
context (documented segment number + word order). Without it the result is
`:unknown_context` with no values. Word order (938914 p. 11 low-byte-first)
is an **explicit recorded assumption**, never a default: a context without a
word order is refused. Only segment 181 (current programme number,
938914 p. 24) is modelled; other segments stay `:unsupported` with raw bytes
preserved.

## D7 · Unit-status data section stays opaque

938914 p. 29 declares a 32-byte data section whose listed components appear
to sum to 29 (22 + 1 + 1 + 1 + 1 + 2 + 1). The contradiction is unresolved,
so the reducer interprets **only the mask-valid status bits** and keeps the
32-byte data section and the 16-byte specific field as raw binaries. No
offset is guessed.

## D8 · Provenance-aware, session-scoped invalidation with preserved last-known values

*Replaced after review (the original decision withdrew all displayed values
unconditionally).*

Following FIRST-SPRINT and 938914 pp. 11, 17–18: a positive read-object reply
(`0x66`) alone does not identify its object. Every observation records which
**communication session** set it (`Observation.session`, from the replay
stream's `session` identity), and every state event carries the session it
belongs to. When an uncorrelated reply arrives — scope unknown — the reducer
withdraws every observation **dependent on the same communication session**
to `:unknown` with an explanatory note; observations belonging to other
sessions are untouched, because the event has no provenance link to them.
Keyed invalidation (a negative answer, or a context that states the family
but not the word order) is scoped the same way. This still implements the
fixture requirement exactly: the same bytes `66 00 53 00` show 83 with
context and unknown without it — the previous value is never shown as
current.

**Last-known observations are preserved separately from current values**:
each displayed value is stored in a distinct last-known record at display
time, withdrawal and gaps never erase it, and `State.fetch_last_known/2`
exposes it for review while `State.fetch/2` never reports it as current.

## D9 · Gaps stale only what was displayed, in the affected session

A gap marker (recording gap/disconnection) marks the affected session's
observations that were actually displayed as `:stale`, keeping the value and
its last reliable timestamp. Unknown facts stay `:unknown` — a gap cannot make
a missing fact "expired", it never invents a fresh sample, and it never
touches another session's observations.

## D10 · Observer deferred until Sprint 2

*Confirmed after review.* `ScmRecord.Observer` (the optional OTP wrapper
around replay) is deferred **until Sprint 2**, not abandoned. The pure
functions are fully tested; an OTP layer around them adds no tested behavior
in this sprint. The supervision tree is empty by design. Sprint 2 may
introduce it as a replay-only process — still without any transport, device
or control function.

## D11 · Fixtures provenance

`app/test/fixtures/examples.json` is a verbatim copy of the evidence
package's `fixtures/examples.json` (SHA-256 `ba12dc59…`), which labels itself
"Synthetic application fragments and arithmetic only. Not captured." The two
stream fixtures (`stream-application.json`, `stream-link.json`) are
constructed in this repository from the manual examples and are labelled
record-by-record as `synthetic` or `derived` with document locators. A
privacy test (`ScmRecord.PrivacyTest`) enforces the synthetic/derived-only
rule, the absence of owner paths, zero dependencies and the absence of
transport references in `lib/`.

## D12 · Photographic verification outstanding

**The photographic evidence has not been verified.** The session environment
cannot render WebP images, so the bookmarked photos (P07, P11, P23, P27, P36
and the rest) have not been inspected as images by this agent. The session
document's transcriptions and SOURCES.md's photo concordance were used as
**secondary aids only** — they are not independently verified images, and
no code decision relies on them beyond what the manuals themselves state.
Visual confirmation of the photos (machine identity, driver dialogs, wiring
sheet 64) remains **outstanding work**, to be done by the owner or in a
session with image support, before any claim that depends on the photographs
is treated as verified.

*Partial progress (2026-12-28):* this agent visually verified six key photos
of the **new** field-visit bundle — Y07 (sheet 28, 30SP1, %I1505.0/95.2),
Y08 (typed %i1505.0, no returned value), Y16 (Portmon attach failure),
Y25 (DUNTLW registry values), Y29 (WMI COM1/COM2 settings) and Y33
(S05–S07 counters and XP clock times); the transcriptions match. The
remaining new-visit photos and the **original atlas** are still un-audited
by this agent; D12 stays open for them.
