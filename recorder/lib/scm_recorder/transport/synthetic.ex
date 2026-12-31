defmodule ScmRecorder.Transport.Synthetic do
  @moduledoc """
  Deterministic scripted byte source for offline tests and hardware-free
  bench demos. No device is opened and nothing is transmitted.

  Events (consumed in order by `read/2`):

    * `{:bytes, binary}` — a received chunk;
    * `:timeout` — an idle read;
    * `{:error, reason}` — a read error/disconnection (the session records a
      zero-byte loss and stops);
    * `{:raise, message}` — a simulated transport crash (the session must
      preserve the partial recording and mark it unfinished);
    * `{:side_effect, fun}` — test hook: runs `fun.()` then reports an idle
      read (used to inject storage failures mid-session).

  When the script is exhausted, reads return `:timeout` so the session ends
  on its duration bound. An optional `:clock` option `{module, advance_us}`
  advances a scripted clock by a fixed step on every read, making tests
  fully deterministic.
  """

  @behaviour ScmRecorder.Transport

  @synthetic_identity %{
    description: "FT232R USB UART (synthetic)",
    manufacturer: "FTDI",
    serial_number: "SYNTH0001",
    vendor_id: 1027,
    product_id: 24577
  }

  def synthetic_identity, do: @synthetic_identity

  @impl true
  def enumerate, do: %{"synthetic0" => @synthetic_identity}

  @impl true
  def open(_name, opts) do
    events = Keyword.fetch!(opts, :events)
    clock = Keyword.get(opts, :clock)

    case Agent.start_link(fn -> events end) do
      {:ok, agent} -> {:ok, {agent, clock}}
      {:error, reason} -> {:error, reason}
    end
  end

  @impl true
  def read({agent, clock}, _timeout_ms) do
    advance_clock(clock)

    event =
      Agent.get_and_update(agent, fn
        [] -> {:timeout, []}
        [event | rest] -> {event, rest}
      end)

    case event do
      {:bytes, bytes} when is_binary(bytes) ->
        {:ok, bytes}

      :timeout ->
        :timeout

      {:error, reason} ->
        {:error, reason}

      {:raise, message} ->
        raise message

      {:side_effect, fun} ->
        fun.()
        :timeout
    end
  end

  @impl true
  def close({agent, _clock}) do
    if Process.alive?(agent), do: Agent.stop(agent)
    :ok
  end

  defp advance_clock(nil), do: :ok
  defp advance_clock({module, us}), do: module.advance(us)
end
