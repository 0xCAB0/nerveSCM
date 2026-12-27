defmodule ScmRecord.StateTest do
  @moduledoc """
  The pure reducer: only validated events update displayable values; unknown,
  incomplete, negative and stale results stay explicit.
  """

  use ExUnit.Case, async: true

  alias ScmRecord.State
  alias ScmRecord.State.Event

  defp value_event(fields \\ []) do
    struct!(
      %Event{
        kind: :value,
        key: :programme_number,
        quality: :decoded,
        correlation: :correlated,
        value: 83,
        time_us: 1000,
        source: "938914.pdf p. 18",
        byte_order: :little
      },
      Map.new(fields)
    )
  end

  test "a never-observed key is unknown, never zero" do
    observation = State.fetch(State.new(), :programme_number)

    assert observation.quality == :unknown
    assert observation.value == nil
    assert Enum.any?(observation.notes, &String.contains?(&1, "never observed"))
  end

  test "a correlated decoded event updates the observation with provenance" do
    state =
      State.new()
      |> State.apply_event(value_event())

    observation = State.fetch(state, :programme_number)

    assert observation.value == 83
    assert observation.quality == :decoded
    assert observation.time_us == 1000
    assert observation.source == "938914.pdf p. 18"
    assert observation.byte_order == :little
    assert state.last_reliable_time_us == 1000
  end

  test "an illustrative event stays labelled as illustrative" do
    state =
      State.new()
      |> State.apply_event(value_event(quality: :illustrative))

    assert State.fetch(state, :programme_number).quality == :illustrative
  end

  test "an uncorrelated reply withdraws the previous value from display" do
    state =
      State.new()
      |> State.apply_event(value_event())
      |> State.apply_event(
        value_event(
          quality: :unknown_context,
          correlation: :uncorrelated,
          value: nil,
          key: :all
        )
      )

    observation = State.fetch(state, :programme_number)

    assert observation.quality == :unknown
    assert observation.value == nil

    assert Enum.any?(observation.notes, &String.contains?(&1, "withdrawn from display")),
           "the UI must explain why the earlier value is no longer current"

    # History keeps both transitions for review.
    assert length(state.history) == 2
  end

  test "the withdrawn value is preserved as last-known, separate from current" do
    state =
      State.new()
      |> State.apply_event(value_event())
      |> State.apply_event(
        value_event(
          quality: :unknown_context,
          correlation: :uncorrelated,
          value: nil,
          key: :all
        )
      )

    current = State.fetch(state, :programme_number)
    assert current.value == nil
    assert current.quality == :unknown

    last_known = State.fetch_last_known(state, :programme_number)
    assert last_known.value == 83
    assert last_known.quality == :decoded
    assert last_known.time_us == 1000
    assert last_known.source == "938914.pdf p. 18"
  end

  test "a never-displayed key has no last-known value" do
    state = State.new()

    assert State.fetch_last_known(state, :programme_number).quality == :unknown
    assert State.fetch_last_known(state, :programme_number).value == nil
  end

  test "an uncorrelated reply withdraws only its own session's observations" do
    state =
      State.new()
      |> State.apply_event(value_event(session: "replay-A"))
      |> State.apply_event(
        value_event(
          quality: :unknown_context,
          correlation: :uncorrelated,
          value: nil,
          key: :all,
          session: "replay-A"
        )
      )

    observation = State.fetch(state, :programme_number)
    assert observation.quality == :unknown
    assert observation.value == nil

    # The last-known record survives the withdrawal for review.
    assert State.fetch_last_known(state, :programme_number).value == 83
  end

  test "an uncorrelated reply from another session withdraws nothing here" do
    state =
      State.new()
      |> State.apply_event(value_event(session: "replay-A"))
      |> State.apply_event(
        value_event(
          quality: :unknown_context,
          correlation: :uncorrelated,
          value: nil,
          key: :all,
          session: "replay-B"
        )
      )

    observation = State.fetch(state, :programme_number)

    # The current value belongs to replay-A's traffic; replay-B's
    # uncorrelated reply has no provenance link to it.
    assert observation.quality == :decoded
    assert observation.value == 83
  end

  test "a gap stales only the affected session's observations" do
    base =
      State.new()
      |> State.apply_event(value_event(session: "replay-A"))

    untouched =
      base
      |> State.apply_event(%Event{kind: :gap, time_us: 5000, session: "replay-B"})

    assert State.fetch(untouched, :programme_number).quality == :decoded

    staled =
      base
      |> State.apply_event(%Event{kind: :gap, time_us: 5000, session: "replay-A"})

    assert State.fetch(staled, :programme_number).quality == :stale

    # The last-known value is still preserved for review.
    assert State.fetch_last_known(staled, :programme_number).value == 83
  end

  test "an incomplete fragment never clobbers a displayed value" do
    state =
      State.new()
      |> State.apply_event(value_event())
      |> State.apply_event(
        value_event(
          quality: :incomplete,
          value: nil,
          correlation: :correlated
        )
      )

    observation = State.fetch(state, :programme_number)

    assert observation.value == 83
    assert observation.quality == :decoded
    assert Enum.any?(observation.notes, &String.contains?(&1, "incomplete fragment"))
  end

  test "a negative answer makes the key unknown with an explanation" do
    state =
      State.new()
      |> State.apply_event(value_event())
      |> State.apply_event(
        value_event(
          quality: :negative,
          value: nil,
          correlation: :correlated
        )
      )

    observation = State.fetch(state, :programme_number)

    assert observation.quality == :unknown
    assert observation.value == nil
    assert Enum.any?(observation.notes, &String.contains?(&1, "negative answer"))
  end

  test "a gap marks displayed facts stale and keeps their last reliable time" do
    state =
      State.new()
      |> State.apply_event(value_event())
      |> State.apply_event(%Event{kind: :gap, time_us: 5000})

    observation = State.fetch(state, :programme_number)

    assert observation.quality == :stale
    assert observation.value == 83
    assert observation.time_us == 1000
    assert state.gaps == 1

    assert Enum.any?(observation.notes, &String.contains?(&1, "no fresh sample is invented"))
  end

  test "a gap cannot make an unknown fact stale or invent a value" do
    state =
      State.new()
      |> State.apply_event(%Event{kind: :gap})

    observation = State.fetch(state, :programme_number)

    assert observation.quality == :unknown
    assert observation.value == nil
  end

  test "unsupported events are recorded for review but never displayed" do
    state =
      State.new()
      |> State.apply_event(value_event())
      |> State.apply_event(
        value_event(
          quality: :unsupported,
          value: nil,
          correlation: :correlated
        )
      )

    observation = State.fetch(state, :programme_number)

    assert observation.quality == :decoded
    assert observation.value == 83
    assert Enum.any?(observation.notes, &String.contains?(&1, "unsupported"))
  end

  test "an uncorrelated reply with no prior value records the withdrawal" do
    state =
      State.new()
      |> State.apply_event(
        value_event(
          quality: :unknown_context,
          correlation: :uncorrelated,
          value: nil,
          key: :all
        )
      )

    observation = State.fetch(state, :programme_number)

    # With nothing displayed before the uncorrelated reply, the fact simply
    # stays unknown — it is never filled with a previous or invented value.
    assert observation.quality == :unknown
    assert observation.value == nil
    assert observation.notes != []
  end

  # -- R6 regressions: evidence gates and session scoping ---------------------

  test "R6: a negative answer of unknown scope withdraws the whole session" do
    state =
      State.new()
      |> State.apply_event(value_event(session: "replay-A"))
      |> State.apply_event(
        value_event(session: "replay-B", key: :unit_status, value: %{halt: false})
      )
      |> State.apply_event(
        value_event(
          quality: :negative,
          correlation: :uncorrelated,
          value: nil,
          key: :all,
          session: "replay-A"
        )
      )

    withdrawn = State.fetch(state, :programme_number)
    assert withdrawn.quality == :unknown
    assert withdrawn.value == nil
    assert Enum.any?(withdrawn.notes, &String.contains?(&1, "negative answer"))

    # The other session's observation is untouched.
    assert State.fetch(state, :unit_status).quality == :decoded

    # Last-known survives for review.
    assert State.fetch_last_known(state, :programme_number).value == 83
  end

  test "R6: gap notes are scoped to the affected session" do
    state =
      State.new()
      |> State.apply_event(value_event(session: "replay-A"))
      |> State.apply_event(
        value_event(session: "replay-B", key: :unit_status, value: %{halt: false})
      )
      |> State.apply_event(%Event{kind: :gap, session: "replay-A"})

    a_notes = State.fetch(state, :programme_number).notes
    b_notes = State.fetch(state, :unit_status).notes

    assert Enum.any?(a_notes, &String.contains?(&1, "recording gap"))
    refute Enum.any?(b_notes, &String.contains?(&1, "recording gap"))
  end

  test "R6: annotations from another session never touch an observation" do
    state =
      State.new()
      |> State.apply_event(value_event(session: "replay-A"))
      |> State.apply_event(value_event(quality: :incomplete, value: nil, session: "replay-B"))

    observation = State.fetch(state, :programme_number)
    assert observation.value == 83
    refute Enum.any?(observation.notes, &String.contains?(&1, "incomplete fragment"))
  end

  test "R6: combined multi-session state is constrained, never silently merged" do
    state =
      State.new()
      |> State.apply_event(value_event(session: "replay-A"))
      |> State.apply_event(value_event(session: "replay-B", value: 99))

    observation = State.fetch(state, :programme_number)

    # Session A's value is not overwritten by session B's traffic.
    assert observation.value == 83
    assert observation.session == "replay-A"
    assert Enum.any?(observation.notes, &String.contains?(&1, "combined multi-session state"))

    # The rejected event is still in history for review.
    assert length(state.history) == 2

    # Last-known is not updated by the rejected event either.
    assert State.fetch_last_known(state, :programme_number).value == 83
  end

  test "R6: provisional correlation is never promoted to display" do
    state =
      State.new()
      |> State.apply_event(value_event(correlation: :provisional))

    observation = State.fetch(state, :programme_number)
    assert observation.quality == :unknown
    assert observation.value == nil

    # With a prior displayed value, the provisional event only annotates.
    state =
      State.new()
      |> State.apply_event(value_event())
      |> State.apply_event(value_event(correlation: :provisional, value: 99))

    observation = State.fetch(state, :programme_number)
    assert observation.value == 83
    assert Enum.any?(observation.notes, &String.contains?(&1, "provisional correlation"))
  end
end
