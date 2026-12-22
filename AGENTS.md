This is a web application written using the Phoenix web framework.

## Project documents

- `GLOSSARY.md` and the ADRs in `docs/adrs/` define what the system is. Skills that name `docs/adr/` mean `docs/adrs/` here.
- `docs/CONCEPT.md` is a historical record of what Taiichi was conceived to be. Do not edit it. Where it disagrees with `GLOSSARY.md` or an ADR, those win.
- Taiichi is single-user. The global-library contexts (Factories, Projects, Tasks) don't take a `current_scope`; contexts acting for a user, such as `Runs.complete_operation`, take it first.

### Standards

Read the standard before the work it covers:

- `docs/standards/elixir.md` and `docs/standards/phoenix.md`: writing or changing Elixir, HEEx, or tests.
- `docs/standards/accessibility.md`: writing or changing a page, a component, or any text Taiichi shows or sends to people.
- `docs/standards/prose.md`: writing docs, comments, commit messages, or in-app copy.

## Agent skills

### Issue tracker

Issues live in this repo's GitHub Issues, managed with the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

The default label vocabulary: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, and `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

Single-context: `GLOSSARY.md` at the root and ADRs in `docs/adrs/`. See `docs/agents/domain.md`.

## Project guidelines

- Use the `mix precommit` alias when you are done with all changes, and fix any pending issues.
- Use the included `Req` library for HTTP requests. Avoid `:httpoison`, `:tesla`, and `:httpc`.
