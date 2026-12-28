defmodule ScmRecord.ArchitectureTest do
  @moduledoc """
  Boundary checks for the Sprint 2 split:

    * the protocol engine (`lib/scm_record*.ex`) carries the domain logic and
      must stay independent of the web framework (no Phoenix/Plug/LiveView
      references);
    * the web layer (`lib/scm_record_web/**`) is presentation only and may
      reference the engine.
  """

  use ExUnit.Case, async: true

  @lib_dir Path.expand("../../lib", __DIR__)

  # The OTP composition root (lib/scm_record/application.ex) wires the
  # engine and the local web endpoint together; it is deliberately excluded
  # from the engine purity scans. All domain code stays web-free.
  defp engine_sources do
    [
      Path.join(@lib_dir, "scm_record.ex")
      | Path.wildcard(Path.join(@lib_dir, "scm_record/**/*.ex"))
    ]
    |> Enum.reject(&(&1 == Path.join(@lib_dir, "scm_record/application.ex")))
  end

  defp web_sources do
    Path.wildcard(Path.join(@lib_dir, "scm_record_web/**/*.ex"))
  end

  test "the protocol engine never references the web layer" do
    for path <- engine_sources() do
      body = File.read!(path)

      refute String.contains?(body, "ScmRecordWeb"),
             "#{Path.relative_to_cwd(path)} references the web layer"
    end
  end

  test "the protocol engine never imports or calls Phoenix, Plug or LiveView" do
    forbidden = ["Phoenix.", "Plug.", "LiveView", "use Phoenix", "import Phoenix"]

    for path <- engine_sources(), marker <- forbidden do
      body = File.read!(path)

      refute String.contains?(body, marker),
             "#{Path.relative_to_cwd(path)} references web framework #{marker}"
    end
  end

  test "the web layer is presentation over the engine and the observer" do
    sources = web_sources()
    assert sources != []

    live = File.read!(Path.join(@lib_dir, "scm_record_web/observer_live.ex"))

    assert String.contains?(live, "ScmRecord.Observer")
    assert String.contains?(live, "ScmRecord.Observer.Snapshot")
    assert String.contains?(live, "ScmRecord.Protocol.Link")
  end

  test "field diagnostics metadata never feeds the protocol engine" do
    # Host counter samples and software-reported settings are diagnostic
    # metadata only (2026-12-27 field findings): they must never become
    # replay records, link events or payload bytes.
    path = Path.join(@lib_dir, "scm_record/capture/field_diagnostics.ex")
    body = File.read!(path)

    for marker <- ["ScmRecord.Protocol", "ScmRecord.Replay", "Record.new", "hex"] do
      refute String.contains?(body, marker),
             "field diagnostics references #{marker}: metadata must not reach the parser"
    end
  end

  test "the web layer contains no database or persistence layer" do
    for path <- web_sources() do
      body = File.read!(path)

      for marker <- ["Ecto", "Repo.", "Postgrex", "SQLite", "exqlite"] do
        refute String.contains?(body, marker),
               "#{Path.relative_to_cwd(path)} references persistence #{marker}"
      end
    end
  end
end
