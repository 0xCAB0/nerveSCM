defmodule ScmRecorder.Export do
  @moduledoc """
  Pure builders for the derived export, the evidence map and the manifest.

  The export targets the existing admission pipeline exactly:

    * `ScmRecord.Replay.parse_stream/1` — schema version 1, `recorded`
      origin with a session identity, link-layer records of ≤ 512 bytes,
      monotonic non-decreasing `time_us`, gap markers without payload and
      with `context.loss_ref`, direction `unknown` (single channel);
    * `ScmRecord.Capture.Evidence.admit/4` — `nerveSCM.evidence-map.v1`
      whose spans tile the raw file byte-for-byte (container 0/0), with
      zero-byte losses for discontinuities of unknown quantity;
    * `ScmRecord.Capture.Manifest.validate/1` — schema 1, three line-setting
      tiers kept apart: the recorder's port configuration is `configured`
      only; `software_reported` and `measured` stay empty unless separately
      supplied. Nothing is claimed as measured by this tool.

  Documents are string-keyed maps; OTP `:json.encode/1` sorts map keys, so
  the output bytes are deterministic and the derived digest binds them.

  `origin: "recorded"` describes the acquisition path (bytes received
  through the recorder), not machine provenance: synthetic bench sessions
  carry an explicit synthetic `scope` and `source` label and must never be
  presented as machine evidence.
  """

  @channel "ch-0"
  @transformation "scm-recorder: raw received-chunk concatenation -> schema-1 link records (<=512 B payloads); monotonic-us timebase elapsed from session start; zero-byte losses mark discontinuities of unknown quantity; single channel, direction unknown"

  def channel, do: @channel

  @doc """
  Builds `{export_binary, manifest_map}` from the finished session state
  and metadata. `raw_sha256` is the digest of the exact raw file.
  """
  def build(state, meta) do
    records = Enum.map(state.records, &record_json(&1, meta.source_label))
    spans = Enum.map(state.spans, &span_json/1)
    losses = Enum.map(state.losses, &loss_json/1)

    export_doc = %{
      "schema_version" => 1,
      "session" => meta.capture_id,
      "label" => meta.scope,
      "records" => records
    }

    export = encode(export_doc)
    derived_sha256 = sha256(export)

    evidence = %{
      "schema" => "nerveSCM.evidence-map.v1",
      "kind" => "serial_bytes",
      "transform" => %{"tool" => ScmRecorder.tool(), "version" => ScmRecorder.version()},
      "raw_sha256" => meta.raw_sha256,
      "derived_sha256" => derived_sha256,
      "container" => %{"header_bytes" => 0, "trailer_bytes" => 0},
      "spans" => spans,
      "losses" => losses
    }

    manifest = %{
      "schema_version" => 1,
      "capture_id" => meta.capture_id,
      "scope" => meta.scope,
      "raw_source" => %{
        "path" => "raw.bin",
        "sha256" => meta.raw_sha256,
        "bytes" => state.raw_bytes
      },
      "acquisition" => %{"tool" => ScmRecorder.tool(), "version" => ScmRecorder.version()},
      "line_settings" => meta.line_settings,
      "derived_stream" => %{"path" => "export.json", "transformation" => @transformation},
      "direction_mapping" => %{},
      "timebase" => %{"kind" => "monotonic", "resolution_us" => 1},
      "loss_indicators" => meta.loss_indicators,
      "operator_observations" => [],
      "evidence" => evidence,
      "closed" => meta.closed,
      "stop_reason" => meta.stop_reason,
      "session_start_utc" => meta.start_utc,
      "session_stop_utc" => meta.stop_utc
    }

    {export, manifest}
  end

  @doc "The configured-tier line settings for the port options actually used."
  def line_settings(port_opts, start_utc) do
    %{
      "configured" => %{
        "baud" => json_value(Keyword.get(port_opts, :speed)),
        "data_bits" => json_value(Keyword.get(port_opts, :data_bits)),
        "parity" => port_opts |> Keyword.get(:parity) |> parity_text(),
        "stop_bits" => json_value(Keyword.get(port_opts, :stop_bits)),
        "evidence" => %{
          "source" => "scm-recorder port configuration (software-set; not a wire measurement)",
          "observed_at" => start_utc,
          "confidence" => "configured only"
        }
      },
      "software_reported" => %{},
      "measured" => %{}
    }
  end

  defp parity_text(nil), do: :null
  defp parity_text(parity), do: Atom.to_string(parity)

  # OTP :json encodes the atom :null as JSON null; nil would become "nil".
  defp json_value(nil), do: :null
  defp json_value(value), do: value

  defp record_json(%{gap: true} = record, label) do
    %{
      "source_id" => record.source_id,
      "origin" => "recorded",
      "layer" => "link",
      "direction" => "unknown",
      "time_us" => record.time_us,
      "gap" => true,
      "context" => %{"loss_ref" => record.loss_ref},
      "source" => label,
      "time_basis" => "measured"
    }
  end

  defp record_json(record, label) do
    %{
      "source_id" => record.source_id,
      "origin" => "recorded",
      "layer" => "link",
      "direction" => "unknown",
      "time_us" => record.time_us,
      "hex" => spaced_hex(record.payload),
      "source" => label,
      "time_basis" => "measured"
    }
  end

  defp span_json(span) do
    %{
      "record_id" => span.record_id,
      "raw_offset" => span.raw_offset,
      "raw_bytes" => span.raw_bytes,
      "channel" => @channel,
      "time_us" => span.time_us
    }
  end

  defp loss_json(loss) do
    %{
      "id" => loss.id,
      "raw_offset" => loss.raw_offset,
      "raw_bytes" => loss.raw_bytes,
      "uncertain_after_bytes" => loss.uncertain_after_bytes
    }
  end

  @doc "Lowercase hex with a space between byte pairs (fixture style)."
  def spaced_hex(bytes) when is_binary(bytes) do
    bytes
    |> Base.encode16(case: :lower)
    |> String.replace(~r/(..)/, "\\1 ")
    |> String.trim()
  end

  def encode(doc), do: doc |> :json.encode() |> IO.iodata_to_binary()

  def sha256(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
end
