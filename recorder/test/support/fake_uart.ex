defmodule ScmRecorder.FakeUART do
  @moduledoc false
  # Scripted fake UART for harness regressions. Records every call; a
  # global log (persistent_term) survives process cleanup so tests can
  # prove that unarmed or failed runs never opened or wrote anything.
  use Agent

  @key {__MODULE__, :config}
  @log {__MODULE__, :log}

  def configure(opts), do: :persistent_term.put(@key, Map.new(opts))

  def reset do
    :persistent_term.put(@key, %{})
    :persistent_term.put(@log, %{starts: 0, writes: []})
  end

  def global_log, do: :persistent_term.get(@log, %{starts: 0, writes: []})

  def enumerate do
    %{
      "ttyUSB0" => %{
        description: "FT232R USB UART (fake)",
        manufacturer: "FTDI",
        serial_number: "BG00Y1S3",
        vendor_id: 1027,
        product_id: 24577
      }
    }
  end

  def start_link do
    cfg = :persistent_term.get(@key, %{})
    bump(:starts)

    Agent.start_link(fn ->
      %{
        calls: [],
        script: Map.get(cfg, :script, []),
        open_result: Map.get(cfg, :open_result, :ok)
      }
    end)
  end

  def open(pid, name, opts) do
    Agent.get_and_update(pid, fn s ->
      {s.open_result, %{s | calls: s.calls ++ [{:open, name, opts}]}}
    end)
  end

  def write(pid, bytes) do
    log_write(bytes)
    Agent.update(pid, fn s -> %{s | calls: s.calls ++ [:write]} end)
  end

  def read(pid, _timeout_ms) do
    event =
      Agent.get_and_update(pid, fn s ->
        case s.script do
          [] -> {:timeout, %{s | calls: s.calls ++ [:read]}}
          [e | rest] -> {e, %{s | calls: s.calls ++ [:read], script: rest}}
        end
      end)

    case event do
      {:bytes, bytes} -> {:ok, bytes}
      :timeout -> :timeout
      {:error, reason} -> {:error, reason}
      {:raise, message} -> raise message
    end
  end

  def close(pid) do
    if Process.alive?(pid) do
      Agent.update(pid, fn s -> %{s | calls: s.calls ++ [:close]} end)
    end

    :ok
  end

  def calls(pid), do: Agent.get(pid, & &1.calls)

  defp bump(field) do
    log = global_log()
    :persistent_term.put(@log, Map.update!(log, field, &(&1 + 1)))
  end

  defp log_write(bytes) do
    log = global_log()
    :persistent_term.put(@log, %{log | writes: log.writes ++ [bytes]})
  end
end
