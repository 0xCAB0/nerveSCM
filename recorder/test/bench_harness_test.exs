defmodule ScmRecorder.BenchHarnessTest do
  use ExUnit.Case, async: false

  alias ScmRecorder.{BenchCheck, BenchHarness, FakeUART, TestHelper}

  setup do
    FakeUART.reset()
    dir = TestHelper.tmp_dir()
    on_exit(fn -> File.rm_rf(dir) end)
    {:ok, dir: dir}
  end

  defp armed(dir, overrides \\ []) do
    token = BenchCheck.new_token()

    Keyword.merge(
      [
        uart: FakeUART,
        transport: ScmRecorder.FakeHandleTransport,
        token: token,
        entered: token,
        out_dir: dir,
        duration_ms: 600,
        read_timeout_ms: 30
      ],
      overrides
    )
  end

  test "an unarmed run never opens or writes anything", %{dir: dir} do
    assert {:error, :no_active_confirmation} =
             BenchHarness.run(armed(dir, token: nil, entered: nil))

    assert {:error, :confirmation_mismatch} =
             BenchHarness.run(armed(dir, entered: "wrong-token"))

    assert {:error, :confirmation_not_entered} = BenchHarness.run(armed(dir, entered: ""))

    assert FakeUART.global_log() == %{starts: 0, writes: []}
    refute File.exists?(dir)
  end

  test "a consumed (stale) confirmation is rejected" do
    token = BenchCheck.new_token()
    assert :ok = BenchCheck.confirm(token, token)
    # single-use: the caller clears the token after one run
    cleared = nil
    assert {:error, :no_active_confirmation} = BenchCheck.confirm(cleared, token)
  end

  test "a failed open stops the UART and never starts a transmitter", %{dir: dir} do
    FakeUART.configure(open_result: {:error, :enoent})

    assert {:error, {:setup_failed, :enoent, pid}} = BenchHarness.run(armed(dir))
    refute Process.alive?(pid)
    assert FakeUART.global_log().writes == []
  end

  test "a failed session open aborts the pending transmitter without a write", %{dir: dir} do
    FakeUART.configure(script: [{:bytes, BenchCheck.bench_payload()}])

    assert {:ok, result} =
             BenchHarness.run(armed(dir, transport: ScmRecorder.FakeOpenFailTransport))

    assert result.verdict == :fail
    assert result.transmitter == :aborted
    assert FakeUART.global_log().writes == []
    assert {:transmitter_completed, false} in result.checks
  end

  test "clean success: ready-synced write, 548 exact bytes, matching hashes", %{dir: dir} do
    payload = BenchCheck.bench_payload()
    FakeUART.configure(script: [{:bytes, payload}])

    assert {:ok, result} = BenchHarness.run(armed(dir))
    assert result.verdict == :pass
    assert result.transmitter == :completed
    assert result.raw == payload
    assert byte_size(result.raw) == 548
    assert FakeUART.global_log().writes == [payload]
    assert {:ok, summary} = result.session
    assert summary.closed
    assert summary.stop_reason == "duration_limit"
    assert summary.gaps == 0 and summary.losses == 0
    assert Enum.all?(result.checks, &elem(&1, 1))
  end

  test "exact bytes followed by a crash is a FAIL, not a pass", %{dir: dir} do
    payload = BenchCheck.bench_payload()
    FakeUART.configure(script: [{:bytes, payload}, {:raise, "boom after exact bytes"}])

    assert {:ok, result} = BenchHarness.run(armed(dir))
    assert result.verdict == :fail
    assert result.raw == payload
    assert {:session_closed_cleanly, false} in result.checks
    assert {:exact_bytes, true} in result.checks
  end

  test "a gap (read error) is a FAIL", %{dir: dir} do
    payload = BenchCheck.bench_payload()
    FakeUART.configure(script: [{:bytes, binary_part(payload, 0, 100)}, {:error, :eio}])

    assert {:ok, result} = BenchHarness.run(armed(dir))
    assert result.verdict == :fail
    assert {:expected_byte_count, false} in result.checks
    assert {:zero_gaps_and_losses, false} in result.checks
  end

  test "a hash mismatch (corrupted byte) is a FAIL even with the right count", %{dir: dir} do
    payload = BenchCheck.bench_payload()
    <<head::binary-size(547), last>> = payload
    corrupted = head <> <<Bitwise.bxor(last, 0xFF)>>
    FakeUART.configure(script: [{:bytes, corrupted}])

    assert {:ok, result} = BenchHarness.run(armed(dir))
    assert result.verdict == :fail
    assert {:expected_byte_count, true} in result.checks
    assert {:exact_bytes, false} in result.checks
    assert {:sha256_match, false} in result.checks
  end

  test "the recorder signals readiness only after its transport is open", %{dir: dir} do
    parent = self()

    config =
      TestHelper.base_config(dir, [{:bytes, "a"}], %{
        clock: ScmRecorder.Clock.System,
        port_opts: [events: [{:bytes, "a"}], clock: nil],
        max_duration_ms: 50,
        read_timeout_ms: 10
      })
      |> Map.put(:on_ready, fn -> send(parent, :recorder_ready) end)

    assert {:ok, _summary} = ScmRecorder.Session.run(config)
    assert_received :recorder_ready
  end
end
