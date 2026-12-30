defmodule ScmRecord.PairingTest do
  @moduledoc """
  S03 (review V2): a recorded reply is correlated only when a capture-level
  resolver finds a compatible earlier request in the same uninterrupted
  session. A `request_ref` label, or an `example` label on recorded data,
  never establishes correlation by itself.

  All records below are constructed synthetic test data.
  """

  use ExUnit.Case, async: true

  alias ScmRecord.Replay
  alias ScmRecord.Replay.Record
  alias ScmRecord.State

  @good_frame "10 02 02 0E 20 00 FE 54 00 00 36 00 B5 00 00 00 01 00 10 03 7C"
  @damaged_frame "10 02 02 11 20 00 FE 54 00 00 36 00 B5 00 00 00 01 00 10 03 7F"
  @reply_hex "66 00 53 00"

  setup do
    dir = Path.join(System.tmp_dir!(), "scm-pairing-test-#{System.unique_integer()}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    %{dir: dir}
  end

  defp recorded(id, direction, time_us, hex, extra) do
    Map.merge(
      %{
        "source_id" => id,
        "origin" => "recorded",
        "layer" => "application",
        "direction" => direction,
        "direction_basis" => "measured",
        "time_us" => time_us,
        "time_basis" => "measured",
        "hex" => hex,
        "source" => "synthetic test construction"
      },
      normalize(extra)
    )
    |> normalize()
  end

  # Elixir nil is not JSON null for the OTP encoder.
  defp normalize(map), do: Map.reject(map, fn {_key, value} -> is_nil(value) end)

  defp gap(id, time_us, direction \\ "unknown") do
    recorded(id, direction, time_us, nil, %{"gap" => true, "direction_basis" => nil})
    |> Map.delete("hex")
  end

  defp request(id \\ "req-1", time_us \\ 1000, extra \\ %{}) do
    recorded(
      id,
      "pc_to_cnc",
      time_us,
      "10 04",
      Map.merge(
        %{
          "context" => %{
            "role" => "request",
            "service" => "read_object",
            "family_decimal" => 181
          }
        },
        Map.new(extra)
      )
    )
  end

  defp reply(id \\ "reply-1", time_us \\ 2000, extra \\ %{}) do
    recorded(
      id,
      "cnc_to_pc",
      time_us,
      @reply_hex,
      Map.merge(
        %{
          "context" => %{
            "role" => "reply",
            "family_decimal" => 181,
            "word_order" => "little",
            "request_ref" => "req-1"
          }
        },
        Map.new(extra)
      )
    )
  end

  defp negative(id, time_us, extra) do
    recorded(id, "cnc_to_pc", time_us, "FD", %{
      "context" => %{"role" => "reply", "family_decimal" => 181, "request_ref" => "req-1"}
    })
    |> Map.merge(Map.new(extra))
  end

  defp decode(dir, records, origin_fun \\ & &1) do
    path = Path.join(dir, "pairing-#{System.unique_integer([:positive])}.json")

    File.write!(
      path,
      :json.encode(%{
        "schema_version" => 1,
        "session" => "pairing-session",
        "records" => Enum.map(records, origin_fun)
      })
    )

    {:ok, stream} = Replay.load_stream(path)
    Replay.decode_events(stream)
  end

  defp application_events(events) do
    # Request records are application-layer too; only replies are inspected.
    for {:application, record, decoded} <- events, record.context["role"] != "request" do
      {record.source_id, decoded}
    end
  end

  defp observe(events), do: ScmRecord.observe(events, session: "pairing-session")

  test "a recorded reply paired with a compatible earlier request is correlated and displayed", %{
    dir: dir
  } do
    events = decode(dir, [request(), reply()])
    [{_id, decoded}] = application_events(events)

    assert decoded.correlation == :correlated
    assert decoded.quality == :decoded
    assert decoded.values.programme_number == 83
    assert Enum.any?(decoded.notes, &String.contains?(&1, "req-1"))

    state = observe(events)
    observation = State.fetch(state, :programme_number)
    assert observation.quality == :decoded
    assert observation.value == 83
  end

  test "a dangling request reference never establishes correlation or revives a value", %{
    dir: dir
  } do
    # Standalone: the referenced request does not exist.
    [{_id, decoded}] =
      application_events(
        decode(dir, [
          reply("reply-1", 2000, %{
            "context" => %{
              "family_decimal" => 181,
              "word_order" => "little",
              "request_ref" => "no-such-request"
            }
          })
        ])
      )

    assert decoded.correlation == :uncorrelated
    assert decoded.quality == :unknown_context
    assert Enum.any?(decoded.notes, &String.contains?(&1, "pairing rejected"))

    # After a valid value: the unvalidated reply withdraws it, never keeps or revives it.
    dangling =
      reply("reply-2", 3000, %{
        "context" => %{
          "family_decimal" => 181,
          "word_order" => "little",
          "request_ref" => "no-such-request"
        }
      })

    state = observe(decode(dir, [request(), reply(), dangling]))

    observation = State.fetch(state, :programme_number)
    assert observation.quality == :unknown
    assert observation.value == nil
    assert State.fetch_last_known(state, :programme_number).value == 83
  end

  test "a future reference (request after the reply) is rejected", %{dir: dir} do
    [{_id, decoded}] =
      application_events(decode(dir, [reply("reply-1", 1000), request("req-1", 2000)]))

    assert decoded.correlation == :uncorrelated
    assert decoded.quality == :unknown_context
  end

  test "a request may be referenced once; a reused reference is rejected", %{dir: dir} do
    second = reply("reply-2", 3000)
    events = decode(dir, [request(), reply(), second])
    results = application_events(events)

    assert [{_, %{correlation: :correlated}}, {_, %{correlation: :uncorrelated}}] = results
    assert State.fetch(observe(events), :programme_number).quality == :unknown
  end

  test "a reference to another reply is ambiguous and rejected", %{dir: dir} do
    first = reply("reply-1", 2000)

    second =
      reply("reply-2", 3000, %{
        "context" => %{
          "family_decimal" => 181,
          "word_order" => "little",
          "request_ref" => "reply-1"
        }
      })

    [{_, a}, {_, b}] = application_events(decode(dir, [request(), first, second]))

    assert a.correlation == :correlated
    assert b.correlation == :uncorrelated
  end

  test "a reference across a recording gap is rejected", %{dir: dir} do
    events = decode(dir, [request(), gap("gap-1", 1500), reply()])
    [{_id, decoded}] = application_events(events)

    assert decoded.correlation == :uncorrelated
    assert Enum.any?(decoded.notes, &String.contains?(&1, "gap"))

    # The gap itself still marks the session's values stale (D9).
    state = observe(decode(dir, [request(), reply(), gap("gap-1", 2500)]))
    assert State.fetch(state, :programme_number).quality == :stale
  end

  test "direction must be known on both sides and evidenced for recorded data", %{dir: dir} do
    inferred = request("req-1", 1000, %{"direction_basis" => "inferred"})
    [{_, inferred_result}] = application_events(decode(dir, [inferred, reply()]))
    assert inferred_result.correlation == :uncorrelated

    unknown = reply("reply-1", 2000, %{"direction" => "unknown", "direction_basis" => nil})
    [{_, unknown_result}] = application_events(decode(dir, [request(), unknown]))
    assert unknown_result.correlation == :uncorrelated

    same_side = reply("reply-1", 2000, %{"direction" => "pc_to_cnc"})
    [{_, same_result}] = application_events(decode(dir, [request(), same_side]))
    assert same_result.correlation == :uncorrelated
  end

  test "service and object must agree between request and reply", %{dir: dir} do
    other_object =
      request("req-1", 1000, %{
        "context" => %{"role" => "request", "service" => "read_object", "family_decimal" => 153}
      })

    [{_, a}] = application_events(decode(dir, [other_object, reply()]))
    assert a.correlation == :uncorrelated

    # The request states the service; a reply that declares a different one
    # does not belong to it. A reply that declares none inherits the request's.
    other_service =
      reply("reply-1", 2000, %{
        "context" => %{
          "role" => "reply",
          "family_decimal" => 181,
          "word_order" => "little",
          "service" => "write_object",
          "request_ref" => "req-1"
        }
      })

    [{_, b}] = application_events(decode(dir, [request(), other_service]))
    assert b.correlation == :uncorrelated

    silent =
      reply("reply-1", 2000, %{
        "context" => %{"role" => "reply", "word_order" => "little", "request_ref" => "req-1"}
      })

    [{_, c}] = application_events(decode(dir, [request(), silent]))
    assert c.correlation == :correlated
    assert c.values.programme_number == 83
  end

  test "an example label on recorded data is an annotation, never an illustrative machine value",
       %{dir: dir} do
    labelled =
      reply("reply-1", 2000, %{
        "context" => %{
          "family_decimal" => 181,
          "word_order" => "little",
          "example" => "Read current programme number"
        }
      })

    [{_id, decoded}] = application_events(decode(dir, [labelled]))

    assert decoded.quality == :decoded
    assert decoded.correlation == :provisional
    assert State.fetch(observe(decode(dir, [labelled])), :programme_number).value == nil
  end

  test "an illustrative fixture (derived origin with a documented example) stays illustrative", %{
    dir: dir
  } do
    example = %{
      "source_id" => "example-18",
      "origin" => "derived",
      "layer" => "application",
      "direction" => "unknown",
      "hex" => @reply_hex,
      "context" => %{
        "family_decimal" => 181,
        "word_order" => "little",
        "example" => "Read current programme number"
      },
      "source" => "938914.pdf p. 18"
    }

    [{_id, decoded}] = application_events(decode(dir, [example]))
    assert decoded.quality == :illustrative
    assert decoded.correlation == :correlated
    assert State.fetch(observe(decode(dir, [example])), :programme_number).value == 83
  end

  test "a non-recorded request_ref label is still only as good as its resolution", %{dir: dir} do
    # Synthetic origin, no such request in the stream: the label alone is
    # an annotation, not a verified pairing.
    labelled =
      reply("reply-1", 2000, %{
        "origin" => "synthetic",
        "context" => %{
          "family_decimal" => 181,
          "word_order" => "little",
          "request_ref" => "no-such-request"
        }
      })

    [{_id, decoded}] = application_events(decode(dir, [labelled]))
    assert decoded.correlation == :uncorrelated

    # With the request present and compatible, a synthetic pair resolves too.
    synthetic_request = request("req-1", 1000, %{"origin" => "synthetic"})
    synthetic_reply = reply("reply-1", 2000, %{"origin" => "synthetic"})
    [{_, resolved}] = application_events(decode(dir, [synthetic_request, synthetic_reply]))
    assert resolved.correlation == :correlated
  end

  test "negative answers: a resolved one invalidates its key, an unresolved one withdraws the session",
       %{dir: dir} do
    resolved = observe(decode(dir, [request(), reply(), negative("neg-1", 3000, %{})]))
    observation = State.fetch(resolved, :programme_number)
    assert observation.quality == :unknown
    assert Enum.any?(observation.notes, &String.contains?(&1, "negative answer"))
    assert State.fetch_last_known(resolved, :programme_number).value == 83

    unresolved = negative("neg-2", 3000, %{"context" => %{"request_ref" => "no-such-request"}})
    state = observe(decode(dir, [request(), reply(), unresolved]))
    assert State.fetch(state, :programme_number).quality == :unknown
    assert State.fetch_last_known(state, :programme_number).value == 83
  end

  test "link-layer request evidence must survive structural checks", %{dir: dir} do
    link_request = fn hex ->
      recorded("req-1", "pc_to_cnc", 1000, hex, %{
        "layer" => "link",
        "context" => %{"role" => "request", "service" => "read_object", "family_decimal" => 181}
      })
    end

    [{_, eligible}] = application_events(decode(dir, [link_request.(@good_frame), reply()]))
    assert eligible.correlation == :correlated

    [{_, damaged}] = application_events(decode(dir, [link_request.(@damaged_frame), reply()]))
    assert damaged.correlation == :uncorrelated
    assert Enum.any?(damaged.notes, &String.contains?(&1, "structure"))
  end

  test "the pairing resolution is exposed for review", %{dir: dir} do
    path = Path.join(dir, "review.json")

    File.write!(
      path,
      :json.encode(%{
        "schema_version" => 1,
        "session" => "pairing-session",
        "records" => [request(), reply("reply-1", 2000), reply("reply-2", 3000)]
      })
    )

    {:ok, stream} = Replay.load_stream(path)
    pairings = Replay.pairings(stream)

    assert Enum.sort(Map.to_list(pairings)) == [
             {"reply-1", {:ok, "req-1"}},
             {"reply-2", {:error, {:reused_request, "req-1"}}}
           ]

    assert [
             %Record{source_id: "req-1"},
             %Record{source_id: "reply-1"},
             %Record{source_id: "reply-2"}
           ] = stream.records
  end

  # --- V10 (follow-up review of 1d5a01c): non-message records never pair ----
  #
  # A gap marker is not a message: it can be neither the request nor the
  # reply endpoint of a pair, and a reference written on it must be rejected
  # explicitly without consuming the referenced request.

  defp annotated_gap(id, direction, time_us, context) do
    recorded(id, direction, time_us, nil, %{"gap" => true, "context" => context})
    |> Map.delete("hex")
  end

  defp pairings_of(dir, records) do
    path = Path.join(dir, "v10-#{System.unique_integer([:positive])}.json")

    File.write!(
      path,
      :json.encode(%{
        "schema_version" => 1,
        "session" => "pairing-session",
        "records" => records
      })
    )

    {:ok, stream} = Replay.load_stream(path)
    {Replay.pairings(stream), Replay.decode_events(stream)}
  end

  test "a gap cannot serve as the request endpoint", %{dir: dir} do
    gap_request =
      annotated_gap("req-1", "pc_to_cnc", 1000, %{
        "role" => "request",
        "service" => "read_object",
        "family_decimal" => 181,
        "loss_ref" => "loss-1"
      })

    [{_id, decoded}] = application_events(decode(dir, [gap_request, reply()]))

    assert decoded.correlation == :uncorrelated
    assert Enum.any?(decoded.notes, &String.contains?(&1, "gap"))
  end

  test "a gap carrying a reply reference is rejected and never consumes the request", %{dir: dir} do
    gap_ref = %{
      "role" => "reply",
      "family_decimal" => 181,
      "request_ref" => "req-1"
    }

    # The clean reply precedes the gap: it resolves, and the gap's reference
    # is rejected explicitly without consuming the request.
    {pairings, events} =
      pairings_of(dir, [
        request(),
        reply("reply-1", 2000),
        annotated_gap("gap-1", "cnc_to_pc", 2500, gap_ref)
      ])

    assert pairings["gap-1"] == {:error, {:reference_on_gap, "gap-1"}}
    assert pairings["reply-1"] == {:ok, "req-1"}

    [{_, decoded}] = application_events(events)
    assert decoded.correlation == :correlated
    assert decoded.values.programme_number == 83

    # The gap between request and reply: the reply is rejected for crossing
    # the gap — never because the gap "used" the request first.
    {pairings2, _events2} =
      pairings_of(dir, [
        request(),
        annotated_gap("gap-1", "cnc_to_pc", 1500, gap_ref),
        reply("reply-1", 2000)
      ])

    assert pairings2["gap-1"] == {:error, {:reference_on_gap, "gap-1"}}
    assert pairings2["reply-1"] == {:error, {:cross_gap_reference, "req-1", "gap-1"}}
  end

  test "an empty request payload is rejected with an explicit reason", %{dir: dir} do
    empty_request = Map.put(request(), "payload", "")
    {pairings, events} = pairings_of(dir, [empty_request, reply()])

    assert pairings["reply-1"] == {:error, {:empty_request_payload, "req-1"}}

    [{_, decoded}] = application_events(events)
    assert decoded.correlation == :uncorrelated
  end

  test "a request candidate that is itself a reply is ambiguous", %{dir: dir} do
    ambiguous =
      request("req-1", 1000, %{
        "context" => %{
          "role" => "request",
          "service" => "read_object",
          "family_decimal" => 181,
          "request_ref" => "req-0"
        }
      })

    [{_, decoded}] =
      application_events(decode(dir, [request("req-0", 500), ambiguous, reply("reply-1", 2000)]))

    assert decoded.correlation == :uncorrelated
    assert Enum.any?(decoded.notes, &String.contains?(&1, "ambiguous"))
  end
end
