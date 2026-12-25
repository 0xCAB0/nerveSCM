defmodule ScmRecord.ApplicationTest do
  @moduledoc """
  Context-aware application decoding, built around the structures printed in
  NUM en-938914/0. All inputs below are constructed test data, not captures.
  """

  use ExUnit.Case, async: true

  alias ScmRecord.Protocol.Application

  @segment_current_programme 181

  defp context(fields \\ %{}) do
    Map.merge(
      %{
        "family_decimal" => @segment_current_programme,
        "word_order" => "little",
        "example" => "Read current programme number"
      },
      Map.new(fields)
    )
  end

  test "a positive read-object reply with documented context decodes one word" do
    decoded =
      Application.decode(<<0x66, 0x00, 0x53, 0x00>>, context(), provenance: "938914.pdf p. 18")

    assert decoded.quality == :illustrative
    assert decoded.correlation == :correlated
    assert decoded.values.programme_number == 83
    assert decoded.byte_order == :little
    assert decoded.provenance == "938914.pdf p. 18"
  end

  test "the same bytes without context decode to nothing displayable" do
    decoded = Application.decode(<<0x66, 0x00, 0x53, 0x00>>, nil)

    assert decoded.quality == :unknown_context
    assert decoded.correlation == :uncorrelated
    assert decoded.values == %{}
    assert Enum.any?(decoded.notes, &String.contains?(&1, "object identity"))
  end

  test "context without a word order is refused rather than guessed" do
    decoded = Application.decode(<<0x66, 0x00, 0x53, 0x00>>, context(%{"word_order" => nil}))

    assert decoded.quality == :unknown_context
    assert decoded.values == %{}
    assert Enum.any?(decoded.notes, &String.contains?(&1, "refusing to guess"))
  end

  test "an explicitly big-endian context decodes with that recorded assumption" do
    decoded = Application.decode(<<0x66, 0x00, 0x53, 0x00>>, context(%{"word_order" => "big"}))

    assert decoded.byte_order == :big
    assert decoded.values.programme_number == 0x5300
    assert Enum.any?(decoded.assumptions, &String.contains?(&1, ":big"))
  end

  test "a truncated word stays incomplete, with the fragment preserved raw" do
    decoded = Application.decode(<<0x66, 0x00, 0x53>>, context(%{"end_of_input" => true}))

    assert decoded.quality == :incomplete
    assert decoded.values[:programme_number] == nil
    assert decoded.raw == <<0x53>>
  end

  test "trailing bytes beyond the documented single word are flagged" do
    decoded = Application.decode(<<0x66, 0x00, 0x53, 0x00, 0x99>>, context())

    assert decoded.values.programme_number == 83
    assert {:unexpected_trailing_bytes, 1} in decoded.notes
  end

  test "an unmodelled segment is surfaced as unsupported with raw bytes kept" do
    decoded = Application.decode(<<0x66, 0x00, 0x01, 0x02>>, context(%{"family_decimal" => 153}))

    assert decoded.quality == :unsupported
    assert decoded.correlation == :correlated
    assert decoded.raw == <<0x01, 0x02>>
    assert Enum.any?(decoded.notes, &String.contains?(&1, "not modelled"))
  end

  test "a negative answer 0xFD is reported, never as data" do
    decoded = Application.decode(<<0xFD>>, context())

    assert decoded.quality == :negative
    assert decoded.values == %{negative: true}
  end

  test "unit status: only mask-valid bits are interpreted" do
    # Constructed: status 0b00000101, mask 0b00000101 -> bits 0 and 2 valid.
    status = 0b00000101
    mask = 0b00000101
    data = :binary.copy(<<0x00>>, 32)
    specific = :binary.copy(<<0x00>>, 16)

    decoded = Application.decode(<<0x61, status, mask, data::binary, specific::binary>>, nil)

    assert decoded.quality == :decoded
    assert decoded.correlation == :unsolicited

    assert decoded.values.status.system_inoperative == true
    assert decoded.values.status.unrecoverable_error == true
    assert decoded.values.status.recoverable_error == :not_significant
    assert decoded.values.status.halt == :not_significant

    # The 32-byte data section stays opaque, exactly as received.
    assert decoded.values.data_section_raw == data
    assert decoded.values.specific_raw == specific

    assert Enum.any?(decoded.notes, &String.contains?(&1, "opaque"))
    assert Enum.any?(decoded.notes, &String.contains?(&1, "unresolved contradiction"))
  end

  test "unit status: set bits outside the mask are not significant" do
    status = 0b11111111
    mask = 0b00000000

    decoded =
      Application.decode(
        <<0x61, status, mask, :binary.copy(<<0x00>>, 32)::binary,
          :binary.copy(<<0x00>>, 16)::binary>>,
        nil
      )

    assert Enum.all?(Map.values(decoded.values.status), &(&1 == :not_significant))
  end

  test "unit status: a truncated data section is incomplete, never padded" do
    decoded = Application.decode(<<0x61, 0x00, 0xFF, 0x00, 0x01>>, nil)

    assert decoded.quality == :incomplete
    assert decoded.values == %{}

    assert Enum.any?(decoded.notes, fn note ->
             is_binary(note) and String.contains?(note, "truncated")
           end)
  end

  test "an unmodelled reply code keeps its bytes raw" do
    decoded = Application.decode(<<0x3F, 0x01, 0x02>>, nil)

    assert decoded.quality == :unsupported
    assert decoded.kind == {:unknown_reply_code, 0x3F}
    assert decoded.raw == <<0x01, 0x02>>
  end

  test "empty input is incomplete, not an error" do
    decoded = Application.decode(<<>>, nil)

    assert decoded.quality == :incomplete
    assert decoded.kind == :empty
  end
end
