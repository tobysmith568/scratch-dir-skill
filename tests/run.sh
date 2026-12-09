#!/usr/bin/env bash
# Lightweight, dependency-free test suite for skills/scratch-dir/scripts/scratch-hook.sh.
#
# Every test runs in a fresh throwaway repo, with HOME/GIT_CONFIG_GLOBAL/
# GIT_CONFIG_SYSTEM redirected to a temp dir so nothing touches this machine's real
# ~/.gitconfig or any skill install. Requires bash (test runner only; the script under
# test stays POSIX sh) and git 2.32+ (for GIT_CONFIG_GLOBAL/GIT_CONFIG_SYSTEM).
#
# Usage: tests/run.sh [name-filter]

set -uo pipefail

scriptDir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
hookScript="$scriptDir/skills/scratch-dir/scripts/scratch-hook.sh"

passCount=0
failCount=0
currentTest=""

pass() {
  passCount=$((passCount + 1))
}

fail() {
  failCount=$((failCount + 1))
  echo "FAIL: $currentTest: $1"
}

assertEqual() {
  local expected="$1" actual="$2" message="${3:-}"
  if [ "$expected" = "$actual" ]; then
    pass
  else
    fail "expected [$expected], got [$actual] $message"
  fi
}

assertContains() {
  local haystack="$1" needle="$2" message="${3:-}"
  case "$haystack" in
    *"$needle"*) pass ;;
    *) fail "expected output to contain [$needle], got [$haystack] $message" ;;
  esac
}

assertNotContains() {
  local haystack="$1" needle="$2" message="${3:-}"
  case "$haystack" in
    *"$needle"*) fail "expected output NOT to contain [$needle], got [$haystack] $message" ;;
    *) pass ;;
  esac
}

assertSuccess() {
  local code="$1" message="${2:-}"
  if [ "$code" -eq 0 ]; then pass; else fail "expected success (exit 0), got exit $code $message"; fi
}

assertFailure() {
  local code="$1" message="${2:-}"
  if [ "$code" -ne 0 ]; then pass; else fail "expected failure (nonzero exit), got exit $code $message"; fi
}

assertFileExists() {
  local path="$1" message="${2:-}"
  if [ -f "$path" ]; then pass; else fail "expected $path to exist $message"; fi
}

assertFileAbsent() {
  local path="$1" message="${2:-}"
  if [ ! -f "$path" ]; then pass; else fail "expected $path to be absent $message"; fi
}

assertExecutable() {
  local path="$1" message="${2:-}"
  if [ -x "$path" ]; then pass; else fail "expected $path to be executable $message"; fi
}

hook() {
  sh "$hookScript" "$@"
}

setUp() {
  tmpHome="$(mktemp -d)"
  tmpRepo="$(mktemp -d)"
  export HOME="$tmpHome"
  export GIT_CONFIG_GLOBAL="$tmpHome/.gitconfig"
  export GIT_CONFIG_SYSTEM="$tmpHome/.gitconfig-system-empty"
  : > "$GIT_CONFIG_GLOBAL"
  : > "$GIT_CONFIG_SYSTEM"
  export GIT_AUTHOR_NAME="Test" GIT_AUTHOR_EMAIL="test@example.com"
  export GIT_COMMITTER_NAME="Test" GIT_COMMITTER_EMAIL="test@example.com"
  cd "$tmpRepo"
  git init -q -b main
}

tearDown() {
  cd "$scriptDir"
  rm -rf "$tmpRepo" "$tmpHome"
}

# The block as first released, appended to the end of the hook. It differs from the
# current one, so it stands in for any out-of-date install.
oldHookBlock() {
  cat <<'EOF'
# >>> scratch-dir-skill >>>
offending=$(git diff --cached --name-status --diff-filter=AR | awk -F'\t' '{ path = ($1 ~ /^R/) ? $3 : $2 } path ~ /^_scratch\// { print path }')
if [ -n "$offending" ]; then
  echo "Commit blocked: staged scratch file(s) under _scratch/ (never committed by convention):"
  echo "$offending" | sed 's/^/  /'
  echo "Unstage with: git restore --staged <file>"
  exit 1
fi
# <<< scratch-dir-skill <<<
EOF
}

# The one-hook blocking block that replaced the first release.
blockingHookBlock() {
  cat <<'EOF'
# >>> scratch-dir-skill >>>
offending=$(git -c core.quotePath=false diff --cached --name-only --no-renames --diff-filter=A -- _scratch/)
if [ -n "$offending" ]; then
  echo "Commit blocked: staged scratch file(s) under _scratch/ (never committed by convention):"
  printf '%s\n' "$offending" | sed 's/^/  /'
  echo "Unstage with: git restore --staged <file>"
  exit 1
fi
# <<< scratch-dir-skill <<<
EOF
}

# Usage: writeHook line... ; writes an executable pre-commit hook, one arg per line.
writeHook() {
  writeNamedHook pre-commit "$@"
}

writeNamedHook() {
  local name="$1"
  shift
  mkdir -p .git/hooks
  printf '%s\n' "$@" > ".git/hooks/$name"
  chmod +x ".git/hooks/$name"
}

# False on filesystems (such as under git-bash) that treat any script as executable.
canDisableHooks() {
  local probe result=0
  probe="$(mktemp)"
  printf '#!/bin/sh\n' > "$probe"
  chmod -x "$probe"
  [ -x "$probe" ] && result=1
  rm -f "$probe"
  return "$result"
}

# Every hook file and its mode, to show that a refusal changed nothing.
hookSnapshot() {
  local file
  for file in "${1:-.git/hooks}"/pre-commit "${1:-.git/hooks}"/prepare-commit-msg; do
    if [ -f "$file" ]; then
      echo "== $file $([ -x "$file" ] && echo executable)"
      cat "$file"
    fi
  done
}

# Usage: assertRefused reason [hooks-dir]
assertRefused() {
  local reason="$1" dir="${2:-.git/hooks}" before
  before="$(hookSnapshot "$dir")"
  assertEqual "foreign-hook-present" "$(hook status)" "(status, $reason)"
  assertEqual "blocked:$reason" "$(hook install)"
  assertEqual "$before" "$(hookSnapshot "$dir")" "a refused install must change nothing"
}

# Usage: scratch name line... ; writes a file under _scratch/.
scratch() {
  local name="$1"
  shift
  mkdir -p _scratch
  printf '%s\n' "$@" > "_scratch/$name"
}

# Usage: commitOld git-commit-args... ; commits with an old author date, so that a
# commit made straight afterwards can't be mistaken for an amend of it.
commitOld() {
  GIT_AUTHOR_DATE="2000-01-01T00:00:00 +0000" git commit -q "$@"
}

seedRepo() {
  echo "seed" > seed.txt
  git add seed.txt
  commitOld -m seed
}

stageNormalFile() {
  echo "content" > "${1:-normal.md}"
  git add "${1:-normal.md}"
}

