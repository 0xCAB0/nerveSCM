defmodule ScmRecord.PrivacyTest do
  @moduledoc """
  Privacy and isolation boundary checks (FIRST-SPRINT.md, last two rows).

  * only synthetic or derived material is allowed in version-controlled
    fixtures — no captured production data, owner paths or raw identifiers;
  * the library has no dependency on, or reference to, serial, UART, socket
    or Nerves packaging code — no write path exists to exclude by accident.
  """

  use ExUnit.Case, async: true

  @fixture_dir Path.expand("../fixtures", __DIR__)
  @lib_dir Path.expand("../../lib", __DIR__)

  test "every committed fixture record is synthetic or derived, never captured" do
    fixtures = Path.wildcard(Path.join(@fixture_dir, "*.json"))
    assert fixtures != []

    for path <- fixtures do
      {:ok, body} = File.read(path)
      doc = :json.decode(body)

      for record <- doc["records"] || [] do
        assert record["origin"] in ["synthetic", "derived"],
               "#{Path.basename(path)}: record #{record["source_id"]} is not synthetic/derived"

        assert record["source"] == nil or is_binary(record["source"]),
               "#{Path.basename(path)}: sources must be document locators"
      end

      # Supplied example cases carry their own synthetic label.
      for case_data <- doc["cases"] || [] do
        assert case_data["kind"] in [
                 "derived_application_reply",
                 "synthetic_application_reply",
                 "arithmetic_only"
               ]
      end
    end
  end

  test "committed fixtures contain no owner paths, drives or raw identifiers" do
    forbidden = ["C:\\", "C:/", "/home/", "/Users/", "Archivos de programa"]

    for path <- Path.wildcard(Path.join(@fixture_dir, "*.json")) do
      body = File.read!(path)

      for marker <- forbidden do
        refute String.contains?(body, marker),
               "#{Path.basename(path)} leaks private material: #{marker}"
      end
    end
  end

  test "the supplied examples fixture keeps its not-captured labelling" do
    {:ok, body} = File.read(Path.join(@fixture_dir, "examples.json"))
    doc = :json.decode(body)

    assert String.contains?(doc["scope"], "Not captured")
    assert String.contains?(doc["scope"], "No link frame")
  end

  test "the application has zero dependencies" do
    assert ScmRecord.MixProject.project()[:deps] == []
  end

  test "library sources reference no serial, UART, socket or Nerves code" do
    # Prose in moduledocs may *mention* the forbidden transport ("no serial
    # port exists here"); what must never appear is an actual call into a
    # transport, port or OS-command facility.
    forbidden = [
      "Circuits",
      "circuits_uart",
      "Nerves",
      ":gen_tcp",
      ":gen_udp",
      "Port.open",
      "open_port(",
      "System.cmd",
      ":os.cmd",
      "File.write",
      "File.rm",
      "File.open"
    ]

    sources = Path.wildcard(Path.join(@lib_dir, "**/*.ex"))
    assert sources != []

    for path <- sources, marker <- forbidden do
      body = File.read!(path)

      refute String.contains?(body, marker),
             "#{Path.relative_to_cwd(path)} references forbidden #{marker}"
    end
  end

  test "the running supervision tree is empty: replay only, no transports" do
    pid = Process.whereis(ScmRecord.Supervisor)
    assert pid != nil, "the :scm_record application should be running under mix test"

    counts = Supervisor.count_children(pid)
    assert counts.workers == 0
    assert counts.supervisors == 0
  end
end
