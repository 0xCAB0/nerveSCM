defmodule ScmRecord.FixturesTest do
  @moduledoc """
  The five supplied synthetic checks from the research package
  (fixtures/examples.json, copied verbatim from the evidence package where it
  is labelled "Synthetic application fragments and arithmetic only. Not
  captured. No link frame, no device endpoint.").

  These are application fragments and arithmetic — never on-wire frames. They
  are fed to the application decoder and the checksum module only.
  """

  use ExUnit.Case, async: true

  alias ScmRecord.Protocol.Application
  alias ScmRecord.Protocol.Link.Checksum
  alias ScmRecord.Replay

  @fixtures_path Path.expand("../fixtures/examples.json", __DIR__)

  setup_all do
    {:ok, body} = File.read(@fixtures_path)
    doc = :json.decode(body)
    [cases: doc["cases"], scope: doc["scope"]]
  end

  defp case_for(cases, id), do: Enum.find(cases, &(&1["id"] == id))

  defp decode_case(case_data) do
    {:ok, bytes} = ScmRecord.Replay.Record.hex_to_bytes(case_data["hex"])

    context =
      case case_data["context"] do
        ctx when ctx in [nil, :null] -> nil
        ctx -> ctx
      end

    Application.decode(bytes, context, provenance: case_data["source"])
  end

  test "the fixture file is explicitly labelled as synthetic, not captured", %{scope: scope} do
    assert String.contains?(scope, "Synthetic")
    assert String.contains?(scope, "Not captured")
    assert String.contains?(scope, "No link frame")
  end

  test "programme-83: 83 displayed only with the documented example context" do
    doc = :json.decode(File.read!(@fixtures_path))
    case_data = case_for(doc["cases"], "programme-83")
    expected = case_data["expected"]

    decoded = decode_case(case_data)

    # The manual example 102 / 0 / 83 (938914 p. 18) under the p. 11
    # low-byte-first convention yields the derived bytes 66 00 53 00.
    assert decoded.reply_code == expected["answer_decimal"]
    assert decoded.values.specific_byte == expected["specific_byte"]
    assert decoded.values.programme_number == expected["programme_number"]
    assert decoded.quality == String.to_existing_atom(expected["quality"])
    assert decoded.byte_order == :little
    assert decoded.correlation == :correlated
    assert decoded.provenance == case_data["source"]

    assert Enum.any?(decoded.assumptions, &String.contains?(&1, "little")),
           "the word order must be recorded as an explicit assumption"
  end

  test "programme-83: end-to-end through replay and state keeps provenance" do
    {:ok, stream} =
      Replay.load_stream(Path.expand("../fixtures/stream-application.json", __DIR__))

    events = Replay.decode_events(stream)

    # Only the context-carrying example may display a value; the stream's
    # later uncorrelated reply withdraws it again, so observe the first
    # event on its own for the provenance demonstration.
    [first | _] = events
    state = ScmRecord.observe([first])

    programme = ScmRecord.State.fetch(state, :programme_number)

    assert programme.value == 83
    assert programme.quality == :illustrative
    assert programme.byte_order == :little
    assert programme.source == "938914.pdf p. 18"

    # And through the whole stream, the uncorrelated reply withdraws it.
    final = ScmRecord.observe(Replay.to_state_events(events))

    final_programme = ScmRecord.State.fetch(final, :programme_number)
    assert final_programme.quality == :unknown
    assert final_programme.value == nil
  end

  test "uncorrelated-reply: same bytes without object context are unknown, never 83" do
    doc = :json.decode(File.read!(@fixtures_path))
    case_data = case_for(doc["cases"], "uncorrelated-reply")

    decoded = decode_case(case_data)

    assert decoded.quality == :unknown_context
    assert decoded.correlation == :uncorrelated
    assert decoded.values[:programme_number] == nil
    assert decoded.values == %{}

    # The earlier displayed value must not survive as current.
    {:ok, stream} =
      Replay.load_stream(Path.expand("../fixtures/stream-application.json", __DIR__))

    state_events =
      Replay.to_state_events(Replay.decode_events(stream), session: stream.session_id)

    state = ScmRecord.observe(state_events)

    programme = ScmRecord.State.fetch(state, :programme_number)

    assert programme.value == nil
    assert programme.quality == :unknown

    assert Enum.any?(programme.notes, &String.contains?(&1, "withdrawn from display")),
           "the withdrawn value must be explained, not silently kept"

    # It is preserved as last-known for review, never as current.
    last_known = ScmRecord.State.fetch_last_known(state, :programme_number)
    assert last_known.value == 83
    assert last_known.quality == :illustrative
    assert last_known.session == "synthetic-replay-1"
  end

  test "short-word: a truncated word is incomplete, never zero-padded" do
    doc = :json.decode(File.read!(@fixtures_path))
    case_data = case_for(doc["cases"], "short-word")
    expected = case_data["expected"]

    decoded = decode_case(case_data)

    assert decoded.quality == String.to_existing_atom(expected["quality"])
    assert decoded.values[:programme_number] == nil

    # The missing byte is not invented: the raw fragment is preserved as-is.
    assert decoded.raw == <<0x53>>

    assert Enum.any?(decoded.notes, fn note ->
             is_binary(note) and String.contains?(note, "not invented")
           end)
  end

  test "ambiguous-small-sum: 249 is indistinguishable under the two printed moduli" do
    doc = :json.decode(File.read!(@fixtures_path))
    case_data = case_for(doc["cases"], "ambiguous-small-sum")
    expected = case_data["expected"]

    residues = Checksum.residues(case_data["unsigned_sum"])

    assert residues.mod_250 == expected["modulo_250"]
    assert residues.mod_256 == expected["modulo_256"]
    assert Checksum.distinguishing?(residues) == expected["distinguishes"]

    # Neither hypothesis is selected by the smaller sum: a byte string whose
    # byte sum is 249 passes both printed rules at once.
    verdict = Checksum.verdict(residues.mod_250, sum_to_bytes(case_data["unsigned_sum"]))
    assert verdict.pass_mod_250
    assert verdict.pass_mod_256
  end

  test "distinct-residues: 261 gives 11 versus 5; arithmetic only, no frame validated" do
    doc = :json.decode(File.read!(@fixtures_path))
    case_data = case_for(doc["cases"], "distinct-residues")
    expected = case_data["expected"]

    residues = Checksum.residues(case_data["unsigned_sum"])

    assert residues.mod_250 == expected["modulo_250"]
    assert residues.mod_256 == expected["modulo_256"]
    assert Checksum.distinguishing?(residues) == expected["distinguishes"]

    # The two printed rules disagree here; each matches only its own residue.
    sum_bytes = sum_to_bytes(case_data["unsigned_sum"])

    verdict_250 = Checksum.verdict(expected["modulo_250"], sum_bytes)
    assert verdict_250.pass_mod_250
    refute verdict_250.pass_mod_256

    verdict_256 = Checksum.verdict(expected["modulo_256"], sum_bytes)
    refute verdict_256.pass_mod_250
    assert verdict_256.pass_mod_256
  end

  # A byte string with the given unsigned byte sum, for arithmetic checks.
  defp sum_to_bytes(sum) when sum in 0..255, do: <<sum>>
  defp sum_to_bytes(sum) when sum > 255, do: <<255, sum - 255>>
end
