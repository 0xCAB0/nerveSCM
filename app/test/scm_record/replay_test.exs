defmodule ScmRecord.ReplayTest.TmpJson do
  @moduledoc "Minimal JSON encoding for temporary error-path fixtures; the project deliberately has no dependencies."

  def encode(%{} = map) do
    "{" <> Enum.map_join(map, ",", fn {k, v} -> ~s("#{k}":) <> encode(v) end) <> "}"
  end

  def encode(list) when is_list(list), do: "[" <> Enum.map_join(list, ",", &encode/1) <> "]"
  def encode(t) when t in [nil, :null], do: "null"
  def encode(i) when is_integer(i), do: Integer.to_string(i)
  def encode(b) when is_boolean(b), do: to_string(b)

  def encode(s) when is_binary(s) do
    escaped = String.replace(s, "\"", "\\\"")
    "\"" <> escaped <> "\""
  end
end

defmodule ScmRecord.ReplayTest do
  @moduledoc """
  Deterministic replay ingestion and stream validation.

  Error-path fixtures are written to the system temporary directory at test
  time; the committed fixtures under test/fixtures/ are the synthetic and
  derived streams used by the acceptance demonstration.
  """

  use ExUnit.Case, async: true

  alias ScmRecord.Protocol.Link
  alias ScmRecord.ReplayTest.TmpJson
  alias ScmRecord.Replay
  alias ScmRecord.Replay.Record

  @stream_application Path.expand("../fixtures/stream-application.json", __DIR__)
  @stream_link Path.expand("../fixtures/stream-link.json", __DIR__)

  defp valid_record(fields \\ %{}) do
    Record.new(
      Map.merge(
        %{
          "source_id" => "test-record",
          "origin" => "synthetic",
          "layer" => "application",
          "direction" => "unknown",
          "hex" => "66 00 53 00"
        },
        Map.new(fields)
      )
    )
  end

  test "records preserve their original bytes exactly" do
    {:ok, record} = valid_record()
    assert record.payload == <<0x66, 0x00, 0x53, 0x00>>
    assert record.origin == :synthetic
    assert record.layer == :application
    assert record.direction == :unknown

    {:ok, record} = valid_record(%{"hex" => "66005300"})
    assert record.payload == <<0x66, 0x00, 0x53, 0x00>>
  end

  test "malformed hex is rejected, never repaired" do
    assert {:error, {:malformed_hex, "zz00"}} = valid_record(%{"hex" => "zz 00"})
    assert {:error, {:odd_hex_digit_count, 3}} = valid_record(%{"hex" => "660"})
    assert {:error, :empty_hex} = valid_record(%{"hex" => ""})
    assert {:error, :missing_payload_or_hex} = valid_record(%{"hex" => nil})
  end

  test "oversized payloads are rejected" do
    big_hex = String.duplicate("00 ", 600) |> String.trim()
    assert {:error, {:oversized_payload, 600, max}} = valid_record(%{"hex" => big_hex})
    assert max == Record.max_payload_bytes()
  end

  test "unknown enum values and invalid timestamps are rejected" do
    assert {:error, {:unknown_value, "origin", "captured"}} =
             valid_record(%{"origin" => "captured"})

    assert {:error, {:unknown_value, "direction", "sideways"}} =
             valid_record(%{"direction" => "sideways"})

    assert {:error, {:invalid_time_us, -1}} = valid_record(%{"time_us" => -1})
    assert {:error, {:missing_or_invalid, "source_id"}} = valid_record(%{"source_id" => ""})
  end

  test "a gap marker may carry no bytes at all" do
    assert {:ok, record} = valid_record(%{"gap" => true, "hex" => nil})
    assert record.gap
    assert record.payload == <<>>
  end

  test "the synthetic application stream loads and decodes deterministically" do
    {:ok, stream} = Replay.load_stream(@stream_application)

    assert stream.time_base == :none
    assert length(stream.records) == 4

    first = Replay.decode_events(stream)
    second = Replay.decode_events(stream)
    assert first == second, "replay must be deterministic"

    assert match?(
             [{:application, %Record{}, %ScmRecord.Protocol.Application.Decoded{}} | _],
             first
           )

    kinds = Enum.map(first, &elem(&1, 0))
    assert kinds == [:application, :application, :gap, :application]
  end

  test "the synthetic link stream completes a frame across a record boundary" do
    {:ok, stream} = Replay.load_stream(@stream_link)

    assert stream.time_base == :monotonic_us

    events = Replay.decode_events(stream)
    link_events = for {:link, _record, event} <- events, do: event

    assert length(link_events) == 5

    [frame, poll, eot, ack, nak] = link_events
    assert frame.kind == :frame
    assert frame.status == :complete
    assert frame.bcc.pass_mod_250

    assert poll.kind == :poll
    assert poll.poll.link_address == 0x02
    assert eot.control == :eot
    assert ack.control == :ack
    assert nak.control == :nak
  end

  test "link events never become state observations" do
    {:ok, stream} = Replay.load_stream(@stream_link)
    state_events = Replay.to_state_events(Replay.decode_events(stream))
    assert state_events == []
  end

  test "stream session identity is loaded and attached to state events" do
    {:ok, stream} = Replay.load_stream(@stream_application)

    assert stream.session_id == "synthetic-replay-1"

    state_events =
      Replay.to_state_events(Replay.decode_events(stream), session: stream.session_id)

    assert state_events != []
    assert Enum.all?(state_events, &(&1.session == "synthetic-replay-1"))
  end

  test "observe/1 passes the stream session into the reducer" do
    {:ok, _events, state} = ScmRecord.observe(@stream_application)

    {:ok, stream} = Replay.load_stream(@stream_application)
    [first | _] = Replay.decode_events(stream)

    state_one =
      [first]
      |> Replay.to_state_events(session: stream.session_id)
      |> ScmRecord.observe()

    observation = ScmRecord.State.fetch(state_one, :programme_number)
    assert observation.session == "synthetic-replay-1"
    assert state.gaps == 1
  end

  describe "stream validation errors (temporary files)" do
    setup do
      dir = Path.join(System.tmp_dir!(), "scm-record-test-#{System.unique_integer()}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)
      %{dir: dir}
    end

    defp write_stream(dir, name, doc) do
      path = Path.join(dir, name)
      File.write!(path, TmpJson.encode(doc))
      path
    end

    test "invalid JSON is rejected", %{dir: dir} do
      path = Path.join(dir, "broken.json")
      File.write!(path, "{not json")

      assert {:error, {:invalid_json, _}} = Replay.load_stream(path)
    end

    test "a document without the records envelope is rejected", %{dir: dir} do
      path = Path.join(dir, "no-envelope.json")
      File.write!(path, "{\"schema_version\": 1, \"cases\": []}")

      assert {:error, :missing_records_envelope} = Replay.load_stream(path)
    end

    test "malformed hex in a record is rejected with its index", %{dir: dir} do
      path =
        write_stream(dir, "bad-hex.json", %{
          "schema_version" => 1,
          "records" => [
            %{
              "source_id" => "ok",
              "origin" => "synthetic",
              "layer" => "application",
              "direction" => "unknown",
              "hex" => "66 00"
            },
            %{
              "source_id" => "bad",
              "origin" => "synthetic",
              "layer" => "application",
              "direction" => "unknown",
              "hex" => "zz"
            }
          ]
        })

      assert {:error, {:invalid_record, 1, {:malformed_hex, "zz"}}} = Replay.load_stream(path)
    end

    test "mixed time bases are rejected", %{dir: dir} do
      path =
        write_stream(dir, "mixed-times.json", %{
          "schema_version" => 1,
          "records" => [
            %{
              "source_id" => "timed",
              "origin" => "synthetic",
              "layer" => "application",
              "direction" => "unknown",
              "time_us" => 1000,
              "hex" => "66 00 53 00"
            },
            %{
              "source_id" => "untimed",
              "origin" => "synthetic",
              "layer" => "application",
              "direction" => "unknown",
              "hex" => "66 00 53 00"
            }
          ]
        })

      assert {:error, :mixed_time_bases} = Replay.load_stream(path)
    end

    test "non-monotonic timestamps are rejected", %{dir: dir} do
      path =
        write_stream(dir, "backwards.json", %{
          "schema_version" => 1,
          "records" => [
            %{
              "source_id" => "a",
              "origin" => "synthetic",
              "layer" => "application",
              "direction" => "unknown",
              "time_us" => 2000,
              "hex" => "66 00 53 00"
            },
            %{
              "source_id" => "b",
              "origin" => "synthetic",
              "layer" => "application",
              "direction" => "unknown",
              "time_us" => 1000,
              "hex" => "66 00 53 00"
            }
          ]
        })

      assert {:error, :non_monotonic_timestamps} = Replay.load_stream(path)
    end

    test "a length-damaged frame is never eligible even when its BCC passes", %{dir: dir} do
      # Constructed: the standard candidate frame with its declared length
      # patched from 14 to 17, and the BCC recomputed (0x7F) so the printed
      # modulo-250 hypothesis still passes. The lying length is the sole
      # defect: this is exactly the "malformed or ambiguous" case that must
      # never reach qualified observations. A clean frame follows.
      damaged_hex = "10 02 02 11 20 00 FE 54 00 00 36 00 B5 00 00 00 01 00 10 03 7F"
      good_hex = "10 02 02 0E 20 00 FE 54 00 00 36 00 B5 00 00 00 01 00 10 03 7C"

      path =
        write_stream(dir, "damaged-frame.json", %{
          "schema_version" => 1,
          "session" => "damaged-replay",
          "records" => [
            %{
              "source_id" => "synthetic-corrupted-length-frame",
              "origin" => "synthetic",
              "layer" => "link",
              "direction" => "pc_to_cnc",
              "time_us" => 1000,
              "hex" => damaged_hex,
              "source" =>
                "constructed: declared length patched to 17 (actual body 14), BCC 0x7F " <>
                  "recomputed for the modulo-250 hypothesis so the length is the only defect"
            },
            %{
              "source_id" => "synthetic-clean-frame",
              "origin" => "synthetic",
              "layer" => "link",
              "direction" => "pc_to_cnc",
              "time_us" => 2000,
              "hex" => good_hex,
              "source" => "constructed clean frame, candidate framing per 938880.pdf pp. 40-42"
            }
          ]
        })

      {:ok, stream} = Replay.load_stream(path)
      events = Replay.decode_events(stream)

      frames = for {:link, _record, event} <- events, event.kind == :frame, do: event
      assert length(frames) == 2

      [damaged, good] = frames

      # The damaged frame is closed and its BCC passes one printed hypothesis
      # — but the declared length betrays it, so it is never eligible.
      assert damaged.status == :length_mismatch
      assert damaged.bcc.pass_mod_250
      refute damaged.bcc.pass_mod_256
      refute Link.frame_eligible?(damaged)

      # The clean frame that follows is closed and passes modulo 250, but it
      # was recovered after damage in the same capture segment: it carries
      # recovery provenance and stays out of qualified observations until
      # independently corroborated (R2).
      assert good.status == :complete
      assert good.recovery_tainted
      assert {:recovery_tainted, true} in good.detail
      refute Link.frame_eligible?(good)

      # And nothing from the link layer reaches qualified observations either
      # way, in this sprint or through the eligibility gate.
      assert Replay.to_state_events(events, session: stream.session_id) == []
    end
  end
end
