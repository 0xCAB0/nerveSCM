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

  Stream-level invariants enforced here (the strict import contract, R4):

    * the file must not exceed `max_stream_bytes/0` (checked before reading);
    * the envelope must declare exactly `schema_version: 1`;
    * at most `max_records/0` records, each individually valid
      (see `ScmRecord.Replay.Record`), with unique `source_id`s;
    * a stream containing `:recorded` records must carry a non-empty
      `session` identity (the capture session);
    * a stream must not mix timed and untimed records ("mixed time bases");
    * timestamps must be non-decreasing when present;
    * JSON must decode with the OTP stdlib `:json` module (no dependencies).

  This is an intentionally limited small-capture importer: the bounds are
  explicit, and rejected inputs return actionable `{:error, reason}` tuples
  instead of crashing a replay process. The original file is only read,
  never modified.
  """

  alias ScmRecord.Replay.Pairing
  alias ScmRecord.Replay.Record

  # Intentionally limited small-capture importer bounds (R4). Larger
  # captures need a streaming importer with measured justification.
  @max_stream_bytes 4_194_304
  @max_records 10_000
  @schema_version 1

  def max_stream_bytes, do: @max_stream_bytes
  def max_records, do: @max_records
  def schema_version, do: @schema_version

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
    with {:ok, body} <- read_file(path), do: parse_stream(body)
  end

  @doc """
  Parses and validates a replay stream from its exact bytes, enforcing the
  same contract as `load_stream/1` (including the size bound).

  The capture import reads the export **once** and passes the same binary
  here and to the digest computation (V11), so the digest always binds the
  bytes actually parsed — there is no second read that could observe a
  different file.
  """
  def parse_stream(body) when is_binary(body) do
    if byte_size(body) > @max_stream_bytes do
      {:error, {:oversized_stream, byte_size(body), @max_stream_bytes}}
    else
      with {:ok, doc} <- decode_json(body),
           {:ok, raw_records} <- fetch_records(doc),
           {:ok, session_id} <- fetch_session(doc),
           {:ok, label} <- fetch_label(doc),
           {:ok, records} <- build_records(raw_records),
           :ok <- check_unique_source_ids(records),
           :ok <- check_recorded_session(records, session_id),
           {:ok, time_base} <- validate_time_base(records) do
        {:ok,
         %__MODULE__{
           records: records,
           time_base: time_base,
           label: label,
           # Optional identity of the communication session this stream
           # records (required for recorded data). Used to scope invalidation:
           # an event whose affected object is unknown may only withdraw
           # observations dependent on the same session.
           session_id: session_id
         }}
      end
    end
  end

  defp fetch_session(doc) do
    case Map.get(doc, "session") do
      nil -> {:ok, nil}
      s when is_binary(s) and s != "" -> {:ok, s}
      s -> {:error, {:invalid_session, s}}
    end
  end

  defp fetch_label(doc) do
    case Map.get(doc, "label") || Map.get(doc, "scope") do
      nil -> {:ok, nil}
      l when is_binary(l) -> {:ok, l}
      l -> {:error, {:invalid_label, l}}
    end
  end

  defp check_unique_source_ids(records) do
    ids = Enum.map(records, & &1.source_id)

    case ids -- Enum.uniq(ids) do
      [] -> :ok
      [dup | _] -> {:error, {:duplicate_source_id, dup}}
    end
  end

  defp check_recorded_session(records, session_id) do
    if is_nil(session_id) and Enum.any?(records, &(&1.origin == :recorded)) do
      {:error, :recorded_stream_requires_session}
    else
      :ok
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
  gap of known direction affects only that channel **for synthetic/derived
  demonstrations**. For recorded evidence (V8) the loss schema carries no
  verified channel contract, so a directional claim is unproven and every
  recorded gap affects all active parsers regardless of its claimed
  direction. Link records of unknown direction are never concatenated with
  each other (they may come from different channels): each one is parsed
  and finalized in isolation.

  Offsets are relative to the direction's current capture segment. Every
  link event carries a `:source_span` (capture session, segment, direction,
  offsets, contributing record ids and their known time range): a frame
  completed by a later record is attributed to **all** records that fed its
  bytes, not only the completing one. The event list order is the parser's
  emission order (file fold); the span is the capture position. Trailing
  end-of-stream events are ordered by the file position of their last
  contributing record, then by segment offset.
  """
  def decode_events(%__MODULE__{records: records, session_id: capture}) do
    # Recorded pairings are resolved at capture level (S03): a context label
    # alone never makes a reply correlated.
    pairings = Pairing.resolution(records)

    {events, link_states} =
      Enum.reduce(records, {[], %{}}, fn record, {acc, link_states} ->
        cond do
          record.gap ->
            {closed, link_states} = close_segments_at_gap(link_states, record, capture)
            # Forward order: finalized segment events, then the gap marker.
            {[{:gap, record} | Enum.reverse(closed)] ++ acc, link_states}

          record.layer == :application ->
            {context, note} = decode_context(record, pairings)

            decoded =
              ScmRecord.Protocol.Application.decode(
                record.payload,
                context,
                provenance: record.source
              )

            decoded = if note, do: %{decoded | notes: decoded.notes ++ [note]}, else: decoded
            {[{:application, record, decoded} | acc], link_states}

          record.layer == :link ->
            entry =
              Map.get(link_states, record.direction) ||
                %{parser: nil, last_record: nil, segment: 0, fed: []}

            parser = entry.parser || ScmRecord.Protocol.Link.init(direction: record.direction)
            start_offset = parser.offset
            {link_events, parser} = ScmRecord.Protocol.Link.push(parser, record.payload)
            end_offset = parser.offset

            {link_events, parser, segment_bump} =
              if record.direction == :unknown do
                # Continuity between unknown-direction records cannot be
                # established: each record is its own capture segment.
                {final_events, _parser} = ScmRecord.Protocol.Link.finalize(parser)
                {link_events ++ final_events, nil, 1}
              else
                {link_events, parser, 0}
              end

            entry = %{
              entry
              | parser: parser,
                last_record: record,
                fed: entry.fed ++ [{record, start_offset, end_offset}]
            }

            tagged =
              link_events
              |> Enum.map(&{:link, record, &1})
              |> attach_spans(entry, capture)

            link_states =
              Map.put(link_states, record.direction, %{
                entry
                | segment: entry.segment + segment_bump
              })

            {Enum.reverse(tagged) ++ acc, link_states}
        end
      end)

    # End each direction's parser: a partial frame still buffered when the
    # stream ends is surfaced as an incomplete event, never repaired. The
    # event is attributed to the last record of that direction. Trailing
    # events follow the file position of that record (capture order), not
    # the alphabetical order of directions.
    record_index = Map.new(Enum.with_index(records), fn {r, i} -> {r.source_id, i} end)

    trailing =
      link_states
      |> Enum.filter(fn {_direction, %{parser: parser}} -> parser != nil end)
      |> Enum.sort_by(fn {_direction, %{last_record: r}} -> record_index[r.source_id] end)
      |> Enum.flat_map(fn {_direction, entry} ->
        {final_events, _parser} = ScmRecord.Protocol.Link.finalize(entry.parser)

        final_events
        |> Enum.map(&{:link, entry.last_record, &1})
        |> attach_spans(entry, capture)
      end)

    Enum.reverse(events) ++ trailing
  end

  @doc """
  Capture-level pairing resolution for review: a map of reply record id to
  `{:ok, request_id}` or `{:error, reason}` (see `ScmRecord.Replay.Pairing`).
  """
  def pairings(%__MODULE__{records: records}), do: Pairing.resolve(records)

  # The context handed to the decoder is decided by the pairing outcome:
  #   * resolved   — the request's declarations are inherited and the exact
  #                   request id becomes the trace-backed reference;
  #   * rejected   — no context: the reply is uncorrelated, so the reducer
  #                   withdraws the session's values rather than keep a
  #                   previous one as current;
  #   * no reference — an `example` label on *recorded* data is dropped (it
  #                   is an annotation there, never a documented manual pair);
  #                   every other context is passed on as supplied.
  defp decode_context(record, pairings) do
    case Map.fetch(pairings, record.source_id) do
      {:ok, {:ok, request_id, inherited}} ->
        context =
          record.context
          |> Map.delete("example")
          |> Map.merge(inherited)
          |> Map.put("request_ref", request_id)

        {context,
         "pairing resolved: request #{request_id} precedes the reply in the same uninterrupted session"}

      {:ok, {:error, reason}} ->
        {nil, "pairing rejected (#{inspect(reason)}): reply treated as uncorrelated"}

      :error ->
        labelled? = match?(%{"example" => example} when is_binary(example), record.context)

        if record.origin == :recorded and labelled? do
          {Map.delete(record.context, "example"),
           "example label ignored on recorded data: context is an annotation without a resolved request"}
        else
          {if(record.context == %{}, do: nil, else: record.context), nil}
        end
    end
  end

  # A gap ends the contiguous capture segment of every affected direction.
  # Buffered partial structures are finalized (never bridged with post-gap
  # bytes) and marked as discontinuous; the next link record of that
  # direction starts a fresh parser in a new segment.
  #
  # V8: for recorded evidence an unproven loss scope is global. Admission
  # already rejects directional claims on recorded gaps; this is the
  # defence-in-depth half — even if such a gap reached the decoder, no
  # parser could survive it. Synthetic/derived demonstrations keep the
  # direction-specific R1 semantics.
  defp close_segments_at_gap(link_states, gap_record, capture) do
    affected =
      case gap_record do
        %Record{direction: :unknown} -> Map.keys(link_states)
        %Record{origin: :recorded} -> Map.keys(link_states)
        %Record{direction: direction} -> [direction]
      end

    Enum.reduce(affected, {[], link_states}, fn direction, {acc, states} ->
      case Map.get(states, direction) do
        %{parser: parser, last_record: last_record} = entry when not is_nil(parser) ->
          {final_events, _parser} = ScmRecord.Protocol.Link.finalize(parser)

          tagged =
            final_events
            |> Enum.map(fn event ->
              {:link, last_record,
               %{
                 event
                 | detail:
                     event.detail ++
                       [:capture_gap_boundary, {:gap_record_id, gap_record.source_id}]
               }}
            end)
            |> attach_spans(entry, capture)

          states =
            Map.put(states, direction, %{
              parser: nil,
              last_record: nil,
              segment: entry.segment + 1,
              fed: []
            })

          {acc ++ tagged, states}

        _ ->
          {acc, states}
      end
    end)
  end

  # Attach capture-position provenance to tagged link events. Contributing
  # records are those whose fed byte ranges intersect the event's offsets;
  # the time range covers their known timestamps (nil when none is known).
  defp attach_spans(tagged, entry, capture) do
    Enum.map(tagged, fn {:link, record, event} ->
      {:link, record, %{event | source_span: source_span(event, entry, capture)}}
    end)
  end

  defp source_span(event, entry, capture) do
    contributors =
      Enum.filter(entry.fed, fn {_record, fed_start, fed_end} ->
        fed_start < event.offset_end and fed_end > event.offset_start
      end)

    times = for {record, _, _} <- contributors, is_integer(record.time_us), do: record.time_us

    %{
      capture: capture,
      segment: entry.segment,
      direction: event.direction,
      offset_start: event.offset_start,
      offset_end: event.offset_end,
      record_ids: Enum.map(contributors, fn {record, _, _} -> record.source_id end),
      time_us_start: if(times == [], do: nil, else: Enum.min(times)),
      time_us_end: if(times == [], do: nil, else: Enum.max(times))
    }
  end

  @doc """
  Maps decoded stream events to qualified `ScmRecord.State.Event`s.

  Correlated, modelled replies become value events under a stable key.
  An uncorrelated read-object reply cannot establish which object it
  describes, so it is routed with key `:all` — the reducer withdraws every
  observation dependent on the same communication session instead of keeping
  a previous one as current. Negative answers are mapped the same way:
  evidenced pairing with the modelled segment invalidates that key; an
  uncorrelated negative answer withdraws the session's displayed values.
  Link events are diagnostic only and never become state; a future routing
  of link frames into state must pass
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

  # A negative answer to the modelled current-programme request (segment
  # 181, 938914 p. 24) invalidates that key — but only when the pairing is
  # evidenced. Without verified correlation the failed request's object is
  # unknown, so the whole session's displayed observations are withdrawn.
  defp observation_target(%ScmRecord.Protocol.Application.Decoded{
         kind: :negative_answer,
         correlation: :correlated,
         values: %{family_decimal: 181}
       }) do
    {:programme_number, nil}
  end

  defp observation_target(%ScmRecord.Protocol.Application.Decoded{kind: :negative_answer}) do
    {:all, nil}
  end

  defp observation_target(_decoded), do: {nil, nil}

  defp note_text(note) when is_binary(note), do: note
  defp note_text(note) when is_tuple(note), do: inspect(note)

  defp read_file(path) do
    # Enforce the file bound before reading anything into memory.
    case File.stat(path) do
      {:ok, %{size: size}} when size > @max_stream_bytes ->
        {:error, {:oversized_stream, size, @max_stream_bytes}}

      {:ok, _stat} ->
        case File.read(path) do
          {:ok, body} -> {:ok, body}
          {:error, reason} -> {:error, {:unreadable_file, path, reason}}
        end

      {:error, reason} ->
        {:error, {:unreadable_file, path, reason}}
    end
  end

  defp decode_json(body) do
    # Erlang/OTP 28 stdlib: raises on malformed input, returns the term.
    {:ok, :json.decode(body)}
  rescue
    e -> {:error, {:invalid_json, Exception.message(e)}}
  end

  defp fetch_records(%{"schema_version" => @schema_version, "records" => raw})
       when is_list(raw) do
    if length(raw) > @max_records do
      {:error, {:too_many_records, length(raw), @max_records}}
    else
      {:ok, raw}
    end
  end

  defp fetch_records(%{"schema_version" => version}) when version != @schema_version do
    {:error, {:unsupported_schema_version, version}}
  end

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
