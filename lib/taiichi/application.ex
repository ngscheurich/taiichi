defmodule Taiichi.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children =
      [
        TaiichiWeb.Telemetry,
        Taiichi.Repo,
        {Ecto.Migrator,
         repos: Application.fetch_env!(:taiichi, :ecto_repos), skip: skip_migrations?()},
        {DNSCluster, query: Application.get_env(:taiichi, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: Taiichi.PubSub},
        {Registry, keys: :unique, name: Taiichi.Runs.Registry},
        {DynamicSupervisor, name: Taiichi.Runs.Supervisor, strategy: :one_for_one},
        rebuild_runs(),
        # Start a worker by calling: Taiichi.Worker.start_link(arg)
        # {Taiichi.Worker, arg},
        # Start to serve requests, typically the last entry
        TaiichiWeb.Endpoint
      ]
      |> Enum.reject(&is_nil/1)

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

  # Restarts the process of each active Run. Off in test, where the SQL sandbox
  # is not yet checked out at boot.
  defp rebuild_runs do
    if Application.get_env(:taiichi, :rebuild_runs_on_boot, true) do
      Supervisor.child_spec({Task, &Taiichi.Runs.rebuild_runs/0}, id: :rebuild_runs)
    end
  end

  defp skip_migrations?() do
    # By default, sqlite migrations are run when using a release
    System.get_env("RELEASE_NAME") == nil
  end
end
