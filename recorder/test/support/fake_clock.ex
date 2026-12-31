defmodule ScmRecorder.FakeClock do
  @moduledoc false
  # Deterministic test clock: monotonic time advances only via advance/1
  # (the synthetic transport advances it per read). UTC is derived from the
  # same counter so the separation of the two time bases is observable.
  use Agent
  @behaviour ScmRecorder.Clock

  def start_link(opts \\ []) do
    base = Keyword.get(opts, :base_us, 0)
    # Unlinked: the clock must survive the test process for on_exit cleanup.
    Agent.start(fn -> %{mono: base, base_utc: DateTime.from_unix!(0)} end, name: __MODULE__)
  end

  @impl true
  def monotonic_us, do: Agent.get(__MODULE__, & &1.mono)

  @impl true
  def utc_now,
    do: Agent.get(__MODULE__, fn s -> DateTime.add(s.base_utc, s.mono, :microsecond) end)

  def advance(us), do: Agent.update(__MODULE__, fn s -> %{s | mono: s.mono + us} end)

  def stop do
    case Process.whereis(__MODULE__) do
      nil -> :ok
      pid -> Agent.stop(pid)
    end
  end
end
