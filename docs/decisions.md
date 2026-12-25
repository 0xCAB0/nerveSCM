# Decisions — SCM Record 132 TV, sprint 1

Engineering decisions for the offline replay/decoder library, with their
evidence. Anything not verified is recorded as open, never as assumed fact.
Source locators are document IDs and page numbers; the private evidence
package itself stays outside version control.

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

## D5 · Candidate link framing and the declared length

The parser follows the candidate structure of 938880 §5.3 (pp. 40–45):
`<DLE><ENQ><addr>` polls, standalone EOT/ACK/NAK, data frames
`<DLE><STX> … <DLE><ETX><BCC>` with doubled `<DLE>` escaping. The frame close
is `<DLE><ETX><BCC>`; the **declared length is a consistency check, not the
scan terminator**: the printed relation "length = TPDU + 6" reconciles with
type (1) + distant address (5), so the parser compares the declared length
with the observed unescaped body size and reports disagreement as
`:length_mismatch` while retaining the raw bytes. A corrupted length can
therefore never truncate or extend a frame silently. Buffering is bounded
(`:max_frame_bytes`, default 512); overflow is surfaced as `:oversized` and
the parser resynchronizes by scanning, leaving the remainder visible as
noise. Resynchronization never repairs: everything consumed is retained in
events with stream offsets.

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

## D8 · Uncorrelated replies withdraw displayed values

A generic read-object reply cannot establish which object it describes, so
`Replay.to_state_events/1` routes it with key `:all` and the state reducer
withdraws **every** currently displayed observation (quality `:unknown`,
value `nil`, explanatory note, prior value kept only in the append-only
history). This implements the fixture requirement that the same bytes
`66 00 53 00` show 83 with context and unknown without it — the previous
value is never shown as current.

## D9 · Gaps stale only what was displayed

A gap marker (recording gap/disconnection) marks observations that were
actually displayed as `:stale`, keeping the value and its last reliable
timestamp. Unknown facts stay `:unknown` — a gap cannot make a missing fact
"expired" and never invents a fresh sample.

## D10 · Observer deferred

`ScmRecord.Observer` (optional OTP wrapper around replay) is intentionally
not implemented in this sprint. The pure functions are tested; an OTP layer
would add no tested behavior yet. The supervision tree is empty by design.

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

## D12 · Photos inspected via transcription only

The session environment cannot render WebP images, so the bookmarked photos
(P07, P11, P23, P27, P36 and the rest) were reviewed through the session
document's transcriptions, SOURCES.md's photo concordance and the atlas
index, not pixel-by-pixel by this agent. This is recorded as a verification
limit, not as full inspection.
