defmodule TaiichiWeb.PageControllerTest do
  use TaiichiWeb.ConnCase

  test "GET / redirects to log in when signed out", %{conn: conn} do
    conn = get(conn, ~p"/")
    assert redirected_to(conn) == ~p"/users/log-in"
  end

  describe "signed in" do
    setup :register_and_log_in_user

    test "GET / renders the home page", %{conn: conn} do
      conn = get(conn, ~p"/")
      assert html_response(conn, 200)
    end
  end
end
