defmodule ScmRecord.Replay do
  @moduledoc """
  Deterministic, file-based replay of recorded or synthetic streams.

  This layer reads replay streams from files and hands their records to pure
  decoders. It is deliberately not a transport: there is no clock, no device,
  no port and no write path anywhere in it. Records are consumed in file
  order; timestamps are validated for consistency and monotonicity but never
  reordered or invented.

  A stream is a JSON document of the shape proposed in FIRST-SPRINT.md:

      {"schema_version": 1,
       "records": [
         {"source_id": "book-example-18",
          "origin": "derived",
          "layer": "application",
          "direction": "unknown",
          "time_us": null,
          "hex": "66 00 53 00",
          "context": {"family_decimal": 181, "word_order": "little"},
          "source": "938914.pdf p. 18"}
       ]}

  Stream-level invariants enforced here:

    * every record must be individually valid (see `ScmRecord.Replay.Record`);
    * a stream must not mix timed and untimed records ("mixed time bases");
    * timestamps must be non-decreasing when present;
    * JSON must decode with the OTP stdlib `:json` module (no dependencies).
  """

  alias ScmRecord.Replay.Record

  defstruct [:records, :time_base, :label, :session_id]

  @type t :: %__MODULE__{
          records: [Record.t()],
          time_base: :monotonic_us | :none,
          label: String.t() | nil,
          session_id: String.t() | nil
        }

  @doc """
  Reads and validates a replay stream from a JSON file.

  Returns `{:ok, stream}` or `{:error, reason}`. Original evidence is never
  modified; the file is only read.
  """
  def load_stream(path) when is_binary(path) do
    with {:ok, body} <- read_file(path),
         {:ok, doc} <- decode_json(body),
         {:ok, raw_records} <- fetch_records(doc),
         {:ok, records} <- build_records(raw_records),
         {:ok, time_base} <- validate_time_base(records) do
      {:ok,
       %__MODULE__{
         records: records,
         time_base: time_base,
         label: Map.get(doc, "label") || Map.get(doc, "scope"),
         # Optional identity of the communication session this stream
         # records. Used to scope invalidation: an event whose affected
         # object is unknown may only withdraw observations dependent on the
         # same session.
         session_id: session_id(doc)
       }}
    end
  end

  defp session_id(doc) do
    case Map.get(doc, "session") do
      s when is_binary(s) and s != "" -> s
      _ -> nil
    end
  end

  @doc """
  Folds a function over the records of a stream, deterministically.

  `fun` receives `(record, acc)` and returns the new accumulator. This is the
  only "clock" replay has: file order.
  """
  def reduce(%__MODULE__{records: records}, fun, acc) when is_function(fun, 2) do
    Enum.reduce(records, acc, fun)
  end

  @doc """
  Decodes a whole stream into tagged events, keeping provenance per record.

  Application-layer records are decoded with their explicit context; link
  records are pushed through a per-direction candidate link parser; gap
  markers surface as `{:gap, record}` so downstream state can go stale.
  Records with an unhandled layer are surfaced, never silently dropped.

  Capture segmentation (R1): a gap ends the contiguous capture segment of
  every affected direction — the buffered partial structure is finalized as
  an `:incomplete` event marked `:capture_gap_boundary`, and subsequent bytes
  start a new segment with a fresh parser. No frame can be constructed
  across a gap. A gap of unknown direction affects all active parsers; a
  gap of known direction affects only that channel. Link records of unknown
  direction are never concatenated with each other (they may come from
  different channels): each one is parsed and finalized in isolation.

  Offsets are relative to the direction's current capture segment; the
  segment and contributing records identify the position in the recording.
  """
  def decode_events(%__MODULE__{records: records}) do
    {events, link_states} =
      Enum.reduce(records, {[], %{}}, fn record, {acc, link_states} ->
        cond do
          record.gap ->
            {closed, link_states} = close_segments_at_gap(link_states, record)
            # Forward order: finalized segment events, then the gap marker.
            {[{:gap, record} | Enum.reverse(closed)] ++ acc, link_states}

          record.layer == :application ->
            # An absent or empty context map means "no documented object
            # context": pass nil so the reply is honestly uncorrelated.
            context = if record.context == %{}, do: nil, else: record.context

            decoded =
              ScmRecord.Protocol.Application.decode(
                record.payload,
                context,
                provenance: record.source
              )

            {[{:application, record, decoded} | acc], link_states}

          record.layer == :link ->
            entry =
              Map.get(link_states, record.direction) ||
                %{parser: nil, last_record: nil, segment: 0}

            parser = entry.parser || ScmRecord.Protocol.Link.init(direction: record.direction)
            {link_events, parser} = ScmRecord.Protocol.Link.push(parser, record.payload)

            {link_events, parser, segment_bump} =
              if record.direction == :unknown do
                # Continuity between unknown-direction records cannot be
                # established: each record is its own capture segment.
                {final_events, parser} = ScmRecord.Protocol.Link.finalize(parser)
                {link_events ++ final_events, nil, 1}
              else
                {link_events, parser, 0}
              end

            tagged = Enum.map(link_events, &{:link, record, &1})

            link_states =
              Map.put(link_states, record.direction, %{
                parser: parser,
                last_record: record,
                segment: entry.segment + segment_bump
              })

            {Enum.reverse(tagged) ++ acc, link_states}
        end
      end)

    # End each direction's parser: a partial frame still buffered when the
    # stream ends is surfaced as an incomplete event, never repaired. The
    # event is attributed to the last record of that direction.
    trailing =
      link_states
      |> Enum.filter(fn {_direction, %{parser: parser}} -> parser != nil end)
      |> Enum.sort_by(fn {direction, _} -> direction end)
      |> Enum.flat_map(fn {_direction, %{parser: parser, last_record: last_record}} ->
        {final_events, _parser} = ScmRecord.Protocol.Link.finalize(parser)
        Enum.map(final_events, &{:link, last_record, &1})
      end)

    Enum.reverse(events) ++ trailing
  end

  # A gap ends the contiguous capture segment of every affected direction.
  # Buffered partial structures are finalized (never bridged with post-gap
  # bytes) and marked as discontinuous; the next link record of that
  # direction starts a fresh parser in a new segment.
  defp close_segments_at_gap(link_states, gap_record) do
    affected =
      case gap_record.direction do
        :unknown -> Map.keys(link_states)
        direction -> [direction]
      end

    Enum.reduce(affected, {[], link_states}, fn direction, {acc, states} ->
      case Map.get(states, direction) do
        %{parser: parser, last_record: last_record, segment: segment}
        when not is_nil(parser) ->
          {final_events, _parser} = ScmRecord.Protocol.Link.finalize(parser)

          tagged =
            Enum.map(final_events, fn event ->
              {:link, last_record,
               %{
                 event
                 | detail:
                     event.detail ++
                       [:capture_gap_boundary, {:gap_record_id, gap_record.source_id}]
               }}
            end)

          states =
            Map.put(states, direction, %{
              parser: nil,
              last_record: nil,
              segment: segment + 1
            })

          {acc ++ tagged, states}

        _ ->
          {acc, states}
      end
    end)
  end

  @doc """
  Maps decoded stream events to qualified `ScmRecord.State.Event`s.

  Correlated, modelled replies become value events under a stable key.
  An uncorrelated read-object reply cannot establish which object it
  describes, so it is routed with key `:all` — the reducer withdraws every
  observation dependent on the same communication session instead of keeping
  a previous one as current. Link events are diagnostic only and never
  become state; a future routing of link frames into state must pass
  `ScmRecord.Protocol.Link.frame_eligible?/1` first.

  `opts` accepts `:session` (the communication session identity, normally
  the loaded stream's `:session_id`); it is attached to every state event so
  the reducer can scope invalidation by provenance.
  """
  def to_state_events(stream_events, opts \\ []) do
    session = Keyword.get(opts, :session)

    Enum.flat_map(stream_events, fn
      {:gap, record} ->
        [
          %ScmRecord.State.Event{
            kind: :gap,
            time_us: record.time_us,
            source: record.source,
            session: session
          }
        ]

      {:application, record, decoded} ->
        state_event(record, decoded, session)

      {:link, _record, _link_event} ->
        []
    end)
  end

  defp state_event(record, decoded, session) do
    {key, value} = observation_target(decoded)

    if is_nil(key) do
      []
    else
      [
        %ScmRecord.State.Event{
          kind: :value,
          key: key,
          value: value,
          quality: decoded.quality,
          correlation: decoded.correlation,
          time_us: record.time_us,
          source: decoded.provenance,
          byte_order: decoded.byte_order,
          session: session,
          assumptions: decoded.assumptions,
          notes: Enum.map(decoded.notes, &note_text/1)
        }
      ]
    end
  end

  defp observation_target(%ScmRecord.Protocol.Application.Decoded{
         kind: {:read_object_positive, :current_programme_number},
         values: values
       }) do
    {:programme_number, Map.get(values, :programme_number)}
  end

  # A generic read-object reply without object context: the object it
  # describes is unknown, so every current value must be withdrawn.
  defp observation_target(%ScmRecord.Protocol.Application.Decoded{
         kind: :read_object_positive,
         quality: :unknown_context
       }) do
    {:all, nil}
  end

  defp observation_target(%ScmRecord.Protocol.Application.Decoded{
         kind: :unit_status,
         values: values
       }) do
    {:unit_status, Map.get(values, :status)}
  end

  defp observation_target(_decoded), do: {nil, nil}

  defp note_text(note) when is_binary(note), do: note
  defp note_text(note) when is_tuple(note), do: inspect(note)

  defp read_file(path) do
    case File.read(path) do
      {:ok, body} -> {:ok, body}
      {:error, reason} -> {:error, {:unreadable_file, path, reason}}
    end
  end

  defp decode_json(body) do
    # Erlang/OTP 28 stdlib: raises on malformed input, returns the term.
    {:ok, :json.decode(body)}
  rescue
    e -> {:error, {:invalid_json, Exception.message(e)}}
  end

  defp fetch_records(%{"schema_version" => version, "records" => raw})
       when is_integer(version) and is_list(raw),
       do: {:ok, raw}

  defp fetch_records(_doc), do: {:error, :missing_records_envelope}

  defp build_records(raw_records) do
    raw_records
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {raw, index}, {:ok, acc} ->
      case Record.new(raw) do
        {:ok, record} -> {:cont, {:ok, [record | acc]}}
        {:error, reason} -> {:halt, {:error, {:invalid_record, index, reason}}}
      end
    end)
    |> case do
      {:ok, records} -> {:ok, Enum.reverse(records)}
      error -> error
    end
  end

  defp validate_time_base(records) do
    timed? = &match?(%Record{time_us: t} when is_integer(t), &1)
    timed_count = Enum.count(records, timed?)
    untimed_count = length(records) - timed_count

    cond do
      records == [] ->
        {:ok, :none}

      timed_count > 0 and untimed_count > 0 ->
        {:error, :mixed_time_bases}

      timed_count == 0 ->
        {:ok, :none}

      true ->
        if monotonic?(records) do
          {:ok, :monotonic_us}
        else
          {:error, :non_monotonic_timestamps}
        end
    end
  end

  defp monotonic?([]), do: true
  defp monotonic?([%Record{time_us: t}]), do: is_integer(t)

  defp monotonic?([%Record{time_us: a}, %Record{time_us: b} = next | rest]) do
    if is_integer(a) and is_integer(b) and b >= a do
      monotonic?([next | rest])
    else
      false
    end
  end
end