# What's staged under _scratch/, including intent-to-add.
stagingState() {
  git -c core.quotePath=false ls-files -s -- _scratch/
  git -c core.quotePath=false status --porcelain --untracked-files=all -- _scratch/
}

committedFiles() {
  git -c core.quotePath=false ls-tree -r --name-only HEAD
}

headSha() {
  git rev-parse -q --verify HEAD || echo none
}

assertNoLeftovers() {
  assertFileAbsent "$(git rev-parse --git-path scratch-dir-staged)" "(record) ${1:-}"
  assertFileAbsent "$(git rev-parse --git-path index.lock)" "(stale lock) ${1:-}"
}

# Installs the hooks and leaves _scratch/left.md unstaged with a record of it, as when
# git stops between the two hooks.
# Usage: makeLeftoverRecord [command-to-run-after-install]
makeLeftoverRecord() {
  hook install >/dev/null
  "${1:-true}"
  scratch left.md "left over"
  git add _scratch/left.md
  stageNormalFile
  git commit -F does-not-exist >/dev/null 2>&1
  assertEqual "?? _scratch/left.md" "$(git status --porcelain -uall -- _scratch/)" "(leftover setup)"
  assertFileExists .git/scratch-dir-staged "(leftover setup)"
}

# --- status ---

test_status_not_a_repo() {
  local plainDir output
  plainDir="$(mktemp -d)"
  cd "$plainDir"
  output="$(hook status)"
  assertEqual "not-a-repo" "$output"
  cd "$scriptDir"
  rm -rf "$plainDir"
}

test_status_not_installed() {
  assertEqual "not-installed" "$(hook status)"
}

test_status_skip_repo() {
  git config --local scratchSkill.skipHookPrompt true
  assertEqual "skip-repo" "$(hook status)"
}

test_status_skip_global() {
  git config --global scratchSkill.skipHookPrompt true
  assertEqual "skip-global" "$(hook status)"
}

test_status_global_skip_wins_over_local_no() {
  git config --global scratchSkill.skipHookPrompt true
  git config --local scratchSkill.skipHookPrompt false
  assertEqual "skip-global" "$(hook status)"
}

test_status_installed() {
  hook install >/dev/null
  assertEqual "installed" "$(hook status)"
}

test_status_foreign_plain_hook() {
  local hooksDir
  hooksDir="$(git rev-parse --git-path hooks)"
  mkdir -p "$hooksDir"
  printf '#!/bin/sh\necho hi\n' > "$hooksDir/pre-commit"
  chmod +x "$hooksDir/pre-commit"
  assertEqual "foreign-hook-present" "$(hook status)"
}

test_status_foreign_precommit_framework() {
  echo "repos: []" > .pre-commit-config.yaml
  assertEqual "foreign-hook-present" "$(hook status)"
}

test_status_foreign_lefthook() {
  touch lefthook.yml
  assertEqual "foreign-hook-present" "$(hook status)"
}

test_status_foreign_framework_from_subdirectory() {
  echo "repos: []" > .pre-commit-config.yaml
  mkdir sub
  cd sub
  assertEqual "foreign-hook-present" "$(hook status)"
}

test_status_not_a_repo_inside_git_dir() {
  cd .git
  assertEqual "not-a-repo" "$(hook status)"
}

test_status_outdated() {
  writeHook '#!/bin/sh' "$(oldHookBlock)"
  assertEqual "outdated" "$(hook status)"
}

test_status_installed_with_crlf_line_endings() {
  hook install >/dev/null
  awk '{ printf "%s\r\n", $0 }' .git/hooks/pre-commit > crlf
  cat crlf > .git/hooks/pre-commit
  assertEqual "installed" "$(hook status)"
}

test_status_skip_repo_wins_over_outdated() {
  writeHook '#!/bin/sh' "$(oldHookBlock)"
  git config --local scratchSkill.skipHookPrompt true
  assertEqual "skip-repo" "$(hook status)"
}

test_status_foreign_when_end_marker_missing() {
  writeHook '#!/bin/sh' '# >>> scratch-dir-skill >>>' 'echo mine'
  assertEqual "foreign-hook-present" "$(hook status)"
}

# --- install ---

test_install_writes_marked_executable_hook() {
  local hooksDir output
  hooksDir="$(git rev-parse --git-path hooks)"
  output="$(hook install)"
  assertEqual "installed:$hooksDir/pre-commit" "$output"
  assertContains "$(cat "$hooksDir/pre-commit")" "scratch-dir-skill"
  assertExecutable "$hooksDir/pre-commit"
}

test_install_idempotent() {
  local hooksDir
  hooksDir="$(git rev-parse --git-path hooks)"
  hook install >/dev/null
  assertEqual "already-installed:$hooksDir/pre-commit" "$(hook install)"
}

test_install_targets_husky_when_core_hooks_path_set() {
  # A Husky repo sets core.hooksPath=.husky itself; hooksDir() resolves that.
  mkdir .husky
  git config core.hooksPath .husky
  assertEqual "installed:.husky/pre-commit" "$(hook install)"
  assertContains "$(cat .husky/pre-commit)" "scratch-dir-skill"
}

test_install_ignores_bare_husky_dir_without_core_hooks_path() {
  # A repo can have .husky/ files checked in (e.g. from package.json's "prepare"
  # script) before `npm install` has run, so core.hooksPath isn't set yet. Install
  # must target the real hooks directory in that case, not .husky/pre-commit, since
  # git wouldn't actually execute a hook placed there.
  local hooksDir
  hooksDir="$(git rev-parse --git-path hooks)"
  mkdir .husky
  assertEqual "installed:$hooksDir/pre-commit" "$(hook install)"
  assertFileAbsent ".husky/pre-commit" "install must not write into .husky/ unless core.hooksPath actually points there"
}

test_install_blocked_when_framework_managed() {
  echo "repos: []" > .pre-commit-config.yaml
  assertEqual "blocked:framework-managed" "$(hook install)"
}

test_install_preserves_existing_foreign_content() {
  local hooksDir
  hooksDir="$(git rev-parse --git-path hooks)"
  mkdir -p "$hooksDir"
  printf '#!/bin/sh\necho existing-hook-ran\n' > "$hooksDir/pre-commit"
  chmod +x "$hooksDir/pre-commit"
  hook install >/dev/null
  local content
  content="$(cat "$hooksDir/pre-commit")"
  assertContains "$content" "existing-hook-ran"
  assertContains "$content" "scratch-dir-skill"
}

test_install_blocked_when_framework_managed_from_subdirectory() {
  echo "repos: []" > .pre-commit-config.yaml
  mkdir sub
  cd sub
  assertEqual "blocked:framework-managed" "$(hook install)"
}

test_install_from_subdirectory_with_relative_core_hooks_path() {
  mkdir .husky sub
  git config core.hooksPath .husky
  cd sub
  hook install >/dev/null
  assertFileExists "$tmpRepo/.husky/pre-commit"
  assertFileAbsent "$tmpRepo/sub/.husky/pre-commit"
}

