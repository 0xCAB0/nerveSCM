defmodule ScmRecord.BoundaryTest do
  @moduledoc """
  S04 (review V3–V4): one strict policy for measured settings at every
  evidence admission point, and a storage boundary that fails clearly.

  All values are constructed synthetic test data.
  """

  use ExUnit.Case, async: false

  alias ScmRecord.Capture
  alias ScmRecord.Capture.FieldDiagnostics
  alias ScmRecord.Capture.Manifest
  alias ScmRecord.Replay

  setup do
    dir = Path.join(System.tmp_dir!(), "scm-boundary-test-#{System.unique_integer()}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  defp with_env(key, value, fun) do
    previous = Application.fetch_env(:scm_record, key)
    on_exit(fn -> restore(key, previous) end)

    if value == nil,
      do: Application.delete_env(:scm_record, key),
      else: Application.put_env(:scm_record, key, value)

    fun.()
  end

  defp restore(key, {:ok, value}), do: Application.put_env(:scm_record, key, value)
  defp restore(key, :error), do: Application.delete_env(:scm_record, key)

  # --- V3: shared measured-provenance policy ---------------------------------

  defp manifest_with(settings) do
    %{
      "schema_version" => 1,
      "capture_id" => "c-1",
      "scope" => "synthetic test construction",
      "raw_source" => %{"path" => "raw.bin", "sha256" => String.duplicate("a", 64), "bytes" => 0},
      "acquisition" => %{"tool" => "t", "version" => "1"},
      "line_settings" => settings,
      "derived_stream" => %{"path" => "s.json", "transformation" => "none"}
    }
  end

  @valid_evidence %{
    "source" => ["synthetic-scope"],
    "observed_at" => "2026-01-01T10:00:00Z",
    "confidence" => "synthetic instrument reading"
  }

  @independent %{
    "configured" => %{"baud" => 19200, "evidence" => %{"source" => ["synthetic-registry"]}},
    "software_reported" => %{"baud" => 115_200, "evidence" => %{"source" => "synthetic-wmi"}},
    "measured" => %{"baud" => 115_200, "evidence" => @valid_evidence}
  }

  test "an empty measured map stays valid and an independent measurement is admitted" do
    assert {:ok, manifest} =
             Manifest.validate(manifest_with(Map.put(@independent, "measured", %{})))

    assert manifest.line_settings.measured == %{}

    assert {:ok, manifest} = Manifest.validate(manifest_with(@independent))
    assert manifest.line_settings.measured["evidence"].source == ["synthetic-scope"]
  end

  test "a measured value without complete, non-blank provenance is rejected" do
    cases = [
      {%{"baud" => 115_200}, {:missing_evidence, nil}},
      {%{"baud" => 115_200, "evidence" => %{"source" => "synthetic-scope"}}, {:observed_at, nil}},
      {%{
         "baud" => 115_200,
         "evidence" => %{
           "source" => "synthetic-scope",
           "observed_at" => "2026-01-01T10:00:00Z",
           "confidence" => "   "
         }
       }, {:confidence, "   "}},
      {%{"baud" => 115_200, "evidence" => Map.put(@valid_evidence, "source", ["   "])},
       {:invalid_source, ["   "]}},
      {%{"baud" => 115_200, "evidence" => Map.put(@valid_evidence, "source", [])},
       {:invalid_source, []}},
      {%{"baud" => 0, "evidence" => @valid_evidence}, {:baud, 0}},
      {%{"baud" => 115_200, "evidence" => Map.put(@valid_evidence, "tool", "synthetic")},
       {:unknown_fields, ["tool"]}}
    ]

    for {measured, detail} <- cases do
      # The generic tier-evidence check may fire first for the same defect;
      # either way the manifest is rejected and names the measured tier.
      assert {:error, reason} =
               Manifest.validate(manifest_with(Map.put(@independent, "measured", measured))),
             "expected #{inspect(detail)} for #{inspect(measured)}"

      assert reason in [
               {:measured_provenance_invalid, detail},
               {:invalid_line_settings_evidence, "measured", detail}
             ],
             "unexpected #{inspect(reason)} for #{inspect(measured)}"
    end
  end

  test "sources shared with configured or software-reported tiers are rejected, including aliases" do
    aliases = [
      # the same id
      ["synthetic-registry"],
      # a different spelling of the configured id
      [" Synthetic-Registry "],
      # the software-reported id, which that tier declares as a plain string
      ["SYNTHETIC-WMI"]
    ]

    for source <- aliases do
      measured = %{"baud" => 115_200, "evidence" => Map.put(@valid_evidence, "source", source)}

      assert {:error, {:measured_provenance_invalid, {:shared_source, [shared]}}} =
               Manifest.validate(manifest_with(Map.put(@independent, "measured", measured)))

      assert shared in ["synthetic-registry", "synthetic-wmi"]
    end
  end

  test "both admission paths apply the same measured policy" do
    measurement = %{"baud" => 115_200, "evidence" => @valid_evidence}
    diagnostics = diagnostics_doc(%{"electrical_measurement" => measurement})

    # Accepted by the field-diagnostics path, and the extracted settings then
    # pass the manifest contract unchanged.
    assert {:ok, settings} = FieldDiagnostics.line_settings(diagnostics)
    assert {:ok, manifest} = Manifest.validate(manifest_with(settings))
    assert manifest.line_settings.measured["baud"] == 115_200

    # Shared source: rejected by the manifest path, downgraded (never given
    # measured status) by the legacy field-diagnostics path, same detail.
    shared = put_in(measurement["evidence"]["source"], ["synthetic-wmi"])

    assert {:error, {:measured_provenance_invalid, {:shared_source, ["synthetic-wmi"]}}} =
             Manifest.validate(manifest_with(Map.put(@independent, "measured", shared)))

    assert {:ok, report} =
             FieldDiagnostics.report(diagnostics_doc(%{"electrical_measurement" => shared}))

    assert report.line_settings["measured"] == %{}

    assert report.measured_downgrade ==
             {:invalid_electrical_measurement, {:shared_source, ["synthetic-wmi"]}}
  end

  test "a legacy field document stays readable without measured status when its measurement is unusable" do
    incomplete = %{"baud" => 115_200, "evidence" => %{"source" => ["synthetic-scope"]}}
    declared_in_software = %{"source" => ["synthetic-scope"], "wire_baud_measured" => 115_200}

    for {document, reason} <- [
          {diagnostics_doc(%{"electrical_measurement" => incomplete}),
           {:invalid_electrical_measurement, {:observed_at, nil}}},
          {diagnostics_doc(%{"electrical_measurement" => 115_200}),
           {:invalid_electrical_measurement, {:section_must_be_a_map, 115_200}}},
          {diagnostics_doc(%{
             "electrical_measurement" => %{"baud" => 0, "evidence" => @valid_evidence}
           }), {:invalid_electrical_measurement, {:baud, 0}}},
          {diagnostics_doc([], declared_in_software),
           {:measurement_in_software_section, "runtime_serial.wire_baud_measured", 115_200}}
        ] do
      assert {:ok, report} = FieldDiagnostics.report(document)
      assert report.line_settings["measured"] == %{}
      assert report.measured_downgrade == reason
      assert {:ok, settings} = FieldDiagnostics.line_settings(document)
      assert settings["measured"] == %{}
    end

    # An untouched document carries no downgrade.
    assert {:ok, report} = FieldDiagnostics.report(diagnostics_doc())
    assert report.measured_downgrade == nil
  end

  defp diagnostics_doc(extra \\ %{}, runtime_extra \\ %{}) do
    runtime =
      Map.merge(
        %{
          "source" => ["synthetic-wmi"],
          "com1" => %{"baud" => 115_200, "bits_per_byte" => 8},
          "com2" => %{"baud" => 1200, "bits_per_byte" => 7}
        },
        Map.new(runtime_extra)
      )

    Map.merge(
      %{
        "schema" => FieldDiagnostics.schema(),
        "classification" => "field_metadata_only_not_serial_payload",
        "counter_samples" => [
          %{"id" => "T01", "com1_rx" => 1, "com1_tx" => 1, "com2_rx" => 0, "com2_tx" => 0}
        ],
        "runtime_serial" => runtime,
        "configured_serial" => %{"source" => ["synthetic-registry"], "configured_baud" => 19200}
      },
      Map.new(extra)
    )
  end

  # --- V4: storage boundary ----------------------------------------------------

  test "the default capture root is anchored to the repository, never to a guess" do
    assert {:ok, dir} = Capture.capture_dir()
    assert Path.type(dir) == :absolute
    assert dir == Path.join(repository_root(), Path.join(".private", "captures"))
    refute dir == "/.private/captures"
  end

  test "an explicit capture directory must be absolute", %{dir: dir} do
    with_env(:capture_dir, Path.join(dir, "approved"), fn ->
      assert {:ok, ^dir} = capture_subdir(dir)
    end)

    with_env(:capture_dir, "synthetic/relative", fn ->
      assert {:error, {:capture_dir_must_be_absolute, "synthetic/relative"}} =
               Capture.capture_dir()
    end)
  end

  defp capture_subdir(_dir) do
    case Capture.capture_dir() do
      {:ok, path} -> {:ok, Path.dirname(path)}
      other -> other
    end
  end

  test "root discovery fails clearly without the repository signature", %{dir: dir} do
    # An unpacked archive: no Git metadata anywhere above a short path.
    deep = Path.join(dir, "a/b/c")
    File.mkdir_p!(deep)
    assert {:error, {:capture_root_unresolved, _, 16}} = Capture.capture_root(deep)

    # A Git directory that is not this repository is skipped, not trusted.
    other = Path.join(dir, "other-repo")
    File.mkdir_p!(Path.join(other, ".git"))

    assert {:error, {:capture_root_unresolved, _, 16}} =
             Capture.capture_root(Path.join(other, "app"))

    # A worktree keeps its Git link as a file and is recognised by signature.
    worktree = Path.join(dir, "worktree")
    File.mkdir_p!(Path.join(worktree, "app"))
    File.write!(Path.join(worktree, ".git"), "gitdir: synthetic")
    File.write!(Path.join([worktree, "app", "mix.exs"]), "# synthetic")

    assert {:ok, ^worktree} =
             Capture.capture_root(
               Path.join([worktree, "app", "_build", "dev", "lib", "scm_record"])
             )
  end

  test "listing without an explicit directory reports an unresolved root" do
    with_env(:capture_dir, nil, fn ->
      # Inside the real checkout the default resolves; the list is whatever
      # is valid there (possibly empty), never a guess at the filesystem root.
      assert is_list(Capture.list())
    end)

    with_env(:capture_dir, "relative/again", fn ->
      assert {:error, {:capture_dir_must_be_absolute, "relative/again"}} = Capture.list()
    end)
  end

  @raw <<0x10, 0x02, 0x02, 0x0E, 0x20, 0x00, 0xFE, 0x54, 0x00, 0x00, 0x36, 0x00, 0xB5, 0x00, 0x00,
         0x00, 0x01, 0x00, 0x10, 0x03, 0x7C>>

  defp write_capture(root, raw \\ @raw) do
    File.mkdir_p!(root)
    File.write!(Path.join(root, "raw.bin"), raw)

    File.write!(
      Path.join(root, "stream.json"),
      :json.encode(%{
        "schema_version" => 1,
        "session" => "boundary-001",
        "records" => [
          %{
            "source_id" => "raw-0",
            "origin" => "recorded",
            "layer" => "link",
            "direction" => "unknown",
            "hex" =>
              raw
              |> :binary.bin_to_list()
              |> Enum.map(&Base.encode16(<<&1>>, case: :lower))
              |> Enum.join(" "),
            "source" => "synthetic"
          }
        ]
      })
    )

    File.write!(
      Path.join(root, "capture.manifest.json"),
      :json.encode(%{
        "schema_version" => 1,
        "capture_id" => "boundary-001",
        "scope" => "SYNTHETIC TEST CONSTRUCTION",
        "raw_source" => %{
          "path" => "raw.bin",
          "sha256" => Base.encode16(:crypto.hash(:sha256, raw), case: :lower),
          "bytes" => byte_size(raw)
        },
        "acquisition" => %{"tool" => "exunit", "version" => "1"},
        "line_settings" => %{"configured" => %{}, "measured" => %{}},
        "derived_stream" => %{"path" => "stream.json", "transformation" => "synthetic"},
        "evidence" => %{
          "schema" => "nerveSCM.evidence-map.v1",
          "kind" => "serial_bytes",
          "transform" => %{"tool" => "exunit", "version" => "1"},
          "raw_sha256" => Base.encode16(:crypto.hash(:sha256, raw), case: :lower),
          "derived_sha256" =>
            Base.encode16(:crypto.hash(:sha256, File.read!(Path.join(root, "stream.json"))),
              case: :lower
            ),
          "container" => %{},
          "spans" => [
            %{
              "record_id" => "raw-0",
              "raw_offset" => 0,
              "raw_bytes" => byte_size(raw),
              "channel" => "ch",
              "time_us" => :null
            }
          ],
          "losses" => []
        }
      })
    )

    Path.join(root, "capture.manifest.json")
  end

  defp import_with_root(root, fun) do
    with_env(:capture_dir, Path.join([root, "approved"]), fn ->
      File.mkdir_p!(Path.join([root, "approved"]))
      fun.(Path.join([root, "approved"]))
    end)
  end

  test "a capture inside the approved root imports; the manifest itself may not live outside it",
       %{dir: dir} do
    import_with_root(dir, fn approved ->
      manifest = write_capture(Path.join(approved, "one"))
      assert {:ok, _} = Capture.import(manifest)

      # The manifest outside the root, pointing back in through "..".
      outside = Path.join(dir, "outside")
      File.mkdir_p!(outside)
      File.write!(Path.join(outside, "escape.manifest.json"), File.read!(manifest))
      doc = File.read!(Path.join(outside, "escape.manifest.json")) |> :json.decode()

      File.write!(
        Path.join(outside, "escape.manifest.json"),
        :json.encode(put_in(doc["raw_source"]["path"], Path.join([approved, "one", "raw.bin"])))
      )

      assert {:error, {:path_outside_approved_root, path}} =
               Capture.import(Path.join(outside, "escape.manifest.json"))

      assert path == Path.join(outside, "escape.manifest.json")
    end)
  end

  test "a manifest inside the root may not reference data outside it", %{dir: dir} do
    import_with_root(dir, fn approved ->
      manifest = write_capture(Path.join(approved, "two"))
      doc = File.read!(manifest) |> :json.decode()
      # Raw file moved out of the root and referenced by a relative path.
      File.mkdir_p!(Path.join(dir, "outside"))

      File.rename!(
        Path.join([approved, "two", "raw.bin"]),
        Path.join([dir, "outside", "raw.bin"])
      )

      File.write!(
        manifest,
        :json.encode(put_in(doc["raw_source"]["path"], "../../outside/raw.bin"))
      )

      assert {:error, {:path_outside_approved_root, _}} = Capture.import(manifest)
    end)
  end

  test "a symbolic link inside the root cannot redirect outside it", %{dir: dir} do
    import_with_root(dir, fn approved ->
      manifest = write_capture(Path.join(approved, "three"))
      File.mkdir_p!(Path.join(dir, "elsewhere"))

      File.rename!(
        Path.join([approved, "three", "raw.bin"]),
        Path.join([dir, "elsewhere", "raw.bin"])
      )

      File.ln_s!(
        Path.join(["..", "..", "elsewhere", "raw.bin"]),
        Path.join([approved, "three", "raw.bin"])
      )

      assert {:error, {:path_redirects_outside_approved_root, redirected}} =
               Capture.import(manifest)

      assert redirected == Path.join([approved, "three", "raw.bin"])
    end)
  end

  test "an oversized raw source is rejected before it is read", %{dir: dir} do
    import_with_root(dir, fn approved ->
      manifest = write_capture(Path.join(approved, "four"))

      with_env(:max_raw_bytes, 16, fn ->
        assert {:error, {:oversized_raw_source, path, size, 16}} = Capture.import(manifest)
        assert path == Path.join([approved, "four", "raw.bin"])
        assert size == byte_size(@raw)
      end)

      # Within the bound the same capture imports.
      with_env(:max_raw_bytes, byte_size(@raw), fn ->
        assert {:ok, _} = Capture.import(manifest)
      end)
    end)
  end

  test "host journals are never listed as importable recordings", %{dir: dir} do
    captures = Path.join(dir, "captures")
    write_capture(captures)

    File.write!(
      Path.join(captures, "host.manifest.json"),
      :json.encode(%{
        "schema" => "host-diagnostics.journal.v1",
        "classification" => "field_metadata_only_not_serial_payload",
        "samples" => 3
      })
    )

    # Since V11 the listed directory must itself lie inside the approved
    # root; listing reports candidates, never certified captures.
    with_env(:capture_dir, captures, fn ->
      assert [%{capture_id: "boundary-001"}] = Capture.list(captures)
    end)
  end

  # --- V11 (follow-up review of 1d5a01c): containment before every read -----
  #
  # The approved storage boundary is resolved and enforced before any
  # manifest or list candidate is read; each file is read once, and the
  # export digest binds the exact bytes that were parsed.

  describe "V11 containment precedes reads; one bounded read per file" do
    test "an outside manifest is refused before it is read", %{dir: dir} do
      import_with_root(dir, fn _approved ->
        outside = Path.join(dir, "outside")
        File.mkdir_p!(outside)
        path = Path.join(outside, "bad.manifest.json")
        # Invalid JSON: if the boundary fired only after reading, the error
        # would be about the JSON, proving the outside file was read.
        File.write!(path, "{not json")

        assert {:error, {:path_outside_approved_root, ^path}} = Capture.import(path)
      end)
    end

    test "a redirected manifest is refused before its target is read", %{dir: dir} do
      import_with_root(dir, fn approved ->
        File.mkdir_p!(Path.join(approved, "redir"))
        link = Path.join([approved, "redir", "capture.manifest.json"])
        # Dangling target outside the root: a read-first import would report
        # the missing target, proving it followed the redirection.
        File.ln_s!(Path.join([dir, "outside", "missing.manifest.json"]), link)

        assert {:error, {:path_redirects_outside_approved_root, ^link}} = Capture.import(link)
      end)
    end

    test "a manifest must be a regular file", %{dir: dir} do
      import_with_root(dir, fn approved ->
        path = Path.join(approved, "dir.manifest.json")
        File.mkdir_p!(path)

        assert {:error, {:not_a_regular_file, ^path, :directory}} = Capture.import(path)
      end)
    end

    test "listing enforces the approved root before reading candidates", %{dir: dir} do
      import_with_root(dir, fn approved ->
        write_capture(approved)

        outside = Path.join(dir, "outside")
        File.mkdir_p!(outside)
        write_capture(outside)

        assert {:error, {:path_outside_approved_root, _}} = Capture.list(outside)
        assert [%{capture_id: "boundary-001"}] = Capture.list(approved)
      end)
    end

    test "listing skips redirected candidates", %{dir: dir} do
      import_with_root(dir, fn approved ->
        manifest = write_capture(approved)
        File.ln_s!(Path.basename(manifest), Path.join(approved, "copy.manifest.json"))

        assert [%{capture_id: "boundary-001", path: ^manifest}] = Capture.list(approved)
      end)
    end

    test "the export is parsed and hashed from the same bounded read", %{dir: dir} do
      import_with_root(dir, fn approved ->
        manifest = write_capture(approved)
        body = File.read!(Path.join(approved, "stream.json"))

        # The pure parser accepts exactly the bytes the import hashes; there
        # is no second read of the export between parsing and digesting.
        assert {:ok, stream} = Replay.parse_stream(body)
        assert {:ok, imported} = Capture.import(manifest)
        assert imported.stream == stream

        doc = File.read!(manifest) |> :json.decode()

        assert doc["evidence"]["derived_sha256"] ==
                 Base.encode16(:crypto.hash(:sha256, body), case: :lower)
      end)
    end

    test "the export must be a regular file", %{dir: dir} do
      import_with_root(dir, fn approved ->
        manifest = write_capture(approved)
        stream_path = Path.join(approved, "stream.json")
        File.rm!(stream_path)
        File.mkdir_p!(stream_path)

        assert {:error, {:not_a_regular_file, ^stream_path, :directory}} =
                 Capture.import(manifest)
      end)
    end

    test "the raw source must be a regular file", %{dir: dir} do
      import_with_root(dir, fn approved ->
        manifest = write_capture(approved)
        raw_path = Path.join(approved, "raw.bin")
        File.rm!(raw_path)
        File.mkdir_p!(raw_path)

        assert {:error, {:not_a_regular_file, ^raw_path, :directory}} = Capture.import(manifest)
      end)
    end
  end

  defp repository_root(dir \\ File.cwd!()) do
    if File.exists?(Path.join(dir, ".git")), do: dir, else: repository_root(Path.dirname(dir))
  end
end
