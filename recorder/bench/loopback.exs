# BENCH LOOPBACK CHECK — SEPARATE FROM THE RECORDER.
#
# !!! BENCH ONLY !!!  Requires ALL of the following, physically verified
# by a person BEFORE arming:
#   1. the DB9 is DISCONNECTED from the CNC and from the XP operator PC;
#   2. a verified RS232 loopback plug (TX->RX, DB9 pins 2-3) is fitted;
#   3. the adapter is the labelled test adapter (Waveshare, FTDI BG00Y1S3).
# A software confirmation cannot verify wiring. Machine access requires
# the approved G04 observation plan; this script grants nothing.
#
# Default behaviour is hardware-free: without a fresh, correctly typed
# confirmation token the script exits without opening any port. The
# transmitter waits for the recorder's readiness signal (never a timer),
# and every exit path aborts pending writes and releases the port.
#
# Usage (from recorder/, in the development shell):
#   mix run bench/loopback.exs -- --out /tmp/opencode/loopback-check

Code.require_file(Path.join(__DIR__, "harness.ex"))

{opts, _rest, _invalid} =
  OptionParser.parse(System.argv(), strict: [serial: :string, speed: :integer, out: :string])

out = Keyword.get(opts, :out) || raise "--out DIR is required"
serial = Keyword.get(opts, :serial, "BG00Y1S3")
speed = Keyword.get(opts, :speed, 115_200)

token = ScmRecorder.BenchCheck.new_token()

IO.puts("""
BENCH LOOPBACK — PHYSICAL CHECKLIST (verify before typing the token):
  [ ] DB9 disconnected from the CNC and the XP PC
  [ ] Verified loopback plug fitted: TX->RX, DB9 pins 2-3
  [ ] Labelled test adapter (Waveshare FTDI, serial #{serial})

Fresh confirmation token: #{token}
""")

entered =
  case IO.gets("Type the token to arm the bench transmitter (anything else aborts): ") do
    :eof -> ""
    line -> line |> to_string() |> String.trim()
  end

case ScmRecorder.BenchHarness.run(
       uart: Circuits.UART,
       transport: ScmRecorder.Transport.Handle,
       token: token,
       entered: entered,
       serial: serial,
       speed: speed,
       out_dir: out,
       duration_ms: 2000
     ) do
  {:ok, %{verdict: :pass} = result} ->
    {:ok, summary} = result.session
    IO.puts("PASS: transmitter completed; session closed (#{summary.stop_reason});")
    IO.puts("      548 byte-exact bytes; independent SHA-256 match; 0 gaps/losses.")
    IO.puts("raw sha256: #{summary.raw_sha256}")
    IO.puts("capture:    #{out}")
    IO.puts("Next: copy the capture to the host capture root and admit it separately.")

  {:ok, %{verdict: :fail} = result} ->
    IO.puts("FAIL — failed checks:")

    for {name, ok} <- result.checks, not ok do
      IO.puts("  - #{name}")
    end

    IO.puts("transmitter: #{inspect(result.transmitter)}")
    IO.puts("session:     #{inspect(result.session)}")
    exit({:shutdown, 1})

  {:error, reason} ->
    IO.puts("Not armed or setup failed: #{inspect(reason)} — no transmission performed.")
    exit({:shutdown, 1})
end
