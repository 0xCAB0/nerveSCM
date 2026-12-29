# Application configuration for the offline replay observer.
#
# This is a LOCAL, REPLAY-ONLY development interface (README roadmap phase
# 2). It binds to 127.0.0.1 only, has no database, no mailer, no live CNC
# connection, and is explicitly not a production deployment. The
# secret_key_base values below are dev/test placeholders, not credentials:
# they exist so the endpoint can start locally without any secret store.
import Config

config :scm_record, ScmRecordWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  # Local replay-only viewer: loopback interface, non-standard port.
  http: [ip: {127, 0, 0, 1}, port: 4100],
  server: false,
  pubsub_server: ScmRecordWeb.PubSub,
  live_view: [signing_salt: "scmreplaylv00000000000000000000"],
  secret_key_base: "scm-record-local-replay-only-dev-secret-not-a-credential-0000000000000000",
  debug_errors: true,
  check_origin: ["//localhost:4100", "//127.0.0.1:4100"]

config :phoenix, :json_library, Jason

# Sprint 3A sources and bounds (defaults shown; override per environment):
#   fixture_dir        — synthetic-only replay selector directory
#   capture_dir        — private recorded-analysis source (git-ignored;
#                        real captures never live in test/fixtures). Default:
#                        <repository root>/.private/captures, located from the
#                        application's own position (not the working directory);
#                        set an absolute path to override
#   max_session_events — explicit bound on one replay session's timeline
# config :scm_record,
#   fixture_dir: "test/fixtures",
#   capture_dir: "/absolute/path/to/private/captures",
#   max_session_events: 50_000

config :logger, level: :info

import_config "#{config_env()}.exs"
