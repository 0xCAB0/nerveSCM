defmodule ScmRecord.Protocol.Link do
  @moduledoc """
  Bounded, incremental, candidate UNI-TELWAY link parser.

  The framing followed here is the **candidate** structure printed in NUM
  938880 §5.3 (pp. 40–45): polling messages `<DLE><ENQ><link address>`, data
  messages `<DLE><STX> … <DLE><ETX><BCC>`, standalone `<EOT>`/`<ACK>`/`<NAK>`
  control bytes, and doubled `<DLE>` escape pairs inside data. No captured
  frame from this machine confirms any of it, and the RS-232 point-to-point
  exception (938880 §2.1.3, p. 14) may make bus assumptions inapplicable.

  Design rules (FIRST-SPRINT.md):

    * results are identical regardless of how input is chunked;
    * partial, malformed, unsupported and ambiguous input stays visible with
      raw bytes and stream offsets retained;
    * the declared message length is checked but never enforced as the frame
      end — the close is `<DLE><ETX><BCC>`, and a disagreement between the
      declared length and the observed body is *reported*, not repaired;
    * both printed BCC hypotheses are always evaluated (see
      `ScmRecord.Protocol.Link.Checksum`); passing one is a property of a
      printed formula, not of the machine;
    * buffering is bounded in every mode: a frame (including its closing
      `<BCC>` byte) may not exceed `:max_frame_bytes` (default 512), and an
      unclassified noise run is flushed deterministically every
      `:max_noise_bytes` bytes (default 1024) so it cannot grow without
      bound. Flush boundaries depend on content, never on chunk boundaries.

  The parser is pure: no I/O, no timers, no transport of any kind.
  """

  alias ScmRecord.Protocol.Link.Checksum
  alias ScmRecord.Protocol.Link.Event

  @dle 0x10
  @stx 0x02
  @etx 0x03
  @enq 0x05
  @eot 0x04
  @ack 0x06
  @nak 0x15

  @default_max_frame_bytes 512
  @default_max_noise_bytes 1024

  defstruct [
    :direction,
    :max_frame_bytes,
    :max_noise_bytes,
    :mode,
    :offset,
    :raw,
    :start_offset,
    :frame,
    :noise,
    :noise_start,
    escape: false,
    # Set when damage (malformed/oversized structure or a lying declared
    # length) occurred in this capture segment. Every later frame candidate
    # in the same segment carries the taint until the segment ends (gap or
    # end of input); see frame_eligible?/1.
    recovery_tainted: false
  ]

  @type t :: %__MODULE__{}

  @doc "Initializes a parser for one direction of one recording."
  def init(opts \\ []) do
    %__MODULE__{
      direction: Keyword.get(opts, :direction, :unknown),
      max_frame_bytes: Keyword.get(opts, :max_frame_bytes, @default_max_frame_bytes),
      max_noise_bytes: Keyword.get(opts, :max_noise_bytes, @default_max_noise_bytes),
      mode: :scan,
      offset: 0,
      raw: <<>>,
      noise: <<>>,
      noise_start: nil
    }
  end

  @doc """
  Feeds one chunk of bytes. Returns `{events, state}`; events are in stream
  order and chunking-invariant.
  """
  def push(%__MODULE__{} = state, chunk) when is_binary(chunk) do
    {acc, final} =
      for(<<b <- chunk>>, reduce: {[], state}) do
        {acc, st} ->
          {events, st2} = consume_byte(st, b)
          # A single byte can emit several events (e.g. a noise flush
          # followed by a control byte). Reverse only the new events before
          # prepending, so the accumulator stays in exact stream order.
          {Enum.reverse(events) ++ acc, st2}
      end

    {Enum.reverse(acc), final}
  end

  def push(_state, _chunk), do: raise(ArgumentError, "push/2 expects a binary chunk")

  @doc """
  Ends the input. Any buffered partial structure is surfaced as an
  `:incomplete` event with its raw bytes and offsets — never repaired, never
  zero-padded.
  """
  def finalize(%__MODULE__{} = state) do
    {noise_events, state} = take_noise(state)

    events =
      case state.mode do
        :scan ->
          noise_events

        mode ->
          event = %Event{
            kind: :incomplete,
            status: {:input_ended_in, mode},
            raw: state.raw,
            offset_start: state.start_offset,
            offset_end: state.offset,
            direction: state.direction,
            frame: partial_frame(state),
            recovery_tainted: state.recovery_tainted,
            detail: [
              :awaiting_more_input,
              # Bounded-buffer evidence: exactly this many bytes are held,
              # and the hold can never exceed the configured bound.
              {:buffered_bytes, byte_size(state.raw)},
              {:max_frame_bytes, state.max_frame_bytes}
            ]
          }

          noise_events ++ [event]
      end

    {events,
     %{
       state
       | mode: :scan,
         raw: <<>>,
         frame: nil,
         escape: false,
         noise: <<>>,
         noise_start: nil,
         recovery_tainted: false
     }}
  end

  @doc """
  Aggregate verdicts over a run of events. Diagnostic only — this summary
  never feeds production decisions by itself, and no winner between the two
  printed BCC hypotheses is ever selected here.

  Two levels are reported:

    * **all closed frame candidates** — the legacy counters (`frames`,
      `complete`, `bcc_pass_*`, `bcc_distinguishing`) cover every closed
      frame, including length-invalid, undersized and recovery-tainted
      ones. `bcc_distinguishing` only means the residues differ, even when
      neither hypothesis passes;
    * **qualifying candidates** — closed frames with an agreeing declared
      length, an interpretable six-byte header and no recovery taint. Among
      these, `qualifying` counts mod-250-only, mod-256-only, both-pass
      (ambiguous) and neither-pass, plus how many are eligible under
      `frame_eligible?/1`. `excluded` breaks the remaining candidates down
      by their primary exclusion reason (mutually exclusive, in priority
      order: length mismatch, undersized header, recovery taint, failed
      BCC, ambiguous both-pass).
  """
  def summarize(events) do
    frames = Enum.filter(events, &match?(%Event{kind: :frame}, &1))

    qualifying = Enum.filter(frames, &qualifying_candidate?/1)

    %{
      events: length(events),
      polls: count_kind(events, :poll),
      controls: count_kind(events, :control),
      frames: length(frames),
      complete: count(events, :frame, :complete),
      length_mismatch: count(events, :frame, :length_mismatch),
      malformed: count_kind(events, :malformed),
      incomplete: count_kind(events, :incomplete),
      noise: count_kind(events, :noise),
      bcc_pass_mod_250: Enum.count(frames, & &1.bcc.pass_mod_250),
      bcc_pass_mod_256: Enum.count(frames, & &1.bcc.pass_mod_256),
      bcc_pass_both: Enum.count(frames, &(&1.bcc.pass_mod_250 and &1.bcc.pass_mod_256)),
      bcc_pass_neither: Enum.count(frames, &(!&1.bcc.pass_mod_250 and !&1.bcc.pass_mod_256)),
      bcc_distinguishing: Enum.count(frames, & &1.bcc.distinguishes),
      qualifying: %{
        candidates: length(qualifying),
        bcc_mod_250_only:
          Enum.count(qualifying, &(&1.bcc.pass_mod_250 and not &1.bcc.pass_mod_256)),
        bcc_mod_256_only:
          Enum.count(qualifying, &(&1.bcc.pass_mod_256 and not &1.bcc.pass_mod_250)),
        bcc_both: Enum.count(qualifying, &(&1.bcc.pass_mod_250 and &1.bcc.pass_mod_256)),
        bcc_neither: Enum.count(qualifying, &(!&1.bcc.pass_mod_250 and !&1.bcc.pass_mod_256)),
        eligible: Enum.count(qualifying, &frame_eligible?/1)
      },
      excluded: %{
        length_mismatch: Enum.count(frames, &(&1.status == :length_mismatch)),
        undersized_header:
          Enum.count(frames, &(&1.status == :complete and undersized_header?(&1))),
        recovery_tainted:
          Enum.count(
            frames,
            &(&1.status == :complete and not undersized_header?(&1) and &1.recovery_tainted)
          ),
        bcc_failed:
          Enum.count(
            frames,
            &(qualifying_candidate?(&1) and !&1.bcc.pass_mod_250 and !&1.bcc.pass_mod_256)
          ),
        ambiguous_both_pass:
          Enum.count(
            frames,
            &(qualifying_candidate?(&1) and &1.bcc.pass_mod_250 and &1.bcc.pass_mod_256)
          )
      }
    }
  end

  # Structurally valid, untainted closed candidate — the population over
  # which BCC hypothesis statistics are meaningful.
  defp qualifying_candidate?(
         %Event{kind: :frame, status: :complete, recovery_tainted: false} = event
       ) do
    not undersized_header?(event)
  end

  defp qualifying_candidate?(_event), do: false

  defp undersized_header?(%Event{frame: %{header: %{address_type: nil}}}), do: true
  defp undersized_header?(_event), do: false

  @doc """
  Candidate eligibility gate for any future routing of link events into
  qualified replay observations. This is **candidate eligibility, not trust
  in a real machine**: nothing here validates the installation's framing.

  A frame candidate is eligible only when all of the following hold:

    * it is structurally closed and its declared length agrees with the
      observed body (`:complete`);
    * its body is structurally interpretable — at least the six header
      bytes (address type + distant address), so an empty or undersized
      body is never eligible even with a self-consistent BCC;
    * **exactly one** printed BCC hypothesis passes. A candidate passing
      both (small sum, equal residues) is ambiguous and stays out until
      independently corroborated; passing neither is excluded;
    * it is not recovery-tainted: no malformed/oversized structure and no
      length-mismatched frame occurred earlier in the same capture segment.
      Recovered candidates stay out of qualified observations until
      independently corroborated.

  Malformed, incomplete, poll, control and noise events are never eligible.
  """
  def frame_eligible?(%Event{
        kind: :frame,
        status: :complete,
        recovery_tainted: false,
        frame: %{header: %{address_type: address_type}},
        bcc: %{pass_mod_250: pass_250, pass_mod_256: pass_256}
      })
      when not is_nil(address_type) do
    (pass_250 and not pass_256) or (pass_256 and not pass_250)
  end

  def frame_eligible?(_event), do: false

  defp count_kind(events, kind), do: Enum.count(events, &match?(%Event{kind: ^kind}, &1))

  defp count(events, kind, status),
    do: Enum.count(events, &match?(%Event{kind: ^kind, status: ^status}, &1))

  # -- byte consumer ---------------------------------------------------------

  defp consume_byte(%__MODULE__{mode: :scan} = state, b) do
    cond do
      b == @dle ->
        {noise_events, state} = take_noise(state)

        state = %{
          state
          | mode: :dle_hold,
            raw: <<@dle>>,
            start_offset: state.offset,
            offset: state.offset + 1
        }

        {noise_events, state}

      b in [@eot, @ack, @nak] ->
        {noise_events, state} = take_noise(state)

        event = %Event{
          kind: :control,
          status: :complete,
          raw: <<b>>,
          offset_start: state.offset,
          offset_end: state.offset + 1,
          direction: state.direction,
          control: control_name(b)
        }

        {noise_events ++ [event], %{state | offset: state.offset + 1}}

      true ->
        noise_start = state.noise_start || state.offset

        state = %{
          state
          | noise: state.noise <> <<b>>,
            noise_start: noise_start,
            offset: state.offset + 1
        }

        # Bounded noise: flush deterministically at the configured bound so
        # an unclassified run can never grow without limit. The flush point
        # depends on the byte count, never on chunk boundaries.
        if byte_size(state.noise) >= state.max_noise_bytes do
          take_noise(state, [:noise_bound_flush, {:max_noise_bytes, state.max_noise_bytes}])
        else
          {[], state}
        end
    end
  end

  defp consume_byte(%__MODULE__{mode: :dle_hold} = state, b) do
    state = %{state | raw: state.raw <> <<b>>, offset: state.offset + 1}

    cond do
      b == @stx ->
        {[],
         %{
           state
           | mode: :frame_addr,
             frame: %{link_address: nil, length_declared: nil, body: <<>>, body_count: 0}
         }}

      b == @enq ->
        {[], %{state | mode: :poll_addr}}

      true ->
        {malformed(state, {:unexpected_byte_after_dle, b}), resync(taint(state))}
    end
  end

  defp consume_byte(%__MODULE__{mode: :poll_addr} = state, b) do
    state = %{state | raw: state.raw <> <<b>>, offset: state.offset + 1}

    event = %Event{
      kind: :poll,
      status: :complete,
      raw: state.raw,
      offset_start: state.start_offset,
      offset_end: state.offset,
      direction: state.direction,
      poll: %{link_address: b}
    }

    {[event], resync(state)}
  end

  defp consume_byte(%__MODULE__{mode: :frame_addr} = state, b) do
    state = %{state | raw: state.raw <> <<b>>, offset: state.offset + 1}

    case bound(state) do
      :ok ->
        {[], %{state | mode: :frame_len, frame: %{state.frame | link_address: b}}}

      {:oversized, ev} ->
        {ev, resync(taint(state))}
    end
  end

  defp consume_byte(%__MODULE__{mode: :frame_len} = state, b) do
    state = %{state | raw: state.raw <> <<b>>, offset: state.offset + 1}

    case bound(state) do
      :ok ->
        frame = %{state.frame | length_declared: b}
        {[], %{state | mode: :frame_body, frame: frame, escape: false}}

      {:oversized, ev} ->
        {ev, resync(taint(state))}
    end
  end

  defp consume_byte(%__MODULE__{mode: :frame_body, escape: true} = state, b) do
    state = %{state | raw: state.raw <> <<b>>, offset: state.offset + 1}

    cond do
      b == @dle ->
        # Doubled <DLE>: one data byte on the wire counted twice by the BCC
        # sum, as both printed references describe (938880 p. 40 remark).
        frame = %{
          state.frame
          | body: state.frame.body <> <<@dle>>,
            body_count: state.frame.body_count + 1
        }

        case bound(state) do
          :ok -> {[], %{state | frame: frame, escape: false}}
          {:oversized, ev} -> {ev, resync(taint(state))}
        end

      b == @etx ->
        case bound(state) do
          :ok -> {[], %{state | mode: :frame_bcc, escape: false}}
          {:oversized, ev} -> {ev, resync(taint(state))}
        end

      true ->
        {malformed(state, {:invalid_escape_sequence, b}), resync(taint(state))}
    end
  end

  defp consume_byte(%__MODULE__{mode: :frame_body} = state, b) do
    state = %{state | raw: state.raw <> <<b>>, offset: state.offset + 1}

    cond do
      b == @dle ->
        case bound(state) do
          :ok -> {[], %{state | escape: true}}
          {:oversized, ev} -> {ev, resync(taint(state))}
        end

      true ->
        frame = %{
          state.frame
          | body: state.frame.body <> <<b>>,
            body_count: state.frame.body_count + 1
        }

        case bound(state) do
          :ok -> {[], %{state | frame: frame}}
          {:oversized, ev} -> {ev, resync(taint(state))}
        end
    end
  end

  defp consume_byte(%__MODULE__{mode: :frame_bcc} = state, b) do
    raw = state.raw <> <<b>>
    state = %{state | raw: raw, offset: state.offset + 1}

    # The closing BCC byte counts against the same bound as every other
    # byte: a frame whose total raw size exceeds the bound is oversized,
    # even when only the final byte crossed it.
    case bound(state) do
      {:oversized, ev} ->
        {ev, resync(taint(state))}

      :ok ->
        # Both printed rules sum "all the bytes between <DLE> and the last data
        # byte inclusive", counting the second <DLE> of escape pairs: on the wire
        # that is everything from the <STX> up to the last data byte.
        summed = :binary.part(raw, 1, byte_size(raw) - 4)
        bcc = Checksum.verdict(b, summed)

        length_ok = state.frame.body_count == state.frame.length_declared

        # A lying declared length is itself damage: the candidate is
        # excluded, and later candidates in this segment are recovery-tainted.
        tainted = state.recovery_tainted or not length_ok

        event = %Event{
          kind: :frame,
          status: (length_ok && :complete) || :length_mismatch,
          raw: raw,
          offset_start: state.start_offset,
          offset_end: state.offset,
          direction: state.direction,
          frame: Map.merge(state.frame, %{header: split_header(state.frame.body)}),
          bcc: bcc,
          recovery_tainted: tainted,
          detail: frame_detail(state.frame, length_ok) ++ taint_detail(tainted)
        }

        {[event], resync(%{state | recovery_tainted: tainted})}
    end
  end

  defp split_header(body) when byte_size(body) >= 6 do
    <<type, distant::binary-size(5), tpdu::binary>> = body
    <<network, station, port, module, channel>> = distant

    %{
      address_type: type,
      distant_address: %{
        network: network,
        station: station,
        port: port,
        module: module,
        channel: channel
      },
      tpdu: tpdu
    }
  end

  defp split_header(body) do
    %{address_type: nil, distant_address: nil, tpdu: nil, undersized_body: byte_size(body)}
  end

  defp frame_detail(frame, length_ok) do
    detail =
      if length_ok,
        do: [],
        else: [
          {:declared_length, frame.length_declared},
          {:observed_body_bytes, frame.body_count}
        ]

    if frame.length_declared != nil and frame.length_declared < 6 do
      [{:declared_length_below_header, frame.length_declared} | detail]
    else
      detail
    end
  end

  defp partial_frame(%__MODULE__{frame: nil}), do: nil

  defp partial_frame(%__MODULE__{frame: frame}) do
    Map.merge(frame, %{header: split_header(frame.body)})
  end

  # Buffering is bounded: a frame whose raw length grows beyond the bound is
  # surfaced as malformed with the raw bytes retained up to the bound, and
  # the parser resynchronizes by scanning (the remainder stays visible as
  # noise). The exact-bound case is allowed so a legitimate frame of exactly
  # `max_frame_bytes` bytes is not rejected.
  defp bound(state) do
    if byte_size(state.raw) > state.max_frame_bytes do
      ev = %Event{
        kind: :malformed,
        status: :oversized,
        raw: state.raw,
        offset_start: state.start_offset,
        offset_end: state.offset,
        direction: state.direction,
        frame: partial_frame(state),
        recovery_tainted: true,
        detail:
          [
            {:max_frame_bytes, state.max_frame_bytes},
            :raw_retained_up_to_bound
          ] ++ recovery_detail(state)
      }

      {:oversized, [ev]}
    else
      :ok
    end
  end

  defp malformed(state, reason) do
    [
      %Event{
        kind: :malformed,
        status: elem(reason, 0),
        raw: state.raw,
        offset_start: state.start_offset,
        offset_end: state.offset,
        direction: state.direction,
        frame: partial_frame(state),
        recovery_tainted: true,
        detail: [
          reason
          | recovery_detail(state)
        ]
      }
    ]
  end

  defp taint(state), do: %{state | recovery_tainted: true}

  defp taint_detail(true), do: [{:recovery_tainted, true}]
  defp taint_detail(false), do: []

  # Explicit recovery metadata: how the parser behaved after the damage.
  # The policy is maximal visibility — nothing is discarded or repaired; the
  # bytes after the damaged structure surface as noise until the next
  # recognized delimiter, and every step is traceable via the offsets.
  defp recovery_detail(state) do
    [
      {:recovery,
       %{
         policy: :rescan_from_next_input_byte,
         damaged_bytes_retained: byte_size(state.raw),
         resumed_scan_at_offset: state.offset
       }}
    ]
  end

  defp resync(state) do
    %{state | mode: :scan, raw: <<>>, frame: nil, escape: false}
  end

  # Noise (bytes outside any recognized structure) accumulates until the
  # next recognized delimiter, the configured noise bound, or the end of
  # input, so event boundaries depend on content, never on chunk boundaries.
  defp take_noise(state, extra_detail \\ [])

  defp take_noise(%__MODULE__{noise: <<>>} = state, _extra_detail) do
    {[], %{state | noise_start: nil}}
  end

  defp take_noise(%__MODULE__{} = state, extra_detail) do
    event = %Event{
      kind: :noise,
      status: :unclassified,
      raw: state.noise,
      offset_start: state.noise_start,
      offset_end: state.noise_start + byte_size(state.noise),
      direction: state.direction,
      detail: [:bytes_outside_any_recognized_structure] ++ extra_detail
    }

    {[event], %{state | noise: <<>>, noise_start: nil}}
  end

  defp control_name(@eot), do: :eot
  defp control_name(@ack), do: :ack
  defp control_name(@nak), do: :nak
end
