defmodule ScmRecord.Capture.Evidence do
  @moduledoc """
  Strict, versioned admission of a derived export against its raw recording
  (review finding V1 / task S02).

  A manifest hash proves the raw file is intact; it does not prove that the
  replay export corresponds to it. This module closes that gap. An export is
  admitted only when an **evidence map** in the manifest accounts for every
  byte of the raw recording exactly once:

      {"schema": "nerveSCM.evidence-map.v1",
       "kind": "serial_bytes",
       "transform": {"tool": "...", "version": "..."},
       "raw_sha256": "<digest of the raw recording>",
       "derived_sha256": "<digest of the export file>",
       "container": {"header_bytes": 4, "trailer_bytes": 2},
       "spans":   [{"record_id": "raw-0", "raw_offset": 4, "raw_bytes": 21,
                    "channel": "ch-pc", "time_us": 1000}],
       "losses":  [{"id": "loss-1", "raw_offset": 25, "raw_bytes": 3,
                    "uncertain_after_bytes": 0}]}

  Rules:

    * the map binds both digests and the transform version. Either digest
      disagreeing with the file it describes rejects the export;
    * every non-gap record owns exactly one span, every span names exactly
      one record, and the record's payload must equal the raw bytes at that
      span (altered or unrelated payloads fail here);
    * records appear in ascending raw-offset order and spans never overlap
      (reordered, duplicated or repeated material fails here);
    * a record of known direction must map to the span's channel through the
      manifest's `direction_mapping` (a channel swap fails here);
    * a span time must equal the record time;
    * every observed byte is one of: exported payload, a declared loss, or
      container overhead (header/trailer, accounted separately). Anything
      else is unaccounted and rejected;
    * each loss must be marked by a gap record in the export, placed between
      its neighbouring records, and each gap record must sit on one loss, so
      no replay structure can be presented as continuous across lost bytes;
    * a gap record must not claim a known direction (V8): the v1 loss schema
      binds offsets and lengths, not channels, so a directional loss scope
      is unproven. Unproven scope is global — the gap affects every parser.
      A narrower scope needs an explicitly defined, verified channel
      contract in a future schema version, never an annotation;
    * bytes declared uncertain after a loss are listed as excluded record
      ids: observed, but not qualified for interpretation. Their byte count
      is the **union** of the uncertain ranges (overlapping ranges are never
      double-counted) and can never exceed the observed raw bytes;
    * the evidence class must be `serial_bytes`. Host counter journals are a
      different class and are never admitted as recordings.

  `admit/4` is pure. `ScmRecord.Capture.import/1` reads the files, rechecks
  the raw source afterwards and never writes anything.
  """

  alias ScmRecord.Replay
  alias ScmRecord.Replay.Record

  @schema "nerveSCM.evidence-map.v1"
  @serial_class "serial_bytes"
  @evidence_fields ~w(schema kind transform raw_sha256 derived_sha256 container spans losses)

  def schema, do: @schema
  def serial_class, do: @serial_class

  @doc """
  Validates and normalizes an evidence map. Unknown top-level fields are
  rejected so that evidence cannot be extended silently.
  """
  def validate_map(map) when is_map(map) do
    with :ok <- check_schema(Map.get(map, "schema")),
         {:ok, kind} <- non_blank(map, "kind"),
         {:ok, transform} <- fetch_transform(map),
         {:ok, raw_sha256} <- fetch_sha256(map, "raw_sha256"),
         {:ok, derived_sha256} <- fetch_sha256(map, "derived_sha256"),
         {:ok, container} <- fetch_container(map),
         {:ok, spans} <- fetch_spans(map),
         {:ok, losses} <- fetch_losses(map),
         :ok <- reject_unknown_fields(map) do
      {:ok,
       %{
         schema: @schema,
         kind: kind,
         transform: transform,
         raw_sha256: raw_sha256,
         derived_sha256: derived_sha256,
         container: container,
         spans: spans,
         losses: losses
       }}
    end
  end

  def validate_map(other), do: {:error, {:invalid_evidence_map, {:map_required, other}}}

  @doc """
  Admits `stream` as a faithful export of `raw`. `derived_sha256` is the
  digest of the export file the stream was loaded from. Returns
  `{:ok, accounting}` or `{:error, reason}`.
  """
  def admit(raw, %Replay{records: records}, manifest, derived_sha256)
      when is_binary(raw) and is_binary(derived_sha256) do
    evidence = manifest.evidence
    raw_size = byte_size(raw)
    data = Enum.filter(records, &(!&1.gap))
    gaps = Enum.count(records, & &1.gap)

    with :ok <- check_class(evidence.kind),
         :ok <- check_digest(evidence.raw_sha256, manifest.raw_source.sha256, :raw),
         :ok <- check_digest(evidence.derived_sha256, derived_sha256, :derived),
         :ok <- check_container(evidence.container, raw_size),
         :ok <- check_nonempty(data),
         {:ok, placed} <- place_spans(evidence.spans, data, raw, manifest),
         :ok <- check_order(placed),
         {:ok, _gap_placements} <-
           place_gaps(records, evidence.losses, placed, evidence.container, raw_size),
         :ok <- check_coverage(placed, evidence.losses, evidence.container, raw_size),
         {:ok, uncertain} <- uncertain_records(evidence.losses, placed, raw_size) do
      payload = placed |> Enum.map(&elem(&1, 1).raw_bytes) |> Enum.sum()
      loss_bytes = evidence.losses |> Enum.map(& &1.raw_bytes) |> Enum.sum()
      container_bytes = evidence.container.header_bytes + evidence.container.trailer_bytes

      if payload + loss_bytes + container_bytes == raw_size do
        {:ok,
         %{
           kind: :serial_bytes,
           raw_bytes: raw_size,
           covered_bytes: raw_size,
           payload_bytes: payload,
           loss_bytes: loss_bytes,
           container_bytes: container_bytes,
           uncertain_bytes: uncertain.bytes,
           spans: length(placed),
           losses: length(evidence.losses),
           gap_markers: gaps,
           excluded_record_ids: uncertain.record_ids
         }}
      else
        {:error,
         {:coverage_accounting_mismatch, raw_size, payload + loss_bytes + container_bytes}}
      end
    end
  end

  # --- map validation -----------------------------------------------------

  defp check_schema(@schema), do: :ok
  defp check_schema(other), do: {:error, {:invalid_evidence_map, {:unsupported_schema, other}}}

  defp non_blank(map, key) do
    case Map.get(map, key) do
      value when is_binary(value) ->
        if String.trim(value) != "" and String.trim(value) == value,
          do: {:ok, value},
          else: {:error, {:invalid_evidence_map, {:blank_identifier, key}}}

      other ->
        {:error, {:invalid_evidence_map, {:missing_or_invalid, key, other}}}
    end
  end

  defp fetch_transform(map) do
    case Map.get(map, "transform") do
      transform when is_map(transform) ->
        with {:ok, tool} <- non_blank(transform, "tool"),
             {:ok, version} <- non_blank(transform, "version") do
          {:ok, %{tool: tool, version: version}}
        end

      other ->
        {:error, {:invalid_evidence_map, {:missing_or_invalid, "transform", other}}}
    end
  end

  defp fetch_sha256(map, key) do
    case Map.get(map, key) do
      value when is_binary(value) ->
        if Regex.match?(~r/^[0-9a-fA-F]{64}$/, value),
          do: {:ok, String.downcase(value)},
          else: {:error, {:invalid_evidence_map, {:invalid_sha256, key, value}}}

      other ->
        {:error, {:invalid_evidence_map, {:missing_or_invalid, key, other}}}
    end
  end

  defp fetch_container(map) do
    case denull(Map.get(map, "container", %{})) do
      nil ->
        fetch_container(%{})

      container when is_map(container) ->
        with {:ok, header} <- non_negative(container, "header_bytes", 0),
             {:ok, trailer} <- non_negative(container, "trailer_bytes", 0),
             :ok <- reject_unknown_fields(container, ~w(header_bytes trailer_bytes)) do
          {:ok, %{header_bytes: header, trailer_bytes: trailer}}
        end

      other ->
        {:error, {:invalid_evidence_map, {:invalid_container, other}}}
    end
  end

  defp fetch_spans(map) do
    case Map.get(map, "spans") do
      list when is_list(list) ->
        list
        |> Enum.with_index()
        |> Enum.reduce_while({:ok, []}, fn {span, index}, {:ok, acc} ->
          case fetch_span(span) do
            {:ok, span} ->
              {:cont, {:ok, [span | acc]}}

            {:error, detail} ->
              {:halt, {:error, {:invalid_evidence_map, {:invalid_span, index, detail}}}}
          end
        end)
        |> case do
          {:ok, reversed} -> {:ok, Enum.reverse(reversed)}
          error -> error
        end

      other ->
        {:error, {:invalid_evidence_map, {:missing_or_invalid, "spans", other}}}
    end
  end

  defp fetch_span(span) when is_map(span) do
    with {:ok, id} <- non_blank(span, "record_id"),
         {:ok, offset} <- non_negative(span, "raw_offset", nil),
         {:ok, bytes} <- non_negative(span, "raw_bytes", nil),
         {:ok, channel} <- non_blank(span, "channel"),
         {:ok, time_us} <- optional_time(span) do
      {:ok,
       %{record_id: id, raw_offset: offset, raw_bytes: bytes, channel: channel, time_us: time_us}}
    end
  end

  defp fetch_span(other), do: {:error, {:span_must_be_a_map, other}}

  defp optional_time(span) do
    case denull(Map.get(span, "time_us")) do
      nil -> {:ok, nil}
      t when is_integer(t) and t >= 0 -> {:ok, t}
      other -> {:error, {:invalid_time_us, other}}
    end
  end

  defp fetch_losses(map) do
    case denull(Map.get(map, "losses", [])) do
      nil ->
        fetch_losses(%{})

      list when is_list(list) ->
        list
        |> Enum.with_index()
        |> Enum.reduce_while({:ok, []}, fn {loss, index}, {:ok, acc} ->
          case fetch_loss(loss) do
            {:ok, loss} ->
              {:cont, {:ok, [loss | acc]}}

            {:error, detail} ->
              {:halt, {:error, {:invalid_evidence_map, {:invalid_loss, index, detail}}}}
          end
        end)
        |> case do
          {:ok, reversed} ->
            losses = Enum.reverse(reversed)
            ids = Enum.map(losses, & &1.id)

            if length(Enum.uniq(ids)) == length(ids),
              do: {:ok, losses},
              else: {:error, {:invalid_evidence_map, {:duplicate_loss_id, ids -- Enum.uniq(ids)}}}

          error ->
            error
        end

      other ->
        {:error, {:invalid_evidence_map, {:missing_or_invalid, "losses", other}}}
    end
  end

  defp fetch_loss(loss) when is_map(loss) do
    with {:ok, id} <- non_blank(loss, "id"),
         {:ok, offset} <- non_negative(loss, "raw_offset", nil),
         {:ok, bytes} <- non_negative(loss, "raw_bytes", nil),
         {:ok, uncertain} <- non_negative(loss, "uncertain_after_bytes", 0) do
      {:ok, %{id: id, raw_offset: offset, raw_bytes: bytes, uncertain_after_bytes: uncertain}}
    end
  end

  defp fetch_loss(other), do: {:error, {:loss_must_be_a_map, other}}

  defp non_negative(map, key, default) do
    case denull(Map.get(map, key, default)) do
      nil ->
        if(default == nil, do: {:error, {:missing_or_invalid, key, nil}}, else: {:ok, default})

      n when is_integer(n) and n >= 0 ->
        {:ok, n}

      other ->
        {:error, {:missing_or_invalid, key, other}}
    end
  end

  defp reject_unknown_fields(map, allowed \\ @evidence_fields) do
    case Map.keys(map) -- allowed do
      [] -> :ok
      unknown -> {:error, {:invalid_evidence_map, {:unknown_fields, Enum.sort(unknown)}}}
    end
  end

  # OTP's :json decodes JSON null as the atom :null; treat it as absent.
  defp denull(:null), do: nil
  defp denull(value), do: value

  # --- admission ------------------------------------------------------------

  defp check_class(@serial_class), do: :ok
  defp check_class(other), do: {:error, {:evidence_class_not_admitted, other}}

  defp check_digest(expected, actual, _which) when expected == actual, do: :ok

  defp check_digest(expected, actual, which),
    do: {:error, {digest_error(which), expected: expected, actual: actual}}

  defp digest_error(:raw), do: :evidence_raw_digest_mismatch
  defp digest_error(:derived), do: :evidence_derived_digest_mismatch

  defp check_nonempty([]), do: {:error, :empty_export}
  defp check_nonempty(_data), do: :ok

  defp check_container(container, raw_size) do
    if container.header_bytes + container.trailer_bytes <= raw_size,
      do: :ok,
      else:
        {:error,
         {:container_exceeds_raw, container.header_bytes + container.trailer_bytes, raw_size}}
  end

  # Every data record owns exactly one span and each span names one record.
  # The span's bytes are compared with the record payload here.
  defp place_spans(spans, data, raw, manifest) do
    by_record = Map.new(data, &{&1.source_id, &1})

    dupes = Enum.map(spans, & &1.record_id) -- Enum.uniq(Enum.map(spans, & &1.record_id))

    cond do
      dupes != [] ->
        {:error, {:duplicate_span, hd(dupes)}}

      true ->
        spans_by_id = Map.new(spans, &{&1.record_id, &1})

        data
        |> Enum.reduce_while({:ok, []}, fn record, {:ok, acc} ->
          case Map.fetch(spans_by_id, record.source_id) do
            :error ->
              {:halt, {:error, {:record_without_span, record.source_id}}}

            {:ok, span} ->
              case check_span(record, span, raw, manifest) do
                :ok -> {:cont, {:ok, [{record, span} | acc]}}
                error -> {:halt, error}
              end
          end
        end)
        |> case do
          {:ok, reversed} ->
            orphans = Enum.map(spans, & &1.record_id) -- Map.keys(by_record)

            if orphans == [],
              do: {:ok, Enum.reverse(reversed)},
              else: {:error, {:span_without_record, hd(orphans)}}

          error ->
            error
        end
    end
  end

  defp check_span(record, span, raw, manifest) do
    with :ok <- check_bounds(span, byte_size(raw)),
         :ok <- check_channel(record, span, manifest),
         :ok <- check_time(record, span) do
      payload = binary_part(raw, span.raw_offset, span.raw_bytes)

      if payload == record.payload,
        do: :ok,
        else: {:error, {:payload_mismatch, record.source_id}}
    end
  end

  defp check_bounds(span, raw_size) do
    if span.raw_offset + span.raw_bytes <= raw_size,
      do: :ok,
      else: {:error, {:span_out_of_range, span.record_id}}
  end

  # A record of known direction must be mapped to the span's channel.
  defp check_channel(%Record{direction: :unknown}, _span, _manifest), do: :ok

  defp check_channel(%Record{direction: direction}, span, manifest) do
    case Map.fetch(manifest.direction_mapping, Atom.to_string(direction)) do
      {:ok, channel} when channel == span.channel ->
        :ok

      {:ok, channel} ->
        {:error, {:channel_mismatch, span.record_id, expected: channel, actual: span.channel}}

      :error ->
        {:error, {:direction_not_mapped, span.record_id, direction}}
    end
  end

  defp check_time(record, span) do
    if record.time_us == span.time_us,
      do: :ok,
      else: {:error, {:span_time_mismatch, span.record_id}}
  end

  # File order must follow raw order, and spans must not overlap.
  defp check_order(placed) do
    offsets = Enum.map(placed, fn {_record, span} -> span.raw_offset end)
    pairs = Enum.zip(Enum.drop(offsets, 1), offsets)

    case Enum.find_index(pairs, fn {later, earlier} -> later < earlier end) do
      nil ->
        placed
        |> Enum.map(fn {_record, span} -> span end)
        |> Enum.chunk_every(2, 1, :discard)
        |> Enum.reduce_while(:ok, fn [a, b], :ok ->
          if a.raw_offset + a.raw_bytes <= b.raw_offset,
            do: {:cont, :ok},
            else: {:halt, {:error, {:overlapping_spans, b.record_id}}}
        end)

      index ->
        {record, _span} = Enum.at(placed, index + 1)
        {:error, {:records_out_of_order, record.source_id}}
    end
  end

  # Each gap record must sit on one loss, placed in the raw space between its
  # neighbouring data records (file order); each loss must be marked by
  # exactly one gap record.
  defp place_gaps(records, losses, placed, container, raw_size) do
    span_by_id = Map.new(placed, fn {record, span} -> {record.source_id, span} end)
    loss_by_id = Map.new(losses, &{&1.id, &1})
    floor = container.header_bytes
    ceiling = raw_size - container.trailer_bytes

    # For every record, the raw offset where the next data record begins.
    next_start =
      records
      |> Enum.with_index()
      |> Enum.reverse()
      |> Enum.reduce({%{}, ceiling}, fn {record, index}, {map, next_offset} ->
        offset = if record.gap, do: next_offset, else: span_by_id[record.source_id].raw_offset
        {Map.put(map, index, offset), if(record.gap, do: next_offset, else: offset)}
      end)
      |> elem(0)

    records
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, [], floor, MapSet.new()}, fn {record, index},
                                                            {:ok, acc, prev_end, used} ->
      if record.gap do
        case place_gap(record, loss_by_id, prev_end, next_start[index], used) do
          {:ok, loss_id} ->
            {:cont,
             {:ok, [{record.source_id, loss_id} | acc], prev_end, MapSet.put(used, loss_id)}}

          error ->
            {:halt, {:error, error}}
        end
      else
        span = span_by_id[record.source_id]
        {:cont, {:ok, acc, span.raw_offset + span.raw_bytes, used}}
      end
    end)
    |> case do
      {:ok, reversed, _prev_end, used} ->
        unmarked = Enum.map(losses, & &1.id) -- Enum.to_list(used)

        if unmarked == [],
          do: {:ok, Enum.reverse(reversed)},
          else: {:error, {:loss_without_gap_marker, hd(unmarked)}}

      {:error, error} ->
        error
    end
  end

  defp place_gap(gap, loss_by_id, prev_end, next_start, used) do
    ref = gap.context["loss_ref"]

    cond do
      # V8: the loss schema carries no channel binding, so a directional
      # claim on a gap is unproven. Reject it at admission; replay treats
      # recorded gaps as global as well (defence in depth).
      gap.direction != :unknown ->
        {:error, {:gap_direction_not_evidenced, gap.source_id, gap.direction}}

      not (is_binary(ref) and String.trim(ref) != "") ->
        {:error, {:gap_without_loss_reference, gap.source_id}}

      not Map.has_key?(loss_by_id, ref) ->
        {:error, {:unknown_loss_reference, gap.source_id, ref}}

      MapSet.member?(used, ref) ->
        {:error, {:loss_referenced_twice, ref, gap.source_id}}

      true ->
        loss = loss_by_id[ref]

        if prev_end <= loss.raw_offset and loss.raw_offset + loss.raw_bytes <= next_start,
          do: {:ok, ref},
          else: {:error, {:loss_outside_gap, ref, gap.source_id}}
    end
  end

  # Union of payload, losses and container must tile the raw recording.
  defp check_coverage(placed, losses, container, raw_size) do
    intervals =
      [
        {0, container.header_bytes, "container"},
        {raw_size - container.trailer_bytes, container.trailer_bytes, "container"}
      ] ++
        Enum.map(placed, fn {_record, span} ->
          {span.raw_offset, span.raw_bytes, span.record_id}
        end) ++
        Enum.map(losses, fn loss -> {loss.raw_offset, loss.raw_bytes, loss.id} end)

    intervals
    |> Enum.reject(fn {_offset, bytes, _label} -> bytes == 0 end)
    |> Enum.sort_by(fn {offset, _bytes, _label} -> offset end)
    |> Enum.reduce_while({:ok, 0, "container"}, fn {offset, bytes, label},
                                                   {:ok, cursor, previous} ->
      cond do
        offset > cursor -> {:halt, {:error, {:unaccounted_bytes, cursor, offset - cursor}}}
        offset < cursor -> {:halt, {:error, {:overlapping_coverage, previous, label}}}
        true -> {:cont, {:ok, cursor + bytes, label}}
      end
    end)
    |> case do
      {:ok, cursor, _} when cursor == raw_size -> :ok
      {:ok, cursor, _} -> {:error, {:unaccounted_bytes, cursor, raw_size - cursor}}
      error -> error
    end
  end

  # Bytes declared uncertain after a loss exclude the records covering them.
  defp uncertain_records(losses, placed, raw_size) do
    ranges =
      for loss <- losses,
          loss.uncertain_after_bytes > 0,
          start = loss.raw_offset + loss.raw_bytes,
          do: {start, start + loss.uncertain_after_bytes}

    with :ok <-
           Enum.reduce_while(ranges, :ok, fn {start, stop}, :ok ->
             if stop <= raw_size,
               do: {:cont, :ok},
               else: {:halt, {:error, {:uncertain_range_out_of_range, start, stop, raw_size}}}
           end) do
      ids =
        for {record, span} <- placed,
            Enum.any?(ranges, fn {start, stop} ->
              start < span.raw_offset + span.raw_bytes and stop > span.raw_offset
            end),
            do: record.source_id

      # V9 (bonus): overlapping uncertain ranges count once — the union,
      # never the sum. The union is a subset of the observed recording.
      bytes =
        ranges
        |> merge_ranges()
        |> Enum.map(fn {a, b} -> b - a end)
        |> Enum.sum()

      if bytes <= raw_size do
        {:ok, %{bytes: bytes, record_ids: ids}}
      else
        {:error, {:uncertain_bytes_exceed_raw, bytes, raw_size}}
      end
    end
  end

  # Merge half-open [start, stop) ranges into their disjoint union.
  defp merge_ranges(ranges) do
    ranges
    |> Enum.sort()
    |> Enum.reduce([], fn
      {a, b}, [{pa, pb} | rest] when a <= pb -> [{pa, max(pb, b)} | rest]
      {a, b}, acc -> [{a, b} | acc]
    end)
  end
end
