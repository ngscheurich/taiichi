defmodule TaiichiWeb.PageControllerTest do
  use TaiichiWeb.ConnCase

  test "GET / redirects to log in when signed out", %{conn: conn} do
    conn = get(conn, ~p"/")
    assert redirected_to(conn) == ~p"/users/log-in"
  end

  describe "signed in" do
    setup :register_and_log_in_user

    test "GET / redirects to the Projects screen", %{conn: conn} do
      conn = get(conn, ~p"/")
      assert redirected_to(conn) == ~p"/projects"
    end
  end
end
