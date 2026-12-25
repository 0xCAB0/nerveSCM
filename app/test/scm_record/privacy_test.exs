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

  test "dependencies are limited to the local web viewer and contain no transport packages" do
    deps = ScmRecord.MixProject.project()[:deps]
    names = Enum.map(deps, fn dep -> elem(dep, 0) end) |> Enum.sort()

    # Sprint 2 (README phase 2, reviewed): exactly the local offline viewer
    # stack. No database, no asset pipeline, no serial/UART/Nerves packages.
    assert names == [:bandit, :jason, :lazy_html, :phoenix, :phoenix_live_view]

    for name <- names do
      refute name |> to_string() |> String.contains?("uart")
      refute name |> to_string() |> String.contains?("serial")
      refute name |> to_string() |> String.contains?("nerves")
      refute name |> to_string() |> String.contains?("circuits")
    end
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

  test "the supervision tree contains only the reviewed offline components" do
    children = Supervisor.which_children(ScmRecord.Supervisor)

    declared =
      children
      |> Enum.flat_map(fn {_id, _pid, _type, modules} -> List.wrap(modules) end)
      |> Enum.uniq()

    # Replay-session registry + supervisor, pubsub and the local web
    # endpoint. No transport, device, or CNC-facing process exists.
    assert Registry in declared
    assert ScmRecord.Observer in declared
    assert ScmRecordWeb.Endpoint in declared

    assert Enum.any?(declared, fn mod ->
             mod |> Atom.to_string() |> String.starts_with?("Elixir.Phoenix.PubSub")
           end)

    for module <- declared do
      text = module |> Atom.to_string() |> String.downcase()

      refute String.contains?(text, "uart")
      refute String.contains?(text, "serial")
      refute String.contains?(text, "nerves")
    end
  end
end
