---
name: scratch-dir
description: Use before creating any file that supports the current task but isn't itself a deliverable and isn't meant to be committed, such as a plan, a design doc, an investigation write-up, notes, a findings report, or a throwaway example/demo/prototype (an HTML mockup, a one-off script, sample output) that the user will open, view, or iterate on. Covers where such a file should live and first-time setup of git hooks that keep it from being committed by accident. Triggers on requests like "make a plan for X", "investigate Y and report back", "write up your findings", "knock up a quick demo of Z", even when no scratch/temp language is used. Use judgment on borderline cases; this isn't a fixed list of file types. Not for purely internal intermediate files the user will never see; those belong in the harness's own scratchpad/temp directory instead.
compatibility: Requires git and bash (Git Bash on Windows)
---

# Scratch files

## What qualifies

A scratch artifact supports the current task without being a deliverable itself, and isn't meant to be committed. Examples: a plan, a design doc, an investigation write-up, notes, a findings report, a throwaway example/demo/prototype (an HTML mockup, a one-off script, sample data) the user will open or iterate on.

Not scratch: source code changes, user-facing docs (README, CHANGELOG, API docs), or anything meant to ship. Also not scratch: purely internal intermediate files the user will never look at; those belong in the harness's own scratchpad/temp directory, not here. Use judgment on the edge cases; this isn't a fixed list.

## Where they live

`./_scratch/` at the repo root. A scratch artifact can be a single file or a small directory of related files (e.g. `_scratch/hero-fonts-demo/index.html` plus its assets). Prefer descriptive kebab-case names (`feature-x-plan.md`, `investigate-slow-query.md`).

Never add `_scratch/` to `.gitignore`: the user stages these files deliberately to read diffs on later edits via `git diff --cached`. Staging is expected and fine; new scratch files are only meant to stay out of commits.

## Before creating the first scratch artifact in a repo this session

Run this check before every scratch-artifact creation: it's cheap and self-limiting, so there's no need to track "have I already asked" separately.

1. **Locate `scripts/scratch-hook.sh` in this skill's directory.** Run it with the repo as the working directory, not the skill directory, since it inspects the current git repo.

   If you can't find the script, skip to step 5 and use the manual snippet below. Never block file creation on this.

2. **Work out how to invoke bash (`<bash>` below).**
   - If your shell is already bash (including Git Bash on Windows), or you're on Linux or macOS: `bash`.
   - On Windows from PowerShell or cmd, never use bare `bash`, which may resolve to WSL's. Use Git for Windows' bash instead: `bin/bash.exe` inside the Git install directory (typically `C:/Program Files/Git`; `git --exec-path` points somewhere inside that install). PowerShell needs the call operator: `& "C:/Program Files/Git/bin/bash.exe"`.
   If there's no suitable bash, or the script fails to run, skip to step 5 and use the manual snippet below.

3. Run `<bash> <path-to-scratch-hook.sh> status`. It prints exactly one line:

   | Output                 | Meaning                                          | Action                                                                |
   | ---------------------- | ------------------------------------------------ | --------------------------------------------------------------------- |
   | `not-a-repo`           | not inside a git work tree                       | proceed silently, nothing to protect                                  |
   | `skip-global`          | user said "never ask again" on this machine      | proceed silently                                                      |
   | `skip-repo`            | user said "don't ask about this repo"            | proceed silently                                                      |
   | `installed`            | hooks already in place                           | proceed silently                                                      |
   | `outdated`             | hooks in place, but old or incomplete            | go to step 4                                                          |
   | `foreign-hook-present` | an unrecognized or unchangeable hook setup       | one heads-up line + manual snippet (below), then proceed; don't block |
   | `not-installed`        | no hook, no skip flag                            | go to step 4                                                          |

4. **Only on `not-installed` or `outdated`:** first check `.gitignore` for any rule that would match `_scratch` (e.g. `_scratch`, `/_scratch`, `_scratch/`) and warn the user if found: that would defeat the purpose (files need to stay visible/diffable, not hidden).

   Then ask the user the question matching the status:
   - `not-installed`: "Would you like to install git hooks in this repo that leave new files under `_scratch/` out of your commits?"
   - `outdated`: "The `_scratch/` git hook in this repo is out of date. The new version no longer blocks commits: it leaves new scratch files out of them and keeps them staged. Update it? This replaces everything between the `scratch-dir-skill` markers and adds a `prepare-commit-msg` hook."

   Offer exactly these four options, using a structured-choice tool if this harness provides one (e.g. Claude Code's AskUserQuestion), otherwise plain text:
   - **Yes**: install or update the hooks
   - **No**: not now, ask again next time
   - **No, don't ask about this repo**
   - **No, never ask me again**

   Handle the answer:
   - _Yes_ → run `<bash> <path-to-scratch-hook.sh> install`. It prints `installed:<path>` or `upgraded:<path>` on success. Report that path to the user. A `blocked:<reason>` line means nothing was changed (e.g. a hook framework config appeared since the status check); treat it the same as `foreign-hook-present` (manual snippet, proceed).
   - _No_ → proceed with creating the file. No state change.
   - _No, don't ask about this repo_ → run `git config --local scratchSkill.skipHookPrompt true`.
   - _No, never ask me again_ → run `git config --global scratchSkill.skipHookPrompt true`.

5. Create the scratch artifact under `_scratch/`.

## Manual snippet (for `foreign-hook-present` or a failed install)

Tell the user their existing hook setup wasn't touched, and offer this to add by hand to their pre-commit hook (or equivalent step in their hook framework config). Unlike the installed hooks, which leave new scratch files out of the commit, this blocks the commit:

```sh
offending=$(git -c core.quotePath=false diff --cached --name-only --no-renames --diff-filter=A -- _scratch/)
if [ -n "$offending" ]; then
  echo "Commit blocked: staged scratch file(s) under _scratch/ (never committed by convention):"
  printf '%s\n' "$offending" | sed 's/^/  /'
  echo "Unstage with: git restore --staged <file>"
  exit 1
fi
```

## Non-goals

- Don't gitignore `_scratch/`.
- Don't auto-migrate loose planning docs already sitting at a repo root from before this convention existed: that's the user's call, not something to do unprompted.