test_install_runs_before_existing_hook_exits() {
  writeHook '#!/bin/sh' 'exit 0'
  hook install >/dev/null
  assertEqual "#!/bin/sh" "$(head -n 1 .git/hooks/pre-commit)" "shebang must stay on the first line"
  scratch note.md "content"
  stageNormalFile
  git add _scratch/note.md
  git commit -q -m "commit" >/dev/null 2>&1
  assertSuccess "$?"
  assertEqual "normal.md" "$(committedFiles)"
}

test_install_into_hook_with_no_trailing_newline() {
  local hooksDir
  hooksDir="$(git rev-parse --git-path hooks)"
  mkdir -p "$hooksDir"
  printf '#!/bin/sh' > "$hooksDir/pre-commit"
  hook install >/dev/null
  assertEqual "#!/bin/sh" "$(head -n 1 "$hooksDir/pre-commit")"
  assertEqual "installed" "$(hook status)"
}

test_install_upgrades_outdated_block() {
  writeHook '#!/bin/sh' "$(oldHookBlock)"
  assertEqual "upgraded:.git/hooks/pre-commit" "$(hook install)"
  assertEqual "installed" "$(hook status)"
  assertEqual "1" "$(grep -c '>>> scratch-dir-skill' .git/hooks/pre-commit)" "old block should be replaced"
  assertExecutable .git/hooks/pre-commit
}

test_install_upgrade_moves_block_above_existing_content() {
  writeHook '#!/bin/sh' 'exit 0' "$(oldHookBlock)"
  hook install >/dev/null
  assertContains "$(cat .git/hooks/pre-commit)" "exit 0"
  scratch note.md "content"
  stageNormalFile
  git add _scratch/note.md
  git commit -q -m "commit" >/dev/null 2>&1
  assertSuccess "$?"
  assertEqual "normal.md" "$(committedFiles)"
}

test_install_leaves_block_with_missing_end_marker_alone() {
  writeHook '#!/bin/sh' '# >>> scratch-dir-skill >>>' 'echo mine'
  local before
  before="$(cat .git/hooks/pre-commit)"
  assertEqual "blocked:damaged-block" "$(hook install)"
  assertEqual "$before" "$(cat .git/hooks/pre-commit)"
}

# --- uninstall ---

test_uninstall_when_not_installed() {
  assertEqual "not-installed" "$(hook uninstall)"
}

test_uninstall_removes_block_keeps_foreign_content() {
  local hooksDir content
  hooksDir="$(git rev-parse --git-path hooks)"
  mkdir -p "$hooksDir"
  printf '#!/bin/sh\necho existing-hook-ran\n' > "$hooksDir/pre-commit"
  chmod +x "$hooksDir/pre-commit"
  hook install >/dev/null
  hook uninstall >/dev/null
  content="$(cat "$hooksDir/pre-commit")"
  assertContains "$content" "existing-hook-ran"
  assertNotContains "$content" "scratch-dir-skill"
}

test_uninstall_keeps_foreign_hook_executable() {
  local hooksDir
  hooksDir="$(git rev-parse --git-path hooks)"
  mkdir -p "$hooksDir"
  printf '#!/bin/sh\necho existing-hook-ran\n' > "$hooksDir/pre-commit"
  chmod +x "$hooksDir/pre-commit"
  hook install >/dev/null
  hook uninstall >/dev/null
  assertExecutable "$hooksDir/pre-commit"
}

test_uninstall_deletes_bare_stub_entirely() {
  local hooksDir
  hooksDir="$(git rev-parse --git-path hooks)"
  hook install >/dev/null
  hook uninstall >/dev/null
  assertFileAbsent "$hooksDir/pre-commit"
  assertEqual "not-installed" "$(hook status)"
}

test_uninstall_removes_outdated_block() {
  writeHook '#!/bin/sh' 'echo mine' "$(oldHookBlock)"
  hook uninstall >/dev/null
  assertEqual "$(printf '#!/bin/sh\necho mine')" "$(cat .git/hooks/pre-commit)"
}

test_uninstall_leaves_block_with_missing_end_marker_alone() {
  writeHook '#!/bin/sh' '# >>> scratch-dir-skill >>>' 'echo mine'
  local before
  before="$(cat .git/hooks/pre-commit)"
  assertEqual "blocked:damaged-block" "$(hook uninstall)"
  assertEqual "$before" "$(cat .git/hooks/pre-commit)"
}

# --- two hooks: status, install, uninstall ---

test_install_writes_both_hooks() {
  hook install >/dev/null
  assertExecutable .git/hooks/pre-commit
  assertExecutable .git/hooks/prepare-commit-msg
  assertContains "$(cat .git/hooks/prepare-commit-msg)" "scratch-dir-skill"
  assertEqual "#!/bin/sh" "$(head -n 1 .git/hooks/prepare-commit-msg)"
}

test_status_outdated_when_prepare_commit_msg_missing() {
  hook install >/dev/null
  rm .git/hooks/prepare-commit-msg
  assertEqual "outdated" "$(hook status)"
  assertEqual "upgraded:.git/hooks/pre-commit" "$(hook install)"
  assertEqual "installed" "$(hook status)"
}

test_status_outdated_when_a_hook_is_not_executable() {
  canDisableHooks || return 0
  local name
  for name in pre-commit prepare-commit-msg; do
    hook install >/dev/null
    chmod -x ".git/hooks/$name"
    assertEqual "outdated" "$(hook status)" "($name)"
    assertEqual "upgraded:.git/hooks/pre-commit" "$(hook install)"
    assertExecutable ".git/hooks/$name"
  done
}

test_status_outdated_when_only_prepare_commit_msg_has_block() {
  hook install >/dev/null
  rm .git/hooks/pre-commit
  assertEqual "outdated" "$(hook status)"
}

test_status_foreign_prepare_commit_msg_only() {
  writeNamedHook prepare-commit-msg '#!/bin/sh' 'echo mine'
  assertEqual "foreign-hook-present" "$(hook status)"
}

test_install_preserves_foreign_prepare_commit_msg() {
  writeNamedHook prepare-commit-msg '#!/bin/sh' 'echo mine'
  assertEqual "installed:.git/hooks/pre-commit" "$(hook install)"
  assertContains "$(cat .git/hooks/prepare-commit-msg)" "echo mine"
  assertContains "$(cat .git/hooks/prepare-commit-msg)" "scratch-dir-skill"
  assertEqual "installed" "$(hook status)"
}

test_install_upgrades_blocking_block() {
  writeHook '#!/bin/sh' "$(blockingHookBlock)"
  assertEqual "outdated" "$(hook status)"
  assertEqual "upgraded:.git/hooks/pre-commit" "$(hook install)"
  assertEqual "installed" "$(hook status)"
  assertNotContains "$(cat .git/hooks/pre-commit)" "Unstage with"
}

