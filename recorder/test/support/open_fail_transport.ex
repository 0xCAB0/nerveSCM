defmodule ScmRecorder.OpenFailTransport do
  @moduledoc false
  # Test transport whose open always fails; read/close must never be reached.
  @behaviour ScmRecorder.Transport

  @impl true
  def enumerate, do: ScmRecorder.Transport.Synthetic.enumerate()

  @impl true
  def open(_name, _opts), do: {:error, :enoent}

  @impl true
  def read(_handle, _timeout), do: raise("read must not be reached after a failed open")

  @impl true
  def close(_handle), do: raise("close must not be reached after a failed open")
end
