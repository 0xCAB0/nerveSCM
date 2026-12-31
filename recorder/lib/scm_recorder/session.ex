defmodule ScmRecorder.Session do
  @moduledoc """
  One bounded receive-only recording session.

  Flow: select the device by FTDI serial (fail closed) → create a fresh
  output directory → open the transport → read chunks until a bound or a
  discontinuity → finalize. Finalize syncs and closes the raw file, hashes
  it, builds the derived export + evidence map + manifest, writes them, and
  verifies both digests by re-reading. Nothing is ever repaired or retried:
  a read error records a zero-byte loss and stops; a crash preserves the
  partial recording and marks it `closed: false`.

  Output directory layout (all files private; never commit):

    * `raw.bin`            — exact received bytes, concatenated in order;
    * `receive-log.jsonl`  — per-event UTC **and** monotonic elapsed time,
                             offsets and sizes (diagnostic, not replay);
    * `export.json`        — schema-1 replay stream (derived view);
    * `capture.manifest.json` — schema-1 manifest with the evidence map;
    * `acquisition.json`   — full provenance: adapter identity, port
                             configuration, bounds, versions, digests.

  An abrupt kill (Ctrl-C) leaves `raw.bin` and the log without a manifest:
  an unfinished recording, preserved as-is, never silently completed.

  Bounds stop *further reads*; a received chunk is never truncated. The
  export budget keeps the derived file under the importer's 4 MiB bound.
  """

  alias ScmRecorder.{DeviceSelector, Export}

  @chunk_bytes 512
  @import_export_bound 4_194_304
  @import_raw_bound 64 * 1024 * 1024
  @max_records_bound 10_000
  @export_budget_limit 3_900_000

  @defaults %{
    max_duration_ms: 300_000,
    max_raw_bytes: 524_288,
    max_records: 10_000,
    export_budget_bytes: 3_800_000,
    read_timeout_ms: 200,
    scope: "field-recording"
  }

  @doc """
  Runs one session. Required config keys: `:transport`, `:clock`,
  `:expected_identity` (with `:serial_number`), `:port_opts`, `:out_dir`,
  `:capture_id`. Optional keys override the defaults listed in the source.
  Returns `{:ok, summary}` or `{:error, reason}`.
  """
  def run(config) when is_map(config) do
    cfg = Map.merge(@defaults, config)

    cfg =
      Map.put_new(
        cfg,
        :source_label,
        "scm-recorder session #{cfg.capture_id} (single channel; direction unknown)"
      )

    with :ok <- validate(cfg),
         {:ok, name, identity} <- select_device(cfg),
         :ok <- prepare_out_dir(cfg.out_dir) do
      do_run(cfg, name, identity)
    end
  end

  defp validate(cfg) do
    cond do
      not (is_binary(cfg.out_dir) and cfg.out_dir != "") ->
        {:error, :out_dir_required}

      not (is_binary(cfg.capture_id) and cfg.capture_id != "") ->
        {:error, :capture_id_required}

      not (is_atom(cfg.transport) and is_atom(cfg.clock)) ->
        {:error, :transport_and_clock_modules_required}

      not is_map(cfg.expected_identity) ->
        {:error, :expected_identity_required}

      not Keyword.keyword?(cfg.port_opts) ->
        {:error, :port_opts_must_be_keyword}

      not (is_integer(cfg.max_duration_ms) and cfg.max_duration_ms > 0) ->
        {:error, {:invalid_bound, :max_duration_ms}}

      not (is_integer(cfg.max_raw_bytes) and cfg.max_raw_bytes > 0 and
               cfg.max_raw_bytes <= @import_raw_bound) ->
        {:error, {:invalid_bound, :max_raw_bytes}}

      not (is_integer(cfg.max_records) and cfg.max_records > 0 and
               cfg.max_records <= @max_records_bound) ->
        {:error, {:invalid_bound, :max_records}}

      not (is_integer(cfg.export_budget_bytes) and cfg.export_budget_bytes > 0 and
               cfg.export_budget_bytes <= @export_budget_limit) ->
        {:error, {:invalid_bound, :export_budget_bytes}}

      not (is_integer(cfg.read_timeout_ms) and cfg.read_timeout_ms >= 0) ->
        {:error, {:invalid_bound, :read_timeout_ms}}

      true ->
        :ok
    end
  end

  defp select_device(cfg) do
    devices = cfg.transport.enumerate()

    with {:ok, name} <- DeviceSelector.select(devices, cfg.expected_identity) do
      {:ok, name, Map.get(devices, name, %{})}
    end
  end

  defp prepare_out_dir(dir) do
    cond do
      File.exists?(dir) and File.ls!(dir) != [] ->
        {:error, :out_dir_not_empty}

      true ->
        case File.mkdir_p(dir) do
          :ok -> :ok
          {:error, reason} -> {:error, {:out_dir_unwritable, reason}}
        end
    end
  end

  defp do_run(cfg, name, identity) do
    t0 = cfg.clock.monotonic_us()
    start_utc = DateTime.to_iso8601(cfg.clock.utc_now())
    raw_path = Path.join(cfg.out_dir, "raw.bin")
    log_path = Path.join(cfg.out_dir, "receive-log.jsonl")
    {:ok, raw_fd} = :file.open(raw_path, [:write, :raw])
    {:ok, log_fd} = :file.open(log_path, [:write, :raw])

    state = %{
      records: [],
      spans: [],
      losses: [],
      loss_reasons: [],
      raw_bytes: 0,
      data_count: 0,
      gap_count: 0,
      loss_count: 0,
      record_count: 0,
      est_export: 200,
      start_utc: start_utc,
      device: name,
      adapter: identity
    }

    log_event(log_fd, %{
      "event" => "session_start",
      "capture_id" => cfg.capture_id,
      "utc" => start_utc,
      "device" => name,
      "tool" => ScmRecorder.tool(),
      "version" => ScmRecorder.version()
    })

    case cfg.transport.open(name, cfg.port_opts) do
      {:ok, handle} ->
        log_event(log_fd, %{"event" => "open", "utc" => now_iso(cfg), "device" => name})
        {stop_reason, state} = loop(state, handle, cfg, t0, raw_fd, log_fd)
        _ = cfg.transport.close(handle)
        finalize(state, cfg, raw_fd, log_fd, raw_path, stop_reason)

      {:error, reason} ->
        finalize(state, cfg, raw_fd, log_fd, raw_path, "open_error:#{inspect(reason)}")
    end
  end

  defp loop(state, handle, cfg, t0, raw_fd, log_fd) do
    elapsed = cfg.clock.monotonic_us() - t0

    cond do
      elapsed >= cfg.max_duration_ms * 1000 ->
        {"duration_limit", state}

      state.raw_bytes >= cfg.max_raw_bytes ->
        {"size_limit", state}

      state.record_count >= cfg.max_records ->
        {"record_limit", state}

      state.est_export >= cfg.export_budget_bytes ->
        {"export_budget", state}

      true ->
        case safe_read(cfg, handle) do
          {:ok, bytes} ->
            case append(state, bytes, cfg, t0, raw_fd, log_fd) do
              {:ok, state} -> loop(state, handle, cfg, t0, raw_fd, log_fd)
              {:error, reason} -> {"write_error:#{inspect(reason)}", state}
            end

          :timeout ->
            loop(state, handle, cfg, t0, raw_fd, log_fd)

          {:error, reason} ->
            state = discontinuity(state, reason, cfg, t0, log_fd)
            {"read_error:#{inspect(reason)}", state}

          {:crash, message} ->
            {"crash:#{message}", state}
        end
    end
  end

  defp safe_read(cfg, handle) do
    cfg.transport.read(handle, cfg.read_timeout_ms)
  rescue
    e -> {:crash, Exception.message(e)}
  end

  defp append(state, bytes, cfg, t0, raw_fd, log_fd) do
    elapsed = cfg.clock.monotonic_us() - t0
    utc = now_iso(cfg)

    case :file.write(raw_fd, bytes) do
      :ok ->
        offset = state.raw_bytes
        chunks = split_chunks(bytes)
        {records, spans, next_data} = build_records(chunks, offset, elapsed, state.data_count)

        log_event(log_fd, %{
          "event" => "chunk",
          "utc" => utc,
          "mono_us" => elapsed,
          "raw_offset" => offset,
          "bytes" => byte_size(bytes),
          "records" => length(chunks)
        })

        {:ok,
         %{
           state
           | raw_bytes: offset + byte_size(bytes),
             records: state.records ++ records,
             spans: state.spans ++ spans,
             data_count: next_data,
             record_count: state.record_count + length(chunks),
             est_export: state.est_export + length(chunks) * 280 + 3 * byte_size(bytes)
         }}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp build_records(chunks, offset, elapsed, first_index) do
    {records, spans, _offset, count} =
      Enum.reduce(chunks, {[], [], offset, first_index}, fn part, {rs, ss, off, i} ->
        id = "r-" <> pad(i + 1)
        size = byte_size(part)

        record = %{source_id: id, payload: part, time_us: elapsed, gap: false, loss_ref: nil}
        span = %{record_id: id, raw_offset: off, raw_bytes: size, time_us: elapsed}

        {[record | rs], [span | ss], off + size, i + 1}
      end)

    {Enum.reverse(records), Enum.reverse(spans), count}
  end

  defp discontinuity(state, reason, cfg, t0, log_fd) do
    elapsed = cfg.clock.monotonic_us() - t0
    loss_id = "loss-" <> pad(state.loss_count + 1)
    gap_id = "g-" <> pad(state.gap_count + 1)

    loss = %{id: loss_id, raw_offset: state.raw_bytes, raw_bytes: 0, uncertain_after_bytes: 0}
    gap = %{source_id: gap_id, payload: <<>>, time_us: elapsed, gap: true, loss_ref: loss_id}

    log_event(log_fd, %{
      "event" => "discontinuity",
      "utc" => now_iso(cfg),
      "mono_us" => elapsed,
      "raw_offset" => state.raw_bytes,
      "reason" => inspect(reason),
      "loss_id" => loss_id,
      "note" => "zero-byte loss: discontinuity of unknown quantity; no byte count invented"
    })

    %{
      state
      | records: state.records ++ [gap],
        losses: state.losses ++ [loss],
        loss_reasons: state.loss_reasons ++ [reason],
        loss_count: state.loss_count + 1,
        gap_count: state.gap_count + 1,
        record_count: state.record_count + 1,
        est_export: state.est_export + 320
    }
  end

  defp finalize(state, cfg, raw_fd, log_fd, raw_path, stop_reason) do
    closed = not String.starts_with?(stop_reason, ["crash", "open_error", "write_error"])
    stop_utc = now_iso(cfg)

    log_event(log_fd, %{
      "event" => "stop",
      "utc" => stop_utc,
      "stop_reason" => stop_reason,
      "closed" => closed,
      "raw_bytes" => state.raw_bytes,
      "records" => state.record_count
    })

    _ = :file.sync(raw_fd)
    _ = :file.close(raw_fd)
    _ = :file.sync(log_fd)
    _ = :file.close(log_fd)

    raw = File.read!(raw_path)

    if byte_size(raw) != state.raw_bytes do
      {:error, {:raw_size_mismatch, expected: state.raw_bytes, actual: byte_size(raw)}}
    else
      raw_sha = Export.sha256(raw)

      meta = %{
        capture_id: cfg.capture_id,
        scope: cfg.scope,
        source_label: cfg.source_label,
        raw_sha256: raw_sha,
        line_settings: Export.line_settings(cfg.port_opts, state.start_utc),
        loss_indicators:
          [
            "single channel: direction unknown",
            "zero-byte losses mark discontinuities of unknown quantity"
          ] ++ Enum.map(state.loss_reasons, &"read_error:#{inspect(&1)}"),
        closed: closed,
        stop_reason: stop_reason,
        start_utc: state.start_utc,
        stop_utc: stop_utc
      }

      {export, manifest} = Export.build(state, meta)

      if byte_size(export) > @import_export_bound do
        write_acquisition(
          cfg,
          state,
          raw_sha,
          nil,
          stop_reason,
          closed,
          "export_exceeds_import_bound"
        )

        {:error, :export_exceeds_import_bound}
      else
        export_path = Path.join(cfg.out_dir, "export.json")
        File.write!(export_path, export)
        export_sha = Export.sha256(File.read!(export_path))
        derived_sha = get_in(manifest, ["evidence", "derived_sha256"])

        if export_sha != derived_sha do
          {:error, {:export_digest_mismatch, expected: derived_sha, actual: export_sha}}
        else
          File.write!(Path.join(cfg.out_dir, "capture.manifest.json"), Export.encode(manifest))
          write_acquisition(cfg, state, raw_sha, export_sha, stop_reason, closed, "ok")

          {:ok,
           %{
             capture_id: cfg.capture_id,
             dir: cfg.out_dir,
             closed: closed,
             stop_reason: stop_reason,
             raw_bytes: state.raw_bytes,
             raw_sha256: raw_sha,
             export_sha256: export_sha,
             records: state.data_count,
             gaps: state.gap_count,
             losses: state.loss_count
           }}
        end
      end
    end
  end

  defp write_acquisition(cfg, state, raw_sha, export_sha, stop_reason, closed, status) do
    identity = Map.new(state.adapter, fn {k, v} -> {Atom.to_string(k), v} end)

    doc = %{
      "tool" => ScmRecorder.tool(),
      "version" => ScmRecorder.version(),
      "status" => status,
      "capture_id" => cfg.capture_id,
      "scope" => cfg.scope,
      "closed" => closed,
      "stop_reason" => stop_reason,
      "device_name" => state.device,
      "adapter_identity" => identity,
      "port_configuration" => %{
        "speed" => json_value(Keyword.get(cfg.port_opts, :speed)),
        "data_bits" => json_value(Keyword.get(cfg.port_opts, :data_bits)),
        "parity" => Keyword.get(cfg.port_opts, :parity) |> parity_text(),
        "stop_bits" => json_value(Keyword.get(cfg.port_opts, :stop_bits)),
        "read_timeout_ms" => cfg.read_timeout_ms
      },
      "bounds" => %{
        "max_duration_ms" => cfg.max_duration_ms,
        "max_raw_bytes" => cfg.max_raw_bytes,
        "max_records" => cfg.max_records,
        "export_budget_bytes" => cfg.export_budget_bytes
      },
      "counts" => %{
        "raw_bytes" => state.raw_bytes,
        "data_records" => state.data_count,
        "gap_markers" => state.gap_count,
        "losses" => state.loss_count
      },
      "timebase" => %{
        "kind" => "monotonic",
        "resolution_us" => 1,
        "note" =>
          "time_us is elapsed microseconds from session start; UTC is kept separately in receive-log.jsonl"
      },
      "transport_module" => Atom.to_string(cfg.transport),
      "clock_module" => Atom.to_string(cfg.clock),
      "elixir_version" => System.version(),
      "otp_release" => List.to_string(:erlang.system_info(:otp_release)),
      "node" => Atom.to_string(node()),
      "session_start_utc" => state.start_utc,
      "raw_sha256" => raw_sha,
      "export_sha256" => export_sha
    }

    File.write!(Path.join(cfg.out_dir, "acquisition.json"), Export.encode(doc))
  end

  defp parity_text(nil), do: :null
  defp parity_text(parity), do: Atom.to_string(parity)

  defp json_value(nil), do: :null
  defp json_value(value), do: value

  defp split_chunks(bytes), do: split_chunks(bytes, [])

  defp split_chunks(<<part::binary-size(@chunk_bytes), rest::binary>>, acc),
    do: split_chunks(rest, [part | acc])

  defp split_chunks(<<>>, acc), do: Enum.reverse(acc)
  defp split_chunks(rest, acc), do: Enum.reverse([rest | acc])

  defp log_event(fd, entry), do: :file.write(fd, Export.encode(entry) <> "\n")

  defp now_iso(cfg), do: DateTime.to_iso8601(cfg.clock.utc_now())

  defp pad(n), do: String.pad_leading(Integer.to_string(n), 6, "0")
end
