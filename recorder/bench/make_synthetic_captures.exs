# Generates two synthetic recorder captures for the admission integration
# check (D36). Synthetic transport only — no device, no machine.
# Run from recorder/ inside nix develop:
#   mix run bench/make_synthetic_captures.exs

root = Path.expand("../../.private/captures", __DIR__)

ramp = for i <- 0..255, into: <<>>, do: <<i>>

captures = [
  {"synthetic-recorder-clean-20261231",
   [{:bytes, ramp}, {:bytes, "nerveSCM synthetic bench (clean)\n"}]},
  {"synthetic-recorder-gap-20261231", [{:bytes, ramp}, {:error, :simulated_disconnect}]}
]

for {id, events} <- captures do
  config = %{
    transport: ScmRecorder.Transport.Synthetic,
    clock: ScmRecorder.Clock.System,
    expected_identity: %{serial_number: "SYNTH0001"},
    port_opts: [
      events: events,
      clock: nil,
      speed: 115_200,
      data_bits: 8,
      parity: :odd,
      stop_bits: 1
    ],
    out_dir: Path.join(root, id),
    capture_id: id,
    scope: "synthetic-bench",
    source_label: "synthetic bench recording (not machine evidence)",
    max_duration_ms: 400,
    read_timeout_ms: 20
  }

  case ScmRecorder.Session.run(config) do
    {:ok, summary} -> IO.puts(:json.encode(summary))
    {:error, reason} -> IO.puts("FAILED #{id}: #{inspect(reason)}")
  end
end
