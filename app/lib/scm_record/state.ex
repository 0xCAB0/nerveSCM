defmodule ScmRecord.State.Observation do
  @moduledoc """
  One observed value in the offline viewer's state.

  Quality: `:decoded`, `:illustrative`, `:unknown` (never established or
  withdrawn), `:incomplete` (a truncated fragment is pending, nothing
  displayed) or `:stale` (a recording gap invalidated it; the value and its
  last reliable timestamp remain visible as history, never as fresh data).
  """

  defstruct [:key, :value, :quality, :time_us, :source, :byte_order, notes: []]
end

defmodule ScmRecord.State.Event do
  @moduledoc """
  One qualified event reaching the reducer: a decoded value or a gap marker.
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

    * an uncorrelated reply makes the affected key **unknown** — an earlier
      value is withdrawn from display, never silently kept as current;
    * an incomplete fragment changes nothing;
    * a negative answer makes the key unknown with an explanatory note;
    * a gap marker marks every observation **stale**, keeping the value and
      its last reliable timestamp as history.

  Missing facts stay unknown; nothing is ever zero-filled. The reducer keeps
  an append-only history so a reviewer can trace every transition.
  """

  alias ScmRecord.State.Event
  alias ScmRecord.State.Observation

  defstruct observations: %{}, last_reliable_time_us: nil, history: [], gaps: 0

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

  defp transition(state, %Event{kind: :gap} = event) do
    # Only facts that were actually displayed become stale. Unknown facts
    # stay unknown: a recording gap cannot make a missing fact "expired",
    # and it must never invent a fresh sample.
    observations =
      Map.new(state.observations, fn
        {key, %Observation{quality: quality} = obs} when quality in @displayable ->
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
      notes: [assumption_note(event) | event.notes]
    }

    %{state | observations: Map.put(state.observations, event.key, observation)}
    |> maybe_advance_reliable_time(event)
  end

  defp transition(state, %Event{kind: :value, quality: :unknown_context, key: :all} = event) do
    invalidate_all(state)
    |> keep_event_time(event)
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

  defp invalidate(state, event, reason) do
    {obs, notes} =
      case Map.get(state.observations, event.key) do
        nil ->
          {%Observation{key: event.key, value: nil, quality: :unknown},
           ["#{reason}; no earlier value was displayed for this key"]}

        previous ->
          {%Observation{
             key: event.key,
             value: nil,
             quality: :unknown,
             time_us: previous.time_us,
             source: previous.source,
             byte_order: previous.byte_order
           }, ["#{reason}; the earlier value is withdrawn from display and kept only in history"]}
      end

    observations = Map.put(state.observations, event.key, %{obs | notes: notes ++ obs.notes})

    %{state | observations: observations}
  end

  defp invalidate_all(state) do
    observations =
      Map.new(state.observations, fn
        {key, %Observation{} = obs} ->
          withdrawn = %Observation{
            key: key,
            value: nil,
            quality: :unknown,
            time_us: obs.time_us,
            source: obs.source,
            byte_order: obs.byte_order,
            notes: [
              "uncorrelated reply: the object it describes is unknown; the earlier " <>
                "value is withdrawn from display and kept only in history"
              | obs.notes
            ]
          }

          {key, withdrawn}
      end)

    %{state | observations: observations}
  end

  defp keep_event_time(state, _event), do: state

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
    note = "recording gap: all observations marked stale; no fresh sample is invented"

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
