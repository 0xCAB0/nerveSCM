# ScmRecord — offline replay and decoding library

Pure Elixir library that explains **synthetic or previously recorded** data
for the SCM Record 132 TV / NUM Power 1040W research project. It never opens
a serial port, socket or device; there is no transport anywhere in it.

```bash
mix format --check-formatted
mix compile --warnings-as-errors
mix test
```

Pipeline:

```elixir
{:ok, events, state} = ScmRecord.observe("test/fixtures/stream-application.json")
```

Modules:

| Module | Responsibility |
|---|---|
| `ScmRecord.Replay.Record` | Immutable source records (origin, direction, time, payload, provenance) |
| `ScmRecord.Replay` | Deterministic file-based ingestion and replay; never a transport |
| `ScmRecord.Protocol.Link` | Bounded incremental candidate link parser; raw bytes, offsets and both BCC hypotheses retained |
| `ScmRecord.Protocol.Link.Checksum` | The two documented BCC candidates (mod 250 vs mod 256), never selecting one |
| `ScmRecord.Protocol.Application` | Context-aware interpretation of application fragments; unknown fields stay raw |
| `ScmRecord.State` | Pure reducer; unknown, incomplete, ambiguous and stale results stay visible |

Every protocol structure here is a **candidate** transcribed from the
printed NUM manuals (938880/2, en-938914/0); no capture from the machine
exists to validate it. See `docs/decisions.md` and `docs/verification.md`
in the repository root.
