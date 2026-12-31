defmodule ScmRecorder.Transport.Handle do
  @moduledoc """
  Receive-only adapter around an **already open** UART handle.

  For the single-adapter bench loopback: the bench harness owns the port
  (and the separate transmitter writes through it), while the recorder only
  reads. `open/2` returns the handle supplied in `opts[:handle]`; the
  recorder still verifies device identity through `enumerate/0` first.
  """

  @behaviour ScmRecorder.Transport

  @impl true
  def enumerate, do: Circuits.UART.enumerate()

  @impl true
  def open(_name, opts) do
    case Keyword.fetch(opts, :handle) do
      {:ok, handle} -> {:ok, handle}
      :error -> {:error, :missing_handle_option}
    end
  end

  @impl true
  def read(handle, timeout_ms) do
    case Circuits.UART.read(handle, timeout_ms) do
      {:ok, <<>>} -> :timeout
      {:ok, bytes} -> {:ok, bytes}
      {:error, reason} -> {:error, reason}
    end
  end

  @impl true
  def close(handle) do
    # Close the port only: the GenServer belongs to the bench harness that
    # opened it, and the harness stops it (D37 cleanup review).
    _ = Circuits.UART.close(handle)
    :ok
  end
end
