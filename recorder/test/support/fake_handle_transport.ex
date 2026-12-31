defmodule ScmRecorder.FakeHandleTransport do
  @moduledoc false
  # Receive-only transport over the FakeUART handle (mirrors Transport.Handle).
  @behaviour ScmRecorder.Transport

  @impl true
  def enumerate, do: ScmRecorder.FakeUART.enumerate()

  @impl true
  def open(_name, opts), do: {:ok, Keyword.fetch!(opts, :handle)}

  @impl true
  def read(handle, timeout_ms), do: ScmRecorder.FakeUART.read(handle, timeout_ms)

  @impl true
  def close(handle), do: ScmRecorder.FakeUART.close(handle)
end

defmodule ScmRecorder.FakeOpenFailTransport do
  @moduledoc false
  # Enumerates like FakeUART but its open always fails: the session must
  # abort the pending transmitter without any write.
  @behaviour ScmRecorder.Transport

  @impl true
  def enumerate, do: ScmRecorder.FakeUART.enumerate()

  @impl true
  def open(_name, _opts), do: {:error, :enoent}

  @impl true
  def read(_handle, _timeout), do: raise("read must not be reached after a failed open")

  @impl true
  def close(_handle), do: raise("close must not be reached after a failed open")
end
