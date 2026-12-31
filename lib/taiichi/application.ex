defmodule Taiichi.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    Taiichi.Inference.clean_up()

    children =
      [
        TaiichiWeb.Telemetry,
        Taiichi.Repo,
        {Ecto.Migrator,
         repos: Application.fetch_env!(:taiichi, :ecto_repos), skip: skip_migrations?()},
        {DNSCluster, query: Application.get_env(:taiichi, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: Taiichi.PubSub},
        {Registry, keys: :unique, name: Taiichi.Runs.Registry},
        {Registry, keys: :unique, name: Taiichi.Inference.SandboxRegistry},
        {Task.Supervisor, name: Taiichi.Notifications.TaskSupervisor},
        {Task.Supervisor, name: Taiichi.Runs.StartSupervisor},
        # Start a worker by calling: Taiichi.Worker.start_link(arg)
        # {Taiichi.Worker, arg},
        TaiichiWeb.Endpoint,
        # Last: rebuilt Runs may start Agents, which need the MCP endpoint
        Taiichi.Runs.Supervision
      ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Taiichi.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    TaiichiWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  defp skip_migrations?() do
    # By default, sqlite migrations are run when using a release
    System.get_env("RELEASE_NAME") == nil
  end
end
