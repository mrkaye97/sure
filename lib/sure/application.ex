defmodule Sure.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      SureWeb.Telemetry,
      Sure.Repo,
      {DNSCluster, query: Application.get_env(:sure, :dns_cluster_query) || :ignore},
      {Phoenix.PubSub, name: Sure.PubSub},
      {Oban, Application.fetch_env!(:sure, Oban)},
      # Start to serve requests, typically the last entry
      SureWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Sure.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    SureWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
