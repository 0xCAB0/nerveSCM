import Config

# Development: start the local viewer when the app boots under
# `mix phx.server` / `iex -S mix phx.server`. Loopback only, see
# config/config.exs. This is replay of synthetic fixtures, never a machine.
config :scm_record, ScmRecordWeb.Endpoint, server: true

config :logger, level: :debug
