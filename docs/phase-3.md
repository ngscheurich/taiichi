# Phase 3

Phase 3 adds three providers: Shortcut for the Task **Dimension**, GitHub for the Forge **Dimension**, and microsandbox for the Sandbox **Dimension**. Like Phases 1 and 2, it is prototyping: these decisions are a starting point, not a contract; change them in code when building shows a better path. Terms are defined in [GLOSSARY.md](../GLOSSARY.md). Where this document is silent, [phase-1.md](./phase-1.md) and [phase-2.md](./phase-2.md) still hold.

Plannotator, web notifications, webhooks, and Telegram are deferred. [CONCEPT.md](./CONCEPT.md) lists them under Phase 3; this document does not.

## Goal

A **Task** from Shortcut runs through a **Factory** whose **Agents** work in a sandbox. Taiichi writes progress back to the story and opens a pull request on GitHub when the **Run** completes:

```yaml
routing:
  start: plan

  stations:
    plan:
      description: Put together an implementation approach
      agent: planner
      artifact: required
      inspection: required
      next: implement

    implement:
      description: Write the code and tests
      agent: builder
      artifact: required
      next: review

    review:
      description: Review the changes locally
      next:
        approved: done
        rejected: implement

    done:
      description: The change is finished

agents:
  planner:
    description: Reads the Task and writes an implementation plan
    prompt: Write a step-by-step plan. Do not change any files.
    model: claude-opus-5-5
    tools: [read_repo]

  builder:
    description: Implements the plan, including code and tests
    prompt: Implement the plan. Keep the tests passing.
    model: claude-sonnet-5-5
    tools: [read_repo, write_repo, "Bash(mix test *)"]

forge:
  pull_request: on_completion

sandbox:
  policy: allowlist
  allow: [hex.pm, repo.hex.pm]
  image: ghcr.io/example/project:latest
  cpus: 2
  memory: 2G
```

The `forge` section illustrates what this phase adds, and its final keys are settled while building. The `sandbox` section's keys are settled, and are described under [Sandbox](#sandbox).

## Projects

- A **Project** has exactly one Task provider, Local or Shortcut, chosen when it is created. Local is the default.
- A Shortcut **Task** is a story, identified by its integer ID. Its `app_url` is used only for links.
- A Shortcut **Project** is bound to one Shortcut team, and its **Tasks** are that team's stories. Shortcut projects are not used, because [Shortcut has deprecated them](https://www.shortcut.com/help/fields-and-features/projects). The API calls a team a group and identifies it by a UUID.
- A **Project** may set a GitHub owner and repository. The default is the `origin` remote of its `repo_dir`.

## Shortcut

