defmodule ScmRecorder.Transport.UART do
  @moduledoc """
  Receive-only wrapper around `Circuits.UART`.

  The only UART functions used anywhere in this module are `enumerate/0`,
  `start_link/0`, `open/3`, `read/2` and `close/1`. **No transmission
  function exists here** (enforced by `ScmRecorder.NoTransmitTest`).

  Note for the observation design: opening a UART may assert modem control
  lines (DTR/RTS) at the OS/driver level. Software receive-only is therefore
  not the same as electrical passivity; the G04 wiring review must ensure
  the adapter's outputs cannot load or drive the existing PC–NUM link.
  """

  @behaviour ScmRecorder.Transport

  @impl true
  def enumerate, do: Circuits.UART.enumerate()

  @impl true
  def open(name, opts) do
    case Circuits.UART.start_link() do
      {:ok, pid} ->
        case Circuits.UART.open(pid, name, Keyword.put_new(opts, :active, false)) do
          :ok ->
            {:ok, pid}

          {:error, reason} ->
            GenServer.stop(pid)
            {:error, reason}
        end

      {:error, reason} ->
        {:error, reason}
    end
  end

  @impl true
  def read(pid, timeout_ms) do
    case Circuits.UART.read(pid, timeout_ms) do
      {:ok, <<>>} -> :timeout
      {:ok, bytes} -> {:ok, bytes}
      {:error, reason} -> {:error, reason}
    end
  end

  @impl true
  def close(pid) do
    # Close the port AND stop the GenServer started by open/2, so repeated
    # sessions do not leak processes (D37). Tolerant of an already-dead pid.
    _ = Circuits.UART.close(pid)

    try do
      GenServer.stop(pid)
    catch
      :exit, _ -> :ok
    end

    :ok
  end
end
