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

  describe "R1 capture segmentation (temporary files)" do
    setup do
      dir = Path.join(System.tmp_dir!(), "scm-record-test-#{System.unique_integer()}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)
      %{dir: dir}
    end

    # The two halves of the committed stream-link synthetic frame.
    @part1 "10 02 02 0E 20 00 FE 54 00 00"
    @part2 "36 00 B5 00 00 00 01 00 10 03 7C"
    @whole "10 02 02 0E 20 00 FE 54 00 00 36 00 B5 00 00 00 01 00 10 03 7C"

    defp link_record(id, hex, direction, time_us) do
      %{
        "source_id" => id,
        "origin" => "synthetic",
        "layer" => "link",
        "direction" => direction,
        "time_us" => time_us,
        "hex" => hex,
        "source" => "constructed for the R1 gap-segmentation regression"
      }
    end

    defp gap_record(id, direction, time_us) do
      %{
        "source_id" => id,
        "origin" => "synthetic",
        "layer" => "link",
        "direction" => direction,
        "time_us" => time_us,
        "gap" => true,
        "source" => "constructed recording-gap marker"
      }
    end

    defp decode_records(dir, records) do
      path =
        Path.join(dir, "r1-#{System.unique_integer([:positive])}.json")
        |> tap(fn p ->
          File.write!(p, TmpJson.encode(%{"schema_version" => 1, "records" => records}))
        end)

      {:ok, stream} = Replay.load_stream(path)
      Replay.decode_events(stream)
    end

    test "a gap between frame halves never bridges into a complete frame", %{dir: dir} do
      events =
        decode_records(dir, [
          link_record("part-1", @part1, "pc_to_cnc", 1000),
          gap_record("gap-1", "pc_to_cnc", 1500),
          link_record("part-2", @part2, "pc_to_cnc", 2000)
        ])

      link_events = for {:link, _record, event} <- events, do: event

      # No constructed frame may span the gap.
      refute Enum.any?(link_events, &(&1.kind == :frame))

      # The pre-gap buffer is finalized as incomplete/discontinuous, with
      # its raw bytes and segment-relative offsets preserved.
      incomplete = Enum.find(link_events, &(&1.kind == :incomplete))
      assert incomplete != nil
      assert incomplete.raw == ScmRecord.Replay.Record.hex_to_bytes(@part1) |> elem(1)
      assert {incomplete.offset_start, incomplete.offset_end} == {0, 10}
      assert :capture_gap_boundary in incomplete.detail
      assert {:gap_record_id, "gap-1"} in incomplete.detail

      # The finalized event is attributed to the record that fed the buffer,
      # and the gap marker itself is still surfaced for state invalidation.
      {:link, fed_record, _} =
        Enum.find(events, fn
          {:link, _r, e} -> e.kind == :incomplete
          _ -> false
        end)

      assert fed_record.source_id == "part-1"
      assert Enum.any?(events, &match?({:gap, %Record{source_id: "gap-1"}}, &1))

      # Post-gap bytes start a new segment and stay fully visible: every
      # byte of part-2 is covered by noise/malformed events, none repaired.
      post_gap =
        events
        |> Enum.drop_while(fn
          {:gap, _} -> false
          _ -> true
        end)
        |> Enum.flat_map(fn
          {:link, _r, e} -> [e.raw]
          _ -> []
        end)
        |> IO.iodata_to_binary()

      assert post_gap == ScmRecord.Replay.Record.hex_to_bytes(@part2) |> elem(1)
    end

    test "an unknown-scope gap finalizes every active direction", %{dir: dir} do
      events =
        decode_records(dir, [
          link_record("pc-part", @part1, "pc_to_cnc", 1000),
          link_record("cnc-part", @part1, "cnc_to_pc", 1100),
          gap_record("gap-unknown", "unknown", 1500)
        ])

      incompletes =
        for {:link, _r, e} <- events, e.kind == :incomplete do
          e
        end

      assert length(incompletes) == 2
      assert Enum.map(incompletes, & &1.direction) |> Enum.sort() == [:cnc_to_pc, :pc_to_cnc]
      assert Enum.all?(incompletes, &(:capture_gap_boundary in &1.detail))
    end

    test "a known-direction gap leaves the other channel's segment intact", %{dir: dir} do
      events =
        decode_records(dir, [
          link_record("pc-part", @part1, "pc_to_cnc", 1000),
          gap_record("gap-pc", "pc_to_cnc", 1500),
          link_record("cnc-whole", @whole, "cnc_to_pc", 2000)
        ])

      # The unaffected channel still completes its frame in its own segment.
      frame =
        Enum.find(events, fn
          {:link, _r, e} -> e.kind == :frame
          _ -> false
        end)

      assert frame != nil
      {:link, _r, frame_event} = frame
      assert frame_event.direction == :cnc_to_pc
      assert frame_event.status == :complete
      refute frame_event.recovery_tainted

      # The gapped channel's buffer was finalized, not bridged.
      incomplete =
        Enum.find(events, fn
          {:link, _r, e} -> e.kind == :incomplete
          _ -> false
        end)

      assert incomplete != nil
      {:link, _r, incomplete_event} = incomplete
      assert incomplete_event.direction == :pc_to_cnc
      assert :capture_gap_boundary in incomplete_event.detail
    end

    test "unknown-direction link records are never concatenated across records", %{dir: dir} do
      events =
        decode_records(dir, [
          link_record("unknown-1", @part1, "unknown", 1000),
          link_record("unknown-2", @part2, "unknown", 2000)
        ])

      link_events = for {:link, _r, e} <- events, do: e

      # Continuity between unknown-direction records cannot be established:
      # no frame may be built from bytes of two different records.
      refute Enum.any?(link_events, &(&1.kind == :frame))

      incomplete = Enum.find(link_events, &(&1.kind == :incomplete))
      assert incomplete != nil
      assert incomplete.raw == ScmRecord.Replay.Record.hex_to_bytes(@part1) |> elem(1)
    end

    test "without a gap the same halves still complete across the record boundary", %{dir: dir} do
      events =
        decode_records(dir, [
          link_record("part-1", @part1, "pc_to_cnc", 1000),
          link_record("part-2", @part2, "pc_to_cnc", 2000)
        ])

      frame =
        Enum.find(events, fn
          {:link, _r, e} -> e.kind == :frame
          _ -> false
        end)

      assert frame != nil
      {:link, _r, frame_event} = frame
      assert frame_event.status == :complete
      assert frame_event.bcc.pass_mod_250
    end
  end

  describe "V8 recorded loss scope (temporary files)" do
    # Follow-up review of 1d5a01c: a recorded gap's directional claim is
    # unproven (the loss schema has no channel contract), so it must break
    # every active parser, never only the named one. Synthetic fixtures keep
    # the R1 direction-specific semantics above.
    setup do
      dir = Path.join(System.tmp_dir!(), "scm-v8-test-#{System.unique_integer()}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)
      %{dir: dir}
    end

    @v8_part1 "10 02 02 0E 20 00 FE 54 00 00"
    @v8_part2 "36 00 B5 00 00 00 01 00 10 03 7C"

    defp recorded_link(id, hex, direction, time_us) do
      %{
        "source_id" => id,
        "origin" => "recorded",
        "layer" => "link",
        "direction" => direction,
        "direction_basis" => "measured",
        "time_us" => time_us,
        "time_basis" => "measured",
        "hex" => hex,
        "source" => "synthetic test construction for the V8 regression"
      }
    end

    defp recorded_gap(id, direction, time_us) do
      %{
        "source_id" => id,
        "origin" => "recorded",
        "layer" => "link",
        "direction" => direction,
        "direction_basis" => "measured",
        "time_us" => time_us,
        "time_basis" => "measured",
        "gap" => true,
        "context" => %{"loss_ref" => "loss-1"},
        "source" => "synthetic test construction: recorder loss marker"
      }
    end

    defp decode_recorded(dir, records) do
      path = Path.join(dir, "v8-#{System.unique_integer([:positive])}.json")

      File.write!(
        path,
        TmpJson.encode(%{
          "schema_version" => 1,
          "session" => "v8-session",
          "records" => records
        })
      )

      {:ok, stream} = Replay.load_stream(path)
      Replay.decode_events(stream)
    end

    test "a recorded gap closes every parser even when it claims a direction", %{dir: dir} do
      # The loss is falsely attributed to cnc_to_pc; the split frame is
      # pc_to_cnc. No eligible frame may cross the uncertain boundary.
      events =
        decode_recorded(dir, [
          recorded_link("part-1", @v8_part1, "pc_to_cnc", 1000),
          recorded_gap("gap-1", "cnc_to_pc", 1500),
          recorded_link("part-2", @v8_part2, "pc_to_cnc", 2000)
        ])

      link_events = for {:link, _r, e} <- events, do: e
      refute Enum.any?(link_events, &(&1.kind == :frame))

      incomplete = Enum.find(link_events, &(&1.kind == :incomplete))
      assert incomplete != nil
      assert incomplete.direction == :pc_to_cnc
      assert :capture_gap_boundary in incomplete.detail
      assert {:gap_record_id, "gap-1"} in incomplete.detail
    end

    test "a recorded directional gap finalizes every active direction", %{dir: dir} do
      events =
        decode_recorded(dir, [
          recorded_link("pc-part", @v8_part1, "pc_to_cnc", 1000),
          recorded_link("cnc-part", @v8_part1, "cnc_to_pc", 1100),
          recorded_gap("gap-pc", "pc_to_cnc", 1500)
        ])

      incompletes = for {:link, _r, e} <- events, e.kind == :incomplete, do: e
      assert length(incompletes) == 2
      assert Enum.map(incompletes, & &1.direction) |> Enum.sort() == [:cnc_to_pc, :pc_to_cnc]
      assert Enum.all?(incompletes, &(:capture_gap_boundary in &1.detail))
    end
  end

  describe "R4 strict import contract (temporary files)" do
    setup do
      dir = Path.join(System.tmp_dir!(), "scm-record-test-#{System.unique_integer()}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)
      %{dir: dir}
    end

    defp r4_write(dir, doc) do
      path = Path.join(dir, "r4-#{System.unique_integer([:positive])}.json")
      File.write!(path, TmpJson.encode(doc))
      path
    end

    defp r4_record(fields \\ %{}) do
      Map.merge(
        %{
          "source_id" => "rec-1",
          "origin" => "synthetic",
          "layer" => "application",
          "direction" => "unknown",
          "hex" => "66 00 53 00"
        },
        Map.new(fields)
      )
    end

    defp r4_stream(records, extra \\ %{}) do
      Map.merge(%{"schema_version" => 1, "records" => records}, Map.new(extra))
    end

    test "a non-map record is rejected with an actionable error, not a crash", %{dir: dir} do
      path = r4_write(dir, r4_stream(["not a map"]))
      assert {:error, {:invalid_record, 0, :record_must_be_a_map}} = Replay.load_stream(path)
    end

    test "a non-map document is rejected", %{dir: dir} do
      path = Path.join(dir, "list.json")
      File.write!(path, "[1, 2, 3]")
      assert {:error, :missing_records_envelope} = Replay.load_stream(path)
    end

    test "only schema version 1 is accepted", %{dir: dir} do
      path = r4_write(dir, %{"schema_version" => 2, "records" => []})
      assert {:error, {:unsupported_schema_version, 2}} = Replay.load_stream(path)

      path = r4_write(dir, %{"schema_version" => "1", "records" => []})
      assert {:error, {:unsupported_schema_version, "1"}} = Replay.load_stream(path)

      path = r4_write(dir, %{"records" => []})
      assert {:error, :missing_records_envelope} = Replay.load_stream(path)
    end

    test "duplicate source ids are rejected", %{dir: dir} do
      path = r4_write(dir, r4_stream([r4_record(), r4_record(%{"hex" => "66 00"})]))
      assert {:error, {:duplicate_source_id, "rec-1"}} = Replay.load_stream(path)
    end

    test "a gap marker carrying payload is rejected, never silently ignored", %{dir: dir} do
      path = r4_write(dir, r4_stream([r4_record(%{"gap" => true, "hex" => "66 00"})]))

      assert {:error, {:invalid_record, 0, :gap_marker_carries_payload}} =
               Replay.load_stream(path)
    end

    test "a non-boolean gap flag is rejected", %{dir: dir} do
      path = r4_write(dir, r4_stream([r4_record(%{"gap" => "yes"})]))
      assert {:error, {:invalid_record, 0, {:invalid_gap, "yes"}}} = Replay.load_stream(path)
    end

    test "oversized files are rejected before loading", %{dir: dir} do
      path = Path.join(dir, "big.json")
      File.write!(path, :binary.copy(<<?x>>, Replay.max_stream_bytes() + 1))

      assert {:error, {:oversized_stream, size, max}} = Replay.load_stream(path)
      assert size == Replay.max_stream_bytes() + 1
      assert max == Replay.max_stream_bytes()
    end

    test "record counts are bounded", %{dir: dir} do
      records =
        for i <- 1..(Replay.max_records() + 1) do
          r4_record(%{"source_id" => "rec-#{i}"})
        end

      path = r4_write(dir, r4_stream(records))

      assert {:error, {:too_many_records, n, max}} = Replay.load_stream(path)
      assert n == Replay.max_records() + 1
      assert max == Replay.max_records()
    end

    test "hex payload bounds are enforced before conversion; leading zeros survive" do
      # 100_000 hex digits would be a 50_000-byte payload: rejected on the
      # digit count, before any integer conversion happens.
      huge = String.duplicate("ab", 50_000)
      assert {:error, {:oversized_payload, 50_000, 512}} = Record.hex_to_bytes(huge)

      assert {:ok, <<0x00, 0x01, 0x00, 0xFF>>} = Record.hex_to_bytes("00 01 00 ff")
    end

    test "invalid provenance and session metadata are rejected", %{dir: dir} do
      path = r4_write(dir, r4_stream([r4_record(%{"source" => 5})]))
      assert {:error, {:invalid_record, 0, {:invalid_source, 5}}} = Replay.load_stream(path)

      path = r4_write(dir, r4_stream([r4_record()], %{"session" => 5}))
      assert {:error, {:invalid_session, 5}} = Replay.load_stream(path)

      path = r4_write(dir, r4_stream([r4_record()], %{"label" => 5}))
      assert {:error, {:invalid_label, 5}} = Replay.load_stream(path)
    end

    test "recorded streams require a capture session identity", %{dir: dir} do
      recorded =
        r4_record(%{
          "origin" => "recorded",
          "source" => "capture-001 raw offset 0",
          "direction" => "unknown"
        })

      path = r4_write(dir, r4_stream([recorded]))
      assert {:error, :recorded_stream_requires_session} = Replay.load_stream(path)

      path = r4_write(dir, r4_stream([recorded], %{"session" => "capture-001"}))
      assert {:ok, stream} = Replay.load_stream(path)
      assert stream.session_id == "capture-001"
    end

    test "recorded records require provenance and measured/inferred bases", %{dir: dir} do
      base = %{
        "origin" => "recorded",
        "direction" => "pc_to_cnc",
        "time_us" => 1000
      }

      # Missing provenance.
      path = r4_write(dir, r4_stream([r4_record(base)], %{"session" => "capture-001"}))

      assert {:error, {:invalid_record, 0, :recorded_record_requires_source}} =
               Replay.load_stream(path)

      with_source = Map.put(base, "source", "capture-001 raw offset 0")

      # Known direction without a basis.
      path = r4_write(dir, r4_stream([r4_record(with_source)], %{"session" => "capture-001"}))

      assert {:error, {:invalid_record, 0, {:missing_direction_basis, :pc_to_cnc}}} =
               Replay.load_stream(path)

      # Timestamp without a basis.
      path =
        r4_write(
          dir,
          r4_stream(
            [r4_record(Map.put(with_source, "direction_basis", "measured"))],
            %{"session" => "capture-001"}
          )
        )

      assert {:error, {:invalid_record, 0, :missing_time_basis}} = Replay.load_stream(path)

      # Unknown direction/time need no basis: they stay honestly unknown.
      unknown =
        with_source
        |> Map.put("direction", "unknown")
        |> Map.delete("time_us")

      path = r4_write(dir, r4_stream([r4_record(unknown)], %{"session" => "capture-001"}))
      assert {:ok, stream} = Replay.load_stream(path)
      assert hd(stream.records).direction == :unknown
      assert hd(stream.records).time_us == nil

      # Fully declared recorded record loads with its bases preserved.
      complete =
        with_source
        |> Map.put("direction_basis", "measured")
        |> Map.put("time_basis", "inferred")

      path = r4_write(dir, r4_stream([r4_record(complete)], %{"session" => "capture-001"}))
      assert {:ok, stream} = Replay.load_stream(path)
      record = hd(stream.records)
      assert record.origin == :recorded
      assert record.direction_basis == :measured
      assert record.time_basis == :inferred
    end

    test "loading never modifies the original file", %{dir: dir} do
      path = r4_write(dir, r4_stream([r4_record()], %{"session" => "immutable-check"}))
      before = :crypto.hash(:sha256, File.read!(path))

      assert {:ok, _stream} = Replay.load_stream(path)
      assert {:ok, _stream} = Replay.load_stream(path)

      assert :crypto.hash(:sha256, File.read!(path)) == before
    end
  end

  describe "R5 source spans and emission order" do
    setup do
      dir = Path.join(System.tmp_dir!(), "scm-record-test-#{System.unique_integer()}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)
      %{dir: dir}
    end

    test "a frame spanning records is attributed to every contributing record" do
      {:ok, stream} = Replay.load_stream(@stream_link)
      events = Replay.decode_events(stream)

      frame =
        Enum.find(events, fn
          {:link, _r, e} -> e.kind == :frame
          _ -> false
        end)

      assert {:link, completing_record, event} = frame
      # The completing record alone is not the attribution: the span lists
      # both halves, their time range, the segment and the capture identity.
      assert completing_record.source_id == "synthetic-request-part-2"

      assert event.source_span == %{
               capture: "synthetic-link-replay-1",
               segment: 0,
               direction: :pc_to_cnc,
               offset_start: 0,
               offset_end: 21,
               record_ids: ["synthetic-request-part-1", "synthetic-request-part-2"],
               time_us_start: 1000,
               time_us_end: 2000
             }

      # A single-record event lists only its own record.
      poll =
        Enum.find(events, fn
          {:link, _r, e} -> e.kind == :poll
          _ -> false
        end)

      assert {:link, _r, poll_event} = poll
      assert poll_event.source_span.record_ids == ["synthetic-poll-and-controls"]
      assert poll_event.source_span.time_us_start == 3000
      assert poll_event.source_span.time_us_end == 3000
    end

    test "untimed streams report an unknown time range, never an invented one", %{dir: dir} do
      records = [
        link_record("part-1", @part1, "pc_to_cnc", 1000) |> Map.delete("time_us"),
        link_record("part-2", @part2, "pc_to_cnc", 2000) |> Map.delete("time_us")
      ]

      events = decode_records(dir, records)

      frame =
        Enum.find(events, fn
          {:link, _r, e} -> e.kind == :frame
          _ -> false
        end)

      assert {:link, _r, event} = frame
      assert event.source_span.time_us_start == nil
      assert event.source_span.time_us_end == nil
      assert event.source_span.record_ids == ["part-1", "part-2"]
    end

    test "post-gap events belong to a new segment in their spans", %{dir: dir} do
      events =
        decode_records(dir, [
          link_record("part-1", @part1, "pc_to_cnc", 1000),
          gap_record("gap-1", "pc_to_cnc", 1500),
          link_record("part-2", @part2, "pc_to_cnc", 2000)
        ])

      spans =
        for {:link, _r, e} <- events do
          {e.kind, e.source_span.segment, e.source_span.record_ids}
        end

      # The finalized pre-gap buffer stays in segment 0; every post-gap
      # event is in segment 1 and never lists pre-gap records.
      assert {:incomplete, 0, ["part-1"]} in spans

      post_gap = Enum.filter(spans, fn {_kind, segment, _ids} -> segment == 1 end)
      assert post_gap != []
      assert Enum.all?(post_gap, fn {_kind, _seg, ids} -> ids == ["part-2"] end)
    end

    test "trailing end-of-stream events follow capture position, not direction order", %{dir: dir} do
      # The pc_to_cnc partial comes first in the file; alphabetically
      # cnc_to_pc would sort first. Trailing events must follow the file
      # position of their last contributing record.
      events =
        decode_records(dir, [
          link_record("pc-first", @part1, "pc_to_cnc", 1000),
          link_record("cnc-second", @part1, "cnc_to_pc", 2000)
        ])

      trailing = Enum.filter(events, fn {:link, _r, e} -> e.kind == :incomplete end)

      assert [
               {:link, %Record{source_id: "pc-first"}, pc_event},
               {:link, %Record{source_id: "cnc-second"}, cnc_event}
             ] = trailing

      assert pc_event.source_span.record_ids == ["pc-first"]
      assert cnc_event.source_span.record_ids == ["cnc-second"]
    end
  end

  describe "R6 evidence gates end-to-end (temporary files)" do
    setup do
      dir = Path.join(System.tmp_dir!(), "scm-record-test-#{System.unique_integer()}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)
      %{dir: dir}
    end

    @example_context %{
      "family_decimal" => 181,
      "word_order" => "little",
      "example" => "Read current programme number"
    }

    defp r6_example_record do
      r4_record(%{
        "source_id" => "example-18",
        "origin" => "derived",
        "context" => @example_context,
        "source" => "938914.pdf p. 18"
      })
    end

    defp r6_observe(dir, records) do
      path = r4_write(dir, r4_stream(records, %{"session" => "r6-replay"}))
      {:ok, stream} = Replay.load_stream(path)
      decoded = Replay.decode_events(stream)
      state = ScmRecord.observe(decoded, session: stream.session_id)
      {decoded, state}
    end

    test "a correlated negative answer invalidates the modelled key end-to-end", %{dir: dir} do
      {_decoded, state} =
        r6_observe(dir, [
          r6_example_record(),
          r4_record(%{
            "source_id" => "negative-1",
            "hex" => "FD",
            "context" => @example_context,
            "source" => "constructed negative answer to the p. 18 example request"
          })
        ])

      observation = ScmRecord.State.fetch(state, :programme_number)
      assert observation.quality == :unknown
      assert observation.value == nil
      assert Enum.any?(observation.notes, &String.contains?(&1, "negative answer"))
      assert observation.session == "r6-replay"

      # The earlier illustrative 83 survives only as last-known.
      assert ScmRecord.State.fetch_last_known(state, :programme_number).value == 83
    end

    test "an uncorrelated negative answer withdraws the session's displayed values", %{dir: dir} do
      {_decoded, state} =
        r6_observe(dir, [
          r6_example_record(),
          r4_record(%{"source_id" => "negative-2", "hex" => "FD"})
        ])

      observation = ScmRecord.State.fetch(state, :programme_number)
      assert observation.quality == :unknown
      assert observation.value == nil
      assert Enum.any?(observation.notes, &String.contains?(&1, "negative answer"))
    end

    test "a provisional context never displays a value end-to-end", %{dir: dir} do
      annotated = Map.delete(@example_context, "example")

      {_decoded, state} =
        r6_observe(dir, [
          r4_record(%{
            "source_id" => "annotated-1",
            "context" => annotated,
            "source" => "constructed: context supplied without pairing evidence"
          })
        ])

      observation = ScmRecord.State.fetch(state, :programme_number)
      assert observation.quality == :unknown
      assert observation.value == nil
    end

    test "observe/2 attaches the session to events derived from decoded tuples", %{dir: dir} do
      path = r4_write(dir, r4_stream([r6_example_record()], %{"session" => "r6-session"}))
      {:ok, stream} = Replay.load_stream(path)
      decoded = Replay.decode_events(stream)

      state = ScmRecord.observe(decoded, session: "r6-session")
      assert ScmRecord.State.fetch(state, :programme_number).session == "r6-session"

      # Without the option the session stays honestly nil (anonymous fold).
      anonymous = ScmRecord.observe(decoded)
      assert ScmRecord.State.fetch(anonymous, :programme_number).session == nil
    end
  end
end
