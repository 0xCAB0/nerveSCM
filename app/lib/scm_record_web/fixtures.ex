defmodule ScmRecordWeb.Fixtures do
  @moduledoc """
  Discovers the synthetic replay streams available for selection in the
  local viewer.

  Only files that pass `ScmRecord.Replay.load_stream/1` (the same strict
  validation used by the engine: envelope, hex, time base, bounds) **and
  contain exclusively synthetic/derived records** are listed. Recorded
  streams are deliberately excluded: real captures are analyzed through
  the separate, explicit private import path (`ScmRecord.Capture`), never
  through the synthetic fixture selector. Nothing here writes, moves or
  modifies fixture files.
  """

  alias ScmRecord.Replay

  @doc """
  Returns `[%{id: id, path: path, label: label}]` for every valid
  synthetic-only stream in `dir` (default: the configured fixture
  directory), sorted by id.

  The directory is `Application.get_env(:scm_record, :fixture_dir)`,
  defaulting to `"test/fixtures"` relative to the application working
  directory (the committed synthetic fixtures).
  """
  def available(dir \\ fixture_dir()) do
    dir
    |> Path.join("*.json")
    |> Path.wildcard()
    |> Enum.flat_map(fn path -> describe(path) end)
    |> Enum.sort_by(& &1.id)
  end

  @doc "Resolves a fixture id (file basename) to its entry, or nil."
  def find(id) when is_binary(id) do
    Enum.find(available(), &(&1.id == id))
  end

  def fixture_dir do
    Application.get_env(:scm_record, :fixture_dir, "test/fixtures")
  end

  defp describe(path) do
    case Replay.load_stream(path) do
      {:ok, stream} ->
        if Enum.any?(stream.records, &(&1.origin == :recorded)) do
          # Recorded material never appears in the synthetic selector.
          []
        else
          [
            %{
              # Stable, DOM-safe id (file stem); the path is kept for loading.
              id: Path.basename(path, ".json"),
              path: path,
              label: stream.label
            }
          ]
        end

      {:error, _reason} ->
        # Not a valid replay stream (e.g. the fixture cases file); the
        # viewer only lists loadable streams.
        []
    end
  end
end
