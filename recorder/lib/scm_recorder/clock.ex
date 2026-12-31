defmodule ScmRecorder.Clock do
  @moduledoc """
  Clock behaviour: monotonic microseconds and UTC are **separate** reads.

  The replay time base is monotonic elapsed time; UTC is provenance only.
  Tests inject a scripted clock so sessions are fully deterministic.
  """

  @callback monotonic_us() :: integer()
  @callback utc_now() :: DateTime.t()
end

defmodule ScmRecorder.Clock.System do
  @moduledoc "Real clock: OS monotonic time and UTC wall clock."
  @behaviour ScmRecorder.Clock

  @impl true
  def monotonic_us, do: System.monotonic_time(:microsecond)

  @impl true
  def utc_now, do: DateTime.utc_now()
end
