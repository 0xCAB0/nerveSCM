defmodule ScmRecord.Capture.Manifest do
  @moduledoc """
  Pure validation of a private capture manifest (schema version 1).

  A manifest identifies one authorized recording session and keeps the
  facts about its acquisition explicit and separated:

    * `capture_id`      — pseudonymous capture/session identity (no owner
                          names, machine serials or job designs);
    * `scope`           — free-text label of what this material is;
    * `raw_source`      — the untouched original recording: relative `path`,
                          `sha256` and `bytes`;
    * `acquisition`     — the recording `tool` and `version`;
    * `line_settings`   — three strictly separated tiers (2026-12-27 field
                          findings: a configured rate, a host-reported
                          active rate and a wire measurement are three
                          different facts):
                          * `configured` (required) — what the software was
                            set to (registry export, INI, configuration UI);
                          * `software_reported` (optional, default `%{}`) —
                            what the host software reports as *active*
                            (e.g. driver/WMI queries). This is a software
                            observation, never an electrical measurement;
                          * `measured` (required) — what was electrically or
                            independently measured on the wire. Unknown
                            values stay unknown — an empty `measured` map
                            means nothing was measured.
                          Each tier may carry an optional `evidence` map
                          (`source` — evidence ids/locators, string or list;
                          `observed_at` — time string or null when unknown;
                          `confidence` — free-text qualification), validated
                          and normalized to atom keys when present (unknown
                          fields become `nil`). A baud rate in one tier is never
                          evidence for another, and serial settings never
                          select framing, roles, addresses or the BCC rule;
    * `direction_mapping` — optional map of direction to acquisition
                          channel;
    * `timebase`        — optional `kind` (`monotonic`, `wallclock`,
                          `unknown`) and `resolution_us` (null if unknown);
    * `loss_indicators` — optional list of framing/parity/loss markers
                          reported by the acquisition tool;
    * `operator_observations` — separately timestamped operator notes with
                          privacy-safe ids (`id`, `time`, `note`);
    * `derived_stream`  — the replay-stream export derived from the raw
                          recording: relative `path` and the
                          `transformation` that produced it.

  Nothing here reads files or touches a device; see `ScmRecord.Capture`
  for the read-only import that verifies the raw source against this
  manifest.
  """

  @schema_version 1

  def schema_version, do: @schema_version

  @doc "Validates a decoded manifest map. Returns `{:ok, map}` or `{:error, reason}`."
  def validate(doc) when is_map(doc) do
    with :ok <- check_evidence_class(doc),
         :ok <- check_version(doc),
         {:ok, capture_id} <- fetch_string(doc, "capture_id"),
         {:ok, scope} <- fetch_string(doc, "scope"),
         {:ok, raw_source} <- fetch_raw_source(doc),
         {:ok, acquisition} <- fetch_acquisition(doc),
         {:ok, line_settings} <- fetch_line_settings(doc),
         {:ok, derived_stream} <- fetch_derived_stream(doc),
         {:ok, direction_mapping} <- fetch_optional_map(doc, "direction_mapping"),
         {:ok, timebase} <- fetch_timebase(doc),
         {:ok, loss_indicators} <- fetch_loss_indicators(doc),
         {:ok, observations} <- fetch_observations(doc),
         {:ok, evidence} <- fetch_evidence(doc) do
      {:ok,
       %{
         schema_version: @schema_version,
         capture_id: capture_id,
         scope: scope,
         raw_source: raw_source,
         acquisition: acquisition,
         line_settings: line_settings,
         derived_stream: derived_stream,
         direction_mapping: direction_mapping,
         timebase: timebase,
         loss_indicators: loss_indicators,
         operator_observations: observations,
         evidence: evidence
       }}
    end
  end

  def validate(_doc), do: {:error, :manifest_must_be_a_map}

  defp check_version(%{"schema_version" => @schema_version}), do: :ok

  defp check_version(%{"schema_version" => v}),
    do: {:error, {:unsupported_manifest_version, v}}

  defp check_version(_), do: {:error, :missing_manifest_version}

  # Evidence class (review V1/S02): a serial byte recording is the only
  # material this manifest describes. A host counter journal declares its own
  # schema and classification; it is metadata, never a recording, whatever
  # its file is named.
  defp check_evidence_class(doc) do
    classification = Map.get(doc, "classification")
    schema = Map.get(doc, "schema")

    cond do
      is_binary(classification) and String.contains?(classification, "not_serial_payload") ->
        {:error, {:evidence_class_not_admitted, classification}}

      is_binary(schema) and String.starts_with?(schema, "host-diagnostics") ->
        {:error, {:evidence_class_not_admitted, schema}}

      true ->
        :ok
    end
  end

  # The evidence map (S02) is optional for a manifest to be *valid*, but
  # `ScmRecord.Capture.import/1` refuses to import without it.
  defp fetch_evidence(doc) do
    case denull(Map.get(doc, "evidence")) do
      nil -> {:ok, nil}
      map when is_map(map) -> ScmRecord.Capture.Evidence.validate_map(map)
      other -> {:error, {:invalid_evidence_map, {:map_required, other}}}
    end
  end

  defp fetch_string(doc, key) do
    case Map.get(doc, key) do
      s when is_binary(s) and s != "" -> {:ok, s}
      other -> {:error, {:missing_or_invalid, key, other}}
    end
  end

  defp fetch_raw_source(doc) do
    with {:ok, raw} <- fetch_map(doc, "raw_source"),
         {:ok, path} <- fetch_string(raw, "path"),
         {:ok, sha256} <- fetch_string(raw, "sha256"),
         :ok <- check_sha256(sha256),
         {:ok, bytes} <- fetch_non_neg_integer(raw, "bytes") do
      {:ok, %{path: path, sha256: String.downcase(sha256), bytes: bytes}}
    end
  end

  defp check_sha256(hash) do
    if Regex.match?(~r/^[0-9a-fA-F]{64}$/, hash) do
      :ok
    else
      {:error, {:invalid_sha256, hash}}
    end
  end

  defp fetch_acquisition(doc) do
    with {:ok, acq} <- fetch_map(doc, "acquisition"),
         {:ok, tool} <- fetch_string(acq, "tool"),
         {:ok, version} <- fetch_string(acq, "version") do
      {:ok, %{tool: tool, version: version}}
    end
  end

  # Three tiers kept strictly apart: a configured baud rate is never
  # evidence of the host-reported active one, and neither is an electrical
  # wire measurement. `software_reported` is optional so schema-1 manifests
  # written before the 2026-12-27 field findings stay valid.
  defp fetch_line_settings(doc) do
    with {:ok, settings} <- fetch_map(doc, "line_settings"),
         {:ok, configured} <- fetch_settings_tier(settings, "configured", :required),
         {:ok, reported} <- fetch_settings_tier(settings, "software_reported", :optional),
         {:ok, measured} <- fetch_settings_tier(settings, "measured", :required),
         {:ok, measured} <- validate_measured(measured, [configured, reported]) do
      {:ok, %{configured: configured, software_reported: reported, measured: measured}}
    end
  end

  defp fetch_settings_tier(settings, key, requirement) do
    case Map.get(settings, key) do
      m when is_map(m) ->
        with {:ok, evidence} <- normalize_tier_evidence(m, key) do
          {:ok, if(evidence, do: Map.put(m, "evidence", evidence), else: m)}
        end

      nil when requirement == :optional ->
        {:ok, %{}}

      other ->
        {:error, {:missing_or_invalid, key, other}}
    end
  end

  # The measured tier passes the one shared provenance policy (S04 / V3):
  # an empty map is valid; a measurement needs complete evidence that is not
  # also a configured or software-reported source.
  defp validate_measured(measured, other_tiers) do
    case ScmRecord.Capture.Provenance.validate_measured(measured, other_tiers) do
      {:ok, validated} when validated == %{} ->
        {:ok, validated}

      {:ok, validated} ->
        # Evidence uses atom keys here, as in the other tiers.
        evidence =
          Map.new(validated["evidence"], fn {key, value} ->
            {String.to_existing_atom(key), value}
          end)

        {:ok, Map.put(validated, "evidence", evidence)}

      {:error, detail} ->
        {:error, {:measured_provenance_invalid, detail}}
    end
  end

  @evidence_fields ["source", "observed_at", "confidence"]

  # Evidence, when present, is validated and normalized to
  # `%{source: ..., observed_at: ... | nil, confidence: ... | nil}` so
  # unknown times/qualifications are `nil`, never the JSON `:null` atom.
  defp normalize_tier_evidence(tier, key) do
    case Map.get(tier, "evidence") do
      nil ->
        {:ok, nil}

      ev when is_map(ev) ->
        with :ok <- check_evidence_fields(ev, key),
             {:ok, source} <- evidence_source(ev, key),
             {:ok, observed_at} <- evidence_optional_string(ev, "observed_at", key),
             {:ok, confidence} <- evidence_optional_string(ev, "confidence", key) do
          {:ok, %{source: source, observed_at: observed_at, confidence: confidence}}
        end

      other ->
        {:error, {:invalid_line_settings_evidence, key, {:evidence_must_be_a_map, other}}}
    end
  end

  defp check_evidence_fields(ev, key) do
    case Map.keys(ev) -- @evidence_fields do
      [] -> :ok
      unknown -> {:error, {:invalid_line_settings_evidence, key, {:unknown_fields, unknown}}}
    end
  end

  defp evidence_source(ev, key) do
    case Map.get(ev, "source") do
      s when is_binary(s) and s != "" ->
        {:ok, s}

      list when is_list(list) and list != [] ->
        if Enum.all?(list, &(is_binary(&1) and &1 != "")) do
          {:ok, list}
        else
          {:error, {:invalid_line_settings_evidence, key, {:invalid_source, list}}}
        end

      other ->
        {:error, {:invalid_line_settings_evidence, key, {:invalid_source, other}}}
    end
  end

  defp evidence_optional_string(ev, field, key) do
    case denull(Map.get(ev, field)) do
      nil -> {:ok, nil}
      s when is_binary(s) and s != "" -> {:ok, s}
      other -> {:error, {:invalid_line_settings_evidence, key, {:invalid_field, field, other}}}
    end
  end

  defp fetch_derived_stream(doc) do
    with {:ok, derived} <- fetch_map(doc, "derived_stream"),
         {:ok, path} <- fetch_string(derived, "path"),
         {:ok, transformation} <- fetch_string(derived, "transformation") do
      {:ok, %{path: path, transformation: transformation}}
    end
  end

  defp fetch_optional_map(doc, key) do
    case denull(Map.get(doc, key)) do
      nil -> {:ok, %{}}
      m when is_map(m) -> {:ok, m}
      other -> {:error, {:invalid_field, key, other}}
    end
  end

  defp fetch_timebase(doc) do
    case denull(Map.get(doc, "timebase")) do
      nil ->
        {:ok, %{kind: :unknown, resolution_us: nil}}

      tb when is_map(tb) ->
        kind = Map.get(tb, "kind", "unknown")
        resolution = denull(Map.get(tb, "resolution_us"))

        cond do
          kind not in ["monotonic", "wallclock", "unknown"] ->
            {:error, {:invalid_timebase_kind, kind}}

          not (is_nil(resolution) or (is_integer(resolution) and resolution > 0)) ->
            {:error, {:invalid_timebase_resolution, resolution}}

          true ->
            {:ok, %{kind: String.to_existing_atom(kind), resolution_us: resolution}}
        end

      other ->
        {:error, {:invalid_field, "timebase", other}}
    end
  end

  defp fetch_loss_indicators(doc) do
    case denull(Map.get(doc, "loss_indicators")) do
      nil -> {:ok, []}
      list when is_list(list) -> {:ok, list}
      other -> {:error, {:invalid_field, "loss_indicators", other}}
    end
  end

  defp fetch_observations(doc) do
    case denull(Map.get(doc, "operator_observations")) do
      nil ->
        {:ok, []}

      list when is_list(list) ->
        list
        |> Enum.with_index()
        |> Enum.reduce_while({:ok, []}, fn {obs, index}, {:ok, acc} ->
          with {:ok, id} <- fetch_string(obs, "id"),
               {:ok, time} <- fetch_string(obs, "time"),
               {:ok, note} <- fetch_string(obs, "note") do
            {:cont, {:ok, [%{id: id, time: time, note: note} | acc]}}
          else
            {:error, reason} -> {:halt, {:error, {:invalid_observation, index, reason}}}
          end
        end)
        |> case do
          {:ok, reversed} -> {:ok, Enum.reverse(reversed)}
          error -> error
        end

      other ->
        {:error, {:invalid_field, "operator_observations", other}}
    end
  end

  defp fetch_map(doc, key) do
    case Map.get(doc, key) do
      m when is_map(m) -> {:ok, m}
      other -> {:error, {:missing_or_invalid, key, other}}
    end
  end

  defp fetch_non_neg_integer(doc, key) do
    case Map.get(doc, key) do
      n when is_integer(n) and n >= 0 -> {:ok, n}
      other -> {:error, {:missing_or_invalid, key, other}}
    end
  end

  # OTP's :json decodes JSON null as the atom :null; treat it as absent.
  defp denull(:null), do: nil
  defp denull(value), do: value
