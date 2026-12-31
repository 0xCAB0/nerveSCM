# BENCH TRANSMITTER — SEPARATE FROM THE RECORDER.
#
# !!! BENCH ONLY !!!  Never run this with the DB9 connected to the CNC or
# to the XP operator PC. Machine access requires the approved G04
# observation plan (owner approval + CNC technician review). This script
# is the *test transmitter*: it is deliberately not part of the recorder
# library, which has no transmission API at all.
#
# Default behaviour is hardware-free (D38): a fresh, correctly typed
# confirmation token is required before any port is opened. A software
# confirmation cannot verify wiring — verify physical separation first.
#
# Usage (from recorder/, in the development shell):
#   mix run bench/transmitter.exs -- --serial BG00Y1S3 --speed 115200 --count 2

{opts, _rest, _invalid} =
  OptionParser.parse(System.argv(),
    strict: [serial: :string, speed: :integer, count: :integer]
  )

serial = Keyword.get(opts, :serial, "BG00Y1S3")
speed = Keyword.get(opts, :speed, 115_200)
count = Keyword.get(opts, :count, 2)

token = ScmRecorder.BenchCheck.new_token()

IO.puts("""
BENCH TRANSMITTER — PHYSICAL CHECKLIST (verify before typing the token):
  [ ] DB9 disconnected from the CNC and the XP PC
  [ ] Loopback plug or isolated bench receiver fitted (never the machine)
  [ ] Labelled test adapter (Waveshare FTDI, serial #{serial})

Fresh confirmation token: #{token}
""")

entered =
  case IO.gets("Type the token to arm the bench transmitter (anything else aborts): ") do
    :eof -> ""
    line -> line |> to_string() |> String.trim()
  end

case ScmRecorder.BenchCheck.confirm(token, entered) do
  :ok ->
    :ok

  {:error, reason} ->
    IO.puts("Not armed: #{inspect(reason)} — no port opened, nothing transmitted.")
    exit({:shutdown, 1})
end

devices = Circuits.UART.enumerate()

{:ok, name} =
  ScmRecorder.DeviceSelector.select(devices, %{
    serial_number: serial,
    manufacturer: "FTDI",
    vendor_id: 1027,
    product_id: 24577
  })

ramp = for i <- 0..255, into: <<>>, do: <<i>>
payload = :binary.copy(ramp, count) <> "nerveSCM bench transmitter (synthetic)\n"

{:ok, pid} = Circuits.UART.start_link()

try do
  :ok =
    Circuits.UART.open(pid, name,
      speed: speed,
      data_bits: 8,
      parity: :odd,
      stop_bits: 1,
      active: false
    )

  :ok = Circuits.UART.write(pid, payload)
  Process.sleep(250)
  Circuits.UART.close(pid)

  IO.puts("BENCH ONLY: transmitted #{byte_size(payload)} synthetic bytes on #{name}")
  IO.puts("sha256: #{Base.encode16(:crypto.hash(:sha256, payload), case: :lower)}")
after
  try do
    GenServer.stop(pid)
  catch
    :exit, _ -> :ok
  end
end