test_install_upgrade_adds_to_existing_prepare_commit_msg() {
  writeHook '#!/bin/sh' "$(blockingHookBlock)"
  writeNamedHook prepare-commit-msg '#!/bin/sh' 'echo mine'
  assertEqual "outdated" "$(hook status)"
  assertEqual "upgraded:.git/hooks/pre-commit" "$(hook install)"
  assertContains "$(cat .git/hooks/prepare-commit-msg)" "echo mine"
}

test_refuses_damaged_block_in_prepare_commit_msg() {
  writeNamedHook prepare-commit-msg '#!/bin/sh' '# >>> scratch-dir-skill >>>' 'echo mine'
  assertRefused damaged-block
}

test_refuses_non_shell_hooks() {
  writeHook '#!/usr/bin/env python3' 'print("hi")'
  assertRefused non-shell-hook
  rm .git/hooks/pre-commit
  writeNamedHook prepare-commit-msg '#!/usr/bin/perl -w' 'print "hi";'
  assertRefused non-shell-hook
}

test_install_accepts_shell_shebang_variants() {
  local shebang
  for shebang in '#!/bin/bash' '#!/usr/bin/env bash' '#!/usr/bin/env -S bash -e' '#! /bin/sh -e' '#!/usr/bin/zsh'; do
    writeHook "$shebang" 'echo mine'
    rm -f .git/hooks/prepare-commit-msg
    assertEqual "installed:.git/hooks/pre-commit" "$(hook install)" "($shebang)"
  done
}

test_refuses_disabled_prepare_commit_msg() {
  canDisableHooks || return 0
  writeNamedHook prepare-commit-msg '#!/bin/sh' 'echo mine'
  chmod -x .git/hooks/prepare-commit-msg
  assertRefused disabled-hook
  writeHook '#!/bin/sh' "$(blockingHookBlock)"
  assertRefused disabled-hook
}

test_refuses_husky_generated_hooks_dir() {
  mkdir -p .husky/_
  git config core.hooksPath .husky/_
  assertRefused framework-managed .husky/_
  assertFileAbsent .husky/_/pre-commit
  printf '%s\n' '#!/bin/sh' "$(blockingHookBlock)" > .husky/_/pre-commit
  chmod +x .husky/_/pre-commit
  assertRefused framework-managed .husky/_
}

test_refuses_one_file_serving_both_hooks() {
  writeNamedHook dispatch '#!/bin/sh' 'echo mine'
  ln -s dispatch .git/hooks/pre-commit
  ln -s dispatch .git/hooks/prepare-commit-msg
  [ -L .git/hooks/pre-commit ] || return 0 # git-bash copies instead of linking
  assertRefused shared-hook-file
}

test_uninstall_removes_both_hooks() {
  hook install >/dev/null
  assertEqual "removed:.git/hooks/pre-commit" "$(hook uninstall)"
  assertFileAbsent .git/hooks/pre-commit
  assertFileAbsent .git/hooks/prepare-commit-msg
}

test_uninstall_keeps_foreign_prepare_commit_msg() {
  writeNamedHook prepare-commit-msg '#!/bin/sh' 'echo mine'
  hook install >/dev/null
  hook uninstall >/dev/null
  assertEqual "$(printf '#!/bin/sh\necho mine')" "$(cat .git/hooks/prepare-commit-msg)"
  assertExecutable .git/hooks/prepare-commit-msg
}

test_uninstall_changes_nothing_when_either_block_is_damaged() {
  hook install >/dev/null
  writeNamedHook prepare-commit-msg '#!/bin/sh' '# >>> scratch-dir-skill >>>' 'echo mine'
  local before
  before="$(hookSnapshot)"
  assertEqual "blocked:damaged-block" "$(hook uninstall)"
  assertEqual "$before" "$(hookSnapshot)"
}

test_uninstall_restores_and_deletes_leftover_record() {
  hook install >/dev/null
  mkdir _scratch
  echo "staged" > _scratch/note.md
  echo "intended" > _scratch/intent.md
  local blob
  blob="$(git hash-object -w _scratch/note.md)"
  printf 'none 1\n100644 %s\t_scratch/note.md\nN\t_scratch/intent.md\n' "$blob" > .git/scratch-dir-staged
  assertEqual "removed:.git/hooks/pre-commit" "$(hook uninstall)"
  assertEqual "$(printf ' A _scratch/intent.md\nA  _scratch/note.md')" "$(git status --porcelain -- _scratch/)"
  assertFileAbsent .git/scratch-dir-staged
}

# --- ordinary commits ---

test_commit_leaves_new_scratch_file_out_and_staged() {
  hook install >/dev/null
  scratch note.md "content"
  stageNormalFile
  git add _scratch
  local before output
  before="$(stagingState)"
  output="$(git commit -m "commit" 2>&1)"
  assertSuccess "$?"
  assertEqual "normal.md" "$(committedFiles)"
  assertEqual "$before" "$(stagingState)"
  assertContains "$output" "$(printf 'Left out of this commit (still staged):\n  _scratch/note.md')"
  assertNoLeftovers
}

test_commit_keeps_partial_staging() {
  hook install >/dev/null
  scratch note.md "staged version"
  git add _scratch
  scratch note.md "working version"
  stageNormalFile
  local before
  before="$(stagingState)"
  git commit -q -m "commit" >/dev/null 2>&1
  assertSuccess "$?"
  assertEqual "$before" "$(stagingState)"
  assertEqual "staged version" "$(git show :_scratch/note.md)"
  assertEqual "working version" "$(cat _scratch/note.md)"
}

test_commit_leaves_out_copies() {
  seq 50 > source.txt
  mkdir _scratch
  seq 60 > _scratch/inner.txt
  git add source.txt _scratch/inner.txt
  commitOld -m "seed"
  git config diff.renames copies
  hook install >/dev/null
  cp source.txt _scratch/copy.txt
  cp _scratch/inner.txt _scratch/inner-copy.txt
  echo "changed" >> source.txt
  echo "changed" >> _scratch/inner.txt
  git add source.txt _scratch
  git commit -q -m "commit" >/dev/null 2>&1
  assertSuccess "$?"
  assertEqual "$(printf '_scratch/inner.txt\nsource.txt')" "$(committedFiles)"
  assertEqual "$(printf 'A  _scratch/copy.txt\nA  _scratch/inner-copy.txt')" "$(git status --porcelain -- _scratch/)"
}

test_commit_leaves_out_awkward_filenames() {
  hook install >/dev/null
  scratch "café.md" "content"
  scratch "with space.md" "content"
  scratch ' leading.md' "content"
  # Not valid filenames on Windows.
  echo "content" 2>/dev/null > '_scratch/quo"te.md'
  echo "content" 2>/dev/null > '_scratch/back\slash.md'
  stageNormalFile
  git add _scratch
  local before output
  before="$(stagingState)"
  output="$(git commit -m "commit" 2>&1)"
  assertSuccess "$?"
  assertEqual "normal.md" "$(committedFiles)"
  assertEqual "$before" "$(stagingState)"
  assertContains "$output" "_scratch/café.md" "filename should be readable"
  assertNoLeftovers
}

