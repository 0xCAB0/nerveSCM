defmodule ScmRecord.Observer.Snapshot do
  @moduledoc """
  Immutable, derived view of a replay session at a cursor position.

  Built purely from the session's loaded stream and decoded events. The
  cursor counts **applied** events (`0..total`); `state` is the fold of the
  qualified state events of the applied prefix, so moving the cursor back or
  forward deterministically reconstructs exactly that historical moment.

  `link_summary` covers the **whole** stream's link events and is labelled
  as stream-wide diagnostics; it is not cursor-limited.
  """

  alias ScmRecord.Protocol.Link
  alias ScmRecord.Replay
  alias ScmRecord.State

  defstruct [
    :session_id,
    :fixture_id,
    :fixture_path,
    :label,
    :time_base,
    :records,
    :events,
    :cursor,
    :total,
    :state,
    :link_summary
  ]

  @type t :: %__MODULE__{}

  @doc "Builds the snapshot of a session map at its current cursor."
  def build(%{id: id, path: path, stream: stream, events: events, cursor: cursor}) do
    applied = Enum.take(events, cursor)

    state =
      applied
      |> Replay.to_state_events(session: stream.session_id)
      |> Enum.reduce(State.new(), &State.apply_event(&2, &1))

    link_events = for {:link, _record, event} <- events, do: event

    %__MODULE__{
      session_id: id,
      fixture_id: Path.basename(path),
      fixture_path: path,
      label: stream.label,
      time_base: stream.time_base,
      records: stream.records,
      events: events,
      cursor: cursor,
      total: length(events),
      state: state,
      link_summary: Link.summarize(link_events)
    }
  end
end
