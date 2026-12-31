defmodule ScmRecorder.CLI do
  @moduledoc """
  Command-line entry point (`mix record` in this project).

  **Provenance is bench-only by default (D37).** A hardware recording
  without an explicit field workflow is labelled `bench-recording` with a
  source label stating the DB9 is disconnected from the CNC. Field
  provenance requires `--field --plan-ref <approved G04 plan reference>`;
  the reference is recorded in `acquisition.json`. The flag records a
  claim for review — it does not itself authorize machine connection; the
  approved observation plan (owner approval + CNC technician review)
  remains the gate.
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
    synthetic: :boolean,
    field: :boolean,
    plan_ref: :string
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

  @doc """
  Builds a session config from parsed options. Public for tests. Defaults
  to bench-only provenance; `--field` requires `--plan-ref`.
  """
  def build_config(opts) do
    out = Keyword.get(opts, :out)

    if is_nil(out) or out == "" do
      {:error, :out_required}
    else
      synthetic? = Keyword.get(opts, :synthetic, false)
      field? = Keyword.get(opts, :field, false)
      plan_ref = Keyword.get(opts, :plan_ref)

      cond do
        field? and not (is_binary(plan_ref) and String.trim(plan_ref) != "") ->
          {:error, :field_requires_approved_plan_ref}

        field? and synthetic? ->
          {:error, :field_mode_incompatible_with_synthetic}

        true ->
          build(opts, out, synthetic?, field?, plan_ref)
      end
    end
  end

  defp build(opts, out, synthetic?, field?, plan_ref) do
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

      {scope, source_label} = provenance(opts, capture_id, synthetic?, field?, plan_ref)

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
         scope: scope,
         source_label: source_label,
         plan_ref: plan_ref,
         max_duration_ms: Keyword.get(opts, :duration, 300) * 1000,
         max_raw_bytes: Keyword.get(opts, :max_bytes, 524_288),
         read_timeout_ms: Keyword.get(opts, :read_timeout, 200)
       }}
    end
  end

  defp provenance(opts, capture_id, synthetic?, field?, plan_ref) do
    cond do
      synthetic? ->
        {Keyword.get(opts, :scope, "synthetic-bench-demo"),
         "synthetic bench demo (not machine evidence)"}

      field? ->
        {Keyword.get(opts, :scope, "field-recording"),
         "field recording #{capture_id} under approved plan #{plan_ref} (single channel; direction unknown)"}

      true ->
        {Keyword.get(opts, :scope, "bench-recording"),
         "bench recording #{capture_id} (DB9 disconnected from CNC; single channel; direction unknown; not machine evidence)"}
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
                      [--field --plan-ref APPROVED_G04_PLAN_REF]

    Provenance defaults to bench-only (DB9 disconnected from the CNC).
    Field provenance requires --field with --plan-ref naming the approved
    G04 observation plan; the flag records the claim, it does not grant
    machine access. Machine connection requires owner approval and CNC
    technician review of that plan.
    """
  end
end