test_commit_prints_nothing_without_scratch_files() {
  hook install >/dev/null
  stageNormalFile
  assertEqual "" "$(git commit -q -m "normal commit" 2>&1)"
  assertNoLeftovers
}

test_commit_includes_changes_to_committed_scratch_files() {
  scratch edited.md "v1"
  scratch deleted.md "v1"
  git add _scratch
  commitOld -m "seed"
  hook install >/dev/null
  scratch edited.md "v2"
  git add _scratch/edited.md
  git rm -q _scratch/deleted.md
  git commit -q -m "modify" >/dev/null 2>&1
  assertSuccess "$?"
  assertEqual "_scratch/edited.md" "$(committedFiles)"
  assertEqual "v2" "$(git show HEAD:_scratch/edited.md)"
}

test_commit_allows_move_out_of_scratch() {
  scratch draft.md "content"
  git add _scratch/draft.md
  commitOld -m "seed"
  hook install >/dev/null
  git mv _scratch/draft.md promoted.md
  git commit -q -m "promote"
  assertSuccess "$?"
  assertEqual "promoted.md" "$(committedFiles)"
}

test_commit_leaves_intent_to_add_alone() {
  seedRepo
  hook install >/dev/null
  scratch intent.md "content"
  git add -N _scratch/intent.md
  stageNormalFile
  git commit -q -m "commit" >/dev/null 2>&1
  assertSuccess "$?"
  assertEqual " A _scratch/intent.md" "$(git status --porcelain -- _scratch/)"
}

test_commit_all_keeps_intent_to_add() {
  seedRepo
  hook install >/dev/null
  scratch intent.md "content"
  scratch staged.md "content"
  git add -N _scratch/intent.md
  git add _scratch/staged.md
  echo "changed" >> seed.txt
  local before
  before="$(stagingState)"
  git commit -q -a -m "commit" >/dev/null 2>&1
  assertSuccess "$?"
  assertEqual "seed.txt" "$(committedFiles)"
  assertEqual "$before" "$(stagingState)"
  assertNoLeftovers
}

test_commit_all_with_empty_message_keeps_intent_to_add() {
  seedRepo
  hook install >/dev/null
  scratch intent.md "content"
  git add -N _scratch/intent.md
  echo "changed" >> seed.txt
  local before
  before="$(stagingState)"
  GIT_EDITOR=true git commit -q -a >/dev/null 2>&1
  assertFailure "$?"
  assertEqual "$before" "$(stagingState)"
  assertNoLeftovers
}

test_commit_all_keeps_glob_like_intent_to_add_names_apart() {
  seedRepo
  hook install >/dev/null
  scratch 'f[1]' "content"
  scratch f1 "content"
  git add -N _scratch
  echo "changed" >> seed.txt
  local before
  before="$(stagingState)"
  git commit -q -a -m "commit" >/dev/null 2>&1
  assertSuccess "$?"
  assertEqual "$before" "$(stagingState)"
}

test_commit_path_leaves_scratch_staged() {
  seedRepo
  hook install >/dev/null
  scratch note.md "content"
  git add _scratch
  echo "changed" >> seed.txt
  local before
  before="$(stagingState)"
  git commit -q -m "commit" seed.txt >/dev/null 2>&1
  assertSuccess "$?"
  assertEqual "seed.txt" "$(committedFiles)"
  assertEqual "$before" "$(stagingState)"
  git commit -q -m "commit" seed.txt _scratch/note.md >/dev/null 2>&1
  assertEqual "seed.txt" "$(committedFiles)"
  assertEqual "$before" "$(stagingState)"
  assertNoLeftovers
}

test_commit_amend_leaves_scratch_out() {
  seedRepo
  hook install >/dev/null
  scratch note.md "content"
  git add _scratch
  stageNormalFile
  git commit -q --amend -m "amended" >/dev/null 2>&1
  assertSuccess "$?"
  assertEqual "$(printf 'normal.md\nseed.txt')" "$(committedFiles)"
  assertEqual "A  _scratch/note.md" "$(git status --porcelain)"
}

test_commit_in_linked_worktree() {
  seedRepo
  hook install >/dev/null
  git worktree add -q --detach "$tmpHome/linked" >/dev/null 2>&1
  cd "$tmpHome/linked"
  scratch note.md "content"
  git add _scratch
  stageNormalFile
  local before
  before="$(stagingState)"
  git commit -q -m "commit" >/dev/null 2>&1
  assertSuccess "$?"
  assertEqual "$(printf 'normal.md\nseed.txt')" "$(committedFiles)"
  assertEqual "$before" "$(stagingState)"
  assertNoLeftovers
}

test_hook_run_outside_a_commit_changes_nothing() {
  hook install >/dev/null
  scratch note.md "content"
  git add _scratch
  local before
  before="$(stagingState)"
  env -u GIT_INDEX_FILE sh .git/hooks/pre-commit >/dev/null 2>&1
  assertEqual "$before" "$(stagingState)"
}

# --- aborted commits ---

# Usage: assertStagingSurvives expected-exit(success|failure) pre-commit-step...
# Runs a plain commit and a "commit -a" with the given steps after our block.
assertStagingSurvives() {
  local expected="$1" before code flag
  shift
  seedRepo
  writeHook "$@"
  hook install >/dev/null
  scratch note.md "staged version"
  scratch intent.md "content"
  git add _scratch/note.md
  git add -N _scratch/intent.md
  scratch note.md "working version"
  before="$(stagingState)"
  for flag in "-q" "-a"; do
    echo "$flag" >> seed.txt
    git add seed.txt
    git commit "$flag" -m "commit $flag" >/dev/null 2>&1
    code=$?
    if [ "$expected" = success ]; then assertSuccess "$code" "($flag)"; else assertFailure "$code" "($flag)"; fi
    assertEqual "$before" "$(stagingState)" "($flag)"
    assertNotContains "$(committedFiles)" "_scratch" "($flag)"
    assertNoLeftovers "($flag)"
  done
}

test_staging_survives_failing_later_step() {
  assertStagingSurvives failure '#!/bin/sh' 'exit 1'
}

test_staging_survives_later_exit_zero() {
  assertStagingSurvives success '#!/bin/sh' 'exit 0'
}

test_staging_survives_later_exec() {
  assertStagingSurvives success '#!/bin/sh' 'exec true'
}

test_staging_survives_interrupt() {
  assertStagingSurvives failure '#!/bin/sh' 'kill -TERM $$' 'exit 0'
}

test_staging_survives_later_step_changing_directory() {
  mkdir elsewhere
  assertStagingSurvives failure '#!/bin/sh' 'cd elsewhere' 'exit 1'
}

test_staging_survives_later_step_unsetting_the_index() {
  assertStagingSurvives failure '#!/bin/sh' 'unset GIT_INDEX_FILE' 'exit 1'
}

