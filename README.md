# scratch-dir-skill

A Claude Code (and other agent-harness) skill that formalizes a "scratch file" convention: planning docs, investigation write-ups, and throwaway demo/prototype artifacts live in `./_scratch/` at a repo's root, never gitignored, so they stay diffable, but never committed.

## What it does

- Teaches the agent where scratch artifacts belong and what counts as one.
- Before creating the first scratch artifact in a repo, checks whether git hooks are in place that leave new files under `_scratch/` out of commits, and offers to install them if not, or to update ones left by an older version of the skill.
- Remembers a "don't ask" preference per-repo or per-machine via plain `git config` (`scratchSkill.skipHookPrompt`, local or global). This avoids depending on the agent's own memory recalling it correctly.

## What the hooks do

A commit goes ahead without any new files under `_scratch/`. They're named in the commit's output and stay staged exactly as they were, including partial staging and `git add -N`. Working files are never touched.

- Edits and deletions of scratch files that are already committed are committed as normal, so `git mv` out of `_scratch/` works.
- Scratch files that arrive from the other side of a merge, cherry-pick, rebase conflict or revert are committed.
- `git commit --no-verify` commits scratch files like any other.

The commit is refused instead when:

- a staged move or rename lands in `_scratch/`, because leaving the new path out would commit only the deletion of the old one
- a later step in your `pre-commit` hook stages new scratch files (staging is put back as it was)
- only new scratch files are staged, so a forgotten `git add` can't create an empty commit (amending is still allowed)

There are two hooks: `pre-commit` unstages the files, and `prepare-commit-msg` stages them again once git has read what it will commit. Each is added as a marked block at the top of any hook you already have.

## Known limits

- `git merge --squash` and `git cherry-pick -n` don't record where the changes came from, so incoming scratch files are left out of the commit. They stay staged.
- `git rebase --continue` doesn't run `pre-commit`, so a new scratch file staged during a stopped rebase is committed.
- GitLens "Reword" uses `rebase --autostash`, which flattens partial staging. Git does that with or without these hooks.
- With only scratch files staged, `--allow-empty` and `--amend --reset-author` are refused. Adding `--only` gets past it.
- A normal commit made in the same second as the previous one is treated as an amend, as are `git commit -C HEAD` and `-c HEAD`. With only scratch files staged, each creates an empty commit.
- The commit message template still lists left-out files under "Changes to be committed", and `commit -v` shows their diff. The commit itself is correct.
- A move into `_scratch/` that also changes most of the file looks like a deletion plus an addition, so only the deletion is committed.
- If your hook replaces the `EXIT` trap or `exec`s a command that fails, or git stops between the two hooks (as `git commit -F` with a missing file does), scratch files stay unstaged until the next commit stages them again.
- If that next commit is a `git commit -a` and you then unstage one of those files, the commit after stages it again.
- A `git add -N` file whose name contains a quote, backslash or control character ends up untracked after `git commit -a`.
- Git Bash gives hooks a parent process ID of `1`, so on Windows commits are told apart by author date alone. A `--no-verify` commit following an interrupted one is refused once if both have the same author date (made in the same second, or both amending the same commit), and the earlier staging of the scratch files is put back.
- Husky 9 and other hook frameworks aren't installed into. They get a manual snippet that blocks the commit instead.

## Install

```sh
npx skills add tobysmith568/scratch-dir-skill    # this project only
npx skills add -g tobysmith568/scratch-dir-skill # every repo on this machine
```

## Layout

- `skills/scratch-dir/SKILL.md`: the skill itself (instructions read by the agent). Nested under `skills/<name>/` rather than sitting at the repo root, since that's the discovery convention `npx skills add` and most other agent-skill tooling actually expect (and it's also required for the skill's own directory name to match its frontmatter `name`, per the [Agent Skills spec](https://agentskills.io/specification)); the repo itself keeps a `-skill` suffix for discoverability, matching how other single-skill repos (e.g. Cloudflare's `security-audit-skill`) split the two concerns.
- `skills/scratch-dir/scripts/scratch-hook.sh`: `status` / `install` / `uninstall` for the `pre-commit` and `prepare-commit-msg` hooks. Run it directly if you want to manage them by hand:

  ```sh
  bash skills/scratch-dir/scripts/scratch-hook.sh status
  bash skills/scratch-dir/scripts/scratch-hook.sh install
  bash skills/scratch-dir/scripts/scratch-hook.sh uninstall
  ```

See `skills/scratch-dir/SKILL.md` for the full convention and decision tree.

## Testing

```sh
tests/run.sh        # run everything
tests/run.sh rename # run only tests matching a name filter
```

Each test runs in a throwaway repo with `HOME`/`GIT_CONFIG_GLOBAL`/`GIT_CONFIG_SYSTEM` redirected to a temp dir, so nothing touches this machine's real git config. No dependencies beyond `bash` and `git` (2.32+, for the config env vars). The same script runs in CI (`.github/workflows/integration.yml`) on Linux, macOS, and Windows. Windows in particular exercises the POSIX-`sh` portability assumption `scratch-hook.sh` relies on.

A full `tests/run.sh` run (no name filter) also runs `tests/check-frontmatter.sh`, which checks `SKILL.md`'s frontmatter against the [Agent Skills spec](https://agentskills.io/specification): `name`/`description` length limits, `name` character rules, that the skill's directory name matches its `name` field, and that no unexpected frontmatter fields are present. It can also be run standalone, or against another skill directory: `sh tests/check-frontmatter.sh [skill-dir]`.

This only covers `scratch-hook.sh` and `SKILL.md`'s frontmatter. The rest of `SKILL.md` is instructions for an agent, not code, so it isn't unit-testable the same way: verifying it means actually driving the skill.
