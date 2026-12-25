defmodule ScmRecord.State.Observation do
  @moduledoc """
  One observed value in the offline viewer's state.

  Quality: `:decoded`, `:illustrative`, `:unknown` (never established or
  withdrawn), `:incomplete` (a truncated fragment is pending, nothing
  displayed) or `:stale` (a recording gap invalidated it; the value and its
  last reliable timestamp remain visible as history, never as fresh data).

  `:session` records which communication session's traffic set this value.
  Invalidation is scoped by it (see `ScmRecord.State`): an observation from
  one session is never withdrawn or staled by an event belonging to another.
  """

  defstruct [:key, :value, :quality, :time_us, :source, :byte_order, :session, notes: []]
end

defmodule ScmRecord.State.Event do
  @moduledoc """
  One qualified event reaching the reducer: a decoded value or a gap marker.

  `:session` identifies the communication session the event belongs to
  (typically the replay stream it was decoded from). When an event's scope
  is unknown — for example a generic reply that cannot identify its object —
  invalidation is limited to observations **dependent on the same session**,
  never to unrelated sessions.
  """

  @enforce_keys [:kind]
  defstruct [
    :kind,
    :key,
    :value,
    :quality,
    :correlation,
    :time_us,
    :source,
    :byte_order,
    :session,
    assumptions: [],
    notes: []
  ]
end

