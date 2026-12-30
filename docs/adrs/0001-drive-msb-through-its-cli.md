# Drive msb through its CLI

Taiichi runs microsandbox by calling its `msb` command, as [sbx](https://github.com/ngscheurich/sbx/blob/main/docs/adrs/0006-drive-msb-through-its-cli.md) does. microsandbox has no Elixir SDK and no HTTP API for local sandboxes, while a command fits how Taiichi already supervises `claude`. The CLI also keeps secrets as references to host environment variables and rejects inline values. The cost is that Taiichi depends on output and exit behavior that can change between `msb` releases.

## Considered Options

- **Binding the Rust SDK as a NIF.** This works: [Condukt](https://github.com/tuist/condukt), an Elixir project, does it. It would add a native library to build or ship, and a crash in it could take down the BEAM and every **Run** with it.
