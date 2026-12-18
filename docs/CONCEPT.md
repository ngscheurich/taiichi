# Taiichi

> [!IMPORTANT]
> This document is a historical record of what Taiichi was conceived to be. It is not normative and is not maintained going forward. What the system is lives in [GLOSSARY.md](../GLOSSARY.md) and the ADRs in [docs/adrs/](./adrs/); where this document disagrees with them, they win.

## Overview

We are building a product that will allow users to assemble and run software factories, where a _software factory_ is a system designed to codify and streamline the steps and processes involved in developing and maintaining software, e.g. _triage_, _planning_, _implementation_, _review_.

The tool's working name is **Taiichi** (named for [Ōno Taiichi][ono]), but who knows—maybe it'll stick.

While Taiichi's overall intent is to facilitate AI agent-assisted (i.e. _agentic_) development, each part of a factory should be flexible enough to be hands-on, hands-off, or hands-somewhere-in-between.

### Principles

- **Configurable:** Rather than one monolithic factory design dictated by the software, users should be able to build their own factory workflows using pluggable primitives.
- **Integrated:** We're not looking to rebuild well-adopted tools; instead we should integrate best-in-class external providers for LLM inference, code collaboration, issue tracking, etc. Provider implementations should sit behind reliable, well-documented interfaces.
- **Observable:** Users should have full visibility into key aspects of a factory: the work that each agent is doing, inference costs, etc.
- **Retentive:** Agents must have the ability to shape and recall rich information about a project as they work. A durable memory provider could enable this.
- **Data-oriented:** Metrics from each factory run should be stored and made accessible so the factory can improve over time.
- **Deployable:** While one could run Taiichi locally, it should be designed to be run on a remote server, because who wants their factory to stop running when they close the lid of their laptop?[^1]
- **Hackable:** Extension points should be available so that users can build tools and workflows that suit their needs, beyond what we conceive of. Good extension points include an HTTP API, a CLI, and an MCP server.

## Factories

A factory is a state machine composed of nodes (factory primitives). A single factory run is a directed acyclic graph.

> [!IMPORTANT]
> This section explores ideas—it does not prescribe requirements.

### A simple factory

Here is an example of what such a factory could look like:

```mermaid
flowchart LR
    start@{ shape: sm-circ } --> plan[Plan]
    plan --> implement[Implement]
    implement --> local_review{Local Review}
    local_review -- approved --> peer_review{Peer Review}
    local_review -- rejected --> implement
    peer_review -- approved --> done@{ shape: fr-circ }
    peer_review -- rejected --> implement
```

A plain language version of this would be something like:

1. A planner agent reviews the ticket and comes up with an implementation plan.
2. A builder agent reads the plan and does the implementation.
3. The changes move through an approval gate, where a reviewer agent must:
   * Approve them.
   * Reject them (request changes), in which case the work is kicked back to the builder.
4. The changes are pushed to an online forge, where peers must:
   * Approve them, in which case the run is complete.
   * Reject them (request changes), in which case the work is kicked back to the builder.

Represented as a config file with some metadata (nodes without an `agent` are performed by a human):

```yaml
start: plan

states:
  plan:
    description: Put together an implementation approach
    agent: planner
    next: implement

  implement:
    description: Write the code and tests
    agent: builder
    next: local_review

  local_review:
    description: Review the changes locally
    agent: reviewer
    next:
      approved: peer_review
      rejected: implement

  peer_review:
    description: Solicit peer review
    next:
      approved: done
      rejected: implement

  done:
    description: Changes merged and shipped

agents:
  planner:
    description: Reads the ticket and writes an implementation plan
    model: claude-opus-5-5
    tools: [read_repo, read_ticket, search_docs]

  builder:
    description: Implements the plan, including code and tests
    model: claude-sonnet-5-5
    tools: [read_repo, write_repo, run_tests, shell]

  reviewer:
    description: Reviews the changes against the plan and coding standards
    model: claude-opus-5-5
    tools: [read_repo, run_tests]
```

