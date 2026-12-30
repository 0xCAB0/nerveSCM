defmodule ScmRecord.CaptureEvidenceTest do
  @moduledoc """
  S02 (review V1): strict, versioned admission of a derived export against the
  raw recording it claims to derive from.

  Every capture below is a **constructed synthetic test capture** written to
  the temporary directory at test time. The raw layout is:

      header 4 | frame A 21 (pc->cnc) | loss 3 | frame B 21 (cnc->pc) | trailer 2

  The export carries frame A, a gap marker bound to the loss and frame B.
  """

  # The approved capture root is application environment (global), so these
  # tests must not run concurrently with other suites that set it.
  use ExUnit.Case, async: false

  alias ScmRecord.Capture
  alias ScmRecord.Capture.Manifest

  @header <<0xAA, 0x55, 0x00, 0x02>>
  @trailer <<0xEE, 0xEE>>
  @loss <<0x01, 0x02, 0x03>>
  @frame_a <<0x10, 0x02, 0x02, 0x0E, 0x20, 0x00, 0xFE, 0x54, 0x00, 0x00, 0x36, 0x00, 0xB5, 0x00,
             0x00, 0x00, 0x01, 0x00, 0x10, 0x03, 0x7C>>
  # A different well-formed candidate frame (poll + EOT + ACK), used as
  # "unrelated" material: valid bytes, but not present in the raw recording.
  @unrelated <<0x10, 0x05, 0x02, 0x10, 0x04, 0x10, 0x06>>
  @frame_b <<0x10, 0x02, 0x02, 0x0E, 0x20, 0x00, 0xFE, 0x54, 0x00, 0x00, 0x36, 0x00, 0xB5, 0x00,
             0x00, 0x00, 0x01, 0x00, 0x10, 0x03, 0x7C>>

  @a_offset byte_size(@header)
  @loss_offset @a_offset + byte_size(@frame_a)
  @b_offset @loss_offset + byte_size(@loss)

  setup do
    dir = Path.join(System.tmp_dir!(), "scm-evidence-test-#{System.unique_integer()}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    # Approved capture root for the import path (review V4).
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

  defp raw_bytes do
    @header <> @frame_a <> @loss <> @frame_b <> @trailer
  end

  defp record_a do
    %{
      "source_id" => "raw-0",
      "origin" => "recorded",
      "layer" => "link",
      "direction" => "pc_to_cnc",
      "direction_basis" => "measured",
      "time_us" => 1000,
      "time_basis" => "measured",
      "hex" => hex(@frame_a),
      "source" => "synthetic test construction: raw offset #{@a_offset}"
    }
  end

  defp gap_record do
    %{
      "source_id" => "raw-1",
      "origin" => "recorded",
      "layer" => "link",
      "direction" => "unknown",
      "time_us" => 2000,
      "time_basis" => "measured",
      "gap" => true,
      "context" => %{"loss_ref" => "loss-1"},
      "source" => "synthetic test construction: recorder loss marker"
    }
  end

  defp record_b do
    %{
      "source_id" => "raw-2",
      "origin" => "recorded",
      "layer" => "link",
      "direction" => "cnc_to_pc",
      "direction_basis" => "measured",
      "time_us" => 3000,
      "time_basis" => "measured",
      "hex" => hex(@frame_b),
      "source" => "synthetic test construction: raw offset #{@b_offset}"
    }
  end

  defp span(id, offset, bytes, channel, time_us) do
    %{
      "record_id" => id,
      "raw_offset" => offset,
      "raw_bytes" => byte_size(bytes),
      "channel" => channel,
      # Elixir nil is not JSON null for the OTP encoder.
      "time_us" => if(is_nil(time_us), do: :null, else: time_us)
    }
  end

  defp loss do
    %{"id" => "loss-1", "raw_offset" => @loss_offset, "raw_bytes" => byte_size(@loss)}
  end

  defp write_raw(dir, bytes) do
    path = Path.join(dir, "raw.bin")
    File.write!(path, bytes)
    path
  end

  defp write_stream(dir, records) do
    path = Path.join(dir, "stream.json")

    File.write!(
      path,
      :json.encode(%{
        "schema_version" => 1,
        "session" => "capture-evidence-001",
        "records" => records
      })
    )

    path
  end

  defp evidence(dir, overrides) do
    raw = File.read!(Path.join(dir, "raw.bin"))
    derived = File.read!(Path.join(dir, "stream.json"))

    Map.merge(
      %{
        "schema" => "nerveSCM.evidence-map.v1",
        "kind" => "serial_bytes",
        "transform" => %{"tool" => "synthetic-exporter", "version" => "1.0.0"},
        "raw_sha256" => Base.encode16(:crypto.hash(:sha256, raw), case: :lower),
        "derived_sha256" => Base.encode16(:crypto.hash(:sha256, derived), case: :lower),
        "container" => %{
          "header_bytes" => byte_size(@header),
          "trailer_bytes" => byte_size(@trailer)
        },
        "spans" => [
          span("raw-0", @a_offset, @frame_a, "ch-pc", 1000),
          span("raw-2", @b_offset, @frame_b, "ch-cnc", 3000)
        ],
        "losses" => [loss()]
      },
      Map.new(overrides)
    )
  end

  defp write_manifest(dir, evidence_map, overrides) do
    raw = File.read!(Path.join(dir, "raw.bin"))

    doc =
      Map.merge(
        %{
          "schema_version" => 1,
          "capture_id" => "capture-evidence-001",
          "scope" => "SYNTHETIC TEST CONSTRUCTION — not a real capture",
          "raw_source" => %{
            "path" => "raw.bin",
            "sha256" => Base.encode16(:crypto.hash(:sha256, raw), case: :lower),
            "bytes" => byte_size(raw)
          },
          "acquisition" => %{"tool" => "exunit-test", "version" => "1.0"},
          "line_settings" => %{"configured" => %{}, "measured" => %{}},
          "direction_mapping" => %{"pc_to_cnc" => "ch-pc", "cnc_to_pc" => "ch-cnc"},
          "evidence" => evidence_map,
          "derived_stream" => %{"path" => "stream.json", "transformation" => "synthetic export"}
        },
        Map.new(overrides)
      )

    path = Path.join(dir, "capture.manifest.json")

    File.write!(path, :json.encode(doc))

    path
  end

  defp build(dir, opts \\ []) do
    records = Keyword.get(opts, :records, [record_a(), gap_record(), record_b()])
    raw = Keyword.get(opts, :raw, raw_bytes())
    evidence_overrides = Keyword.get(opts, :evidence, %{})
    manifest_overrides = Keyword.get(opts, :manifest, %{})
    write_raw(dir, raw)
    write_stream(dir, records)
    write_manifest(dir, evidence(dir, evidence_overrides), manifest_overrides)
  end

  defp run_import(dir), do: Capture.import(Path.join(dir, "capture.manifest.json"))

  test "a consistent export is admitted and every raw byte is accounted once", %{dir: dir} do
    build(dir)
    raw_before = :crypto.hash(:sha256, File.read!(Path.join(dir, "raw.bin")))

    assert {:ok, imported} = run_import(dir)

    accounting = imported.evidence
    assert accounting.kind == :serial_bytes
    assert accounting.raw_bytes == byte_size(raw_bytes())
    assert accounting.payload_bytes == byte_size(@frame_a) + byte_size(@frame_b)
    assert accounting.loss_bytes == byte_size(@loss)
    assert accounting.container_bytes == byte_size(@header) + byte_size(@trailer)
    assert accounting.covered_bytes == accounting.raw_bytes
    assert accounting.spans == 2
    assert accounting.losses == 1
    assert accounting.excluded_record_ids == []
    assert imported.stream.session_id == "capture-evidence-001"

    # The raw source is rechecked and never modified.
    assert :crypto.hash(:sha256, File.read!(Path.join(dir, "raw.bin"))) == raw_before
  end

  test "an empty export of an intact raw recording is rejected", %{dir: dir} do
    build(dir, records: [], evidence: %{"spans" => [], "losses" => []})
    assert {:error, :empty_export} = run_import(dir)
  end

  test "a well-formed but unrelated payload is rejected", %{dir: dir} do
    unrelated = put_in(record_a(), ["hex"], hex(@unrelated))

    altered = put_in(record_a(), ["hex"], hex(@unrelated))

    build(dir,
      records: [unrelated, gap_record(), record_b()],
      evidence: %{
        "spans" => [
          span("raw-0", @a_offset, @unrelated, "ch-pc", 1000),
          span("raw-2", @b_offset, @frame_b, "ch-cnc", 3000)
        ]
      }
    )

    assert {:error, {:payload_mismatch, "raw-0"}} = run_import(dir)

    build(dir, records: [altered, gap_record(), record_b()])
    assert {:error, {:payload_mismatch, "raw-0"}} = run_import(dir)
  end

  test "an altered payload byte is rejected", %{dir: dir} do
    <<a::binary-size(10), byte, rest::binary>> = @frame_a
    tampered = <<a::binary-size(10), Bitwise.bxor(byte, 0x01), rest::binary>>
    build(dir, records: [put_in(record_a(), ["hex"], hex(tampered)), gap_record(), record_b()])
    assert {:error, {:payload_mismatch, "raw-0"}} = run_import(dir)
  end

  test "an omitted record without a declared loss leaves unaccounted bytes", %{dir: dir} do
    build(dir,
      records: [gap_record(), record_b()],
      evidence: %{"spans" => [span("raw-2", @b_offset, @frame_b, "ch-cnc", 3000)]}
    )

    assert {:error, {:unaccounted_bytes, @a_offset, bytes}} = run_import(dir)
    assert bytes == byte_size(@frame_a)
  end

  test "duplicated material is rejected", %{dir: dir} do
    # The same raw span exported twice under two record ids.
    duplicate = put_in(record_a(), ["source_id"], "raw-0-copy")

    build(dir,
      records: [record_a(), duplicate, gap_record(), record_b()],
      evidence: %{
        "spans" => [
          span("raw-0", @a_offset, @frame_a, "ch-pc", 1000),
          span("raw-0-copy", @a_offset, @frame_a, "ch-pc", 1000),
          span("raw-2", @b_offset, @frame_b, "ch-cnc", 3000)
        ]
      }
    )

    assert {:error, {:overlapping_spans, "raw-0-copy"}} = run_import(dir)

    # One record listed twice in the map.
    build(dir,
      evidence: %{
        "spans" => [
          span("raw-0", @a_offset, @frame_a, "ch-pc", 1000),
          span("raw-0", @a_offset, @frame_a, "ch-pc", 1000),
          span("raw-2", @b_offset, @frame_b, "ch-cnc", 3000)
        ]
      }
    )

    assert {:error, {:duplicate_span, "raw-0"}} = run_import(dir)
  end

  test "a reordered export is rejected", %{dir: dir} do
    earlier = put_in(record_b(), ["time_us"], 1000)
    later = put_in(record_a(), ["time_us"], 3000)

    build(dir,
      records: [earlier, later, put_in(gap_record(), ["time_us"], 3500)],
      evidence: %{
        "spans" => [
          span("raw-0", @a_offset, @frame_a, "ch-pc", 3000),
          span("raw-2", @b_offset, @frame_b, "ch-cnc", 1000)
        ]
      }
    )

    assert {:error, {:records_out_of_order, "raw-0"}} = run_import(dir)
  end

  test "a channel swap is rejected", %{dir: dir} do
    build(dir,
      evidence: %{
        "spans" => [
          span("raw-0", @a_offset, @frame_a, "ch-cnc", 1000),
          span("raw-2", @b_offset, @frame_b, "ch-pc", 3000)
        ]
      }
    )

    assert {:error, {:channel_mismatch, "raw-0", expected: "ch-pc", actual: "ch-cnc"}} =
             run_import(dir)
  end

  test "a known direction without a mapped channel is rejected", %{dir: dir} do
    build(dir, manifest: %{"direction_mapping" => %{"cnc_to_pc" => "ch-cnc"}})
    assert {:error, {:direction_not_mapped, "raw-0", :pc_to_cnc}} = run_import(dir)
  end

  test "a span time must agree with the record time", %{dir: dir} do
    build(dir,
      evidence: %{
        "spans" => [
          span("raw-0", @a_offset, @frame_a, "ch-pc", 9999),
          span("raw-2", @b_offset, @frame_b, "ch-cnc", 3000)
        ]
      }
    )

    assert {:error, {:span_time_mismatch, "raw-0"}} = run_import(dir)
  end

  test "losses must be marked as gaps in the export, and gaps must sit on a loss", %{dir: dir} do
    # Loss present in the map but the export presents the frames as contiguous.
    build(dir, records: [record_a(), record_b()])
    assert {:error, {:loss_without_gap_marker, "loss-1"}} = run_import(dir)

    # Gap marker without a loss reference.
    build(dir, records: [record_a(), Map.put(gap_record(), "context", %{}), record_b()])
    assert {:error, {:gap_without_loss_reference, "raw-1"}} = run_import(dir)

    # Gap marker referencing a loss that is not between its neighbours.
    build(dir,
      records: [record_a(), gap_record(), record_b()],
      evidence: %{"losses" => [Map.put(loss(), "raw_offset", @a_offset)]}
    )

    assert {:error, {:loss_outside_gap, "loss-1", "raw-1"}} = run_import(dir)
  end

  test "a loss beyond the declared bytes is unaccounted", %{dir: dir} do
    build(dir,
      evidence: %{
        "losses" => [%{"id" => "loss-1", "raw_offset" => @loss_offset, "raw_bytes" => 2}]
      }
    )

    assert {:error, {:unaccounted_bytes, offset, 1}} = run_import(dir)
    assert offset == @loss_offset + 2
  end

  test "uncertain bytes after a loss are excluded from qualified analysis", %{dir: dir} do
    build(dir,
      evidence: %{"losses" => [Map.put(loss(), "uncertain_after_bytes", byte_size(@frame_b))]}
    )

    assert {:ok, imported} = run_import(dir)
    assert imported.evidence.uncertain_bytes == byte_size(@frame_b)
    assert imported.evidence.excluded_record_ids == ["raw-2"]
  end

  test "container overhead is accounted separately and may not overlap payload", %{dir: dir} do
    build(dir,
      evidence: %{
        "container" => %{"header_bytes" => byte_size(@header) + 1, "trailer_bytes" => 0}
      }
    )

    assert {:error, {:overlapping_coverage, "container", "raw-0"}} = run_import(dir)
  end

  test "a manifest without an evidence map is not admitted as real evidence", %{dir: dir} do
    build(dir)

    doc =
      Path.join(dir, "capture.manifest.json")
      |> File.read!()
      |> :json.decode()
      |> Map.delete("evidence")

    File.write!(Path.join(dir, "capture.manifest.json"), :json.encode(doc))
    assert {:error, :evidence_map_required} = run_import(dir)
  end

  test "the evidence map is versioned, bound to both digests and to the serial class", %{dir: dir} do
    build(dir, evidence: %{"schema" => "nerveSCM.evidence-map.v2"})

    assert {:error, {:invalid_evidence_map, {:unsupported_schema, "nerveSCM.evidence-map.v2"}}} =
             run_import(dir)

    build(dir, evidence: %{"raw_sha256" => String.duplicate("0", 64)})
    assert {:error, {:evidence_raw_digest_mismatch, expected: _, actual: _}} = run_import(dir)

    # The export is edited after the map was written: the derived digest no longer binds.
    build(dir)

    File.write!(
      Path.join(dir, "stream.json"),
      :json.encode(%{
        "schema_version" => 1,
        "session" => "capture-evidence-001",
        "records" => [record_a(), gap_record(), record_b()]
      })
    )

    File.write!(Path.join(dir, "stream.json"), File.read!(Path.join(dir, "stream.json")) <> " ")
    assert {:error, {:evidence_derived_digest_mismatch, expected: _, actual: _}} = run_import(dir)

    build(dir, evidence: %{"kind" => "host_diagnostics"})
    assert {:error, {:evidence_class_not_admitted, "host_diagnostics"}} = run_import(dir)

    build(dir, evidence: %{"transform" => %{"tool" => "synthetic-exporter"}})

    assert {:error, {:invalid_evidence_map, {:missing_or_invalid, "version", nil}}} =
             run_import(dir)
  end

  test "a host counter journal is a different evidence class, never a recording manifest" do
    journal = %{
      "schema" => "host-diagnostics.journal.v1",
      "classification" => "field_metadata_only_not_serial_payload",
      "id" => "calibration-synthetic",
      "mode" => "counters",
      "samples" => 1
    }

    assert {:error, {:evidence_class_not_admitted, "field_metadata_only_not_serial_payload"}} =
             Manifest.validate(journal)

    empty = Map.delete(journal, "classification")

    assert {:error, {:evidence_class_not_admitted, "host-diagnostics.journal.v1"}} =
             Manifest.validate(empty)
  end

  # --- V8 (follow-up review of 1d5a01c): unproven loss scope is global ------
  #
  # The v1 loss schema binds offsets and lengths, not channels. A gap marker
  # therefore may not claim a direction: without an explicitly defined,
  # verified channel contract the loss scope is unproven and must be global.
  # Construction: one candidate frame split across two same-direction
  # records separated by a loss attributed to a direction.

  describe "V8 gap direction without a channel contract" do
    defp split_build(dir, gap_direction) do
      <<part1::binary-size(10), part2::binary>> = @frame_a
      loss_offset = byte_size(@header) + byte_size(part1)
      p2_offset = loss_offset + byte_size(@loss)
      raw = @header <> part1 <> @loss <> part2 <> @trailer

      gap =
        %{
          "source_id" => "raw-1",
          "origin" => "recorded",
          "layer" => "link",
          "direction" => gap_direction,
          "time_us" => 2000,
          "time_basis" => "measured",
          "gap" => true,
          "context" => %{"loss_ref" => "loss-1"},
          "source" => "synthetic test construction: recorder loss marker"
        }

      gap =
        if gap_direction == "unknown",
          do: gap,
          else: Map.put(gap, "direction_basis", "measured")

      records = [
        %{
          "source_id" => "raw-0",
          "origin" => "recorded",
          "layer" => "link",
          "direction" => "pc_to_cnc",
          "direction_basis" => "measured",
          "time_us" => 1000,
          "time_basis" => "measured",
          "hex" => hex(part1),
          "source" => "synthetic test construction: first half of a split frame"
        },
        gap,
        %{
          "source_id" => "raw-2",
          "origin" => "recorded",
          "layer" => "link",
          "direction" => "pc_to_cnc",
          "direction_basis" => "measured",
          "time_us" => 3000,
          "time_basis" => "measured",
          "hex" => hex(part2),
          "source" => "synthetic test construction: second half of a split frame"
        }
      ]

      write_raw(dir, raw)
      stream_path = write_stream(dir, records)

      evidence_map = %{
        "schema" => "nerveSCM.evidence-map.v1",
        "kind" => "serial_bytes",
        "transform" => %{"tool" => "synthetic-exporter", "version" => "1.0.0"},
        "raw_sha256" => Base.encode16(:crypto.hash(:sha256, raw), case: :lower),
        "derived_sha256" =>
          Base.encode16(:crypto.hash(:sha256, File.read!(stream_path)), case: :lower),
        "container" => %{
          "header_bytes" => byte_size(@header),
          "trailer_bytes" => byte_size(@trailer)
        },
        "spans" => [
          span("raw-0", byte_size(@header), part1, "ch-pc", 1000),
          span("raw-2", p2_offset, part2, "ch-pc", 3000)
        ],
        "losses" => [
          %{"id" => "loss-1", "raw_offset" => loss_offset, "raw_bytes" => byte_size(@loss)}
        ]
      }

      write_manifest(dir, evidence_map, %{})
    end

    test "a loss may not be attributed to the opposite direction of the split frame", %{dir: dir} do
      split_build(dir, "cnc_to_pc")

      assert {:error, {:gap_direction_not_evidenced, "raw-1", :cnc_to_pc}} = run_import(dir)
    end

    test "even the split frame's own direction is unproven without a channel contract", %{
      dir: dir
    } do
      split_build(dir, "pc_to_cnc")

      assert {:error, {:gap_direction_not_evidenced, "raw-1", :pc_to_cnc}} = run_import(dir)
    end

    test "an unscoped (unknown-direction) gap on the same construction is admitted", %{dir: dir} do
      split_build(dir, "unknown")

      assert {:ok, imported} = run_import(dir)
      assert imported.evidence.gap_markers == 1
      assert imported.evidence.excluded_record_ids == []
    end
  end

  # --- V9 bonus (follow-up review): uncertain bytes are a union -------------

  test "overlapping uncertain ranges are counted as their union, never double-counted", %{
    dir: dir
  } do
    # header | A 21 | loss1 3 | B 21 | loss2 3 | trailer  (54 raw bytes).
    # loss1 declares 26 uncertain bytes after it: [28, 54).
    # loss2 declares 2 uncertain bytes after it:  [52, 54) — inside loss1's.
    loss2_offset = @b_offset + byte_size(@frame_b)
    raw = @header <> @frame_a <> @loss <> @frame_b <> @loss <> @trailer

    gap2 =
      Map.merge(gap_record(), %{
        "source_id" => "raw-3",
        "time_us" => 4000,
        "context" => %{"loss_ref" => "loss-2"}
      })

    build(dir,
      records: [record_a(), gap_record(), record_b(), gap2],
      raw: raw,
      evidence: %{
        "losses" => [
          Map.put(loss(), "uncertain_after_bytes", 26),
          %{
            "id" => "loss-2",
            "raw_offset" => loss2_offset,
            "raw_bytes" => byte_size(@loss),
            "uncertain_after_bytes" => 2
          }
        ]
      }
    )

    assert {:ok, imported} = run_import(dir)
    # Union [28, 54) = 26 bytes; the naive sum would report 28.
    assert imported.evidence.uncertain_bytes == 26
    assert imported.evidence.excluded_record_ids == ["raw-2"]
    assert imported.evidence.uncertain_bytes <= imported.evidence.raw_bytes
  end
end
