defmodule ScmRecord.CaptureQualificationTest do
  @moduledoc """
  V9 (follow-up review of 1d5a01c): admission accounts for uncertain bytes,
  but only the separate qualification path may feed recorded replay.

  `Capture.import/1` reports `excluded_record_ids` — records intersecting
  bytes declared uncertain after a loss — while preserving the full
  diagnostic stream. `Capture.Qualification.qualify/1` consumes that
  admission result and refuses to promote excluded records: each is
  replaced in place by an unknown-direction gap marker, so it can never
  become current, never serve as qualified pairing evidence, and the
  continuity across it is unknown.

  Every capture below is a **constructed synthetic test capture** written
  to the temporary directory at test time. Nothing here is real evidence.
  """

  # The approved capture root is application environment (global), so these
  # tests must not run concurrently with other suites that set it.
  use ExUnit.Case, async: false

  alias ScmRecord.Capture
  alias ScmRecord.Capture.Qualification
  alias ScmRecord.Replay
  alias ScmRecord.State

  @header <<0xAA, 0x55, 0x00, 0x02>>
  @trailer <<0xEE, 0xEE>>
  @loss <<0x01, 0x02, 0x03>>
  @request_bytes <<0x10, 0x04>>
  @reply_bytes <<0x66, 0x00, 0x53, 0x00>>
  # One eligible candidate frame split into two link records.
  @whole_frame <<0x10, 0x02, 0x02, 0x0E, 0x20, 0x00, 0xFE, 0x54, 0x00, 0x00, 0x36, 0x00, 0xB5,
                 0x00, 0x00, 0x00, 0x01, 0x00, 0x10, 0x03, 0x7C>>

  setup do
    dir = Path.join(System.tmp_dir!(), "scm-qualification-test-#{System.unique_integer()}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    previous = Application.fetch_env(:scm_record, :capture_dir)
    on_exit(fn -> restore_env(previous) end)
    Application.put_env(:scm_record, :capture_dir, dir)

    %{dir: dir}
  end

  defp restore_env({:ok, value}), do: Application.put_env(:scm_record, :capture_dir, value)
  defp restore_env(:error), do: Application.delete_env(:scm_record, :capture_dir)

  defp hex(bytes),
    do:
      bytes
      |> :binary.bin_to_list()
      |> Enum.map(&Base.encode16(<<&1>>, case: :lower))
      |> Enum.join(" ")

  defp sha(bytes), do: Base.encode16(:crypto.hash(:sha256, bytes), case: :lower)

  defp application_request(time_us) do
    %{
      "source_id" => "req-1",
      "origin" => "recorded",
      "layer" => "application",
      "direction" => "pc_to_cnc",
      "direction_basis" => "measured",
      "time_us" => time_us,
      "time_basis" => "measured",
      "hex" => hex(@request_bytes),
      "context" => %{
        "role" => "request",
        "service" => "read_object",
        "family_decimal" => 181
      },
      "source" => "synthetic test construction: recorded request"
    }
  end

  defp application_reply(time_us) do
    %{
      "source_id" => "reply-1",
      "origin" => "recorded",
      "layer" => "application",
      "direction" => "cnc_to_pc",
      "direction_basis" => "measured",
      "time_us" => time_us,
      "time_basis" => "measured",
      "hex" => hex(@reply_bytes),
      "context" => %{
        "role" => "reply",
        "family_decimal" => 181,
        "word_order" => "little",
        "request_ref" => "req-1"
      },
      "source" => "synthetic test construction: recorded reply"
    }
  end

  defp gap_marker(id, time_us, loss_ref) do
    %{
      "source_id" => id,
      "origin" => "recorded",
      "layer" => "link",
      "direction" => "unknown",
      "time_us" => time_us,
      "time_basis" => "measured",
      "gap" => true,
      "context" => %{"loss_ref" => loss_ref},
      "source" => "synthetic test construction: recorder loss marker"
    }
  end

  defp link_half(id, bytes, time_us) do
    %{
      "source_id" => id,
      "origin" => "recorded",
      "layer" => "link",
      "direction" => "pc_to_cnc",
      "direction_basis" => "measured",
      "time_us" => time_us,
      "time_basis" => "measured",
      "hex" => hex(bytes),
      "source" => "synthetic test construction: half of a split frame"
    }
  end

  defp span(id, offset, bytes, channel, time_us) do
    %{
      "record_id" => id,
      "raw_offset" => offset,
      "raw_bytes" => byte_size(bytes),
      "channel" => channel,
      "time_us" => time_us
    }
  end

  # Writes raw, export and a manifest whose evidence map binds them.
  defp build(dir, raw, records, spans, losses) do
    raw_path = Path.join(dir, "raw.bin")
    stream_path = Path.join(dir, "stream.json")
    File.write!(raw_path, raw)

    File.write!(
      stream_path,
      :json.encode(%{
        "schema_version" => 1,
        "session" => "qualification-001",
        "records" => records
      })
    )

    doc = %{
      "schema_version" => 1,
      "capture_id" => "qualification-001",
      "scope" => "SYNTHETIC TEST CONSTRUCTION — not a real capture",
      "raw_source" => %{"path" => "raw.bin", "sha256" => sha(raw), "bytes" => byte_size(raw)},
      "acquisition" => %{"tool" => "exunit-test", "version" => "1.0"},
      "line_settings" => %{"configured" => %{}, "measured" => %{}},
      "direction_mapping" => %{"pc_to_cnc" => "ch-pc", "cnc_to_pc" => "ch-cnc"},
      "evidence" => %{
        "schema" => "nerveSCM.evidence-map.v1",
        "kind" => "serial_bytes",
        "transform" => %{"tool" => "synthetic-exporter", "version" => "1.0.0"},
        "raw_sha256" => sha(raw),
        "derived_sha256" => sha(File.read!(stream_path)),
        "container" => %{
          "header_bytes" => byte_size(@header),
          "trailer_bytes" => byte_size(@trailer)
        },
        "spans" => spans,
        "losses" => losses
      },
      "derived_stream" => %{"path" => "stream.json", "transformation" => "synthetic export"}
    }

    manifest_path = Path.join(dir, "capture.manifest.json")
    File.write!(manifest_path, :json.encode(doc))
    manifest_path
  end

  defp observe(stream) do
    stream
    |> Replay.decode_events()
    |> ScmRecord.observe(session: stream.session_id)
  end

  test "an excluded reply never becomes current in the qualified stream", %{dir: dir} do
    # header | request 2 | loss 3 | reply 4 | trailer; the loss declares the
    # reply's bytes uncertain.
    raw = @header <> @request_bytes <> @loss <> @reply_bytes <> @trailer
    req_offset = byte_size(@header)
    loss_offset = req_offset + byte_size(@request_bytes)
    reply_offset = loss_offset + byte_size(@loss)

    manifest =
      build(
        dir,
        raw,
        [application_request(1000), gap_marker("gap-1", 2000, "loss-1"), application_reply(3000)],
        [
          span("req-1", req_offset, @request_bytes, "ch-pc", 1000),
          span("reply-1", reply_offset, @reply_bytes, "ch-cnc", 3000)
        ],
        [
          %{
            "id" => "loss-1",
            "raw_offset" => loss_offset,
            "raw_bytes" => byte_size(@loss),
            "uncertain_after_bytes" => byte_size(@reply_bytes)
          }
        ]
      )

    assert {:ok, imported} = Capture.import(manifest)
    assert imported.evidence.excluded_record_ids == ["reply-1"]

    # The diagnostic view is preserved — and shows the boundary V9 names:
    # the unqualified decode still consumes the uncertain reply as a record
    # (here it is uncorrelated because the loss gap precedes it, but its
    # uncertain bytes participate in replay and drive session withdrawal).
    assert Enum.any?(imported.stream.records, &(&1.source_id == "reply-1" and not &1.gap))

    assert Enum.any?(Replay.decode_events(imported.stream), fn
             {:application, record, _decoded} -> record.source_id == "reply-1"
             _ -> false
           end)

    assert {:ok, qualified} = Qualification.qualify(imported)
    assert qualified.excluded_record_ids == ["reply-1"]
    assert qualified.uncertain_bytes == byte_size(@reply_bytes)

    replaced = Enum.find(qualified.stream.records, &(&1.source_id == "reply-1"))
    assert replaced.gap
    assert replaced.direction == :unknown
    assert replaced.payload == <<>>

    events = Replay.decode_events(qualified.stream)

    refute Enum.any?(events, fn
             {:application, record, _decoded} -> record.source_id == "reply-1"
             _ -> false
           end)

    observation = State.fetch(observe(qualified.stream), :programme_number)
    assert observation.value == nil
    assert observation.quality != :decoded
  end

  test "an uncertain request followed by a clean reply never pairs", %{dir: dir} do
    # header | loss 3 | request 2 | reply 4 | trailer; the loss declares the
    # request's bytes uncertain.
    raw = @header <> @loss <> @request_bytes <> @reply_bytes <> @trailer
    loss_offset = byte_size(@header)
    req_offset = loss_offset + byte_size(@loss)
    reply_offset = req_offset + byte_size(@request_bytes)

    manifest =
      build(
        dir,
        raw,
        [gap_marker("gap-1", 1000, "loss-1"), application_request(2000), application_reply(3000)],
        [
          span("req-1", req_offset, @request_bytes, "ch-pc", 2000),
          span("reply-1", reply_offset, @reply_bytes, "ch-cnc", 3000)
        ],
        [
          %{
            "id" => "loss-1",
            "raw_offset" => loss_offset,
            "raw_bytes" => byte_size(@loss),
            "uncertain_after_bytes" => byte_size(@request_bytes)
          }
        ]
      )

    assert {:ok, imported} = Capture.import(manifest)
    assert imported.evidence.excluded_record_ids == ["req-1"]

    # Unqualified, the pair would resolve: the loss gap precedes the request.
    assert State.fetch(observe(imported.stream), :programme_number).value == 83

    assert {:ok, qualified} = Qualification.qualify(imported)

    pairings = Replay.pairings(qualified.stream)
    assert pairings["reply-1"] == {:error, {:gap_request_endpoint, "req-1"}}

    observation = State.fetch(observe(qualified.stream), :programme_number)
    assert observation.value == nil
    assert observation.quality == :unknown
  end

  test "an uncertain record contributing to a multi-record frame breaks the frame", %{dir: dir} do
    # header | partial 10 | loss 3 | frame half 1 10 | frame half 2 11 | trailer.
    # The loss declares the first frame half uncertain. The two halves are
    # adjacent (no gap between them), so the unqualified decode completes one
    # eligible frame from an uncertain record plus a clean one. Qualification
    # must break that continuity.
    <<partial::binary-size(10), _rest::binary>> = @whole_frame
    <<half1::binary-size(10), half2::binary>> = @whole_frame
    raw = @header <> partial <> @loss <> half1 <> half2 <> @trailer
    partial_offset = byte_size(@header)
    loss_offset = partial_offset + byte_size(partial)
    h1_offset = loss_offset + byte_size(@loss)
    h2_offset = h1_offset + byte_size(half1)

    manifest =
      build(
        dir,
        raw,
        [
          link_half("part-1", partial, 1000),
          gap_marker("gap-1", 2000, "loss-1"),
          link_half("part-2", half1, 3000),
          link_half("part-3", half2, 4000)
        ],
        [
          span("part-1", partial_offset, partial, "ch-pc", 1000),
          span("part-2", h1_offset, half1, "ch-pc", 3000),
          span("part-3", h2_offset, half2, "ch-pc", 4000)
        ],
        [
          %{
            "id" => "loss-1",
            "raw_offset" => loss_offset,
            "raw_bytes" => byte_size(@loss),
            "uncertain_after_bytes" => byte_size(half1)
          }
        ]
      )

    assert {:ok, imported} = Capture.import(manifest)
    assert imported.evidence.excluded_record_ids == ["part-2"]

    # Unqualified decode bridges the two halves into one complete frame even
    # though the first half's bytes are declared uncertain.
    diagnostic_frames =
      imported.stream
      |> Replay.decode_events()
      |> Enum.filter(fn
        {:link, _r, e} -> e.kind == :frame
        _ -> false
      end)

    assert diagnostic_frames != []

    assert {:ok, qualified} = Qualification.qualify(imported)
    events = Replay.decode_events(qualified.stream)
    link_events = for {:link, _r, e} <- events, do: e

    refute Enum.any?(link_events, &(&1.kind == :frame))

    incomplete = Enum.find(link_events, &(&1.kind == :incomplete))
    assert incomplete != nil
    assert :capture_gap_boundary in incomplete.detail
  end

  test "without exclusions the qualified stream is the admitted stream unchanged", %{dir: dir} do
    # The loss follows the reply, so the request/reply pair is uninterrupted.
    raw = @header <> @request_bytes <> @reply_bytes <> @loss <> @trailer
    req_offset = byte_size(@header)
    reply_offset = req_offset + byte_size(@request_bytes)
    loss_offset = reply_offset + byte_size(@reply_bytes)

    manifest =
      build(
        dir,
        raw,
        [application_request(1000), application_reply(2000), gap_marker("gap-1", 3000, "loss-1")],
        [
          span("req-1", req_offset, @request_bytes, "ch-pc", 1000),
          span("reply-1", reply_offset, @reply_bytes, "ch-cnc", 2000)
        ],
        [%{"id" => "loss-1", "raw_offset" => loss_offset, "raw_bytes" => byte_size(@loss)}]
      )

    assert {:ok, imported} = Capture.import(manifest)
    assert imported.evidence.excluded_record_ids == []

    assert {:ok, qualified} = Qualification.qualify(imported)
    assert qualified.stream == imported.stream
    assert qualified.excluded_record_ids == []
    assert qualified.uncertain_bytes == 0

    # The clean pair still resolves and displays.
    assert State.fetch(observe(qualified.stream), :programme_number).value == 83
  end

  test "qualification never promotes an excluded id to pairing evidence", %{dir: dir} do
    # Two losses: the first declares the request uncertain, the second the
    # reply. Both endpoints are excluded; nothing may resolve.
    raw = @header <> @loss <> @request_bytes <> @loss <> @reply_bytes <> @trailer
    loss1_offset = byte_size(@header)
    req_offset = loss1_offset + byte_size(@loss)
    loss2_offset = req_offset + byte_size(@request_bytes)
    reply_offset = loss2_offset + byte_size(@loss)

    manifest =
      build(
        dir,
        raw,
        [
          gap_marker("gap-1", 1000, "loss-1"),
          application_request(2000),
          gap_marker("gap-2", 2500, "loss-2"),
          application_reply(3000)
        ],
        [
          span("req-1", req_offset, @request_bytes, "ch-pc", 2000),
          span("reply-1", reply_offset, @reply_bytes, "ch-cnc", 3000)
        ],
        [
          %{
            "id" => "loss-1",
            "raw_offset" => loss1_offset,
            "raw_bytes" => byte_size(@loss),
            "uncertain_after_bytes" => byte_size(@request_bytes)
          },
          %{
            "id" => "loss-2",
            "raw_offset" => loss2_offset,
            "raw_bytes" => byte_size(@loss),
            "uncertain_after_bytes" => byte_size(@reply_bytes)
          }
        ]
      )

    assert {:ok, imported} = Capture.import(manifest)
    assert Enum.sort(imported.evidence.excluded_record_ids) == ["reply-1", "req-1"]
    # Union of [7,9) and [12,16): 2 + 4 = 6 bytes, never more than observed.
    assert imported.evidence.uncertain_bytes == 6
    assert imported.evidence.uncertain_bytes <= imported.evidence.raw_bytes

    assert {:ok, qualified} = Qualification.qualify(imported)

    for record <- qualified.stream.records,
        record.source_id in ["req-1", "reply-1"] do
      assert record.gap
      assert record.direction == :unknown
    end

    # Both endpoints are gaps now: no pairing outcome may exist for them.
    pairings = Replay.pairings(qualified.stream)
    refute Map.has_key?(pairings, "reply-1")
    refute Map.has_key?(pairings, "req-1")

    assert State.fetch(observe(qualified.stream), :programme_number).value == nil
  end
end
