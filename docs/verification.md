# Verification — SCM Record 132 TV, sprint 1

Evidence log for the first offline milestone. Everything below was actually
executed on the development host unless explicitly marked otherwise. Nothing
in this sprint touched a machine, a serial port, a legacy binary or the
network.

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
mix test                        # 62 tests, 0 failures
```

Full suite output: `62 tests, 0 failures` (async suites; ExUnit seeds vary,
results deterministic). All tests run offline; no serial device, port,
socket or dependency download is involved (enforced by
`ScmRecord.PrivacyTest`).

## The five supplied fixtures (FIRST-SPRINT acceptance)

Driven from the verbatim copy of `fixtures/examples.json`:

| Fixture | Required behavior | Verified result |
|---|---|---|
| `programme-83` | 83 only with documented context, assumed little-endian order, illustrative quality | `programme_number = 83`, quality `:illustrative`, `byte_order = :little` recorded as an explicit assumption, source `938914.pdf p. 18` |
| `uncorrelated-reply` | Same bytes → unknown programme; previous value not current | quality `:unknown_context`, values empty; end-to-end the displayed 83 is withdrawn to `:unknown`/`nil` with an explanatory note |
| `short-word` | Truncation → incomplete, no invented zero | quality `:incomplete`, raw fragment preserved `<<0x53>>`, no programme value |
| `ambiguous-small-sum` | 249 → equal residues, no distinction | `mod_250 = 249`, `mod_256 = 249`, `distinguishing? = false` |
| `distinct-residues` | 261 → 11 vs 5 | `mod_250 = 11`, `mod_256 = 5`, `distinguishing? = true` |

## Remaining FIRST-SPRINT acceptance checks

| Check | Verified behavior |
|---|---|
| Chunk boundaries | `ScmRecord.LinkTest` feeds one stream whole, byte-by-byte, and at **every** split point; events are identical (kind, status, raw, offsets, BCC verdicts) |
| Escapes and corrupted length | Doubled `<DLE>` unescapes and counts twice in the BCC sum; a lying length byte yields `:length_mismatch` with raw retained; an invalid escape yields `:malformed` with raw retained and the parser resynchronizes; an oversized frame is bounded and surfaced |
| Direction gap / stale data | A gap marker marks displayed facts `:stale` with their last reliable timestamp; unknown facts stay `:unknown`; no fresh sample is invented |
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
final: value=nil quality=:unknown
```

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
5. **Photos not visually inspected by this agent** (no image rendering in
   the session environment); the session's transcriptions and concordance
   were used instead.
6. **ARM/Pi not verified.** The flake checks pass on x86_64 only; a native
   aarch64 run is required before any ARM claim.
7. **`ScmRecord.Observer` not implemented** (deferred by decision D10; the
   pure pipeline is fully tested without it).