Here is an example run with an initial local review rejection, unrolled into a DAG:

```mermaid
flowchart LR
    start@{ shape: sm-circ } --> plan[Plan]
    plan --> implement1[Implement #1]
    implement1 --> local_review1{Local Review #1}
    local_review1 -- rejected --> implement2[Implement #2]
    implement2 --> local_review2{Local Review #2}
    local_review2 -- approved --> peer_review{Peer Review}
    peer_review -- approved --> done@{ shape: fr-circ }
```

### A more complex factory

Flexibility and expressiveness are paramount. Here's a different example that should work within the same system and with the same primitives. The input is a ticket again; this time a human performs some steps:

```mermaid
flowchart LR
    start@{ shape: sm-circ } --> spec[Spec]
    spec --> spec_approve{Approved?}
    spec_approve -- approved --> build[Build]
    spec_approve -- rejected --> spec
    build --> build_decide{Safe?}
    build_decide -- safe --> merged@{ shape: fr-circ }
    build_decide -- risky --> handed_to_review@{ shape: fr-circ }
```

1. A spec agent reviews the ticket and comes up with an implementation spec.
2. The spec moves through an approval gate, where a human must:
   * Approve it, and the workflow moves to the next step.
   * Reject it, and the spec is kicked back to the spec agent.
3. A human uses the spec to write code and tests.
4. The changes move through a decision gate, where a classifier agent must decide that either:
   * The changes are safe enough to be merged.
   * The changes are risky enough to require review.

And the config:

```yaml
start: spec

states:
  spec:
    agent: grace
    next: spec_approve

  build:
    next: build_decide

  spec_approve:
    next:
      approved: build
      rejected: spec

  build_decide:
    agent: conan_the_decider
    next:
      safe: merged
      risky: handed_to_review

  merged: {}
  handed_to_review: {}

agents:
  grace:
    model: glm-5-3
    tools: [read_repo, read_ticket]

  conan_the_decider:
    model: jev
    tools: [read_repo]
```

## Technology

### Core

- [Elixir] 1.20+
- [Erlang/OTP] 29+
- [Phoenix] 1.8+
- [Phoenix LiveView] 1.2+
- [SQLite] 3.55+

### CLI

- [Go] 1.27+

## Providers

Providers are spread across a set of factory dimensions:

- **Inference:** Provides LLM inference.
- **Task:** Provides tasks to run through the factory.
- **Forge:** Provides external code collaboration mechanisms.
- **Memory:** Provides durable memory for agents.
- **Sandbox:** Provides filesystem and network boundaries.
- **Review:** Provides a surface for users to give feedback on work in progress.
- **Notification:** Provides a way to raise timely information.

Examples of tools that could be integrated as providers for each factory dimension:

> [!IMPORTANT]
> The following examples are illustrative only, and do not reflect the set of provider integrations that will be implemented.

### Inference

- [Radius]: _Open_ subscription service that allows users to easily integrate with tools using API keys.
- [Claude Code]: _Closed_ subscription service that requires users to integrate with tools by coordinating with Anthropic's harness via the [Agent Client Protocol].
- [OpenRouter]: Pay-as-you-go service that allows users to easily integrate with tools using API keys.

### Task

- [Shortcut]: Online ticketing platform.
- [GitHub Issues]: Online ticketing built into [GitHub].
- Local: Zero-dependency solution built on Markdown documents.

### Forge

- [GitHub]: Online service built on closed-source software.
- [Codeberg]: Online service built on open-source software.
- [Gitea]: Self-hosted service built on open-source software.

### Memory

- [EverOS]: Runtime with commercial and self-hosted options.
- [Cognee]: Open-source system built on a memory graph.
- Local: Zero-dependency solution built on Markdown documents.

### Sandbox

- [microsandbox]: Open-source, local-first microVM provider.
- [exe.dev]: Online service designed to give each agent a remote computer.
- [Docker]: Enforces boundaries using containerization.

### Review

- [Plannotator]: Open-source, web-based review tool.
- [hunk]: Open-source, terminal-based review tool.
- Local: Zero-dependency solution built on Markdown documents.

