defmodule ScmRecorder.ExportTest do
  use ExUnit.Case, async: true

  alias ScmRecorder.Export

  test "spaced hex preserves leading zeros and byte order" do
    assert Export.spaced_hex(<<0x66, 0x00, 0x53, 0x00>>) == "66 00 53 00"
    assert Export.spaced_hex(<<0x00, 0xFF>>) == "00 ff"
  end

  test "line settings keep the three tiers apart; nothing is measured" do
    settings =
      Export.line_settings([speed: 115_200, data_bits: 8, parity: :odd, stop_bits: 1], "t0")

    assert settings["configured"]["baud"] == 115_200
    assert settings["configured"]["parity"] == "odd"
    assert settings["configured"]["evidence"]["confidence"] == "configured only"
    assert settings["software_reported"] == %{}
    assert settings["measured"] == %{}
  end

  test "encoding is deterministic (map keys sorted by :json)" do
    doc = %{"schema_version" => 1, "session" => "s", "records" => []}
    assert Export.encode(doc) == Export.encode(doc)
    assert Export.encode(doc) == ~s({"records":[],"schema_version":1,"session":"s"})
  end
end
