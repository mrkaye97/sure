import Config

if System.get_env("PHX_SERVER") do
  config :sure, SureWeb.Endpoint, server: true
end

config :sure, SureWeb.Endpoint, http: [port: String.to_integer(System.get_env("PORT", "4000"))]

# The keys that Rails encrypted emails and bank tokens with.
if password = System.get_env("ACTIVE_RECORD_ENCRYPTION_DETERMINISTIC_KEY") do
  config :sure, :rails_encryption,
    password: password,
    salt: System.fetch_env!("ACTIVE_RECORD_ENCRYPTION_KEY_DERIVATION_SALT")
end

# Turn this on in only one place, and only after the Rails app has stopped syncing.
if System.get_env("SYNC_ENABLED") == "true" do
  config :sure,
    sync_enabled: true,
    plaid: [
      url: "https://production.plaid.com",
      client_id: System.fetch_env!("PLAID_CLIENT_ID"),
      secret: System.fetch_env!("PLAID_SECRET")
    ]

  config :sure, Oban,
    plugins: [
      {Oban.Plugins.Pruner, max_age: 7 * 24 * 60 * 60},
      {Oban.Plugins.Lifeline, rescue_after: :timer.minutes(20)},
      {Oban.Plugins.Cron, crontab: [{"0 */6 * * *", Sure.Sync, args: %{ask_banks: true}}]}
    ]
end

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :sure, SureWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/sure_web/router\.ex$"E,
        ~r"lib/sure_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end

if config_env() == :prod do
  config :sure, Sure.Repo,
    hostname: System.fetch_env!("DB_HOST"),
    port: String.to_integer(System.get_env("DB_PORT", "5432")),
    username: System.fetch_env!("POSTGRES_USER"),
    password: System.fetch_env!("POSTGRES_PASSWORD"),
    database: System.fetch_env!("POSTGRES_DB"),
    pool_size: 10

  config :sure, SureWeb.Endpoint,
    url: [host: System.fetch_env!("APP_DOMAIN"), port: 443, scheme: "https"],
    http: [ip: {0, 0, 0, 0, 0, 0, 0, 0}],
    secret_key_base: System.fetch_env!("SECRET_KEY_BASE")
end
