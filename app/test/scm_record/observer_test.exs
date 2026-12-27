defmodule ScmRecord.ObserverTest do
  @moduledoc """
  The OTP supervision layer around replay sessions (ScmRecord.Observer and
  ScmRecord.Observer.Session). Replay only: no transport exists here.
  """

  use ExUnit.Case, async: true

  alias ScmRecord.Observer
  alias ScmRecord.Observer.Session
  alias ScmRecord.State

  @app_fixture "test/fixtures/stream-application.json"
  @link_fixture "test/fixtures/stream-link.json"
  @damaged_fixture "test/fixtures/stream-damaged.json"

  defp uid, do: "test-session-#{System.unique_integer([:positive])}"

  defp start_fixture(path, opts \\ []) do
    id = Keyword.get(opts, :id, uid())

    on_exit(fn -> Observer.stop_session(id) end)

    {:ok, _pid} = Observer.start_session(id, path)
    id
  end

  test "starts a supervised replay session at cursor zero" do
    id = start_fixture(@app_fixture)

    snapshot = Session.snapshot(id)

    assert snapshot.session_id == id
    assert snapshot.fixture_id == "stream-application.json"
    assert snapshot.cursor == 0
    assert snapshot.total == 4
    assert length(snapshot.records) == 4
    assert snapshot.time_base == :none
    assert map_size(snapshot.state.observations) == 0

    assert id in Observer.session_ids()
  end

  test "a duplicate session id reports already_started with the running pid" do
    id = start_fixture(@app_fixture)

    assert {:error, {:already_started, pid}} = Observer.start_session(id, @app_fixture)
    assert is_pid(pid)
  end

  test "playback steps the cursor deterministically and reconstructs history" do
    id = start_fixture(@app_fixture)

    {:ok, snap1} = Session.command(id, :next)
    assert snap1.cursor == 1

    observation = State.fetch(snap1.state, :programme_number)
    assert observation.value == 83
    assert observation.quality == :illustrative
    assert observation.source == "938914.pdf p. 18"

    {:ok, snap2} = Session.command(id, :next)
    assert snap2.cursor == 2

    withdrawn = State.fetch(snap2.state, :programme_number)
    assert withdrawn.quality == :unknown
    assert withdrawn.value == nil
    assert State.fetch_last_known(snap2.state, :programme_number).value == 83

    # Stepping back reconstructs the earlier moment exactly.
    {:ok, back} = Session.command(id, :back)
    assert back.cursor == 1
    assert back.state == snap1.state

    {:ok, reset} = Session.command(id, :reset)
    assert reset.cursor == 0
    assert map_size(reset.state.observations) == 0

    {:ok, last} = Session.command(id, :last)
    assert last.cursor == 4

    # Same command sequence from the same session yields the same snapshot.
    {:ok, again} = Session.command(id, {:seek, 1})
    assert again.state == snap1.state
  end

  test "commands clamp the cursor into 0..total and reject unknown commands" do
    id = start_fixture(@app_fixture)

    {:ok, snap} = Session.command(id, :back)
    assert snap.cursor == 0

    {:ok, snap} = Session.command(id, {:seek, 999})
    assert snap.cursor == 4

    {:ok, snap} = Session.command(id, {:seek, -5})
    assert snap.cursor == 0

    {:ok, snap} = Session.command(id, :next)
    assert snap.cursor == 1

    assert {:error, {:unknown_command, :sideways}} = Session.command(id, :sideways)
    assert Session.snapshot(id).cursor == 1
  end

  test "sessions are isolated from each other" do
    app = start_fixture(@app_fixture)
    link = start_fixture(@link_fixture)

    {:ok, _} = Session.command(app, :next)

    assert Session.snapshot(app).cursor == 1
    assert Session.snapshot(link).cursor == 0
    assert Session.snapshot(link).total == 5
  end

  test "stops a session and reports absence afterwards" do
    id = start_fixture(@app_fixture)

    assert :ok = Observer.stop_session(id)
    refute id in Observer.session_ids()
    assert {:error, :no_session} = Observer.stop_session(id)
  end

  test "an invalid stream fails to start instead of creating an empty session" do
    id = uid()

    assert {:error, {:invalid_stream, {:unreadable_file, _, :enoent}}} =
             Observer.start_session(id, "test/fixtures/does-not-exist.json")

    refute id in Observer.session_ids()
  end

  test "damaged stream fixture: diagnostics surface with recovery metadata" do
    id = start_fixture(@damaged_fixture)
    snapshot = Session.snapshot(id)

    summary = snapshot.link_summary
    assert summary.frames == 2
    assert summary.complete == 1
    assert summary.length_mismatch == 1
    assert summary.malformed == 2
    assert summary.incomplete == 1
    assert summary.noise == 2

    # Both frames pass the printed modulo-250 hypothesis; the damaged one
    # still fails the eligibility gate because its declared length lies.
    assert summary.bcc_pass_mod_250 == 2
    assert summary.bcc_pass_mod_256 == 0

    events = snapshot.events

    frames = for {:link, _r, e} <- events, e.kind == :frame, do: e
    [good, damaged] = frames

    assert ScmRecord.Protocol.Link.frame_eligible?(good)
    refute ScmRecord.Protocol.Link.frame_eligible?(damaged)

    # The trailing truncated frame is surfaced as incomplete at stream end.
    incomplete =
      Enum.find(events, fn
        {:link, _, e} -> e.kind == :incomplete
        _ -> false
      end)

    assert incomplete != nil
    {:link, record, event} = incomplete
    assert record.source_id == "synthetic-truncated-frame"
    assert {:buffered_bytes, n} = List.keyfind(event.detail, :buffered_bytes, 0)
    assert n > 0
  end
end