### Notification

- [Web notifications]: Send system notifications from a user's web browser.
- [Slack]: Ping users in their Slack workspace.
- [Telegram]: Send messages on the Telegram platform.
- [Webhooks]: Send notifications to a user-controlled HTTP endpoint.

## Proposed build schedule

### Phase 1

The goals of Phase 1 are to bootstrap the application and build the features that will enable a basic factory to run without AI:

```mermaid
flowchart LR
    start@{ shape: sm-circ } --> plan[Plan]
    plan --> implement[Implement]
    implement --> review{Review}
    review -- approved --> done@{ shape: fr-circ }
    review -- rejected --> implement
```

```yaml
start: plan

states:
  plan:
    description: Put together an implementation approach
    next: implement

  implement:
    description: Write the code and tests
    next: review

  review:
    description: Review the changes locally
    next:
      approved: done
      rejected: implement

  done:
    description: Changes merged and shipped
```

A human authors the plan, writes the code, and performs the review.

- [Elixir] app with [Phoenix] as a web layer
- Simple UIs built on [Phoenix LiveView], using [shadcn/ui] or similar
- Task provider: Local
- Review provider: Local

### Phase 2

Phase 2 introduces AI agents. The factory design remains the same, with the exception of agents handling the first two stages:

```yaml
start: plan

states:
  plan:
    description: Put together an implementation approach
    agent: planner
    next: implement

  implement:
    agent: builder
    description: Write the code and tests
    next: review

  review:
    description: Review the changes locally
    next:
      approved: done
      rejected: implement

  done:
    description: Changes merged and shipped

agents:
  planner:
    description: Reads the ticket and writes an implementation plan
    model: claude-opus-5-5
    tools: [read_repo, read_ticket, search_docs]

  builder:
    description: Implements the plan, including code and tests
    model: claude-sonnet-5-5
    tools: [read_repo, write_repo, run_tests, shell]
```

- Inference provider: Claude Code
- Notification provider: Slack

### Phase 3

Phase 3 adds more providers:

- Task provider: Shortcut
- Forge provider: GitHub
- Sandbox provider: microsandbox
- Review provider: Plannotator
- Notification providers: Web notifications, webhooks, Telegram

### Phase 4

Phase 4 is the polish phase. Things that land here include branding, a custom design system, and quality-of-life features uncovered during the prior phases.

[agent client protocol]: https://agentclientprotocol.com/get-started/introduction
[claude code]: https://claude.com/product/claude-code
[codeberg]: https://codeberg.org/
[cognee]: https://github.com/topoteretes/Cognee
[docker]: https://www.docker.com/
[elixir]: https://elixir-lang.org/
[erlang/otp]: https://www.erlang.org/
[everos]: https://evermind.ai/everos
[exe.dev]: https://exe.dev/
[gitea]: https://about.gitea.com/
[github issues]: https://docs.github.com/en/issues/tracking-your-work-with-issues/learning-about-issues/about-issues
[github]: https://github.com/
[go]: https://go.dev/
[hunk]: https://www.hunk.dev/
[microsandbox]: https://microsandbox.dev/
[ono]: https://en.wikipedia.org/wiki/Taiichi_Ohno
[openrouter]: https://openrouter.ai/
[phoenix liveview]: https://hex.pm/packages/phoenix_live_view
[phoenix]: https://www.phoenixframework.org/
[plannotator]: https://plannotator.ai/
[radius]: https://radius.earendil.com/
[shadcn/ui]: https://ui.shadcn.com/
[shortcut]: https://www.shortcut.com/
[slack]: https://slack.com/
[sqlite]: https://sqlite.org/index.html
[telegram]: https://telegram.org/
[web notifications]: https://developer.mozilla.org/en-US/docs/Web/API/Notifications_API/Using_the_Notifications_API
[webhooks]: https://en.wikipedia.org/wiki/Webhook

[^1]: **Answer:** Some people, probably, but it was more of a rhetorical question; the answer is meant to be a resounding _no one._
