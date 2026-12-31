# Taiichi

To start your Phoenix server:

* Run `mix setup` to install and setup dependencies
* Start Phoenix endpoint with `mix phx.server` or inside IEx with `iex -S mix phx.server`

The `erlexec` dependency is compiled from source, so building needs `make` and a C++ compiler, such as `g++`. If the app stops at boot with `port_exited_with_status`, rebuild it with `mix deps.compile erlexec --force`.

Agents run as `claude` processes. Install [Claude Code](https://claude.com/claude-code) and log in as the user running Taiichi. Taiichi looks for `claude` on its own PATH, which it gets when it starts, so restart it after you install `claude` or change the PATH. A service manager such as systemd does not read your shell's profile: set `TAIICHI_CLAUDE_EXECUTABLE` to the full path of `claude` instead. When the variable is unset or blank, Taiichi looks for `claude` on the PATH.

A Factory with a `sandbox` section runs its Agents in [microsandbox](https://microsandbox.dev) virtual machines instead. Install `msb`, which needs KVM on Linux, and check it with `msb self doctor`. These Agents need a Claude login of their own: run `claude setup-token` and set `CLAUDE_CODE_OAUTH_TOKEN` to the token before you start Taiichi. The token is a secret. The sandbox's image must provide Git and use the same C library as this machine, so an Alpine image does not work on most Linux systems.

To be notified in Slack, set `TAIICHI_SLACK_WEBHOOK_URL` to the URL of an [incoming webhook](https://docs.slack.dev/messaging/sending-messages-using-incoming-webhooks/) before you start Taiichi. It posts a message when a Run arrives at a Station performed by a person, an Inspection is waiting, an Andon stops a Run, or a Run completes. When the variable is unset or blank, notifications are off. The URL is a secret: anyone who has it can post to the channel.

Now you can visit [`localhost:4000`](http://localhost:4000) from your browser.

Ready to run in production? Please [check our deployment guides](https://phoenix.hexdocs.pm/deployment.html).

## Learn more

* Official website: https://www.phoenixframework.org/
* Guides: https://phoenix.hexdocs.pm/overview.html
* Docs: https://phoenix.hexdocs.pm
* Forum: https://elixirforum.com/c/phoenix-forum
* Source: https://github.com/phoenixframework/phoenix
