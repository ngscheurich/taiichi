defmodule TaiichiWeb.PageController do
  use TaiichiWeb, :controller

  def home(conn, _params) do
    render(conn, :home)
  end
end
