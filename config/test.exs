import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :sure, Sure.Repo,
  username: "postgres",
  hostname: "localhost",
  port: 5433,
  database: "sure_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2

config :sure, Oban, testing: :manual

config :sure, :rails_encryption, password: "test", salt: "test"

config :sure, :plaid,
  url: "https://plaid.test",
  request: [plug: {Req.Test, Sure.Plaid}, retry: false]

config :sure, :market_prices, request: [plug: {Req.Test, Sure.MarketPrices}, retry: false]

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :sure, SureWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "9niUvxSf7ARg+jnCmDsZZll+HK6Uy6pUTV2TZAEM/tiQX3UxIVt+Opf5u073zmo9",
  server: false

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
