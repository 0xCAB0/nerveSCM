defmodule ScmRecord.Capture.Qualification do
  @moduledoc """
  From structural admission to qualified replay (review finding V9 of the
  follow-up review of `1d5a01c`).

  `ScmRecord.Capture.import/1` proves that an export corresponds to its raw
  recording and reports which records intersect bytes declared uncertain
  after a loss (`evidence.excluded_record_ids`). That admission is
  **structural**: it accounts for the excluded records but does not make
  them safe to interpret. This module is the separate qualification path —
  the only bridge an admitted recording may cross into replay.

  `qualify/1` consumes the admission result and returns a qualified stream
  in which every excluded record is replaced, in place, by a gap marker of
  **unknown direction**:

    * the excluded record can never be decoded as a message, so it can
      never become a current observation;
    * the gap breaks every active parser (unproven scope is global), so no
      frame can be built from an uncertain record's bytes plus a clean
      record's bytes, and continuity across the exclusion is unknown;
    * a gap can be neither endpoint of a recorded pair
      (`ScmRecord.Replay.Pairing`), so an excluded record never serves as
      qualified pairing evidence;
    * the replacement keeps the record's id, time and provenance and marks
      its context explicitly (`"excluded" => true`), so the exclusion is
      visible in every downstream diagnostic.

  The diagnostic view is preserved: the import result keeps the full
  record list for review, and this function is pure — it never mutates the
  admission result, the export or the raw source.

  Qualification is not field validation: even a resolved pair on the
  qualified stream is a structural candidate until the format-specific
  export, channel assignment, time basis and transaction rule are
  independently supported (S07–S09). Nothing here selects a protocol
  hypothesis.
  """

  alias ScmRecord.Replay
  alias ScmRecord.Replay.Record

  @doc """
  Qualifies an admission result from `ScmRecord.Capture.import/1`.

  Returns `{:ok, %{stream: qualified_stream, excluded_record_ids: ids,
  uncertain_bytes: n}}`. With no exclusions the qualified stream is the
  admitted stream, unchanged.
  """
  def qualify(%{stream: %Replay{} = stream, evidence: %{excluded_record_ids: ids} = evidence})
      when is_list(ids) do
    excluded = MapSet.new(ids)

    records =
      Enum.map(stream.records, fn record ->
        if MapSet.member?(excluded, record.source_id), do: exclude(record), else: record
      end)

    {:ok,
     %{
       stream: %Replay{stream | records: records},
       excluded_record_ids: ids,
       uncertain_bytes: Map.get(evidence, :uncertain_bytes, 0)
     }}
  end

  # The excluded record becomes a global gap marker: no payload, unknown
  # direction (its scope is unproven), explicit exclusion context. Id, time,
  # time basis, layer, origin and provenance are preserved for diagnostics.
  defp exclude(%Record{} = record) do
    %Record{
      record
      | gap: true,
        payload: <<>>,
        direction: :unknown,
        direction_basis: nil,
        context: %{"excluded" => true, "reason" => "uncertain_bytes_after_loss"}
    }
  end
end
