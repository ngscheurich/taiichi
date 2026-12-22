# Phase 2

Phase 2 introduces **Agents**. Like Phase 1, it is prototyping: these decisions are a starting point, not a contract; change them in code when building shows a better path. Terms are defined in [GLOSSARY.md](../GLOSSARY.md). Where this document is silent, [phase-1.md](./phase-1.md) still holds.

## Goal

A **Task** goes through this **Factory**. **Agents** plan and implement, a person inspects the plan, and a person reviews the code, with at least one **Rework** loop back to an **Agent**. Every transition is persisted:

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
```

Phase 1's rule that Taiichi does not touch the code repository no longer holds: **Agents** work in it.

## Factories

- A definition gains a top-level `agents` section beside `routing`. Each **Agent** accepts `description`, `prompt`, `model`, and `tools`; any other key is an error.
- A **Station** gains `agent`, which must name a defined **Agent**. A **Station** without one is performed by a person.
- `agent` on a **Station** without a successor is an error, because reaching a **Final Station** completes the **Run**. So is `agent` on one with several successors. **Agents** choosing a **Disposition** is deferred to [#11](https://github.com/ngscheurich/taiichi/issues/11).
- A **Station** gains `inspection: required`, valid only alongside `agent`. It is independent of `artifact`, so an **Inspection** may cover only a diff.
- `model` passes through to the Inference provider.
- `tools` holds abstract names that Taiichi maps for each provider: `read_repo` (`Read`, `Glob`, `Grep`), `write_repo` (`Edit`, `Write`) and `shell` (`Bash`). Provider-native rules such as `Bash(mix test *)` are allowed as an escape hatch. With any `Bash` rule, Claude Code also runs commands that it considers read-only, such as `ls -la`, without asking: a rule narrows what may change things, not what may be read. `run_tests` waits until a **Project** knows its test command.

## Projects and worktrees

- A **Project** gains an optional `repo_dir`, a local git checkout. Starting a **Run** on a **Factory** with **Agents** is refused when the **Project** has none.
- A **Run** gets its own git worktree when it starts, from `repo_dir`'s current `HEAD`, on branch `taiichi/run-<id>`. When the **Run** completes or is scrapped, the worktree is removed and the branch is kept. Taiichi never merges.
- Until its worktree is made, a **Run** is `starting`. On boot Taiichi deletes a **Run** that a crash left so, and removes the worktrees that a crash left behind as their **Runs** ended.
- Taiichi commits everything in the worktree when each **Operation** completes, with a message naming the **Run**, **Station**, and **Operator**. **Agents** may also commit mid-**Operation** if their `tools` allow it.
  - Commits must be on the **Run**'s branch. When the worktree has left it, the **Operation** does not complete: an **Agent**'s is an **Andon**, a person's an error, and both say how to go back. The **Run** cannot be scrapped either while commits outside its branch would be lost with the worktree.
  - The repository's hooks run, and commits are signed if git is set up so, but nothing can answer a question that either asks.
  - The **Run** can be viewed and scrapped while they run, and an **Agent**'s commit stopped. The page that a person completed an **Operation** from waits for the commit; another tab, or a reload, does not.
  - A step of git that takes longer than five minutes is stopped. That is an **Andon** for an **Agent** and an error for a person, who can try again.
- A person-run **Station** shows the worktree path, so the person can work there.

## Agents at work

- When a **Run** arrives at an agent **Station**, the **Agent** starts automatically. There is no limit on concurrent **Agents**.
- An **Agent**'s input is its `description` and `prompt`, the **Station**'s `description`, what its `tools` allow in the Inference provider's own terms, the repository's rules (`AGENTS.md` and `CLAUDE.md` at the root of the worktree, read when the **Agent** starts), the **Task**'s Markdown, and every earlier **Artifact** in the **Run**, including one explaining a **Rework**. An `@path` anywhere in it stays as written: Claude Code would otherwise put that file's contents there, and give an **Agent** `AGENTS.md` twice when `CLAUDE.md` imports it. A file that the rules import is therefore only named, for the **Agent** to read.
- An **Agent** produces an **Artifact** explicitly, by calling a `submit_artifact` tool on Taiichi's MCP endpoint. Calling it again replaces the draft until the **Operation** completes. Its final message is not an **Artifact**.
- An **Operation** returned to through **Rework** starts a fresh session.
- Tool calls outside `tools` are denied, not prompted. The input says so, and that a denial leaves the rest allowed. Denials show in the **Operation**'s activity and do not stop the **Agent**.
- An **Operation** performed by an **Agent** records the **Agent**'s name as **Operator**; its Factory Version identifies it exactly. A **Run** records the user who started it, so every **Agent** action traces back to a person.

## Inspection

- When an **Agent** at a **Station** with `inspection: required` finishes, the **Operation** stays open for an **Inspection**.
- The person sees the draft **Artifact** and the worktree's diff since the **Operation** began, as plain text.
- They can:
  - **approve**: the **Operation** completes with the **Agent**'s **Artifact**;
  - **edit and approve**: they revise the **Artifact**, then the **Operation** completes;
  - **request changes**: their feedback resumes the **Agent**'s session within the same **Operation**;
  - **take over**: they complete the **Operation** themselves;
  - **scrap** the **Run**.
- Each draft and each piece of feedback is kept. Requested changes are a loop within one **Operation**, not **Rework**.
- What a person approves is the draft and the diff they were shown. A decision from a page that shows an earlier draft is refused. So is an approval when the worktree has changed since its diff was computed; the page then shows the new one. A commit hook can still change what is committed. When the diff cannot be computed, the page says so and the person may approve without it.
- The diff is cut at 200,000 bytes, after a summary that names the changed files in full.
- An **Agent** resumed after an **Andon** or a restart is told the last feedback again. A fresh retry is given every draft and the feedback on it.
- After an edit, the **Agent** stays the **Operator**. The **Inspection** records the person, that they edited, and the **Agent**'s last draft beside the approved **Artifact**.
- **Inspection** goes through the Review provider. Phase 2 implements it for Local only, in the built-in UI.

## Andon

- An **Andon** stops the **Run** when:
  - the **Agent** exits with an error;
  - it exits without an **Artifact** at a **Station** whose `artifact` is `required`;
  - it cannot start, or its worktree cannot be committed;
  - Taiichi restarted while it was working and its session cannot be resumed automatically (see [Engine](#engine));
  - a person presses **Stop** on a running **Agent**.
- There is no automatic timeout.
- From an **Andon**, a person can:
  - **retry**, resuming the session with an optional note, when there is a session to resume. The draft **Artifact** is kept;
  - **retry fresh**, starting a new session in the same **Operation** and worktree. The worktree is left as it is. The draft is discarded: the new session does not know of it, so it could pass for the new session's work;
  - complete the **Operation** themselves, starting from the draft, which the page shows;
  - scrap the **Run**.
- An **Andon** and its cause are stored, so a stopped **Run** is still stopped after a restart. Taiichi keeps trying to store one when the database fails; until then nobody can complete the **Operation**. **Stop** records who pressed it, a retry who asked for it. **Stop** wins over a normal end that Taiichi has not handled yet.
- **Runs** have no failed status; a stopped **Run** stays active.

## Engine

- Each running **Agent** is an OS process supervised from the **Run**'s process, started with [erlexec](https://hex.pm/packages/erlexec) in its own process group so its children die with it. `claude` runs Bash commands outside that group, so Taiichi also marks everything an **Agent** starts with an environment variable, and ends whatever still carries the mark when the **Agent** ends.
- An **Agent** starts, resumed or fresh, only once nothing an earlier **Agent** started is left in the worktree. After 20 seconds of waiting it is an **Andon** that names the process. Meanwhile a person cannot complete the **Operation**, nor scrap a **Run** that has no **Agent** at work.
- On boot, an **Operation** whose **Agent** was running resumes its session automatically. If the resume fails, it is an **Andon**.
  - The **Agent** gets a new token and a message saying that it was interrupted. Its draft is kept.
  - It is an **Andon** without a resume when no session was stored, because Taiichi cannot tell what the **Agent** had done, or when the **Operation** was already resumed twice since a person last retried it, so that an **Agent** that takes Taiichi down does not do so for ever.
  - An **Agent** that fails while Taiichi is shutting down counts as interrupted, not as an **Andon**: a machine that shuts down, or systemd, stops both at once.
  - All interrupted **Agents** resume at once. Each `claude` took up to 170 MB in a smoke test.
- Each **Operation** stores its **Agent**'s session id, its activity (messages, tool calls, denials) and the cost reported at the end, added up over fresh retries. The **Run** view streams the activity live.

## Providers

- **Inference** (new): Claude Code, driven by `claude -p` with stream-json input and output over erlexec, using the subscription login. `TAIICHI_CLAUDE_EXECUTABLE` names the `claude` program when the server's PATH lacks it. A behaviour leaves room for other providers, including any that speak ACP.
- **Review**: the Local provider gains **Inspection**.
- **Notification** (new): Slack, through one incoming-webhook URL read from an environment variable. There is still no provider settings UI. It notifies when:
  - a **Run** arrives at a person-run **Station**;
  - an **Inspection** is waiting;
  - an **Andon** stops a **Run**;
  - a **Run** completes.
- **Taiichi MCP endpoint**: Phoenix serves the tools Taiichi provides to **Agents**, starting with `submit_artifact`. Each **Operation** gets a token scoped to it.

## Screens

1. Projects: `repo_dir` on create and edit.
2. Run:
   - the branch, which holds the result once the **Run** has completed;
   - live **Agent** activity, with **Stop**;
   - the **Inspection** panel, showing the draft, the diff, and its actions;
   - the **Andon** panel, showing its cause and actions;
   - the worktree path at person-run **Stations**.

## Risks

- **No sandbox.** The Sandbox provider arrives in Phase 3. Until then, an **Agent** with `Bash` can reach anything the user running Taiichi can, beyond its worktree. Phase 2 relies on `tools` and Claude Code's own permission checks.
- **Leftover processes.** A command that clears its environment loses Taiichi's mark, so it can outlive its **Agent** unseen. When Taiichi itself is killed, it does not end what `claude` leaves behind: it only refuses to work beside it. Finding marked processes is tested only on Linux.

## Deferred

- **Agents** choosing a **Disposition**: [#11](https://github.com/ngscheurich/taiichi/issues/11).
- Sending permission prompts to a person mid-**Operation**, through `--permission-prompt-tool`.
- `run_tests`, which needs each **Project**'s test command.
- **Inspection** on person-run **Stations**, if Taiichi gains more users.
- Timeouts, and limits on concurrent **Agents** (Kanban).
- An ACP-based Inference provider.