end

defmodule ScmRecord.Capture do
  @moduledoc """
  Read-only import of an authorized private recording (Sprint 3A).

  This is the **distinct recorded-analysis source**, deliberately separate
  from the synthetic fixture selector: real captures and their manifests
  live in a private, git-ignored directory (default `.private/captures`,
  configurable via `:capture_dir`), never in `test/fixtures`, logs or CI
  artifacts.

  `import/1` reads a capture manifest, verifies the untouched raw source
  against its recorded SHA-256 and size, then loads the derived replay
  stream through the strict `ScmRecord.Replay.load_stream/1` contract.
  The derived stream must consist of `:recorded` records and its session
  identity must equal the manifest's `capture_id`. Since S02 the export
  must also pass `ScmRecord.Capture.Evidence.admit/4`: an evidence map
  accounts for every raw byte once, and the raw source is rechecked at the
  end. Nothing is ever written, moved or repaired; the raw recording is
  only read.

  Storage boundary (S04, tightened by V11): the approved capture root
  (`capture_dir/0`) is resolved and the manifest's containment is enforced
  **before the manifest is read at all**; the raw source and export paths
  are likewise checked before their reads. No path component below the root
  may be a symbolic link — redirection is refused, not followed. Every file
  must be a regular file, is stat-bounded before reading, and the bytes
  actually read must match the stat size. The export is read **once**: the
  same binary is parsed (`Replay.parse_stream/1`) and hashed, so the derived
  digest binds exactly the bytes that were parsed.

  Captures are immutable private evidence: nothing here writes, moves or
  repairs them. A source that changes during import is detected — the raw
  recording is rehashed at the end, and any stat/read size disagreement is
  rejected rather than trusted.

  `list/1` reports **candidates**, never certified captures: it enforces
  the same root/symlink boundary before reading, and validates manifest
  shape only — admission of the bytes happens exclusively in `import/1`.

  There is no transport here: importing a recording never opens a device,
  port or socket, and nothing is transmitted anywhere.
  """

  alias ScmRecord.Capture.Manifest
  alias ScmRecord.Replay

  @doc """
  Imports the capture described by the manifest at `manifest_path`.

  Returns `{:ok, %{manifest: manifest, stream: stream, raw_sha256: hash,
  evidence: accounting}}` or `{:error, reason}` with an actionable reason.
  Relative paths inside the manifest resolve against the manifest's
  directory.

  The returned stream is the **diagnostic view**: it preserves every
  admitted record, including those intersecting uncertain bytes
  (`evidence.excluded_record_ids`). Recorded replay must consume the
  qualified stream from `ScmRecord.Capture.Qualification.qualify/1`, never
  this one directly.
  """
  def import(manifest_path) when is_binary(manifest_path) do
    # V11: the storage boundary is resolved and enforced before any read.
    with {:ok, root} <- capture_dir(),
         :ok <- check_inside(root, manifest_path),
         {:ok, body} <- read_bounded(manifest_path),
         {:ok, doc} <- decode_json(body),
         {:ok, manifest} <- Manifest.validate(doc),
         :ok <- require_evidence(manifest),
         base_dir = Path.dirname(manifest_path),
         raw_path = Path.expand(manifest.raw_source.path, base_dir),
         :ok <- check_inside(root, raw_path),
         {:ok, raw} <- read_raw(raw_path, manifest.raw_source),
         {:ok, hash} <- raw_digest(raw, manifest.raw_source, raw_path),
         stream_path = Path.expand(manifest.derived_stream.path, base_dir),
         :ok <- check_inside(root, stream_path),
         # One bounded read: the same bytes are parsed and hashed, so the
         # derived digest binds exactly the export the stream came from.
         {:ok, export} <- read_bounded(stream_path),
         {:ok, stream} <- Replay.parse_stream(export),
         :ok <- check_recorded(stream),
         :ok <- check_session(stream, manifest.capture_id),
         derived_hash = Base.encode16(:crypto.hash(:sha256, export), case: :lower),
         {:ok, accounting} <-
           ScmRecord.Capture.Evidence.admit(raw, stream, manifest, derived_hash),
         {:ok, ^hash} <- verify_raw(raw_path, manifest.raw_source) do
      {:ok, %{manifest: manifest, stream: stream, raw_sha256: hash, evidence: accounting}}
    end
  end

  defp require_evidence(%{evidence: %{}}), do: :ok
  defp require_evidence(_manifest), do: {:error, :evidence_map_required}

  @doc """
  Lists capture **candidates** as `[%{capture_id: id, path: path}]`, sorted
  by id. With no argument the directory is the approved capture root; an
  explicit directory must lie inside that root. An unresolved or relative
  root, or a directory outside it, is reported as `{:error, reason}`
  instead of a guess (V11).

  A listed candidate is not an admitted capture: listing enforces the
  root/symlink boundary before reading and validates manifest **shape**
  only. Byte-level admission happens exclusively in `import/1`. Invalid
  manifests, redirected candidates and host journals are skipped.
  """
  def list(dir \\ nil)

  def list(nil) do
    with {:ok, dir} <- capture_dir() do
      list(dir)
    end
  end

  def list(dir) when is_binary(dir) do
    with {:ok, root} <- capture_dir(),
         expanded = Path.expand(dir),
         :ok <- check_inside(root, expanded) do
      expanded
      |> Path.join("*.manifest.json")
      |> Path.wildcard()
      |> Enum.flat_map(fn path ->
        with :ok <- check_inside(root, path),
             {:ok, body} <- read_bounded(path),
             {:ok, doc} <- decode_json(body),
             {:ok, manifest} <- Manifest.validate(doc) do
          [%{capture_id: manifest.capture_id, path: path}]
        else
          _ -> []
        end
      end)
      |> Enum.sort_by(& &1.capture_id)
    end
  end

  @doc """
  The approved capture root as `{:ok, absolute_path}` or `{:error, reason}`.

  An explicit `:capture_dir` setting wins and **must be absolute**: a
  relative setting would depend on the working directory. Otherwise the
  root is `<repository root>/.private/captures`, where the repository root
  is the nearest ancestor of this application that carries both a Git
  marker and this project's `app/mix.exs` signature. That holds in a
  regular checkout and in a Git worktree. Without such an ancestor (an
  unpacked archive, or a build tree outside the repository) discovery
  fails with `{:capture_root_unresolved, app_dir, depth}`; nothing is
  guessed and nothing resolves to the filesystem root.
  """
  def capture_dir do
    case Application.get_env(:scm_record, :capture_dir) do
      nil ->
        default_capture_dir()

      dir when is_binary(dir) and dir != "" ->
        if Path.type(dir) == :absolute,
          do: {:ok, Path.expand(dir)},
          else: {:error, {:capture_dir_must_be_absolute, dir}}

      other ->
        {:error, {:invalid_capture_dir, other}}
    end
  end

  @doc """
  Locates the repository root above `app_dir` (default: this application's
  build location). Returns `{:ok, root}` or `{:error, reason}`; pure
  discovery, nothing is created.
  """
  def capture_root(app_dir \\ Application.app_dir(:scm_record)) when is_binary(app_dir) do
    find_repository_root(Path.expand(app_dir), 0)
  end

  @default_capture_dir ".private/captures"
  @ancestor_search_limit 16
  @root_signature Path.join("app", "mix.exs")

  defp default_capture_dir do
    with {:ok, root} <- capture_root() do
      {:ok, Path.join(root, @default_capture_dir)}
    end
  end

  defp find_repository_root(dir, depth) when depth < @ancestor_search_limit do
    if repository?(dir) do
      {:ok, dir}
    else
      find_repository_root(Path.dirname(dir), depth + 1)
    end
  end

  defp find_repository_root(app_dir, _depth),
    do: {:error, {:capture_root_unresolved, app_dir, @ancestor_search_limit}}

  # A Git marker alone is not enough: any enclosing Git directory would
  # qualify. The project signature must be present as well.
  defp repository?(dir) do
    git_marker?(dir) and File.regular?(Path.join(dir, @root_signature))
  end

  defp git_marker?(dir) do
    marker = Path.join(dir, ".git")
    File.dir?(marker) or File.regular?(marker)
  end

  # --- storage boundary (review V4 / S04) ----------------------------------
  #
  # Every path an import touches (the manifest, the raw source and the
  # export) must lie inside the approved root, and no component from the
  # root downwards may be a symbolic link, so a link inside the root cannot
  # redirect a read outside it. Symlink resolution is deliberately strict
  # rather than canonicalising: a redirected path is refused, not followed.

  defp check_inside(root, path) do
    root = Path.expand(root)
    path = Path.expand(path)

    with :ok <- check_prefix(root, path) do
      check_no_symlink(root, path)
    end
  end

  defp check_prefix(root, path) do
    if path == root or String.starts_with?(path, root <> "/"),
      do: :ok,
      else: {:error, {:path_outside_approved_root, path}}
  end

  defp check_no_symlink(root, path) do
    root
    |> relative_components(path)
    |> Enum.reduce_while(:ok, fn component, :ok ->
      case File.read_link(component) do
        {:ok, _target} -> {:halt, {:error, {:path_redirects_outside_approved_root, component}}}
        {:error, _reason} -> {:cont, :ok}
      end
    end)
  end

  # The root itself and each path component below it, in order.
  defp relative_components(root, path) do
    Path.relative_to(path, root)
    |> Path.split()
    |> Enum.reject(&(&1 in [".", "/", ""]))
    |> Enum.map_reduce(root, fn segment, parent ->
      component = Path.join(parent, segment)
      {component, component}
    end)
    |> elem(0)
    |> List.insert_at(0, root)
  end

  # One bounded read of a regular file: the type and size are verified
  # before reading, and the bytes actually read must match the stat size,
  # so a file replaced between stat and read is rejected, not trusted (V11).
  defp read_bounded(path) do
    max = Replay.max_stream_bytes()

    case File.stat(path) do
      {:ok, %{type: :regular, size: size}} when size > max ->
        {:error, {:oversized_file, path, size, max}}

      {:ok, %{type: :regular, size: size}} ->
        with {:ok, body} <- read_file(path),
             :ok <- check_unchanged(path, size, body) do
          {:ok, body}
        end

      {:ok, %{type: type}} ->
        {:error, {:not_a_regular_file, path, type}}

      {:error, reason} ->
        {:error, {:unreadable_file, path, reason}}
    end
  end

  defp read_file(path) do
    case File.read(path) do
      {:ok, body} -> {:ok, body}
      {:error, reason} -> {:error, {:unreadable_file, path, reason}}
    end
  end

  defp check_unchanged(path, expected, body) do
    if byte_size(body) == expected,
      do: :ok,
      else:
        {:error, {:file_changed_during_read, path, expected: expected, actual: byte_size(body)}}
  end

  defp decode_json(body) do
    {:ok, :json.decode(body)}
  rescue
    e -> {:error, {:invalid_json, Exception.message(e)}}
  end

  # The raw source is read read-only after its declared size is confirmed,
  # and its content hash is checked against the manifest. The original
  # recording is never modified.
  @max_raw_bytes 64 * 1024 * 1024

  @doc "Largest raw source that will be read and hashed in one piece."
  def max_raw_bytes, do: Application.get_env(:scm_record, :max_raw_bytes, @max_raw_bytes)

  defp read_raw(path, %{bytes: expected_bytes}) do
    with {:ok, %{type: type, size: size}} <- stat(path),
         :ok <- check_regular(path, type),
         :ok <- check_raw_bound(size, path),
         :ok <- check_size(size, expected_bytes, path),
         {:ok, body} <- read(path),
         :ok <- check_unchanged(path, size, body) do
      {:ok, body}
    end
  end

  defp check_regular(_path, :regular), do: :ok
  defp check_regular(path, type), do: {:error, {:not_a_regular_file, path, type}}

  # The raw source is hashed in one piece, so its size is bounded before
  # anything is read. Streaming would need an open file handle, which the
  # library's no-write-path guard forbids; a larger recording needs a
  # separately reviewed importer.
  defp check_raw_bound(size, path) do
    max = max_raw_bytes()

    if size <= max,
      do: :ok,
      else: {:error, {:oversized_raw_source, path, size, max}}
  end

  defp raw_digest(body, %{sha256: expected}, path) do
    hash = :crypto.hash(:sha256, body) |> Base.encode16(case: :lower)

    if hash == expected do
      {:ok, hash}
    else
      {:error, {:raw_hash_mismatch, path, expected: expected, actual: hash}}
    end
  end

  defp verify_raw(path, spec) do
    with {:ok, body} <- read_raw(path, spec) do
      raw_digest(body, spec, path)
    end
  end

  defp stat(path) do
    case File.stat(path) do
      {:ok, stat} -> {:ok, stat}
      {:error, reason} -> {:error, {:unreadable_raw_source, path, reason}}
    end
  end

  defp read(path) do
    case File.read(path) do
      {:ok, body} -> {:ok, body}
      {:error, reason} -> {:error, {:unreadable_raw_source, path, reason}}
    end
  end

  defp check_size(size, expected, _path) when size == expected, do: :ok

  defp check_size(size, expected, path),
    do: {:error, {:raw_size_mismatch, path, expected: expected, actual: size}}

  defp check_recorded(%Replay{records: records}) do
    if Enum.all?(records, &(&1.origin == :recorded)) do
      :ok
    else
      {:error, :import_requires_recorded_origin}
    end
  end

  defp check_session(%Replay{session_id: session}, capture_id) when session == capture_id, do: :ok

  defp check_session(%Replay{session_id: session}, capture_id),
    do: {:error, {:capture_session_mismatch, expected: capture_id, actual: session}}
end
