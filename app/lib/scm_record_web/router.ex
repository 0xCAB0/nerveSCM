defmodule ScmRecordWeb.Router do
  @moduledoc """
  Routes for the local replay-only viewer. Two paths, one LiveView, no
  control endpoints, no APIs that could act on a machine.
  """

  use Phoenix.Router

  import Phoenix.LiveView.Router

  @session_options [
    store: :cookie,
    key: "_scm_record_replay_key",
    signing_salt: "scmreplaycookiesalt00",
    same_site: "Lax"
  ]

  pipeline :browser do
    plug(:accepts, ["html"])
    plug(Plug.Session, @session_options)
    plug(:fetch_session)
    plug(:protect_from_forgery)
    plug(:put_root_layout, html: {ScmRecordWeb.Layouts, :root})
  end

  scope "/", ScmRecordWeb do
    pipe_through(:browser)

    live("/", ObserverLive, :observer)
    live("/observer", ObserverLive, :observer)
  end
end
