defmodule ScmRecordWeb.Endpoint do
  @moduledoc """
  Local, offline, replay-only HTTP endpoint for the observation viewer.

  This is explicitly **not** a production deployment and not a machine
  interface: it binds loopback only in development (see config/config.exs),
  serves the local LiveView observer, and has no database, no telemetry
  backend, no serial/UART/network path to any CNC, and no control actions.
  """

  use Phoenix.Endpoint, otp_app: :scm_record

  # Session options shared with the router's Plug.Session (dev/test-only
  # placeholder salt; see config/config.exs).
  @session_options [
    store: :cookie,
    key: "_scm_record_replay_key",
    signing_salt: "scmreplaycookiesalt00",
    same_site: "Lax"
  ]

  socket("/live", Phoenix.LiveView.Socket, websocket: [connect_info: [session: @session_options]])

  # Hand-written stylesheet; no build pipeline.
  plug(Plug.Static, at: "/assets", from: "priv/static", gzip: false, only: ["app.css"])

  # LiveView's shipped JavaScript is served directly from the Hex packages
  # during local development — deliberately no esbuild/node asset pipeline
  # (see docs/decisions.md, D13). In a packaged deployment these two files
  # would be copied into priv/static instead.
  plug(Plug.Static,
    at: "/assets/vendor/phoenix",
    from: "deps/phoenix/priv/static",
    gzip: false,
    only: ["phoenix.js"]
  )

  plug(Plug.Static,
    at: "/assets/vendor/live_view",
    from: "deps/phoenix_live_view/priv/static",
    gzip: false,
    only: ["phoenix_live_view.js"]
  )

  plug(Plug.RequestId)
  plug(ScmRecordWeb.Router)
end
