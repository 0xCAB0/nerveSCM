defmodule ScmRecordWeb.ObserverLive do
  @moduledoc """
  The local, offline, **replay-only** protocol observation interface.

  This LiveView is a presentation layer over the pure engine and the
  `ScmRecord.Observer` sessions. It reads snapshots, renders them and sends
  playback commands — nothing else. There are no control actions, no
  serial/UART code, no machine commands and no database.

  Features (README roadmap phase 2):

    * fixture selection from the validated synthetic streams;
    * replay timeline with deterministic playback controls (cursor steps;
      no timers — see docs/decisions.md D14);
    * raw hexadecimal inspector per event with stream offsets;
    * decoded application messages with quality/confidence badges;
    * BCC hypothesis comparison (mod 250 vs mod 256) per frame and
      stream-wide summary;
    * current observations and separately preserved last-known values;
    * evidence provenance (document IDs and page locators) everywhere;
    * parser error and recovery diagnostics;
    * OTP-supervised replay sessions (list, switch between live sessions).
  """

  use Phoenix.LiveView, layout: {ScmRecordWeb.Layouts, :app}

  alias ScmRecord.Observer
  alias ScmRecord.Observer.Snapshot
  alias ScmRecord.Protocol.Link

  # Timeline rows are paginated: only one page of rows is held/rendered at
  # a time (the full event timeline stays in the supervised session).
  @page_size 50

  @impl true
  def mount(_params, session, socket) do
    socket =
      socket
      |> assign(
        fixtures: ScmRecordWeb.Fixtures.available(),
        sessions: Observer.session_ids(),
        session_id: nil,
        snapshot: nil,
        rows: [],
        page: 0,
        page_size: @page_size,
        error: nil,
        selected_fixture: nil
      )

    case session do
      %{"fixture" => fixture_id} when is_binary(fixture_id) ->
        {:ok, select_fixture(socket, fixture_id)}

      _ ->
        {:ok, socket}
    end
  end

  @impl true
  def handle_event("select", %{"fixture" => fixture_id}, socket) do
    {:noreply, select_fixture(socket, fixture_id)}
  end

  def handle_event("switch", %{"session" => id}, socket) when is_binary(id) do
    {:noreply, attach_session(socket, id)}
  end

  def handle_event(command, _params, socket)
      when command in ["reset", "back", "next", "last"] do
    if socket.assigns.session_id do
      {:noreply, apply_command(socket, String.to_existing_atom(command))}
    else
      {:noreply, socket}
    end
  end

  def handle_event("seek", %{"index" => index}, socket) do
    case Integer.parse(to_string(index)) do
      {i, _} when socket.assigns.session_id != nil ->
        {:noreply, apply_command(socket, {:seek, i})}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("page", %{"dir" => dir}, socket)
      when dir in ["prev", "next"] and socket.assigns.snapshot != nil do
    total = socket.assigns.snapshot.total
    pages = max(1, div(total + @page_size - 1, @page_size))
    delta = if dir == "prev", do: -1, else: 1
    page = (socket.assigns.page + delta) |> max(0) |> min(pages - 1)

    {:noreply, assign(socket, page: page, rows: rows(socket.assigns.snapshot, page))}
  end

  def handle_event(_unknown, _params, socket), do: {:noreply, socket}

  # -- session plumbing ------------------------------------------------------

  defp select_fixture(socket, fixture_id) do
    socket = assign(socket, selected_fixture: fixture_id)

    case Enum.find(socket.assigns.fixtures, &(&1.id == fixture_id)) do
      nil ->
        assign(socket,
          error: "Unknown fixture: #{fixture_id}",
          snapshot: nil,
          rows: [],
          page: 0,
          session_id: nil
        )

      %{id: id, path: path} ->
        case Observer.start_session(id, path) do
          {:ok, _pid} ->
            attach_session(socket, id)

          {:error, {:already_started, _pid}} ->
            attach_session(socket, id)

          {:error, reason} ->
            assign(socket,
              error: "Could not start replay session: #{inspect(reason)}",
              snapshot: nil,
              rows: [],
              page: 0,
              session_id: nil
            )
        end
    end
  end

  defp attach_session(socket, id) do
    case guarded(fn -> ScmRecord.Observer.Session.snapshot(id) end) do
      %Snapshot{} = snapshot ->
        socket
        |> assign(
          session_id: id,
          snapshot: snapshot,
          rows: rows(snapshot, 0),
          page: 0,
          error: nil,
          sessions: Observer.session_ids()
        )

      {:error, reason} ->
        assign(socket,
          error: "Replay session unavailable: #{inspect(reason)}",
          snapshot: nil,
          rows: [],
          page: 0,
          session_id: nil
        )
    end
  end

  defp apply_command(socket, command) do
    case guarded(fn -> ScmRecord.Observer.Session.command(socket.assigns.session_id, command) end) do
      {:ok, %Snapshot{} = snapshot} ->
        # Keep the visible page at the cursor's position in the timeline.
        page = page_for_cursor(snapshot.cursor)

        socket
        |> assign(snapshot: snapshot, rows: rows(snapshot, page), page: page, error: nil)
        |> assign(:sessions, Observer.session_ids())

      {:error, reason} ->
        assign(socket, error: "Playback command failed: #{inspect(reason)}")
    end
  end

  defp page_for_cursor(cursor), do: div(max(cursor - 1, 0), @page_size)

  defp guarded(fun) do
    fun.()
  catch
    :exit, reason -> {:error, {:session_exited, reason}}
  end

  # -- view models -----------------------------------------------------------

  defp rows(%Snapshot{events: events}, page) do
    events
    |> Enum.with_index()
    |> Enum.slice(page * @page_size, @page_size)
    |> Enum.map(fn {event, index} -> row(event, index) end)
  end

  defp row({:application, record, decoded}, index) do
    %{
      index: index,
      kind: "application",
      title: application_title(decoded.kind),
      status: to_string(decoded.quality),
      tone: quality_tone(decoded.quality),
      source_id: record.source_id,
      direction: to_string(record.direction),
      time_us: record.time_us,
      origin: to_string(record.origin),
      raw_hex: hex(record.payload),
      offsets: nil,
      provenance: decoded.provenance,
      correlation: to_string(decoded.correlation),
      values:
        decoded.values |> Enum.sort() |> Enum.map(fn {k, v} -> "#{k} = #{format_value(v)}" end),
      assumptions: decoded.assumptions,
      notes: Enum.map(decoded.notes, &detail_text/1),
      bcc: nil,
      recovery: nil,
      frame: nil
    }
  end

  defp row({:gap, record}, index) do
    %{
      index: index,
      kind: "gap",
      title: "recording gap marker",
      status: "gap",
      tone: "stale",
      source_id: record.source_id,
      direction: to_string(record.direction),
      time_us: record.time_us,
      origin: to_string(record.origin),
      raw_hex: "(no bytes carried)",
      offsets: nil,
      provenance: record.source,
      correlation: nil,
      values: [],
      assumptions: [],
      notes: [
        "disconnection/gap marker: invalidates outstanding pairings of this communication session; no fresh sample"
      ],
      bcc: nil,
      recovery: nil,
      frame: nil
    }
  end

  defp row({:link, record, event}, index) do
    %{
      index: index,
      kind: "link:#{event.kind}",
      title: link_title(event),
      status: link_status(event),
      tone: link_tone(event),
      source_id: record.source_id,
      direction: to_string(event.direction),
      time_us: record.time_us,
      origin: to_string(record.origin),
      raw_hex: hex(event.raw),
      offsets: "#{event.offset_start}..#{event.offset_end}",
      provenance: record.source,
      correlation: nil,
      values: [],
      assumptions: [],
      notes: link_notes(event),
      bcc: event.bcc,
      recovery: recovery_of(event),
      frame: frame_summary(event),
      span: event.source_span
    }
  end

  defp application_title({:read_object_positive, :current_programme_number}),
    do: "read-object positive reply · current programme number"

  defp application_title(:read_object_positive),
    do: "read-object positive reply (no object context)"

  defp application_title(:unit_status), do: "unit status reply"
  defp application_title(:negative_answer), do: "negative answer"

  defp application_title({:unknown_reply_code, code}),
    do: "unmodelled reply code 0x#{hex_byte(code)}"

  defp application_title(:empty), do: "empty fragment"
  defp application_title(other), do: inspect(other)

  defp quality_tone(:illustrative), do: "info"
  defp quality_tone(:decoded), do: "ok"
  defp quality_tone(:unknown_context), do: "unknown"
  defp quality_tone(:incomplete), do: "warn"
  defp quality_tone(:negative), do: "bad"
  defp quality_tone(:unsupported), do: "unknown"
  defp quality_tone(_), do: "unknown"

  defp link_title(%{kind: :frame, status: :complete}), do: "candidate data frame (complete)"

  defp link_title(%{kind: :frame, status: :length_mismatch}),
    do: "candidate data frame (length mismatch)"

  defp link_title(%{kind: :poll}), do: "polling message DLE ENQ + link address"
  defp link_title(%{kind: :control, control: control}), do: "control byte #{control}"
  defp link_title(%{kind: :malformed, status: status}), do: "malformed: #{status}"
  defp link_title(%{kind: :incomplete, status: status}), do: "incomplete: #{inspect(status)}"
  defp link_title(%{kind: :noise}), do: "unclassified bytes"
  defp link_title(event), do: inspect(event.kind)

  defp link_status(%{kind: :frame} = event), do: to_string(event.status)
  defp link_status(%{kind: :malformed} = event), do: to_string(event.status)
  defp link_status(%{kind: :incomplete}), do: "incomplete"
  defp link_status(%{kind: kind}), do: to_string(kind)

  defp link_tone(%{kind: :frame} = event) do
    cond do
      event.status != :complete -> "bad"
      Link.frame_eligible?(event) -> "ok"
      true -> "warn"
    end
  end

  defp link_tone(%{kind: :malformed}), do: "bad"
  defp link_tone(%{kind: :incomplete}), do: "warn"
  defp link_tone(%{kind: :noise}), do: "unknown"
  defp link_tone(_), do: "info"

  defp link_notes(event) do
    detail_notes = Enum.map(event.detail, &detail_text/1)

    trust_note =
      if event.kind == :frame do
        trust = if Link.frame_eligible?(event), do: "eligible", else: "not eligible"

        [
          "candidate eligibility: #{trust} — a printed-manual candidate, never machine-validated" <>
            if(event.recovery_tainted, do: " (recovery-tainted segment)", else: "")
        ]
      else
        []
      end

    detail_notes ++ trust_note
  end

  defp recovery_of(event) do
    case Enum.find(event.detail, &match?({:recovery, _}, &1)) do
      {:recovery, %{policy: policy} = recovery} ->
        %{
          policy: to_string(policy),
          damaged_bytes_retained: recovery.damaged_bytes_retained,
          resumed_scan_at_offset: recovery.resumed_scan_at_offset
        }

      nil ->
        nil
    end
  end

  defp frame_summary(%{kind: :frame, frame: %{header: header} = frame}) do
    %{
      link_address: frame.link_address,
      declared_length: frame.length_declared,
      observed_body_bytes: frame.body_count,
      header: header
    }
  end

  defp frame_summary(_event), do: nil

  defp detail_text(text) when is_binary(text), do: text
  defp detail_text(other), do: inspect(other)

  defp format_value(binary) when is_binary(binary) and byte_size(binary) > 16 do
    hex(binary_part(binary, 0, 16)) <> " … (#{byte_size(binary)} bytes, kept raw)"
  end

  defp format_value(binary) when is_binary(binary), do: hex(binary)
  defp format_value(value), do: inspect(value)

  defp hex(<<>>), do: "(empty)"

  defp hex(binary) when is_binary(binary),
    do: binary |> :binary.bin_to_list() |> Enum.map_join(" ", &hex_byte/1)

  defp hex_byte(byte),
    do: byte |> Integer.to_string(16) |> String.pad_leading(2, "0") |> String.upcase()

  defp observation_rows(map) do
    map
    |> Enum.sort_by(fn {key, _obs} -> to_string(key) end)
    |> Enum.map(fn {key, obs} ->
      %{
        key: to_string(key),
        value: if(is_nil(obs.value), do: "—", else: format_value(obs.value)),
        quality: to_string(obs.quality),
        tone: quality_tone(obs.quality),
        source: obs.source || "—",
        byte_order: obs.byte_order && to_string(obs.byte_order),
        time_us: obs.time_us,
        session: obs.session,
        notes: obs.notes
      }
    end)
  end

  # -- rendering -------------------------------------------------------------

  @impl true
  def render(assigns) do
    ~H"""
    <section class="card" id="fixture-picker">
      <h2>Replay fixture (synthetic streams only)</h2>
      <form phx-submit="select" id="fixture-form">
        <select name="fixture" id="fixture-select">
          <option
            :for={fixture <- @fixtures}
            value={fixture.id}
            selected={fixture.id == @selected_fixture}
          >
            <%= fixture.id %>
          </option>
        </select>
        <button type="submit" id="btn-load">Load replay</button>
      </form>
      <div :if={@sessions != []} class="sessions">
        <span>Supervised replay sessions:</span>
        <button
          :for={sid <- @sessions}
          id={"switch-" <> sid}
          class={if sid == @session_id, do: "session active", else: "session"}
          phx-click="switch"
          phx-value-session={sid}
        >
          <%= sid %>
        </button>
      </div>
      <p :if={@fixtures == []} class="muted">
        No valid replay streams found in the fixture directory.
      </p>
    </section>

    <section :if={@error} class="card error" id="error-card">
      <strong>Error:</strong> <%= @error %>
    </section>

    <section :if={@snapshot == nil and @error == nil} class="card" id="empty-state">
      <p class="muted">Select a synthetic fixture above to open a replay session.</p>
    </section>

    <%= if @snapshot do %>
      <section class="card" id="session-meta">
        <h2>Session <code><%= @snapshot.session_id %></code></h2>
        <p class="muted"><%= @snapshot.label %></p>
        <dl class="meta-grid">
          <dt>Fixture</dt>
          <dd><%= @snapshot.fixture_id %></dd>
          <dt>Time base</dt>
          <dd><%= @snapshot.time_base %></dd>
          <dt>Records / events</dt>
          <dd><%= length(@snapshot.records) %> / <%= @snapshot.total %></dd>
          <dt>Cursor</dt>
          <dd id="cursor-counter"><%= @snapshot.cursor %> / <%= @snapshot.total %></dd>
        </dl>
        <div class="controls">
          <button id="btn-reset" phx-click="reset">⏮ Reset</button>
          <button id="btn-back" phx-click="back">◀ Back</button>
          <button id="btn-next" phx-click="next">Next ▶</button>
          <button id="btn-last" phx-click="last">⏭ End</button>
        </div>
        <p class="muted">
          Playback is deterministic: the cursor moves only on these commands
          (no timers). Applied events are those before the cursor.
        </p>
      </section>

      <section class="card" id="bcc-card">
        <h2>BCC hypothesis comparison (stream-wide)</h2>
        <p class="muted">
          Both printed formulas are always evaluated: NUM 938880 §5.3.1 p. 40
          says sum modulo 250; the Télémécanique reference §6.2 p. 36 says
          somme modulo 256. A frame passing one formula has not selected the
          machine's rule.
        </p>
        <h3>All closed frame candidates (raw diagnostics)</h3>
        <p class="muted">
          These counters include length-invalid, undersized and
          recovery-tainted candidates. "Distinguishing" only means the two
          residues differ — even when neither hypothesis passes.
        </p>
        <table class="kv">
          <tr><th>Frames</th><td><%= @snapshot.link_summary.frames %></td></tr>
          <tr><th>Complete frames</th><td><%= @snapshot.link_summary.complete %></td></tr>
          <tr><th>Length mismatch</th><td><%= @snapshot.link_summary.length_mismatch %></td></tr>
          <tr>
            <th>Pass modulo 250</th>
            <td><%= @snapshot.link_summary.bcc_pass_mod_250 %></td>
          </tr>
          <tr>
            <th>Pass modulo 256</th>
            <td><%= @snapshot.link_summary.bcc_pass_mod_256 %></td>
          </tr>
          <tr><th>Pass both</th><td><%= @snapshot.link_summary.bcc_pass_both %></td></tr>
          <tr><th>Pass neither</th><td><%= @snapshot.link_summary.bcc_pass_neither %></td></tr>
          <tr>
            <th>Distinguishing frames</th>
            <td><%= @snapshot.link_summary.bcc_distinguishing %></td>
          </tr>
          <tr><th>Polls</th><td><%= @snapshot.link_summary.polls %></td></tr>
          <tr><th>Control bytes</th><td><%= @snapshot.link_summary.controls %></td></tr>
        </table>

        <h3>Qualifying candidates (structurally valid, untainted)</h3>
        <p class="muted">
          Qualifying candidates are closed, have an agreeing declared length,
          an interpretable six-byte header and no recovery taint. Only these
          are meaningful for comparing the printed BCC hypotheses. No
          hypothesis is ever selected here.
        </p>
        <table class="kv" id="qualifying-table">
          <tr>
            <th>Qualifying candidates</th>
            <td><%= @snapshot.link_summary.qualifying.candidates %></td>
          </tr>
          <tr>
            <th>Pass modulo 250 only</th>
            <td><%= @snapshot.link_summary.qualifying.bcc_mod_250_only %></td>
          </tr>
          <tr>
            <th>Pass modulo 256 only</th>
            <td><%= @snapshot.link_summary.qualifying.bcc_mod_256_only %></td>
          </tr>
          <tr>
            <th>Pass both (ambiguous)</th>
            <td><%= @snapshot.link_summary.qualifying.bcc_both %></td>
          </tr>
          <tr>
            <th>Pass neither</th>
            <td><%= @snapshot.link_summary.qualifying.bcc_neither %></td>
          </tr>
          <tr>
            <th>Eligible (exactly one hypothesis)</th>
            <td><%= @snapshot.link_summary.qualifying.eligible %></td>
          </tr>
        </table>

        <h3>Excluded candidates (primary reason, mutually exclusive)</h3>
        <table class="kv" id="excluded-table">
          <tr>
            <th>Length mismatch</th>
            <td><%= @snapshot.link_summary.excluded.length_mismatch %></td>
          </tr>
          <tr>
            <th>Undersized header</th>
            <td><%= @snapshot.link_summary.excluded.undersized_header %></td>
          </tr>
          <tr>
            <th>Recovery-tainted</th>
            <td><%= @snapshot.link_summary.excluded.recovery_tainted %></td>
          </tr>
          <tr>
            <th>BCC failed (neither)</th>
            <td><%= @snapshot.link_summary.excluded.bcc_failed %></td>
          </tr>
          <tr>
            <th>Ambiguous (both pass)</th>
            <td><%= @snapshot.link_summary.excluded.ambiguous_both_pass %></td>
          </tr>
        </table>
      </section>

      <section class="card" id="diagnostics-card">
        <h2>Parser errors and recovery diagnostics</h2>
        <p class="muted">
          Malformed and incomplete input stays visible with its raw bytes.
          Recovery policy is maximal visibility: rescan from the next input
          byte, retain the damaged bytes, never repair.
        </p>
        <table class="kv">
          <tr><th>Malformed events</th><td id="diag-malformed"><%= @snapshot.link_summary.malformed %></td></tr>
          <tr><th>Incomplete events</th><td id="diag-incomplete"><%= @snapshot.link_summary.incomplete %></td></tr>
          <tr><th>Unclassified (noise) events</th><td><%= @snapshot.link_summary.noise %></td></tr>
        </table>
        <ul id="recovery-list">
          <li :for={row <- Enum.filter(@rows, & &1.recovery)}>
            <code><%= row.source_id %></code> —
            policy <code><%= row.recovery.policy %></code>,
            retained <%= row.recovery.damaged_bytes_retained %> bytes,
            resumed scanning at offset <%= row.recovery.resumed_scan_at_offset %>
          </li>
        </ul>
        <p :if={Enum.all?(@rows, &is_nil(&1.recovery))} class="muted">
          No malformed/oversized events in this stream.
        </p>
      </section>

      <section class="card" id="observations-card">
        <h2>Current observations (at cursor <%= @snapshot.cursor %>)</h2>
        <p :if={map_size(@snapshot.state.observations) == 0} class="muted">
          No observations applied yet at this cursor position.
        </p>
        <table :if={map_size(@snapshot.state.observations) > 0} class="obs">
          <thead>
            <tr>
              <th>Key</th><th>Value</th><th>Quality</th><th>Source</th>
              <th>Byte order</th><th>Time (µs)</th><th>Notes</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={obs <- observation_rows(@snapshot.state.observations)}>
              <td><code><%= obs.key %></code></td>
              <td><%= obs.value %></td>
              <td><span class={"badge badge-#{obs.tone}"}><%= obs.quality %></span></td>
              <td><%= obs.source %></td>
              <td><%= obs.byte_order || "—" %></td>
              <td><%= obs.time_us || "—" %></td>
              <td>
                <div :for={note <- obs.notes} class="note"><%= note %></div>
              </td>
            </tr>
          </tbody>
        </table>

        <h3>Preserved last-known values (review only — never shown as current)</h3>
        <p :if={map_size(@snapshot.state.last_known) == 0} class="muted">
          Nothing has been displayed yet in this session.
        </p>
        <table :if={map_size(@snapshot.state.last_known) > 0} class="obs" id="last-known-table">
          <thead>
            <tr>
              <th>Key</th><th>Last-known value</th><th>Quality</th>
              <th>Source</th><th>Time (µs)</th><th>Session</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={obs <- observation_rows(@snapshot.state.last_known)}>
              <td><code><%= obs.key %></code></td>
              <td><%= obs.value %></td>
              <td><span class={"badge badge-#{obs.tone}"}><%= obs.quality %></span></td>
              <td><%= obs.source %></td>
              <td><%= obs.time_us || "—" %></td>
              <td><%= obs.session || "—" %></td>
            </tr>
          </tbody>
        </table>
      </section>

      <section class="card" id="timeline-card">
        <h2>Replay timeline (emission order; capture position in each span)</h2>
        <p class="muted">
          Rows follow the parser's emission order (the file fold). The
          capture span under each source record lists every record that fed
          the event's bytes, its segment and the known time range — a frame
          completed by a later record is attributed to all contributors.
        </p>
        <div class="controls" id="pagination">
          <button
            id="btn-page-prev"
            phx-click="page"
            phx-value-dir="prev"
            disabled={@page == 0}
          >
            ◀ Page
          </button>
          <span id="page-counter">
            Page <%= @page + 1 %> / <%= max(1, div(@snapshot.total + @page_size - 1, @page_size)) %>
            (rows of <%= @page_size %> per page)
          </span>
          <button
            id="btn-page-next"
            phx-click="page"
            phx-value-dir="next"
            disabled={(@page + 1) * @page_size >= @snapshot.total}
          >
            Page ▶
          </button>
        </div>
        <table class="timeline">
          <thead>
            <tr>
              <th>#</th><th>Kind / status</th><th>Source record</th>
              <th>Raw hex</th><th>Offsets</th><th>Details</th>
            </tr>
          </thead>
          <tbody>
            <tr
              :for={row <- @rows}
              id={"event-#{row.index}"}
              class={if row.index < @snapshot.cursor, do: "applied", else: "pending"}
            >
              <td>
                <button
                  id={"seek-#{row.index}"}
                  class="linklike"
                  phx-click="seek"
                  phx-value-index={row.index + 1}
                  title="Apply events up to and including this one"
                >
                  <%= row.index %>
                </button>
              </td>
              <td>
                <div><%= row.title %></div>
                <span class={"badge badge-#{row.tone}"}><%= row.status %></span>
                <div class="muted small">
                  <%= row.origin %> · <%= row.direction %> ·
                  record time <%= row.time_us || "—" %> µs
                </div>
              </td>
              <td>
                <code><%= row.source_id %></code>
                <div :if={row.provenance} class="muted small"><%= row.provenance %></div>
                <div :if={Map.get(row, :span)} class="muted small">
                  span: <%= Enum.join(row.span.record_ids, ", ") %> ·
                  segment <%= row.span.segment %> ·
                  time <%= row.span.time_us_start || "?" %>–<%= row.span.time_us_end || "?" %> µs
                </div>
              </td>
              <td class="hex"><%= row.raw_hex %></td>
              <td><%= row.offsets || "—" %></td>
              <td>
                <details>
                  <summary>inspect</summary>
                  <dl class="detail-list">
                    <dt>Correlation</dt>
                    <dd><%= row.correlation || "—" %></dd>
                    <dt :if={row.values != []}>Decoded values</dt>
                    <dd :for={value <- row.values}><code><%= value %></code></dd>
                    <dt :if={row.assumptions != []}>Assumptions</dt>
                    <dd :for={assumption <- row.assumptions}><%= assumption %></dd>
                    <dt :if={row.bcc}>BCC verdict</dt>
                    <dd :if={row.bcc}>
                      declared <code>0x<%= hex_byte(row.bcc.declared) %></code>,
                      sum <%= row.bcc.sum %>,
                      mod 250 → <%= row.bcc.mod_250 %>
                      (<%= if row.bcc.pass_mod_250, do: "pass", else: "fail" %>),
                      mod 256 → <%= row.bcc.mod_256 %>
                      (<%= if row.bcc.pass_mod_256, do: "pass", else: "fail" %>),
                      distinguishes: <%= row.bcc.distinguishes %>
                    </dd>
                    <dt :if={row.frame}>Frame header</dt>
                    <dd :if={row.frame}>
                      link address <code>0x<%= hex_byte(row.frame.link_address) %></code>,
                      declared length <%= row.frame.declared_length %>,
                      observed body <%= row.frame.observed_body_bytes %> bytes
                      <span :if={row.frame.header && row.frame.header.address_type}>
                        · type <code>0x<%= hex_byte(row.frame.header.address_type) %></code>
                        · distant <code><%= hex(<<row.frame.header.distant_address.network,
                            row.frame.header.distant_address.station,
                            row.frame.header.distant_address.port,
                            row.frame.header.distant_address.module,
                            row.frame.header.distant_address.channel>>) %></code>
                        · TPDU <code><%= row.frame.header.tpdu && hex(row.frame.header.tpdu) %></code>
                      </span>
                    </dd>
                    <dt :if={row.recovery}>Recovery</dt>
                    <dd :if={row.recovery}>
                      policy <code><%= row.recovery.policy %></code>,
                      retained <%= row.recovery.damaged_bytes_retained %> bytes,
                      resumed at offset <%= row.recovery.resumed_scan_at_offset %>
                    </dd>
                    <dt>Notes</dt>
                    <dd :for={note <- row.notes} class="note"><%= note %></dd>
                  </dl>
                </details>
              </td>
            </tr>
          </tbody>
        </table>
      </section>
    <% end %>
    """
  end
end
