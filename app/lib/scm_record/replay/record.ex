defmodule ScmRecord.Replay.Record do
  @moduledoc """
  One immutable source record of a replay stream.

  A record is a unit of *recorded or simulated input* for the offline
  observer. It is never a transport: nothing in this module (or the replay
  layer above it) opens a device, socket or port, or forwards bytes anywhere.

  Fields:

    * `:source_id`    — stable identifier of the record within its stream.
    * `:origin`       — `:derived` (reconstructed from a manual example),
                        `:synthetic` (constructed for tests) or `:recorded`
                        (a real capture; none exists in this project yet).
    * `:layer`        — `:application` (a protocol fragment) or `:link`
                        (raw wire bytes for the link parser).
    * `:direction`    — `:pc_to_cnc`, `:cnc_to_pc` or `:unknown`.
    * `:time_us`      — monotonic microseconds when known, otherwise `nil`.
                        A stream must not mix timed and untimed records.
    * `:payload`      — the original bytes, preserved unmodified.
    * `:context`      — optional decoding context map (e.g. the documented
                        object family and word order of a manual example).
                        Kept separate from the payload so interpretation is
                        always explicit, never guessed.
    * `:gap`          — marks a recording gap/disconnection marker; the record
                        carries no fresh sample and must invalidate
                        outstanding pairings downstream. A gap marker must
                        not carry payload bytes.
    * `:source`       — provenance as a document ID and page locator, e.g.
                        `"938914.pdf p. 18"`. Never a path to owner files.
                        Required for `:recorded` records.
    * `:direction_basis` — for recorded data: `:measured` (the acquisition
                        tool observed the direction) or `:inferred` (an
                        operator/analyst attribution). Required when a
                        recorded record states a known direction; unknown
                        direction stays unknown and needs no basis.
    * `:time_basis`   — for recorded data: `:measured` (acquisition timestamp)
                        or `:inferred`. Required when a recorded record
                        states a timestamp; unknown time stays `nil`.
  """

  @enforce_keys [:source_id, :origin, :layer, :direction, :payload]
  defstruct [
    :source_id,
    :origin,
    :layer,
    :direction,
    :payload,
    :source,
    :direction_basis,
    :time_basis,
    time_us: nil,
    context: %{},
    gap: false
  ]

  @origins [:derived, :synthetic, :recorded]
  @layers [:application, :link]
  @directions [:pc_to_cnc, :cnc_to_pc, :unknown]
  @bases [:measured, :inferred]

  # Generous bound for replay records: link frames carry at most ~128 data
  # bytes plus framing, and application fragments are small. Anything larger
  # in a replay stream is rejected rather than buffered.
  @max_payload_bytes 512

  def max_payload_bytes, do: @max_payload_bytes

  @doc """
  Builds a record from a map with string or atom keys (the shape used by the
  JSON fixtures). Returns `{:ok, record}` or `{:error, reason}`.

  Non-map input, malformed hex, oversized payloads, unknown enum values,
  negative timestamps, non-boolean gap flags, gap markers carrying payload
  and invalid provenance are rejected with actionable reasons — never a
  crash, never a repair. Recorded records additionally require provenance
  and explicit direction/time bases (see the module doc).
  """
  def new(fields) when is_map(fields) do
    with {:ok, gap} <- fetch_gap(fields),
         {:ok, source_id} <- fetch_string(fields, "source_id"),
         {:ok, origin} <- fetch_enum(fields, "origin", @origins),
         {:ok, layer} <- fetch_enum(fields, "layer", @layers),
         {:ok, direction} <- fetch_enum(fields, "direction", @directions),
         {:ok, payload} <- fetch_payload(fields, gap),
         :ok <- check_size(payload),
         {:ok, time_us} <- fetch_time_us(fields),
         {:ok, context} <- fetch_context(fields),
         {:ok, source} <- fetch_source(fields, origin),
         {:ok, direction_basis} <- fetch_basis(fields, "direction_basis"),
         {:ok, time_basis} <- fetch_basis(fields, "time_basis"),
         :ok <- check_recorded_bases(origin, direction, time_us, direction_basis, time_basis) do
      {:ok,
       %__MODULE__{
         source_id: source_id,
         origin: origin,
         layer: layer,
         direction: direction,
         payload: payload,
         time_us: time_us,
         context: context,
         gap: gap,
         source: source,
         direction_basis: direction_basis,
         time_basis: time_basis
       }}
    end
  end

  def new(_fields), do: {:error, :record_must_be_a_map}

  defp fetch_gap(fields) do
    case Map.get(fields, "gap", Map.get(fields, :gap, false)) do
      g when is_boolean(g) -> {:ok, g}
      g -> {:error, {:invalid_gap, g}}
    end
  end

  defp fetch_source(fields, origin) do
    case Map.get(fields, "source", Map.get(fields, :source)) do
      nil when origin == :recorded ->
        {:error, :recorded_record_requires_source}

      nil ->
        {:ok, nil}

      s when is_binary(s) and s != "" ->
        {:ok, s}

      s when is_binary(s) and origin == :recorded ->
        {:error, :recorded_record_requires_source}

      s ->
        {:error, {:invalid_source, s}}
    end
  end

  defp fetch_basis(fields, key) do
    case Map.get(fields, key, Map.get(fields, String.to_atom(key))) do
      nil -> {:ok, nil}
      v when is_binary(v) -> fetch_enum(fields, key, @bases)
      v when is_atom(v) -> fetch_enum(fields, key, @bases)
      v -> {:error, {:unknown_value, key, v}}
    end
  end

  # Recorded data must distinguish measured from inferred direction/time.
  # Unknown direction/time stays unknown and needs no basis.
  defp check_recorded_bases(:recorded, direction, time_us, direction_basis, time_basis) do
    cond do
      direction != :unknown and is_nil(direction_basis) ->
        {:error, {:missing_direction_basis, direction}}

      not is_nil(time_us) and is_nil(time_basis) ->
        {:error, :missing_time_basis}

      true ->
        :ok
    end
  end

  defp check_recorded_bases(_origin, _direction, _time_us, _direction_basis, _time_basis), do: :ok

  @doc """
  Parses a hex string such as `"66 00 53 00"` into bytes.

  Whitespace between groups is optional. Every character must be a hex digit
  and the total digit count must be even; anything else is malformed and
  rejected rather than zero-padded. The payload bound is enforced on the
  digit count **before** any conversion, and conversion proceeds byte pair
  by byte pair — never through one potentially huge integer.
  """
  def hex_to_bytes(hex) when is_binary(hex) do
    compact =
      hex
      |> String.trim()
      |> String.replace(~r/\s+/, "")

    cond do
      compact == "" ->
        {:error, :empty_hex}

      Regex.match?(~r/^[0-9a-fA-F]+$/, compact) == false ->
        {:error, {:malformed_hex, compact}}

      rem(String.length(compact), 2) != 0 ->
        {:error, {:odd_hex_digit_count, String.length(compact)}}

      div(String.length(compact), 2) > @max_payload_bytes ->
        {:error, {:oversized_payload, div(String.length(compact), 2), @max_payload_bytes}}

      true ->
        {:ok, hex_bytes(compact)}
    end
  end

  def hex_to_bytes(_), do: {:error, :hex_must_be_a_string}

  # Byte-pair-at-a-time conversion: bounded work per byte, no large
  # intermediate integer, and leading zero bytes are preserved exactly.
  defp hex_bytes(compact) do
    compact = String.downcase(compact)

    for <<pair::binary-size(2) <- compact>>, into: <<>> do
      <<String.to_integer(pair, 16)>>
    end
  end

  defp check_size(payload) do
    if byte_size(payload) > @max_payload_bytes do
      {:error, {:oversized_payload, byte_size(payload), @max_payload_bytes}}
    else
      :ok
    end
  end

  defp fetch_string(fields, key) do
    case Map.get(fields, key, Map.get(fields, String.to_atom(key))) do
      s when is_binary(s) and s != "" -> {:ok, s}
      _ -> {:error, {:missing_or_invalid, key}}
    end
  end

  defp fetch_enum(fields, key, allowed) do
    case Map.get(fields, key, Map.get(fields, String.to_atom(key))) do
      v when is_atom(v) ->
        if v in allowed do
          {:ok, v}
        else
          {:error, {:unknown_value, key, v}}
        end

      v when is_binary(v) ->
        # Only atoms that already exist in the codebase are accepted; unknown
        # strings are rejected rather than creating atoms from input.
        case safe_existing_atom(v) do
          {:ok, atom} ->
            if atom in allowed do
              {:ok, atom}
            else
              {:error, {:unknown_value, key, v}}
            end

          :error ->
            {:error, {:unknown_value, key, v}}
        end

      v ->
        {:error, {:unknown_value, key, v}}
    end
  end

  defp safe_existing_atom(string) do
    {:ok, String.to_existing_atom(string)}
  rescue
    ArgumentError -> :error
  end

  defp fetch_payload(fields, gap?) do
    payload = Map.get(fields, "payload", Map.get(fields, :payload))
    hex = Map.get(fields, "hex", Map.get(fields, :hex))

    cond do
      # A gap marker carries no fresh sample: payload on a gap record is a
      # contract violation, not something the replay loop may silently ignore.
      gap? and (not is_nil(payload) or not is_nil(hex)) ->
        {:error, :gap_marker_carries_payload}

      is_binary(payload) ->
        {:ok, payload}

      not is_nil(payload) ->
        {:error, :payload_must_be_binary}

      is_binary(hex) ->
        hex_to_bytes(hex)

      # A pure gap marker carries no bytes at all.
      gap? ->
        {:ok, <<>>}

      true ->
        {:error, :missing_payload_or_hex}
    end
  end

  defp fetch_time_us(fields) do
    case Map.get(fields, "time_us", Map.get(fields, :time_us)) do
      t when t in [nil, :null] -> {:ok, nil}
      t when is_integer(t) and t >= 0 -> {:ok, t}
      t -> {:error, {:invalid_time_us, t}}
    end
  end

  defp fetch_context(fields) do
    case Map.get(fields, "context", Map.get(fields, :context, %{})) do
      ctx when ctx in [nil, :null] ->
        {:ok, %{}}

      ctx when is_map(ctx) ->
        normalized =
          ctx
          |> atomize_word_order()
          |> atomize_end_of_input()

        {:ok, normalized}

      _ ->
        {:error, :context_must_be_a_map}
    end
  end

  defp atomize_word_order(ctx) do
    case Map.get(ctx, "word_order") do
      order when order in ["little", "big"] ->
        case safe_existing_atom(order) do
          {:ok, atom} -> Map.put(ctx, "word_order", atom)
          :error -> ctx
        end

      _ ->
        ctx
    end
  end

  defp atomize_end_of_input(ctx) do
    case Map.get(ctx, "end_of_input") do
      v when v in [true, false] -> Map.put(ctx, "end_of_input", v)
      _ -> ctx
    end
  end
end
