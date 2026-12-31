# Writing Elixir in Taiichi

> A guide to writing idiomatic Elixir for Taiichi, drawn from the Elixir team's own guides ([naming conventions](https://hexdocs.pm/elixir/naming-conventions.html), the anti-pattern pages for [code](https://hexdocs.pm/elixir/code-anti-patterns.html), [design](https://hexdocs.pm/elixir/design-anti-patterns.html), [processes](https://hexdocs.pm/elixir/process-anti-patterns.html), and [macros](https://hexdocs.pm/elixir/macro-anti-patterns.html), [writing documentation](https://hexdocs.pm/elixir/writing-documentation.html), and [gradual set-theoretic types](https://hexdocs.pm/elixir/gradual-set-theoretic-types.html)), the docs of the libraries Taiichi is built on, the [community style guide](https://github.com/christopheradams/elixir_style_guide), and long-form writing by [Saša Jurić](https://www.theerlangelist.com/article/spawn_or_not), [José Valim](https://dashbit.co/blog/mocks-and-explicit-contracts), and [Chris Keathley](https://keathley.io/blog/good-and-bad-elixir.html). For prose in comments and docs, see [`prose.md`](prose.md); for what the pages show people, see [`accessibility.md`](accessibility.md).

Taiichi is one Phoenix application on one machine. It serves its pages with LiveView, keeps its data in one SQLite database through Ecto, and runs one `:gen_statem` process per active Run, `Taiichi.Runs.Server`. An Agent runs as a `claude -p` operating system process, started through erlexec, and it reaches back into Taiichi through an MCP endpoint. Notifications go to Slack through Req. Tasks, Reviews, Notifications, Inference, and Sandboxes sit behind behaviours, so other providers can be added later. Most of the Elixir-specific design pressure falls in three places: keeping a Run's writes in its one process while pages read freely, running and stopping operating system processes so nothing outlives what started it, and testing all of it against a database that allows one writer at a time.

The guide is written for whoever writes Taiichi next, person or coding agent. It assumes you know Elixir, OTP, Ecto, and Phoenix, so it spends its words on conventions and reasons, not on teaching them. Read sections 1 to 5 before your first module. Then go to whichever layer your task touches, and read section 19 for the conventions Taiichi has adopted and section 20 for the questions it hasn't settled. Where this guide and the Elixir team's guides disagree, the Elixir team wins, and this guide should be fixed.

[`phoenix.md`](phoenix.md) holds the rules Phoenix's generator wrote for Phoenix, LiveView, HEEx, Ecto, and LiveView tests. This guide doesn't repeat them. Where the two disagree, this guide says so at the rule.

Versions this guide was checked against: Elixir 1.20.4 on Erlang/OTP 29, Phoenix 1.8.19, Phoenix LiveView 1.2.18, Ecto and Ecto SQL 3.15.0, `ecto_sqlite3` 0.27.0, Req 0.7.5, erlexec 2.7.0, `yaml_elixir` 2.13.1, and MDEx 0.15.3.

---

## 1. Project layout

The Mix app is the repository's root. `docs/`, `GLOSSARY.md`, and `flake.nix`, which pins Erlang/OTP 29 and Elixir 1.20, sit beside it.

```
lib/
  taiichi/
    application.ex          # the supervision tree, in startup order
    factories.ex            # Taiichi.Factories: a context, the public API
    factories/
      factory.ex  factory_version.ex   # Ecto schemas
      definition.ex         # the parsed YAML definition, as pure functions
    projects.ex  projects/
    tasks.ex  tasks/        # the Task provider behaviour and Tasks.Local
    reviews.ex  reviews/    # the Review provider behaviour and Reviews.Local
    notifications.ex  notifications/   # the Notification provider and Slack
    inference.ex  inference/           # the Inference provider and ClaudeCode
    sandboxes.ex  sandboxes/           # the Sandbox provider and Microsandbox
    runs.ex                 # Taiichi.Runs: the public API for Runs
    runs/
      run.ex  operation.ex  andon.ex  inspection.ex  ...   # Ecto schemas
      server.ex             # the process for one active Run
      persistence.ex        # what that process reads and writes
      supervision.ex        # the Runs supervisor and the rebuild at boot
      worktree.ex           # a Run's Git worktree
      clone.ex              # a sandboxed Run's clone, and what crosses from it
    command.ex              # programs with a limit on time and output
    git.ex                  # the `git` command line
    repo.ex                 # Taiichi.Repo, the Ecto repo
  taiichi_web/
    live/                   # one folder of LiveViews per resource
    controllers/            # including the MCP endpoint
    components/
priv/repo/migrations/
test/
  support/                  # DataCase, ConnCase, fixtures, FakeInference
  taiichi/  taiichi_web/    # mirror lib/
```