test_staging_survives_strict_existing_hook() {
  assertStagingSurvives failure '#!/bin/sh -eu' 'false'
}

test_staging_survives_strict_bash_hook() {
  assertStagingSurvives success '#!/usr/bin/env bash' 'set -euo pipefail' 'IFS=:' 'true'
}

test_vanished_temporary_index_leaves_no_lock() {
  seedRepo
  # Stands in for git giving up on the commit while the hook is still running.
  writeHook '#!/bin/sh' 'rm -f "$GIT_INDEX_FILE"' 'exit 1'
  hook install >/dev/null
  scratch note.md "content"
  git add _scratch
  echo "changed" >> seed.txt
  git commit -q -a -m "commit" >/dev/null 2>&1
  assertFailure "$?"
  assertEqual "A  _scratch/note.md" "$(git status --porcelain -- _scratch/)"
  assertNoLeftovers
}

test_staging_survives_empty_message() {
  hook install >/dev/null
  scratch note.md "content"
  git add _scratch
  stageNormalFile
  local before
  before="$(stagingState)"
  GIT_EDITOR=true git commit -q >/dev/null 2>&1
  assertFailure "$?"
  assertEqual "$before" "$(stagingState)"
  assertNoLeftovers
}

test_staging_survives_failing_commit_msg() {
  hook install >/dev/null
  writeNamedHook commit-msg '#!/bin/sh' 'exit 1'
  scratch note.md "content"
  git add _scratch
  stageNormalFile
  local before
  before="$(stagingState)"
  git commit -q -m "commit" >/dev/null 2>&1
  assertFailure "$?"
  assertEqual "$before" "$(stagingState)"
  assertNoLeftovers
}

test_no_verify_after_failed_commit_includes_scratch() {
  writeHook '#!/bin/sh' 'exit 1'
  hook install >/dev/null
  scratch note.md "content"
  git add _scratch
  git commit -q -m "fails" >/dev/null 2>&1
  git commit -q --no-verify -m "forced" >/dev/null 2>&1
  assertSuccess "$?"
  assertEqual "_scratch/note.md" "$(committedFiles)"
}

# --- leftover records ---

test_leftover_recovered_by_next_commit() {
  makeLeftoverRecord
  git commit -q -m "next" >/dev/null 2>&1
  assertSuccess "$?"
  assertEqual "normal.md" "$(committedFiles)"
  assertEqual "A  _scratch/left.md" "$(git status --porcelain)"
  assertNoLeftovers
}

test_leftover_kept_by_commit_path_then_restored() {
  seedRepo
  makeLeftoverRecord
  git commit -q -m "path only" normal.md >/dev/null 2>&1
  assertSuccess "$?"
  assertFileExists .git/scratch-dir-staged
  stageNormalFile other.md
  git commit -q -m "next" >/dev/null 2>&1
  assertEqual "A  _scratch/left.md" "$(git status --porcelain)"
  assertNoLeftovers
}

test_leftover_kept_by_aborted_commit_all_then_restored() {
  seedRepo
  makeLeftoverRecord
  echo "changed" >> seed.txt
  GIT_EDITOR=true git commit -q -a >/dev/null 2>&1
  assertFailure "$?"
  assertFileExists .git/scratch-dir-staged
  git commit -q -m "next" >/dev/null 2>&1
  assertEqual "A  _scratch/left.md" "$(git status --porcelain -- _scratch/)"
  assertNoLeftovers
}

test_leftover_kept_by_failing_commit_all() {
  seedRepo
  makeLeftoverRecord
  printf '%s\n' 'exit 1' >> .git/hooks/pre-commit
  echo "changed" >> seed.txt
  git commit -q -a -m "fails" >/dev/null 2>&1
  assertFailure "$?"
  assertContains "$(cat .git/scratch-dir-staged)" "_scratch/left.md"
}

test_leftover_not_applied_during_rebase() {
  seedRepo
  git switch -q -c other
  stageNormalFile other.md
  commitOld -m "other"
  git switch -q main
  stageNormalFile main.md
  commitOld -m "main"
  makeLeftoverRecord
  git rm -q --cached normal.md
  git rebase -q other >/dev/null 2>&1
  assertSuccess "$?"
  assertEqual "?? _scratch/left.md" "$(git status --porcelain -uall -- _scratch/)"
  assertFileExists .git/scratch-dir-staged
}

# Git Bash gives every hook a parent process ID of 1.
hideParentProcess() {
  local name
  for name in pre-commit prepare-commit-msg; do
    sed 's/\$PPID/1/g' ".git/hooks/$name" > "$tmpHome/patched"
    cat "$tmpHome/patched" > ".git/hooks/$name"
  done
}

# Usage: assertNoVerifyAfterLeftover [command-to-run-after-install]
assertNoVerifyAfterLeftover() {
  makeLeftoverRecord "$@"
  scratch left.md "newer"
  git add _scratch/left.md
  # Where the parent process is hidden, only the author date tells this commit from the
  # interrupted one, and both can otherwise fall within the same second.
  GIT_AUTHOR_DATE="2001-01-01T00:00:00 +0000" git commit -q --no-verify -m "forced" >/dev/null 2>&1
  assertSuccess "$?"
  assertEqual "$(printf '_scratch/left.md\nnormal.md')" "$(committedFiles)"
  assertEqual "newer" "$(git show HEAD:_scratch/left.md)"
}

test_no_verify_with_leftover_record_and_file_added_again() {
  assertNoVerifyAfterLeftover
}

test_no_verify_with_leftover_record_when_parent_process_is_hidden() {
  assertNoVerifyAfterLeftover hideParentProcess
}

# --- a broken install ---

# Usage: assertBrokenInstallIsSafe
assertBrokenInstallIsSafe() {
  assertEqual "outdated" "$(hook status)"
  stageNormalFile
  git commit -q -m "no scratch files" >/dev/null 2>&1
  assertSuccess "$?"
  scratch note.md "content"
  git add _scratch
  stageNormalFile other.md
  local before
  before="$(stagingState)"
  git commit -q -m "scratch files" >/dev/null 2>&1
  assertFailure "$?"
  assertEqual "$before" "$(stagingState)"
  assertNoLeftovers
}

test_missing_prepare_commit_msg_blocks_only_scratch_commits() {
  hook install >/dev/null
  rm .git/hooks/prepare-commit-msg
  assertBrokenInstallIsSafe
}

test_disabled_prepare_commit_msg_blocks_only_scratch_commits() {
  canDisableHooks || return 0
  hook install >/dev/null
  chmod -x .git/hooks/prepare-commit-msg
  assertBrokenInstallIsSafe
}

# --- refusal: moves into _scratch/ ---

# Usage: assertMoveRefused old new ; for a move that is already staged.
assertMoveRefused() {
  local old="$1" new="$2" before head output
  before="$(git status --porcelain -uall)"
  head="$(headSha)"
  output="$(git commit -m "should be refused" 2>&1)"
  assertFailure "$?"
  assertContains "$output" "Commit blocked"
  assertContains "$output" "$old -> $new"
  assertContains "$output" "git restore --staged"
  assertEqual "$head" "$(headSha)"
  assertEqual "$before" "$(git status --porcelain -uall)"
  assertNoLeftovers
}

