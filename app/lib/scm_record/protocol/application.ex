defmodule ScmRecord.Protocol.Application.Decoded do
  @moduledoc """
  Result of interpreting one complete application fragment.

  Quality values and what they mean for display:

    * `:decoded`        — structurally valid and decoded with explicit context.
    * `:illustrative`   — decoded, and the context is a *documented manual
                          example* rather than machine data; safe to show only
                          labelled as illustrative.
    * `:unknown_context` — the bytes are a valid reply but nothing identifies
                          the object they describe; no value may be displayed.
    * `:incomplete`     — the fragment is truncated; no value is invented.
    * `:negative`       — a negative answer (0xFD, 938914 p. 17).
    * `:unsupported`    — a recognized-but-unmodelled reply; bytes kept raw.

  `:correlation` is `:correlated` only when the pairing is evidenced: either
  a documented manual example (the book prints the request and reply
  together) or a trace-backed `request_ref` to the request record. A
  supplied context map without such evidence is `:provisional` — an
  annotation, never a verified wire association. `:uncorrelated` means no
  context at all; `:unsolicited` marks data that may arrive without a prior
  application question (938914 pp. 13, 27 — kept separate from pairing).

  `:assumptions` records every explicit assumption (e.g. word order).
  `:raw` always keeps the original bytes, including anything unmodelled.
  """

  defstruct [
    :kind,
    :quality,
    :correlation,
    :reply_code,
    :values,
    :raw,
    :byte_order,
    assumptions: [],
    notes: [],
    provenance: nil
  ]
end

