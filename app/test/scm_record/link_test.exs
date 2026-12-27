defmodule ScmRecord.LinkTest do
  @moduledoc """
  Candidate link-parser tests over **constructed synthetic streams**.

  Every byte string below is built in this file from the candidate framing
  printed in NUM 938880 §5.3 (pp. 40–45). None of it is a capture; passing
  these tests says the parser implements the printed candidates faithfully,
  not that the machine uses this framing.
  """

  use ExUnit.Case, async: true

  alias ScmRecord.Protocol.Link
  alias ScmRecord.Protocol.Link.Checksum

  @dle 0x10
  @stx 0x02
  @etx 0x03
  @enq 0x05

  # The documented example request 54/0/181/0/0/1 (938914 p. 18) as a TPDU,
  # wrapped in a standard (0x20) frame like the 938880 p. 42 example.
  @distant <<0x00, 0xFE, 0x54, 0x00, 0x00>>
  @tpdu <<0x36, 0x00, 0xB5, 0x00, 0x00, 0x00, 0x01, 0x00>>
  @body <<0x20>> <> @distant <> @tpdu

  defp escape(body), do: :binary.replace(body, <<@dle>>, <<@dle, @dle>>, [:global])

  defp summed_wire(link_addr, body) do
    <<@stx, link_addr, byte_size(body), escape(body)::binary>>
  end

  defp build_frame(link_addr \\ 0x02, body \\ @body, modulus \\ 250) do
    sum = Checksum.byte_sum(summed_wire(link_addr, body))
    bcc = rem(sum, modulus)

    <<@dle, @stx, link_addr, byte_size(body), escape(body)::binary, @dle, @etx, bcc>>
  end

  defp events_of(chunks, opts \\ []) do
    parser = Link.init(Keyword.merge([direction: :pc_to_cnc], opts))

    {events, parser} =
      Enum.reduce(chunks, {[], parser}, fn chunk, {acc, st} ->
        {events, st2} = Link.push(st, chunk)
        {acc ++ events, st2}
      end)

    {final, _} = Link.finalize(parser)
    events ++ final
  end

  test "a complete candidate frame parses with both BCC hypotheses reported" do
    [event | rest] = events_of([build_frame()])

    assert rest == []

    assert event.kind == :frame
    assert event.status == :complete
    assert event.direction == :pc_to_cnc
    assert event.raw == build_frame()
    assert event.frame.link_address == 0x02
    assert event.frame.length_declared == byte_size(@body)
    assert event.frame.header.address_type == 0x20
    assert event.frame.header.distant_address.station == 0xFE
    assert event.frame.header.distant_address.port == 0x54
    assert event.frame.header.tpdu == @tpdu

    # Sum 624: 624 rem 250 == 124 (matches), 624 rem 256 == 112 (does not).
    assert event.bcc.declared == 124
    assert event.bcc.sum == 624
    assert event.bcc.pass_mod_250
    refute event.bcc.pass_mod_256
    assert event.bcc.distinguishes
  end

  test "offsets point back into the original recording" do
    stream = <<0xAA, 0xBB>> <> build_frame() <> <<0x10, 0x05, 0x02>>

    [noise, frame, poll] = events_of([stream])

    assert {noise.offset_start, noise.offset_end} == {0, 2}
    assert {frame.offset_start, frame.offset_end} == {2, byte_size(stream) - 3}
    assert {poll.offset_start, poll.offset_end} == {byte_size(stream) - 3, byte_size(stream)}
    assert poll.kind == :poll
    assert poll.poll.link_address == 0x02
  end

  test "chunking invariance: identical events for every split of the same stream" do
    # Noise immediately followed by a control byte: one input byte must
    # emit the noise flush *before* the control event (R3).
    stream =
      build_frame() <>
        <<0x10, 0x05, 0x02, 0x04, 0x06, 0x15>> <>
        build_frame(0x05, <<0x22, 0x00, 0xFE, 0x05, 0xFE, 0x66>>, 256) <>
        <<0xAA, 0x06, 0xEE>>

    reference = events_of([stream])

    # All at once, byte by byte, and at every possible split point.
    assert events_of([stream]) == reference

    single_bytes = stream |> :binary.bin_to_list() |> Enum.map(fn b -> <<b>> end)
    assert events_of(single_bytes) == reference

    for i <- 0..byte_size(stream)//1 do
      <<a::binary-size(i), b::binary>> = stream
      assert events_of([a, b]) == reference, "split at byte #{i} diverged"
    end
  end

  test "an embedded DLE is unescaped and counted twice by the BCC sum" do
    body = <<0x20>> <> @distant <> <<0x36, @dle, 0xB5>>
    frame = build_frame(0x02, body, 250)

    [event] = events_of([frame])

    assert event.status == :complete
    assert event.frame.header.tpdu == <<0x36, @dle, 0xB5>>

    # The wire carries DLE DLE; both are inside the summed range.
    assert event.bcc.sum == Checksum.byte_sum(summed_wire(0x02, body))
    assert event.bcc.pass_mod_250
  end

  test "an incomplete escape pair split across chunks waits for its bytes" do
    body = <<0x20>> <> @distant <> <<0x36, @dle, 0xB5>>
    frame = build_frame(0x02, body, 250)

    # Cut exactly inside the doubled DLE.
    cut = byte_size(frame) - 4
    <<a::binary-size(cut), b::binary>> = frame

    assert [event] = events_of([a, b])
    assert event.status == :complete
  end

  test "a corrupted declared length is reported, never repaired" do
    good = build_frame()

    # Patch the length byte (byte index 3) to lie about the body size.
    <<head::binary-size(3), _len, tail::binary>> = good
    corrupted = head <> <<byte_size(@body) + 3>> <> tail

    [event] = events_of([corrupted])

    assert event.kind == :frame
    assert event.status == :length_mismatch
    assert event.raw == corrupted

    assert {:declared_length, byte_size(@body) + 3} in event.detail
    assert {:observed_body_bytes, byte_size(@body)} in event.detail
    # The frame is never promoted to trusted state on length alone.
    refute event.status == :complete
  end

  test "an invalid escape sequence is malformed with raw bytes retained, and the parser resynchronizes" do
    # DLE followed by an unexpected byte inside the body: corrupt, then a
    # clean frame follows that must still be found.
    bad_body = <<0x20, @dle, 0x41, 0x42>>
    bad = <<@dle, @stx, 0x02, byte_size(bad_body), bad_body::binary, @dle, @etx, 0x00>>

    stream = bad <> build_frame()

    events = events_of([stream])

    malformed = hd(events)
    assert malformed.kind == :malformed
    assert malformed.status == :invalid_escape_sequence

    # The malformed event covers exactly the bytes consumed up to and
    # including the offending byte after the lone DLE.
    assert malformed.raw == <<@dle, @stx, 0x02, byte_size(bad_body), 0x20, @dle, 0x41>>
    assert {malformed.offset_start, malformed.offset_end} == {0, byte_size(malformed.raw)}

    # The parser resynchronized and still found the later clean frame.
    frame = Enum.find(events, &(&1.kind == :frame))
    assert frame.status == :complete
    assert frame.offset_start >= byte_size(malformed.raw)
  end

  test "an oversized frame is bounded, surfaced and the parser recovers" do
    big_body = :binary.copy(<<0x61>>, 40)
    big_frame = build_frame(0x02, big_body, 250)

    # The recovery frame must fit the bound *including* its BCC byte (R3):
    # a 6-byte body gives a 13-byte total frame, under the 20-byte bound.
    small_frame = build_frame(0x02, <<0x20, 0x00, 0xFE, 0x54, 0x00, 0x00>>, 250)
    events = events_of([big_frame <> small_frame], max_frame_bytes: 20)

    oversized = hd(events)
    assert oversized.kind == :malformed
    assert oversized.status == :oversized
    assert {:max_frame_bytes, 20} in oversized.detail
    # Retained up to the bound.
    assert byte_size(oversized.raw) <= 21

    # The parser resynchronized and still found the later clean frame.
    recovery = Enum.find(events, &(&1.kind == :frame))
    assert recovery.status == :complete
    assert recovery.offset_start > oversized.offset_end
  end

  test "input ending mid-frame surfaces an incomplete event with the raw fragment" do
    frame = build_frame()
    <<partial::binary-size(byte_size(frame) - 4), _rest::binary>> = frame

    [event] = events_of([partial])

    assert event.kind == :incomplete
    assert event.raw == partial
    assert {:input_ended_in, :frame_body} == event.status
    assert :awaiting_more_input in event.detail
  end

  test "a lone trailing DLE and a poll without its address are incomplete" do
    [event] = events_of([<<0x10>>])
    assert event.kind == :incomplete
    assert event.raw == <<@dle>>

    [event] = events_of([<<@dle, @enq>>])
    assert event.kind == :incomplete
    assert {:input_ended_in, :poll_addr} == event.status
  end

  test "standalone EOT, ACK and NAK are control events; stray bytes are noise" do
    [eot, ack, nak, noise] = events_of([<<0x04, 0x06, 0x15, 0xEE>>])

    assert eot.control == :eot
    assert ack.control == :ack
    assert nak.control == :nak
    assert Enum.all?([eot, ack, nak], &(&1.kind == :control and &1.status == :complete))

    assert noise.kind == :noise
    assert noise.raw == <<0xEE>>
    assert {noise.offset_start, noise.offset_end} == {3, 4}
  end

  test "summarize reports both hypotheses and how many frames distinguish them" do
    # Frame with sum 624: 124 vs 112, declared 124 -> only mod 250 passes.
    distinguishing = build_frame()

    # Frame with byte sum 249: 249 vs 249, declared 249 -> both pass,
    # nothing distinguished.
    ambiguous_body = <<0xF4>>
    ambiguous = build_frame(0x02, ambiguous_body, 250)
    # Sanity of the construction itself.
    assert Checksum.residues(Checksum.byte_sum(summed_wire(0x02, ambiguous_body))) ==
             %{sum: 249, mod_250: 249, mod_256: 249}

    summary = Link.summarize(events_of([distinguishing <> ambiguous]))

    assert summary.frames == 2
    assert summary.complete == 2
    assert summary.bcc_pass_mod_250 == 2
    assert summary.bcc_pass_mod_256 == 1
    assert summary.bcc_pass_both == 1
    assert summary.bcc_pass_neither == 0
    assert summary.bcc_distinguishing == 1
  end

  test "a frame whose BCC matches neither hypothesis stays complete but unpassed" do
    frame = build_frame()

    <<a::binary-size(byte_size(frame) - 1), _bcc>> = frame
    neither = a <> <<0x77>>

    [event] = events_of([neither])

    assert event.kind == :frame
    assert event.status == :complete
    refute event.bcc.pass_mod_250
    refute event.bcc.pass_mod_256
  end

  test "malformed events carry explicit recovery metadata" do
    bad_body = <<0x20, @dle, 0x41, 0x42>>
    bad = <<@dle, @stx, 0x02, byte_size(bad_body), bad_body::binary, @dle, @etx, 0x00>>

    [malformed | _] = events_of([bad])

    assert {:recovery,
            %{
              policy: :rescan_from_next_input_byte,
              damaged_bytes_retained: 7,
              resumed_scan_at_offset: 7
            }} in malformed.detail

    # The damaged bytes themselves are retained, not repaired.
    assert byte_size(malformed.raw) == 7
  end

  test "oversized events stay bounded and carry recovery metadata" do
    big_body = :binary.copy(<<0x61>>, 40)
    big_frame = build_frame(0x02, big_body, 250)

    [oversized | _] = events_of([big_frame], max_frame_bytes: 20)

    assert {:max_frame_bytes, 20} in oversized.detail

    assert {:recovery,
            %{
              policy: :rescan_from_next_input_byte,
              damaged_bytes_retained: byte_size(oversized.raw),
              resumed_scan_at_offset: oversized.offset_end
            }} in oversized.detail

    # Bounded buffering: never more than the bound plus the one byte that
    # crossed it.
    assert byte_size(oversized.raw) <= 21
  end

  test "incomplete events report the bounded buffered bytes" do
    frame = build_frame()
    <<partial::binary-size(byte_size(frame) - 4), _rest::binary>> = frame

    [event] = events_of([partial])

    assert {:buffered_bytes, byte_size(partial)} in event.detail
    assert {:max_frame_bytes, 512} in event.detail
    assert byte_size(partial) <= 512
  end

  test "R2: frame_eligible? is candidate eligibility, not machine trust" do
    # A clean frame that passes exactly the modulo-250 hypothesis.
    [good] = events_of([build_frame()])
    assert Link.frame_eligible?(good)
    refute good.recovery_tainted

    # Corrupted length: structurally closed and BCC-consistent, but the
    # declared length lies — never eligible for qualified observations.
    <<head::binary-size(3), _len, tail::binary>> = build_frame()
    [mismatch] = events_of([head <> <<byte_size(@body) + 3>> <> tail])
    assert mismatch.status == :length_mismatch
    refute Link.frame_eligible?(mismatch)

    # BCC passing neither hypothesis.
    frame = build_frame()
    <<a::binary-size(byte_size(frame) - 1), _bcc>> = frame
    [neither] = events_of([a <> <<0x77>>])
    assert neither.status == :complete
    refute Link.frame_eligible?(neither)

    # Malformed, incomplete, poll and control events are never eligible.
    bad_body = <<0x20, @dle, 0x41>>
    [malformed] = events_of([<<@dle, @stx, 0x02, 3, bad_body::binary>>])
    refute Link.frame_eligible?(malformed)

    <<partial::binary-size(byte_size(frame) - 4), _::binary>> = frame
    [incomplete] = events_of([partial])
    refute Link.frame_eligible?(incomplete)

    [poll, control] = events_of([<<0x10, 0x05, 0x02, 0x04>>])
    refute Link.frame_eligible?(poll)
    refute Link.frame_eligible?(control)
  end

  test "R2: empty and undersized bodies are never eligible, even with a self-consistent BCC" do
    # Bodies of 0..5 bytes: the declared length matches and the BCC is
    # computed to pass, but the six-byte header cannot exist. Closure and
    # checksum consistency alone must never admit application interpretation.
    for size <- 0..5 do
      body = :binary.copy(<<0x61>>, size)
      [event] = events_of([build_frame(0x02, body, 250)])

      assert event.kind == :frame
      assert event.status == :complete
      assert event.bcc.pass_mod_250
      assert event.frame.header.address_type == nil
      assert event.frame.header.undersized_body == size

      refute Link.frame_eligible?(event),
             "a #{size}-byte body must be ineligible despite a passing BCC"
    end
  end

  test "R2: a candidate passing both BCC hypotheses is ambiguous, not eligible" do
    # Byte sum 234 (< 250): equal residues under both moduli, declared 234
    # passes both. Nothing distinguishes the hypotheses, so the candidate
    # stays out of qualified observations until independently corroborated.
    ambiguous_body = :binary.copy(<<0x00>>, 5) <> <<0xE0>>
    [event] = events_of([build_frame(0x02, ambiguous_body, 250)])

    assert event.status == :complete
    assert event.bcc.pass_mod_250
    assert event.bcc.pass_mod_256
    refute Link.frame_eligible?(event)
  end

  test "R2: a valid candidate after damage carries recovery provenance and is not eligible" do
    bad_body = <<0x20, @dle, 0x41, 0x42>>
    bad = <<@dle, @stx, 0x02, byte_size(bad_body), bad_body::binary, @dle, @etx, 0x00>>

    events = events_of([bad <> build_frame()])
    frame = Enum.find(events, &(&1.kind == :frame))

    assert frame.status == :complete
    assert frame.bcc.pass_mod_250
    assert frame.recovery_tainted
    assert {:recovery_tainted, true} in frame.detail
    refute Link.frame_eligible?(frame)

    # A length-mismatched frame is itself damage and taints its successors.
    <<head::binary-size(3), _len, tail::binary>> = build_frame()
    lying = head <> <<byte_size(@body) + 3>> <> tail
    events = events_of([lying <> build_frame()])
    [damaged, recovered] = Enum.filter(events, &(&1.kind == :frame))

    assert damaged.status == :length_mismatch
    assert damaged.recovery_tainted
    assert recovered.status == :complete
    assert recovered.recovery_tainted
    refute Link.frame_eligible?(recovered)

    # The taint is segment-scoped: after the segment ends (finalize), a new
    # segment starts clean and the same frame is eligible again.
    parser = Link.init(direction: :pc_to_cnc)
    {_, parser} = Link.push(parser, bad)
    {_, parser} = Link.finalize(parser)
    {[clean], _} = Link.push(parser, build_frame())
    refute clean.recovery_tainted
    assert Link.frame_eligible?(clean)
  end

  # -- R3 regressions: emission order, coverage and bounded buffering --------

  test "R3: noise flushed by a control byte is emitted in stream order" do
    # One input byte (ACK) emits two events: the pending noise flush, then
    # the control byte. They must come out in capture order, not reversed.
    stream = <<0xAA, 0x06>>

    for chunks <- [[stream], [<<0xAA>>, <<0x06>>], [<<0xAA, 0x06>>]] do
      assert [noise, ack] = events_of(chunks)
      assert noise.kind == :noise
      assert noise.raw == <<0xAA>>
      assert {noise.offset_start, noise.offset_end} == {0, 1}
      assert ack.kind == :control
      assert ack.control == :ack
      assert {ack.offset_start, ack.offset_end} == {1, 2}
    end

    # Also when several noise bytes precede the control byte mid-chunk.
    assert [noise, ack, tail] = events_of([<<0xAA, 0xBB, 0x06, 0xEE>>])
    assert noise.raw == <<0xAA, 0xBB>>
    assert {noise.offset_start, noise.offset_end} == {0, 2}
    assert {ack.offset_start, ack.offset_end} == {2, 3}
    assert tail.kind == :noise
    assert {tail.offset_start, tail.offset_end} == {3, 4}
  end

  test "R3: events have ascending non-overlapping offsets and reconstruct the stream" do
    bad_body = <<0x20, @dle, 0x41, 0x42>>
    bad = <<@dle, @stx, 0x02, byte_size(bad_body), bad_body::binary, @dle, @etx, 0x00>>
    frame = build_frame()
    <<partial::binary-size(byte_size(frame) - 4), _rest::binary>> = frame

    stream =
      <<0xAA>> <> bad <> frame <> <<0x10, 0x05, 0x02, 0x04, 0x06, 0x15>> <> partial

    events = events_of([stream])

    # Every supplied byte is covered exactly once, in order, with no gap
    # and no overlap — including malformed, noise and incomplete events.
    assert Enum.map(events, & &1.raw) |> IO.iodata_to_binary() == stream

    {starts, ends} =
      events
      |> Enum.map(fn e -> {e.offset_start, e.offset_end} end)
      |> Enum.unzip()

    assert hd(starts) == 0
    assert List.last(ends) == byte_size(stream)

    assert Enum.zip(ends, tl(starts))
           |> Enum.all?(fn {prev_end, next_start} -> prev_end == next_start end)

    assert Enum.all?(events, fn e -> e.offset_end - e.offset_start == byte_size(e.raw) end)
  end

  test "R3: long unclassified runs are bounded and flush deterministically" do
    run = :binary.copy(<<0xEE>>, 100)

    events = events_of([run], max_noise_bytes: 8)

    # 12 bound flushes of exactly 8 bytes plus a 4-byte remainder at finalize.
    assert length(events) == 13
    assert Enum.all?(events, &(&1.kind == :noise and &1.status == :unclassified))
    assert Enum.map(events, &byte_size(&1.raw)) == List.duplicate(8, 12) ++ [4]
    assert Enum.all?(Enum.take(events, 12), &(:noise_bound_flush in &1.detail))
    refute :noise_bound_flush in List.last(events).detail

    # Offsets still reconstruct the run exactly.
    assert Enum.map(events, & &1.raw) |> IO.iodata_to_binary() == run

    # Chunking never changes the flush boundaries.
    single_bytes = run |> :binary.bin_to_list() |> Enum.map(fn b -> <<b>> end)
    assert events_of(single_bytes, max_noise_bytes: 8) == events

    for i <- 0..byte_size(run)//1 do
      <<a::binary-size(i), b::binary>> = run
      assert events_of([a, b], max_noise_bytes: 8) == events, "split at byte #{i} diverged"
    end
  end

  test "R3: the closing BCC byte obeys the configured frame bound" do
    frame = build_frame()

    # Bound one byte below the total frame size: everything up to <DLE><ETX>
    # fits, and the final BCC byte crosses the bound. The frame must be
    # surfaced as oversized, never completed past the bound.
    [oversized] = events_of([frame], max_frame_bytes: byte_size(frame) - 1)
    assert oversized.kind == :malformed
    assert oversized.status == :oversized
    assert oversized.raw == frame
    assert {:max_frame_bytes, byte_size(frame) - 1} in oversized.detail

    # The exact-bound case (total size including BCC equals the bound) still
    # completes: a legitimate frame of exactly max_frame_bytes is accepted.
    [complete] = events_of([frame], max_frame_bytes: byte_size(frame))
    assert complete.kind == :frame
    assert complete.status == :complete
  end

  test "R5: summarize separates all-candidate diagnostics from qualifying statistics" do
    # Seven closed candidates covering every category:
    eligible = build_frame()
    mod256_only = build_frame(0x05, @body, 256)
    ambiguous = build_frame(0x02, :binary.copy(<<0x00>>, 5) <> <<0xE0>>, 250)
    undersized = build_frame(0x02, <<0xF4>>, 250)

    <<head::binary-size(3), _len, tail::binary>> = build_frame()
    mismatch = head <> <<byte_size(@body) + 3>> <> tail

    frame = build_frame()
    <<a::binary-size(byte_size(frame) - 1), _bcc>> = frame
    bcc_failed = a <> <<0x77>>

    bad_body = <<0x20, @dle, 0x41, 0x42>>
    bad = <<@dle, @stx, 0x02, byte_size(bad_body), bad_body::binary, @dle, @etx, 0x00>>
    tainted = build_frame()

    # Order matters: a length mismatch taints the rest of the segment, so
    # the clean candidates come first, then the mismatch, then the
    # invalid-escape damage with its recovered (tainted) frame.
    stream =
      eligible <>
        mod256_only <> ambiguous <> undersized <> bcc_failed <> mismatch <> bad <> tainted

    summary = Link.summarize(events_of([stream]))

    # All-candidate level: every closed frame counts, whatever its defects.
    assert summary.frames == 7
    assert summary.complete == 6
    assert summary.length_mismatch == 1

    # Qualifying level: structurally valid and untainted only.
    assert summary.qualifying.candidates == 4
    assert summary.qualifying.bcc_mod_250_only == 1
    assert summary.qualifying.bcc_mod_256_only == 1
    assert summary.qualifying.bcc_both == 1
    assert summary.qualifying.bcc_neither == 1
    assert summary.qualifying.eligible == 2

    # Exclusions are mutually exclusive primary reasons; together with the
    # eligible count they account for every closed candidate.
    assert summary.excluded == %{
             length_mismatch: 1,
             undersized_header: 1,
             recovery_tainted: 1,
             bcc_failed: 1,
             ambiguous_both_pass: 1
           }

    assert summary.qualifying.eligible + Enum.sum(Map.values(summary.excluded)) == summary.frames
  end
end
