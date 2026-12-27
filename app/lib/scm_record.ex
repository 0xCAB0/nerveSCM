defmodule ScmRecord do
  @moduledoc """
  Offline replay and decoding library for the SCM Record 132 TV project.

  Scope of this library (and everything below it):

    * it explains **synthetic or previously recorded data only**;
    * it is pure Elixir: no serial port, UART, socket, discovery, transmit
      path, PLC or NC write, or device configuration exists anywhere in it;
    * every decoded value carries its provenance (document ID and page
      locator), its explicit assumptions (e.g. word order) and a quality
      label; unknown, incomplete, ambiguous and stale results stay visible
      instead of being guessed away.

  The NUM UNI-TELWAY / UNI-TE structures implemented in
  `ScmRecord.Protocol.Link` and `ScmRecord.Protocol.Application` are
  **candidates** transcribed from the printed manuals (NUM 938880/2 and
  en-938914/0). No timestamped PC–CNC capture from this machine exists, so
  nothing here validates the installation's actual framing, addressing,
  byte order, BCC rule or field semantics. See docs/decisions.md and
  docs/verification.md in the repository root for the recorded evidence
  and open questions.
  """

  alias ScmRecord.{Replay, State}

  @doc """
  The offline pipeline. Over one replay file:

      {:ok, stream} = ScmRecord.load_stream(path)
      events        = ScmRecord.decode_events(stream)   # tagged, provenance kept
      state         = ScmRecord.observe(events, session: stream.session_id)

  or directly `ScmRecord.observe(path) -> {:ok, events, state}`.

  `observe/2` also accepts a list of decoded stream events (tuples from
  `decode_events/1`) or already-qualified `ScmRecord.State.Event`s and folds
  them into a fresh `ScmRecord.State`. All variants read local files and
  compute; nothing touches a device, a port or the network.

  `opts` accepts `:session` — the communication session identity (normally
  the loaded stream's `:session_id`). It is attached to every state event
  derived from decoded tuples so invalidation stays session-scoped, exactly
  as in the path-based variant and the Observer. Pass it whenever the
  stream has an identity; `nil` is only honest for anonymous synthetic
  streams.
  """
  def observe(stream_events, opts \\ [])

  def observe(path, _opts) when is_binary(path) do
    with {:ok, stream} <- Replay.load_stream(path) do
      decoded = Replay.decode_events(stream)

      state =
        observe(Replay.to_state_events(decoded, session: stream.session_id))

      {:ok, decoded, state}
    end
  end

  def observe(stream_events, opts) when is_list(stream_events) do
    session = Keyword.get(opts, :session)

    Enum.reduce(stream_events, State.new(), fn
      %State.Event{} = event, state ->
        State.apply_event(state, event)

      other, state when is_tuple(other) ->
        # Full output of decode_events/1: {tag, record, decoded}.
        [other]
        |> Replay.to_state_events(session: session)
        |> Enum.reduce(state, &State.apply_event(&2, &1))
    end)
  end

  @doc "Loads a validated replay stream (see `ScmRecord.Replay.load_stream/1`)."
  defdelegate load_stream(path), to: Replay

  @doc "Decodes a loaded stream into provenance-tagged events."
  defdelegate decode_events(stream), to: Replay
end
