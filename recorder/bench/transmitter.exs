# BENCH TRANSMITTER — SEPARATE FROM THE RECORDER.
#
# !!! BENCH ONLY !!!  Never run this with the DB9 connected to the CNC or
# to the XP operator PC. Machine access requires the approved G04
# observation plan (owner approval + CNC technician review). This script
# is the *test transmitter*: it is deliberately not part of the recorder
# library, which has no transmission API at all.
#
# Usage (from recorder/, in the development shell):
#   mix run bench/transmitter.exs -- --serial BG00Y1S3 --speed 115200 --count 2
#
# It selects the adapter by FTDI serial number, writes a deterministic
# synthetic pattern, prints its SHA-256, and closes. With a DB9 loopback
# plug (TX->RX) the recorder can receive exactly these bytes; see
# bench/loopback.exs for the combined check.

{opts, _rest, _invalid} =
  OptionParser.parse(System.argv(),
    strict: [serial: :string, speed: :integer, count: :integer]
  )

serial = Keyword.get(opts, :serial, "BG00Y1S3")
speed = Keyword.get(opts, :speed, 115_200)
count = Keyword.get(opts, :count, 2)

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
GenServer.stop(pid)

IO.puts("BENCH ONLY: transmitted #{byte_size(payload)} synthetic bytes on #{name}")
IO.puts("sha256: #{Base.encode16(:crypto.hash(:sha256, payload), case: :lower)}")
