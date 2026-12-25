# ScmRecord — offline replay, decoding and local observer

Elixir project for the SCM Record 132 TV / NUM Power 1040W research. It
explains **synthetic or previously recorded** data. There is no serial port,
UART, machine command or control path anywhere in it.

## Architecture

| Layer | Modules | Rule |
|---|---|---|
| Protocol engine (pure) | `ScmRecord.Replay.*`, `ScmRecord.Protocol.*`, `ScmRecord.State` | Domain logic; no web framework, no I/O beyond reading fixture files |
| Replay sessions (OTP) | `ScmRecord.Observer`, `ScmRecord.Observer.Session`, `ScmRecord.Observer.Snapshot` | Supervised, replay-only; deterministic timer-free cursor |
| Local viewer (web) | `ScmRecordWeb.*` | Phoenix LiveView presentation over the engine; loopback only; no database; no asset pipeline |

`ScmRecord.ArchitectureTest` enforces that the engine never references the
web layer and that the web layer contains no persistence.

## Commands

```bash
mix format --check-formatted
mix compile --warnings-as-errors
mix test
```

Local replay-only viewer (development, loopback `127.0.0.1:4100`):

```bash
cd app
mix phx.server
# then open http://127.0.0.1:4100/observer
```

Start the server from `app/` (LiveView's shipped JavaScript is served from
`deps/` in development; no esbuild/node build step exists). Tests run with
`server: false` and open no socket.

## Engine pipeline

```elixir
{:ok, events, state} = ScmRecord.observe("test/fixtures/stream-application.json")
```

All protocol structures are **candidates** transcribed from the printed NUM
manuals (938880/2, en-938914/0); no capture from the machine exists to
validate them. See `docs/decisions.md` and `docs/verification.md` in the
repository root.
