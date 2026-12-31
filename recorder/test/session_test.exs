defmodule ScmRecorder.SessionTest do
  use ExUnit.Case, async: false

  alias ScmRecorder.{FakeClock, Session, TestHelper}

  setup do
    {:ok, _} = FakeClock.start_link()
    dir = TestHelper.tmp_dir()

    on_exit(fn ->
      FakeClock.stop()
      File.rm_rf(dir)
    end)

    {:ok, dir: dir}
  end

  test "preserves exact bytes, monotonic time_us and separate UTC", %{dir: dir} do
    ramp = for i <- 0..255, into: <<>>, do: <<i>>
    events = [{:bytes, ramp}, {:bytes, <<0, 255, 0, 255>>}]

    assert {:ok, summary} =
             Session.run(TestHelper.base_config(dir, events, %{max_duration_ms: 5}))

    assert summary.stop_reason == "duration_limit"
    assert summary.closed
    assert summary.raw_bytes == 260

    assert File.read!(Path.join(dir, "raw.bin")) == ramp <> <<0, 255, 0, 255>>

    export = TestHelper.read_json(dir, "export.json")
    assert export["schema_version"] == 1
    assert export["session"] == "test-cap"
    assert length(export["records"]) == 2

    [first, second] = export["records"]
    assert TestHelper.decode_hex(first["hex"]) == ramp
    assert TestHelper.decode_hex(second["hex"]) == <<0, 255, 0, 255>>
    assert first["time_us"] == 1000
    assert second["time_us"] == 2000
    assert first["origin"] == "recorded"
    assert first["direction"] == "unknown"
    assert first["time_basis"] == "measured"

    # UTC lives in the receive log, never in time_us (which is elapsed µs).
    log =
      Path.join(dir, "receive-log.jsonl")
      |> File.read!()
      |> String.split("\n", trim: true)
      |> Enum.map(&:json.decode/1)

    chunks = Enum.filter(log, &(&1["event"] == "chunk"))
    assert length(chunks) == 2
    assert Enum.map(chunks, & &1["mono_us"]) == [1000, 2000]
    assert Enum.all?(chunks, &String.starts_with?(&1["utc"], "1970-01-01T00:00:00"))

    manifest = TestHelper.read_json(dir, "capture.manifest.json")
    assert manifest["raw_source"]["bytes"] == 260
    assert manifest["raw_source"]["sha256"] == summary.raw_sha256
    assert manifest["timebase"]["kind"] == "monotonic"
    assert manifest["line_settings"]["measured"] == %{}
    assert manifest["line_settings"]["software_reported"] == %{}
    assert manifest["line_settings"]["configured"]["baud"] in [nil, :null]
    assert manifest["closed"] == true

    spans = manifest["evidence"]["spans"]
    assert Enum.map(spans, & &1["raw_offset"]) == [0, 256]
    assert Enum.map(spans, & &1["raw_bytes"]) == [256, 4]
    assert Enum.map(spans, & &1["time_us"]) == [1000, 2000]
    assert manifest["evidence"]["container"] == %{"header_bytes" => 0, "trailer_bytes" => 0}
  end

  test "chunks larger than 512 bytes are split without losing bytes", %{dir: dir} do
    bytes = :binary.copy(<<0xAB>>, 1200)
    events = [{:bytes, bytes}]

    assert {:ok, summary} =
             Session.run(TestHelper.base_config(dir, events, %{max_duration_ms: 3}))

    assert File.read!(Path.join(dir, "raw.bin")) == bytes
    assert summary.records == 3

    export = TestHelper.read_json(dir, "export.json")
    sizes = Enum.map(export["records"], &byte_size(TestHelper.decode_hex(&1["hex"])))
    assert sizes == [512, 512, 176]
    assert Enum.map(export["records"], & &1["time_us"]) == [1000, 1000, 1000]

    manifest = TestHelper.read_json(dir, "capture.manifest.json")
    spans = manifest["evidence"]["spans"]
    assert Enum.map(spans, & &1["raw_offset"]) == [0, 512, 1024]
  end

  test "a read error becomes a zero-byte loss and stops the session", %{dir: dir} do
    events = [{:bytes, "AB"}, {:error, :eio}, {:bytes, "CD"}]

    assert {:ok, summary} =
             Session.run(TestHelper.base_config(dir, events, %{max_duration_ms: 10}))

    assert summary.stop_reason == "read_error::eio"
    assert summary.closed
    assert summary.gaps == 1
    assert summary.losses == 1
    # Bytes after the discontinuity are never read; nothing is invented.
    assert File.read!(Path.join(dir, "raw.bin")) == "AB"

    export = TestHelper.read_json(dir, "export.json")
    assert length(export["records"]) == 2
    [data, gap] = export["records"]
    assert data["source_id"] == "r-000001"
    assert gap["gap"] == true
    assert gap["direction"] == "unknown"
    assert gap["context"]["loss_ref"] == "loss-000001"
    refute Map.has_key?(gap, "hex")

    manifest = TestHelper.read_json(dir, "capture.manifest.json")

    assert manifest["evidence"]["losses"] == [
             %{
               "id" => "loss-000001",
               "raw_offset" => 2,
               "raw_bytes" => 0,
               "uncertain_after_bytes" => 0
             }
           ]
  end

  test "a transport crash preserves the partial recording, marked unfinished", %{dir: dir} do
    events = [{:bytes, "AB"}, {:raise, "synthetic boom"}]

    assert {:ok, summary} =
             Session.run(TestHelper.base_config(dir, events, %{max_duration_ms: 10}))

    refute summary.closed
    assert summary.stop_reason =~ "crash"
    assert File.read!(Path.join(dir, "raw.bin")) == "AB"

    manifest = TestHelper.read_json(dir, "capture.manifest.json")
    assert manifest["closed"] == false
    assert manifest["stop_reason"] =~ "crash"
  end

  test "an open failure fails closed and is recorded", %{dir: dir} do
    config =
      TestHelper.base_config(dir, [], %{
        transport: ScmRecorder.OpenFailTransport,
        port_opts: [],
        max_duration_ms: 5
      })

    assert {:ok, summary} = Session.run(config)
    refute summary.closed
    assert summary.stop_reason == "open_error::enoent"
    assert summary.raw_bytes == 0
    assert File.read!(Path.join(dir, "raw.bin")) == <<>>
    assert TestHelper.read_json(dir, "capture.manifest.json")["closed"] == false
  end

  test "the size bound stops further reads without truncating a chunk", %{dir: dir} do
    events = [{:bytes, :binary.copy("x", 20)}, {:bytes, "more"}]

    assert {:ok, summary} = Session.run(TestHelper.base_config(dir, events, %{max_raw_bytes: 10}))
    assert summary.stop_reason == "size_limit"
    assert File.read!(Path.join(dir, "raw.bin")) == :binary.copy("x", 20)
  end

  test "the record bound stops the session", %{dir: dir} do
    events = [{:bytes, "a"}, {:bytes, "b"}, {:bytes, "c"}]

    assert {:ok, summary} = Session.run(TestHelper.base_config(dir, events, %{max_records: 2}))
    assert summary.stop_reason == "record_limit"
    assert summary.records == 2
    assert File.read!(Path.join(dir, "raw.bin")) == "ab"
  end

  test "the export budget stops the session before the importer bound", %{dir: dir} do
    events = [{:bytes, "a"}, {:bytes, "b"}]

    assert {:ok, summary} =
             Session.run(TestHelper.base_config(dir, events, %{export_budget_bytes: 450}))

    assert summary.stop_reason == "export_budget"
    assert File.read!(Path.join(dir, "raw.bin")) == "a"
  end

  test "an empty script ends on the duration bound with an empty export", %{dir: dir} do
    assert {:ok, summary} = Session.run(TestHelper.base_config(dir, [], %{max_duration_ms: 3}))
    assert summary.stop_reason == "duration_limit"
    assert summary.raw_bytes == 0
    assert TestHelper.read_json(dir, "export.json")["records"] == []
  end

  test "a non-empty output directory is refused (evidence is never overwritten)", %{dir: dir} do
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "existing"), "x")

    assert {:error, :out_dir_not_empty} = Session.run(TestHelper.base_config(dir, []))
  end

  test "an unknown device serial fails closed before any directory is created", %{dir: dir} do
    config = TestHelper.base_config(dir, [], %{expected_identity: %{serial_number: "NOPE"}})
    assert {:error, {:no_device_with_serial, "NOPE"}} = Session.run(config)
    refute File.exists?(dir)
  end

  test "identical scripted input produces byte-identical output", %{dir: dir} do
    events = [{:bytes, <<1, 2, 3>>}, {:error, :eio}]
    dir2 = TestHelper.tmp_dir()
    on_exit(fn -> File.rm_rf(dir2) end)

    assert {:ok, first} = Session.run(TestHelper.base_config(dir, events, %{max_duration_ms: 5}))
    FakeClock.stop()
    {:ok, _} = FakeClock.start_link()

    assert {:ok, second} =
             Session.run(TestHelper.base_config(dir2, events, %{max_duration_ms: 5}))

    assert first.raw_sha256 == second.raw_sha256
    assert first.export_sha256 == second.export_sha256
    assert File.read!(Path.join(dir, "export.json")) == File.read!(Path.join(dir2, "export.json"))

    assert File.read!(Path.join(dir, "capture.manifest.json")) ==
             File.read!(Path.join(dir2, "capture.manifest.json"))
  end

  # --- D37 regressions: provenance and storage-error handling ---------------

  test "the default session provenance is bench-only", %{dir: dir} do
    config =
      TestHelper.base_config(dir, [{:bytes, "a"}], %{max_duration_ms: 3})
      |> Map.drop([:scope, :source_label])

    assert {:ok, _summary} = Session.run(config)
    manifest = TestHelper.read_json(dir, "capture.manifest.json")
    assert manifest["scope"] == "bench-recording"

    export = TestHelper.read_json(dir, "export.json")
    assert hd(export["records"])["source"] =~ "DB9 disconnected from CNC"
  end

  test "an approved plan reference is recorded in acquisition provenance", %{dir: dir} do
    config =
      TestHelper.base_config(dir, [{:bytes, "a"}], %{
        max_duration_ms: 3,
        scope: "field-recording",
        plan_ref: "G04-test-ref"
      })

    assert {:ok, _summary} = Session.run(config)
    acquisition = TestHelper.read_json(dir, "acquisition.json")
    assert acquisition["approved_plan_ref"] == "G04-test-ref"
    assert acquisition["timebase"]["semantics"] =~ "application receive"
    assert acquisition["timebase"]["semantics"] =~ "not when they appeared on the wire"
  end

  test "an unwritable output directory is a storage error, never a success", %{dir: dir} do
    File.mkdir_p!(dir)
    File.chmod!(dir, 0o500)

    on_exit(fn ->
      File.chmod(dir, 0o700)
      File.rm_rf(dir)
    end)

    assert {:error, {:storage_error, details}} =
             Session.run(TestHelper.base_config(dir, [{:bytes, "a"}], %{max_duration_ms: 3}))

    assert [{:open, {_path, :eacces}}] = details
  end

  test "a failed export write preserves evidence and reports a storage error", %{dir: dir} do
    # Mid-session, make export.json unwritable (a directory in its place).
    sabotage = fn -> File.mkdir_p!(Path.join(dir, "export.json")) end
    events = [{:bytes, "AB"}, {:side_effect, sabotage}]

    assert {:error, {:storage_error, details}} =
             Session.run(TestHelper.base_config(dir, events, %{max_duration_ms: 5}))

    assert Enum.any?(details, &match?({:write, _}, &1))
    # The raw evidence is preserved exactly.
    assert File.read!(Path.join(dir, "raw.bin")) == "AB"
    # The manifest exists but is marked unfinished — never a closed capture.
    manifest = TestHelper.read_json(dir, "capture.manifest.json")
    assert manifest["closed"] == false
    assert manifest["stop_reason"] =~ "storage_error"
    acquisition = TestHelper.read_json(dir, "acquisition.json")
    assert acquisition["closed"] == false
    assert acquisition["status"] == "storage_error"
  end
end
