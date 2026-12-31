defmodule ScmRecorder.BenchCheck do
  @moduledoc """
  Pure bench-loopback confirmation and pass criteria (D38). No transport,
  no device access — shared by `bench/loopback.exs`, the Livebook notebook
  and the harness so the script and the notebook cannot diverge.

  **Confirmation.** A fresh, session-specific token is generated after the
  operator has physically verified (1) the DB9 is disconnected from the CNC
  and the XP PC, and (2) a verified loopback plug (TX→RX, pins 2–3) is
  fitted. The operator types the token back; it is single-use (the caller
  clears it after one run). A software confirmation cannot verify wiring —
  it only forces a deliberate, fresh human checkpoint before any transmit.

  **Pass criteria** (all required): the transmitter completed its write;
  the session closed cleanly with the expected stop reason; exactly 548
  byte-exact bytes; independently computed SHA-256 values match; zero gaps
  and zero losses. Host admission is a separate, later check.
  """

  @expected_bytes 548
  @expected_stop "duration_limit"

  def expected_bytes, do: @expected_bytes
  def expected_stop, do: @expected_stop

  @doc "The deterministic 548-byte synthetic bench payload."
  def bench_payload do
    ramp = for i <- 0..255, into: <<>>, do: <<i>>
    :binary.copy(ramp, 2) <> "nerveSCM bench loopback (synthetic)\n"
  end

  @doc "Fresh single-use confirmation token."
  def new_token, do: Base.encode16(:crypto.strong_rand_bytes(8), case: :lower)

  @doc """
  Verifies the entered confirmation against the active token. A cleared
  (nil/empty) token is stale: no active confirmation exists.
  """
  def confirm(token, entered) do
    cond do
      not (is_binary(token) and token != "") ->
        {:error, :no_active_confirmation}

      not (is_binary(entered) and String.trim(entered) != "") ->
        {:error, :confirmation_not_entered}

      String.trim(entered) != token ->
        {:error, :confirmation_mismatch}

      true ->
        :ok
    end
  end

  @doc """
  Evaluates a completed harness run. `result` carries `:transmitter`
  (`:completed`, `:aborted`, `:timeout`, `:not_started` or `{:error, r}`),
  `:session` (the `Session.run/1` return), `:raw` (received bytes or nil)
  and `:payload` (the expected bytes). Hashes are recomputed here from the
  binaries — never trusted from the session summary. Returns
  `{:pass, checks}` or `{:fail, checks}` with every check listed.
  """
  def evaluate(result) do
    summary =
      case result.session do
        {:ok, s} -> s
        _ -> nil
      end

    raw = result.raw
    payload = result.payload

    checks = [
      {:transmitter_completed, result.transmitter == :completed},
      {:session_closed_cleanly, match?(%{closed: true, stop_reason: @expected_stop}, summary)},
      {:expected_byte_count,
       is_binary(raw) and is_binary(payload) and byte_size(payload) == @expected_bytes and
         byte_size(raw) == @expected_bytes},
      {:exact_bytes, is_binary(raw) and raw == payload},
      {:sha256_match, is_binary(raw) and is_binary(payload) and sha256(raw) == sha256(payload)},
      {:zero_gaps_and_losses, match?(%{gaps: 0, losses: 0}, summary)}
    ]

    if Enum.all?(checks, &elem(&1, 1)), do: {:pass, checks}, else: {:fail, checks}
  end

  defp sha256(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
end
