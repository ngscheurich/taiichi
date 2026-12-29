# Taiichi as a Paseo plugin

> Research note, written 2026-12-27. It asks whether Taiichi could be rebuilt as one or more plugins for [Paseo](https://paseo.sh), and what the platform can and cannot do for Taiichi's domain. By instruction it treats leaving Elixir and rewriting the UI as free: it does not weigh rewrite effort or the loss of OTP.

## How to read this note

Every claim carries one of three marks.

- **[V]** Verified from a primary source, cited beside it.
- **[I]** My inference from verified facts. Nobody has tested it.
- **[N]** Not found, or not checked.

Citations are `path:line` in the Paseo repository at commit `9cb4888d517dfbe53238f9470aab9ee560ccb66f` (committed 2026-12-27, `package.json` version `0.22.4`). Three files are cited often and are shortened:

- `REF:n` is `public-docs/reference/plugins.md:n`, served at <https://paseo.sh/docs/reference/plugins>. I fetched the live page and confirmed that it contains the same hook names, `server.dataDir`, `registerWorktreeManager`, and the 2027-04-30 deprecation date as the file.
- `SDK:n` is `public-docs/reference/sdk.md:n`, served at <https://paseo.sh/docs/reference/sdk>.
- `QS:n` is `public-docs/plugins/index.md:n`, served at <https://paseo.sh/docs/plugins>.

Other sources are the plugin registry repository `getpaseo/plugins` at `9b6179efc38e02c33927ecd6f98720c600fe921b`, and three third-party plugins named where they are used. Nothing from any clone was run or installed.

## Summary

1. **A plugin can carry all of Phase 2.** [I] The pieces exist: a daemon-side Node process with full machine access, an SDK that creates worktrees and agents and reads their timelines, per-agent tools defined in the plugin, permission and turn hooks, full pages and workspace tabs in every client, and notifications that open a plugin page on tap. [V] (REF:13-31) No Phase 2 item is impossible. Several are awkward, and they are listed under [Phase 2 mapping](#phase-2-requirement-mapping).
2. **Somebody has already built this shape.** [V] The registry lists `maya8237/workflows`, a third-party plugin with a graph editor, runs, agents per step, worktrees, an approval hold before a push, schedules, and run history. Paseo's own repository also ships `@getpaseo/workflows`, a "durable, subject-keyed workflow state machine" library with `agent`, `gate`, `sleep`, `integration`, and `wait_workflow` steps, routed by named outcomes with loop limits (`packages/workflows/package.json:4`, `packages/workflows/src/ir.ts:150-200`). [I] Taiichi's state machine is not new ground on this platform, which lowers technical risk and raises the question of what Taiichi adds.
3. **The engine must own its own durability. Paseo gives it none.** [V] Hook delivery is "Live, best effort; no replay, persistence, or automatic retry" (REF:2441). A crashed plugin subprocess is not restarted unless the plugin is marked required, in which case the whole daemon stops (`packages/server/src/server/plugins/index.ts:225-229`, REF:6015-6016). Daemon restart does not resume agents by default (`docs/agent-lifecycle.md:7`). [I] The plugin needs its own database and a reconcile pass on every start, the same job `Runs.rebuild_runs` does today.
4. **The plugin API is about four months old and moves every few days.** [V] Plugins arrived as "experimental trusted local plugins" in 0.5.0 on 2026-08-23, broke in 0.8.0 on 2026-09-10 with a migration guide, and had every hook renamed in 0.14 with the old names kept until 2027-04-30 (`CHANGELOG.md:2721-2725`, `CHANGELOG.md:2480-2484`, REF:2456-2473). The API Taiichi most needs for storage, `server.dataDir`, is marked "Unreleased API" at this commit (REF:1363-1364). One person holds product authority and wrote most of the code (`CONTRIBUTING.md:13`; GitHub contributor counts below).
5. **The outward-facing extension points are the real gap.** [V] A plugin cannot add HTTP routes to the daemon, CLI subcommands, or tools on Paseo's external MCP server: the server context has no such registration (`packages/plugin/src/server/contracts.ts:62-116`), and the external MCP server "never exposes ... plugin tools" (`public-docs/mcp.md:89`). [I] CONCEPT.md's Hackable principle needs either a listener the plugin opens itself, or Paseo Hub for inbound events.

My read: the approach is viable and would delete much of what Phase 2 builds (process supervision, the Inference provider, the MCP endpoint, tokens, live Activity streaming, auth, remote access, a phone client). What it costs is a dependency on a young, fast-moving, single-maintainer API, a data model that cannot be made transactional with Paseo's, and a UI limited to React Native primitives.

## What Paseo is

- [V] One daemon per machine runs coding agents. Desktop, mobile, browser, and CLI clients connect to it (`public-docs/server/running-the-daemon.md:10`).
- [V] Its hierarchy is Project, then Workspace, then Agent session. A Project is "a registered git repository or directory on a daemon host". A Workspace "points to one working directory" and holds agent sessions, terminals, and diffs (`public-docs/workspaces.md:11-17`).
- [V] The daemon stores agents, workspaces, timelines, message queues, access control, and MCP tokens in `$PASEO_HOME/paseo.db` through `node:sqlite`, in WAL mode, with migrations run in one startup transaction (`docs/data-model.md:15-19`). Settings live in `$PASEO_HOME/config.json` (`docs/data-model.md:37-39`).
- [V] The daemon and CLI need Node.js 22.16.0 or later (`package.json:182-184`).
- [V] A plugin is "a TypeScript project installed into one Paseo daemon" with an optional client entry (`index.client.tsx`, runs in every connected app, phones included) and an optional server entry (`index.server.ts`, runs in a daemon subprocess) (QS:11-28, REF:155-163).
- [V] "Plugin code is trusted and unsandboxed." Server code has "access to the daemon machine, including its files, processes, credentials, and network" (REF:31).

## 1. Term-by-term mapping

| Taiichi term | Paseo primitive that carries it | What the plugin builds | Conflict |
| --- | --- | --- | --- |
| **Factory** | None. [V] No daemon concept of a state machine over agents. | Storage, parser, validation. [I] | `@getpaseo/workflows` and the third-party Workflows plugin occupy the same idea under the word the glossary avoids. |
| **Routing** | None. | Same parser as today, ported. [I] | `@getpaseo/workflows` has its own YAML with `on:` outcome routes (`packages/workflows/README.md`), not Taiichi's `next:`. |
| **Factory Version** | None. | An append-only table in the plugin's database. [I] | Plugin settings documents keep one revision, not a history (REF:3788-3794), so they do not fit. |
| **Station** | None. | Plugin data. | None. |
| **Disposition** | None in the daemon. Closest: `outputSchema` on an agent, or an agent tool with an enum input (SDK:63, REF:2083-2099). [V] | The choice UI for a person, and a tool for an **Agent** when issue #11 lands. [I] | None. |
| **Rework** | None. | Derived by the plugin, as today. | None. |
| **Final Station** | None. | Plugin logic. | None. |
| **Run** | A Workspace backed by a worktree fits one **Run**: one directory, one branch, several agent sessions (`public-docs/workspaces.md:11-28`). [V] | The **Run** record, its status, and its link to the Workspace ID. [I] Workspace `metadata` can hold the **Run** ID (REF:1602-1620). [V] | Paseo's glossary forbids "Run" and "Task" as names for an agent session (`docs/glossary.md:13`). It does not use them for anything else, so the words are free. [I] |
| **Scrapped** | Workspace archive, with `force` to discard uncommitted work (SDK:394-396). [V] | The status and who scrapped it. | Archive blocks on uncommitted changes and on plugin warnings unless forced (`public-docs/worktrees.md:349-355`). [V] |
| **Operation** | For an **Agent**, one Paseo agent session per **Operation**, inside the **Run**'s Workspace. [I] A fresh session per **Rework** falls out of creating a new agent. | The **Operation** record, and for a person, everything. | A Paseo agent session outlives an **Operation** unless archived. A person can also type into it from any client, outside Taiichi's control (REF:2959). [V] |
| **Artifact** | None. A plugin timeline row can show one inside the agent's chat, at most 64 KiB (REF:3407-3440). [V] | Storage, drafts, history, the `submit_artifact` tool. | None. |
| **Operator** | Paseo accounts exist: `context.account` in an RPC is `{ id, service, label, permissions, metadata }` (REF:5517-5521). [V] | The record on each **Operation**. | Taiichi is single-user. Paseo's Owner and Collaborator roles are more than it needs (`public-docs/server/access-and-permissions.md:71-90`). |
| **Agent** | An agent session's configuration: `provider`, `modeId`, `systemPrompt`, `mcpServers`, `toolPolicy`, provider `options` (SDK:69-80). [V] Paseo also has saved "agent profiles" (`public-docs/orchestration.md`, "Pick settings once"). | The mapping from a **Factory**'s `agents` section to that configuration. | Name clash. In Paseo, "Agent" means one running session. In Taiichi it means a definition in a **Factory**. Every screen that mixes both must say which. |
| **Activity** | The agent timeline: `assistant_message`, `tool_call`, `reasoning`, `user_message`, `todo`, `error` items, plus `permission_requested` and `permission_resolved` stream events (`packages/protocol/src/agent-types.ts:381-548`). [V] Paseo stores it (`docs/data-model.md:15`). | Nothing, if `<AgentChat>` shows it (REF:2914-2975). A projection per **Operation** if Taiichi wants its own list. [I] | Whether a denial made by tool policy appears in the timeline. [N] |
| **Andon** | None. `agent.turn.after` reports `failed` and `canceled` (REF:1586-1589). [V] Paseo has its own "attention" state with reasons `finished`, `error`, and `permission` (SDK:104-129). | The **Andon** record, cause, and the retry, take over, and scrap actions. | Paseo's attention is per agent session and clears when a person looks at the chat. An **Andon** is per **Run** and clears only on a decision. They will disagree unless the plugin keeps its own. [I] |
| **Inspection** | None. | The hold, drafts, feedback, the diff, and the five decisions. | Paseo has its own diff view and review comments per Workspace (`docs/architecture.md:32-33`). A person may inspect there instead, where Taiichi cannot see the decision. [I] |
| **Notification** | `server.notifications.send()` reaches desktop, web, and mobile push, with a tap target (REF:1395-1443). [V] | Which events notify. Slack, if still wanted, is an HTTP call from the plugin. [I] | Paseo already notifies when an agent finishes, fails, or asks permission (SDK:106). Two systems will notify about one event unless the **Agent**'s sessions are background agents, which "raise no attention" (SDK:127). [V] |
| **Project** | Paseo Project: a registered directory (SDK:318-326). [V] | The default **Factory** and the **Task** directory, keyed by Paseo `projectId`. [I] `repo_dir` disappears: the Paseo Project is the checkout. | Paseo Projects carry no plugin `metadata`. The SDK documents it only for agents and workspaces (REF:1604). [V] The glossary's _Avoid_ list for **Project** names "Repo" and "workspace", and Paseo's Project is exactly a repository root. |
| **Task** | None. Paseo's glossary forbids the word for agent sessions and offers nothing else (`docs/glossary.md:13`). | Everything, as today. The Local Task provider's Markdown files port directly, since server code has the filesystem. [I] | Paseo Hub triggers and several registry plugins treat a GitHub or Linear issue as the unit of work. Taiichi's **Task** stays a separate idea. |

The structural conflict is in the middle rows. Paseo's tree is Project, Workspace, Agent session. Taiichi's is **Project**, **Task**, **Run**, **Operation**. [I] They line up as Project to **Project**, Workspace to **Run**, and Agent session to an **Agent**'s **Operation**, with **Task** and the person-performed **Operation** having no Paseo counterpart. Nothing forces the alignment. A plugin cannot hide Paseo's sidebar tree, so a person sees both trees unless the plugin replaces the sidebar with a custom view (`public-docs/plugins/sidebar-views.md`). [V] Background workspaces hide a **Run**'s Workspace from the default sidebar (`public-docs/sdk/agents-and-workspaces.md:57`). [V]

## 2. Phase 2 requirement mapping

"Awkward" means it works with a known cost. Nothing below is marked impossible.

### Factories

| Requirement | Plugin answer |
| --- | --- |
| `agents` section, `agent`, `inspection`, validation errors | Plugin code. No platform involvement. [I] |
| `model` passes through to the Inference provider | [V] `config.provider` is a required `provider/model` string, such as `claude/claude-sonnet-5` (SDK:73, `public-docs/sdk/agents-and-workspaces.md:68-72`). [I] The **Factory** must name a provider as well as a model, or the plugin must pick one. Paseo lists installed providers and models through `paseo.providers` (SDK:569). |
| `tools` abstract names mapped per provider | [V] Provider options are "an opaque `Record<string, unknown>`"; Claude, Codex, and OpenCode validate them strictly (SDK:674). For Claude Code: `allowedTools`, `disallowedTools`, and `settings.permissions` with `allow`, `ask`, and `deny` rule lists (SDK:789-795). For OpenCode: a `permission` map with shell patterns such as `"git diff*": "allow"` (SDK:815-826). [I] The mapping table moves into the plugin unchanged and gains a column per provider. |
| `Bash(mix test *)` escape hatch | [V] Claude's `allowedTools` is `z.array(z.string())`, passed to the Claude Agent SDK (`packages/server/src/server/agent/providers/claude/options.ts:45-52`). A `toolPolicy` grant of kind `tool` is appended to `allowedTools` by name, verbatim (`options.ts:96-108`). [I] A rule string such as `Bash(mix test *)` therefore reaches Claude Code intact. Paseo's own `toolPolicy` matches only whole tool names (SDK:96-102), so the rule must go through provider options. Not tested. |

### Projects and worktrees

| Requirement | Plugin answer |
| --- | --- |
| `repo_dir` on a **Project** | A Paseo Project already is a directory (SDK:324). [V] |
| A worktree per **Run**, on branch `taiichi/run-<id>` | [V] `paseo.workspaces.create({ source: { kind: "worktree", cwd, action: "branch-off", refName, branchName } })` (`public-docs/sdk/agents-and-workspaces.md:38-51`). Paseo places it under `$PASEO_HOME/worktrees/` by default; `worktree.create.before` can move it (`public-docs/worktrees.md:15-34`). |
| From `repo_dir`'s current `HEAD` | Awkward. [V] "Paseo resolves unqualified branch names such as `main` against remote tracking refs before `refs/heads/main`" (`public-docs/worktrees.md`, "Create a worktree-backed workspace"). [N] Whether `refName` accepts a commit SHA. [I] If not, the plugin runs `git worktree add` itself and opens the result as an existing-worktree Workspace. |
| Worktree removed and branch kept when the **Run** ends | [V] Archiving a Workspace removes a worktree Paseo created, once no active Workspace uses it (`public-docs/worktrees.md:349-355`). [N] Whether the built-in removal keeps the branch. The worktree-manager contract saves `refs/paseo/kept-commits/<sha>` before removal (REF:938-939), which suggests commits survive, but I did not confirm the branch does. |
| `starting` status, crash cleanup on boot | Plugin logic over its own database. [I] `workspaces.list` and workspace `metadata` let it find worktrees whose **Run** is gone (SDK:356, REF:1602-1620). |
| Commit everything when an **Operation** completes | [V] Server code can run Git: `execCommand` from `@getpaseo/plugin/server` takes an abort `signal` (REF:859-880). [I] The five-minute limit, the branch check, and cancel on scrap port as plugin code. |
| Hooks and signing run, but nothing answers a prompt | Same as today: the plugin's `git` child has no terminal. [I] |
| A person-run **Station** shows the worktree path | [V] `useWorkspace(workspaceId, ...)` gives `directory` (QS:171-175). [I] Better than today: the person can open a terminal, the file explorer, or the diff in that Workspace from the same app. |

### Agents at work

| Requirement | Plugin answer |
| --- | --- |
| The **Agent** starts when the **Run** arrives | `workspace.agents.create({ config, prompt, labels, metadata })` (`public-docs/sdk/agents-and-workspaces.md:63-78`). [V] |
| No limit on concurrent **Agents** | [N] I found no daemon limit on agent count and did not look for one in source. |
| Input: description, prompt, **Station** description, tool rules, repository rules, **Task**, earlier **Artifacts** | [V] `config.systemPrompt` is "Additional system or developer instructions" (SDK:78); `prompt` is the first message. `agent.open.before` can add `appendSystemPrompt` on every launch (REF:1959-1968). [N] Whether Paseo's Claude provider already loads `CLAUDE.md` and `AGENTS.md` from the working directory. If it does, Taiichi's own reading of them would double them. |
| An `@path` stays as written | [N] Not checked whether the provider expands `@path` in a prompt sent through the SDK. |
| `submit_artifact` on Taiichi's MCP endpoint, with a token per **Operation** | Easier than today. [V] `defineAgentTool({ name, description, input, execute })` runs `execute` in the plugin process with the calling agent's identity in `context.agent`; "Only that agent sees them" (REF:2021-2120). The tool is attached in `agent.open.before`, chosen by label, metadata, or agent ID (REF:2065-2073). [I] No endpoint, no token, no HTTP. The agent's `metadata` names the **Operation**. Names must match `/^[a-z][a-z0-9_]*$/`, so `submit_artifact` is valid (REF:2122). |
| A **Rework** **Operation** starts a fresh session | Create a new agent. [I] |
| Calls outside `tools` are denied, not prompted, and show as **Activity** | Two routes. (a) [V] `toolPolicy: { preapproved, unmatched: "deny", denyMessage }` "refuses every other tool and question" without a person (SDK:84-100). A request the policy answers "never reaches" the permission hook (REF:2283), so the plugin does not see the denial through hooks. [N] Whether it appears in the timeline. (b) [V] Leave `unmatched` at `"ask"` and return `{ type: "deny", message }` from `agent.permission.before`, which receives every request before a person does (REF:2279-2299). [I] Route (b) lets the plugin record each denial itself. Its cost is the next row. |
| Denial must hold even if Taiichi is down | Awkward. [V] Decision hooks "fail open": if the handler throws, or takes more than 30 seconds, "Paseo ... ignores every decision that plugin made ... and continues", which here means the request goes to a person. Only for a required plugin does the failure count as `deny` (REF:1526). A required plugin that exits takes the daemon down with it (REF:6015-6016). [I] Route (a) has no such exposure and is the safer default. |
| The plugin's own tool under `unmatched: "deny"` | [N] Whether `submit_artifact` must be listed in `preapproved`, and under which MCP server name. "Attached tools obey the same gates as Paseo tools" (REF:2118-2120) does not settle it. This belongs in the spike. |
| **Operator** recorded; the **Run** records who started it | [V] `context.account` identifies the caller of an RPC (REF:5520). Work done through `server.paseo` runs as the `plugin:<id>` service account "and never stamps human chat attribution" (REF:5523). |

### Inspection

| Requirement | Plugin answer |
| --- | --- |
| The **Operation** stays open when the **Agent** finishes | Plugin state, set on `agent.turn.after` with `outcome.kind === "completed"` (REF:2236-2238). [V] |
| Draft **Artifact** and the worktree's diff as plain text | [I] An RPC runs `git diff` on the daemon and returns text. [V] RPC values may be up to 100 MiB less framing (REF:5640), far above the 200,000-byte cut. The UI SDK exports no diff component (`packages/plugin/src/client/ui.ts`, full export list read). `<Markdown>` renders fenced code blocks with the host's presentation (REF:2885). [N] Whether a `diff` fence is highlighted. |
| Approve; edit and approve; take over; scrap | Plugin RPCs and a page. [I] |
| Request changes resumes the session in the same **Operation** | [V] `agent.send(text)` or `agent.run(text)` on the same agent ID (SDK:212, SDK:225). After a daemon restart, a prompt reopens the provider session with `reason: "resume"` (REF:1506, REF:1936). |
| A decision from a stale page is refused; so is approval after the worktree changed | Plugin logic: the RPC carries the draft number and a hash of the diff. [I] Plugin settings documents use the same pattern, a `revision` that rejects a stale save (REF:3783-3786). |
| Each draft and each piece of feedback is kept | Plugin database. [I] |

### Andon

| Trigger | Plugin answer |
| --- | --- |
| The **Agent** exits with an error | [V] `agent.turn.after` with `outcome: { kind: "failed", error: { message, code? } }` (REF:1586-1589). Paseo's own rule: "Turn completion comes from `turn_completed`, `turn_failed`, or `turn_canceled`. Do not infer turn completion from an `agent_update` transition to `idle`" (`public-docs/sdk/providers-and-events.md:216`). |
| It finishes without a required **Artifact** | Plugin check on `completed`. [I] |
| It cannot start | [V] "a rejected first prompt is a turn error on that agent, never a creation failure" (`docs/architecture.md:21`). [I] So both a rejected `create` and a first `turn_failed` must raise an **Andon**. |
| Taiichi restarted while it was working | See [Process model](#4-process-model). The plugin must reconcile. |
| A person presses **Stop** | [V] `agent.cancel()` "Stops the running turn" (SDK:213); the hook then reports `canceled` with a `reason` (REF:1589). [I] **Stop** pressed in Paseo's own chat, outside the plugin's page, produces the same event, so the plugin cannot tell who pressed it unless it pressed it itself. |
| Retry, resuming the session | `agent.send(note)`. [V] |
| Retry fresh, same worktree | A new agent in the same Workspace. [I] |
| Hitting a usage limit | [N] Whether `error.code` distinguishes it. Paseo reads quotas through `paseo.usage` and usage-source plugins (SDK:585-587). A third-party plugin matches the error text instead (REF:2261). |

### Engine

| Requirement | Plugin answer |
| --- | --- |
| Each **Agent** is a supervised OS process; children die with it | Paseo's job now. [V] Interrupt "resolves only when the prior foreground turn can no longer run" (`docs/agent-lifecycle.md:9`). Work an agent leaves running is listed and can be stopped: `agent.backgroundWork.list()` and `.stop(item)` (SDK:231-233). [I] The erlexec process group, the environment mark, and the 20-second wait all go away, replaced by trust in Paseo's handling. [N] I did not verify how thoroughly Paseo reaps a provider's grandchildren. |
| Resume interrupted **Agents** on boot, at most twice | Plugin logic, counted in its own database. [V] Paseo's own `agents.resumeOnStartup` is off by default and "best-effort (a crash ... can lose or repeat a turn)" (`docs/agent-lifecycle.md:7`). [I] Leave it off and let the plugin decide. |
| Session ID, **Activity**, and cost per **Operation** | [V] `agent.runtimeInfo.sessionId` and `agent.lastUsage.totalCostUsd` (`public-docs/sdk/agents-and-workspaces.md:246`); `turn_completed` carries `usage` (`packages/protocol/src/agent-types.ts:498-504`). [I] The Paseo agent ID replaces the session ID as the handle. |
| The **Run** view streams **Activity** live | [V] `<AgentChat agentId composer={false} />` shows the conversation "the way its tab shows it", with streaming and permissions (REF:2914-2962). Or `agent.timeline.subscribe` on the server and a plugin subscription to the page (`public-docs/sdk/providers-and-events.md:168-216`, REF:5527-5611). |

### Providers and screens

| Requirement | Plugin answer |
| --- | --- |
| Inference: Claude Code through `claude -p` | Replaced by Paseo's providers. [V] Paseo drives Claude Code through the Claude Agent SDK (`packages/server/src/server/agent/providers/claude/options.ts:45`) and also ships Codex, OpenCode, Pi, and others (`public-docs/providers/`). A behaviour for other providers, and ACP, come free: a custom ACP provider is configuration or a small plugin (`public-docs/plugins/providers.md:16-21`). |
| Review: Local, in the built-in UI | A plugin page. [I] |
| Notification: Slack by incoming webhook | [I] One `fetch` from server code. [V] The daemon and plugins honor `HTTPS_PROXY` (`docs/architecture.md`, "Outbound networking"). Paseo's native notifications are the better fit: see [Human Operations](#7-human-operations). |
| Screens 1 and 2 | See [UI](#6-ui). |
| Risk: no sandbox | [V] Paseo offers more than Phase 2 has: Claude's `sandbox` options, Codex `sandbox_mode`, and a `wrap` that launches the provider behind a sandbox binary (SDK:749-799, SDK:739-747, REF:1622-1636). [V] Paseo still says "Provider options are not a host boundary" (SDK:703). |

## 3. Persistence

- [V] **Plugin directory.** `server.dataDir` is "your plugin's writable directory on this daemon, `<PASEO_HOME>/plugin-data/<pluginId>`. It exists before the server entry runs. Paseo never deletes it: it survives reload, disable, update, and removal" (REF:1386-1389). It is marked "Unreleased API", together with `async` server entries (REF:1363-1364), and does not appear in `CHANGELOG.md` through 0.22.4. The third-party Workflows plugin builds the same path by hand from `PASEO_HOME` (`maya8237/paseo-workflows` at `860c41b`, `server/run-history.ts:37-38`).
- [V] **Settings documents.** `defineSettings({ id, scope, version, schema, migrate })` gives a Zod-validated JSON document per host or per device, with atomic writes, an opaque `revision` for optimistic locking, and a `migrate(values, fromVersion)` step (REF:3709-3794). "Removing an installation deletes its settings" (REF:3789-3790). They are "ordinary host-side JSON, not a credential vault" (REF:3794). [I] They suit provider settings, not **Runs**.
- [V] **Metadata on Paseo records.** Agents and workspaces carry `metadata: Record<string, JsonValue>`, set at creation or with `setMetadata`, which "survives a daemon restart" and rides on every hook payload (REF:1602-1620). [I] It suits the link from an agent to its **Operation**, not history.
- [V] **Timeline rows.** `timeline.append({ type: "plugin", id, kind, version, data })` stores a row of at most 64 KiB in an agent's history (REF:3407-3440).
- [V] **Tab state.** `tab.state` is "opaque persisted JSON" per panel tab (REF:3873). UI state only.
- **SQLite.** [V] The daemon uses `node:sqlite` for its own database (`docs/data-model.md:15`). Two first-party plugins in the repository use `node:sqlite` from server code, both guarding for a runtime without it (`plugins/codex-usage-source/server/stores.ts:85`, `plugins/cursor-usage-source/server/usage.ts:176-182`). [V] The plugin subprocess is forked from the daemon (`packages/server/src/server/plugins/runtime.ts:471-478`), so it runs the daemon's Node. [I] A plugin can open its own SQLite file in `dataDir` with `node:sqlite`, with real transactions. This replaces Ecto and SQLite one for one.
- **Native dependencies.** [V] The server bundle is built by esbuild with `bundle: true`, `format: "cjs"`, `platform: "node"`, `target: "node20"`, and only the SDK modules and `zod` left external (`packages/server/src/server/plugins/compiler-build.ts:368-396`). Any `require` the bundle leaves resolves from the daemon's install, not the plugin's directory (`packages/server/src/server/plugins/bundle-evaluator.ts:12-28`). [I] A native addon such as `better-sqlite3` would not load this way without extra work; I would not plan on it. Pure-JavaScript dependencies bundle fine: the Workflows plugin ships `yaml` and `smol-toml` and installs them with a `build` step of `npm ci --omit=dev` (`paseo-workflows`, `paseo-plugin.json` and `package.json`).
- **Migrations.** [N] Paseo offers none for a plugin's own database. [I] The plugin runs its own in the `async` server entry, which has 30 seconds and blocks daemon startup while it runs (REF:1382-1384).
- **Backup.** [I] Copy `$PASEO_HOME`: `paseo.db`, `config.json`, and `plugin-data/`. [N] I found no backup command.
- **No shared transaction.** [I] A **Run** transition that creates a Paseo agent writes to two databases. "Persist each transition before acknowledging it" still holds inside the plugin, but a crash between the plugin's write and Paseo's leaves the two out of step. The plugin needs an intent row written first and a reconcile pass on start. `idempotencyKey` exists on agent creation (SDK:365 names it among creation options). [N] Its semantics were not read.

## 4. Process model

- [V] **One subprocess per plugin**, forked with an IPC channel and piped output (`runtime.ts:471-478`). A plugin without `index.server.ts` "starts no subprocess" (REF:451).
- [V] **Start.** Plugins start with the daemon when `pluginsEnabled` is true and the plugin is enabled (REF:6001-6003). The server entry may be `async`; "daemon startup waits for it" for up to 30 seconds (REF:1382-1384).
- [V] **Background work is allowed.** Hooks "run while the plugin is enabled, even with no app connected" (REF:1481). `server.paseo` is an Owner-level service account meant for "background timers, webhooks, or explicitly privileged work" (REF:5523).
- [V] **Reload** "stops the old plugin, runs its cleanup, compiles the current source, and starts it again. A failed reload stays failed" (QS:243-245). "Paseo does not restore the previous bundle" (REF:6042).
- [V] **Crash.** When the child closes, the daemon removes the plugin from its catalog, rejects pending calls, and notifies listeners (`runtime.ts:2500-2527`). The only listener that acts is the one for required plugins, which shuts the daemon down (`index.ts:225-229`, `index.ts:1608-1617`). [N] I found no code that restarts a crashed plugin that is not required. [I] After a crash a person must run `paseo plugin reload` or restart the daemon. For an engine that holds **Runs** for days, that is the largest operational gap in the platform.
- [V] **Required plugins.** Marked with `paseo plugin require <id>`. The daemon refuses to start if one fails to load, and "closes open agents and terminals and stops with a non-zero exit code without restarting" if one exits (REF:6005-6016). [I] Under systemd with `Restart=on-failure`, that gives automatic restart at the price of interrupting every agent on the host.
- [V] **Observing agents.** Three channels, none durable:
  - Hooks: `agent.turn.before` and `agent.turn.after`, with `outcome` (REF:2226-2238). Not awaited; errors are logged (REF:1502).
  - The SDK timeline subscription, which is "live-only"; after a reconnect "missed events are not replayed" (SDK:253).
  - `agent.waitForFinish(timeoutMs)` and `agent.run(text)`, default timeout 10 minutes, returning `status`, `error`, and `lastMessage` (SDK:225-226, SDK:241).
- [V] **No replay.** "Event delivery: Live, best effort; no replay, persistence, or automatic retry" (REF:2441). "Different events may overlap; callback completion order is not guaranteed" (REF:2442).
- [I] **Consequence.** The engine cannot be event-sourced from Paseo. On every start it must walk its open **Operations** and ask Paseo for each agent's present state: `agent.refresh()` returns `null` for a missing agent (`public-docs/sdk/agents-and-workspaces.md:142`), and the handle exposes `status`, `activeTurn`, `lastError`, and `pendingPermissions` (SDK:181-187). Then it reads the timeline tail to learn whether the last turn completed. This is `rebuild_runs` again, against an API instead of a process table. The Workflows plugin takes the simpler path: on load it marks every active run cancelled with `canResume` (`paseo-workflows`, `server/run-history.ts:43-58`).
- [V] **Hook timeouts.** Waiting hooks have 30 seconds; a throw, invalid result, or timeout "fails the operation" (REF:1499). Agent tool calls have "a 10 minute ceiling" (REF:2112). Session RPCs default to 60 seconds (`docs/architecture.md:19`).
- [V] **Fail-open versus fail-closed.** Request-changing hooks fail closed: the operation fails. Decision hooks fail open unless the plugin is required (REF:1526). `workspace.archive.before` turns a failure into a warning (REF:1700).
- [V] **A deadlock to avoid.** Inside `agent.open.before`, awaiting a write to the agent being opened "waits on itself" and times out (REF:1889).

## 5. Driving agents

All calls below are on the `paseo` object: `server.paseo` in background code, `context.paseo` inside an RPC or hook (REF:5517-5523).

```ts
const workspace = await paseo.workspaces.create({
  source: { kind: "worktree", cwd, action: "branch-off", refName, branchName },
  title, background, metadata,
});
const agent = await workspace.agents.create({
  config: { provider: "claude/<model>", modeId, systemPrompt, mcpServers, toolPolicy, options },
  prompt, title, labels, metadata, env, outputSchema, background,
});
```

- [V] **Provider and model.** `config.provider` is `provider/model` (SDK:73).
- [V] **System prompt.** `config.systemPrompt` (SDK:78). Per-launch additions through `appendSystemPrompt` (REF:1959-1968). One limit: "The ACP adapter does not send system instructions to its providers" (REF:1968).
- [V] **Tool allowlist.** `config.toolPolicy` for unattended approval and denial (SDK:82-102), and `config.options` for provider-native rules (SDK:672-843). See the `Bash(mix test *)` row above.
- [V] **Working directory.** The Workspace's directory; `cwd` cannot be changed by hooks (REF:1828).
- [V] **Send.** `agent.send(text, { activeTurnBehavior })`; plugins default to `"interrupt"`, and `"queue"` waits for the turn to end (REF:5366). `agent.run(text)` sends and waits (SDK:225).
- [V] **Read output.** `agent.timeline.refetch`, `.pages`, `.fetchAll`, `.subscribe`, and `.search` (SDK:245-257). Pages are bounded at 200 rows and 512 KiB (SDK:247).
- [V] **Permissions.** `agent.permission.before` returns `allow`, `deny`, or `passthrough` (REF:2285-2297). To answer later, return `passthrough` and call `agent.respondToPermission({ requestId, response })` after the hook returns (REF:2340). `request.kind` is `tool`, `plan`, `question`, `mode`, or `other` (REF:1598). [I] This covers the deferred Phase 2 item, sending permission prompts to a person mid-**Operation**: leave them pending and Paseo's own chat shows them, on a phone too.
- [V] **Finished, errored, canceled.** `PluginTurnOutcome` (REF:1586-1589).
- [V] **Cancel.** `agent.cancel()` (SDK:213). `agent.archive()` "Soft-deletes the agent and closes its runtime" (SDK:229).
- [V] **Structured output.** Three ways:
  - `outputSchema` (a JSON Schema) at creation; the result arrives as JSON text in `lastMessage`, and Paseo says to "Validate the parsed value in your application" (`public-docs/sdk/agents-and-workspaces.md:202-235`).
  - `defineAgentTool` with a Zod `input`. "Paseo validates input before calling `execute`. Invalid input returns schema issues to the agent" (REF:2108-2110).
  - Parsing the last message.
- [I] **Best fit.** A tool for the **Artifact**, as Phase 2 already decided ("Its final message is not an **Artifact**"), and the same tool or a second one with an enum for a **Disposition**. A tool call is explicit, validated, repeatable to replace a draft, and tied to the calling agent.
- [V] **A person can talk to the same agent.** `<AgentChat>` and the agent's own tab accept prompts from the person (REF:2959-2970). `agent.message.before` can refuse a prompt, but "does **not** run for prompts that agents send to agents ..., for scheduled runs, or for voice input" (REF:2224). [I] Taiichi cannot fully close an **Agent**'s session to outside input. It can decide that input from a person there is welcome, which is what the Workflows plugin does.

## 6. UI

### Surfaces

| Taiichi page | Paseo surface |
| --- | --- |
| **Projects**, **Factories**, **Task** lists | [V] `client.addScreen({ id, title, Component })`, a full page opened from a sidebar item with `openScreen({ screenId, params })`; params live in the URL query and survive reload (REF:2510-2600). |
| **Run** view | [I] Either a screen with `params: { runId }`, or a workspace panel (`addWorkspacePanel`) that opens as a tab beside the **Run**'s agents, terminals, and files (REF:3800-3871). The panel fits better: the **Run** is the Workspace. |
| **Activity** | [V] `<AgentChat>` embedded in the page or panel (REF:2914-2975), or the agent's own tab through `navigation.openAgent` (REF:2577). |
| **Inspection** and **Andon** panels | [I] Part of the **Run** panel, or a `Modal`, which is "a bottom sheet on compact layouts and a centered dialog otherwise" (REF:2995). A chat footer item can put the pending decision at the bottom of the agent's chat (REF:3241-3260). |
| Where a **Run** needs a person | [V] Workspace row badges and sidebar footer icons with badges (REF:2769, `CHANGELOG.md:75`). |
| Provider settings | [V] `client.addSettingsScreen` with `SettingsSection`, `SettingsSwitch`, `SettingsSelect`, `SettingsInput`, and `SettingsAction` (REF:3653-3702). |

### Constraints

- [V] Client code "runs on iOS, Android, and in browsers through React Native Web". Use `View`, `Text`, `Pressable`, and `TextInput`; no HTML elements, `className`, CSS strings, `onClick`, `window`, or `document` (REF:289-304). The desktop app reports platform `"web"` (REF:303-304).
- [V] The client bundle may import only `@getpaseo/plugin`, `@getpaseo/plugin/client`, `@getpaseo/plugin/client/ui`, `@tanstack/react-query`, `react`, `react/jsx-runtime`, `react-native`, and `zod` from the host (REF:266-285). Other pure-JavaScript libraries are bundled in by esbuild (`compiler-build.ts:372-396`). "Do not import `lucide-react-native`, `react-native-svg`, or DOM libraries" (REF:287).
- [V] **Supplied components** (`packages/plugin/src/client/ui.ts`): `Icon`, `ProviderIcon`, `ProjectIcon`, `Modal`, `useToast`, `StreamedText`, `Shortcut`, `ScrollView`, `FlatList`, `copyText`, `TextInput`, the `Settings*` set, `ExternalLink`, `SidebarRow`, `SidebarFooterIcon`, `SidebarSeparator`, `WorkspaceRowBadge`, `ComposerPill`, `Loading`, `DocumentFrame`, `HtmlFrame`, `Markdown`, `AgentChat`, `Toggle`, `Select`, `Action`, and `Combobox`. There is no button, table, tabs, form, or diff component. [I] Taiichi would build its own small kit from `Pressable` and `Text`, as both third-party plugins I read do (`paseo-workflows/client/controls.tsx`, `paseo-orchestrator/client/kit.tsx`).
- **A diff.** [I] Plain text in a horizontal `ScrollView` meets Phase 2 ("as plain text"). [V] Or open the Workspace and use Paseo's own diff view (`public-docs/workspaces.md:11`). [N] No way found to embed Paseo's diff view in a plugin surface.
- **A graph of Stations.** [V] Possible without SVG: the Workflows plugin draws a draggable, zoomable node graph from `View`, absolute positioning, and `PanResponder` (`paseo-workflows/client/graph-canvas.tsx:2`, `:83-135`). [V] `HtmlFrame` runs arbitrary HTML in an isolated frame on every platform, with `postMessage` both ways and a 4 MB message limit; it needs app 0.20.0 or later (REF:4384-4431). [I] A Mermaid or SVG rendering of a **Routing** fits there. `<Markdown>` also renders "diagrams" (REF:2885). [N] Which diagram syntax.
- **A YAML editor.** [V] A file panel can replace the editor for matching files, and the example bundles CodeMirror "with read-only native text" (REF:4382). [I] So a real code editor exists on desktop and web, and a phone gets a plain `TextInput` or read-only text. Today's editor is a textarea, so a multiline `TextInput` is parity. An alternative: keep each **Factory** as a YAML file and let Paseo's built-in Source editor open it; the plugin then only validates and snapshots a **Factory Version** on save. That changes where **Factories** live and is a product decision.
- [V] **Errors.** Render errors stay inside a plugin error boundary; on phones an uncaught error in a handler is caught only when the stack has a frame of plugin code (REF:306-317).

### Accessibility

- [V] React Native accessibility props are available and used throughout Paseo's examples (`accessibilityRole="button"`, REF:404). `ExternalLink` "has accessible link semantics" (REF:354). `Modal` takes a required `title` that "Labels the modal" and handles Escape, the back action, and the backdrop (REF:3000, REF:3025). Text takes `accessibilityLanguage` (REF:228).
- [V] Colors come from `theme.colors` tokens (`foreground`, `foregroundMuted`, `surface0`, `statusDanger`, and others) so a page follows every theme (QS:201-204).
- [N] Whether Paseo's host chrome and these tokens meet WCAG 2.2 AA, which `docs/standards/accessibility.md` sets as Taiichi's bar. Taiichi would inherit the host's header, navigation, focus order, and contrast without controlling them.
- [I] Taiichi's standard is written for HTML pages: headings, landmarks, and live regions. On React Native Web these map through `role` and `aria-*` props; on iOS and Android they map to different native concepts. The standard would need a second half for native, and the checks it names would need replacing. This is a real cost the "free rewrite" premise does not cover, because it is a property of the platform.
- [V] Paseo's chat find "only runs on the web and desktop apps" (REF:3405): one example of features that differ by platform.

## 7. Human Operations

A person-performed **Operation**, an **Inspection**, and an **Andon** all wait for a person, perhaps for days.

- [I] **Waiting costs nothing if it is a row.** The plugin stores "this **Operation** waits for a person" in its database and holds no promise, timer, or hook open. Nothing in Paseo times out, because nothing in Paseo is waiting. This is the only sound design given the limits above: 30 seconds for hooks, 10 minutes for a tool call, 60 seconds for an RPC.
- [I] **Do not hold an agent's tool call open across an Inspection.** `submit_artifact` returns at once; the **Agent**'s turn ends; the session sits idle. [V] An idle session may be closed by Paseo's runtime cleanup; "`closed` means resumable without a live runtime" (`docs/agent-lifecycle.md:8`). Request changes later is `agent.send(feedback)`, which reopens it.
- [V] **A sleeping daemon is fine.** Agents, workspaces, and timelines are in `paseo.db` (`docs/data-model.md:15`); metadata survives restart (REF:1620).
- [V] **Notifications.** `server.notifications.send({ title, body, key, open, data })` delivers "on their active desktop/web client or via mobile push when away" (REF:1397). `title` is cut at 160 characters and `body` at 500 (REF:1422-1423). `open: { type: "screen", screenId, params }` "opens your plugin's screen with URL params" and needs no client code (REF:1432). [I] A **Notification** for an **Inspection** opens the **Run** page at that **Inspection**, on a phone.
- [V] **Custom tap routing.** `client.onNotificationOpen(({ event, openScreen, navigation }) => ...)` receives `data` (at most 1,024 bytes) and "takes ownership of all notification taps for that plugin"; on a cold launch Paseo waits for the plugin catalog, then falls back to the declarative `open` target (REF:1454-1477).
- [V] **Limits.** A `key` sent in the last 60 seconds returns `deduplicated`. Each scope has a token bucket of 10, refilling 1 every 6 seconds (REF:1424, REF:1441). `sent` "does not confirm receipt" (REF:1438). A person can mute a plugin's notifications (REF:1443).
- [V] **Privacy.** Mobile pushes go "directly from your daemon to Expo (`exp.host`)", then to Apple or Google, outside the encrypted relay, and by default include "plugin notification text" (`public-docs/security/index.md:72-74`). [I] A **Notification** should carry a **Task** title only if the owner accepts that.
- [N] **No reminders or escalation.** Paseo sends what the plugin asks it to send. A second **Notification** after a day is a timer in the plugin, or a Paseo schedule.
- [V] **One gap.** Plugin notifications are excluded on Paseo's experimental GPUI desktop build (`docs/notifications.md`, "GPUI Limits").
- [I] **Acting from a phone** is the clearest gain over Phase 2. Approving a plan, reading a diff, answering an **Andon**: Taiichi has no mobile client and Paseo ships one.

## 8. External reach

CONCEPT.md's Hackable principle names an HTTP API, a CLI, and an MCP server.

| Extension point | Finding |
| --- | --- |
| HTTP routes on the daemon | [V] None. `PluginServerContext` offers `handle`, `addHook`, `registerSettings`, `registerProvider`, `registerUsageSource`, `registerWorktreeManager`, `registerTunnelProvider`, `registerAccessAuthenticator`, `registerAuthenticationSource`, and `notifications` (`packages/plugin/src/server/contracts.ts:62-116`). |
| An HTTP server the plugin opens itself | [I] Allowed, since server code has Node and the network (REF:31), and the SDK's own comment anticipates "webhooks" in plugin background code (`contracts.ts:70`). The plugin owns the port, TLS, and authentication. A tunnel provider plugin can expose a local port over HTTPS (REF:959-962). |
| Plugin RPCs from outside the app | [N] No documented route. `defineRpc` handlers are called by the plugin's own client code through `useRpc` (REF:5444-5513). `PaseoApi` in `@getpaseo/client` has no plugin namespace (`packages/client/src/index.ts:1177-1193`). The wire message exists (`plugin.rpc.subscribe.request` in `daemon-client-core.ts:3691`), so a caller could speak it, unsupported. |
| CLI subcommands | [V] None for plugins. `paseo plugin` manages plugins only (REF:5921-5946). [I] Taiichi would ship its own small CLI that talks to its own listener. |
| MCP tools for agents inside Paseo | [V] Yes, per agent, through `defineAgentTool` or an injected MCP server (REF:1989-2019, REF:2021-2125). The Workflows plugin offers "management tools" this way so a chat agent can edit workflows and start runs (registry record `plugins/maya8237/workflows.json`, capability `cap.mcp`). |
| MCP tools for clients outside Paseo | [V] No. The external MCP server "never exposes agent-only tools such as ... plugin tools" (`public-docs/mcp.md:89`). It does expose up to 40 of Paseo's own tools over `POST /mcp` with bearer tokens or OAuth (`public-docs/mcp.md:83-119`). [I] An outside system can create and prompt Paseo agents that way, but cannot reach a **Run**. |
| Inbound events: GitHub webhooks, issue trackers | [V] Paseo's answer is Hub: "To trigger agents from external events such as GitHub comments, Linear issues, Slack or Discord mentions, or webhooks, use Paseo Hub" (`public-docs/schedules.md:13`). Hub verifies the event, matches a trigger, and tells a daemon to start or continue an agent with a prompt (`public-docs/hub/concepts.md:33-40`). [I] A Hub-started agent could call a Taiichi tool to start a **Run**, which is roundabout. A direct webhook needs the plugin's own listener. |
| Schedules | [V] `paseo.schedules.create({ prompt, cadence, target })` runs a prompt on cron (SDK:515-565). It starts an agent, not a plugin function. [I] A plugin timer is simpler for Taiichi's own needs. |

**Hub.** [V] Opt-in; one daemon connects to one Hub (`docs/hub.md:3`). Self-hosted with `npx @getpaseo/hub`, embedded database or PostgreSQL (`public-docs/hub/self-hosting/index.md`). The hosted service has a Free plan with "one seat, a monthly agent-run allowance, no card required, and no expiry" and a paid Pro plan; "Hosted Hub runs the same open-source software" (`public-docs/hub/hosted.md:11-17`). The `getpaseo/hub` repository is Apache-2.0 (GitHub API, read 2026-12-27). [N] The live Pro price: a website test fixture shows 15 US dollars per seat per month (`packages/website/src/hub-plans.test.ts:58-65`), which I did not confirm on the live page. [V] Hub depends on `@getpaseo/workflows` (GitHub code search found it in `getpaseo/hub`'s `package.json`), and the changelog mentions a `workflow_v2` trigger format (`CHANGELOG.md:76`). [I] Hub is growing its own state machine over agents, with gates. See [Open questions](#open-questions).

## 9. Deployment

- [V] **Headless.** `paseo daemon run` runs in the foreground for "systemd, Docker, or another process supervisor", configured by environment variables such as `PASEO_LISTEN` and `PASEO_PASSWORD` (`public-docs/server/running-the-daemon.md:34-46`). There is an official Docker image (`public-docs/server/docker.md:2-3`).
- [V] **Installing the plugin on a server.** `paseo --host <url> plugin install <source>` runs on the remote daemon; a directory source must exist on that host (REF:5830-5832, REF:5973). Sources: a host directory, a Git URL with `--ref`, an npm package, or a registry ID (REF:5836-5843). `pluginsEnabled` must be set first (REF:6001-6003).
- [V] **Private plugins.** "For a private plugin, use direct Git installation or private npm packages" (`public-docs/plugins/publishing.md:20-21`). A directory install needs no publication at all. A self-hosted registry is also supported through `PASEO_PLUGIN_REGISTRY` (REF:5872-5879).
- [V] **Updates are manual.** `paseo plugin update <id>` proposes a revision and asks; Git updates follow the remote's default `HEAD` (REF:5951-5957).
- [V] **Auth.** A host password (bcrypt in `config.json`), or access control with single-use invites that bind an Ed25519 device key, and nine named permissions (`public-docs/server/access-and-permissions.md:10-112`). Plugin RPCs "are Owner-only by default" (QS:108). [I] For a single-user Taiichi the defaults are right and `phx.gen.auth` is not needed.
- [V] **Reaching it from other devices.** SSH tunnel for desktop and CLI; Paseo's relay, end-to-end encrypted, for phones behind NAT, off until enabled; or Tailscale (`public-docs/server/remote-access.md:14-18`, `:58`). The daemon can serve the web app itself, off by default (`public-docs/server/web-ui.md:15-17`). Direct connections are not encrypted; Paseo says to "terminate TLS at a reverse proxy or VPN" (`access-and-permissions.md`, "Route confidentiality").
- [V] **Client and daemon versions differ.** "mobile apps lag the daemon"; a manifest can require separate minimum versions with `requirements.app` (REF:135-148). A phone on an older app silently lacks newer components: `AgentChat` and `HtmlFrame` are `undefined` there (REF:2977, REF:4429).
- [I] CONCEPT.md's Deployable principle is met better than Phase 2 meets it: closing the laptop does not stop a factory on a server, and the phone still reaches it.

## 10. Stability and governance

### Version history of the plugin API

All dates are from `CHANGELOG.md` headings.

| Release | Date | Plugin API event |
| --- | --- | --- |
| 0.5.0 | 2026-08-23 | "Added experimental trusted local plugins" (`CHANGELOG.md:2725`) |
| 0.8.0 | 2026-09-10 | Breaking. "Plugins written for 0.7 need the 0.8 migration guide, including separate client/server entries and the revised composer pill API" (`CHANGELOG.md:2484`). A manifest with no `requirements.paseo` is now rejected (REF:110-112). |
| 0.13.0 | 2026-10-24 | All UI imports moved to `@getpaseo/plugin/client/ui`; panel `context` and `agentId` props deprecated (`CHANGELOG.md:1838-1839`). File panels added (REF:4374). |
| 0.14.0 | 2026-10-29 | `addHook` added; all twelve hook names changed. Old `server.before` and `server.on` forms are "deprecated for removal after 2027-04-30" (REF:1481, REF:2456-2473). |
| 0.16.0 | 2026-11-16 | Breaking: removed the deprecated `agent.turn.after.timeline` field (`CHANGELOG.md:1586`). |
| 0.17 | 2026-11-21 (0.17.1, the earliest 0.17 heading in the changelog) | Worktree managers (REF:853). |
| 0.18.0 | 2026-11-27 | Notifications and tunnel providers (REF:1397, REF:961). |
| 0.20.0 | 2026-12-07 | `AgentChat` and `HtmlFrame` (`CHANGELOG.md:657`). |
| 0.22.4 | 2026-12-22 | Latest stable at the commit read. |
| Unreleased | | `server.dataDir`, `server.host`, async server entries (REF:1363), runtime translations (REF:183), the `port` purpose of `command.run.before` (REF:1813). |

- [V] **Compatibility mechanism.** Each plugin declares `requirements.paseo` as a semver range, checked by the daemon on install, start, enable, and reload, and by each app before it runs client code (REF:108-133). Paseo's own warning: "a minimum alone does not promise protection from future breaking changes" (REF:125-127).
- [V] **Deprecation practice.** Mixed. The hook rename kept old names working with a dated removal, about six months out. The 0.8 change did not. The wire protocol has a written always-compatible rule with dated `COMPAT(...)` tags (`docs/protocol-compatibility.md:5-12`). [N] I found no equivalent written rule for the plugin SDK.
- [V] **Feature flags by version.** The reference marks eleven sections "Requires Paseo x.y" and three "Unreleased" (grep of `public-docs/reference/plugins.md`).
- [V] **Cadence.** Stable releases on 2026-12-18, -19, -21, and two on -22 (`CHANGELOG.md` headings). A Nightly channel builds `main` daily (`docs/release.md`, "Nightly"). Minor versions went from 0.5 to 0.22 between 2026-08-23 and 2026-12-18.
- [V] **Open defects that touch this design** (GitHub issue search, 2026-12-27; 57 open issues have "plugin" in the title): #14667 "plugin SDK: useSubscription never resubscribes after closed or error"; #9027 "plugins uninstall leaves stale MCP entries in persisted sessions, breaking agent resume"; #14046 "Server plugin RPC cannot create a No project workspace"; #10351 "Plugin tab left as 'Plugin unavailable' after its workspace's agent is archived".

### People and money

- [V] **Maintainer.** `package.json` names one author. `CONTRIBUTING.md` says "Product, design, architecture, and workflow decisions remain with the maintainer" and speaks in the first person (`CONTRIBUTING.md:13`, `:50`). Feature requests opened as issues are closed (`CONTRIBUTING.md:41`).
- [V] **Bus factor signal.** GitHub's contributor list on 2026-12-27: `boudra` 6,469 contributions, `paseo-bot[bot]` 1,231, `github-actions[bot]` 104, and the next person 36.
- [V] **Adoption signal.** 29,038 stars and 3,649 forks on 2026-12-27; repository created 2025-10-13 (GitHub API). The registry holds 1,198 plugin records (`ls plugins/*/*.json` in `getpaseo/plugins`).
- [V] **Funding, as stated.** "Paseo is an independent project ... funded by the people who use it", through GitHub Sponsors and paid sponsor logos (`README.md:249`). Hosted Hub has a paid plan (`public-docs/hub/hosted.md:11`). [N] No company, investor, or foundation is named in the sources I read.
- [V] **Licenses.** Paseo is Apache-2.0 (`LICENSE`, `docs/product.md:21`). `@getpaseo/plugin`, `@getpaseo/client`, and `@getpaseo/workflows` are Apache-2.0 on npm (`npm view`, 2026-12-27). The registry repository is MIT (GitHub API).
- [V] **Registry terms.** Listing is by review of a pinned artifact; "Merge approves that exact artifact" (`getpaseo/plugins`, `README.md`). An author can ask for removal. [N] I did not read `REVIEW.md`, `PROTOCOL.md`, or the website's `legal/terms.md`. [I] None of it binds a plugin that is never submitted.
- [V] **Philosophy favors plugins.** "Paseo has a lean, opinionated core built to be extended ... Specialized workflows and integrations belong in the extension ecosystem" (`CONTRIBUTING.md:9-13`). [I] The plugin API is the project's stated direction, not a side feature, which argues for its survival and against its stability in the near term.

## 11. One plugin or several

- [I] **One plugin.** The engine, the pages, the agent tools, and the notifications share one database and one process. Splitting them gains nothing.
- [N] **Plugins cannot call each other.** I found no API for one plugin to call another's RPC or depend on another plugin. The manifest has no dependency field (REF:83-92). Tools and MCP servers are "local to this plugin" and a name collision between plugins fails the session open (REF:1934-1935, REF:2122-2123). [I] Plugins can only meet through shared Paseo state: agent and workspace `metadata` and `labels`, files, or a local socket.
- [V] **Hook order across plugins** is plugin-ID order (REF:1524, REF:2410).
- [I] **What is already separate.** Inference providers are Paseo's, built in or as provider plugins. A worktree manager is its own registration and could be a second small plugin if Taiichi ever wanted to own `git worktree add`, but nothing in Phase 2 requires it. A Slack **Notification** provider is a few lines inside the one plugin.
- [I] **A split worth considering** is not between plugins but between the plugin and a separate engine process. See [Alternatives](#13-alternatives-inside-the-paseo-approach).

## 12. What cannot be done as a plugin

| Need | Why not | Way around |
| --- | --- | --- |
| HTTP API on the daemon's address | [V] No route registration (`contracts.ts:62-116`). | Sidecar listener inside or beside the plugin. |
| MCP server for outside clients | [V] External MCP excludes plugin tools (`public-docs/mcp.md:89`). | The plugin serves its own MCP endpoint. Or an upstream change. |
| `paseo taiichi ...` subcommands | [V] No CLI extension point found (REF:5921-5946). | A separate CLI. |
| Durable, replayable agent events | [V] REF:2441. | Reconcile on start. Or an upstream change. |
| One transaction across Taiichi's and Paseo's data | [I] Separate databases, no shared handle. | Intent rows and reconciliation. |
| Automatic restart of a crashed engine | [N] None found for plugins that are not required. | Required plugin under a supervisor, or a sidecar engine. |
| Closing an **Agent**'s session to input from outside Taiichi | [V] `agent.message.before` has gaps (REF:2224); the chat is always reachable. | Accept it, or use background agents to keep sessions out of the default lists (SDK:127, `agents-and-workspaces.md:187`). |
| Hiding Paseo's Project, Workspace, and Agent tree | [I] The host owns navigation. | A custom sidebar view (`public-docs/plugins/sidebar-views.md`); background workspaces. |
| Embedding Paseo's diff view in a plugin page | [N] No such component exported. | Plain text, `HtmlFrame`, or link to the Workspace. |
| A code editor on phones | [V] The CodeMirror example is "read-only native text" on native (REF:4382). | `TextInput`. |
| SVG drawing in native UI | [V] `react-native-svg` may not be imported (REF:287). | `View` geometry or `HtmlFrame`. |
| Native Node addons in server code | [I] Bundling and `require` resolution work against it (`compiler-build.ts:368-396`, `bundle-evaluator.ts:12-28`). | `node:sqlite` and pure JavaScript. |
| Metadata on a Paseo Project | [V] Documented for agents and workspaces only (REF:1604). | Key Taiichi's **Project** row by `projectId`. |
| Serving users who do not run Paseo | By definition. | Alternative C below. |

None of these needs a fork for Phase 2. The first three are what CONCEPT.md's Hackable principle asks for, and all three end at "the plugin opens its own port".

## 13. Alternatives inside the Paseo approach

**A. Full plugin.** Engine, database, and pages all inside one plugin.

- Buys: one install, one process, in-app pages on every client including phones, native notifications with tap routing, agent tools with no endpoint or token, and Paseo's auth and remote access.
- Costs: the engine lives and dies with the plugin subprocess and is not restarted after a crash; every API listed under [Stability](#10-stability-and-governance) is a dependency; external reach needs a self-opened port anyway.

**B. Plugin pages over a separate engine process.** The engine is its own long-lived service on the same machine. It drives Paseo through `@getpaseo/client` over `ws://127.0.0.1:6767/ws` (`public-docs/sdk/index.md:24-44`) and owns the database, the HTTP API, the CLI, and the MCP endpoint. The plugin is thin: pages, RPC handlers that forward to the engine, the `agent.open.before` hook that attaches tools, and `notifications.send`.

- Buys: the engine has its own supervisor, restart policy, tests, and release cycle; a plugin reload or crash does not touch a **Run**; CONCEPT.md's three extension points have a natural home; the plugin-API surface Taiichi depends on shrinks to pages, tools, and notifications.
- Costs: two things to install and keep in step; a local channel between them to secure; agent tools still execute in the plugin process and must call across.
- [I] The engine in B could be written in anything that can speak to it. `@getpaseo/client` is TypeScript only, though. [N] I found no documented wire protocol for other languages. An engine in another language would reach Paseo through the `paseo` CLI or the external MCP server's 40 tools (`public-docs/mcp.md:83-89`), both narrower than the SDK.

**C. Standalone app driving Paseo through `@getpaseo/client`.** No plugin. Taiichi keeps its own web UI and uses Paseo only as the Inference provider and worktree manager.

- Buys: independence from the plugin API, the youngest and fastest-moving part; only the SDK is a dependency, and Paseo documents it for exactly this: "build a custom dashboard or automation over your agents" (`public-docs/sdk/index.md`, "Use the SDK to"). Agents Taiichi starts still "appear in Paseo beside sessions you started by hand", so a person can watch and answer permission prompts on a phone.
- Costs: no pages inside Paseo, no plugin notifications or tap routing, no `defineAgentTool` (the `submit_artifact` endpoint and its tokens come back, injected through `config.mcpServers`), and Taiichi's own auth and remote access stay.

**D. Build on what exists.** Two variants, both outside the brief but found on the way.

- Use `@getpaseo/workflows` as the engine library inside A or B. [V] It is published (0.4.0, Apache-2.0), and its host supplies "a store, runner and gate sink" (`packages/workflows/README.md:3`). Its `gate` step with choices and its `max_loops` with `on_max_loops_exceeded` resemble an **Inspection** and bounded **Rework**. [I] Its vocabulary, YAML shape, and routing rules are not Taiichi's, and nothing in the Paseo repository itself consumes it, so its stability is unknown.
- Fork or extend the third-party Workflows plugin (MIT, version 0.0.9). [I] It proves the approach end to end and shows the cost: it stores runs in one JSON file and cancels every active run when the plugin reloads.

## Open questions

1. **What does Taiichi add over what is already on the platform?** The Workflows plugin, the Orchestrator plugin, and Hub's workflow engine all route agents through steps with holds for a person. Taiichi's distinct ideas, as I read the glossary, are the person as an equal **Operator**, **Rework** derived from the **Routing**, the immutable **Factory Version**, and the **Andon**. Is that enough to build a fourth?
2. **Where is Hub going?** Hub consumes `@getpaseo/workflows`, with `agent`, `gate`, and `wait_workflow` steps, and the public Hub docs I read describe only triggers. If Hub becomes a workflow product, a Taiichi plugin competes with the platform owner's paid service. [N] I did not read the `getpaseo/hub` repository.
3. **How durable must a Run be?** If "a **Run** survives any crash without a person noticing" is a requirement, alternative A needs the plugin marked required under a supervisor, or alternative B.
4. **Does the owner accept two trees on screen?** Paseo's Project, Workspace, and Agent beside Taiichi's **Project**, **Task**, **Run**, and **Operation**, with "Agent" meaning two things.
5. **Which accessibility bar applies** when the host owns the chrome and the client is React Native on three platforms?
6. **Is `server.dataDir` in a stable release yet,** and does anything else "Unreleased" stand in the way? A plugin built today may need the Nightly channel.
7. **Does archiving a worktree Workspace keep the branch?** Phase 2 requires it.
8. **Does `refName` accept a commit, or only a branch name** that Paseo resolves against remote tracking refs first?
9. **Under `toolPolicy.unmatched: "deny"`, is the plugin's own attached tool callable** without a `preapproved` entry, and are policy denials visible in the timeline?
10. **Does Paseo's Claude provider load `CLAUDE.md` and `AGENTS.md`, and does it expand `@path`** in a prompt sent through the SDK?
11. **Does `turn_failed` carry a `code` that identifies a usage limit?**
12. **How well does Paseo reap what an agent leaves behind** after `cancel()` and `archive()`, compared with Phase 2's environment mark?

## What a spike should test first

One server-and-client plugin, installed from a local directory, against one throwaway repository. It should take a day or two and answers whether alternative A stands.

1. **Storage.** In an `async` server entry, open a `node:sqlite` database in `server.dataDir`, run one migration, write a row in a transaction. If `dataDir` is absent on stable, note which channel has it. *Kills A if* `node:sqlite` is unavailable in the plugin subprocess of the desktop app's daemon.
2. **One agent Operation.** Create a worktree Workspace on branch `taiichi/run-1` from a chosen commit. Create a Claude Code agent with `systemPrompt`, `options.allowedTools: ["Read", "Glob", "Grep", "Bash(mix test *)"]`, `toolPolicy.unmatched: "deny"`, and a `submit_artifact` tool attached in `agent.open.before` by `metadata`. Confirm that the tool is callable, that `ls` and a write are refused without a prompt reaching a person, that `mix test` runs, and whether each refusal shows in the timeline. This settles questions 8, 9, and the `Bash(...)` inference.
3. **Losing the engine.** While the agent is mid-turn: (a) `kill -9` the plugin subprocess, then reload it; (b) restart the daemon. After each, have the plugin rebuild the **Operation**'s state from `agent.refresh()` and the timeline tail alone, and resume with `agent.send`. *Kills A if* the turn's result cannot be recovered reliably. *Points to B if* recovery works but needs a person to reload the plugin.
4. **An Inspection from a phone.** On `agent.turn.after` completed, store the hold, send a notification with `open: { type: "screen", screenId: "run", params: { runId } }`, and tap it on a phone connected through the relay. The page shows the draft through `<Markdown>` and `git diff` as text from an RPC, with approve and request changes. Request changes after a daemon restart, to prove the session resumes. Then leave it for a day and approve.
5. **End of Run.** Commit from the plugin, archive the Workspace, and check that the worktree is gone and the branch remains.

If steps 1 to 3 pass, the platform can carry the engine. If step 3 is shaky, repeat it with the engine as a separate process (alternative B) before deciding against Paseo.

## Sources read and not read

Read in full or nearly so: `public-docs/reference/plugins.md` (lines 1-460, 851-957, 1343-2475, 2510-2600, 2823-3130, 3318-3440, 3653-3900, 4195-4431, 5306-5730, 5806-6044), `public-docs/plugins/index.md`, `public-docs/reference/sdk.md` (lines 9-430, 515-565, 666-860), `public-docs/sdk/agents-and-workspaces.md`, `public-docs/sdk/providers-and-events.md` (lines 113-277), `public-docs/mcp.md`, `public-docs/worktrees.md`, `public-docs/orchestration.md`, `public-docs/schedules.md`, the Hub index, concepts, hosted, FAQ, and self-hosting pages, `docs/data-model.md`, `docs/agent-lifecycle.md`, `docs/architecture.md`, `docs/plugins.md`, `docs/glossary.md`, `docs/hub.md`, `packages/workflows/README.md`, and the source files cited.

Skimmed by heading or by search only: the rest of the plugin reference (providers, usage sources, tunnel providers, authentication sources, sidebar views, themes, composer items, Command Center, workspace layout), `public-docs/plugins/providers.md`, `public-docs/plugins/sidebar-views.md`, `public-docs/plugins/publishing.md` past the npm section, `public-docs/server/*`, `public-docs/security/*`, `docs/release.md`, `CHANGELOG.md`, and `CONTRIBUTING.md`.

Not read: `public-docs/reference/cli.md`, `public-docs/reference/mcp.md`, `public-docs/reference/configuration.md` beyond two searches, `public-docs/security/relay-encryption.md`, the Hub trigger and API pages, the `getpaseo/hub` repository, the registry's `REVIEW.md` and `PROTOCOL.md`, the website's terms, and Git history beyond the changelog (the clone was shallow).

Third-party plugins, read as evidence of what is possible and not as Paseo documentation: `maya8237/paseo-workflows` at `860c41badd8756efb0fabb116539c1e0284d011e` (server entry, run history, agent driver, graph canvas, design note); `MatteoEleouet/paseo-orchestrator` at `8044b0292b3b1fddbf651dec4c5feffd304b9010` (file list and a search of its hook and SDK use); `delirious6423/paseo-approvals` at `b8df881b49c81fb56fb021f6ffddfcc6a77eab29` (file list and manifest only).