defmodule ScmRecord.Protocol.Application do
  @moduledoc """
  Context-aware decoding of complete application fragments.

  Scope: the application-layer services printed in NUM en-938914/0 (Use of
  the UNI-TE Protocol). That book states on p. 9 that only NUM 1060-specific
  requests are detailed, so every structure below is a *candidate* for this
  NUM Power 1040W installation, not a validated one.

  Rules enforced here (FIRST-SPRINT.md §4):

    * a reply is only interpreted with adequate, explicit context; a generic
      reply never establishes which object it describes (938914 pp. 11,
      17–18: a reply alone often lacks the object identity);
    * word order is never guessed: 938914 p. 11 documents low-byte-first
      words, but the installed parameters could differ, so the order is an
      explicit, recorded assumption;
    * truncated words stay incomplete — no invented zero byte;
    * unknown or unmodelled fields are preserved raw, never zero-filled;
    * the unit-status 32-byte data section is deliberately left opaque:
      938914 p. 29 declares 32 bytes whose listed components appear to sum
      to 29, and no evidence resolves that contradiction, so no guessed
      offsets are parsed out of it;
    * read-object replies for families other than the modelled current
      programme number (segment 181, 938914 p. 24) are surfaced as
      unsupported with raw bytes retained.
  """

  alias ScmRecord.Protocol.Application.Decoded

  @read_object_positive 0x66
  @negative 0xFD
  @unit_status 0x61

  # Segment 181: "current programme number", one word in this edition
  # (938914 §4.1.3 p. 24). The programme-83 report example is p. 18.
  @segment_current_programme 181

  @status_bits %{
    0 => :system_inoperative,
    1 => :recoverable_error,
    2 => :unrecoverable_error,
    3 => :check_auxiliary_power_source,
    4 => :system_reset,
    5 => :critical_operation_being_executed,
    6 => :halt,
    7 => :local_mode
  }

  # 938914 p. 29: data 32 bytes + specific 16 bytes.
  @unit_status_data_bytes 32
  @unit_status_specific_bytes 16

  @doc """
  Decodes one application fragment.

  `context` is `nil` or a map (typically from a replay record) with:

    * `"family_decimal"` — the documented segment number the reply describes;
    * `"word_order"`     — `"little"` or `"big"`, an explicit assumption;
    * `"end_of_input"`  — whether more bytes can still arrive;
    * `"example"`       — present when the context is a documented manual
                           example rather than machine data (the manual
                           prints the request/reply pair together);
    * `"request_ref"`   — trace-backed reference to the request record this
                           reply answers (record id + source locator).

  Only `"example"` or `"request_ref"` evidence establishes `:correlated`;
  any other context map yields `:provisional` correlation (R6): a supplied
  annotation is never equated with a verified wire request/reply pairing.

  `opts` accepts `:provenance` (a document ID and page locator).
  """
  def decode(data, context \\ nil, opts \\ [])

  def decode(data, context, opts) when is_binary(data) and (is_map(context) or is_nil(context)) do
    provenance = Keyword.get(opts, :provenance)
    end_of_input? = context_end_of_input?(context)

    case data do
      <<@read_object_positive, specific, rest::binary>> ->
        decode_read_object(specific, rest, context, provenance)

      <<@negative, rest::binary>> ->
        provisional_note(%Decoded{
          kind: :negative_answer,
          quality: :negative,
          correlation: correlation(context),
          reply_code: @negative,
          values: negative_values(context),
          raw: rest,
          provenance: provenance,
          notes: ["negative answer code 0xFD (938914 §4.1.1 p. 17)"]
        })

      <<@unit_status, status, mask, rest::binary>> ->
        decode_unit_status(status, mask, rest, context, provenance, end_of_input?)

      # A one-byte prefix of a known reply code (or a unit-status reply
      # missing its mask byte) is truncated, not unsupported: more bytes
      # may still arrive, and nothing is invented.
      <<code>> when code in [@read_object_positive, @unit_status] ->
        truncated_reply(code, <<>>, provenance)

      <<@unit_status, _status>> ->
        truncated_reply(@unit_status, <<>>, provenance)

      <<other, rest::binary>> ->
        %Decoded{
          kind: {:unknown_reply_code, other},
          quality: :unsupported,
          correlation: :uncorrelated,
          reply_code: other,
          values: %{},
          raw: rest,
          provenance: provenance,
          notes: ["reply code not modelled in this sprint; bytes preserved raw"]
        }

      <<>> ->
        %Decoded{
          kind: :empty,
          quality: :incomplete,
          correlation: :uncorrelated,
          reply_code: nil,
          values: %{},
          raw: <<>>,
          provenance: provenance,
          notes: ["no bytes to interpret"]
        }
    end
  end

  defp context_end_of_input?(%{"end_of_input" => v}) when is_boolean(v), do: v
  defp context_end_of_input?(_), do: false

  # R6 correlation gate: a supplied context map is not by itself evidence
  # of a wire request/reply association. Only a documented manual example
  # (the book prints the pair together) or a trace-backed request reference
  # establishes :correlated; anything else stays :provisional.
  defp correlation(nil), do: :uncorrelated

  defp correlation(context) do
    if pairing_evidence?(context), do: :correlated, else: :provisional
  end

  defp pairing_evidence?(%{"example" => example}) when is_binary(example), do: true
  defp pairing_evidence?(%{example: example}) when is_binary(example), do: true
  defp pairing_evidence?(%{"request_ref" => ref}) when is_binary(ref) and ref != "", do: true
  defp pairing_evidence?(%{request_ref: ref}) when is_binary(ref) and ref != "", do: true
  defp pairing_evidence?(_), do: false

  defp provisional_note(%Decoded{correlation: :provisional} = decoded) do
    %{
      decoded
      | notes:
          decoded.notes ++
            [
              "provisional correlation: context supplied without trace-backed " <>
                "request/reply pairing evidence (no documented example or request_ref)"
            ]
    }
  end

  defp provisional_note(%Decoded{} = decoded), do: decoded

  defp negative_values(context) do
    case family_of(context) do
      nil -> %{negative: true}
      family -> %{negative: true, family_decimal: family}
    end
  end

  defp truncated_reply(code, raw, provenance) do
    %Decoded{
      kind: {:truncated_reply, code},
      quality: :incomplete,
      correlation: :uncorrelated,
      reply_code: code,
      values: %{},
      raw: raw,
      provenance: provenance,
      notes: [
        "fragment is a prefix of known reply code 0x#{Integer.to_string(code, 16)}; " <>
          "more bytes may arrive, nothing is invented"
      ]
    }
  end

  defp decode_read_object(_specific, data, nil, provenance) do
    %Decoded{
      kind: :read_object_positive,
      quality: :unknown_context,
      correlation: :uncorrelated,
      reply_code: @read_object_positive,
      values: %{},
      raw: data,
      provenance: provenance,
      notes: [
        "positive read-object reply carries no object identity: without the " <>
          "documented request context the object it describes is unknown " <>
          "(938914 pp. 11, 17–18)"
      ]
    }
  end

  defp decode_read_object(specific, data, context, provenance) do
    family = family_of(context)

    cond do
      family == @segment_current_programme ->
        decode_current_programme(specific, data, context, provenance)

      family == nil ->
        provisional_note(%Decoded{
          kind: :read_object_positive,
          quality: :unknown_context,
          correlation: correlation(context),
          reply_code: @read_object_positive,
          values: %{},
          raw: data,
          provenance: provenance,
          notes: ["context does not state a documented segment (family) number"]
        })

      true ->
        provisional_note(%Decoded{
          kind: :read_object_positive,
          quality: :unsupported,
          correlation: correlation(context),
          reply_code: @read_object_positive,
          values: %{},
          raw: data,
          provenance: provenance,
          notes: [
            "segment #{family} not modelled in this sprint; only segment " <>
              Integer.to_string(@segment_current_programme) <>
              " (current programme number, 938914 p. 24) is interpreted; bytes preserved raw"
          ]
        })
    end
  end

  defp decode_current_programme(specific, data, context, provenance) do
    word_order = word_order_of(context)

    base = %Decoded{
      kind: {:read_object_positive, :current_programme_number},
      quality: :decoded,
      correlation: correlation(context),
      reply_code: @read_object_positive,
      values: %{specific_byte: specific},
      raw: data,
      provenance: provenance
    }

    decoded =
      cond do
        is_nil(word_order) ->
          %{
            base
            | quality: :unknown_context,
              values: %{},
              notes: [
                "context states no word order; refusing to guess (938914 p. 11 " <>
                  "documents low-byte-first words, but installed notation is unverified)"
              ]
          }

        byte_size(data) < 2 ->
          %{
            base
            | quality: :incomplete,
              values: %{},
              notes: [
                {:truncated_word, byte_size(data)},
                "one word (2 bytes) expected; the missing byte is not invented"
              ]
          }

        true ->
          <<lo, hi, trailing::binary>> = data
          programme = word_value(word_order, lo, hi)

          # Unexpected trailing bytes mean the fragment does not match the
          # modelled single-word structure: the candidate value stays
          # visible as a diagnostic but is never displayable (R6).
          {quality, notes} =
            if trailing == <<>> do
              {example_quality(context), []}
            else
              {:unsupported,
               [
                 {:unexpected_trailing_bytes, byte_size(trailing)},
                 "trailing bytes beyond the modelled single word: value kept as " <>
                   "diagnostic only, not displayed"
               ]}
            end

          %{
            base
            | quality: quality,
              byte_order: word_order,
              assumptions: [
                "word order #{inspect(word_order)} assumed from the explicit context"
              ],
              values: Map.put(base.values, :programme_number, programme),
              notes: notes
          }
      end

    provisional_note(decoded)
  end

  defp word_value(:little, lo, hi), do: lo + hi * 256
  defp word_value(:big, lo, hi), do: lo * 256 + hi

  defp decode_unit_status(status, mask, rest, context, provenance, end_of_input?) do
    expected = @unit_status_data_bytes + @unit_status_specific_bytes

    base = %Decoded{
      kind: :unit_status,
      quality: :decoded,
      correlation: unsolicited_aware_correlation(context),
      reply_code: @unit_status,
      raw: rest,
      provenance: provenance
    }

    if byte_size(rest) < expected do
      %{
        base
        | quality: :incomplete,
          values: %{},
          notes: [
            {:expected_data_bytes, expected},
            {:received, byte_size(rest)},
            "truncated unit-status reply; no bytes are invented" <>
              if(end_of_input?, do: " (end of input)", else: " (more input may arrive)")
          ]
      }
    else
      <<data_section::binary-size(@unit_status_data_bytes),
        specific::binary-size(@unit_status_specific_bytes), _trailing::binary>> = rest

      %{
        base
        | quality: example_quality(context),
          values: %{
            status: interpret_status_bits(status, mask),
            status_mask: mask,
            # Deliberately opaque: 938914 p. 29 declares 32 bytes whose
            # listed components appear to sum to 29. No offsets are guessed.
            data_section_raw: data_section,
            specific_raw: specific
          },
          notes: [
            "only mask-valid status bits are interpreted (938914 §4.4 p. 29)",
            "the 32-byte data section stays opaque: declared 32 bytes vs " <>
              "listed components summing to 29 is an unresolved contradiction"
          ]
      }
    end
  end

  defp interpret_status_bits(status, mask) do
    for {bit, name} <- @status_bits, into: %{} do
      bit_value = Bitwise.bsl(1, bit)
      set? = Bitwise.band(status, bit_value) != 0
      significant? = Bitwise.band(mask, bit_value) != 0

      {name,
       cond do
         not significant? -> :not_significant
         set? -> true
         true -> false
       end}
    end
  end

  defp unsolicited_aware_correlation(nil),
    do: :unsolicited

  defp unsolicited_aware_correlation(context),
    do: correlation(context)

  defp family_of(%{"family_decimal" => f}) when is_integer(f), do: f
  defp family_of(%{family_decimal: f}) when is_integer(f), do: f
  defp family_of(_), do: nil

  defp word_order_of(%{"word_order" => order}) when order in [:little, :big], do: order

  defp word_order_of(%{"word_order" => order}) when order in ["little", "big"],
    do: String.to_existing_atom(order)

  defp word_order_of(%{word_order: order}) when order in [:little, :big], do: order
  defp word_order_of(_), do: nil

  defp example_quality(%{"example" => example}) when is_binary(example), do: :illustrative
  defp example_quality(%{example: example}) when is_binary(example), do: :illustrative
  defp example_quality(_), do: :decoded
end
