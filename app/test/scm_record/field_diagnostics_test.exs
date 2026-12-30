defmodule ScmRecord.FieldDiagnosticsTest do
  @moduledoc """
  Field-diagnostics metadata loader: counter epochs, discontinuities,
  interval rates and three-tier line settings.

  All values here are **constructed synthetic test data**. The real
  2026-12-27 field samples stay in the git-ignored private bundle and are
  never committed as test material. Counter samples are diagnostic metadata:
  these tests also prove they never become payload.
  """

  use ExUnit.Case, async: true

  alias ScmRecord.Capture.FieldDiagnostics
  alias ScmRecord.Capture.Manifest

  setup do
    dir = Path.join(System.tmp_dir!(), "scm-fielddiag-test-#{System.unique_integer()}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  defp sample(id, opts \\ []) do
    %{
      "id" => id,
      "xp_clock_local" => Keyword.get(opts, :clock),
      "epoch" => Keyword.get(opts, :epoch),
      "source_photo" => "synthetic-#{id}",
      "com1_rx" => Keyword.get(opts, :rx, 0),
      "com1_tx" => Keyword.get(opts, :tx, 0),
      "com2_rx" => 0,
      "com2_tx" => 0,
      "com1_errors" => Keyword.get(opts, :errors),
      "note" => "synthetic test sample"
    }
  end

  defp doc(samples, overrides \\ %{}) do
    Map.merge(
      %{
        "schema" => "nerveSCM.field-diagnostics.v1",
        "classification" => "field_metadata_only_not_serial_payload",
        "visit_date" => "2026-01-01",
        "compiled_date" => "2026-01-02",
        "timezone_assumption" => "Etc/UTC",
        "clock_sync_verified" => false,
        "runtime_serial" => %{
          "source" => ["synthetic-wmi"],
          "confidence" => "synthetic host observation, not electrical",
          "com1" => %{
            "baud" => 115_200,
            "bits_per_byte" => 8,
            "parity_raw" => 1,
            "stop_bits_raw" => 0,
            "active" => true,
            "busy" => true
          },
          "com2" => %{
            "baud" => 1200,
            "bits_per_byte" => 7,
            "parity_raw" => 0,
            "stop_bits_raw" => 0,
            "active" => true,
            "busy" => false
          },
          "flow_control_enabled" => nil,
          "wire_baud_measured" => nil
        },
        "configured_serial" => %{
          "driver" => "synthetic-driver",
          "configured_baud" => 19200,
          "auto_speed" => true,
          "port" => "COM1",
          "registry" => %{"Speed" => %{"raw_value" => "0x4b00"}},
          "source" => ["synthetic-registry"]
        },
        "counter_samples" => samples,
        "protocol_claims" => %{"candidate_bcc_moduli" => [250, 256], "bcc_modulus" => nil},
        "limitations" => ["synthetic test material"]
      },
      Map.new(overrides)
    )
  end

  defp write_doc(dir, document) do
    path = Path.join(dir, "field-diagnostics.json")
    File.write!(path, encode_json(document))
    path
  end

  # OTP's :json.encode stringifies nil/atoms; encode null explicitly so the
  # document round-trips through :json.decode with real JSON nulls.
  defp encode_json(nil), do: "null"
  defp encode_json(b) when is_boolean(b), do: to_string(b)
  defp encode_json(i) when is_integer(i), do: Integer.to_string(i)
  defp encode_json(s) when is_binary(s), do: s |> :json.encode() |> IO.iodata_to_binary()

  defp encode_json(m) when is_map(m) do
    "{" <> Enum.map_join(m, ",", fn {k, v} -> encode_json(k) <> ":" <> encode_json(v) end) <> "}"
  end

  defp encode_json(l) when is_list(l), do: "[" <> Enum.map_join(l, ",", &encode_json/1) <> "]"

  describe "counter epochs and intervals" do
    test "timed same-epoch samples produce approximate window rates" do
      samples = [
        sample("T01", clock: "10:00:00.00", rx: 1000, tx: 250),
        sample("T02", clock: "10:00:10.00", rx: 2200, tx: 550)
      ]

      assert {:ok, report} = FieldDiagnostics.report(doc(samples))

      assert report.counter_epochs == [%{epoch: 1, sample_ids: ["T01", "T02"]}]
      assert report.counter_discontinuities == []
      assert report.declared_epoch_mismatches == []

      assert [interval] = report.intervals
      assert interval.start == "T01" and interval.end == "T02"
      assert interval.elapsed_s == 10.0
      assert interval.quality == :approximate_host_counter_rate

      com1 = interval.ports["com1"]
      assert com1.rx_delta == 1200 and com1.tx_delta == 300
      assert com1.rx_Bps == 120.0 and com1.tx_Bps == 30.0
      assert com1.total_Bps == 150.0 and com1.rx_to_tx == 4.0

      # Idle port: zero deltas, and no ratio is invented from a zero divisor.
      com2 = interval.ports["com2"]
      assert com2.rx_delta == 0 and com2.tx_delta == 0
      assert com2.rx_to_tx == nil
    end

    test "a counter decrease starts a new epoch; no negative delta or cross-epoch rate" do
      samples = [
        sample("T01", clock: "10:00:00.00", rx: 5000, tx: 900, epoch: 1),
        sample("T02", clock: "10:05:00.00", rx: 400, tx: 90, epoch: 2),
        sample("T03", clock: "10:06:20.00", rx: 900, tx: 190, epoch: 2)
      ]

      assert {:ok, report} = FieldDiagnostics.report(doc(samples))

      assert report.counter_epochs == [
               %{epoch: 1, sample_ids: ["T01"]},
               %{epoch: 2, sample_ids: ["T02", "T03"]}
             ]

      assert [discontinuity] = report.counter_discontinuities
      assert discontinuity.between == ["T01", "T02"]
      assert discontinuity.cause == nil

      assert [cross, within] = report.intervals
      assert cross.quality == :counter_discontinuity_no_rate
      assert cross.ports == nil
      assert cross.elapsed_s == 300.0

      assert within.quality == :approximate_host_counter_rate
      assert within.ports["com1"].rx_delta == 500
      assert within.ports["com1"].rx_Bps == 6.25
      assert within.ports["com1"].tx_Bps == 1.25

      # No negative delta or rate anywhere in the report.
      for interval <- report.intervals, interval.ports do
        for {_port, counters} <- interval.ports do
          assert counters.rx_delta >= 0 and counters.tx_delta >= 0
          assert counters.rx_Bps >= 0 and counters.tx_Bps >= 0
        end
      end
    end

    test "declared epochs are cross-checked against detected epochs" do
      samples = [
        sample("T01", clock: "10:00:00.00", rx: 5000, tx: 900, epoch: 1),
        # Declared epoch 1, but the counters decreased: detected epoch 2.
        sample("T02", clock: "10:05:00.00", rx: 400, tx: 90, epoch: 1)
      ]

      assert {:ok, report} = FieldDiagnostics.report(doc(samples))
      assert report.declared_epoch_mismatches == [%{sample: "T02", declared: 1, detected: 2}]
    end

    test "untimed samples never produce a rate" do
      samples = [
        sample("T01", rx: 100, tx: 20),
        sample("T02", clock: "10:00:10.00", rx: 200, tx: 40),
        sample("T03", clock: "10:00:20.00", rx: 400, tx: 80)
      ]

      assert {:ok, report} = FieldDiagnostics.report(doc(samples))
      assert [untimed, timed] = report.intervals
      assert untimed.quality == :untimed_sample_no_rate
      assert untimed.elapsed_s == nil and untimed.ports == nil
      assert timed.quality == :approximate_host_counter_rate
    end

    test "a non-positive clock elapsed produces no rate, never a negative one" do
      samples = [
        sample("T01", clock: "10:00:10.00", rx: 100, tx: 20),
        sample("T02", clock: "10:00:00.00", rx: 200, tx: 40)
      ]

      assert {:ok, report} = FieldDiagnostics.report(doc(samples))
      assert [interval] = report.intervals
      assert interval.quality == :non_positive_elapsed_no_rate
      assert interval.ports == nil
    end

    test "a changed port set produces no rate (channels are not concatenated)" do
      s1 = sample("T01", clock: "10:00:00.00", rx: 100, tx: 20)

      s2 =
        sample("T02", clock: "10:00:10.00", rx: 200, tx: 40) |> Map.drop(["com2_rx", "com2_tx"])

      assert {:ok, report} = FieldDiagnostics.report(doc([s1, s2]))
      assert [interval] = report.intervals
      assert interval.quality == :port_set_changed_no_rate
      assert interval.ports == nil
    end

    test "error counters are reported only where they were measured" do
      samples = [
        sample("T01", clock: "10:00:00.00", rx: 100, tx: 20),
        sample("T02",
          clock: "10:00:10.00",
          rx: 200,
          tx: 40,
          errors: %{"parity" => 0, "frame" => 0}
        )
      ]

      assert {:ok, report} = FieldDiagnostics.report(doc(samples))

      assert report.error_observations == [
               %{sample: "T02", port: "com1", errors: %{"parity" => 0, "frame" => 0}}
             ]

      # The untimed/absent error sample keeps nil, never an assumed zero.
      assert Enum.find(report.samples, &(&1.id == "T01")).ports["com1"].errors == nil
    end
  end

  describe "three-tier line settings extraction" do
    test "configured, software-reported and measured stay apart with evidence" do
      assert {:ok, report} = FieldDiagnostics.report(doc([sample("T01")]))
      settings = report.line_settings

      assert settings["configured"]["configured_baud"] == 19200
      assert settings["configured"]["registry"]["Speed"]["raw_value"] == "0x4b00"
      assert settings["configured"]["evidence"]["source"] == ["synthetic-registry"]

      assert settings["software_reported"]["com1"]["baud"] == 115_200
      assert settings["software_reported"]["com1"]["parity_raw"] == 1
      assert settings["software_reported"]["com2"]["baud"] == 1200
      assert settings["software_reported"]["flow_control_enabled"] == nil
      assert settings["software_reported"]["evidence"]["source"] == ["synthetic-wmi"]

      # No electrical measurement exists: unknown stays unknown.
      assert settings["measured"] == %{}
    end

    test "a wire baud declared inside the software section is downgraded, never measured", _ do
      runtime = %{"source" => ["synthetic-scope"], "wire_baud_measured" => 115_200}
      document = doc([sample("T01")], %{"runtime_serial" => runtime})
      reason = {:measurement_in_software_section, "runtime_serial.wire_baud_measured", 115_200}

      # S04 / V3: a legacy document stays readable, but without measured status.
      assert {:ok, settings} = FieldDiagnostics.line_settings(document)
      assert settings["measured"] == %{}

      assert {:ok, report} = FieldDiagnostics.report(document)
      assert report.line_settings["measured"] == %{}
      assert report.measured_downgrade == reason
    end

    test "an independent electrical measurement fills the measured tier with its own provenance" do
      measurement = %{
        "baud" => 115_200,
        "evidence" => %{
          "source" => ["synthetic-scope"],
          "observed_at" => "2026-01-01T10:00:00Z",
          "confidence" => "synthetic instrument reading"
        }
      }

      assert {:ok, settings} =
               FieldDiagnostics.line_settings(
                 doc([sample("T01")], %{"electrical_measurement" => measurement})
               )

      assert settings["measured"]["baud"] == 115_200

      assert settings["measured"]["evidence"] == %{
               "source" => ["synthetic-scope"],
               "observed_at" => "2026-01-01T10:00:00Z",
               "confidence" => "synthetic instrument reading"
             }

      # The software-reported tier keeps its own, separate evidence.
      assert settings["software_reported"]["evidence"]["source"] == ["synthetic-wmi"]

      assert {:ok, report} =
               FieldDiagnostics.report(
                 doc([sample("T01")], %{"electrical_measurement" => measurement})
               )

      assert report.line_settings["measured"]["baud"] == 115_200
    end

    test "a measurement whose source is also a software or configured source is downgraded", _ do
      measurement = %{
        "baud" => 115_200,
        "evidence" => %{
          "source" => ["synthetic-wmi"],
          "observed_at" => "2026-01-01T10:00:00Z",
          "confidence" => "synthetic host query"
        }
      }

      # S04 / V3: the same shared-source rule as the manifest path, applied as
      # a downgrade so the legacy document remains readable.
      assert {:ok, report} =
               FieldDiagnostics.report(
                 doc([sample("T01")], %{"electrical_measurement" => measurement})
               )

      assert report.line_settings["measured"] == %{}

      assert report.measured_downgrade ==
               {:invalid_electrical_measurement, {:shared_source, ["synthetic-wmi"]}}

      # Configured-value sources count as non-independent as well.
      configured_source = put_in(measurement["evidence"]["source"], ["synthetic-registry"])

      assert {:ok, report} =
               FieldDiagnostics.report(
                 doc([sample("T01")], %{"electrical_measurement" => configured_source})
               )

      assert report.line_settings["measured"] == %{}

      assert report.measured_downgrade ==
               {:invalid_electrical_measurement, {:shared_source, ["synthetic-registry"]}}
    end

    test "a measurement without complete provenance is downgraded, not admitted", _ do
      valid = %{
        "source" => ["synthetic-scope"],
        "observed_at" => "2026-01-01T10:00:00Z",
        "confidence" => "synthetic instrument reading"
      }

      cases = [
        {%{"baud" => 115_200}, {:missing_evidence, nil}},
        {%{"baud" => 0, "evidence" => valid}, {:baud, 0}},
        {%{"baud" => "not-a-number", "evidence" => valid}, {:baud, "not-a-number"}},
        {%{"baud" => 115_200, "evidence" => Map.delete(valid, "source")}, {:invalid_source, nil}},
        {%{"baud" => 115_200, "evidence" => Map.put(valid, "source", [])}, {:invalid_source, []}},
        {%{"baud" => 115_200, "evidence" => Map.put(valid, "source", [""])},
         {:invalid_source, [""]}},
        {%{"baud" => 115_200, "evidence" => Map.delete(valid, "observed_at")},
         {:observed_at, nil}},
        {%{"baud" => 115_200, "evidence" => Map.delete(valid, "confidence")}, {:confidence, nil}},
        {%{"baud" => 115_200, "evidence" => Map.put(valid, "tool", "synthetic")},
         {:unknown_fields, ["tool"]}}
      ]

      for {measurement, detail} <- cases do
        assert {:ok, report} =
                 FieldDiagnostics.report(
                   doc([sample("T01")], %{"electrical_measurement" => measurement})
                 )

        assert report.line_settings["measured"] == %{}
        assert report.measured_downgrade == {:invalid_electrical_measurement, detail}
      end

      assert {:ok, report} =
               FieldDiagnostics.report(
                 doc([sample("T01")], %{"electrical_measurement" => 115_200})
               )

      assert report.measured_downgrade ==
               {:invalid_electrical_measurement, {:section_must_be_a_map, 115_200}}
    end

    test "extracted settings pass the capture manifest contract" do
      assert {:ok, settings} = FieldDiagnostics.line_settings(doc([sample("T01")]))

      manifest = %{
        "schema_version" => 1,
        "capture_id" => "synthetic-field-001",
        "scope" => "synthetic test construction",
        "raw_source" => %{
          "path" => "raw.bin",
          "sha256" => String.duplicate("a", 64),
          "bytes" => 0
        },
        "acquisition" => %{"tool" => "t", "version" => "1"},
        "line_settings" => settings,
        "derived_stream" => %{"path" => "s.json", "transformation" => "none"}
      }

      assert {:ok, validated} = Manifest.validate(manifest)
      assert validated.line_settings.configured["configured_baud"] == 19200
      assert validated.line_settings.software_reported["com1"]["baud"] == 115_200
      assert validated.line_settings.measured == %{}
    end
  end

  describe "strict validation" do
    test "wrong schema or classification is rejected" do
      assert {:error, {:unsupported_schema, "other.v9"}} =
               FieldDiagnostics.report(doc([], %{"schema" => "other.v9"}))

      assert {:error, :missing_schema} = FieldDiagnostics.report(%{})

      assert {:error, {:unsupported_classification, "serial_payload"}} =
               FieldDiagnostics.report(doc([], %{"classification" => "serial_payload"}))

      assert {:error, :document_must_be_a_map} = FieldDiagnostics.report([])
    end

    test "malformed samples are actionable errors, never crashes" do
      cases = [
        {doc([], %{"counter_samples" => "nope"}),
         {:missing_or_invalid, "counter_samples", "nope"}},
        {doc(["not-a-map"]), {:invalid_sample, 0, {:sample_must_be_a_map, "not-a-map"}}},
        {doc([sample("T01") |> Map.delete("id")]),
         {:invalid_sample, 0, {:missing_or_invalid, "id", nil}}},
        {doc([sample("T01", rx: -1)]),
         {:invalid_sample, 0, {:missing_or_invalid, "com1_rx", -1}}},
        {doc([sample("T01") |> Map.delete("com1_tx")]),
         {:invalid_sample, 0, {:missing_or_invalid, "com1_tx", nil}}},
        {doc([sample("T01", clock: "25:00:00")]),
         {:invalid_sample, 0, {:invalid_clock, "25:00:00"}}},
        {doc([sample("T01", clock: "not-a-time")]),
         {:invalid_sample, 0, {:invalid_clock, "not-a-time"}}},
        {doc([sample("T01", epoch: 0)]), {:invalid_sample, 0, {:invalid_declared_epoch, 0}}},
        {doc([sample("T01", errors: %{"parity" => -1})]),
         {:invalid_sample, 0, {:invalid_error_counters, "com1", %{"parity" => -1}}}},
        {doc([sample("T01"), sample("T01")]), :duplicate_sample_ids},
        {doc([sample("T01")], %{"runtime_serial" => nil}),
         {:missing_or_invalid, "runtime_serial", nil}},
        {doc([sample("T01")], %{"configured_serial" => []}),
         {:missing_or_invalid, "configured_serial", []}}
      ]

      for {document, reason} <- cases do
        assert {:error, ^reason} = FieldDiagnostics.report(document)
      end
    end

    test "a sample without port counters is rejected" do
      bare = %{"id" => "T01"}

      assert {:error, {:invalid_sample, 0, :no_port_counters}} =
               FieldDiagnostics.report(doc([bare]))
    end

    test "invalid reported port settings are rejected" do
      runtime = %{"com1" => %{"baud" => 0, "bits_per_byte" => 8}}

      assert {:error, {:invalid_port_settings, "com1", {:baud, 0}}} =
               FieldDiagnostics.report(doc([sample("T01")], %{"runtime_serial" => runtime}))
    end
  end

  describe "read-only loading" do
    test "load/1 reads a private document without modifying it", %{dir: dir} do
      path = write_doc(dir, doc([sample("T01", clock: "10:00:00.00", rx: 10, tx: 2)]))
      before = :crypto.hash(:sha256, File.read!(path))

      assert {:ok, report} = FieldDiagnostics.load(path)
      assert report.classification == :field_metadata_only_not_serial_payload
      assert report.clock.sync_verified == false
      assert :crypto.hash(:sha256, File.read!(path)) == before
    end

    test "oversized, malformed and missing files are actionable errors", %{dir: dir} do
      oversized = Path.join(dir, "big.json")
      File.write!(oversized, String.duplicate("x", 1 * 1024 * 1024 + 1))
      assert {:error, {:oversized_file, ^oversized, _, _}} = FieldDiagnostics.load(oversized)

      broken = Path.join(dir, "broken.json")
      File.write!(broken, "{not json")
      assert {:error, {:invalid_json, _}} = FieldDiagnostics.load(broken)

      missing = Path.join(dir, "missing.json")
      assert {:error, {:unreadable_file, ^missing, :enoent}} = FieldDiagnostics.load(missing)
    end
  end

  describe "metadata is never payload" do
    test "the report carries no bytes, hex or replay records" do
      samples = [
        sample("T01", clock: "10:00:00.00", rx: 4_000_000, tx: 1_000_000),
        sample("T02", clock: "10:00:10.00", rx: 4_010_000, tx: 1_002_500)
      ]

      assert {:ok, report} = FieldDiagnostics.report(doc(samples))

      assert report.classification == :field_metadata_only_not_serial_payload
      refute Map.has_key?(report, :hex)
      refute Map.has_key?(report, "hex")
      refute Map.has_key?(report, :records)
      refute Map.has_key?(report, :payload)

      # Counter values survive only as integers in metadata; no binary
      # payload is constructed from them anywhere in the report.
      assert Enum.all?(report.samples, fn s ->
               Enum.all?(s.ports, fn {_p, c} -> is_integer(c.rx) and is_integer(c.tx) end)
             end)

      assert Enum.all?(report.intervals, fn i ->
               i.ports == nil or
                 Enum.all?(i.ports, fn {_p, c} -> is_integer(c.rx_delta) end)
             end)
    end
  end
end