defmodule ScmRecord.State do
  @moduledoc """
  Pure reducer of qualified observations for the offline viewer.

  Only validated events update a value: a decoded (or explicitly illustrative)
  event that is correlated with a documented request context. Everything else
  is recorded without ever being promoted to display:

    * an uncorrelated reply is **provenance-aware and scoped**: when the
      object it describes is unknown, every observation *dependent on the
      same communication session* is withdrawn to `:unknown` — an earlier
      value never remains displayed as current, and observations from other
      sessions are untouched;
    * an incomplete fragment changes nothing;
    * a negative answer makes the key unknown with an explanatory note,
      scoped to the same session;
    * a gap marker marks the affected session's displayed observations
      `:stale`, keeping the value and its last reliable timestamp as
      history.

  **Last-known values are preserved separately from current values**: every
  displayed value is also stored in a last-known record, and a withdrawal or
  gap never erases it — `fetch_last_known/2` exposes it for review while
  `fetch/2` never shows it as current.

  Missing facts stay unknown; nothing is ever zero-filled. The reducer keeps
  an append-only history so a reviewer can trace every transition.
  """

  alias ScmRecord.State.Event
  alias ScmRecord.State.Observation

  defstruct observations: %{}, last_known: %{}, last_reliable_time_us: nil, history: [], gaps: 0

  @displayable [:decoded, :illustrative]

  def new, do: %__MODULE__{}

  @doc "Folds one qualified event into the state."
  def apply_event(%__MODULE__{} = state, %Event{} = event) do
    state
    |> transition(event)
    |> record_history(event)
  end

  @doc """
  Fetches the current observation for `key`. A never-observed key is
  `:unknown` with no value — never zero, never nil-as-data.
  """
  def fetch(%__MODULE__{observations: observations}, key) do
    Map.get(observations, key, %Observation{
      key: key,
      value: nil,
      quality: :unknown,
      notes: ["never observed in this replay"]
    })
  end

  @doc """
  Fetches the preserved **last-known** observation for `key` — the last value
  that was actually displayed, kept separately from current values. It is
  review material only: `fetch/2` never reports it as current. A key that was
  never displayed yields `:unknown`.
  """
  def fetch_last_known(%__MODULE__{last_known: last_known}, key) do
    Map.get(last_known, key, %Observation{
      key: key,
      value: nil,
      quality: :unknown,
      notes: ["never displayed in this replay"]
    })
  end

  defp transition(state, %Event{kind: :gap} = event) do
    # Only facts that were actually displayed — and belong to the gap's
    # communication session — become stale. Unknown facts stay unknown: a
    # recording gap cannot make a missing fact "expired", and it must never
    # invent a fresh sample.
    observations =
      Map.new(state.observations, fn
        {key, %Observation{quality: quality, session: session} = obs}
        when quality in @displayable and session == event.session ->
          {key, %Observation{obs | quality: :stale}}

        {key, obs} ->
          {key, obs}
      end)

    state
    |> Map.put(:observations, observations)
    |> Map.put(:gaps, state.gaps + 1)
    |> note_gap(event)
  end

  defp transition(state, %Event{kind: :value, quality: quality, correlation: correlation} = event)
       when quality in @displayable and correlation == :correlated do
    observation = %Observation{
      key: event.key,
      value: event.value,
      quality: quality,
      time_us: event.time_us,
      source: event.source,
      byte_order: event.byte_order,
      session: event.session,
      notes: [assumption_note(event) | event.notes]
    }

    state
    |> Map.update!(:observations, &Map.put(&1, event.key, observation))
    |> Map.update!(:last_known, &Map.put(&1, event.key, observation))
    |> maybe_advance_reliable_time(event)
  end

  # A generic reply whose object cannot be identified: scope unknown, so
  # every observation dependent on the *same communication session* is
  # withdrawn. Other sessions are untouched. Last-known values are
  # preserved (they live in state.last_known, set at display time).
  defp transition(state, %Event{kind: :value, quality: :unknown_context, key: :all} = event) do
    invalidate_session(state, event)
  end

  defp transition(state, %Event{kind: :value, quality: :unknown_context} = event) do
    invalidate(state, event, "uncorrelated reply: the object it describes is unknown")
  end

  defp transition(state, %Event{kind: :value, quality: :negative} = event) do
    invalidate(state, event, "negative answer: the request was not fulfilled")
  end

  defp transition(state, %Event{kind: :value, quality: :incomplete} = event) do
    note_current(state, event, "incomplete fragment: value not updated, nothing invented")
  end

  defp transition(state, %Event{kind: :value, quality: :unsupported} = event) do
    note_current(state, event, "unsupported reply kind: kept raw, not displayed")
  end

  defp transition(state, %Event{kind: :value} = event) do
    note_current(state, event, "event not displayable: kept for review only")
  end

  # Keyed invalidation, scoped by session: an observation set by another
  # communication session is not affected by this event.
  defp invalidate(state, event, reason) do
    case Map.get(state.observations, event.key) do
      %Observation{session: session} = previous when session == event.session ->
        withdrawn = %Observation{
          key: event.key,
          value: nil,
          quality: :unknown,
          time_us: previous.time_us,
          source: previous.source,
          byte_order: previous.byte_order,
          session: previous.session,
          notes: [
            "#{reason}; the earlier value is withdrawn from display and preserved as last-known"
          ]
        }

        %{state | observations: Map.put(state.observations, event.key, withdrawn)}

      %Observation{} ->
        # Current value belongs to a different communication session.
        state

      nil ->
        placeholder = %Observation{
          key: event.key,
          value: nil,
          quality: :unknown,
          session: event.session,
          notes: ["#{reason}; no earlier value was displayed for this key"]
        }

        %{state | observations: Map.put(state.observations, event.key, placeholder)}
    end
  end

  defp invalidate_session(state, event) do
    observations =
      Map.new(state.observations, fn
        {key, %Observation{quality: quality, session: session} = obs}
        when quality in @displayable and session == event.session ->
          withdrawn = %Observation{
            key: key,
            value: nil,
            quality: :unknown,
            time_us: obs.time_us,
            source: obs.source,
            byte_order: obs.byte_order,
            session: obs.session,
            notes: [
              "uncorrelated reply: the object it describes is unknown; the earlier " <>
                "value is withdrawn from display and preserved as last-known"
            ]
          }

          {key, withdrawn}

        {key, obs} ->
          {key, obs}
      end)

    %{state | observations: observations}
  end

  defp note_current(state, event, note) do
    case Map.get(state.observations, event.key) do
      %Observation{} = observation ->
        updated = %Observation{observation | notes: observation.notes ++ [note]}
        %{state | observations: Map.put(state.observations, event.key, updated)}

      nil ->
        state
    end
  end

  defp maybe_advance_reliable_time(state, %Event{time_us: t}) when is_integer(t) do
    if t >= (state.last_reliable_time_us || 0) do
      %{state | last_reliable_time_us: t}
    else
      state
    end
  end

  defp maybe_advance_reliable_time(state, _event), do: state

  defp note_gap(state, _event) do
    note =
      "recording gap: observations of this communication session marked stale; " <>
        "no fresh sample is invented"

    observations =
      Map.new(state.observations, fn
        {key, %Observation{} = obs} ->
          {key, %Observation{obs | notes: [note | obs.notes]}}
      end)

    %{state | observations: observations}
  end

  defp assumption_note(%Event{assumptions: []}), do: "no assumptions recorded"
  defp assumption_note(%Event{assumptions: assumptions}), do: Enum.join(assumptions, "; ")

  defp record_history(state, event) do
    %{state | history: [event | state.history]}
  end
end
