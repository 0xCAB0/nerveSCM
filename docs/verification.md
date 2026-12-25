# Verification — SCM Record 132 TV, sprint 1

Evidence log for the first offline milestone. Everything below was actually
executed on the development host unless explicitly marked otherwise. Nothing
in this sprint touched a machine, a serial port, a legacy binary or the
network.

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
