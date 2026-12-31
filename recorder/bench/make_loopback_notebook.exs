# Generates bench/loopback.livmd — a self-contained Nerves Livebook
# notebook for the disconnected hardware loopback check (D38).
#
# Safety structure: opening/evaluating the notebook never arms the
# transmitter. Early cells are hardware-free (module load, parameters,
# USB enumeration only). A fresh single-use token is generated only after
# the physical checklist; the hardware cell requires the typed token and
# clears it after one run. The transmitter waits for recorder readiness.
#
# Run from recorder/:  elixir bench/make_loopback_notebook.exs

dir = __DIR__
lib = Path.join(dir, "../lib")

order = [
  "scm_recorder/clock.ex",
  "scm_recorder/transport.ex",
  "scm_recorder/transport/uart.ex",
  "scm_recorder/transport/handle.ex",
  "scm_recorder/transport/synthetic.ex",
  "scm_recorder/device_selector.ex",
  "scm_recorder/bench_check.ex",
  "scm_recorder/export.ex",
  "scm_recorder/session.ex",
  "scm_recorder.ex"
]

bundle =
  Enum.map_join(order, "\n", &File.read!(Path.join(lib, &1))) <>
    "\n" <> File.read!(Path.join(dir, "harness.ex"))

b64 = Base.encode64(bundle)

notebook = """
# Hardware loopback — Waveshare FTDI adapter (BENCH ONLY)

**!!! BENCH ONLY !!!** This notebook verifies the adapter's real RS232
transmit/receive path on an **isolated bench**. It grants no machine
access; G04 (owner approval + CNC technician review) remains the gate.

**Opening or scrolling this notebook never arms the transmitter.** The
hardware cell runs only after a fresh, typed confirmation, and the
confirmation is single-use. A software confirmation cannot verify wiring:
a person must physically check the items below first.

| Parameter | Expected result |
|---|---|
| Baud rate | 115200 (bench setting; **not** evidence of CNC settings) |
| Configuration | 8O1 |
| Transmitted bytes | 548 |
| Received bytes | 548 |
| Byte comparison | Exact match |
| SHA-256 | Identical (independently computed) |
| Discontinuities | 0 |
| Session | closed, stop reason `duration_limit` |
| Transmitter | completed (ready-synced, never timer-started) |

A PASS validates the adapter and recorder on the bench only. It does not
establish CNC settings; single-channel data keeps direction `unknown`
(no request/reply pairing). Host admission is a separate later check.

## 1. Load the recorder modules (embedded; hardware-free)

```elixir
Code.compile_string(Base.decode64!("#{b64}"))
```

## 2. Parameters (hardware-free)

```elixir
serial = "BG00Y1S3"
speed = 115_200
out_dir = "/tmp/loopback-" <> Integer.to_string(System.system_time(:second))
```

## 3. Adapter identity by serial (USB enumeration only; no port opened)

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

## 4. Physical checklist, then generate a fresh confirmation token

**Verify physically before continuing:**

1. The DB9 is **disconnected from the CNC and from the XP operator PC**.
2. A **verified loopback plug** is fitted: TX→RX, DB9 pins 2–3.
3. The adapter is the labelled test adapter (Waveshare FTDI).

```elixir
token = ScmRecorder.BenchCheck.new_token()
IO.puts("Fresh confirmation token: " <> token)
token
```

## 5. Type the token (single-use; mismatch raises before any hardware)

```elixir
entered = Kino.Input.text("Confirmation token from step 4") |> Kino.Input.read()
:ok = ScmRecorder.BenchCheck.confirm(token, entered)
```

## 6. Run the guarded loopback session

Requires the fresh confirmation; the transmitter waits for the recorder's
readiness signal; every exit aborts pending writes and releases the port.
The token is consumed here — re-run steps 4–5 for another attempt.

```elixir
{:ok, result} =
  ScmRecorder.BenchHarness.run(
    token: token,
    entered: entered,
    serial: serial,
    speed: speed,
    out_dir: out_dir,
    duration_ms: 2000
  )

token = nil
entered = nil
result.verdict
```

## 7. Shared pass criteria (same checks as bench/loopback.exs)

```elixir
for {check, ok} <- result.checks do
  IO.puts((if ok, do: "PASS ", else: "FAIL ") <> Atom.to_string(check))
end

%{
  verdict: result.verdict,
  transmitter: result.transmitter,
  session: result.session,
  received_bytes: if(result.raw, do: byte_size(result.raw), else: nil),
  expected_bytes: ScmRecorder.BenchCheck.expected_bytes(),
  raw_sha256:
    if(result.raw, do: :crypto.hash(:sha256, result.raw) |> Base.encode16(case: :lower)),
  payload_sha256: :crypto.hash(:sha256, result.payload) |> Base.encode16(case: :lower),
  capture_dir: out_dir
}
```

## 8. After a PASS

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
