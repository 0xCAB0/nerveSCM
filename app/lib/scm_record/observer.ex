defmodule ScmRecord.Observer do
  @moduledoc """
  OTP supervision for replay sessions (decision D10, implemented in Sprint 2
  as reviewed).

  A **replay session** is one supervised process per loaded replay stream
  file. Sessions are named via `ScmRecord.Observer.Registry` and supervised
  under a `DynamicSupervisor`, so a crashed session is reported and removed
  without affecting others, and the set of live sessions can be listed for
  the viewer.

  Scope guard: sessions wrap the **pure replay engine only**
  (`ScmRecord.Replay`, `ScmRecord.Protocol.*`, `ScmRecord.State`). There is
  no transport here of any kind: no serial port, socket to a machine, write
  path or timer. Every session reads one local fixture file and answers with
  derived, deterministic snapshots.
  """

  use DynamicSupervisor

  alias ScmRecord.Observer.Session

  @registry ScmRecord.Observer.Registry

  def start_link(_init_arg) do
    DynamicSupervisor.start_link(__MODULE__, :ok, name: __MODULE__)
  end

  @doc """
  Starts (or reports as already started) a replay session for `path`,
  addressable by `id`. Invalid or unreadable streams fail here with the
  loader's reason instead of producing an empty session.
  """
  def start_session(id, path) when is_binary(id) and is_binary(path) do
    case DynamicSupervisor.start_child(__MODULE__, {Session, id: id, path: path}) do
      {:ok, pid} ->
        {:ok, pid}

      {:error, {:already_started, pid}} ->
        {:error, {:already_started, pid}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Stops the session registered under `id`. Returns `{:error, :no_session}`
  if absent. Synchronous: it waits for the process to exit and for the
  registry entry to disappear, so callers never observe a half-stopped
  session.
  """
  def stop_session(id) when is_binary(id) do
    case Registry.lookup(@registry, id) do
      [{pid, _}] ->
        ref = Process.monitor(pid)
        _ = DynamicSupervisor.terminate_child(__MODULE__, pid)

        receive do
          {:DOWN, ^ref, :process, ^pid, _reason} -> wait_deregistered(id, 100)
        after
          5_000 -> {:error, :stop_timeout}
        end

      [] ->
        {:error, :no_session}
    end
  end

  # The registry removes entries asynchronously on DOWN; wait (bounded)
  # until the id is actually gone.
  defp wait_deregistered(_id, 0), do: {:error, :deregistration_timeout}

  defp wait_deregistered(id, attempts) do
    case Registry.lookup(@registry, id) do
      [] ->
        :ok

      _ ->
        Process.sleep(1)
        wait_deregistered(id, attempts - 1)
    end
  end

  @doc "The ids of all live replay sessions, sorted."
  def session_ids do
    Registry.select(@registry, [{{:"$1", :_, :_}, [], [:"$1"]}])
    |> Enum.sort()
  end

  @impl true
  def init(:ok) do
    DynamicSupervisor.init(strategy: :one_for_one)
  end
end
