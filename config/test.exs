import Config

# Only in tests, remove the complexity from the password hashing algorithm
config :bcrypt_elixir, :log_rounds, 1

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :taiichi, Taiichi.Repo,
  database: Path.expand("../taiichi_test.db", __DIR__),
  pool_size: 5,
  pool: Ecto.Adapters.SQL.Sandbox

# Tests call Taiichi.Runs.rebuild_runs/0 directly.
config :taiichi, rebuild_runs: false

# Tests that start Runs in a git checkout point this at their own :tmp_dir.
config :taiichi, worktree_root: Path.join(System.tmp_dir!(), "taiichi-test-worktrees")

# Agents do nothing unless a test drives them.
config :taiichi, inference_provider: Taiichi.FakeInference

# A sandbox is a directory. Tests tagged `:sandbox` use the real provider.
config :taiichi, sandbox_provider: Taiichi.FakeSandbox

# Nothing is ever posted to Slack: tests that set a webhook URL answer the request.
config :taiichi, slack_req_options: [plug: {Req.Test, Taiichi.Notifications.Slack}]

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :taiichi, TaiichiWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "lwn93HoV9yh/bLDAqOh9SrrjtcvqBdhnWgy4Ow9xkGp65xL/fLCwrXrH4iCdkP8s",
  server: false

# In test we don't send emails
config :taiichi, Taiichi.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true
