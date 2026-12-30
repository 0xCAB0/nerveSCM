defmodule ScmRecord.Capture.Provenance do
  @moduledoc """
  The one strict policy for a **measured** line setting (review finding V3 /
  task S04). Both admission paths — a capture manifest's `measured` tier and
  the legacy field-diagnostics `electrical_measurement` section — call it, so
  the two can no longer disagree.

  An empty measured map is valid: it means nothing was measured. A non-empty
  one is admitted only when:

    * `baud` is a positive integer;
    * it carries an `evidence` map with exactly `source`, `observed_at` and
      `confidence`;
    * `source` is a non-empty list of non-blank identifiers (a single string
      is accepted as a one-element list), `observed_at` and `confidence` are
      non-blank strings;
    * no measured source identifier is also a source of the configured or
      software-reported tiers. Identifiers are compared after trimming,
      case-folding and whitespace collapsing, so a re-spelled alias of a
      shared source is still shared.

  A source that merely *looks* independent still needs a reviewer: this
  policy cannot verify that two different identifiers denote different
  instruments.

  Returns `{:ok, normalized_measured}` or `{:error, detail}`; the caller
  decides whether an error rejects the document (manifest import) or
  downgrades the measurement to unknown (legacy field documents).
  """

  @evidence_fields ["source", "observed_at", "confidence"]

  def validate_measured(measured, other_tiers \\ [])

  def validate_measured(%{} = measured, _other_tiers) when measured == %{}, do: {:ok, %{}}

  def validate_measured(%{} = measured, other_tiers) when is_list(other_tiers) do
    with {:ok, baud} <- baud(measured),
         {:ok, evidence} <- evidence(measured["evidence"]),
         :ok <- independence(evidence["source"], other_tiers) do
      {:ok, Map.put(measured, "evidence", evidence) |> Map.put("baud", baud)}
    end
  end

  def validate_measured(_other, _other_tiers), do: {:error, {:measured_must_be_a_map, nil}}

  defp baud(%{"baud" => baud}) when is_integer(baud) and baud > 0, do: {:ok, baud}
  defp baud(measured), do: {:error, {:baud, measured["baud"]}}

  defp evidence(nil), do: {:error, {:missing_evidence, nil}}

  # Evidence keys may arrive as strings (JSON) or atoms (a tier the manifest
  # already normalized); compare and return strings.
  defp evidence(%{} = evidence) do
    evidence = Map.new(evidence, fn {key, value} -> {to_string(key), value} end)

    with :ok <- unknown_fields(evidence),
         {:ok, source} <- source(evidence),
         {:ok, observed_at} <- text(evidence, "observed_at"),
         {:ok, confidence} <- text(evidence, "confidence") do
      {:ok, %{"source" => source, "observed_at" => observed_at, "confidence" => confidence}}
    end
  end

  defp evidence(other), do: {:error, {:evidence_must_be_a_map, other}}

  defp unknown_fields(evidence) do
    case Map.keys(evidence) -- @evidence_fields do
      [] -> :ok
      unknown -> {:error, {:unknown_fields, Enum.sort(unknown)}}
    end
  end

  defp source(%{"source" => source}) when is_binary(source), do: source(%{"source" => [source]})

  defp source(%{"source" => [_ | _] = list}) do
    if Enum.all?(list, &identifier?/1),
      do: {:ok, list},
      else: {:error, {:invalid_source, list}}
  end

  defp source(%{"source" => other}), do: {:error, {:invalid_source, other}}
  defp source(_evidence), do: {:error, {:invalid_source, nil}}

  defp text(evidence, key) do
    case Map.get(evidence, key) do
      value when is_binary(value) and value != "" ->
        if String.trim(value) == value,
          do: {:ok, value},
          else: {:error, {String.to_existing_atom(key), value}}

      other ->
        {:error, {String.to_existing_atom(key), other}}
    end
  end

  defp identifier?(value) when is_binary(value),
    do: String.trim(value) != "" and normalize(value) != nil

  defp identifier?(_value), do: false

  # Identifiers are compared trimmed, case-folded and whitespace-collapsed.
  defp normalize(value),
    do: value |> String.downcase() |> String.replace(~r/\s+/, " ") |> String.trim()

  defp independence(measured_sources, other_tiers) do
    measured = MapSet.new(measured_sources, &normalize/1)
    others = MapSet.new(sources_of(other_tiers), &normalize/1)
    shared = MapSet.intersection(measured, others)

    if MapSet.size(shared) == 0 do
      :ok
    else
      {:error, {:shared_source, Enum.sort(MapSet.to_list(shared))}}
    end
  end

  defp sources_of(tiers) do
    Enum.flat_map(tiers, fn
      %{"evidence" => %{"source" => source}} -> List.wrap(source)
      %{"evidence" => %{source: source}} -> List.wrap(source)
      # Legacy field sections carry their source list at the top level.
      %{"source" => source} when is_binary(source) -> [source]
      %{"source" => [_ | _] = source} -> source
      _other -> []
    end)
  end
end
