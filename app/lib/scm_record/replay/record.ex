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
                        outstanding pairings downstream.
    * `:source`       — provenance as a document ID and page locator, e.g.
                        `"938914.pdf p. 18"`. Never a path to owner files.
  """

  @enforce_keys [:source_id, :origin, :layer, :direction, :payload]
  defstruct [
    :source_id,
    :origin,
    :layer,
    :direction,
    :payload,
    :source,
    time_us: nil,
    context: %{},
    gap: false
  ]

  @origins [:derived, :synthetic, :recorded]
  @layers [:application, :link]
  @directions [:pc_to_cnc, :cnc_to_pc, :unknown]

  # Generous bound for replay records: link frames carry at most ~128 data
  # bytes plus framing, and application fragments are small. Anything larger
  # in a replay stream is rejected rather than buffered.
  @max_payload_bytes 512

  def max_payload_bytes, do: @max_payload_bytes

  @doc """
  Builds a record from a map with string or atom keys (the shape used by the
  JSON fixtures). Returns `{:ok, record}` or `{:error, reason}`.

  Malformed hex, oversized payloads, unknown enum values and negative
  timestamps are rejected. The original payload bytes are never repaired.
  """
  def new(fields) when is_map(fields) do
    gap = Map.get(fields, "gap", Map.get(fields, :gap, false)) in [true, "true"]

    with {:ok, source_id} <- fetch_string(fields, "source_id"),
         {:ok, origin} <- fetch_enum(fields, "origin", @origins),
         {:ok, layer} <- fetch_enum(fields, "layer", @layers),
         {:ok, direction} <- fetch_enum(fields, "direction", @directions),
         {:ok, payload} <- fetch_payload(fields, gap),
         :ok <- check_size(payload),
         {:ok, time_us} <- fetch_time_us(fields),
         {:ok, context} <- fetch_context(fields) do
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
         source: Map.get(fields, "source", Map.get(fields, :source))
       }}
    end
  end

  @doc """
  Parses a hex string such as `"66 00 53 00"` into bytes.

  Whitespace between groups is optional. Every character must be a hex digit
  and the total digit count must be even; anything else is malformed and
  rejected rather than zero-padded.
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

      true ->
        {:ok, hex_bytes(compact)}
    end
  end

  def hex_to_bytes(_), do: {:error, :hex_must_be_a_string}

  defp hex_bytes(compact) do
    compact
    |> String.downcase()
    |> String.to_integer(16)
    |> :binary.encode_unsigned()
    |> pad_to(String.length(compact) |> div(2))
  end

  defp pad_to(bytes, n) when byte_size(bytes) == n, do: bytes

  defp pad_to(bytes, n) when byte_size(bytes) < n,
    do: :binary.copy(<<0>>, n - byte_size(bytes)) <> bytes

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
    case Map.get(fields, "payload", Map.get(fields, :payload)) do
      p when is_binary(p) ->
        {:ok, p}

      nil ->
        case Map.get(fields, "hex", Map.get(fields, :hex)) do
          hex when is_binary(hex) -> hex_to_bytes(hex)
          # A pure gap marker carries no bytes at all.
          nil when gap? -> {:ok, <<>>}
          _ -> {:error, :missing_payload_or_hex}
        end

      _ ->
        {:error, :payload_must_be_binary}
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
