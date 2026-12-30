defmodule ScmRecord.CaptureTest do
  @moduledoc """
  Private capture manifest validation and the read-only import path.

  All material here is **constructed synthetic test data** written to the
  system temporary directory at test time. The `recorded` origin labels
  below exercise the real-capture import contract; no real recording
  exists in this project yet, and nothing here is committed or private.
  """

  # The approved capture root is application environment (global), so these
  # tests must not run concurrently with other suites that set it.
  use ExUnit.Case, async: false

  alias ScmRecord.Capture
  alias ScmRecord.Capture.Manifest
  alias ScmRecord.ReplayTest.TmpJson

  describe "capture directory resolution (repository-anchored)" do
    test "the default is anchored to the repository root, not the working directory" do
      # The test process runs from `app/`. A working-directory-relative default
      # would resolve inside `app/`; the repository-anchored one must not.
      # (The working directory itself is deliberately not changed here: doing
      # so from an async test disturbs other async tests.)
      root = repository_root_of(File.cwd!())
      expected = Path.join(root, Path.join(".private", "captures"))

      # Without an explicit setting (the module setup approves a temporary
      # directory for the import tests; drop it for this check only).
      previous = Application.fetch_env(:scm_record, :capture_dir)
      on_exit(fn -> restore_env(previous) end)
      Application.delete_env(:scm_record, :capture_dir)

      assert {:ok, ^expected} = Capture.capture_dir()
      assert Path.type(expected) == :absolute

      if File.cwd!() != root,
        do: refute(expected == Path.expand(".private/captures"))
    end

    test "an explicit :capture_dir setting must be absolute; relative settings are refused" do
      previous = Application.fetch_env(:scm_record, :capture_dir)
      on_exit(fn -> restore_env(previous) end)

      Application.put_env(:scm_record, :capture_dir, "/synthetic/absolute/captures")
      assert {:ok, "/synthetic/absolute/captures"} = Capture.capture_dir()

      # A relative setting would depend on the working directory (review V4).
      Application.put_env(:scm_record, :capture_dir, "synthetic/relative")

      assert {:error, {:capture_dir_must_be_absolute, "synthetic/relative"}} =
               Capture.capture_dir()

      assert {:error, {:capture_dir_must_be_absolute, "synthetic/relative"}} = Capture.list()
    end

    defp repository_root_of(dir) do
      marker = Path.join(dir, ".git")

      if File.dir?(marker) or File.regular?(marker) do
        Path.expand(dir)
      else
        repository_root_of(Path.dirname(dir))
      end
    end

    defp restore_env({:ok, value}), do: Application.put_env(:scm_record, :capture_dir, value)
    defp restore_env(:error), do: Application.delete_env(:scm_record, :capture_dir)
  end

  # A constructed candidate frame (938880 §5.3 candidate framing), used as
  # the "raw recording" bytes in these contract tests.
  @raw_bytes <<0x10, 0x02, 0x02, 0x0E, 0x20, 0x00, 0xFE, 0x54, 0x00, 0x00, 0x36, 0x00, 0xB5, 0x00,
               0x00, 0x00, 0x01, 0x00, 0x10, 0x03, 0x7C>>

  setup do
    dir = Path.join(System.tmp_dir!(), "scm-capture-test-#{System.unique_integer()}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    # The temporary directory is the approved capture root for this test
    # (review V4: every imported path must lie inside the approved root).
    previous = Application.fetch_env(:scm_record, :capture_dir)
    on_exit(fn -> restore_env(previous) end)
    Application.put_env(:scm_record, :capture_dir, dir)

    %{dir: dir}
  end

  defp write_raw(dir, bytes \\ @raw_bytes) do
    path = Path.join(dir, "raw.bin")
    File.write!(path, bytes)
    path
  end

  defp write_stream(dir, opts \\ []) do
    origin = Keyword.get(opts, :origin, "recorded")
    session = Keyword.get(opts, :session, "capture-test-001")

    doc = %{
      "schema_version" => 1,
      "session" => session,
      "scope" => "SYNTHETIC TEST CONSTRUCTION exercising the recorded import contract",
      "records" => [
        %{
          "source_id" => "raw-0",
          "origin" => origin,
          "layer" => "link",
          "direction" => "unknown",
          "hex" => "10 02 02 0E 20 00 FE 54 00 00 36 00 B5 00 00 00 01 00 10 03 7C",
          "source" => "synthetic test construction: hex encoding of raw.bin, not a real capture"
        }
      ]
    }

    path = Path.join(dir, "stream.json")
    File.write!(path, TmpJson.encode(doc))
    path
  end

  defp manifest_doc(dir, overrides) do
    raw = Path.join(dir, "raw.bin")
    bytes = File.read!(raw)

    Map.merge(
      %{
        "schema_version" => 1,
        "capture_id" => "capture-test-001",
        "scope" => "SYNTHETIC TEST CONSTRUCTION — not a real capture",
        "raw_source" => %{
          "path" => "raw.bin",
          "sha256" => :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower),
          "bytes" => byte_size(bytes)
        },
        "acquisition" => %{"tool" => "exunit-test", "version" => "1.0"},
        "line_settings" => %{
          "configured" => %{"baud" => 9600, "parity" => "even"},
          "measured" => %{}
        },
        "direction_mapping" => %{"unknown" => "single-channel sniff"},
        # Strict admission (S02): the export must be mapped onto the raw bytes.
        "evidence" => %{
          "schema" => "nerveSCM.evidence-map.v1",
          "kind" => "serial_bytes",
          "transform" => %{"tool" => "exunit-test", "version" => "1.0"},
          "raw_sha256" => :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower),
          "derived_sha256" =>
            :crypto.hash(:sha256, File.read!(Path.join(dir, "stream.json")))
            |> Base.encode16(case: :lower),
          "container" => %{"header_bytes" => 0, "trailer_bytes" => 0},
          "spans" => [
            %{
              "record_id" => "raw-0",
              "raw_offset" => 0,
              "raw_bytes" => byte_size(bytes),
              "channel" => "single-channel sniff",
              "time_us" => :null
            }
          ],
          "losses" => []
        },
        "timebase" => %{"kind" => "unknown", "resolution_us" => nil},
        "loss_indicators" => [],
        "operator_observations" => [
          %{"id" => "obs-1", "time" => "2026-12-27T10:00:00Z", "note" => "constructed note"}
        ],
        "derived_stream" => %{
          "path" => "stream.json",
          "transformation" => "raw bytes hex-encoded into one replay record; no repair"
        }
      },
      Map.new(overrides)
    )
  end

  defp write_manifest(dir, overrides \\ %{}) do
    path = Path.join(dir, "capture.manifest.json")
    File.write!(path, TmpJson.encode(manifest_doc(dir, overrides)))
    path
  end

  test "a valid manifest imports read-only with the raw hash verified", %{dir: dir} do
    write_raw(dir)
    write_stream(dir)
    manifest_path = write_manifest(dir)

    raw_before = :crypto.hash(:sha256, File.read!(Path.join(dir, "raw.bin")))

    assert {:ok, imported} = Capture.import(manifest_path)
    assert imported.manifest.capture_id == "capture-test-001"
    assert imported.stream.session_id == "capture-test-001"
    assert imported.raw_sha256 == Base.encode16(raw_before, case: :lower)

    # Configured and measured settings stay strictly apart.
    assert imported.manifest.line_settings.configured["baud"] == 9600
    assert imported.manifest.line_settings.measured == %{}

    # The raw recording is untouched.
    assert :crypto.hash(:sha256, File.read!(Path.join(dir, "raw.bin"))) == raw_before
  end

  test "a tampered raw source fails the hash check", %{dir: dir} do
    write_raw(dir)
    write_stream(dir)
    manifest_path = write_manifest(dir)

    # Tamper content without changing the size, so the hash check is the
    # gate that fires (a size change is caught earlier by design).
    <<head::binary-size(byte_size(@raw_bytes) - 1), last>> = @raw_bytes
    File.write!(Path.join(dir, "raw.bin"), head <> <<Bitwise.bxor(last, 0xFF)>>)

    assert {:error, {:raw_hash_mismatch, _path, details}} = Capture.import(manifest_path)
    assert details[:expected] != details[:actual]
  end

  test "a size mismatch is reported before hashing", %{dir: dir} do
    write_raw(dir)
    write_stream(dir)

    manifest_path =
      write_manifest(dir, %{
        "raw_source" => %{
          "path" => "raw.bin",
          "sha256" => String.duplicate("0", 64),
          "bytes" => 999
        }
      })

    assert {:error, {:raw_size_mismatch, _path, details}} = Capture.import(manifest_path)
    assert details[:expected] == 999
    assert details[:actual] == byte_size(@raw_bytes)
  end

  test "a missing raw source is an actionable error", %{dir: dir} do
    write_raw(dir)
    write_stream(dir)
    manifest_path = write_manifest(dir)
    File.rm!(Path.join(dir, "raw.bin"))

    assert {:error, {:unreadable_raw_source, _path, :enoent}} = Capture.import(manifest_path)
  end

  test "manifest version and required fields are strictly validated", %{dir: dir} do
    write_raw(dir)
    write_stream(dir)

    path = write_manifest(dir, %{"schema_version" => 2})
    assert {:error, {:unsupported_manifest_version, 2}} = Capture.import(path)

    path = write_manifest(dir, %{"capture_id" => ""})
    assert {:error, {:missing_or_invalid, "capture_id", ""}} = Capture.import(path)

    path =
      write_manifest(dir, %{
        "raw_source" => %{"path" => "raw.bin", "sha256" => "xyz", "bytes" => 21}
      })

    assert {:error, {:invalid_sha256, "xyz"}} = Capture.import(path)

    path = write_manifest(dir, %{"line_settings" => %{"configured" => %{}}})
    assert {:error, {:missing_or_invalid, "measured", nil}} = Capture.import(path)

    path = write_manifest(dir, %{"acquisition" => %{"tool" => "exunit-test"}})
    assert {:error, {:missing_or_invalid, "version", nil}} = Capture.import(path)

    path =
      write_manifest(dir, %{
        "operator_observations" => [%{"id" => "obs-1", "time" => "t", "note" => ""}]
      })

    assert {:error, {:invalid_observation, 0, {:missing_or_invalid, "note", ""}}} =
             Capture.import(path)
  end

  test "the derived stream must be recorded-origin and match the capture session", %{dir: dir} do
    write_raw(dir)

    write_stream(dir, origin: "synthetic")
    path = write_manifest(dir)
    assert {:error, :import_requires_recorded_origin} = Capture.import(path)

    write_stream(dir, session: "another-session")
    path = write_manifest(dir)

    assert {:error, {:capture_session_mismatch, details}} = Capture.import(path)
    assert details[:expected] == "capture-test-001"
    assert details[:actual] == "another-session"
  end

  test "list/1 lists valid manifests and skips invalid ones", %{dir: dir} do
    write_raw(dir)
    write_stream(dir)
    write_manifest(dir)

    File.write!(Path.join(dir, "broken.manifest.json"), "{not json")

    assert [%{capture_id: "capture-test-001", path: path}] = Capture.list(dir)
    assert Path.basename(path) == "capture.manifest.json"
  end

  test "the synthetic fixture selector never lists recorded streams", %{dir: dir} do
    write_raw(dir)
    write_stream(dir)

    # A valid synthetic stream next to the recorded one.
    synthetic = %{
      "schema_version" => 1,
      "records" => [
        %{
          "source_id" => "s-1",
          "origin" => "synthetic",
          "layer" => "application",
          "direction" => "unknown",
          "hex" => "66 00 53 00"
        }
      ]
    }

    File.write!(Path.join(dir, "synthetic-only.json"), TmpJson.encode(synthetic))

    ids = dir |> ScmRecordWeb.Fixtures.available() |> Enum.map(& &1.id)
    assert ids == ["synthetic-only"]
  end

  test "manifest timebase validation keeps unknown honestly unknown" do
    assert {:error, {:invalid_timebase_kind, "sideways"}} =
             Manifest.validate(manifest_doc_minimal(%{"timebase" => %{"kind" => "sideways"}}))

    assert {:ok, manifest} = Manifest.validate(manifest_doc_minimal(%{}))
    assert manifest.timebase == %{kind: :unknown, resolution_us: nil}
  end

  describe "three-tier line settings (2026-12-27 field findings)" do
    # Constructed synthetic values exercising the tier separation; the real
    # field observations stay in the private, git-ignored bundle.
    defp three_tier_settings do
      %{
        "configured" => %{
          "baud" => 19200,
          "auto_speed" => true,
          "evidence" => %{
            "source" => ["registry-export-test", "config-ui-test"],
            "observed_at" => "2026-12-27T16:56:00+01:00",
            "confidence" => "exact registry export, configured only"
          }
        },
        "software_reported" => %{
          "baud" => 115_200,
          "bits_per_byte" => 8,
          "parity_raw" => 1,
          "stop_bits_raw" => 0,
          "interpretation" => "8O1",
          "evidence" => %{
            "source" => "host-wmi-query-test",
            "observed_at" => nil,
            "confidence" => "direct host software observation, not electrical"
          }
        },
        "measured" => %{}
      }
    end

    test "configured, software-reported and wire-measured tiers stay apart", %{dir: dir} do
      write_raw(dir)
      write_stream(dir)
      path = write_manifest(dir, %{"line_settings" => three_tier_settings()})

      assert {:ok, imported} = Capture.import(path)
      settings = imported.manifest.line_settings

      assert settings.configured["baud"] == 19200
      assert settings.software_reported["baud"] == 115_200
      assert settings.software_reported["interpretation"] == "8O1"
      # Nothing was electrically measured: unknown stays unknown, and the
      # host-reported rate never leaks into the measured tier.
      assert settings.measured == %{}

      assert settings.configured["evidence"].source == [
               "registry-export-test",
               "config-ui-test"
             ]

      assert settings.software_reported["evidence"].observed_at == nil
    end

    test "software_reported is optional; pre-field-findings manifests stay valid" do
      assert {:ok, manifest} = Manifest.validate(manifest_doc_minimal(%{}))
      assert manifest.line_settings.software_reported == %{}
      assert manifest.line_settings.configured == %{}
      assert manifest.line_settings.measured == %{}
    end

    test "a non-map software_reported tier is rejected" do
      assert {:error, {:missing_or_invalid, "software_reported", "115200"}} =
               Manifest.validate(
                 manifest_doc_minimal(%{
                   "line_settings" => %{
                     "configured" => %{},
                     "software_reported" => "115200",
                     "measured" => %{}
                   }
                 })
               )
    end

    test "tier evidence is strictly validated when present" do
      base = three_tier_settings()

      cases = [
        # source missing entirely
        {%{"source" => nil}, {:invalid_source, nil}},
        # empty source list / non-string entries
        {%{"source" => []}, {:invalid_source, []}},
        {%{"source" => ["ok", 42]}, {:invalid_source, ["ok", 42]}},
        # observed_at must be a non-empty string or null
        {%{"source" => "s", "observed_at" => 17}, {:invalid_field, "observed_at", 17}},
        {%{"source" => "s", "confidence" => ""}, {:invalid_field, "confidence", ""}},
        # unknown evidence fields are actionable errors, not silent extras
        {%{"source" => "s", "vibes" => "good"}, {:unknown_fields, ["vibes"]}}
      ]

      for {evidence, reason} <- cases do
        settings = put_in(base, ["software_reported", "evidence"], evidence)

        assert {:error, {:invalid_line_settings_evidence, "software_reported", ^reason}} =
                 Manifest.validate(manifest_doc_minimal(%{"line_settings" => settings}))
      end

      # evidence itself must be a map
      settings = put_in(base, ["configured", "evidence"], "trust me")

      assert {:error,
              {:invalid_line_settings_evidence, "configured",
               {:evidence_must_be_a_map, "trust me"}}} =
               Manifest.validate(manifest_doc_minimal(%{"line_settings" => settings}))
    end

    test "a wire measurement with evidence is kept in the measured tier only" do
      settings =
        three_tier_settings()
        |> Map.put("measured", %{
          "baud" => 115_200,
          # Measured values need complete, independent provenance (S04 / V3).
          "evidence" => %{
            "source" => "scope-test",
            "observed_at" => "2026-12-27T17:00:00+01:00",
            "confidence" => "electrical, synthetic test"
          }
        })

      assert {:ok, manifest} =
               Manifest.validate(manifest_doc_minimal(%{"line_settings" => settings}))

      assert manifest.line_settings.measured["baud"] == 115_200
      # A single source string is normalized to a one-element list.
      assert manifest.line_settings.measured["evidence"].source == ["scope-test"]
    end
  end

  # Minimal valid manifest map for pure-validation checks (no files needed).
  defp manifest_doc_minimal(overrides) do
    Map.merge(
      %{
        "schema_version" => 1,
        "capture_id" => "c-1",
        "scope" => "synthetic test construction",
        "raw_source" => %{
          "path" => "raw.bin",
          "sha256" => String.duplicate("a", 64),
          "bytes" => 0
        },
        "acquisition" => %{"tool" => "t", "version" => "1"},
        "line_settings" => %{"configured" => %{}, "measured" => %{}},
        "derived_stream" => %{"path" => "s.json", "transformation" => "none"}
      },
      Map.new(overrides)
    )
  end
end