One module per file, and the file path follows the module name in `snake_case`: `Taiichi.Runs.Server` lives in `lib/taiichi/runs/server.ex` ([community style guide](https://github.com/christopheradams/elixir_style_guide#modules)). Every module starts with `Taiichi.` or `TaiichiWeb.`, so nothing we define can clash with a dependency's module, since the VM loads only one module of a given name ([namespace trespassing](https://hexdocs.pm/elixir/code-anti-patterns.html#namespace-trespassing)). Test-only modules, such as `Taiichi.FakeInference`, live in `test/support/`, which `mix.exs` compiles only in `:test`.

Common commands:

| What | Command |
|---|---|
| Fetch dependencies, set up the database, and build assets | `mix setup` |
| Run the server | `mix phx.server` |
| Interactive shell with the server running | `iex -S mix phx.server` |
| Test | `mix test` |
| Test with real sandboxes, which needs `msb` and KVM | `mix test --only sandbox` |
| Rerun only the failures | `mix test --failed` |
| Test one file | `mix test test/taiichi/git_test.exs` |
| Read a task's docs and options before using it | `mix help <task>` |
| Everything before a commit | `mix precommit` |
| Format | `mix format` |
| Rewrite deprecated constructs | `mix format --migrate` |
| Find compile-time dependencies | `mix xref graph --label compile-connected` |

`mix deps.clean --all` is almost never needed; reach for it only with a reason. All test runs share one database file, `taiichi_test.db`, so never run two at once: they fail with "Database busy".

## 2. Formatting and the compiler as gates

`mix format` is not negotiable. It has few options on purpose, so every Elixir project looks alike and nobody argues about layout.

`.formatter.exs`:

```elixir
[
  import_deps: [:ecto, :ecto_sql, :phoenix],
  subdirectories: ["priv/*/migrations"],
  plugins: [Phoenix.LiveView.HTMLFormatter],
  inputs: ["*.{heex,ex,exs}", "{config,lib,test}/**/*.{heex,ex,exs}", "priv/*/seeds.exs"]
]
```

- **`import_deps`** pulls in each library's `locals_without_parens`, so `field :status, Ecto.Enum` and `plug :fetch_session` stay without parentheses ([`mix format`](https://hexdocs.pm/mix/Mix.Tasks.Format.html)).
- **`Phoenix.LiveView.HTMLFormatter`** formats HEEx, in `~H` sigils and `.heex` files alike.
- **Leave `line_length` at its default of 98.** The formatter wraps code; it doesn't wrap comment prose, which has its own 80-column rule ([`prose.md`](prose.md)).
- **`mix format --migrate`** rewrites constructs the language is retiring, such as `unless`. It changes the code, not just its layout, so run it in a commit of its own and review the diff, as `mix help format` advises.

**Warnings are errors.** `mix precommit` runs `compile --warnings-as-errors`, then `deps.unlock --unused`, `format`, and `test`. This matters more than it used to: since 1.20 the compiler infers types across every construct and warns about code that is certain to fail and about dead code ([gradual set-theoretic types](https://hexdocs.pm/elixir/gradual-set-theoretic-types.html)). Those findings arrive as warnings, so treating warnings as errors is what turns the type checker into a gate. Taiichi has no CI yet, so `mix precommit` is the only gate there is (section 20).

## 3. Naming

From the Elixir team's [naming conventions](https://hexdocs.pm/elixir/naming-conventions.html), which the compiler and standard library follow:

- **`snake_case`** for variables, functions, module attributes, and file names. **`CamelCase`** for modules, with initialisms kept capitalized: `TaiichiWeb.MCPController`, not `TaiichiWeb.McpController`.
- **A trailing `!`** marks the variant that raises instead of returning `nil` or `{:error, _}`: `Runs.get_run!/1`. Invalid arguments raise whether or not the name has a bang.
- **A trailing `?`** marks a function that returns a boolean: `Definition.final?/2`, `Runs.agent_running?/1`.
- **An `is_` prefix** is only for checks that work in guards, defined with `defguard`. Never both `is_` and `?`.
- **`get`, `fetch`, and `fetch!`** mean what they mean in `Map`: `get` returns `nil` or a default, `fetch` returns `{:ok, value}` or an error, and `fetch!` raises. `Inference.fetch_provider/0` returns `{:ok, provider}` or `{:error, :no_inference_provider}`.
- **`size` is constant time and `length` is linear.** Name your own functions the same way.
- **A leading `_`** marks an unused variable: `_session`. Don't start function names with `_`.

Taiichi's own naming rules:

- **Name modules and functions with the glossary's terms.** Run, Station, Operation, Operator, Agent, Andon, Inspection, Disposition, Rework, and Artifact: if [`GLOSSARY.md`](../../GLOSSARY.md) lists a word under _Avoid_, it doesn't appear in a module, function, field, or atom either. A Station is never a `node` or a `step`; a scrapped Run is never `canceled`.
- **No stutter.** Inside `Taiichi.Runs`, the function is `scrap_run/2`, not `scrap_run_run/2`, and callers read `Runs.scrap_run(...)`. A context's function may name its noun when the context holds several: `Runs.complete_operation/4` beside `Runs.scrap_run/2`.
- **Exceptions end in `Error`**, and messages raised for developers are lowercase with no closing period ([community style guide](https://github.com/christopheradams/elixir_style_guide#exceptions)). Messages a person reads on a page are sentences (section 7).
- **Atoms for closed sets, written out in code.** A Run's status, an Activity's kind, an Inspection's outcome, and error reasons are atoms (`:active`, `:tool_call`, `:changes_requested`, `:stale_operation`). See section 6 for why they must never be built from input.

## 4. Modules: what goes at the top, and what doesn't

Keep the top of a module in a fixed order, so a reader finds things where they expect them ([community style guide](https://github.com/christopheradams/elixir_style_guide#module-attribute-ordering)): `@moduledoc`, `@behaviour`, `use`, `import`, `require`, `alias`, module attributes, `defstruct` or `schema`, `@type`s, `@callback`s, then functions, with public functions before private ones.

```elixir
defmodule Taiichi.Notifications.Slack do
  @moduledoc """
  The Slack Notification provider: posts to one incoming webhook, whose URL is the
  `:slack_webhook_url` application setting. Without one, notifications are off.
  """
  @behaviour Taiichi.Notifications.Provider

  @impl true
  def enabled?, do: webhook_url() != nil

  # ...
end
```

- **`alias` freely; `import` rarely.** An alias keeps the module name visible at every call site. Import only what a module uses throughout, such as `Ecto.Query` in a context or in `Runs.Persistence`.
- **`use` only for the frameworks that require it**: `use TaiichiWeb, :live_view`, `use Ecto.Schema`, `use GenServer`, `use Supervisor`, `use ExUnit.Case`. `use` can inject any code into the caller, so prefer `import` or `alias` when they're enough, and never write a `__using__` of our own unless a framework calls for it ([`use` instead of `import`](https://hexdocs.pm/elixir/macro-anti-patterns.html#use-instead-of-import)). The `__using__` in `TaiichiWeb`, `DataCase`, and `ConnCase` came from Phoenix's generator and is that case.
- **No macros of our own** where a function would do. A macro that could be a function is harder to read, needs a `require`, and adds compile-time dependencies ([unnecessary macros](https://hexdocs.pm/elixir/macro-anti-patterns.html#unnecessary-macros)). `defguard` is the usual exception.
- **Refer to the current module as `__MODULE__`**, so a rename doesn't leave stale references.
- **Write module names out in full.** Never build them with `Module.concat/2` or string interpolation: the compiler can't track a dependency it can't see ([untracked compile-time dependencies](https://hexdocs.pm/elixir/macro-anti-patterns.html#untracked-compile-time-dependencies)). Each provider is named as a literal (section 13).

### Contexts are the boundary

Each context module, `Taiichi.Factories`, `Taiichi.Projects`, `Taiichi.Tasks`, `Taiichi.Runs`, `Taiichi.Reviews`, `Taiichi.Notifications`, `Taiichi.Inference`, and `Taiichi.Accounts`, is the public API for its part of Taiichi. Everything in `TaiichiWeb` calls those, never `Taiichi.Repo` and never a Run's process directly. Nothing under `lib/taiichi_web/` calls `Repo` today; keep it that way.

The rules for what may change live in the contexts. A Run changes only through its process: `Taiichi.Runs` is the only module that calls `Taiichi.Runs.Server`, and `Server` is the only module that calls `Runs.Persistence`'s writes. A LiveView that wrote an Operation itself could skip the checks the Run's process makes, such as refusing a stale Operation. Two writes are exceptions today: `Runs.issue_operation_token/1` and `Runs.store_draft/2`, which the MCP endpoint calls, update an open Operation directly, in one statement that matches only an Operation that is still open. A read changes nothing, so a LiveView may call one directly: `Runs.get_run!/1` and `Runs.list_activities/2` read the database without asking the Run's process.

As `AGENTS.md` says, the global-library contexts (Factories, Projects, and Tasks) take no `current_scope`. A function acting for a person takes the `%Scope{}` first: `Runs.complete_operation(scope, run_id, operation_id, params)`.

A function in a public module with only one caller is fine. Within private code, Keathley's advice applies: inline a helper with a single call site unless its name says something the body doesn't ([Good and bad Elixir](https://keathley.io/blog/good-and-bad-elixir.html)).

## 5. Functions: patterns, pipes, `with`, and `case`

### Assertive code

Elixir code should say what it expects and crash when it doesn't get it. The Elixir team lists the failure to do so as three separate anti-patterns ([code anti-patterns](https://hexdocs.pm/elixir/code-anti-patterns.html)):

- **Pattern-match on what you expect.** Match `{:ok, value}` and `{:error, reason}` explicitly rather than catching everything with `_`, so a new return shape fails loudly instead of being swallowed ([non-assertive pattern matching](https://hexdocs.pm/elixir/code-anti-patterns.html#non-assertive-pattern-matching)).
- **Use `map.key` for keys that must be there**, and `map[:key]` only for keys that may be missing ([non-assertive map access](https://hexdocs.pm/elixir/code-anti-patterns.html#non-assertive-map-access)). Maps decoded from YAML or JSON have string keys, so a required one is `Map.fetch!(map, "key")`.
- **Use `and`, `or`, and `not` when the operands are booleans.** They raise on a non-boolean, where `&&`, `||`, and `!` accept anything ([non-assertive truthiness](https://hexdocs.pm/elixir/code-anti-patterns.html#non-assertive-truthiness)).
- **Match in the function head only what you dispatch on**; destructure the rest in the body ([complex extractions in clauses](https://hexdocs.pm/elixir/code-anti-patterns.html#complex-extractions-in-clauses)).
- **Guard for what you want, not against what you don't**: `when is_binary(body)`, not `when not is_nil(body)` ([Good and bad Elixir](https://keathley.io/blog/good-and-bad-elixir.html)).

`Runs.Server` dispatches on the event, the state, and only the parts of the data that choose the clause:

```elixir
def handle_event({:call, from}, {:complete_operation, _, _, _}, _station, %{agent: %{}}) do
  {:keep_state_and_data, [{:reply, from, {:error, :agent_running}}]}
end
```

There is no catch-all clause for an event the process doesn't know. An unknown call raises `FunctionClauseError`, and that is the right outcome for a programmer error.

### Pipes

- **Start a pipe with a plain value** and use it for a chain of two or more transformations ([community style guide](https://github.com/christopheradams/elixir_style_guide#pipe-operator)). A single `|>` is just a function call written backwards.
- **Don't pipe into `case`, out of `with`, or onward from a side effect.** Bind the result to a well-named variable and branch on it. Keathley's point is that the function that called the side effect is the only one that knows what to do when it fails ([Good and bad Elixir](https://keathley.io/blog/good-and-bad-elixir.html)).

### `with`

`with` chains steps that each return `{:ok, _}` and stops at the first one that doesn't match ([`with/1`](https://hexdocs.pm/elixir/Kernel.SpecialForms.html#with/1)). Use it when any failure can fall through to the caller unchanged.

```elixir
def run(dir, args, opts \\ []) do
  opts = [max_bytes: :infinity, stderr_to_stdout: true, timeout: opts[:timeout] || @timeout]
  with {:ok, output, true} <- run_limited(dir, args, opts), do: {:ok, String.trim(output)}
end
```

- **Make each step return the error the caller should see.** Then the `with` needs no `else`. A long `else` funnels every failure into one place where you can no longer tell which step produced it ([complex `else` clauses in `with`](https://hexdocs.pm/elixir/code-anti-patterns.html#complex-else-clauses-in-with)). Normalize errors in small private functions next to where they happen.
- **If the caller has to treat each failure differently, write `case`**, not `with` plus an `else` that tells them apart.

### `if`, `cond`, and `case`

- **Bind the result of a block; never rebind inside it.** A variable rebound inside an `if`, `case`, or `cond` is gone when the block ends:

  ```elixir
  # Wrong: the rebound socket is lost when the `if` ends.
  if connected?(socket) do
    socket = assign(socket, :val, val)
  end

  # Right: bind what the `if` returns.
  socket =
    if connected?(socket),
      do: assign(socket, :val, val),
      else: socket
  ```

- **No `unless`.** `mix format --migrate` rewrites it to `if not`.
- **`cond` ends with `true ->`** when it needs a clause that always matches ([community style guide](https://github.com/christopheradams/elixir_style_guide#true-as-last-condition)). Elixir has no `else if`; use `cond` or `case`.
- **Prefer function clauses over a `case` on an argument** when the function does nothing else. Prefer `case` over several functions when the branches share setup.
- **One function name, one purpose.** Multi-clause functions are for variations of one operation ([unrelated multi-clause function](https://hexdocs.pm/elixir/design-anti-patterns.html#unrelated-multi-clause-function)).

### Options and arguments

- **More than three or four parameters is a smell.** Group the ones that travel together into a struct or map ([long parameter list](https://hexdocs.pm/elixir/code-anti-patterns.html#long-parameter-list)). `Taiichi.Inference.Request` is that struct for starting an Agent.
- **No boolean flags that change what a function does.** Two flags that interact should be one atom option, or two functions ([boolean obsession](https://hexdocs.pm/elixir/design-anti-patterns.html#boolean-obsession)).
- **An option never changes the return type.** If one mode returns a list and another a map, they are two functions ([alternative return types](https://hexdocs.pm/elixir/design-anti-patterns.html#alternative-return-types)).
- **Take "now" as an argument with a default** where a test may want to fix the time: `Operation.agent_ended(now \\ DateTime.utc_now(:second))`.

## 6. Data: structs, atoms, and maps

### Ecto schemas are the domain model

Taiichi doesn't keep a second set of domain structs beside its Ecto schemas: `%Taiichi.Runs.Operation{}` is both the row and the domain value. What keeps this honest is that only contexts and `Runs.Persistence` call `Repo`. Pure code takes structs and returns values: `Taiichi.Factories.Definition` answers every question about a Factory's definition without touching the database, so its tests build no rows.

- **`Ecto.Enum` for closed sets.** The column stores the string (`"changes_requested"`), the struct holds the atom (`:changes_requested`), and Ecto refuses any other value.
- **A Factory's definition is stored as the YAML it was written in** and parsed on read, with `Definition.parse/1` or `Runs.definition/1`. Nothing else reads the YAML's maps.
- **Lists have no index access.** `list[i]` doesn't work; use `Enum.at/2`, pattern matching, or `List`.
- **Structs don't implement `Access`.** Read a field as `struct.field`, never `struct[:field]`, and a changeset's with `Ecto.Changeset.get_field/2`.
- **Dates and times come from the standard library**: `Date`, `Time`, `DateTime`, and `Calendar`. Add a dependency only to parse dates, and then `date_time_parser`.
- **Keep structs under 32 fields.** Past 32, the VM stores a map differently and it uses more memory ([structs with 32 fields or more](https://hexdocs.pm/elixir/code-anti-patterns.html#structs-with-32-fields-or-more)).

### Atoms are never built from input

Atoms are never garbage-collected, so turning outside input into atoms can fill the VM's atom table and crash it ([dynamic atom creation](https://hexdocs.pm/elixir/code-anti-patterns.html#dynamic-atom-creation)). Never call `String.to_atom/1` on anything from a page, a Factory's YAML, a Task file, `claude`'s output, or Git. Compare against known strings instead, which also refuses unknown values:

```elixir
artifact: if(station["artifact"] == "required", do: :required, else: :optional),
```

`Definition.parse/1` checks `station["artifact"] in [nil, "required", "optional"]` before it gets there, so any other value is an error the person sees. Decoded JSON and YAML keep string keys for the same reason.

### Primitive obsession

When a string or integer carries structure, give it a struct and parse it once ([primitive obsession](https://hexdocs.pm/elixir/design-anti-patterns.html#primitive-obsession)). `Definition` is the example in Taiichi: a YAML string becomes a struct with Stations and Agents, and no caller looks inside the YAML again.

## 7. Errors

Elixir has two error channels, and the choice between them is the caller's need, not the severity ([exceptions for control flow](https://hexdocs.pm/elixir/design-anti-patterns.html#exceptions-for-control-flow), [Good and bad Elixir](https://keathley.io/blog/good-and-bad-elixir.html)):

- **Return `{:error, reason}` when the caller can do something about it.** In Taiichi the reason is an atom or a tagged tuple: `{:error, :stale_operation}`, `{:error, {:git, output}}`. Behaviours list the reasons a caller can expect in their callback types, as `Taiichi.Reviews.Provider` does.
- **Raise when nothing the caller does would help**: a programmer error, an invariant the code itself broke, or a row that must exist and doesn't (`Runs.get_run!/1`). Let the process crash and its supervisor restart it.
- **Rescue only at a boundary that must survive the failure, and say why there.** `Runs.Persistence` rescues a database exception so the Run's process keeps its state and can answer its caller. `Taiichi.Notifications` catches everything so a failed notification never crashes anything and no secret from the exception reaches the log. `Runs` catches the exit of a call to a Run's process that has ended and answers `{:error, :not_active}`. Never use `try/rescue` for an expected failure that a function could return.

### Reasons become sentences where they are shown

A context returns reasons, not prose. The LiveView that shows a failure turns its reason into a sentence for a person, in a private `error_message/1` beside the template, such as `error_message(:disposition_required)`, which returns "Pick a Disposition." A provider's own reasons are turned into sentences by the provider, through `c:Taiichi.Inference.Provider.describe_failure/1`, because only it knows what they mean. Both follow [`prose.md`](prose.md).

### Constraint violations become changeset errors

A broken unique index must never reach a page as a raw database error. Declare the constraint on the changeset, so Ecto returns `{:error, changeset}` instead of raising: `Factory.changeset/2` and `Project.changeset/2` declare `unique_constraint(:name)`. **Keep Ecto's default index names**, so `unique_constraint/3` matches without a `:name` option.

## 8. Types

### What the compiler checks today

Elixir 1.20 infers types for every program without annotations and reports two things: code that is certain to fail at runtime, and dead code, such as a `case` clause that can never match ([gradual set-theoretic types](https://hexdocs.pm/elixir/gradual-set-theoretic-types.html)). It only reports what it can prove, so false positives are rare. It narrows types from patterns, guards, and earlier clauses.

You get the most from the checker by writing assertive code: match on structs (`%Run{} = run`) and on tagged tuples, use guards, and avoid catch-all clauses. Each pattern gives it a type to check against.

### Typespecs

The compiler doesn't check `@spec` today. Typespecs are Erlang's notation, which the Elixir team says isn't precise enough for the new system ([gradual set-theoretic types](https://hexdocs.pm/elixir/gradual-set-theoretic-types.html)). Until type signatures arrive, typespecs are documentation.

What Taiichi does now:

- **`@callback` in every behaviour, with full types.** A behaviour is a contract, and the callback types are its text. All four provider behaviours do this, with `@typedoc` on the types that need explaining.
- **`@type t` on a plain struct that other specs name**, as `Definition`, `Inference.Request`, `Notifications.Notification`, and `Tasks.Task` have.
- **`@spec` where a reader most needs to know what comes back**, as on `Definition`'s public functions. How far to go beyond that is open (section 20).

## 9. Processes and OTP

### When a process, and when a module

A process is for a runtime concern: state that changes, work that runs concurrently, or failures that must be isolated. It is never for organizing code ([code organization by process](https://hexdocs.pm/elixir/process-anti-patterns.html#code-organization-by-process)). Saša Jurić's version: "Use functions and modules to separate thought concerns. Use processes to separate runtime concerns" ([To spawn, or not to spawn?](https://www.theerlangelist.com/article/spawn_or_not)).

Taiichi's own processes each answer one runtime need:

| Process | How many | Why it's a process |
|---|---|---|
| `Runs.Server` | one per active Run | Writes to one Run happen one at a time, without locks, and one Run's crash can't touch another. |
| `Inference.ClaudeCode` | one per working Agent | It owns the `claude` process and turns its output into events for the Run. |
| The commit `Task` | one while an Operation completes | A commit can take as long as the repository's hooks do, and the Run's process keeps answering meanwhile. |
| The start `Task` | one while a Run starts | Making a sandbox can take minutes, and must go on when the page that asked is closed. |
| A notification `Task` | one per Notification | Sending to Slack must never hold up the Run that caused it. |
| A LiveView | one per open page | Phoenix's choice: each page keeps its own state and subscriptions. |

Everything else is plain functions. `Factories.Definition` is the clearest case: it decides which Station follows and which Dispositions are Rework, and it has no reason to run anywhere but in the caller.

**Reads don't go through a Run's process.** `Runs.get_run!/1`, `Runs.list_runs/2`, and `Runs.list_activities/2` read the database directly, so a page never waits behind a commit. Only what the process alone knows, such as whether its Agent is working, is a call.

### One module owns each process's messages

All interaction with a process goes through public functions in one module. No other module calls `:gen_statem.call/2` on a Run's process or knows its message format ([scattered process interfaces](https://hexdocs.pm/elixir/process-anti-patterns.html#scattered-process-interfaces)). For a Run, that module is `Taiichi.Runs`: its private `call/2` is the one place that calls `Runs.Server`.

```elixir
def scrap_run(%Scope{}, run_id), do: call(run_id, :scrap)

defp call(run_id, request) do
  :gen_statem.call(Server.via(run_id), request)
catch
  :exit, {reason, _} when reason in [:noproc, :normal, :shutdown] -> {:error, :not_active}
  :exit, {{:shutdown, _}, _} -> {:error, :not_active}
end
```

- **`@impl true` on every callback**, so the compiler warns about a misspelled callback name. A module that implements two behaviours names which one, as `Inference.ClaudeCode` does with `@impl GenServer` and `@impl Taiichi.Inference.Provider`.
- **Name processes through a `Registry`**, never with atoms built from an ID. Names that come and go must not be atoms (section 6), and the `Registry` removes a key when its process dies ([`Registry`](https://hexdocs.pm/elixir/Registry.html)). A Run's process is `{:via, Registry, {Taiichi.Runs.Registry, run_id}}`. A `Registry`, `DynamicSupervisor`, or `Task.Supervisor` gets its name in its child spec, as `{Registry, keys: :unique, name: Taiichi.Runs.Registry}` does, and callers use that name.
- **Enumerate concurrently with `Task.async_stream/3`**, which applies back-pressure. Most callers want `timeout: :infinity`.
- **Know each call's timeout.** `GenServer.call/3` gives up after 5 seconds by default, and `:gen_statem.call/2` waits forever. A Run's process postpones calls while it commits, so a call can wait as long as a commit does.
- **Send only what the process needs.** A message is copied in full into the receiving process, and so is everything a closure captures ([sending unnecessary data](https://hexdocs.pm/elixir/process-anti-patterns.html#sending-unnecessary-data)). Send the Run's ID and the Operation's ID, not the socket.

### `init/1` stays fast

`start_link` blocks until `init/1` returns, and so does the supervisor starting it. Move slow or failure-prone work out of `init/1`: a `GenServer` returns `{:ok, state, {:continue, term}}` and does it in `handle_continue/2`, as `Inference.ClaudeCode` does to find and start `claude`. A `:gen_statem` returns an action instead: `Runs.Server`'s `init/1` loads its Run and queues `{:next_event, :internal, :start_agent}`, which runs before any other event.

### Supervision

Every process runs under a supervisor. A process spawned outside the tree can't be observed or restarted ([unsupervised processes](https://hexdocs.pm/elixir/process-anti-patterns.html#unsupervised-processes)). No bare `spawn/1` and no `Task.start/1` outside tests. The two exceptions are linked on purpose: `Task.async/1` for the commit, which the Run's process awaits or shuts down, and the Agent's process, which the Run's process starts linked and traps the exit of.

Restart values ([`Supervisor`](https://hexdocs.pm/elixir/Supervisor.html)):

- **`:permanent`** (the default) for processes that should always run: the `Registry`, PubSub, the Endpoint, and `Runs.Supervision`.
- **`:transient`** for a Run's process. It comes back after a crash, but stops for good when the Run ends: exiting with `:normal` or `{:shutdown, reason}` counts as success. The rebuild `Task` in `Runs.Supervision` is `:transient` too, so it runs again only if it crashed.
- **`:temporary`** for work the supervisor must not retry, such as a notification, which may already have been posted.

`Runs.Supervision` puts the `DynamicSupervisor` of Runs (`Taiichi.Runs.Supervisor`) and the rebuild `Task` under `:rest_for_one`. A restart of the `DynamicSupervisor` takes down every Run's process, and the strategy then reruns the rebuild, which starts them again.

### Startup order is the order of the children

A supervisor starts its children in the order listed and stops them in reverse ([`Supervisor`](https://hexdocs.pm/elixir/Supervisor.html)). `Taiichi.Application.start/2` first has the Inference provider clean up what a killed Taiichi left behind, then starts:

```elixir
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
    TaiichiWeb.Endpoint,
    Taiichi.Runs.Supervision
  ]
```

- **`Ecto.Migrator`** runs pending migrations as a child, before anything that uses the tables, but only in a release (`skip_migrations?/0` checks `RELEASE_NAME`). In development, `mix ecto.migrate` does it.
- **Work that must happen before any child starts goes in `start/2` itself**, as `Taiichi.Inference.clean_up/0` does. Work that may run beside the others goes in a child, as the rebuild of Runs does.

## 10. Operating system processes: Git and `claude`

Taiichi runs three programs: `git`, through `Taiichi.Git`, `msb`, through `Taiichi.Sandboxes.Microsandbox`, and `claude`, through erlexec in `Taiichi.Inference.ClaudeCode`. The first two run through `Taiichi.Command`. All follow the same rules.

- **Arguments travel as a list, never as a command line built from strings.** `Taiichi.Command` runs `/bin/sh -c 'exec "$@" </dev/null'` and passes the program and its arguments as separate positional parameters, so a branch name or path from a Task can't become a command. `System.cmd/3`, used for `ps` and `kill`, takes a list too ([`System.cmd/3`](https://hexdocs.pm/elixir/System.html#cmd/3)). Never `:os.cmd/1` or `System.shell/2` with interpolated input.
- **Nothing can wait for a person.** Git runs with empty input, `GIT_TERMINAL_PROMPT=0`, and no `GPG_TTY`, so a credential prompt or a signing program fails instead of hanging. `GIT_DIR`, `GIT_INDEX_FILE`, and `GIT_WORK_TREE` are removed from its environment, because they would point every command at the repository of a hook Taiichi was started from.
- **Every run has a limit.** `Git.run/3` stops Git after `:timeout` milliseconds, five minutes by default, and `Git.run_limited/3` also after `:max_bytes` of output. `claude` runs until its Agent finishes or a person stops it, and `stop/1` ends its whole process group.
- **Check the exit status every time.** `System.cmd/3` returns `{output, status}` and doesn't raise on a non-zero status.
- **Git never runs on the host in a directory that a sandbox's guest can write to**, and runs without hooks for a sandboxed Run. `Runs.Clone` is the only module that handles what comes out of a sandbox.
- **Nothing a program starts outlives it**, except a sandbox, which lasts until its Run ends. `claude` runs in a process group of its own, with erlexec's `:kill_group` and `{:kill_timeout, @kill_timeout_seconds}`, so stopping it sends `SIGTERM` to the group and then `SIGKILL`. The Bash commands `claude` runs start sessions of their own, outside that group, so each inherits an environment variable naming its worktree, by which `left_running/1` finds and ends what is left. The `Taiichi.Inference.Provider` moduledoc states this contract for every provider.
- **Secrets stay out of a program's environment.** `claude` starts without `ANTHROPIC_API_KEY`, `ANTHROPIC_AUTH_TOKEN`, `CLAUDE_CODE_OAUTH_TOKEN`, or `TAIICHI_SLACK_WEBHOOK_URL`. `msb` gets a sandbox's secrets in its environment, never in its arguments, which others on the machine can read.
- **Find the program when it is needed.** `ClaudeCode` calls `System.find_executable/1` each time an Agent starts, on the `:claude_executable` setting or `claude`, so a missing program is an Andon that names it rather than a crash at boot.

## 11. Ecto and SQLite

### Settings

Taiichi sets only the database path and the pool size (`config/dev.exs`, `config/test.exs`, and, in production, `DATABASE_PATH` in `config/runtime.exs`). Everything else is `ecto_sqlite3`'s default: WAL journal mode, a busy timeout of 2000 milliseconds, and `DEFERRED` transactions ([`Ecto.Adapters.SQLite3`](https://hexdocs.pm/ecto_sqlite3/Ecto.Adapters.SQLite3.html)). Whether to set those explicitly is open (section 20).

### Transactions: one write, one transaction

Every write a Run makes is one transaction, so a crash never leaves an Operation between two states. `Runs.Persistence` builds each as an `Ecto.Multi` and runs it with `Repo.transaction/1`, and it returns `{:ok, result}` or `{:error, reason}`, even when the database raises.

- **No transaction stays open while Taiichi waits on Git, `claude`, or Slack.** SQLite has one writer, so a slow call inside a transaction stalls every other Run's write.
- **A write is persisted before anyone is told of it.** `Runs.Server` broadcasts and notifies only after `Persistence` returns `{:ok, _}`.
- **`Repo.transact/2`, added in Ecto 3.13, soft-deprecates `Repo.transaction/2`** ([Ecto changelog](https://hexdocs.pm/ecto/changelog.html)). The generated `Taiichi.Accounts` uses it; `Runs.Persistence`, `Taiichi.Factories`, and `Taiichi.Runs` use `Ecto.Multi` with `Repo.transaction/1`. Which way to go is open (section 20).

### Migrations

- **Generate them with `mix ecto.gen.migration`**, as [`phoenix.md`](phoenix.md) says, so the timestamp and conventions are right.
- **Let `create table/2` make the primary key.**
- **Use Ecto's default index names** (section 7).
- **Partial unique indexes carry the `where:` option**: `create unique_index(:andons, [:operation_id], where: "retried_at IS NULL")` allows one open Andon per Operation.
- **Migrations are never edited once they've run anywhere**; add a new one.
- **SQLite can't alter much in place.** Changing a column's type or most constraints means creating a new table and copying the rows. Plan the schema change before writing the migration.

### Queries and loading

- **Queries live in contexts and in `Runs.Persistence`**, with `import Ecto.Query`.
- **Preload in the context, for the page that needs it.** `Runs.get_run!/1` returns a Run with its Operations, their Operator, Artifact, Andons, and Inspections, and its Factory Version, as its `@doc` says. [`phoenix.md`](phoenix.md) asks for preloads in the query wherever a template reads an association.

## 12. LiveView and PubSub

A LiveView calls contexts and renders what they return. It holds no rules of its own: what may be completed, decided, or scrapped is the Run's process's to say, and the LiveView shows the answer.

- **Subscribe before loading.** `RunLive.Show` calls `Runs.subscribe/1` when the socket is connected and before it loads the Run, so no change falls between the load and the subscription.
- **The messages a subscriber receives are documented once**, on `Runs.subscribe/1`: `{:activity, %Activity{}}` for something the Run's Agent did, and `:run_changed` for anything else.
- **`:run_changed` carries no data, so the page loads the Run again.** One message that means "load again" can't drift from what the page shows, and a duplicate does no harm. `Runs.broadcast/2` is `@doc false`: only the Run's process sends.
- **Slow work in a LiveView goes in `start_async/3`**, as the Inspection's diff does, so the page stays responsive and a failure arrives as `{:exit, reason}` in `handle_async/3`.
- **Collections are streams**, as [`phoenix.md`](phoenix.md) requires: the Runs on a Task's page, a Run's Operations, and its Activity.
- **Text an Agent wrote is shown as plain text or rendered Markdown, never as HTML.** MDEx renders Artifacts with its default, which leaves raw HTML out. See [`accessibility.md`](accessibility.md) for how pages announce what changes.

## 13. Behaviours: the providers

Taiichi talks to each outside dimension through a behaviour, so a new provider doesn't change the core: `Taiichi.Tasks.Provider`, `Taiichi.Reviews.Provider`, `Taiichi.Notifications.Provider`, `Taiichi.Inference.Provider`, and `Taiichi.Sandboxes.Provider`. An implementation declares `@behaviour` and marks each callback `@impl`, and the compiler warns if one is missing or misspelled.

- **The context module stands in front of its provider.** The rest of the code calls `Taiichi.Tasks.get_task/2` or `Taiichi.Notifications.notify/3`, never `Tasks.Local` or `Notifications.Slack`.
- **Each provider is named as a literal module.** Tasks, Reviews, and Notifications each have one provider, fixed in a module attribute (`@provider Local`). Inference and Sandboxes read `:inference_provider` and `:sandbox_provider` from the application environment, so tests can put `Taiichi.FakeInference` and `Taiichi.FakeSandbox` there (`config/test.exs`).
- **Callbacks speak in domain terms.** The Inference provider takes a `Request` and sends `{:inference, pid, event}` messages about sessions, Activity, and results; `claude`'s stream-json stays inside `ClaudeCode`.
- **A behaviour's moduledoc states the contract a provider must keep**, beyond what types can say: when its process ends, with which reason, and what it may leave running.
- **No behaviour without a reason.** These five exist because each is a dimension Taiichi expects to grow. A module with one implementation and no plans for another stays a plain module.

## 14. The outside world: Slack and the MCP endpoint

### Slack over HTTP: Req

`Notifications.Slack` posts with `Req.post/1`:

- **`retry: false`**, because Slack may have posted a message it didn't answer in time, and a retry would post it twice ([Req](https://hexdocs.pm/req/Req.html)).
- **`redirect: false`**, because Req logs where a redirect leads, and the URL is a secret.
- **Explicit timeouts**, `connect_options: [timeout: @timeout]` and `receive_timeout: @timeout`.
- **Branch on the response yourself.** Req returns a 4xx or 5xx as an ordinary `{:ok, %Req.Response{}}`, and a network failure as `{:error, %Req.TransportError{}}`. `Slack` turns each into `:ok` or `{:error, text}`, and the text never repeats the URL.
- **Test options are merged from the application environment** (`:slack_req_options`), so tests point Req at `Req.Test` without a global `Req.default_options/1`.

### The MCP endpoint

Agents call `POST /mcp`, served by `TaiichiWeb.MCPController`: stateless JSON-RPC over HTTP. It sits in a pipeline of its own, outside `:browser`, because Agents have no session or CSRF token.

- **An Agent is authenticated by the bearer token issued for its Operation.** `TaiichiWeb.OperationAuth` resolves the token to the Operation and assigns it, so a tool never takes an Operation as an argument. Only the token's hash is stored, and it is cleared when the Agent ends.
- **Responses are built by hand**, as maps passed to `json/2`, never by deriving `JSON.Encoder` on schemas. A derived encoder would change what Agents receive whenever someone added a field to a schema.
- **A failed tool call is a result, not a JSON-RPC error**, so the Agent sees why.

## 15. Configuration

- **`config/config.exs`, `dev.exs`, and `test.exs` hold wiring**: the repo, the Endpoint, the mailer, asset builders, the Inference provider, and the test-only `slack_req_options`, `worktree_root`, and `rebuild_runs: false`.
- **`config/runtime.exs` reads the environment**: `TAIICHI_SLACK_WEBHOOK_URL`, `TAIICHI_CLAUDE_EXECUTABLE`, and, in production, `DATABASE_PATH`, `SECRET_KEY_BASE`, `PHX_HOST`, and `PORT`. `test/taiichi/runtime_config_test.exs` checks that file with `Config.Reader`.
- **Read the application environment at runtime** with `Application.get_env/3`, not `Application.compile_env/3`, for anything a test changes.
- **Pass values as arguments rather than reading globals deep in the code** where a value varies per caller ([using application configuration for libraries](https://hexdocs.pm/elixir/design-anti-patterns.html#using-application-configuration-for-libraries)). A Run's Factory Version, not a global, says how that Run works.
- **Unknown keys are errors** in a Factory's definition. `Definition.parse/1` checks every section, Station, and Agent against the keys it knows.
- **Hide secrets from `inspect/2`.** A struct that holds a token derives `Inspect` without it: `Inference.Request` has `@derive {Inspect, except: [:mcp_token]}`, so a crash report can't print it.

## 16. Logging

Use `Logger` ([Logger](https://hexdocs.pm/logger/Logger.html)).

- **Levels**: `:debug` for detail useful while developing, `:info` for things that happened, `:warning` for something degraded that still works (a repository rule file that can't be read is left out), and `:error` for an operation that failed and needs a person (a worktree that can't be removed).
- **Name what failed in the message**: the Run's or Operation's ID, and the reason. A person reads the log in a terminal.
- **Pass a function for expensive messages**, `Logger.debug(fn -> ... end)`, so it's only built when the level is enabled.
- **Never log secrets or what an Agent wrote.** The Slack webhook URL, an Operation's token, and an Artifact's body stay out of the log. `Notifications` logs only an exception's kind, because a Req error can repeat the URL.
- **Don't log and return the same error.** Log where the error is handled, not at every layer it passes through.

## 17. Testing

ExUnit is the test framework. Test files end in `_test.exs` and mirror `lib/`; test-only modules go in `test/support/`. A module with a lot of behavior gets a folder of test files, one per concern: `Taiichi.Runs` has `test/taiichi/runs/andon_test.exs`, `inspection_test.exs`, `resume_test.exs`, and others. [`phoenix.md`](phoenix.md)'s LiveView test rules apply: assert on element IDs and `data-` attributes with `has_element?/3`, not on raw HTML.

### Pure code first

Rules that need no database are tested without one. `Definition` parses YAML and answers questions in plain functions, so `definition_test.exs` is `use ExUnit.Case, async: true` and builds no rows.

- **`async: true`** on every module that touches neither the database nor global state. Modules run beside each other; tests within one module run one at a time ([`ExUnit.Case`](https://hexdocs.pm/ex_unit/ExUnit.Case.html)).
- **Assert with a pattern.** `assert %{status: :active, operations: [%{completed_at: nil}]} = Runs.get_run!(run.id)` says what matters and ignores the rest, and its failure message shows the whole value.
- **Test names state the rule in domain language**: "an Agent that fails stops the Run, which is still stopped after a restart".
- **`@moduletag :tmp_dir`** gives each test its own empty folder. Use it for worktrees and Git repositories.

### The database

`ecto_sqlite3` doesn't support async tests with `Ecto.Adapters.SQL.Sandbox`, because SQLite allows one write transaction at a time and the sandbox wraps each test in one ([`Ecto.Adapters.SQLite3`](https://hexdocs.pm/ecto_sqlite3/Ecto.Adapters.SQLite3.html)).

- **Tests that touch the database use `Taiichi.DataCase` or `TaiichiWeb.ConnCase` without `async: true`.** The sandbox is then shared, so a Run's process and an Agent's process use the test's connection. A test that must not share it says why in a comment, as `start_failure_test.exs` does.
- **Keep the database tests few and the pure tests many.** Every rule that can be tested as a pure function should be.

### Processes

- **Start processes with `start_supervised!/2`** where the test owns them ([`ExUnit.Callbacks`](https://hexdocs.pm/ex_unit/ExUnit.Callbacks.html)). A Run's processes start under the application's own supervisor, through `Runs.start_run/4`, so tests that start Runs call `DataCase.stop_run_processes/0` `on_exit` instead. This is the one exception to `start_supervised!`.
- **Never `Process.sleep/1` or `Process.alive?/1` in a test to wait for something.** To wait for a process to end, monitor it and assert on its `:DOWN`:

  ```elixir
  ref = Process.monitor(pid)
  assert_receive {:DOWN, ^ref, :process, ^pid, :normal}
  ```

  Otherwise, have the code under test send a message and `assert_receive` it, or call `:sys.get_state/1` to know a process has handled what came before. `FakeInference.emit/2` and `finish/2` return only once the Run has handled the event.
- **`@moduletag :capture_log`** for tests that log on purpose.

### Fakes and stubs

A fake follows José Valim's rule: a mock is a noun, a module that implements an explicit contract, never a verb that patches an existing module at runtime ([Mocks and explicit contracts](https://dashbit.co/blog/mocks-and-explicit-contracts)).

- **The Inference provider is faked by `Taiichi.FakeInference`**, a hand-written module that implements `Taiichi.Inference.Provider`. A test calls `observe/0` to receive each Agent that starts, then drives it with `emit/2` and `finish/2`.
- **A sandbox is faked by `Taiichi.FakeSandbox`**, whose guest is a directory. It protects nothing, so tests of the boundary itself use the real provider and the tag `:sandbox`.
- **Slack is stubbed with `Req.Test`.** `config/test.exs` points Req at `{Req.Test, Taiichi.Notifications.Slack}`, and a test sets the answer with `Req.Test.stub/2` ([`Req.Test`](https://hexdocs.pm/req/Req.Test.html)).
- **Git is real.** `DataCase.git_repo_fixture/1` makes a repository in the test's `tmp_dir`, and `test_helper.exs` sets `GIT_CEILING_DIRECTORIES` so a broken checkout can't lead Git up to Taiichi's own repository.
- **`claude` is replaced by a stub program** in `claude_code_test.exs`, so the provider's handling of a real operating system process is tested without an account.

## 18. Documentation and comments

The Elixir team's guide draws the line: documentation is a contract with whoever calls the code; comments are for whoever reads the source ([writing documentation](https://hexdocs.pm/elixir/writing-documentation.html)). [`prose.md`](prose.md) sets the rules for comments: when one may exist, that it never cites a document, and that it wraps at 80 columns. What follows is specific to Elixir.

- **Every public module has a `@moduledoc`** whose first line says what it is in domain terms. Tools show that line as the summary. An internal module gets `@moduledoc false`, as `Taiichi.Application` has.
- **`@doc` on the public functions of public modules**, placed before the first clause. A public function only its own subsystem calls gets `@doc false`, as `Runs.broadcast/2` has.
- **Refer to code in backticks with full names**, `Taiichi.Runs.get_run!/1`, `t:Taiichi.Reviews.Provider.decision/0`, `c:Taiichi.Inference.Provider.left_running/1`, so ExDoc and editors link them.
- **Don't document what the name says.** Say what the function returns when the thing doesn't exist, or what it needs preloaded.
- **No `@doc` on private functions.** The compiler discards it and warns.
- **If a comment translates a name, rename instead.** A comment that explains a unit means the name is wrong: `@retry_ms 1000`, not `@andon_retry 1000` under `# Milliseconds`. Where the standard library can say the unit, let it: `@timeout to_timeout(minute: 5)`.
- **Name magic numbers** with module attributes rather than explaining them in comments.

## 19. Conventions adopted

The defaults Taiichi has settled. Diverge only with a comment saying why.

1. **`mix format`, and `mix precommit` before every commit.** It compiles with `--warnings-as-errors`, so the type checker's findings gate a change.
2. **Glossary terms in every name.** Words under a term's _Avoid_ list stay out of modules, functions, fields, and atoms.
3. **Ecto schemas are the domain model; only contexts and `Runs.Persistence` call `Repo`.** `TaiichiWeb` calls contexts, never `Repo`.
4. **A Run changes only through its process.** `Taiichi.Runs` is the only module that calls `Runs.Server`. Reads go straight to the database. An Operation's token and draft are the exceptions (section 4).
5. **Processes are named through `Taiichi.Runs.Registry`**, never through atoms.
6. **Atoms for closed sets, never built from input.** `Ecto.Enum` for columns; comparisons with known strings to parse input.
7. **`{:error, reason}`, with an atom or tagged tuple, for failures a caller can handle**; raise for programmer errors; rescue only at a boundary that must survive, with a comment.
8. **Reasons become sentences where they are shown**: in the LiveView, or in a provider's `describe_failure/1`.
9. **A constraint violation becomes a changeset error**, through `unique_constraint/3` and Ecto's default index names.
10. **Every write of a Run is one transaction, persisted before anyone is told.** No Git, `claude`, or Slack call inside a transaction.
11. **The application's children are the startup order.** Clean-up that must come first runs in `start/2`.
12. **A Run's process is `:transient` under `Taiichi.Runs.Supervisor`**, and the rebuild reruns whenever that supervisor restarts.
13. **Operating system programs run with argument lists, empty input, a limit, and a way to end everything they started.**
14. **Each provider is a behaviour, chosen by a literal module**, behind its context.
15. **LiveViews subscribe before they load, and reload on `:run_changed`.**
16. **Responses to Agents are built by hand**, never by deriving `JSON.Encoder` on schemas.
17. **Slack is called through Req with `retry: false` and `redirect: false`**, and tested through `Req.Test`.
18. **Structs that hold a token derive `Inspect` without it.** Secrets never reach a log or an Agent's environment.
19. **Database tests are not async; pure tests are.** Tests that start Runs stop their processes `on_exit`; `assert_receive` instead of sleeping.
20. **A behaviour is faked in tests by a module that implements it**, such as `Taiichi.FakeInference`.
21. **Public modules have a `@moduledoc`**, and comments follow [`prose.md`](prose.md).

## 20. Open questions

Points this repository hasn't decided. Decide, record the answer in section 19, and delete the entry.

1. **One error type.** Errors are bare atoms and tagged tuples today. A `Taiichi.Error` struct with a code and a message would let one function render any of them. Recommendation: keep atoms while the LiveViews are the only callers that render errors.
2. **Mox.** `FakeInference` is hand-written, which suits a provider that streams events. Mox would check a fake against the behaviour's callbacks and verify expected calls. Recommendation: no Mox until a second provider is faked.
3. **CI and `mix test --warnings-as-errors`.** There is no CI, and `mix precommit` compiles with `--warnings-as-errors` but doesn't run the tests that way. Recommendation: add the flag to the `precommit` alias.
4. **Credo.** Credo is the established linter, and its strict mode flags readability and design smells the type checker doesn't. Recommendation: try it once on the tree before deciding.
5. **Dialyzer.** It checks typespecs, which the compiler ignores, and is slow on this machine. Recommendation: no Dialyzer for now.
6. **How many `@spec`s.** Behaviours and `Definition` have them; most context functions and every schema lack them, including `@type t`. Recommendation: add `@type t` to schemas that other specs need, and specs on context functions as they change.
7. **`Repo.transact/2` or `Ecto.Multi`.** Ecto soft-deprecated `Repo.transaction/2`, which `Runs.Persistence` and others still call with a `Multi`. Recommendation: move to `Repo.transact/2` when that code next changes, keeping `Multi` only where its steps are built at runtime.
8. **SQLite pragmas.** The adapter's defaults apply, including `DEFERRED` transactions, which can fail with `SQLITE_BUSY` when a transaction that read first tries to write. Recommendation: set `default_transaction_mode: :immediate` and the other pragmas explicitly, so the configuration says what Taiichi relies on.
9. **Logger metadata.** No process sets `Logger.metadata/1`; messages carry IDs in their text. Recommendation: set `run_id` in a Run's process when the log grows hard to follow.
10. **Random test data.** Tests use fixed values. Recommendation: leave them fixed until a bug slips past one.
11. **`JSON` or Jason.** Phoenix is configured with Jason, `ClaudeCode` uses the standard library's `JSON`, and `Runs.Activity` uses Jason to pretty-print a tool call's input, which `JSON` can't. Recommendation: `JSON` for new code, Jason where pretty-printing is needed.
12. **Gettext.** Only Phoenix's generated components call `gettext/1`; Taiichi's own copy is plain English. Recommendation: leave it plain until translation is a goal.

---

## Appendix: Reading list

- [Naming conventions](https://hexdocs.pm/elixir/naming-conventions.html): the Elixir team's short page; read it once.
- The anti-pattern guides for [code](https://hexdocs.pm/elixir/code-anti-patterns.html), [design](https://hexdocs.pm/elixir/design-anti-patterns.html), [processes](https://hexdocs.pm/elixir/process-anti-patterns.html), and [macros](https://hexdocs.pm/elixir/macro-anti-patterns.html): each entry has a problem, an example, and a refactoring.
- [Gradual set-theoretic types](https://hexdocs.pm/elixir/gradual-set-theoretic-types.html): what the compiler checks and where it's going.
- [Writing documentation](https://hexdocs.pm/elixir/writing-documentation.html): `@moduledoc`, `@doc`, doctests, and linking.
- [`GenServer`](https://hexdocs.pm/elixir/GenServer.html), [`Supervisor`](https://hexdocs.pm/elixir/Supervisor.html), [`DynamicSupervisor`](https://hexdocs.pm/elixir/DynamicSupervisor.html), [`Registry`](https://hexdocs.pm/elixir/Registry.html), and Erlang's [`gen_statem`](https://www.erlang.org/doc/apps/stdlib/gen_statem.html): the OTP reference.
- [To spawn, or not to spawn?](https://www.theerlangelist.com/article/spawn_or_not) by Saša Jurić: processes for runtime concerns, modules for thought concerns.
- [Good and bad Elixir](https://keathley.io/blog/good-and-bad-elixir.html) by Chris Keathley: opinions on `with`, pipes, and errors from long production use.
- [Mocks and explicit contracts](https://dashbit.co/blog/mocks-and-explicit-contracts) by José Valim: why a fake implements a behaviour.
- [The Elixir style guide](https://github.com/christopheradams/elixir_style_guide): community conventions beyond what the formatter enforces.
- [`Ecto.Repo`](https://hexdocs.pm/ecto/Ecto.Repo.html), [`Ecto.Changeset`](https://hexdocs.pm/ecto/Ecto.Changeset.html), and [`Ecto.Multi`](https://hexdocs.pm/ecto/Ecto.Multi.html): transactions and constraints.
- [`Ecto.Adapters.SQLite3`](https://hexdocs.pm/ecto_sqlite3/Ecto.Adapters.SQLite3.html): every pragma, and the limitations section.
- [`Phoenix.LiveView`](https://hexdocs.pm/phoenix_live_view/Phoenix.LiveView.html) and [`Phoenix.PubSub`](https://hexdocs.pm/phoenix_pubsub/Phoenix.PubSub.html): pages and the messages that update them.
- [Req](https://hexdocs.pm/req/Req.html) and [`Req.Test`](https://hexdocs.pm/req/Req.Test.html): the Slack client and its stubs.
- [erlexec](https://hexdocs.pm/erlexec/): running and ending operating system processes.
- [`ExUnit.Case`](https://hexdocs.pm/ex_unit/ExUnit.Case.html): tags, async, and `tmp_dir`.
