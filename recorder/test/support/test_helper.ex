defmodule ScmRecorder.TestHelper do
  @moduledoc false

  def tmp_dir do
    suffix = Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)
    Path.join(System.tmp_dir!(), "scm_recorder_test_#{suffix}")
  end

  def base_config(dir, events, overrides \\ %{}) do
    Map.merge(
      %{
        transport: ScmRecorder.Transport.Synthetic,
        clock: ScmRecorder.FakeClock,
        expected_identity: %{serial_number: "SYNTH0001"},
        port_opts: [events: events, clock: {ScmRecorder.FakeClock, 1000}],
        out_dir: dir,
        capture_id: "test-cap",
        scope: "synthetic-test",
        source_label: "synthetic test (not machine evidence)",
        max_duration_ms: 100,
        read_timeout_ms: 1
      },
      overrides
    )
  end

  def decode_hex(hex) do
    hex |> String.replace(" ", "") |> Base.decode16!(case: :lower)
  end

  def read_json(dir, name), do: dir |> Path.join(name) |> File.read!() |> :json.decode()
end
