# Generates bench/loopback.livmd — a self-contained Nerves Livebook
# notebook for the disconnected hardware loopback check (D37 P2).
# The recorder library sources are embedded (base64) so the notebook needs
# no repository access on the device. Run from recorder/:
#   elixir bench/make_loopback_notebook.exs

dir = __DIR__
lib = Path.join(dir, "../lib")

order = [
  "scm_recorder/clock.ex",
  "scm_recorder/transport.ex",
  "scm_recorder/transport/uart.ex",
  "scm_recorder/transport/handle.ex",
  "scm_recorder/transport/synthetic.ex",
  "scm_recorder/device_selector.ex",
  "scm_recorder/export.ex",
  "scm_recorder/session.ex",
  "scm_recorder.ex"
]

bundle = Enum.map_join(order, "\n", &File.read!(Path.join(lib, &1)))
b64 = Base.encode64(bundle)

notebook = """
# Hardware loopback — Waveshare FTDI adapter (BENCH ONLY)

**!!! BENCH ONLY !!!** Fit a verified RS232 loopback plug (DB9 TX→RX,
pins 2–3) on the Waveshare adapter. The DB9 must **NOT** be connected to
the CNC or the XP operator PC. Machine access requires the approved G04
observation plan; this notebook grants nothing.

This notebook verifies the adapter's real RS232 transmit/receive path
(not just USB enumeration). The recorder itself never transmits: the
separate transmitter task below writes through the harness-owned port
handle while the recorder reads via `Transport.Handle`.

| Parameter | Expected result |
|---|---|
| Baud rate | 115200 (bench setting; **not** evidence of CNC settings) |
| Configuration | 8O1 |
| Transmitted bytes | 548 |
| Received bytes | 548 |
| Byte comparison | Exact match |
| SHA-256 | Identical |
| Discontinuities | 0 |

A passing result validates the adapter and recorder on the bench. It does
**not** establish that the CNC uses these settings, and single-channel
data keeps direction `unknown` (no request/reply pairing).

## 1. Load the recorder modules (embedded, no repo needed)

```elixir
Code.compile_string(Base.decode64!("#{b64}"))
```

## 2. Parameters (edit if needed)

```elixir
serial = "BG00Y1S3"
speed = 115_200
out_dir = "/tmp/loopback-" <> Integer.to_string(System.system_time(:second))
```

## 3. Confirm adapter identity (by serial, never by name alone)

```elixir
expected_identity = %{
  serial_number: serial,
  manufacturer: "FTDI",
  vendor_id: 1027,
  product_id: 24577
}

devices = Circuits.UART.enumerate()
{:ok, name} = ScmRecorder.DeviceSelector.select(devices, expected_identity)
{name, devices[name]}
```

## 4. Run the loopback session (transmitter separate from recorder)

```elixir
ramp = for i <- 0..255, into: <<>>, do: <<i>>
payload = :binary.copy(ramp, 2) <> "nerveSCM bench loopback (synthetic)\\n"
548 = byte_size(payload)

{:ok, pid} = Circuits.UART.start_link()

:ok =
  Circuits.UART.open(pid, name,
    speed: speed,
    data_bits: 8,
    parity: :odd,
    stop_bits: 1,
    active: false
  )

transmitter =
  Task.async(fn ->
    Process.sleep(150)
    :ok = Circuits.UART.write(pid, payload)
    Process.sleep(400)
    :ok
  end)

config = %{
  transport: ScmRecorder.Transport.Handle,
  clock: ScmRecorder.Clock.System,
  expected_identity: expected_identity,
  port_opts: [handle: pid, speed: speed, data_bits: 8, parity: :odd, stop_bits: 1],
  out_dir: out_dir,
  capture_id: "bench-loopback-" <> Integer.to_string(System.system_time(:second)),
  scope: "synthetic-bench-loopback",
  source_label: "bench loopback (synthetic; not machine evidence)",
  max_duration_ms: 2000,
  read_timeout_ms: 100
}

{:ok, summary} = ScmRecorder.Session.run(config)
:ok = Task.await(transmitter)
GenServer.stop(pid)
summary
```

## 5. Verify: exact bytes, SHA-256, zero discontinuities

```elixir
raw = File.read!(Path.join(out_dir, "raw.bin"))
tx_sha = :crypto.hash(:sha256, payload) |> Base.encode16(case: :lower)

result = %{
  received_bytes: byte_size(raw),
  expected_bytes: 548,
  exact_match: raw == payload,
  sha256_match: summary.raw_sha256 == tx_sha,
  discontinuities: summary.losses,
  stop_reason: summary.stop_reason,
  raw_sha256: summary.raw_sha256,
  transmitted_sha256: tx_sha,
  capture_dir: out_dir
}

if raw == payload and summary.losses == 0 do
  IO.puts("PASS: 548 bytes, exact match, identical SHA-256, 0 discontinuities")
else
  IO.puts("FAIL: check the loopback plug (TX->RX, pins 2-3) and adapter settings")
end

result
```

## 6. After a PASS

Copy the capture directory to the host's private capture root and admit it
through the real pipeline (from `app/`, inside `nix develop`):

```text
scp -r livebook@<pi>:/tmp/loopback-<stamp> <repo>/.private/captures/
mix run -e 'ScmRecord.Capture.import("<repo>/.private/captures/loopback-<stamp>/capture.manifest.json")'
```

Record the outcome (hashes, byte counts, plug identity, clock check) in
`docs/verification.md`. This bench result never closes G04/G05.
"""

path = Path.join(dir, "loopback.livmd")
File.write!(path, notebook)
IO.puts("wrote #{path} (#{byte_size(notebook)} bytes)")
