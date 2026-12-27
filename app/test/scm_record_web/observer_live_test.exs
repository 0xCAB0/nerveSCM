defmodule ScmRecordWeb.ObserverLiveTest do
  @moduledoc """
  Tests for the local replay-only viewer: endpoint dispatch, static assets,
  LiveView rendering, playback controls, fixture selection and switching,
  BCC comparison and parser diagnostics.

  Runs serially against the in-process endpoint (server: false) — no socket
  or network access is involved.
  """

  use ScmRecordWeb.ConnCase, async: false

  alias ScmRecordWeb.ObserverLive

  defp open_fixture(fixture_id) do
    live_isolated(build_conn(), ObserverLive, session: %{"fixture" => fixture_id})
  end

  describe "HTTP endpoint" do
    test "serves the observer page with the replay-only banner and LiveView scripts" do
      conn = get(build_conn(), "/observer")

      html = html_response(conn, 200)
      assert html =~ "offline replay observer"
      assert html =~ "REPLAY ONLY — NOT CONNECTED TO ANY MACHINE"
      assert html =~ "/assets/vendor/live_view/phoenix_live_view.js"
      assert html =~ "/assets/vendor/phoenix/phoenix.js"
      assert html =~ "/assets/app.css"
      assert html =~ "csrf-token"
    end

    test "serves the stylesheet and vendored LiveView JavaScript" do
      for path <- [
            "/assets/app.css",
            "/assets/vendor/phoenix/phoenix.js",
            "/assets/vendor/live_view/phoenix_live_view.js"
          ] do
        conn = get(build_conn(), path)
        assert conn.status == 200, "#{path} returned #{conn.status}"
      end
    end

    test "root path also opens the observer" do
      conn = get(build_conn(), "/")
      assert html_response(conn, 200) =~ "offline replay observer"
    end
  end

  describe "replay session from session parameter" do
    test "renders the application fixture timeline with provenance" do
      {:ok, view, html} = open_fixture("stream-application")

      assert html =~ "0 / 4"
      assert html =~ "book-example-18"
      assert html =~ "66 00 53 00"
      assert html =~ "938914.pdf p. 18"
      assert html =~ "read-object positive reply"
      assert html =~ "illustrative"
      assert html =~ "BCC hypothesis comparison"
      assert html =~ "Parser errors and recovery diagnostics"
      assert render(view) =~ "No observations applied yet"
    end

    test "playback controls move the cursor and reconstruct history" do
      {:ok, view, _html} = open_fixture("stream-application")

      html = view |> element("#btn-next") |> render_click()
      assert html =~ "1 / 4"
      assert html =~ "programme_number"

      # At cursor 1 the correlated example reply displays 83 as illustrative.
      observations = view |> element("#observations-card") |> render()
      assert observations =~ "83"
      assert observations =~ "illustrative"
      assert observations =~ "938914.pdf p. 18"

      # At cursor 2 the uncorrelated reply withdraws the current value, while
      # the last-known record keeps 83 for review.
      html = view |> element("#btn-next") |> render_click()
      assert html =~ "2 / 4"

      observations = view |> element("#observations-card") |> render()
      assert observations =~ "withdrawn from display"
      assert observations =~ "Preserved last-known values"
      assert view |> element("#last-known-table") |> render() =~ "83"

      # Stepping back reconstructs the earlier moment.
      html = view |> element("#btn-back") |> render_click()
      assert html =~ "1 / 4"
      observations = view |> element("#observations-card") |> render()
      assert observations =~ "83"
      refute observations =~ "withdrawn from display"

      html = view |> element("#btn-reset") |> render_click()
      assert html =~ "0 / 4"

      html = view |> element("#btn-last") |> render_click()
      assert html =~ "4 / 4"
    end

    test "clicking a timeline event seeks the cursor to include it" do
      {:ok, view, _html} = open_fixture("stream-application")

      html = view |> element("#seek-0") |> render_click()
      assert html =~ "1 / 4"

      html = view |> element("#seek-2") |> render_click()
      assert html =~ "3 / 4"
    end

    test "link fixture shows raw hex, BCC comparison and trust verdicts" do
      {:ok, view, html} = open_fixture("stream-link")

      assert html =~ "0 / 5"
      assert html =~ "10 02 02 0E"
      assert html =~ "candidate data frame (complete)"

      # Per-frame hypothesis comparison is rendered in the event details.
      full = render(view)
      assert full =~ "mod 250 → 124"
      assert full =~ "mod 256 → 112"
      assert full =~ "distinguishes: true"
      assert full =~ "candidate eligibility: eligible"

      # Poll and control bytes are visible as separate events.
      assert html =~ "polling message DLE ENQ"
      assert html =~ "control byte eot"
      assert html =~ "control byte ack"
      assert html =~ "control byte nak"
    end

    test "damaged fixture surfaces parser errors and recovery diagnostics" do
      {:ok, view, html} = open_fixture("stream-damaged")

      assert html =~ "length_mismatch"
      assert html =~ "malformed: invalid_escape_sequence"
      assert html =~ "rescan_from_next_input_byte"
      assert html =~ "incomplete"
      assert html =~ "length mismatch"

      assert view |> element("#diag-malformed") |> render() =~ "2"
      assert view |> element("#diag-incomplete") |> render() =~ "1"

      # The length-damaged frame passes modulo 250 but is not eligible for
      # qualified observations: the eligibility gate is shown as not eligible.
      full = render(view)
      assert full =~ "candidate eligibility: not eligible"
    end

    test "R5: link rows show capture spans and the two-level BCC statistics" do
      {:ok, view, html} = open_fixture("stream-link")

      # The frame completed by part-2 is attributed to both contributing
      # records with their time range, not to the completing record alone.
      assert html =~ "span: synthetic-request-part-1, synthetic-request-part-2"
      assert html =~ "segment 0"
      assert html =~ "time 1000–2000 µs"
      assert html =~ "emission order"

      # Qualifying vs all-candidate statistics are both rendered.
      qualifying = view |> element("#qualifying-table") |> render()
      assert qualifying =~ "Qualifying candidates"
      assert qualifying =~ "Pass both (ambiguous)"

      excluded = view |> element("#excluded-table") |> render()
      assert excluded =~ "Recovery-tainted"
      assert excluded =~ "Undersized header"

      # The clean stream-link frame is the only qualifying candidate and it
      # passes exactly the modulo-250 hypothesis.
      assert html =~ "All closed frame candidates (raw diagnostics)"
    end
  end

  describe "fixture selection form and supervised sessions" do
    test "lists the synthetic fixtures and opens a session on submit" do
      {:ok, view, html} = live_isolated(build_conn(), ObserverLive)

      assert html =~ "Select a synthetic fixture"
      assert html =~ "stream-application"
      assert html =~ "stream-link"
      assert html =~ "stream-damaged"
      # The cases file is not a replay stream and is not listed.
      refute html =~ "examples"

      html =
        view
        |> form("#fixture-form", %{"fixture" => "stream-application"})
        |> render_submit()

      assert html =~ "0 / 4"
      assert html =~ "book-example-18"
      assert html =~ "Supervised replay sessions"
      assert html =~ "switch-stream-application"
    end

    test "switching fixtures keeps both supervised sessions and their cursors" do
      {:ok, view, _html} = live_isolated(build_conn(), ObserverLive)

      view
      |> form("#fixture-form", %{"fixture" => "stream-application"})
      |> render_submit()

      view |> element("#btn-next") |> render_click()

      html =
        view
        |> form("#fixture-form", %{"fixture" => "stream-link"})
        |> render_submit()

      assert html =~ "0 / 5"
      assert html =~ "candidate data frame"

      # Both sessions are still alive and listed.
      assert html =~ "switch-stream-application"
      assert html =~ "switch-stream-link"

      # Switching back restores the earlier session's cursor (state is kept
      # in the supervised session process, not in the browser).
      html = view |> element("#switch-stream-application") |> render_click()
      assert html =~ "1 / 4"
      assert html =~ "938914.pdf p. 18"
    end

    test "an unknown fixture reports an error without crashing" do
      {:ok, _view, html} = open_fixture("no-such-fixture")

      assert html =~ "Unknown fixture"
      assert html =~ "error-card"
      refute html =~ "Replay timeline"
    end
  end

  describe "bounds and pagination" do
    setup do
      dir = Path.join(System.tmp_dir!(), "scm-live-test-#{System.unique_integer()}")
      File.mkdir_p!(dir)

      records =
        for i <- 1..60 do
          %{
            "source_id" => "r-#{i}",
            "origin" => "synthetic",
            "layer" => "application",
            "direction" => "unknown",
            "hex" => "66 00 53 00"
          }
        end

      File.write!(
        Path.join(dir, "sixty.json"),
        ScmRecord.ReplayTest.TmpJson.encode(%{"schema_version" => 1, "records" => records})
      )

      old_dir = Application.get_env(:scm_record, :fixture_dir)
      Application.put_env(:scm_record, :fixture_dir, dir)

      on_exit(fn ->
        if old_dir,
          do: Application.put_env(:scm_record, :fixture_dir, old_dir),
          else: Application.delete_env(:scm_record, :fixture_dir)

        File.rm_rf!(dir)
      end)

      %{dir: dir}
    end

    test "timeline rows are paginated and page navigation keeps the cursor" do
      {:ok, view, html} =
        live_isolated(build_conn(), ObserverLive, session: %{"fixture" => "sixty"})

      assert html =~ "0 / 60"
      assert html =~ "Page 1 / 2"
      assert html =~ "event-49"
      refute html =~ "event-50"

      html = view |> element("#btn-page-next") |> render_click()
      assert html =~ "Page 2 / 2"
      assert html =~ "event-50"
      assert html =~ "event-59"
      # Paging is a view change only: the cursor stays put.
      assert html =~ "0 / 60"

      html = view |> element("#btn-page-prev") |> render_click()
      assert html =~ "Page 1 / 2"
      refute html =~ "event-50"

      # Seeking to an event on the other page moves the visible page too.
      html = view |> element("#btn-last") |> render_click()
      assert html =~ "60 / 60"
      assert html =~ "Page 2 / 2"
    end

    test "session event bounds reject oversized timelines", %{dir: dir} do
      Application.put_env(:scm_record, :max_session_events, 10)
      on_exit(fn -> Application.delete_env(:scm_record, :max_session_events) end)

      id = "bounded-#{System.unique_integer([:positive])}"

      assert {:error, {:too_many_events, 60, 10}} =
               ScmRecord.Observer.start_session(id, Path.join(dir, "sixty.json"))

      refute id in ScmRecord.Observer.session_ids()
    end
  end
end
