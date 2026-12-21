# Taiichi

To start your Phoenix server:

* Run `mix setup` to install and setup dependencies
* Start Phoenix endpoint with `mix phx.server` or inside IEx with `iex -S mix phx.server`

The `erlexec` dependency is compiled from source, so building needs `make` and a C++ compiler, such as `g++`. If the app stops at boot with `port_exited_with_status`, rebuild it with `mix deps.compile erlexec --force`.

Agents run as `claude` processes. Install [Claude Code](https://claude.com/claude-code) and log in as the user running Taiichi.

Now you can visit [`localhost:4000`](http://localhost:4000) from your browser.

Ready to run in production? Please [check our deployment guides](https://phoenix.hexdocs.pm/deployment.html).

## Learn more

* Official website: https://www.phoenixframework.org/
* Guides: https://phoenix.hexdocs.pm/overview.html
* Docs: https://phoenix.hexdocs.pm
* Forum: https://elixirforum.com/c/phoenix-forum
* Source: https://github.com/phoenixframework/phoenix