test_commit_refused_for_move_into_scratch() {
  seq 50 > outside.md
  git add outside.md
  commitOld -m "seed"
  hook install >/dev/null
  mkdir _scratch
  git mv outside.md _scratch/moved.md
  assertMoveRefused outside.md _scratch/moved.md
}

test_commit_refused_for_move_within_scratch() {
  mkdir _scratch
  seq 50 > _scratch/old.md
  git add _scratch
  commitOld -m "seed"
  hook install >/dev/null
  git mv _scratch/old.md _scratch/new.md
  assertMoveRefused _scratch/old.md _scratch/new.md
}

test_commit_refused_for_unstaged_move_added_with_add_all() {
  seq 50 > outside.md
  git add outside.md
  commitOld -m "seed"
  git config diff.renames false
  hook install >/dev/null
  mkdir _scratch
  mv outside.md "_scratch/café.md"
  git add -A
  assertMoveRefused outside.md "_scratch/café.md"
}

test_unstaging_move_target_commits_the_deletion() {
  seq 50 > outside.md
  git add outside.md
  commitOld -m "seed"
  hook install >/dev/null
  mkdir _scratch
  git mv outside.md _scratch/moved.md
  git restore --staged _scratch/moved.md
  git commit -q -m "delete" >/dev/null 2>&1
  assertSuccess "$?"
  assertEqual "" "$(committedFiles)"
}

# --- refusal: a later step stages scratch files ---

# Usage: assertRestagingRefused step
assertRestagingRefused() {
  seedRepo
  writeHook '#!/bin/sh' "$1"
  hook install >/dev/null
  scratch partial.md "staged version"
  git add _scratch/partial.md
  scratch partial.md "working version"
  scratch intent.md "content"
  git add -N _scratch/intent.md
  scratch untracked.md "content"
  stageNormalFile
  local before head output
  before="$(stagingState)"
  head="$(headSha)"
  output="$(git commit -m "should be refused" 2>&1)"
  assertFailure "$?"
  assertContains "$output" "Commit blocked"
  assertContains "$output" "_scratch/untracked.md"
  assertEqual "$head" "$(headSha)"
  assertEqual "$before" "$(stagingState)"
  assertEqual "staged version" "$(git show :_scratch/partial.md)"
  assertNoLeftovers
}

test_commit_refused_when_later_step_stages_scratch() {
  assertRestagingRefused 'git add .'
}

test_commit_refused_when_later_step_execs_git_add() {
  assertRestagingRefused 'exec git add .'
}

test_commit_all_refused_when_later_step_stages_scratch() {
  seedRepo
  writeHook '#!/bin/sh' 'git add .'
  hook install >/dev/null
  scratch note.md "content"
  git add _scratch
  echo "changed" >> seed.txt
  local before head
  before="$(stagingState)"
  head="$(headSha)"
  git commit -q -a -m "should be refused" >/dev/null 2>&1
  assertFailure "$?"
  assertEqual "$head" "$(headSha)"
  assertEqual "$before" "$(stagingState)"
  assertNoLeftovers
}

# --- refusal: only scratch files staged ---

# Usage: assertOnlyScratchRefused commit-args...
assertOnlyScratchRefused() {
  local before head output
  before="$(stagingState)"
  head="$(headSha)"
  output="$(git commit "$@" 2>&1)"
  assertFailure "$?" "($*)"
  assertContains "$output" "Only new _scratch/ files are staged. Did you forget git add? To reword or make an empty commit, add --only."
  assertNotContains "$output" "Left out of this commit"
  assertEqual "$head" "$(headSha)" "($*)"
  assertEqual "$before" "$(stagingState)" "($*)"
  assertNoLeftovers "($*)"
}

test_commit_refused_when_only_scratch_is_staged() {
  seedRepo
  hook install >/dev/null
  scratch note.md "content"
  git add _scratch
  echo "unstaged change" >> seed.txt
  assertOnlyScratchRefused -m "forgot"
  assertOnlyScratchRefused -m "forgot" _scratch/note.md
  assertOnlyScratchRefused -m "empty" --allow-empty
}

test_first_commit_refused_when_only_scratch_is_staged() {
  hook install >/dev/null
  scratch note.md "content"
  git add _scratch
  assertOnlyScratchRefused -m "forgot"
}

test_only_flag_gets_past_the_refusal() {
  seedRepo
  hook install >/dev/null
  scratch note.md "content"
  git add _scratch
  git commit -q --allow-empty --only -m "empty" >/dev/null 2>&1
  assertSuccess "$?"
  assertEqual "empty" "$(git log -1 --format=%s)"
  assertEqual "seed.txt" "$(committedFiles)"
  assertEqual "A  _scratch/note.md" "$(git status --porcelain)"
}

test_amend_allowed_when_only_scratch_is_staged() {
  seedRepo
  hook install >/dev/null
  scratch note.md "content"
  git add _scratch
  git commit -q --amend -m "reworded" >/dev/null 2>&1
  assertSuccess "$?"
  assertEqual "reworded" "$(git log -1 --format=%s)"
  assertEqual "seed.txt" "$(committedFiles)"
  git commit -q --amend --no-edit >/dev/null 2>&1
  assertSuccess "$?"
  assertEqual "A  _scratch/note.md" "$(git status --porcelain)"
  assertNoLeftovers
}

test_amend_of_signed_commit_allowed_when_signatures_are_shown() {
  command -v ssh-keygen >/dev/null || return 0
  ssh-keygen -q -t ed25519 -N "" -f "$tmpHome/key"
  printf 'test@example.com %s\n' "$(cat "$tmpHome/key.pub")" > "$tmpHome/signers"
  git config gpg.format ssh
  git config user.signingkey "$tmpHome/key"
  git config gpg.ssh.allowedSignersFile "$tmpHome/signers"
  git config commit.gpgsign true
  git config log.showSignature true
  seedRepo
  assertContains "$(git log -1 2>&1)" "signature" "(signing setup)"
  hook install >/dev/null
  scratch note.md "content"
  git add _scratch
  git commit -q --amend -m "reworded" >/dev/null 2>&1
  assertSuccess "$?"
}

# Git isn't documented to give hooks the author date of the commit being amended. If it
# stops doing so, this says why the amend tests started failing.
test_git_gives_hooks_the_amended_commits_author_date() {
  seedRepo
  writeHook '#!/bin/sh' 'printf "%s\n" "$GIT_AUTHOR_DATE" > "$HOME/date"'
  git commit -q --amend -m "amended"
  assertEqual "@946684800 +0000" "$(cat "$tmpHome/date")"
  git commit -q --allow-empty -m "new"
  assertNotContains "$(cat "$tmpHome/date")" "946684800"
}

