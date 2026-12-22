# Phase 1

Phase 1 is prototyping. These decisions are a starting point, not a contract; change them in code when building shows a better path. Terms are defined in [GLOSSARY.md](../GLOSSARY.md).

## Goal

A human takes a **Task** through this **Factory** in the UI, including at least one **Rework** loop, and every transition is persisted:

```yaml
routing:
  start: plan

  stations:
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
      description: The change is finished
```

Taiichi does not touch the code repository. There is no deployment work; remote use means cloning and building the project.

## Users

- Single user via `phx.gen.auth`.
- Every **Operation** records its **Operator**, so agents can act in Phase 2 without changing history.

## Factories

- **Factories** form a global library. A **Project** has a default **Factory**; a **Run** may use any **Factory**.
- Definitions are YAML, edited in a textarea. Each save creates a **Factory Version**.
- A definition's top level holds sections; `routing` (`start` and `stations`) is currently the only one. Unknown keys are errors, at the top level, in `routing`, and in a **Station**.
- One parser turns YAML into a validated definition or a list of path-addressed errors (`routing.stations.review.next.approved: unknown station "dne"`). Saving and starting a **Run** both use it.
- Validation rejects a missing `start`, unknown `next` targets, unreachable **Stations**, and **Factories** with no reachable **Final Station**.
- `next` may be a single **Station** name or a map of **Disposition** to **Station**; a one-entry map is allowed.
- A **Station** may set `artifact: required`; completing its **Operation** then requires an **Artifact**, whatever the **Disposition**. The default is `optional`.
- A **Disposition** is **Rework** when it leads back to a **Station** that every path from `start` to its own **Station** passes through, or that the **Run** has already visited. This is derived, not declared.

## Runs

- A **Task** may have several concurrent **Runs**. Each **Run** has one **Task** and one **Factory Version**.
- A **Run** ends completed (reached a **Final Station**) or scrapped (by a human). A failed status arrives with agents.
- Completing an **Operation** on a **Station** with several successors requires a **Disposition**.
- **Artifacts** are Markdown text in Phase 1, stored only in the database. Later **Operations** in the same **Run** can see earlier **Artifacts**. Choosing a **Rework** **Disposition** requires one.

## Engine

- One process per active **Run**, registered in a `Registry` by **Run** id.
- The database is the source of truth. A process persists each transition before acknowledging it, and processes are rebuilt from the database on boot.
- Whether the process is a `gen_statem` is open.
- The process-per-**Run** shape is deliberate: OTP was chosen for its strengths, and Phase 1 should exercise them.

## Providers

- Behaviours for the Task and Review dimensions, each with a Local implementation only. No registry or provider settings UI.
- **Local Task provider**: hand-edited `.md` files in a per-**Project** Task directory. Taiichi only reads them. A **Task** is identified by its path relative to that directory. Title and description are read on demand, not copied. A **Run** whose **Task** file is missing continues and shows a warning.
- **Local Review provider**: the built-in UI where a human reads prior **Artifacts**, writes an **Artifact**, and picks a **Disposition**.

## Screens

1. Projects: list and create (Task directory, default **Factory**).
2. Factories: list, and a textarea editor with inline parse errors.
3. Project → Tasks: list.
4. Task → Runs: list, and Start Run with a **Factory** picker.
5. Run: **Operation** timeline with **Artifacts** and **Dispositions**, the current **Station**'s completion form, and Scrap.
