defmodule ScmRecord.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      # Replay session registry + supervisor (replay only, no transports).
      {Registry, keys: :unique, name: ScmRecord.Observer.Registry},
      ScmRecord.Observer,
      # Local, offline, replay-only Phoenix viewer (loopback in dev; the
      # listener is disabled entirely under test).
      {Phoenix.PubSub, name: ScmRecordWeb.PubSub},
      ScmRecordWeb.Endpoint
    ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: ScmRecord.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
