defmodule TaiichiWeb.Router do
  use TaiichiWeb, :router

  import TaiichiWeb.OperationAuth
  import TaiichiWeb.UserAuth

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {TaiichiWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_scope_for_user
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  # Agents call this without a session, so it stays out of :browser (session,
  # CSRF). It has no :accepts, which would refuse an Accept of only
  # text/event-stream before the 405 below.
  pipeline :mcp do
    plug :require_operation_token
  end

  scope "/mcp", TaiichiWeb do
    pipe_through :mcp

    post "/", MCPController, :create
    match :*, "/", MCPController, :method_not_allowed
  end

  # Enable LiveDashboard and Swoosh mailbox preview in development
  if Application.compile_env(:taiichi, :dev_routes) do
    # If you want to use the LiveDashboard in production, you should put
    # it behind authentication and allow only admins to access it.
    # If your application does not have an admins-only section yet,
    # you can use Plug.BasicAuth to set up some basic authentication
    # as long as you are also using SSL (which you should anyway).
    import Phoenix.LiveDashboard.Router

    scope "/dev" do
      pipe_through :browser

      live_dashboard "/dashboard", metrics: TaiichiWeb.Telemetry
      forward "/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  ## Authentication routes

  # Every app screen requires sign-in. Add LiveView routes to this
  # live_session so they receive `@current_scope`.
  scope "/", TaiichiWeb do
    pipe_through [:browser, :require_authenticated_user]

    get "/", PageController, :home

    live_session :require_authenticated_user,
      on_mount: [{TaiichiWeb.UserAuth, :require_authenticated}] do
      live "/users/settings", UserLive.Settings, :edit
      live "/users/settings/confirm-email/:token", UserLive.Settings, :confirm_email

      live "/projects", ProjectLive.Index, :index
      live "/projects/new", ProjectLive.Form, :new
      live "/projects/:id/edit", ProjectLive.Form, :edit
      live "/projects/:id", ProjectLive.Show, :show
      live "/projects/:id/tasks/*path", TaskLive.Show, :show

      live "/runs/:id", RunLive.Show, :show

      live "/factories", FactoryLive.Index, :index
      live "/factories/new", FactoryLive.Form, :new
      live "/factories/:id/edit", FactoryLive.Form, :edit
    end

    post "/users/update-password", UserSessionController, :update_password
  end

  scope "/", TaiichiWeb do
    pipe_through [:browser]

    live_session :current_user,
      on_mount: [{TaiichiWeb.UserAuth, :mount_current_scope}] do
      live "/users/register", UserLive.Registration, :new
      live "/users/log-in", UserLive.Login, :new
      live "/users/log-in/:token", UserLive.Confirmation, :new
    end

    post "/users/log-in", UserSessionController, :create
    delete "/users/log-out", UserSessionController, :delete
  end
end