test_refused_commit_all_keeps_leftover_record() {
  seedRepo
  makeLeftoverRecord
  git rm -q --cached normal.md
  scratch new.md "content"
  git add _scratch/new.md
  git commit -q -a -m "should be refused" >/dev/null 2>&1
  assertFailure "$?"
  assertContains "$(cat .git/scratch-dir-staged)" "_scratch/left.md"
}

# --- files that come from the other side ---

# main and other both change seed.txt, and other also adds a file under _scratch/.
makeDivergedBranches() {
  seedRepo
  git switch -q -c other
  scratch incoming.md "from other"
  echo "other" > seed.txt
  git add _scratch seed.txt
  commitOld -m "other"
  git switch -q main
  echo "main" > seed.txt
  git add seed.txt
  commitOld -m "main"
}

resolveConflict() {
  echo "resolved" > seed.txt
  git add seed.txt
}

assertIncomingCommitted() {
  assertSuccess "$1"
  assertContains "$(committedFiles)" "_scratch/incoming.md"
  assertEqual "" "$(git status --porcelain)"
  assertNoLeftovers
}

test_merge_keeps_incoming_scratch_files() {
  makeDivergedBranches
  hook install >/dev/null
  git merge -q other >/dev/null 2>&1
  resolveConflict
  GIT_EDITOR=true git merge --continue >/dev/null 2>&1
  assertIncomingCommitted "$?"
}

test_merge_keeps_incoming_scratch_file_edited_during_resolution() {
  makeDivergedBranches
  hook install >/dev/null
  git merge -q other >/dev/null 2>&1
  resolveConflict
  scratch incoming.md "edited while resolving"
  git add _scratch
  git commit -q -m "merge" >/dev/null 2>&1
  assertIncomingCommitted "$?"
  assertEqual "edited while resolving" "$(git show HEAD:_scratch/incoming.md)"
}

test_merge_still_leaves_out_other_new_scratch_files() {
  makeDivergedBranches
  hook install >/dev/null
  git merge -q other >/dev/null 2>&1
  resolveConflict
  scratch mine.md "mine"
  git add _scratch/mine.md
  git commit -q -m "merge" >/dev/null 2>&1
  assertSuccess "$?"
  assertContains "$(committedFiles)" "_scratch/incoming.md"
  assertNotContains "$(committedFiles)" "_scratch/mine.md"
  assertEqual "A  _scratch/mine.md" "$(git status --porcelain)"
}

test_merge_not_blocked_by_later_step_that_stages_everything() {
  makeDivergedBranches
  writeHook '#!/bin/sh' 'git add .'
  hook install >/dev/null
  git merge -q other >/dev/null 2>&1
  resolveConflict
  git commit -q -m "merge" >/dev/null 2>&1
  assertIncomingCommitted "$?"
}

test_merge_allows_incoming_move_into_scratch() {
  seq 50 > moving.md
  git add moving.md
  commitOld -m "moving"
  seedRepo
  git switch -q -c other
  mkdir _scratch
  git mv moving.md _scratch/incoming.md
  echo "other" > seed.txt
  git add seed.txt
  commitOld -m "other"
  git switch -q main
  echo "main" > seed.txt
  git add seed.txt
  commitOld -m "main"
  hook install >/dev/null
  git merge -q other >/dev/null 2>&1
  resolveConflict
  git commit -q -m "merge" >/dev/null 2>&1
  assertIncomingCommitted "$?"
}

test_broken_install_does_not_block_merge_with_incoming_scratch_files() {
  makeDivergedBranches
  hook install >/dev/null
  rm .git/hooks/prepare-commit-msg
  git merge -q other >/dev/null 2>&1
  resolveConflict
  git commit -q -m "merge" >/dev/null 2>&1
  assertIncomingCommitted "$?"
}

# A pre-merge-commit hook that runs pre-commit (as git's sample does) does so during a
# clean merge, before MERGE_HEAD exists.
# Usage: assertCleanMergeUnaffected [normal-file-added-by-other]
assertCleanMergeUnaffected() {
  seedRepo
  git switch -q -c other
  scratch incoming.md "from other"
  git add _scratch
  if [ -n "${1:-}" ]; then stageNormalFile "$1"; fi
  commitOld -m "other"
  git switch -q main
  stageNormalFile main.md
  commitOld -m "main"
  hook install >/dev/null
  writeNamedHook pre-merge-commit '#!/bin/sh' 'exec "$(git rev-parse --git-path hooks)/pre-commit"'
  local output
  output="$(git merge --no-edit other 2>&1)"
  assertIncomingCommitted "$?"
  assertNotContains "$output" "Left out of this commit"
}

test_clean_merge_running_pre_commit_with_only_scratch_incoming() {
  assertCleanMergeUnaffected
}

test_clean_merge_running_pre_commit_with_other_files_incoming() {
  assertCleanMergeUnaffected other.md
}

test_cherry_pick_keeps_incoming_scratch_files() {
  makeDivergedBranches
  hook install >/dev/null
  git cherry-pick other >/dev/null 2>&1
  resolveConflict
  GIT_EDITOR=true git cherry-pick --continue >/dev/null 2>&1
  assertIncomingCommitted "$?"
}

test_rebase_conflict_keeps_incoming_scratch_files() {
  makeDivergedBranches
  hook install >/dev/null
  git switch -q other
  git rebase -q main >/dev/null 2>&1
  resolveConflict
  git commit -q -m "resolved" >/dev/null 2>&1
  assertIncomingCommitted "$?"
}

test_revert_keeps_restored_scratch_files() {
  seedRepo
  scratch incoming.md "content"
  git add _scratch
  commitOld -m "add"
  git rm -q _scratch/incoming.md
  echo "second" > seed.txt
  git add seed.txt
  commitOld -m "delete"
  echo "third" > seed.txt
  git add seed.txt
  commitOld -m "third"
  hook install >/dev/null
  git revert --no-edit HEAD~1 >/dev/null 2>&1
  resolveConflict
  git commit -q -m "reverted" >/dev/null 2>&1
  assertIncomingCommitted "$?"
}

runTests() {
  local testFns t
  testFns="$(declare -F | awk '{print $3}' | grep '^test_')"
  if [ -n "${1:-}" ]; then
    testFns="$(printf '%s\n' "$testFns" | grep -- "$1" || true)"
  fi
  for t in $testFns; do
    currentTest="$t"
    setUp
    "$t"
    tearDown
  done
}

runTests "${1:-}"

# Only as part of "run everything" (no name filter): it's a single all-or-nothing
# check, not a set of named test_ cases the filter above could meaningfully match.
if [ -z "${1:-}" ]; then
  echo ""
  echo "--- SKILL.md frontmatter (Agent Skills spec) ---"
  if ! sh "$scriptDir/tests/check-frontmatter.sh"; then
    failCount=$((failCount + 1))
  fi
fi

echo ""
echo "Passed: $passCount  Failed: $failCount"
[ "$failCount" -eq 0 ]
