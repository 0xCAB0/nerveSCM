# BENCH LOOPBACK CHECK — SEPARATE FROM THE RECORDER.
#
# !!! BENCH ONLY !!!  DB9 loopback plug (TX->RX, pins 2-3) on the
# Waveshare adapter; the DB9 must NOT be connected to the CNC or the XP
# PC. Machine access requires the approved G04 observation plan.
#
# One adapter, one UART: this harness owns the port. The separate
# transmitter task writes a deterministic synthetic pattern through the
# harness handle while the recorder (Transport.Handle, receive-only)
# reads it back through the loopback plug. The recorder itself never
# writes. Afterwards the received raw bytes are compared with the
# transmitted pattern.
#
# Usage (from recorder/, in the development shell):
#   mix run bench/loopback.exs -- --out /tmp/opencode/loopback-check --serial BG00Y1S3

{opts, _rest, _invalid} =
  OptionParser.parse(System.argv(),
    strict: [serial: :string, speed: :integer, out: :string]
  )

serial = Keyword.get(opts, :serial, "BG00Y1S3")
speed = Keyword.get(opts, :speed, 115_200)
out = Keyword.get(opts, :out) || raise "--out DIR is required"

expected_identity = %{
  serial_number: serial,
  manufacturer: "FTDI",
  vendor_id: 1027,
  product_id: 24577
}

{:ok, name} = ScmRecorder.DeviceSelector.select(Circuits.UART.enumerate(), expected_identity)

ramp = for i <- 0..255, into: <<>>, do: <<i>>
# Deterministic 548-byte synthetic payload: 2 x 256-byte ramp + 36-byte label.
payload = :binary.copy(ramp, 2) <> "nerveSCM bench loopback (synthetic)\n"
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

stamp = Calendar.strftime(DateTime.utc_now(), "%Y%m%dT%H%M%SZ")

config = %{
  transport: ScmRecorder.Transport.Handle,
  clock: ScmRecorder.Clock.System,
  expected_identity: expected_identity,
  port_opts: [handle: pid, speed: speed, data_bits: 8, parity: :odd, stop_bits: 1],
  out_dir: out,
  capture_id: "bench-loopback-#{stamp}",
  scope: "synthetic-bench-loopback",
  source_label: "bench loopback (synthetic; not machine evidence)",
  max_duration_ms: 2000,
  read_timeout_ms: 100
}

{:ok, summary} = ScmRecorder.Session.run(config)
:ok = Task.await(transmitter)
# The harness owns the GenServer: close happened inside the session; stop it here.
GenServer.stop(pid)

raw = File.read!(Path.join(out, "raw.bin"))

IO.puts("capture: #{summary.capture_id}")
IO.puts("raw bytes: #{summary.raw_bytes}, stop: #{summary.stop_reason}")
IO.puts("expected sha256: #{Base.encode16(:crypto.hash(:sha256, payload), case: :lower)}")
IO.puts("raw sha256:      #{summary.raw_sha256}")

if raw == payload do
  IO.puts("PASS: received bytes equal the transmitted synthetic pattern exactly")
else
  IO.puts("FAIL: received #{byte_size(raw)} bytes, expected #{byte_size(payload)}")
  IO.puts("raw preview: #{Base.encode16(binary_part(raw, 0, min(32, byte_size(raw))))}")
  exit({:shutdown, 1})
end
