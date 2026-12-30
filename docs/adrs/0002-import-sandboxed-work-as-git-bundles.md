# Import sandboxed work as Git bundles

A sandboxed **Run** works in its own clone inside the sandbox. Taiichi commits there, exports the commits as a Git bundle, and fetches the **Run**'s branch from it into the real repository, so Git on the host never runs in a directory that an **Agent** can write to. Git trusts what it finds in a working directory, including programs that a repository's configuration and hooks name, so running it there lets an **Agent** run code outside the sandbox. The cost is a copy of the repository for each sandboxed **Run**, a second way of handling worktrees beside Phase 2's, and commits that are not signed with the user's key.

## Considered Options

- **Mounting the Run's worktree and committing on the host.** This is simpler and keeps Phase 2's code. In a spike, a second repository inside the worktree, which a guest is free to create, ran a program on the host, even with hooks and `core.fsmonitor` turned off.
- **Mounting the worktree and refusing nested repositories.** This stops the attack that was found, but Git would still run on the **Agent**'s files, so the next such feature in Git would be a new way out.
