defmodule ScmRecord.Observer.Session do
  @moduledoc """
  One supervised replay session: a loaded stream, its decoded event
  timeline and a playback cursor.

  Playback is **deterministic and timer-free** by decision (see
  docs/decisions.md, D14): the cursor moves only on explicit commands
  (`:reset`, `:next`, `:back`, `:last`, `{:seek, index}`), never on wall
  clock ticks, so the same command sequence always yields the same snapshot.
  There is no transport, no device and no machine connection in this
  process; it only folds the pure engine's data.

  Commands clamp the cursor into `0..total` rather than failing: clamping
  changes only the view position, never the underlying timeline or state.
  """

  use GenServer

  alias ScmRecord.Observer.Snapshot
  alias ScmRecord.Replay

  @registry ScmRecord.Observer.Registry

  def start_link(opts) do
    id = Keyword.fetch!(opts, :id)
    path = Keyword.fetch!(opts, :path)

    GenServer.start_link(__MODULE__, [id: id, path: path],
      name: {:via, Registry, {@registry, id}}
    )
  end

  @doc "Returns the current snapshot of session `id`."
  def snapshot(id) when is_binary(id) do
    GenServer.call(via(id), :snapshot)
  end

  @doc """
  Applies a playback command to session `id` and returns the new snapshot.

  Commands: `:reset`, `:next`, `:back`, `:last`, `{:seek, index}`.
  """
  def command(id, command) when is_binary(id) do
    GenServer.call(via(id), {:command, command})
  end

  defp via(id), do: {:via, Registry, {@registry, id}}

  @impl true
  def init(opts) do
    id = Keyword.fetch!(opts, :id)
    path = Keyword.fetch!(opts, :path)

    case Replay.load_stream(path) do
      {:ok, stream} ->
        events = Replay.decode_events(stream)
        max_events = Application.get_env(:scm_record, :max_session_events, 50_000)

        if length(events) > max_events do
          {:stop, {:too_many_events, length(events), max_events}}
        else
          {:ok,
           %{
             id: id,
             path: path,
             stream: stream,
             events: events,
             cursor: 0
           }}
        end

      {:error, reason} ->
        {:stop, {:invalid_stream, reason}}
    end
  end

  @impl true
  def handle_call(:snapshot, _from, state) do
    {:reply, Snapshot.build(state), state}
  end

  def handle_call({:command, command}, _from, state) do
    total = length(state.events)
    cursor = move(state.cursor, total, command)

    case cursor do
      :error ->
        {:reply, {:error, {:unknown_command, command}}, state}

      cursor ->
        state = %{state | cursor: cursor}
        {:reply, {:ok, Snapshot.build(state)}, state}
    end
  end

  defp move(_cursor, _total, :reset), do: 0
  defp move(_cursor, total, :last), do: total
  defp move(cursor, total, :next), do: clamp(cursor + 1, total)
  defp move(cursor, total, :back), do: clamp(cursor - 1, total)
  defp move(_cursor, total, {:seek, index}) when is_integer(index), do: clamp(index, total)
  defp move(_cursor, _total, _unknown), do: :error

  defp clamp(value, _total) when value < 0, do: 0
  defp clamp(value, total) when value > total, do: total
  defp clamp(value, _total), do: value
end
