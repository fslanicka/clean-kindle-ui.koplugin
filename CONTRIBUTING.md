# Contributing to Clean Kindle UI

Thanks for helping improve Clean Kindle UI. This document describes the
workflow and conventions used in this repository. It is a proposal for
maintainers and contributors alike — if something here does not match how
the project should work, open an issue or a pull request to change it.

## Before you start

- For a bug fix, a pull request with a clear description of the problem
  and the fix is enough.
- For a new feature or a behaviour change, please open an issue first so
  the direction can be agreed before code is written. Describe the
  current behaviour, the proposed behaviour, and any open questions.
- Keep each change small and focused: one fix or feature per branch and
  per pull request, so it can be reviewed, merged or rejected on its own.

## Workflow

1. Create a branch from `main`, named after the change, for example
   `fix/pageflip-gutter`, `feat/history-multi-filter` or
   `docs/contributing`.
2. Make your changes on that branch. Do not commit directly to `main`.
3. Open a pull request against `main`. The maintainer reviews and merges.
4. Delete the branch after the pull request is merged.

## Commit messages

Commit messages and pull request titles follow
[Conventional Commits](https://www.conventionalcommits.org/):

```
type[(scope)]: short imperative description
```

The scope is optional in Conventional Commits; include it when the
change clearly belongs to one area, omit it otherwise.

Examples:

```
fix(pageflip): show back button only after paging
feat(library): allow multiple History status filters
docs(readme): update screenshots
refactor(panel): split footer geometry from per-page update
chore(release): bump version to 0.6.3
```

- Types: `feat` (new feature), `fix` (bug fix), `docs`, `refactor`,
  `perf`, `test`, `chore`, `build`, `ci`, `style`, `revert`.
- Scope is the affected area, for example `pageflip`, `panel`,
  `library`, `selection`, `settings`, `release`. Omit it when a change
  genuinely spans the whole plugin.
- Write the description in English, imperative mood, lowercase, no
  trailing period, ideally under ~72 characters.
- A breaking change is marked with `!` after the type/scope, for
  example `feat(settings)!: rename ckui keys`, and explained in the
  commit body or pull request description.
- Add a commit body when the *why* is not obvious from the subject:
  what was broken, why this approach, what was verified.

## Versioning and releases

Versions follow Semantic Versioning (`MAJOR.MINOR.PATCH`), currently in
the `0.x` range:

- `MINOR` increases for new features: `0.6.2` → `0.7.0`.
- `PATCH` increases for bug fixes and small refinements:
  `0.6.2` → `0.6.3`.
- While the version is `0.x`, a breaking change also increases `MINOR`
  and is called out in the release notes.

Maintainers can publish from **Actions → Release → Run workflow** on
`main`. Choose `patch` or `minor`, or enter an exact `X.Y.Z` version
newer than the current one. The workflow updates `_meta.lua` and
`ckui/settings.lua`, syntax-checks the Lua files, and builds
`clean-kindle-ui.koplugin-vX.Y.Z.zip` with a SHA-256 checksum. It then
pushes the version commit and tag together, uploads both files to a
draft, and publishes it with generated release notes.

Pushing a `vX.Y.Z` tag also publishes that revision if it is on `main`
and both version files match. If publication fails after the tag was
pushed, rerun the failed workflow or dispatch with that exact version.
The workflow resumes the tag's draft without another bump and leaves
published releases unchanged. Please do not bump the version in a
feature or fix pull request unless asked.

## Code guidelines

- **UI-only principle:** the plugin must not automatically rewrite
  global KOReader settings, per-book settings, the home folder, or other
  plugins' settings. New settings use the `ckui_` prefix and carry
  sensible defaults for a standalone install; no automatic migration or
  cleanup of other settings.
- Prefer stock KOReader helpers and behaviour over hand-rolled
  equivalents where they exist.
- Handle missing settings and fresh installs: a feature must work when
  its setting has never been saved.
- Check layout on small screens and in landscape, not only on the
  device you develop on. Tap targets and text must stay usable.
- Test navigation round-trips (open → change → back → reopen), not only
  that a screen renders once.
- Comments in code are in English.

## Testing

- At minimum, verify Lua syntax of changed files (for example with
  KOReader's `luajit -bl` or by loading the plugin).
- Run `luajit tests/sync.lua` from the plugin root for Sync Furthest
  regression tests. They do not use a live KOSync server.
- Run `luajit tests/selection.lua` from the plugin root for the selection
  bar picker, rendering, and tap regressions. No device or account is needed.
- Test on a real device when possible and say in the pull request what
  was tested and on which device/screen size. If a change could not be
  device-tested, say so plainly.
- For UI changes, include before/after screenshots in the pull request.

## Pull request description

Please include:

- What changed and why (link the issue, if any).
- How it was verified: syntax check, simulation, device test.
- Screenshots for visible UI changes.
- Anything intentionally left out or still open.

AI-assisted contributions are welcome; please note it in the pull
request description (for example "Prepared by <tool> for <author>") so
reviewers know how the change was produced. The author remains
responsible for the change.
