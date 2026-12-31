defmodule ScmRecorder.CLI do
  @moduledoc """
  Command-line entry point (`mix record` in this project).

  Bench use with the DB9 disconnected from the CNC is the only currently
  authorized mode. Machine connection requires the approved G04 observation
  plan (owner approval + CNC technician review); this tool does not grant it.
  """

  @switches [
    serial: :string,
    speed: :integer,
    parity: :string,
    data_bits: :integer,
    stop_bits: :integer,
    out: :string,
    capture_id: :string,
    duration: :integer,
    max_bytes: :integer,
    read_timeout: :integer,
    scope: :string,
    synthetic: :boolean
  ]

  def main(argv) do
    {opts, _rest, invalid} = OptionParser.parse(argv, strict: @switches)

    if invalid != [] do
      IO.puts(:stderr, "invalid options: #{inspect(invalid)}")
      exit({:shutdown, 1})
    end

    case build_config(opts) do
      {:ok, config} ->
        case ScmRecorder.Session.run(config) do
          {:ok, summary} ->
            IO.puts(ScmRecorder.Export.encode(summary))

          {:error, reason} ->
            IO.puts(:stderr, "recording failed: #{inspect(reason)}")
            exit({:shutdown, 1})
        end

      {:error, reason} ->
        IO.puts(:stderr, "#{inspect(reason)}")
        IO.puts(:stderr, usage())
        exit({:shutdown, 1})
    end
  end

  defp build_config(opts) do
    out = Keyword.get(opts, :out)

    if is_nil(out) or out == "" do
      {:error, :out_required}
    else
      synthetic? = Keyword.get(opts, :synthetic, false)
      serial = Keyword.get(opts, :serial, if(synthetic?, do: "SYNTH0001", else: "BG00Y1S3"))
      speed = Keyword.get(opts, :speed, 115_200)
      parity = Keyword.get(opts, :parity, "odd")
      data_bits = Keyword.get(opts, :data_bits, 8)
      stop_bits = Keyword.get(opts, :stop_bits, 1)

      with {:ok, parity_atom} <- parity(parity) do
        capture_id =
          Keyword.get_lazy(opts, :capture_id, fn ->
            stamp = Calendar.strftime(DateTime.utc_now(), "%Y%m%dT%H%M%SZ")
            suffix = Base.encode16(:crypto.strong_rand_bytes(3), case: :lower)
            "rec-#{stamp}-#{suffix}"
          end)

        port_opts =
          [speed: speed, data_bits: data_bits, parity: parity_atom, stop_bits: stop_bits] ++
            if synthetic? do
              [events: demo_events(), clock: nil]
            else
              []
            end

        {:ok,
         %{
           transport:
             if(synthetic?, do: ScmRecorder.Transport.Synthetic, else: ScmRecorder.Transport.UART),
           clock: ScmRecorder.Clock.System,
           expected_identity: %{
             serial_number: serial,
             manufacturer: "FTDI",
             vendor_id: 1027,
             product_id: 24577
           },
           port_opts: port_opts,
           out_dir: out,
           capture_id: capture_id,
           scope:
             Keyword.get(
               opts,
               :scope,
               if(synthetic?, do: "synthetic-bench-demo", else: "field-recording")
             ),
           source_label:
             if(synthetic?,
               do: "synthetic bench demo (not machine evidence)",
               else: "scm-recorder session #{capture_id} (single channel; direction unknown)"
             ),
           max_duration_ms: Keyword.get(opts, :duration, 300) * 1000,
           max_raw_bytes: Keyword.get(opts, :max_bytes, 524_288),
           read_timeout_ms: Keyword.get(opts, :read_timeout, 200)
         }}
      end
    end
  end

  defp parity("odd"), do: {:ok, :odd}
  defp parity("even"), do: {:ok, :even}
  defp parity("none"), do: {:ok, :none}
  defp parity(other), do: {:error, {:invalid_parity, other}}

  defp demo_events do
    ramp = for i <- 0..255, into: <<>>, do: <<i>>

    [
      {:bytes, ramp},
      {:bytes, "nerveSCM synthetic bench demo\n"},
      :timeout,
      {:error, :simulated_disconnect},
      {:bytes, "never received: the session stops at the discontinuity\n"}
    ]
  end

  defp usage do
    """
    usage: mix record --out DIR [--serial SERIAL] [--speed N] [--parity odd|even|none]
                      [--data-bits N] [--stop-bits N] [--capture-id ID] [--duration SECONDS]
                      [--max-bytes N] [--read-timeout MS] [--scope LABEL] [--synthetic]

    Machine connection requires an approved G04 observation plan. Bench only
    until then: keep the DB9 disconnected from the CNC.
    """
  end
end
