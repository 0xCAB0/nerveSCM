# Decisions — SCM Record 132 TV, sprint 1

Engineering decisions for the offline replay/decoder library, with their
evidence. Anything not verified is recorded as open, never as assumed fact.
Source locators are document IDs and page numbers; the private evidence
package itself stays outside version control.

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
