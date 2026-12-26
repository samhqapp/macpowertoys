# Agent instructions

This repo's rules, specs, and design notes are kept private. If you have them,
read `spec/AGENTS.md` first and follow it.

Tests: a routine PR that is not a release needs only the tests of the tools or
modules it touches (`TEST_ARGS` in the Makefile). The full suite runs for a
release.

## Issues and pull requests

- Every bug, feature, chore or task has a GitHub issue before work starts. Search the open issues first and reuse a match.
- Never commit or push directly to `main`. Work on a `pr/<slug>` branch (`release/vX.Y.Z` for a release) and merge it through a pull request.
- The pull request body says `Fixes #N` when it finishes the issue, or `Refs #N` when work remains.
- After the merge, check that the issue closed. Never leave a finished issue open.
