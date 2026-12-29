defmodule ScmRecord.Capture.FieldDiagnostics do
  @moduledoc """
  Read-only loader and pure analysis of private **field diagnostic metadata**
  (schema `nerveSCM.field-diagnostics.v1`, 2026-12-27 field visit).

  This material is host-side observation metadata: software-reported serial
  configuration (e.g. WMI/driver queries), configured driver parameters, and
  cumulative serial character counters sampled from the operator host. It is
  **not a recording of the line**: counter samples are diagnostic metadata
  only and are never turned into replay records, link events or payload
  bytes. Nothing here reconstructs unseen traffic or feeds the protocol
  engine (enforced by `ScmRecord.ArchitectureTest`).

  Analysis rules (field findings §4):

    * samples are processed in supplied order (acquisition order); the host
      clock is a command-print time with unverified synchronization, so it
      is never used to reorder samples;
    * a decrease of any port counter between consecutive samples is a
      **counter epoch discontinuity**: a new epoch begins, no delta or rate
      is inferred across it, and no negative delta is ever produced. The
      cause stays unknown (close/reopen or stats clear are plausible, not
      proven);
    * rates are computed only between consecutive timed samples inside one
      detected epoch with positive elapsed time; they are approximate
      window averages, not frame or command evidence;
    * declared epochs, when present, are cross-checked against detected
      epochs and mismatches are reported, never silently trusted;
    * error counters are reported only where they were actually measured;
      absent stays absent (`nil`), never assumed zero;
    * line settings are extracted into the three manifest tiers
      (`configured`, `software_reported`, `measured`) with their evidence
      sources; a software-reported active baud is never a wire measurement.

      The `measured` tier is filled only from an independent document
      section, `electrical_measurement` (`baud` plus `evidence` with a
      non-empty `source` list, an `observed_at` time and a `confidence`
      qualification, and no other fields). Its sources must be disjoint
      from the software-reported and configured sources, otherwise the
      document is rejected as not independent. A `wire_baud_measured` value
      inside `runtime_serial` is rejected as well: host software cannot
      declare an electrical measurement. Without that section, `measured`
      stays empty — unknown stays unknown.

  `load/1` reads a private document read-only under a small metadata bound;
  `report/1` and `line_settings/1` are pure. All test material is constructed
  synthetic data — real field values stay in the git-ignored private bundle.
  """

  @schema "nerveSCM.field-diagnostics.v1"
  @classification "field_metadata_only_not_serial_payload"

  # Metadata documents are small; this bound is deliberately independent of
  # the replay-stream bound (this is not a stream and never becomes one).
  @max_bytes 1 * 1024 * 1024

  @time_regex ~r/^(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,2}))?$/

  def schema, do: @schema

  @doc """
  Reads the private field-diagnostics document at `path` read-only and
  returns `{:ok, report}` (see `report/1`) or an actionable `{:error, reason}`.
  The file is never modified.
  """
  def load(path) when is_binary(path) do
    with {:ok, body} <- read_bounded(path),
         {:ok, doc} <- decode_json(body) do
      report(doc)
    end
  end

  @doc """
  Validates a decoded field-diagnostics document and returns the pure
  diagnostic report: counter epochs, discontinuities, interval rates,
  error-counter observations, three-tier line settings and the untouched
  context sections. Returns `{:ok, report}` or `{:error, reason}`.
  """
  def report(doc) when is_map(doc) do
    with :ok <- check_schema(doc),
         :ok <- check_classification(doc),
         {:ok, samples} <- fetch_samples(doc),
         {:ok, runtime} <- fetch_map(doc, "runtime_serial"),
         {:ok, configured} <- fetch_map(doc, "configured_serial"),
         {:ok, settings} <- build_line_settings(runtime, configured, doc) do
      analysis = analyze_samples(samples)

      {:ok,
       %{
         schema: @schema,
         classification: :field_metadata_only_not_serial_payload,
         visit_date: Map.get(doc, "visit_date"),
         compiled_date: Map.get(doc, "compiled_date"),
         clock: %{
           kind: :host_command_time,
           timezone_assumption: Map.get(doc, "timezone_assumption"),
           sync_verified: Map.get(doc, "clock_sync_verified") == true
         },
         line_settings: settings,
         samples: samples,
         counter_epochs: analysis.epochs,
         counter_discontinuities: analysis.discontinuities,
         declared_epoch_mismatches: analysis.mismatches,
         intervals: analysis.intervals,
         error_observations: error_observations(samples),
         machine: Map.get(doc, "machine"),
         operator_reports: Map.get(doc, "operator_reports"),
         plc_air: Map.get(doc, "plc_air"),
         capture: Map.get(doc, "capture"),
         network: Map.get(doc, "network"),
         protocol_claims: Map.get(doc, "protocol_claims"),
         limitations: Map.get(doc, "limitations")
       }}
    end
  end

  def report(_doc), do: {:error, :document_must_be_a_map}

  @doc """
  Extracts the three-tier `line_settings` map (manifest-compatible, with
  evidence) from a validated document: `configured` from the driver/registry
  configuration, `software_reported` from the host-reported active settings,
  `measured` from the independent `electrical_measurement` section when one
  exists (empty otherwise — unknown stays unknown).
  """
  def line_settings(doc) when is_map(doc) do
    with :ok <- check_schema(doc),
         {:ok, runtime} <- fetch_map(doc, "runtime_serial"),
         {:ok, configured} <- fetch_map(doc, "configured_serial") do
      build_line_settings(runtime, configured, doc)
    end
  end

  # --- validation ---------------------------------------------------------

  defp check_schema(%{"schema" => @schema}), do: :ok
  defp check_schema(%{"schema" => other}), do: {:error, {:unsupported_schema, other}}
  defp check_schema(_), do: {:error, :missing_schema}

  defp check_classification(%{"classification" => @classification}), do: :ok

  defp check_classification(%{"classification" => other}),
    do: {:error, {:unsupported_classification, other}}

  defp check_classification(_), do: {:error, :missing_classification}

  defp fetch_samples(doc) do
    case Map.get(doc, "counter_samples") do
      list when is_list(list) ->
        list
        |> Enum.with_index()
        |> Enum.reduce_while({:ok, []}, fn {sample, index}, {:ok, acc} ->
          case normalize_sample(sample, index) do
            {:ok, normalized} -> {:cont, {:ok, [normalized | acc]}}
            {:error, reason} -> {:halt, {:error, {:invalid_sample, index, reason}}}
          end
        end)
        |> case do
          {:ok, reversed} ->
            samples = Enum.reverse(reversed)
            ids = Enum.map(samples, & &1.id)

            if length(Enum.uniq(ids)) == length(ids) do
              {:ok, samples}
            else
              {:error, :duplicate_sample_ids}
            end

          error ->
            error
        end

      other ->
        {:error, {:missing_or_invalid, "counter_samples", other}}
    end
  end

  defp normalize_sample(sample, _index) when is_map(sample) do
    with {:ok, id} <- fetch_string(sample, "id"),
         {:ok, time_s, clock_raw} <- fetch_clock(sample),
         {:ok, declared_epoch} <- fetch_declared_epoch(sample),
         {:ok, ports} <- fetch_ports(sample) do
      {:ok,
       %{
         id: id,
         time_s: time_s,
         clock_raw: clock_raw,
         declared_epoch: declared_epoch,
         source: optional_string(sample, "source_photo") || optional_string(sample, "source"),
         note: optional_string(sample, "note"),
         ports: ports
       }}
    end
  end

  defp normalize_sample(other, _index), do: {:error, {:sample_must_be_a_map, other}}

  defp fetch_clock(sample) do
    case denull(Map.get(sample, "xp_clock_local")) do
      nil ->
        {:ok, nil, nil}

      raw when is_binary(raw) ->
        case Regex.run(@time_regex, raw) do
          [_, h, m, s | frac] ->
            {h, m, s} = {String.to_integer(h), String.to_integer(m), String.to_integer(s)}

            if h < 24 and m < 60 and s < 60 do
              seconds = h * 3600 + m * 60 + s + frac_seconds(frac)
              {:ok, seconds, raw}
            else
              {:error, {:invalid_clock, raw}}
            end

          nil ->
            {:error, {:invalid_clock, raw}}
        end

      other ->
        {:error, {:invalid_clock, other}}
    end
  end

  defp frac_seconds([]), do: 0.0
  defp frac_seconds([digits]), do: String.to_integer(digits) / 10 ** String.length(digits)

  defp fetch_declared_epoch(sample) do
    case denull(Map.get(sample, "epoch")) do
      nil -> {:ok, nil}
      n when is_integer(n) and n >= 1 -> {:ok, n}
      other -> {:error, {:invalid_declared_epoch, other}}
    end
  end

  # Ports are derived from `<port>_rx` / `<port>_tx` counter pairs; both must
  # be present and non-negative. Optional `<port>_errors` maps are kept only
  # when measured (null stays nil, never assumed zero).
  defp fetch_ports(sample) do
    ports =
      sample
      |> Map.keys()
      |> Enum.filter(&String.ends_with?(&1, "_rx"))
      |> Enum.map(&binary_part(&1, 0, byte_size(&1) - 3))
      |> Enum.sort()

    if ports == [] do
      {:error, :no_port_counters}
    else
      Enum.reduce_while(ports, {:ok, %{}}, fn port, {:ok, acc} ->
        with {:ok, rx} <- fetch_counter(sample, port <> "_rx"),
             {:ok, tx} <- fetch_counter(sample, port <> "_tx"),
             {:ok, errors} <- fetch_errors(sample, port) do
          {:cont, {:ok, Map.put(acc, port, %{rx: rx, tx: tx, errors: errors})}}
        else
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
    end
  end

  defp fetch_counter(sample, key) do
    case Map.get(sample, key) do
      n when is_integer(n) and n >= 0 -> {:ok, n}
      other -> {:error, {:missing_or_invalid, key, other}}
    end
  end

  defp fetch_errors(sample, port) do
    case denull(Map.get(sample, port <> "_errors")) do
      nil ->
        {:ok, nil}

      errors when is_map(errors) ->
        if Enum.all?(errors, fn {_k, v} -> is_integer(v) and v >= 0 end) do
          {:ok, errors}
        else
          {:error, {:invalid_error_counters, port, errors}}
        end

      other ->
        {:error, {:invalid_error_counters, port, other}}
    end
  end

  defp fetch_map(doc, key) do
    case Map.get(doc, key) do
      m when is_map(m) -> {:ok, m}
      other -> {:error, {:missing_or_invalid, key, other}}
    end
  end

  defp fetch_string(doc, key) do
    case Map.get(doc, key) do
      s when is_binary(s) and s != "" -> {:ok, s}
      other -> {:error, {:missing_or_invalid, key, other}}
    end
  end

  defp optional_string(doc, key) do
    case Map.get(doc, key) do
      s when is_binary(s) and s != "" -> s
      _ -> nil
    end
  end

  # --- counter analysis ---------------------------------------------------

  defp analyze_samples(samples) do
    initial = %{
      epoch: 1,
      epochs: [],
      discontinuities: [],
      mismatches: [],
      intervals: [],
      prev: nil
    }

    samples
    |> Enum.reduce(initial, fn sample, acc ->
      {epoch, acc} = advance_epoch(sample, acc)
      acc = put_epoch_sample(acc, epoch, sample.id)
      acc = check_declared_epoch(sample, epoch, acc)
      acc = add_interval(acc.prev, sample, acc)
      %{acc | prev: sample, epoch: epoch}
    end)
    |> finalize_epochs()
  end

  # A decrease of any port counter ends the epoch: the counters were reset
  # or reopened (cause unknown). No delta is ever inferred across it.
  defp advance_epoch(_sample, %{prev: nil} = acc), do: {acc.epoch, acc}

  defp advance_epoch(sample, acc) do
    decreased? =
      Enum.any?(sample.ports, fn {port, counters} ->
        case acc.prev.ports[port] do
          nil -> false
          prev -> counters.rx < prev.rx or counters.tx < prev.tx
        end
      end)

    if decreased? do
      discontinuity = %{
        between: [acc.prev.id, sample.id],
        cause: nil,
        note: "counters decreased; new counter epoch; no delta inferred"
      }

      {acc.epoch + 1, %{acc | discontinuities: [discontinuity | acc.discontinuities]}}
    else
      {acc.epoch, acc}
    end
  end

  defp put_epoch_sample(acc, epoch, id) do
    case acc.epochs do
      [%{epoch: ^epoch, sample_ids: ids} | rest] ->
        %{acc | epochs: [%{epoch: epoch, sample_ids: [id | ids]} | rest]}

      _ ->
        %{acc | epochs: [%{epoch: epoch, sample_ids: [id]} | acc.epochs]}
    end
  end

  defp check_declared_epoch(%{declared_epoch: nil}, _epoch, acc), do: acc

  defp check_declared_epoch(sample, epoch, acc) do
    if sample.declared_epoch == epoch do
      acc
    else
      mismatch = %{sample: sample.id, declared: sample.declared_epoch, detected: epoch}
      %{acc | mismatches: [mismatch | acc.mismatches]}
    end
  end

  defp add_interval(nil, _sample, acc), do: acc

  defp add_interval(prev, sample, acc) do
    interval =
      cond do
        epoch_changed?(prev, sample, acc) ->
          no_rate_interval(prev, sample, :counter_discontinuity_no_rate)

        Enum.sort(Map.keys(prev.ports)) != Enum.sort(Map.keys(sample.ports)) ->
          no_rate_interval(prev, sample, :port_set_changed_no_rate)

        is_nil(prev.time_s) or is_nil(sample.time_s) ->
          no_rate_interval(prev, sample, :untimed_sample_no_rate)

        sample.time_s - prev.time_s <= 0 ->
          no_rate_interval(prev, sample, :non_positive_elapsed_no_rate)

        true ->
          rate_interval(prev, sample)
      end

    %{acc | intervals: [interval | acc.intervals]}
  end

  # The discontinuity was detected entering `sample`; the interval between
  # `prev` and `sample` must carry no rate even though both may be timed.
  defp epoch_changed?(prev, sample, acc) do
    Enum.any?(acc.discontinuities, fn d -> d.between == [prev.id, sample.id] end)
  end

  defp no_rate_interval(prev, sample, quality) do
    elapsed =
      if prev.time_s && sample.time_s do
        Float.round(sample.time_s - prev.time_s, 2)
      end

    %{start: prev.id, end: sample.id, elapsed_s: elapsed, quality: quality, ports: nil}
  end

  defp rate_interval(prev, sample) do
    elapsed = Float.round(sample.time_s - prev.time_s, 2)

    ports =
      Map.new(sample.ports, fn {port, counters} ->
        prev_counters = prev.ports[port]
        rx_delta = counters.rx - prev_counters.rx
        tx_delta = counters.tx - prev_counters.tx

        {port,
         %{
           rx_delta: rx_delta,
           tx_delta: tx_delta,
           rx_Bps: Float.round(rx_delta / elapsed, 5),
           tx_Bps: Float.round(tx_delta / elapsed, 5),
           total_Bps: Float.round((rx_delta + tx_delta) / elapsed, 5),
           rx_to_tx: if(tx_delta > 0, do: Float.round(rx_delta / tx_delta, 5))
         }}
      end)

    %{
      start: prev.id,
      end: sample.id,
      elapsed_s: elapsed,
      quality: :approximate_host_counter_rate,
      ports: ports
    }
  end

  defp finalize_epochs(acc) do
    %{
      epochs:
        acc.epochs |> Enum.reverse() |> Enum.map(&%{&1 | sample_ids: Enum.reverse(&1.sample_ids)}),
      discontinuities: Enum.reverse(acc.discontinuities),
      mismatches: Enum.reverse(acc.mismatches),
      intervals: Enum.reverse(acc.intervals)
    }
  end

  defp error_observations(samples) do
    for sample <- samples,
        {port, counters} <- sample.ports,
        counters.errors != nil do
      %{sample: sample.id, port: port, errors: counters.errors}
    end
  end

  # --- three-tier line settings -------------------------------------------

  defp build_line_settings(runtime, configured, doc) do
    ports =
      runtime
      |> Enum.filter(fn {_k, v} -> is_map(v) and Map.has_key?(v, "baud") end)
      |> Map.new()

    with :ok <- validate_port_settings(ports),
         {:ok, measured} <- build_measured(doc, runtime, configured) do
      reported =
        ports
        |> Map.put("flow_control_enabled", denull(Map.get(runtime, "flow_control_enabled")))
        |> Map.put("evidence", %{
          "source" => Map.get(runtime, "source", []),
          "confidence" =>
            Map.get(
              runtime,
              "confidence",
              "host software observation, not an electrical measurement"
            )
        })

      configured_tier =
        configured
        |> Map.take([
          "driver",
          "configured_baud",
          "auto_speed",
          "port",
          "registry",
          "prior_xilog_ini",
          "prior_device_manager"
        ])
        |> Map.put("evidence", %{
          "source" => Map.get(configured, "source", []),
          "confidence" => "configured values; not a wire measurement"
        })

      # String-keyed tiers: this map is directly usable as the manifest's
      # `line_settings` input (the manifest normalizes it on validation).
      {:ok,
       %{"configured" => configured_tier, "software_reported" => reported, "measured" => measured}}
    end
  end

  @measurement_evidence_fields ["source", "observed_at", "confidence"]

  # The `measured` tier is filled only from an independent document section
  # (`electrical_measurement`), never from the host-software section. An
  # electrical measurement carries its own provenance: a source that is not
  # the software/configured evidence source, an observation time and a
  # confidence qualification. A baud reported by host software stays in
  # `software_reported`, whatever it is called.
  defp build_measured(doc, runtime, configured) do
    with :ok <- reject_software_measurement(runtime),
         {:ok, measurement} <- fetch_measurement(doc),
         :ok <- check_measurement_independence(measurement, runtime, configured) do
      {:ok, measurement}
    end
  end

  defp reject_software_measurement(runtime) do
    case denull(Map.get(runtime, "wire_baud_measured")) do
      nil ->
        :ok

      value ->
        {:error, {:measurement_in_software_section, "runtime_serial.wire_baud_measured", value}}
    end
  end

  defp fetch_measurement(doc) do
    case Map.get(doc, "electrical_measurement") do
      nil ->
        {:ok, %{}}

      m when is_map(m) ->
        with {:ok, baud} <- measurement_baud(m),
             {:ok, evidence} <- measurement_evidence(m) do
          {:ok, %{"baud" => baud, "evidence" => evidence}}
        end

      other ->
        {:error, {:invalid_electrical_measurement, {:section_must_be_a_map, other}}}
    end
  end

  defp measurement_baud(m) do
    case denull(Map.get(m, "baud")) do
      n when is_integer(n) and n > 0 -> {:ok, n}
      other -> {:error, {:invalid_electrical_measurement, {:baud, other}}}
    end
  end

  defp measurement_evidence(m) do
    case Map.get(m, "evidence") do
      ev when is_map(ev) ->
        with :ok <- check_measurement_fields(ev),
             {:ok, source} <- measurement_source(ev),
             {:ok, observed_at} <- measurement_string(ev, "observed_at"),
             {:ok, confidence} <- measurement_string(ev, "confidence") do
          {:ok, %{"source" => source, "observed_at" => observed_at, "confidence" => confidence}}
        end

      other ->
        {:error, {:invalid_electrical_measurement, {:evidence_must_be_a_map, other}}}
    end
  end

  defp check_measurement_fields(ev) do
    case Map.keys(ev) -- @measurement_evidence_fields do
      [] -> :ok
      unknown -> {:error, {:invalid_electrical_measurement, {:unknown_evidence_fields, unknown}}}
    end
  end

  defp measurement_source(ev) do
    case Map.get(ev, "source") do
      [_ | _] = list ->
        if Enum.all?(list, &is_binary/1) and Enum.all?(list, &(String.trim(&1) != "")),
          do: {:ok, list},
          else: {:error, {:invalid_electrical_measurement, {:invalid_source, list}}}

      other ->
        {:error, {:invalid_electrical_measurement, {:invalid_source, other}}}
    end
  end

  defp measurement_string(ev, field) do
    case Map.get(ev, field) do
      s when is_binary(s) and s != "" ->
        {:ok, s}

      other ->
        {:error, {:invalid_electrical_measurement, {String.to_existing_atom(field), other}}}
    end
  end

  # Independence: the measurement's evidence ids must be disjoint from every
  # source that describes software-reported or configured values.
  defp check_measurement_independence(%{"evidence" => _} = measurement, runtime, configured) do
    software_sources =
      [runtime, configured]
      |> Enum.flat_map(&sources_of/1)
      |> MapSet.new()

    overlap = MapSet.intersection(MapSet.new(measurement["evidence"]["source"]), software_sources)

    if MapSet.size(overlap) == 0 do
      :ok
    else
      {:error, {:measurement_not_independent, overlap |> MapSet.to_list() |> Enum.sort()}}
    end
  end

  defp check_measurement_independence(%{}, _runtime, _configured), do: :ok

  defp sources_of(section) do
    case Map.get(section, "source", []) do
      list when is_list(list) -> Enum.filter(list, &is_binary/1)
      s when is_binary(s) -> [s]
      _ -> []
    end
  end

  defp validate_port_settings(ports) do
    Enum.reduce_while(ports, :ok, fn {port, settings}, :ok ->
      baud = Map.get(settings, "baud")
      bits = Map.get(settings, "bits_per_byte")

      cond do
        not (is_integer(baud) and baud > 0) ->
          {:halt, {:error, {:invalid_port_settings, port, {:baud, baud}}}}

        not (is_integer(bits) and bits > 0) ->
          {:halt, {:error, {:invalid_port_settings, port, {:bits_per_byte, bits}}}}

        true ->
          {:cont, :ok}
      end
    end)
  end

  # --- read-only file access ----------------------------------------------

  defp read_bounded(path) do
    case File.stat(path) do
      {:ok, %{size: size}} when size > @max_bytes ->
        {:error, {:oversized_file, path, size, @max_bytes}}

      {:ok, _} ->
        case File.read(path) do
          {:ok, body} -> {:ok, body}
          {:error, reason} -> {:error, {:unreadable_file, path, reason}}
        end

      {:error, reason} ->
        {:error, {:unreadable_file, path, reason}}
    end
  end

  # OTP's :json decodes null as :null and raises on malformed input (D3).
  defp decode_json(body) do
    {:ok, :json.decode(body)}
  rescue
    e -> {:error, {:invalid_json, Exception.message(e)}}
  end

  defp denull(:null), do: nil
  defp denull(value), do: value
end
