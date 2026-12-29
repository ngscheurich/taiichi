# Taiichi compared with `@getpaseo/workflows` and the Paseo Workflows plugin

> Research note, written 2026-12-27. It follows [paseo-plugin-approach.md](./paseo-plugin-approach.md) and answers two questions: what does Taiichi add to what already exists on Paseo, and could Taiichi be built on top of either existing piece? Like that note, it treats leaving Elixir and rewriting the UI as free.

## How to read this note

Every claim carries one of three marks.

- **[V]** Verified from a primary source, cited beside it.
- **[I]** My inference from verified facts. Nobody has tested it.
- **[N]** Not found, or not checked.

Nothing from any clone was run or installed. Citations are `path:line` under one of three prefixes:

| Prefix | Source | Version read |
| --- | --- | --- |
| `WF/` | `packages/workflows/` in `getpaseo/paseo`, published to npm as `@getpaseo/workflows` | Commit `9cb4888d517dfbe53238f9470aab9ee560ccb66f`. Its `package.json` says `0.4.0`, the latest version on npm on 2026-12-27. I read the repository source, not the npm tarball. |
| `MP/` | `maya8237/paseo-workflows`, listed in the Paseo registry as `maya8237/workflows` | Commit `860c41badd8756efb0fabb116539c1e0284d011e`, tag `0.0.9`. The registry record pins the same commit (`getpaseo/plugins` at `9b6179efc38e02c33927ecd6f98720c600fe921b`, `plugins/maya8237/workflows.json:6`). |
| `HUB/` | `getpaseo/hub` | Commit `318a13cfb000a281722edd495158962fea024cb5`, `package.json` version `0.12.0`. |

Taiichi's rules are cited from `GLOSSARY.md`, `docs/phase-1.md`, and `docs/phase-2.md` in this repository.

Both compared projects use the words "workflow", "step", "state", "gate", "outcome", and "run" for their own things. This note keeps those words when it names their things and uses the glossary's terms for Taiichi's. "The library" means `@getpaseo/workflows`. "The plugin" means `maya8237/paseo-workflows`.

## Summary

