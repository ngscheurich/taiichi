defmodule TaiichiWeb.PageController do
  use TaiichiWeb, :controller

  def home(conn, _params) do
    redirect(conn, to: ~p"/projects")
  end
end
