defmodule ScmRecord.Protocol.Link.Event do
  @moduledoc """
  One observation produced by the candidate link parser.

  Kinds:

    * `:poll`      — `<DLE><ENQ><link address>` polling message.
    * `:control`   — a standalone `<EOT>`, `<ACK>` or `<NAK>`.
    * `:frame`     — a structurally closed data message `<DLE><STX>…<DLE><ETX><BCC>`.
    * `:malformed` — bytes recognized as an attempt but structurally invalid
                     (bad escape, oversized, unexpected byte after `<DLE>`).
    * `:incomplete`— a partial structure still buffered when input ended.
    * `:noise`     — bytes outside any recognized structure, retained verbatim.

  Every event carries the raw bytes it covers and the half-open byte offsets
  `[offset_start, offset_end)` into the stream fed so far, so results can be
  traced back to the original recording. Nothing is ever discarded or
  silently repaired; frames are never promoted to qualified observations
  here (see `ScmRecord.Protocol.Link.frame_eligible?/1`).
  """

  defstruct [
    :kind,
    :status,
    :raw,
    :offset_start,
    :offset_end,
    :direction,
    frame: nil,
    bcc: nil,
    poll: nil,
    control: nil,
    # True when this candidate was produced after damage in the same
    # capture segment (or is itself the damage). Recovered candidates are
    # excluded from qualified observations until independently corroborated.
    recovery_tainted: false,
    # Replay-level provenance (filled by ScmRecord.Replay, nil at the parser
    # level): capture session, segment number, direction, segment-relative
    # offsets, contributing record ids and their known time range. This is
    # the capture position, distinct from the parser's emission order.
    source_span: nil,
    detail: []
  ]
end