1. **Neither one is Taiichi, and they miss it in opposite directions.** [I] The library is a routing engine with no opinion on people, code, or Git. The plugin is a coding-and-delivery product with almost no routing: each node has two exits, `next` and `failure` (`MP/shared/builder.ts:79`). Taiichi sits between them: richer routing than the plugin, and far more opinion about people and work than the library.
2. **The library covers Taiichi's routing and little else.** [V] It has states, declared outcomes routed by `on:`, human gates, one stored attempt per visit to a step, and deploy-time validation with paths (`WF/src/ir.ts:201-246`, `WF/src/index.ts:265-279`). [V] It has no definition versions, no notion of an **Artifact**, no **Andon**, no **Inspection**, no **Project** or **Task**, and it ships no durable store: the host must implement `WorkflowStore` (`WF/src/index.ts:439-528`).
3. **Two of the library's rules contradict Taiichi's.** [V] Every cycle must contain a step with `max_loops` and an `on_max_loops_exceeded` route (`WF/src/internal/machine.ts:4-11`). [V] An agent that fails ends the run as `failed`, and nothing reopens a failed run (`WF/src/internal/engine.ts:510-525`, `WF/src/index.ts:670-675`). Taiichi's **Rework** has no count limit, and its **Runs** "have no failed status" (`docs/phase-2.md:114`).
4. **The plugin cannot become Taiichi without replacing its model.** [V] It has no person-performed step, no labeled choice between successors, no stored record per step, one JSON file of at most 100 runs, and it cancels every active run when the plugin restarts (`MP/shared/builder.ts:27-28`, `MP/server/run-history.ts:35-58`). [V] One author wrote all 63 commits in ten days (GitHub API, 2026-12-27).
5. **Recommendation on the evidence: option (c), a Taiichi plugin with its own engine,** borrowing ideas from the library and Paseo API usage from the plugin. [I] The library would supply a transition resolver of about 200 lines and attempt bookkeeping, at the cost of a store to write, two rules to work around, and a dependency that is four weeks old with five releases. The reasoning is under [Three options](#3-three-options).
6. **What is distinctive about Taiichi survives the comparison.** [I] A person and an **Agent** as interchangeable **Operators** of the same **Station**; **Rework** derived from the **Routing** and requiring an **Artifact**; the **Inspection** loop inside one **Operation**; the **Andon** in place of a failed **Run**; and the immutable **Factory Version**. What is not distinctive: a state machine over coding agents, a hold for a person, a worktree per run, schedules, and notifications.

## What each one is

### `@getpaseo/workflows`

- [V] "The workflow engine library behind Paseo automations. You write a workflow in TypeScript or YAML, and the engine runs it against a store, runner and gate sink that your host supplies" (`WF/README.md:3`).
- [V] Its entry points are the engine and host interfaces, a TypeScript DSL, a YAML compiler, the compiled form with `validateWorkflowIR`, and a testing kit with an in-memory store, fake runner, fake gate sink, and fake clock (`WF/README.md:5-11`).
- [V] Its dependencies are `ajv`, `js-yaml`, and `zod` (`WF/package.json:50-54`). Its source imports no `node:` module and reads no `process` value (search of `WF/src`). It calls `globalThis.fetch` when an engine is created (`WF/src/internal/engine.ts:184`).
- [V] Apache-2.0 (`WF/package.json:5`).
- [V] The host supplies five things: a `WorkflowStore`, an `AgentRunner`, a `GateSink`, an integration registry, and a `Clock` (`WF/src/index.ts:624-642`).

### How Hub uses the library

- [V] Hub depends on the exact version `0.4.0` (`HUB/package.json:67`).
- [V] Hub implements the three host interfaces itself: `HubWorkflowStore` over its database (`HUB/src/workflows/hub-store.ts:230`, 1,831 lines), `HubAgentRunner` (`HUB/src/workflows/hub-agent-runner.ts`, 1,022 lines), and `HubGateSink` (`HUB/src/workflows/hub-gate-sink.ts:17`).
- [V] Hub runs it for "`version: 2` workflows" from a single worker loop that owns "all step execution, signal delivery, completions, wait expirations, and deadline cancellations" (`HUB/src/workflows/v2-engine.ts:84-88`).
- [V] Hub builds an engine for the workflow revision a run belongs to. A comment at the construction site says a queued wakeup "runs the next in line on its own revision, not this engine's" (`HUB/src/workflows/v2-engine.ts:1222-1232`).
- [V] Hub's gate sink only writes log lines and calls optional subscribers (`HUB/src/workflows/hub-gate-sink.ts:24-67`). [N] I found no HTTP route or page in Hub that resolves a gate: `resolveGate` appears only in the two stores and in a pass-through wrapper (`HUB/src/workflows/v2-engine.ts:1552`).
- [V] Hub's changelog says hosted configuration "centers on organization-level, single-agent triggers", "while advanced multi-step workflows remain runnable as YAML" (`HUB/CHANGELOG.md:123`). [N] I found no multi-state workflow, gate, or `max_loops` example in Paseo's public Hub docs (search of `public-docs/` at the Paseo commit).
- [I] Multi-step workflows with gates are built into Hub's engine but are not yet a documented product surface.

### Is the library usable from a plugin's server entry?

- [I] Yes. It is pure JavaScript with three pure-JavaScript dependencies and no Node or Hub import, so esbuild can bundle it into a plugin's server bundle. Paseo's plugin compiler bundles everything except its own SDK modules and `zod` (`packages/server/src/server/plugins/compiler-build.ts:368-396` at the Paseo commit). Untested.
- [V] Nothing in it reaches a hosted service. Triggers, connections, credentials, and `fetch` are all injected by the host, and each has a no-op default (`WF/src/internal/engine.ts:74-88`, `:181-185`).
- [V] The plugin must supply the store. The only one in the package is `createMemoryWorkflowStore`, under `/testing` (`WF/src/testing.ts:286`).
- [V] The library is documented only by its own README. No other Markdown file in the Paseo repository names it (search at the Paseo commit).

### The Paseo Workflows plugin

- [V] "Turn a task into a visual workflow of Paseo agents, checks, decisions, and reusable steps" (`MP/README.md:3`). MIT (`MP/package.json:7`). It requires Paseo `>=0.19.0` (`MP/paseo-plugin.json:5-7`).
- [V] It ships two workflows by default, "Default" and "Git Repair" (`MP/shared/builder.ts:214-217`). Default runs "an implementation and verification loop"; Git Repair "runs delivery and CI feedback" (`MP/docs/DESIGN.md:5`).
- [V] It does not use `@getpaseo/workflows`. Its dependencies are `smol-toml`, `yaml`, and `zod` (`MP/package.json:40-44`), and it has its own runner (`MP/server/graph-runner.ts`).
- [V] It drives Paseo through the plugin SDK: `workspace.agents.create`, `agent.run`, `agent.waitForFinish`, `agent.timeline.subscribe`, `agent.respondToPermission`, and `agent.archive` (`MP/server/agents.ts:108-118`, `:161-199`, `:132`).

## 1. Feature by feature

Each cell says **present**, **partial**, **absent**, or **conflicts**, then how.

### Definitions

| Taiichi concept or rule | `@getpaseo/workflows` | `maya8237/workflows` |
| --- | --- | --- |
| **Factory**: a state machine of **Stations** (`GLOSSARY.md:7-8`) | **Present.** [V] `WorkflowIR` has `initial` and `states` (`WF/src/ir.ts:219-232`). | **Present.** [V] A `workflow` has a `graph` with `entry` and up to 100 `nodes` (`MP/shared/builder.ts:74-101`). An older fixed-order `steps` form is still accepted (`:100`). |
| **Routing** written as YAML, with `start` and `next` (`docs/phase-1.md:42-46`) | **Present, in another shape.** [V] YAML with `initial`, `states`, and `on:` per step (`WF/src/yaml.ts:107-170`, `WF/README.md:27-37`). | **Partial.** [V] No text format. A canvas edits a JSON record (`MP/docs/REFERENCE.md:3`). |
| **Factory Version**: an unchangeable snapshot on every save (`GLOSSARY.md:15-16`) | **Absent.** [V] `version: 1` is the format's version (`WF/src/ir.ts:220`). The engine keeps one definition per ID and replaces it on registration (`WF/src/internal/engine.ts:192-201`). | **Partial.** [V] Each save pushes the previous copy of every changed workflow onto one history list, cut to 200 entries across all workflows; a version can be restored (`MP/server/catalog.ts:13`, `:89-93`, `:107-130`). Old entries fall off, and a version has no ID of its own beyond the catalog revision. |
| A **Run** is pinned to one **Factory Version** (`GLOSSARY.md:38`) | **Absent in the library, possible for the host.** [V] A run stores `workflowId` only, and each advance looks the definition up by that ID (`WF/src/index.ts:324-327`, `WF/src/internal/engine.ts:1053`). [V] Hub pins by building an engine per revision (`HUB/src/workflows/v2-engine.ts:1228`). | **Partial.** [V] A run stores a SHA-256 hash of its definition and resources, not the definition. Resuming is refused when the hash differs: "Restore that configuration to resume this run" (`MP/server/runs.ts:263-269`, `MP/server/run-history.ts:17`). |
| **Station** (`GLOSSARY.md:19-20`) | **Present.** [V] Five step kinds: `agent`, `integration`, `wait_workflow`, `gate`, `sleep` (`WF/src/ir.ts:201-206`). | **Present.** [V] Four node kinds, `step`, `condition`, `retry`, and `legacy-delivery`, over a fixed list of 14 stages such as `plan`, `implement`, `review`, `push`, and `custom` (`MP/shared/builder.ts:6-9`, `:76`). |
| **Disposition**: a labeled choice among several successors (`GLOSSARY.md:23-24`) | **Present.** [V] An agent step declares `outcomes`; a gate's choice IDs are its outcomes; `on:` routes each one (`WF/README.md:15-25`, `WF/src/internal/outcomes.ts:82-98`). | **Absent.** [V] A node has exactly `next` and an optional `failure` (`MP/shared/builder.ts:79`). A reviewer's `APPROVE` or `BLOCK` is matched in its reply text (`MP/server/isolated-runner.ts:94-104`). |
| Completing at a **Station** with several successors requires a **Disposition** (`docs/phase-1.md:54`) | **Present.** [V] `completeAgentStep` throws on an outcome the step does not declare, and the step stays running (`WF/src/internal/engine.ts:1490-1494`). A gate refuses an unknown choice (`:1512-1517`). | **Absent.** |
| **Rework** is derived: a route back to a **Station** that every route passes through, or one the **Run** has visited (`GLOSSARY.md:27-28`, `docs/phase-1.md:48`) | **Absent.** [V] Any route may target any state. The only rule about cycles is the loop bound (`WF/src/internal/machine.ts:4-11`). | **Absent.** [V] A cycle is legal only through a `retry` node (`MP/shared/graph.ts:26-36`). |
| Choosing **Rework** requires an **Artifact** saying why (`docs/phase-1.md:55`) | **Absent.** [V] A gate resolution carries an optional `note` (`WF/src/index.ts:304-308`). | **Absent.** [V] A failure's text is carried forward automatically as `feedback` (`MP/server/graph-runner.ts:24-28`). |
| **Rework** has no count limit. [I] Neither phase document defines one. | **Conflicts.** [V] `validateWorkflowIR` refuses "a cycle in which no step has a loop limit" and "`max_loops` without `on_max_loops_exceeded`" (`WF/README.md:104-105`). | **Conflicts.** [V] A `retry` node needs `maxVisits`, from 1 to 100 (`MP/shared/builder.ts:81`, `MP/shared/graph.ts:15`). |
| **Final Station**: no successors; reaching it completes the **Run** (`GLOSSARY.md:31-32`) | **Partial.** [V] There is no end state. A route's target is either `{ next }` or `{ terminal: "done" \| "failed" \| "cancelled" }` (`WF/src/ir.ts:48-54`). | **Partial.** [V] A `next` of `null` ends the workflow (`MP/server/graph-runner.ts:63-66`). There is no named end node. |
| Validation returns path-addressed errors; unknown keys are errors (`docs/phase-1.md:43-45`) | **Present, less one check.** [V] Issues are `{ path, message }` (`WF/src/ir.ts:234-246`); schemas are strict (`:431-456`); YAML errors carry a path (`WF/src/yaml.ts:43-52`). [N] I found no check for unreachable states. | **Partial.** [V] Validation returns one sentence for the first problem found (`MP/shared/builder.ts:270-395`). It does refuse disconnected nodes (`MP/shared/graph.ts:18-25`). |

### Runs and Operations

| Taiichi concept or rule | `@getpaseo/workflows` | `maya8237/workflows` |
| --- | --- | --- |
| **Run** (`GLOSSARY.md:37-38`) | **Present.** [V] `WorkflowRunSnapshot`, with statuses `queued`, `running`, `waiting`, `paused`, `done`, `failed`, `cancelled` (`WF/src/index.ts:212-219`, `:324-346`). | **Present.** [V] A stored run with nine phases, among them `approval`, `agent_input`, `agent_stopped`, and `agent_failed` (`MP/shared/workflow.ts:43`). |
| A **Run** ends completed or scrapped; there is no failed status (`docs/phase-2.md:114`) | **Conflicts.** [V] `failed` is a final status. A runner error, an agent error, an output that fails its schema, and an unrouted result all reach it (`WF/src/internal/engine.ts:453-455`, `:510-525`, `:585-587`, `:1478-1488`). No engine method reopens a failed run; `cancel` returns it unchanged (`WF/src/index.ts:670-675`). | **Conflicts.** [V] An error ends the run as `failed`, and only a `cancelled` run can resume (`MP/server/runs.ts:714-715`, `:737`). |
| A **Task** may have several concurrent **Runs** (`docs/phase-1.md:52`) | **Present.** [V] Without a subject key nothing limits runs. With one, the workflow chooses `signal`, `queue`, `ignore`, or `cancel_previous` (`WF/src/ir.ts:46`, `WF/src/internal/engine.ts:1392-1421`). | **Partial.** [V] One active run per Git checkout root, new worktree or not: "A workflow is already active in this checkout" (`MP/server/runs.ts:332-334`). |
| **Scrapped**: an **Operator** gave up on the **Run** (`GLOSSARY.md:41-42`) | **Partial.** [V] `cancel(runId, reason?)` ends a run as `cancelled` with a reason string and no actor (`WF/src/index.ts:675`, `WF/src/internal/engine.ts:1210-1256`). | **Partial.** [V] `stop` aborts the run to `cancelled`, which can be resumed; no actor is stored (`MP/server/runs.ts:78-86`, `:714-715`). |
| **Operation** history, with a new **Operation** on each return through **Rework** (`GLOSSARY.md:45-46`) | **Present.** [V] Every start of a step adds a `StepAttemptRecord` with an attempt number, status, outcome, output, error, and start and finish times; the run keeps them all (`WF/src/index.ts:265-279`, `:335`). | **Absent as records.** [V] The run keeps a visit counter per node, the last 80 event titles, and the last 100 log messages (`MP/server/graph-runner.ts:5`, `:77`, `MP/server/runs.ts:356-361`). |
| **Artifact**: kept, and visible to later **Operations** (`GLOSSARY.md:49-50`) | **Partial.** [V] A step's `output` is a JSON object, checked against an optional schema, and readable by later steps as `steps.<id>.outputs.<path>` (`WF/src/internal/engine.ts:539-553`, `WF/src/ir.ts:274-281`). Expressions see only the latest completed attempt of each step (`WF/src/internal/expression-context.ts:23-29`). | **Partial.** [V] Each agent's last message is appended to one context string, cut to its last 64,000 characters, and included in later prompts (`MP/server/runs.ts:448-449`, `:473`). Nothing is kept per step. |
| `artifact: required` holds the **Operation** open (`docs/phase-1.md:47`) | **Partial.** [V] `outputSchema` can require content, but a mismatch fails the run (`WF/src/internal/engine.ts:539-544`). | **Absent.** |
| An **Agent** submits its **Artifact** explicitly, through a tool (`docs/phase-2.md:77`) | **Partial.** [V] `completeAgentStep({ runId, executionId, outcome, output })` is the call a host's tool would make (`WF/src/index.ts:596-602`, `WF/README.md:51`). The tool itself is the host's. | **Absent.** [V] The agent's final message is the result (`MP/server/agents.ts:259-262`, `:307`). |
| **Operator** recorded on every **Operation** (`docs/phase-1.md:37`) | **Partial.** [V] A gate resolution has an optional `actor` string (`WF/src/index.ts:297-302`). An agent attempt records an `executionId`, not who performed it (`:265-279`). | **Partial.** [V] The run lists each agent's name and step (`MP/shared/workflow.ts:14-18`). A push approval records nobody (`MP/server/runs.ts:741-750`). |
| A **Station** performed by a person, who does work and writes an **Artifact** (`GLOSSARY.md:58`, `docs/phase-1.md:68`) | **Partial.** [V] A `gate` step shows a title, a summary, and choices, and takes a choice and an optional note (`WF/src/ir.ts:187-193`). It models a decision, not work. | **Absent.** [V] A step is an agent stage or a command stage (`MP/shared/builder.ts:27-28`, `:360-365`). A person only approves a push or types in an agent's chat. |
| Waiting for a person for days | **Present.** [V] A gate without `timeout` has no `wakeAt`, so `tick()` never expires it; the wait is a stored record (`WF/src/internal/engine.ts:871-891`). | **Partial.** [V] The one hold is a promise in memory (`MP/server/runs.ts:68`, `:509-517`). A plugin restart cancels the run (`MP/server/run-history.ts:48-58`). |
| Each transition is persisted before it is acknowledged; state is rebuilt on boot (`docs/phase-1.md:60`) | **Partial.** [V] The store contract defines each write as atomic and says which caller wins (`WF/src/index.ts:455-495`). The library ships no durable store. [V] The engine keeps nothing but the registered definitions and an in-flight set in memory (`WF/src/internal/engine.ts:187-190`). | **Partial.** [V] The whole run list is rewritten to `runs.json` at checkpoints, through a temporary file and a rename (`MP/server/run-history.ts:66-82`). On load, every active run becomes `cancelled`, resumable when it has a checkpoint (`:48-58`). |

### Agents

| Taiichi concept or rule | `@getpaseo/workflows` | `maya8237/workflows` |
| --- | --- | --- |
| **Agent**: defined once in the **Factory**, named by **Stations**, with `description`, `prompt`, `model`, and `tools` (`docs/phase-2.md:54-55`) | **Partial.** [V] Each agent step carries its own `prompt` and an inline `agent` of `provider`, `model`, `mode`, `thinkingOptionId`, and `options` (`WF/src/ir.ts:87-93`, `:150-169`). There are no named agents in a definition. `tools` on a step grants integration tools, not provider tools (`WF/src/index.ts:176-191`). | **Present, less tools.** [V] A shared library of named agents with `provider`, `mode`, `instructions`, and `skills`; a node names one by `agentId` (`MP/shared/builder.ts:38-46`, `:60`). The model is part of the provider string (`MP/server/agents.ts:84-102`). |
| `tools` as an allowlist; a call outside it is denied, not prompted (`docs/phase-2.md:59`, `:79`) | **Absent.** [V] `options` passes through to the runner untouched (`WF/src/ir.ts:92`). | **Absent.** [V] Only a provider `mode` is set (`MP/server/agents.ts:107-115`). In "automatic" runs the plugin answers every permission request with `deny` (`:148-160`). |
| The **Agent** starts when the **Run** arrives (`docs/phase-2.md:75`) | **Present.** [V] `driveRun` starts each step as the run reaches it (`WF/src/internal/engine.ts:1039-1098`). | **Present.** [V] (`MP/server/graph-runner.ts:107-109`). |
| A fresh session on each **Rework** return (`docs/phase-2.md:78`) | **Host's choice.** [V] A step may set `continuation: { mode }`, passed to the runner (`WF/src/ir.ts:95-97`). Hub reads the mode `"conversation"` (`HUB/src/workflows/hub-agent-runner.ts:633`). | **Present.** [V] Every agent call creates a new Paseo agent (`MP/server/agents.ts:108`). |
| **Activity**: messages, tool calls, and denials, shown live (`GLOSSARY.md:61-62`) | **Absent.** [V] The `AgentRunner` interface has `start`, `cancel`, and optional `canStart` and `inspect` (`WF/src/index.ts:570-580`). | **Partial.** [V] The run screen opens each agent's Paseo chat (`MP/README.md:3`). The plugin stores none of it. |
| **Andon**: the **Operation** stays open after the **Agent** cannot complete it; the cause is stored (`GLOSSARY.md:65-66`, `docs/phase-2.md:113`) | **Absent.** [V] A failed agent step fails the run (`WF/src/internal/engine.ts:625-627`). The nearest thing is a start result of `pending`, which parks a step whose agent could not start and retries it later (`WF/src/index.ts:564-568`, `WF/src/internal/engine.ts:621-623`). | **Partial.** [V] On `turn_failed` or `turn_canceled` the run moves to `agent_failed` or `agent_stopped` and waits "for a new message in its Paseo chat" (`MP/server/agents.ts:135-147`, `:183-186`, `MP/server/runs.ts:460-463`). The pause lives in memory and does not survive a restart (`MP/server/run-history.ts:48-58`). |
| **Andon** actions: retry, retry fresh, complete it yourself, scrap (`docs/phase-2.md:108-112`) | **Absent.** | **Partial.** [V] Retry by sending the agent a message; stop the run. [N] I found no fresh retry and no way for a person to complete the step. |
| Resume interrupted **Agents** on boot, at most twice (`docs/phase-2.md:120-122`) | **Host's job.** [V] `AgentRunner.inspect` is declared (`WF/src/index.ts:579`), and the engine never calls it (search of `WF/src/internal/engine.ts`). | **Absent.** [V] Runs are cancelled on load (`MP/server/run-history.ts:48-58`). |
| Session ID and cost per **Operation** (`docs/phase-2.md:125`) | **Partial.** [V] An attempt stores an `executionId` (`WF/src/index.ts:270`). No cost. | **Absent.** [N] No use of usage or cost found in `MP/server`. |

### People in the loop

| Taiichi concept or rule | `@getpaseo/workflows` | `maya8237/workflows` |
| --- | --- | --- |
| **Inspection**: a hold on the **Agent**'s **Operation** after it submits (`GLOSSARY.md:69-70`) | **Partial.** [I] A `gate` step placed after an agent step gives a hold with choices. It is a second step, not a hold on the first. | **Partial.** [V] One built-in hold: approval of a push, tied to a commit SHA and branch (`MP/server/runs.ts:500-528`). No hold on a plan or on any other step. |
| Approve (`docs/phase-2.md:87`) | **Partial.** [I] A gate choice routed onward. | **Partial.** [V] `workflow.approve-push` (`MP/shared/workflow.ts:113`). |
| Edit and approve; the last draft is kept beside the approved **Artifact** (`docs/phase-2.md:88`, `:96`) | **Absent.** | **Absent.** |
| Request changes: feedback resumes the same session in the same **Operation**; every draft and piece of feedback is kept (`docs/phase-2.md:89`, `:92`) | **Partial.** [I] A gate choice routed back to the agent step, with the note readable as `gate.note` (`WF/src/ir.ts:282-287`) and `continuation` asking the runner to keep the conversation. It is a new attempt, and it counts toward `max_loops`. | **Absent for a person.** [V] The automated reviewer's `BLOCK` feeds a fix round, up to `rounds` (`MP/server/isolated-runner.ts:79-115`). |
| Take over: the person completes the **Operation** (`docs/phase-2.md:90`) | **Partial.** [I] Nothing stops the host from calling `completeAgentStep` with a person's work; the engine does not know who called (`WF/src/index.ts:596-602`). | **Absent.** |
| A decision from a stale page is refused; so is approval after the worktree changed (`docs/phase-2.md:93`) | **Absent.** [V] A gate is refused only when it is no longer open (`WF/src/internal/engine.ts:1509-1511`). | **Partial, for pushes only.** [V] The approval names a `gateId`, and the push is refused when "The branch or working tree changed while push approval was pending" (`MP/server/runs.ts:741-746`, `MP/server/delivery.ts:169`). |
| Review of code by a person, ending in a **Disposition** (`docs/phase-2.md:27-31`) | **Partial.** [I] A gate with `approved` and `rejected` choices. | **Absent.** [V] Review is an agent stage (`MP/server/isolated-runner.ts:89-104`). |
| The worktree's diff, shown to the person (`docs/phase-2.md:85`, `:94`) | **Absent.** | **Absent.** [V] No client file mentions a diff (search of `MP/client`). The reviewer agent is told to read `git diff HEAD` (`MP/server/isolated-runner.ts:92`). |
| **Notification** when a **Run** needs a person or completes (`GLOSSARY.md:73-74`, `docs/phase-2.md:131-135`) | **Partial.** [V] `GateSink` calls the host when a gate opens, resolves, or expires (`WF/src/index.ts:582-586`). Nothing announces a run's end. | **Partial.** [V] Two notifications: a run started by a chat agent, and an agent's question (`MP/index.server.ts:77`, `MP/server/runs.ts:469-471`). [N] I found none for completion, failure, or a waiting approval. |

### Work and code

| Taiichi concept or rule | `@getpaseo/workflows` | `maya8237/workflows` |
| --- | --- | --- |
| **Project**, with a default **Factory** (`GLOSSARY.md:79-80`) | **Absent.** | **Partial.** [V] Per-project variables, overrides, and project-only workflows, keyed by Paseo `projectId` (`MP/shared/builder.ts:110-121`, `:93`). [N] No default workflow per project found. |
| **Task**: a unit of work that several **Runs** carry (`GLOSSARY.md:83-84`) | **Partial.** [V] A run has a `subjectKey` and `subjectData` (`WF/src/index.ts:329-330`). [I] They could hold a **Task**'s identity. | **Absent.** [V] A run takes a free-text `objective` (`MP/shared/workflow.ts:53`). A `fetch` stage can ask an agent to read an issue through the provider's MCP tools (`MP/server/isolated-runner.ts:44-56`). |
| A Git worktree per **Run**, on a named branch from `HEAD` (`docs/phase-2.md:64`) | **Partial.** [V] A step may declare `target.worktree` with modes `branch-off`, `checkout-branch`, and `checkout-pr`; the engine passes it to the runner and does no Git itself (`WF/src/ir.ts:75-85`, `WF/src/internal/engine.ts:657`). | **Present, optional.** [V] `git worktree add -b paseo/<kind>-<id> <dir> HEAD` (`MP/server/runs.ts:391-395`). The default is the current checkout (`MP/shared/workflow.ts:49`). |
| Taiichi commits when each **Operation** completes (`docs/phase-2.md:66`) | **Absent.** | **Partial.** [V] `commit` is one stage of delivery, and agents are told to "Leave changes unstaged and do not commit" (`MP/shared/builder.ts:7`, `MP/server/isolated-runner.ts:20`). |
| The worktree is removed and the branch kept when the **Run** ends (`docs/phase-2.md:64`) | **Absent.** | **Absent.** [N] The only `worktree remove` in `MP/server` cleans up a temporary checkout for "Execute step" (`MP/server/runs.ts:125`). |
| Checks that work stayed on the **Run**'s branch (`docs/phase-2.md:67`) | **Absent.** | **Present.** [V] The plugin compares `HEAD` and the branch around each step and stops with "A workflow step changed the branch or HEAD" (`MP/server/isolated-runner.ts:29-35`). |

## 2. What each has that Taiichi does not

### `@getpaseo/workflows`

- [V] **Agents report outcomes.** A step lists its outcomes; the agent reports one; an undeclared one is refused and "the step stays running, so the agent can report again" (`WF/README.md:51`). Taiichi defers this to issue #11 (`docs/phase-2.md:56`).
- [V] **Conditions.** `when` skips a step, with an `on_skipped` route (`WF/src/ir.ts:122`, `WF/src/internal/engine.ts:970-993`).
- [V] **Expressions and templates** over run inputs, the triggering event, earlier steps' outcomes, outputs, and attempt counts, and the last gate's choice, note, and actor (`WF/src/ir.ts:256-291`).
- [V] **Timeouts with their own route** on gate, integration, and `wait_workflow` steps (`WF/README.md:55-61`). Taiichi has "no automatic timeout" (`docs/phase-2.md:107`).
- [V] **Sleep steps**, for a duration or until a time (`WF/src/ir.ts:195-199`).
- [V] **Workflows that wait on other workflows**: `wait_workflow`, `publish`, and `dispatchIfMissing` (`WF/src/ir.ts:179-185`, `:213-217`).
- [V] **Integration steps** that call out and can suspend until an event arrives, with credentials minted for a step and revoked after (`WF/src/index.ts:143-174`, `WF/src/internal/engine.ts:257-295`).
- [V] **Triggers**: a workflow names the events that start it, with filters and recurrence (`WF/src/ir.ts:56-66`, `WF/src/internal/engine.ts:1258-1287`).
- [V] **Subject keys**: one live run per subject, with four conflict policies (`WF/src/ir.ts:46`).
- [V] **Step limits** across runs: `concurrency` and `pace` (`WF/README.md:67-96`). Taiichi defers limits on concurrent **Agents** (`docs/phase-2.md:159`).
- [V] **Pause and resume** of a run (`WF/src/index.ts:668-669`).
- [V] **Typed run inputs** with defaults and choices (`WF/src/ir.ts:68-73`).
- [V] **A TypeScript DSL** in which "an `on` key that is not a declared outcome is a type error" (`WF/README.md:49`).
- [V] **A testing kit**: fake clock, fake runner, fake gate sink, memory store (`WF/src/testing.ts:40`, `:146`, `:182`, `:286`). The package has 131 test cases in eight files (count of `it(` and `test(` in `WF/test`).

### `maya8237/workflows`

- [V] **A visual editor**: a draggable node canvas built from React Native views (`MP/client/graph-canvas.tsx`, 419 lines).
- [V] **Command steps and conditions**: a node can run shell commands and branch on whether they pass (`MP/server/runs.ts:550-561`, `MP/shared/builder.ts:32-36`).
- [V] **Hooks** before and after any step (`MP/server/steps.ts:70-80`).
- [V] **A shared library** of agents, skills, hooks, and reusable nodes, with per-project overrides (`MP/shared/builder.ts:211-223`, `:110-121`).
- [V] **Discovery of provider-native** agents, skills, and hooks from Claude Code and Codex configuration (`MP/docs/REFERENCE.md:25-27`).
- [V] **Workflows that call workflows**, with a different target for GitHub and GitLab remotes (`MP/server/graph-runner.ts:96-106`, `MP/shared/builder.ts:62`).
- [V] **Git delivery**: branch, commit, push, open a pull or merge request, watch CI jobs, and repair failures in a bounded loop (`MP/shared/builder.ts:18`, `MP/docs/DESIGN.md:9`). Taiichi "never merges" and never pushes (`docs/phase-2.md:64`).
- [V] **Schedules**: one-time, daily, and weekly, with time zones (`MP/docs/REFERENCE.md:5`).
- [V] **Automatic mode**, which runs without questions and skips push approval (`MP/docs/REFERENCE.md:41`).
- [V] **Agent tools for managing workflows**: with a setting on, a chat agent gets `paseo_workflows_*` tools to read configuration, edit workflows, and start runs (`MP/index.server.ts:110-117`, `MP/server/agent-tools.ts:166`).
- [V] **Checks that read-only steps stayed read-only**: the plugin compares a Git tree hash before and after the planner, reviewer, and fetcher (`MP/server/isolated-runner.ts:36-42`, `:62`, `:99`).
- [V] **Rerun with the same or changed inputs** (`MP/docs/REFERENCE.md:5`).

## 3. Three options

### (a) Use the plugin as it is, or contribute to it

**As it is.** [I] It does not do what Phase 1 and Phase 2 set out to do. The Phase 2 goal needs a person inspecting a plan, a person reviewing code, and a **Rework** route chosen by that person (`docs/phase-2.md:7`). The plugin has no step a person performs and no choice a person makes between successors. Its one hold guards a push, which Taiichi never does.

**Contributing.** The gap is in the model, not at the edges:

- [V] Two exits per node. Adding labeled **Dispositions** changes the node schema, the validator, the runner, and the canvas (`MP/shared/builder.ts:74-84`, `MP/shared/graph.ts:5-37`, `MP/server/graph-runner.ts:23-143`).
- [V] No record per step. **Operations**, **Artifacts**, and **Operators** would be new storage, and the store is one JSON file holding at most 100 runs (`MP/server/run-history.ts:35-39`).
- [V] A run is a single `async` function holding its place on the call stack, with holds as in-memory promises (`MP/server/runs.ts:363-728`, `:509-517`). A hold that lasts days and survives a restart needs that turned into stored state.
- [V] One active run per repository (`MP/server/runs.ts:332-334`). Taiichi allows concurrent **Runs** of one **Task**.

**Maintenance.** [V] Created 2026-12-11; last push 2026-12-20; 63 commits, all by one author; 8 pull requests, all the author's own; no issues; 1 star and no forks (GitHub API, 2026-12-27). Version `0.0.9`, MIT. It has 24 test files (`MP/test`). The registry record shows review status `passed` and `score` 4 (`plugins/maya8237/workflows.json:22-24`). [N] I did not look up the score's scale.

**My read:** not a base. It is useful as a worked example: how to drive agents and wait on turns (`MP/server/agents.ts`), how to draw a graph without SVG (`MP/client/graph-canvas.tsx`), and how to guard a checkout (`MP/server/isolated-runner.ts`). MIT permits copying from it with the notice kept.

### (b) Build a Taiichi plugin on `@getpaseo/workflows`

**What the library's model expresses directly**

- **Stations** as states, and the **Routing** as `on:` routes. Taiichi's YAML is not the library's, so Taiichi keeps its own parser and emits `WorkflowIR`. [V] `validateWorkflowIR` takes plain JSON (`WF/src/ir.ts:615-618`).
- **Dispositions** as declared outcomes, refused when undeclared (`WF/src/internal/engine.ts:1490-1494`).
- A new **Operation** for each arrival at a **Station**, as an attempt record with times and status (`WF/src/index.ts:265-279`).
- Concurrent **Runs** (no subject key).
- **Scrapped**, as `cancel` with a reason.
- Waiting indefinitely, as a stored wait with no `wakeAt`.
- **Agents** choosing a **Disposition**, which Taiichi has deferred.
- Limits on concurrent **Agents**, which Taiichi has deferred.

**What needs a layer on top**

- **Factory Version** and pinning. Register each version under its own workflow ID, or build an engine per **Run** as Hub does. Storage of versions is Taiichi's.
- **Final Station.** Compile a route into a **Final Station** as `{ terminal: "done" }`, and keep the **Station**'s name and description in Taiichi's own data.
- **Rework.** Taiichi's compiler computes which routes are **Rework** and enforces the **Artifact** rule before it reports an outcome to the engine.
- **A person-performed Station.** [I] A gate is the wrong fit: its result is a choice, a note, and an actor. A better fit is an `agent` step whose runner hands the work to a person and later calls `completeAgentStep` with the **Disposition**. The engine does not care what performs an agent step. Every **Station** then compiles to an `agent` step, and gates go unused.
- **Artifact**, **Operator**, **Activity**, **Project**, **Task**, worktrees, commits, diffs, and **Notifications**: all Taiichi's own tables and code, keyed by the engine's run and attempt IDs.
- **Inspection.** [I] It must happen inside one attempt, because requested changes are "a loop within one **Operation**" (`docs/phase-2.md:92`). The runner keeps the attempt `running` while drafts, feedback, and decisions pass, and completes it only on approval. [V] The engine allows this: agent steps never time out in the engine (`WF/README.md:61`).
- **Andon.** [I] The same device. The runner must never report a failure to the engine, because that ends the run. It records the **Andon** itself and leaves the attempt `running` until a person retries, takes over, or scraps.
- **A SQLite store.** [V] `WorkflowStore` has 22 required methods and two optional members, several with atomicity rules spelled out in comments (`WF/src/index.ts:440-528`). The in-memory reference runs from line 286 to the end of an 871-line file (`WF/src/testing.ts`). Hub's is 1,831 lines.

**What fights the library**

- **The loop bound.** [V] The Phase 1 **Factory** has the cycle `implement → review → implement`. The library refuses it unless a step in the cycle sets `max_loops` and routes `on_max_loops_exceeded` somewhere (`WF/src/internal/machine.ts:37-58`). [I] Taiichi would have to invent a number and a destination that its own model does not have. The schema accepts any positive integer (`WF/src/ir.ts:411`), so a very large one is a workaround, and it is a workaround.
- **The failed run.** [V] Several engine paths end a run as `failed` without asking: an unknown state, an unrouted result, an exception from the runner, a bad expression in `sleep.until` (`WF/src/internal/engine.ts:453-455`, `:585-587`, `:916-926`, `:1055-1061`). [I] Taiichi's layer must make each one unreachable or map `failed` to something its glossary lacks. A failed run cannot be continued.
- **Pause is not Andon.** [V] `pause` cancels the running agent and marks its attempt `cancelled`; `resume` starts a new attempt (`WF/src/internal/engine.ts:1627-1640`, `:1677-1679`). An **Andon** keeps the **Operation** open.
- **Vocabulary.** The engine's records say workflow, state, step, attempt, outcome, gate, and cancelled: most of the glossary's _Avoid_ lists. They stay inside the store, but every query crosses the translation.

**What is left for the library to do.** [I] After the layer, the library decides the next **Station** from a **Disposition**, numbers the **Operations**, and holds the status of the **Run**. Its transition resolver is one file of 207 lines (`WF/src/internal/machine.ts`). The parts that make the library substantial, which are integrations, credential leases, triggers, subject queues, published outputs, and step limits, are parts Taiichi does not use.

**Stability.** [V] First published 2026-11-29. Six versions on npm in four weeks: `0.0.0-stage`, `0.1.0`, `0.2.0`, `0.2.1`, `0.3.0`, `0.4.0` (`npm view @getpaseo/workflows time`, 2026-12-27). Ten commits touch the package, nine by the Paseo maintainer (GitHub API). The validator already carries messages for workflows "written for the old shape" of timeout routes (`WF/src/internal/outcomes.ts:121-145`). Its one known consumer pins an exact version. [N] I found no compatibility statement for the package.

**My read:** it can be done, and it buys little. Taiichi would write a store, a compiler, and every domain rule, and in exchange would not write a small transition function. It would also inherit two rules it must work around and a young dependency whose roadmap follows Hub's needs.

### (c) Build a Taiichi plugin with its own engine

- [I] Taiichi's engine rules are few and specific: derive **Rework** from dominators, require an **Artifact** where the definition or a **Rework** asks for one, hold an **Operation** open through **Inspection** and **Andon**, pin a **Run** to a **Factory Version**, and never fail a **Run**. None of them is in either existing piece, so all of them are written under any option.
- [I] What option (c) adds over (b) is the transition function and the bookkeeping of **Operations**, both of which exist today in `lib/taiichi/runs.ex` and are being rewritten regardless under the premise of this research.
- [I] What it avoids is the store contract, the loop bound, the failed status, and the dependency.
- **Worth borrowing as ideas,** not as a dependency:
  - [V] The store's claim rules: "only one caller can claim it, and a cancelled or paused run stays that way" (`WF/src/index.ts:485-490`).
  - [V] Refusing an undeclared outcome while leaving the step running (`WF/README.md:51`), for when **Agents** choose **Dispositions**.
  - [V] The `pending` result for an agent that could not start (`WF/src/index.ts:564-568`).
  - [V] The single-advancer warning: "Hosts must not advance the same run from two workers at once" (`WF/src/index.ts:656-658`).
  - [V] The plugin's tree-hash check that a read-only **Agent** changed nothing (`MP/server/isolated-runner.ts:36-42`).
  - [V] The plugin's handling of a turn that outlasts `waitForFinish`'s timeout (`MP/server/agents.ts:161-173`).
- **Cost:** Taiichi owns its engine's correctness alone, as it does today.

**My read:** (c) is the option the evidence supports, if the Paseo approach is taken at all. The first note's open question, "what does Taiichi add?", has an answer below, and that answer is exactly the part neither piece can supply.

## 4. What is distinctive about Taiichi, and what is not

**Distinctive.** Neither piece has these, and the library's model resists some of them.

- **A person and an Agent are interchangeable Operators.** A **Station** is a place where work is done; who does it is a property of the **Station**. A person can take over an **Agent**'s **Operation**. In the library a person appears only as a gate, which decides and does not work. In the plugin a person does not appear in the definition at all.
- **Rework is structural.** Taiichi derives it from the **Routing** and makes the person say why, in an **Artifact** the next **Operator** reads. The other two treat going back as a counted retry.
- **A Run does not fail; it stops and waits.** The **Andon** keeps the **Operation** open, stores the cause, and offers four ways forward. Both others have a final failed state.
- **Inspection is a loop inside one Operation,** with every draft and every piece of feedback kept, an edit recorded beside the **Agent**'s draft, and refusal of a decision made on stale evidence.
- **The Factory Version.** Every save is kept for good, and a **Run** names the one it uses, so an **Operation** by an **Agent** can be traced to the exact definition that produced it (`docs/phase-2.md:80`).
- **Artifacts and Operations as kept records.** The library keeps attempts and JSON outputs; the plugin keeps a text buffer. Taiichi keeps what was produced, by whom, at which **Station**, in order.
- **Task and Project.** A unit of work that outlives any one **Run** and can be run again through another **Factory**.

**Not distinctive.**

- A state machine that moves work between coding agents. Both have one.
- Labeled routes out of a step. The library has them, and lets agents choose, which Taiichi does not yet.
- A hold for a person. Both have one in some form.
- A definition in YAML with path-addressed validation errors. The library has it.
- A worktree per run on its own branch. The plugin has it, and Paseo itself has it.
- Notifications, schedules, and reaching the work from a phone. Paseo or the plugin has each.
- A visual editor. The plugin has one and Taiichi does not.
- Anything after the code is written: pushing, opening a pull request, watching CI. The plugin does this and Taiichi has chosen not to.

**In one sentence.** [I] Taiichi's distinct idea is the shop floor: named **Stations** where either a person or an **Agent** does recorded work, with stopping and sending back treated as normal events that leave a trail. The other two automate an agent loop and let a person approve it.

## 5. Open questions, and what was not read

### Open questions

1. **Does the owner want the things only the others have?** Timeouts, conditions, **Agents** choosing **Dispositions**, command steps, schedules, and delivery to a pull request are all absent from Phase 2. If several are wanted soon, the weight shifts a little toward (b) for the first three and toward borrowing from the plugin for the rest.
2. **Will Hub ship multi-step workflows with gates as a product?** The engine and the gate tables exist in Hub; the documented product is single-agent triggers. If it ships, Paseo will have an official answer to "a state machine over agents with holds for a person", and Taiichi's distinct points in section 4 become the whole case for it.
3. **Is an unbounded Rework a rule or an accident?** Neither phase document states it. Both other projects bound every cycle on purpose. If Taiichi wants a bound too, the largest conflict with the library goes away.
4. **Is "no failed Run" a rule Taiichi will keep** once **Agents** can fail in ways no person can fix? The library's design assumes not.
5. **Would the plugin's author take changes of this size?** Not asked. The repository shows no outside contribution to judge by.
6. **Does the library bundle and run inside a plugin subprocess?** Inferred from its imports and the plugin compiler's settings. Untested.

### Not read

- **Library.** `WF/src/dsl.ts` beyond its exports; `WF/src/yaml.ts` after line 300; `WF/src/internal/expression.ts`, `json-schema.ts`, `duration.ts`, and `integration-registry.ts`; `WF/src/testing.ts` beyond its exports and the start of the memory store; every test file, which I only counted. The npm tarball itself.
- **Hub.** Only `hub-gate-sink.ts` in full, the first 140 lines and the engine construction in `v2-engine.ts`, and searches. I did not read `hub-store.ts`, `hub-agent-runner.ts`, `v2-compile.ts`, Hub's `docs/design.md`, or its dashboard code. The claim that no route resolves a gate rests on a search for `resolveGate`, not on reading the routes.
- **Plugin.** Read in full: `shared/builder.ts`, `shared/workflow.ts`, `shared/graph.ts`, `shared/catalog.ts`, `shared/inputs.ts`, `server/runs.ts`, `server/graph-runner.ts`, `server/run-history.ts`, `server/catalog.ts`, `server/agents.ts`, `server/isolated-runner.ts`, and the `docs/` folder. Read in part or searched: `server/steps.ts`, `server/delivery.ts`, `index.server.ts`, `client/runs.tsx`. Not read: `server/schedules.ts`, `server/agent-tools.ts`, `server/github.ts`, `server/gitlab.ts`, `server/forge.ts`, `server/provider-library.ts`, the rest of `client/`, `OVERVIEW.md`, and the tests. Lines in `server/runs.ts` and `server/agents.ts` longer than about 270 characters were cut off when I read them.
- **Maintenance figures** come from the GitHub API and npm on 2026-12-27 and will date quickly.
