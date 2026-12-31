defmodule ScmRecorder.BenchHarness do
  @moduledoc """
  Bench-loopback orchestration (D38). **Lives outside `recorder/lib` and
  `app/`** because it is the only place allowed to call a transmit
  function, and only against a physically verified, disconnected loopback.

  Safety order:

    1. fresh single-use confirmation (`BenchCheck.confirm/2`) — before any
       device call; an unarmed run never opens or writes;
    2. device selection by FTDI serial (fail closed);
    3. port open by the harness; a failed open stops the UART process and
       returns with **no transmitter task ever started**;
    4. the transmitter task waits for the recorder's `on_ready` signal
       (sent only after the session's transport is open) — never a fixed
       delay; on any session failure it is aborted before it can write;
    5. `try/after` cleanup closes the port and stops the GenServer on every
       exit path;
    6. verdict from the shared `BenchCheck.evaluate/1` (transmitter
       completed, clean closed session, 548 exact bytes, independent
       SHA-256 match, zero gaps/losses).

  `uart` and `transport` modules are injectable so tests run entirely on
  fakes. Defaults are the real `Circuits.UART` and the receive-only
  `Transport.Handle`.
  """

  alias ScmRecorder.{BenchCheck, DeviceSelector, Session}

  @ready_timeout_ms 10_000
  @await_timeout_ms 5_000

  def run(opts) do
    uart = Keyword.get(opts, :uart, Circuits.UART)
    transport = Keyword.get(opts, :transport, ScmRecorder.Transport.Handle)
    payload = Keyword.get(opts, :payload, BenchCheck.bench_payload())
    token = Keyword.get(opts, :token)
    entered = Keyword.get(opts, :entered)

    with :ok <- BenchCheck.confirm(token, entered),
         {:ok, name} <- select(uart, opts),
         {:ok, pid} <- uart.start_link() do
      try do
        case uart.open(pid, name, port_opts(opts)) do
          :ok ->
            run_session(uart, transport, pid, name, payload, opts)

          {:error, reason} ->
            {:error, {:setup_failed, reason, pid}}
        end
      after
        cleanup(uart, pid)
      end
    else
      {:error, reason} -> {:error, reason}
    end
  end

  defp select(uart, opts) do
    expected = %{
      serial_number: Keyword.get(opts, :serial, "BG00Y1S3"),
      manufacturer: "FTDI",
      vendor_id: 1027,
      product_id: 24577
    }

    DeviceSelector.select(uart.enumerate(), expected)
  end

  defp port_opts(opts) do
    [
      speed: Keyword.get(opts, :speed, 115_200),
      data_bits: 8,
      parity: :odd,
      stop_bits: 1,
      active: false
    ]
  end

  defp run_session(uart, transport, pid, name, payload, opts) do
    parent = self()

    transmitter =
      Task.async(fn ->
        receive do
          :ready ->
            case uart.write(pid, payload) do
              :ok ->
                send(parent, {:transmitted, DateTime.utc_now()})
                :completed

              {:error, reason} ->
                {:error, reason}
            end

          :abort ->
            :aborted
        after
          @ready_timeout_ms -> :timeout
        end
      end)

    out_dir = Keyword.fetch!(opts, :out_dir)

    config = %{
      transport: transport,
      clock: ScmRecorder.Clock.System,
      expected_identity: %{
        serial_number: Keyword.get(opts, :serial, "BG00Y1S3"),
        manufacturer: "FTDI",
        vendor_id: 1027,
        product_id: 24577
      },
      port_opts: [handle: pid] ++ port_opts(opts),
      out_dir: out_dir,
      capture_id:
        Keyword.get_lazy(opts, :capture_id, fn ->
          "bench-loopback-" <> Integer.to_string(System.system_time(:second))
        end),
      scope: "synthetic-bench-loopback",
      source_label: "bench loopback (synthetic; not machine evidence)",
      max_duration_ms: Keyword.get(opts, :duration_ms, 2000),
      read_timeout_ms: Keyword.get(opts, :read_timeout_ms, 100),
      on_ready: fn -> send(transmitter.pid, :ready) end
    }

    session_result = Session.run(config)

    # If the session never became ready (open failure, crash before ready),
    # the transmitter is still waiting: abort it so no pending write can
    # fire later. An already-finished task simply ignores the message.
    send(transmitter.pid, :abort)

    transmitter_result =
      try do
        Task.await(transmitter, @await_timeout_ms)
      catch
        :exit, _ ->
          Task.shutdown(transmitter, :brutal_kill)
          :timeout
      end

    raw =
      case File.read(Path.join(out_dir, "raw.bin")) do
        {:ok, bytes} -> bytes
        {:error, _} -> nil
      end

    result = %{
      transmitter: transmitter_result,
      session: session_result,
      raw: raw,
      payload: payload,
      out_dir: out_dir,
      device: name
    }

    {verdict, checks} = BenchCheck.evaluate(result)
    {:ok, Map.merge(result, %{verdict: verdict, checks: checks})}
  end

  defp cleanup(uart, pid) do
    try do
      uart.close(pid)
    catch
      _, _ -> :ok
    end

    try do
      GenServer.stop(pid)
    catch
      :exit, _ -> :ok
    end

    :ok
  end
end
