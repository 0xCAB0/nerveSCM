import Config

# Test: the endpoint runs in-process only; no listener, no network access.
config :scm_record, ScmRecordWeb.Endpoint, server: false

config :logger, level: :warning

# Runtime plug init keeps the Plug.Static fixture directory configurable.
config :phoenix, :plug_init_mode, :runtime
