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
end