- Taiichi reads a story's name and description, and writes comments and workflow states.
- It posts one comment when a **Run** starts, when each **Operation** completes, and when the **Run** ends. The last one links the pull request, if there is one.
- Each **Station** maps to a Shortcut workflow state, configured per **Project**. A completed **Run** moves its story to a state of the done type. A scrapped **Run** leaves the story's state as it is.
- Shortcut links a pull request to a story by the story ID in its branch name or title. For Shortcut **Tasks** Taiichi uses both: the branch is `taiichi/sc-<story-id>/run-<id>` and the title contains `[sc-<story-id>]`. Local **Tasks** keep Phase 2's `taiichi/run-<id>`. Taiichi does not use `external_links`.
- Linking needs [Shortcut's GitHub integration](https://www.shortcut.com/help/integrations/github) installed for the repository. Event Handlers set up in that integration also move stories, so they can compete with Taiichi's own changes.
- The API token goes in the `Shortcut-Token` header and needs read and write access. The API allows 200 requests per minute, then answers 429.

## GitHub

- The client calls GitHub's REST API with `Req`.
- One **Factory** setting says when Taiichi pushes the **Run**'s branch and opens its pull request: `on_completion` (the default), `on_operation`, or `off`, which leaves the branch local. Each **Factory Version** captures it.
- A **Run** has at most one pull request. With `on_operation`, the first completed **Operation** opens it and later ones push to it.
- Taiichi never merges.

## Credentials

- The Shortcut and GitHub tokens come from environment variables read at boot, and are never stored in the database.
- Both are removed from an **Agent**'s environment, as the Slack webhook URL already is.
- A sandboxed `claude` signs in with a token that the person running Taiichi creates with `claude setup-token`, or with an Anthropic API key if they choose that instead. Either comes from an environment variable, which is `CLAUDE_CODE_OAUTH_TOKEN` for the first, and reaches the sandbox as a secret. Taiichi has no Claude login of its own.
- Taiichi uses one of the two, shows which, and never switches by itself, because the choice decides who is billed.

## Sandbox

- The Sandbox provider is microsandbox, driven through its `msb` command. See [ADR 0001](./adrs/0001-drive-msb-through-its-cli.md).
- A **Factory** opts in with a `sandbox` section, which covers every **Agent** in the **Run**. Without one, **Agents** run as in Phase 2.
- The section uses the names from [sbx](https://github.com/ngscheurich/sbx): `policy` (`public`, `allowlist`, or `none`), `allow`, and `host_ports`. sbx is prior art: Taiichi ports what it needs to Elixir and does not require the program.
- `claude` runs inside the sandbox, so the boundary covers all of its tools. The host's `claude` program is mounted read-only, so the image needs the same C library as the host: Debian's works for a Linux host with glibc, and Alpine's does not.
- The section requires `image`, `cpus`, `memory`, and `policy`, so the network an **Agent** gets is always written down. The image provides Git and the **Project**'s tools.
- `secrets` maps the name a secret has in the guest to a host environment variable, `from_env`, and the hosts that may receive its value, `allow`. The guest sees only a placeholder. `msb` stores the variable's name, not its value, and reads the value at each start.
- Each **Run** gets one sandbox, created when the **Run** starts, kept across its **Operations**, and removed when the **Run** completes or is scrapped.
- The **Run** works in its own clone of the repository, on the sandbox's disk. The clone holds only the **Run**'s branch and its history. Commits there carry the name and email address that Git uses in the repository, as in Phase 2, so an **Agent** can read both. Neither the repository nor a worktree is mounted, so an **Agent** cannot see other branches or the repository's configuration.
- Taiichi never runs Git on the host in a directory that an **Agent** can write to. After each **Operation** it commits inside the sandbox, exports the new commits as a Git bundle, and fetches only the **Run**'s branch from it into the repository. The fetch checks every object and refuses rewritten history. A refused import is an **Andon**. See [ADR 0002](./adrs/0002-import-sandboxed-work-as-git-bundles.md).
- Diffs, and the repository's rules for **Agents**, are read from the imported commits.
- An **Agent** may commit in its clone. The repository's hooks run there only if something in the sandbox sets them up, and commits are not signed with the user's key.
- At a **Station** that a person performs, Taiichi checks the branch out in a worktree on the host, with hooks turned off for its own Git commands. The person's commits go back to the sandbox as a bundle.
- The sandbox does not protect the host from an **Agent**'s code that a person then runs there, such as the **Project**'s tests.
- A **Project**'s setup command ([#22](https://github.com/ngscheurich/taiichi/issues/22)) runs inside the sandbox.
- Taiichi always allows Anthropic's API and its own MCP endpoint, so a **Factory** lists only what the **Project** needs. `policy: none` allows nothing but those two.
- Taiichi restarts the sandbox before each **Agent** starts and after it ends, however it ends. This ends whatever the **Agent** left running, also when Taiichi itself was killed meanwhile, and keeps the files and Claude's session.
- Commands run with `msb exec --stream`, which carries stdin and stdout without a terminal. Phase 2 writes an **Agent**'s input to stdin, so `--no-stdin` cannot be used for `claude`.
- `msb exec` exits with the guest command's exit code. Killing `msb exec` ends the guest command without passing it the signal, but a process that the command detached with `setsid` keeps running until the sandbox stops.

## Spikes

A spike on 2026-12-29 ran Claude Code 2.1.358 in a sandbox with msb 0.8.7 on Linux, in a throwaway repository. A scripted model and a stub MCP server stood in for Anthropic and Taiichi.

- `claude` ran with nearly the arguments that Phase 2 gives it, streamed its activity, edited files, and called `submit_artifact` on the host.
- With an allowlist and TLS interception on, `claude` reached Anthropic's API, which refused the fake token. An allowed HTTPS host failed until `--tls-intercept` was set, and a host that was not allowed did not resolve.
- The guest reached a server on the host's `127.0.0.1` through `host.microsandbox.internal`, only on the allowed port.
- A session resumed after the sandbox was stopped and started.
- A guest with 512 MB of memory was enough for this short session.
- A secret appeared in the guest only as a placeholder.

A check on 2026-12-30 used a real token from `claude setup-token`, with the same versions of Claude Code and msb. It passed.

- With `CLAUDE_CODE_OAUTH_TOKEN` as a secret for `api.anthropic.com`, and only that host allowed, `claude -p` answered a short prompt. The guest had no other credential, so `msb` swapped the placeholder for the real value.
- No part of the token was found in the guest's environment or in the files it had written, in the output of `msb inspect`, or in the files that `msb` keeps on the host.
- With the public network allowed, `claude` contacted `api.anthropic.com` and `http-intake.logs.us5.datadoghq.com`. With `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` it contacted only `api.anthropic.com`, which is the one host that Taiichi must always allow for Claude.
- A request that carried the placeholder to a host outside the secret's list got a 403, and the same request without it got a 200.

A second spike tried the first design for Git, which mounted a host worktree in the sandbox and committed on the host. It did not hold.

- A second Git repository inside the worktree was a way out of the sandbox. The spike created it directly, but a guest can write the same files. Once it was committed, `git add`, `git status`, and `git diff` on the host ran a program named in that repository's own configuration. No Git setting that was tried stopped every case.
- By default a guest's executable bits did not reach the host's files, and its symlinks became regular files there.

A third spike, on 2026-12-30, ran the current design with a real sandbox.

- Commits went out as a bundle and a person's commits came back in. Executable bits and symlinks survived.
- The guest saw only the **Run**'s branch, and not a password in the repository's configuration.
- A nested repository that the guest created did nothing on the host. A changed hook ran on the host in a worktree checked out from the branch, but not with `core.hooksPath=/dev/null`.
- A bundle could not move another branch. Rewritten history, a tree containing `.git`, and random data were all refused.

A smoke test on 2026-12-31 ran the goal **Factory**'s `plan` and `implement` **Stations** with the real `claude` 2.1.358, a real token, and `policy: none`, on a small JavaScript project in a `node:22` sandbox with 768 MB of memory.

- Both **Agents** submitted their **Artifacts**, the builder ran the project's tests, and its commit reached the **Run**'s branch. Activity, cost, and session were recorded.
- The guest used at most 156 MB, sampled about once a second and without the page cache. The project's tests are tiny, so a larger **Project** needs what its own tests need on top of that.
- A session continued after changes were requested, and after Stop and a retry. Stop ended `claude` and a process that had been detached with `setsid`.
- No part of the token was found in Taiichi's database, the repository, or the files that `msb` keeps.

The attacks from these spikes are automated tests of Taiichi's own code, each with a control that shows the attack working without the protection. `mix test --only sandbox` runs a **Run**, a restart, and the three network policies in real sandboxes, and needs `msb`, KVM, and the network. `mix precommit` leaves those out.

## To verify

Each check belongs to the issue for the work it affects, and that issue is not done until the check passes.

| Check | When |
| --- | --- |
| The name Shortcut's API gives the done state type. Its spec says "Finished" in one place and `done` in another. | At the start of the Shortcut provider |
| A pull request opened by Taiichi is linked to its story | Once the Shortcut and GitHub providers both work |

## Deferred

- Plannotator, web notifications, webhooks, and Telegram.
- The `gh` command as an alternative GitHub client.
