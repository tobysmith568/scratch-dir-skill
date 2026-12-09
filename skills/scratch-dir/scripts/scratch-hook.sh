#!/bin/sh
# Manages the git hooks that keep new files under _scratch/ out of commits.
# Usage: scratch-hook.sh {status|install|uninstall}
#
# status output (one line): not-a-repo | skip-global | skip-repo | installed |
#                            outdated | foreign-hook-present | not-installed
# install output (one line): not-a-repo | already-installed:<path> | upgraded:<path> |
#                             installed:<path> | blocked:framework-managed |
#                             blocked:damaged-block | blocked:non-shell-hook |
#                             blocked:shared-hook-file | blocked:disabled-hook
# uninstall output (one line): not-a-repo | not-installed | blocked:damaged-block |
#                              removed:<path>

set -eu

markerBegin='# >>> scratch-dir-skill >>>'
markerEnd='# <<< scratch-dir-skill <<<'

# Shell functions used by both hooks (and by uninstall). Everything a hook defines is
# prefixed "scratchDir", so it can't collide with the rest of an existing hook.
sharedBlock() {
  cat <<'EOF'
scratchDirTab=$(printf '\t')

# New files under _scratch/ in the index file $1, as git's raw diff lines.
scratchDirAdded() {
  GIT_INDEX_FILE=$1 git -c core.quotePath=false diff --cached --raw --no-renames --no-abbrev --diff-filter=A -- _scratch/
}

# Turns raw diff lines on stdin into input for "update-index --index-info", which stages
# each file when $1 is "new" and unstages it when $1 is "old".
scratchDirIndexInfo() {
  LC_ALL=C awk -F'\t' -v side="$1" 'NF == 2 {
    split($1, field, " ")
    if (side == "old") print substr(field[1], 2) " " field[3] "\t" $2
    else print field[2] " " field[4] "\t" $2
  }'
}

# Unstages the files in the raw diff lines given.
scratchDirUnstage() {
  [ -n "$1" ] || return 0
  printf '%s\n' "$1" | scratchDirIndexInfo old | git update-index --index-info
}

# Every path under _scratch/ in the index file $1.
scratchDirStaged() {
  GIT_INDEX_FILE=$1 git -c core.quotePath=false ls-files -- _scratch/
}

# The index file holding the user's real staging. For "commit -a" and "commit <path>",
# git points GIT_INDEX_FILE at a temporary index and holds the lock on the real one,
# which must only be read.
scratchDirUserIndex() {
  case "$GIT_INDEX_FILE" in
    *.lock) printf '%s/index\n' "$(git rev-parse --git-dir)" ;;
    *) printf '%s\n' "$GIT_INDEX_FILE" ;;
  esac
}

# Prints the lines of $2 whose path (their last tab-separated field) isn't a line of $1.
scratchDirWithout() {
  { printf '%s\n' "$1"; echo; printf '%s\n' "$2"; } | LC_ALL=C awk -F'\t' '
    !listing { if ($0 == "") listing = 1; else skip[$0] = 1; next }
    $0 != "" && !($NF in skip)
  '
}

# Tells one commit's hooks from another's: the git process running them, plus the author
# date for Git Bash, which reports that process as 1 every time.
scratchDirCommitId() {
  printf '%s %s' "$PPID" "${GIT_AUTHOR_DATE:-}"
}

# Paths under _scratch/ that a merge, cherry-pick, rebase or revert brings with it.
scratchDirOtherSide() {
  {
    scratchDirMergeHead=$(git rev-parse --git-path MERGE_HEAD)
    if [ -f "$scratchDirMergeHead" ]; then
      cat "$scratchDirMergeHead"
    fi
    git rev-parse -q --verify CHERRY_PICK_HEAD
    if [ -d "$(git rev-parse --git-path rebase-merge)" ] || [ -d "$(git rev-parse --git-path rebase-apply)" ]; then
      git rev-parse -q --verify REBASE_HEAD
    fi
    # Reverting a deletion brings the file back.
    git rev-parse -q --verify 'REVERT_HEAD^'
    # During a clean merge there's no MERGE_HEAD yet, but "git merge" names the incoming
    # commits in the environment (seen if a pre-merge-commit hook runs this one).
    env | sed -n 's/^GITHEAD_\([0-9a-f]*\)=.*/\1/p'
  } | while read -r scratchDirRev; do
    git -c core.quotePath=false ls-tree -r --name-only "$scratchDirRev" -- _scratch/
  done
}

# The new files under _scratch/ that don't belong in this commit, as raw diff lines.
scratchDirLeavable() {
  scratchDirNew=$(scratchDirAdded "$GIT_INDEX_FILE") || return 1
  [ -n "$scratchDirNew" ] || return 0
  scratchDirWithout "$(scratchDirOtherSide)" "$scratchDirNew"
}

# Stages everything in the record again without overwriting anything, then keeps only the
# entries the user's index still lacks, for a later commit to restore.
scratchDirRestore() {
  [ -f "$scratchDirRecord" ] || return 0
  scratchDirHeader=$(sed -n 1p "$scratchDirRecord")
  scratchDirEntries=$(sed 1d "$scratchDirRecord")
  # If a temporary index has gone, git has already given up on the commit. Writing to
  # it would leave a lock file behind.
  if [ -f "$GIT_INDEX_FILE" ] || [ "${GIT_INDEX_FILE%.lock}" = "$GIT_INDEX_FILE" ]; then
    scratchDirMissing=$(scratchDirWithout "$(scratchDirStaged "$GIT_INDEX_FILE")" "$scratchDirEntries")
    printf '%s\n' "$scratchDirMissing" | LC_ALL=C awk -F'\t' 'NF == 2 && $1 != "N"' |
      git update-index --index-info
    printf '%s\n' "$scratchDirMissing" |
      while IFS="$scratchDirTab" read -r scratchDirKind scratchDirFile; do
        if [ "$scratchDirKind" = N ]; then
          git --literal-pathspecs add -N -f -- "$scratchDirFile" 2>/dev/null
        fi
      done
  fi
  scratchDirLeft=$(scratchDirWithout "$(scratchDirStaged "$(scratchDirUserIndex)")" "$scratchDirEntries")
  if [ -z "$scratchDirLeft" ]; then
    rm -f "$scratchDirRecord"
  else
    printf '%s\n' "$scratchDirHeader" "$scratchDirLeft" > "$scratchDirRecord"
  fi
}
EOF
}

preCommitBlock() {
  cat <<'EOF'

# Leaves new files under _scratch/ out of the commit. They're unstaged here, and the
# prepare-commit-msg hook stages them again once git has read what it will commit.

# Hooks start at the worktree root, and the paths git gives them can be relative to it.
scratchDirRoot=$(pwd)
scratchDirArmed=

scratchDirPreCommit() {
  # Git always sets this for a commit. Without it nothing would stage the files again.
  [ -n "${GIT_INDEX_FILE:-}" ] || return 0

  scratchDirLeaving=$(scratchDirLeavable) || return 1

  scratchDirPartner="$(git rev-parse --git-path hooks)/prepare-commit-msg"
  if ! grep -q '^# >>> scratch-dir' "$scratchDirPartner" 2>/dev/null || [ ! -x "$scratchDirPartner" ]; then
    [ -n "$scratchDirLeaving" ] || return 0
    echo "Commit blocked: the prepare-commit-msg hook that stages _scratch/ files again is missing or disabled."
    echo "Reinstall the scratch-dir hooks, or unstage the files under _scratch/."
    return 1
  fi

  # Leaving the new path of a move out would commit only the deletion of the old one.
  # No pathspec here: with one, a move from outside _scratch/ looks like an addition.
  scratchDirRenames=$(git -c core.quotePath=false diff --cached --name-status -M --diff-filter=R) || return 1
  scratchDirMoves=$(printf '%s\n' "$scratchDirRenames" | LC_ALL=C awk -F'\t' '$3 ~ /^"?_scratch\//')
  if [ -n "$scratchDirMoves" ]; then
    scratchDirMoves=$(scratchDirWithout "$(scratchDirOtherSide)" "$scratchDirMoves")
  fi
  if [ -n "$scratchDirMoves" ]; then
    echo "Commit blocked: leaving a moved file out would commit only the deletion of its old path."
    printf '%s\n' "$scratchDirMoves" | LC_ALL=C awk -F'\t' '{ print "  " $2 " -> " $3 }'
    echo "If you meant to commit the deletion alone, unstage the new path: git restore --staged <new>"
    return 1
  fi

  # Record what to stage again: the new files, the intent-to-add files (which "commit -a"
  # gives content to), and anything an earlier commit never got to restore.
  scratchDirRecord=$(git rev-parse --git-path scratch-dir-staged)
  scratchDirHead=$(git rev-parse -q --verify HEAD || echo none)
  scratchDirUser=$(scratchDirUserIndex)
  scratchDirUserAdded=$(scratchDirAdded "$scratchDirUser") || return 1
  scratchDirIntent=$(GIT_INDEX_FILE=$scratchDirUser git -c core.quotePath=false diff --name-only --no-renames --diff-filter=A -- _scratch/) || return 1
  scratchDirLeftover=
  if [ -f "$scratchDirRecord" ]; then
    scratchDirLeftover=$(scratchDirWithout "$(scratchDirStaged "$scratchDirUser")" "$(sed 1d "$scratchDirRecord")")
  fi
  {
    printf '%s %s\n' "$scratchDirHead" "$(scratchDirCommitId)"
    printf '%s\n' "$scratchDirUserAdded" | scratchDirIndexInfo new
    printf '%s\n' "$scratchDirIntent" | LC_ALL=C awk '$0 != "" { print "N\t" $0 }'
    printf '%s\n' "$scratchDirLeftover" | LC_ALL=C awk '$0 != ""'
  } > "$scratchDirRecord.new" || return 1
  mv -f "$scratchDirRecord.new" "$scratchDirRecord" || return 1

  scratchDirIndexFile=$GIT_INDEX_FILE
  scratchDirArmed=true
  [ -n "$scratchDirLeaving" ] || return 0
  scratchDirUnstage "$scratchDirLeaving" || return 1

  # Git has already decided there is something to commit, so would make an empty one.
  # An amend is let through for rewording: git gives it the author date HEAD has.
  if git diff --cached --quiet --ignore-submodules=none &&
    [ ! -f "$(git rev-parse --git-path MERGE_HEAD)" ] &&
    [ "${GIT_AUTHOR_DATE:-}" != "@$(git log -1 --no-show-signature --date=raw --format=%ad 2>/dev/null)" ]; then
    echo "Only new _scratch/ files are staged. Did you forget git add? To reword or make an empty commit, add --only."
    return 1
  fi

  echo "Left out of this commit (still staged):"
  printf '%s\n' "$scratchDirLeaving" | LC_ALL=C awk -F'\t' '{ print "  " $NF }'
}

# If the commit fails here or later in this hook, git won't run prepare-commit-msg.
scratchDirOnExit() {
  if [ "$1" -eq 0 ] || [ -z "$scratchDirArmed" ]; then
    return 0
  fi
  set +eu
  cd "$scratchDirRoot" || return 0
  GIT_INDEX_FILE=$scratchDirIndexFile
  export GIT_INDEX_FILE
  scratchDirRestore
}

trap 'scratchDirOnExit "$?"' EXIT
trap 'exit 130' INT TERM
scratchDirPreCommit || exit 1
EOF
}

prepareCommitMsgBlock() {
  cat <<'EOF'

# Stages the files that the pre-commit hook left out of this commit.
scratchDirPrepareCommitMsg() {
  [ -n "${GIT_INDEX_FILE:-}" ] || return 0
  scratchDirRecord=$(git rev-parse --git-path scratch-dir-staged)
  [ -f "$scratchDirRecord" ] || return 0

  # This hook also runs during rebases and merges. A record made for another commit is
  # left for the next pre-commit to deal with.
  scratchDirHeader=$(sed -n 1p "$scratchDirRecord")
  [ "${scratchDirHeader%% *}" = "$(git rev-parse -q --verify HEAD || echo none)" ] || return 0

  # If the record is this commit's own, pre-commit ran for it and left nothing new under
  # _scratch/ staged, so a later step of that hook staged anything there now.
  scratchDirStray=
  if [ "${scratchDirHeader#* }" = "$(scratchDirCommitId)" ]; then
    scratchDirStray=$(scratchDirLeavable) || return 1
  fi
  scratchDirUnstage "$scratchDirStray" || return 1
  scratchDirRestore
  [ -n "$scratchDirStray" ] || return 0

  echo "Commit blocked: a later pre-commit step staged new files under _scratch/. Staging has been put back."
  printf '%s\n' "$scratchDirStray" | LC_ALL=C awk -F'\t' '{ print "  " $NF }'
  return 1
}

scratchDirPrepareCommitMsg || exit 1
EOF
}

# Usage: hookBlock <hook name>
hookBlock() {
  printf '%s\n' "$markerBegin"
  sharedBlock
  case "$1" in
    pre-commit) preCommitBlock ;;
    prepare-commit-msg) prepareCommitMsgBlock ;;
  esac
  printf '%s\n' "$markerEnd"
}

# Fails outside a work tree, including inside .git/ itself. Otherwise moves to the
# repo root, so framework config files are found wherever the script was run from.
enterRepoRoot() {
  [ "$(git rev-parse --is-inside-work-tree 2>/dev/null)" = "true" ] || return 1
  cd "$(git rev-parse --show-toplevel)"
}

# Respects core.hooksPath. Husky 9 points that at .husky/_, whose files it generates
# and gitignores, so install refuses it (older Husky used .husky/ itself, which is fine).
# Deliberately does not special-case a bare `.husky/` directory: on a repo where those
# files are checked in but `npm install` hasn't run yet, core.hooksPath isn't set, and
# writing into `.husky/pre-commit` in that state would produce a file git never executes.
hooksDir() {
  git rev-parse --git-path hooks
}

hasMarker() {
  [ -f "$1" ] && grep -qF "$markerBegin" "$1" 2>/dev/null
}

# The managed block as it appears in the hook file, with any CRLF endings removed.
installedBlock() {
  tr -d '\r' < "$1" | awk -v b="$markerBegin" -v e="$markerEnd" '
    $0 == b { inside = 1 }
    inside { print }
    $0 == e { inside = 0 }
  '
}

# False if the end marker has been lost. Removing such a block would take the rest
# of the file with it, so callers must leave the file alone.
hasCompleteBlock() {
  [ "$(installedBlock "$1" | tail -n 1)" = "$markerEnd" ]
}

# Usage: hasCurrentBlock <file> <hook name>
hasCurrentBlock() {
  hasMarker "$1" && [ "$(installedBlock "$1")" = "$(hookBlock "$2")" ]
}

# Usage: isInstalled <file> <hook name>
isInstalled() {
  hasCurrentBlock "$1" "$2" && [ -x "$1" ]
}

# True unless the file's shebang names something other than a POSIX-style shell.
isShellHook() {
  awk '
    NR == 1 {
      sub(/\r$/, "")
      if (substr($0, 1, 2) != "#!") exit
      $0 = substr($0, 3)
      i = 1
      n = split($i, part, "/")
      if (part[n] == "env" || part[n] == "env.exe") {
        for (i = 2; i <= NF && ($i ~ /^-/ || $i ~ /=/); i++) {}
        n = split($i, part, "/")
      }
      if (part[n] !~ /^(sh|bash|dash|ash|ksh|zsh)(\.exe)?$/) other = 1
      exit
    }
    END { exit other }
  ' "$1"
}

# Writes back with cat, not mv, to keep the file's mode and any symlink: the temp
# file's 0600 mode would stop git running the hook.
removeBlock() {
  tmp="$(mktemp)"
  awk -v b="$markerBegin" -v e="$markerEnd" '
    { line = $0; sub(/\r$/, "", line) }
    line == b { skip = 1; next }
    line == e { skip = 0; next }
    !skip { print }
  ' "$1" > "$tmp"
  cat "$tmp" > "$1"
  rm -f "$tmp"
}

# Goes at the top (below any shebang) so that an existing hook which exits early
# can't skip it.
# Usage: insertBlock <file> <hook name>
insertBlock() {
  tmp="$(mktemp)"
  firstLine="$(head -n 1 "$1")"
  case "$firstLine" in
    '#!'*)
      {
        printf '%s\n' "$firstLine"
        hookBlock "$2"
        tail -n +2 "$1"
      } > "$tmp"
      ;;
    *)
      {
        hookBlock "$2"
        cat "$1"
      } > "$tmp"
      ;;
  esac
  cat "$tmp" > "$1"
  rm -f "$tmp"
  chmod +x "$1"
}

# Creates or updates one hook file so it holds the current block and is executable.
# Usage: writeBlock <file> <hook name>
writeBlock() {
  if hasCurrentBlock "$1" "$2"; then
    chmod +x "$1"
    return
  fi
  if hasMarker "$1"; then
    removeBlock "$1"
  elif [ ! -f "$1" ]; then
    printf '#!/bin/sh\n' > "$1"
  fi
  insertBlock "$1" "$2"
}

frameworkManaged() {
  [ -f .pre-commit-config.yaml ] || [ -f lefthook.yml ] || [ -f lefthook.yaml ]
}

# Sets preCommit and prepareCommitMsg to the paths of the two hook files.
findHooks() {
  preCommit="$(hooksDir)/pre-commit"
  prepareCommitMsg="$(hooksDir)/prepare-commit-msg"
}

# Prints why install would refuse, or nothing if it wouldn't. Shared with status, so
# the user is never offered an install or update that is bound to be refused.
refusalReason() {
  dir="$(hooksDir)"
  case "${dir%/}" in
    .husky/_ | */.husky/_)
      echo "framework-managed"
      return
      ;;
  esac

  for file in "$preCommit" "$prepareCommitMsg"; do
    if hasMarker "$file" && ! hasCompleteBlock "$file"; then
      echo "damaged-block"
      return
    fi
  done

  for file in "$preCommit" "$prepareCommitMsg"; do
    if [ -f "$file" ] && ! isShellHook "$file"; then
      echo "non-shell-hook"
      return
    fi
  done

  # Each hook needs its own block, so one file can't serve as both.
  # shellcheck disable=SC3013 # -ef is supported by every shell this runs under
  if [ -f "$preCommit" ] && [ "$preCommit" -ef "$prepareCommitMsg" ]; then
    echo "shared-hook-file"
    return
  fi

  # Installing makes the file executable, which would switch on a disabled hook.
  if [ -f "$prepareCommitMsg" ] && ! hasMarker "$prepareCommitMsg" && [ ! -x "$prepareCommitMsg" ]; then
    echo "disabled-hook"
    return
  fi

  if ! hasMarker "$preCommit" && ! hasMarker "$prepareCommitMsg" && frameworkManaged; then
    echo "framework-managed"
  fi
}

cmdStatus() {
  if ! enterRepoRoot; then
    echo "not-a-repo"
    return
  fi

  if [ "$(git config --global --get scratchSkill.skipHookPrompt 2>/dev/null || echo false)" = "true" ]; then
    echo "skip-global"
    return
  fi
  if [ "$(git config --local --get scratchSkill.skipHookPrompt 2>/dev/null || echo false)" = "true" ]; then
    echo "skip-repo"
    return
  fi

  findHooks

  if [ -n "$(refusalReason)" ]; then
    echo "foreign-hook-present"
  elif isInstalled "$preCommit" pre-commit && isInstalled "$prepareCommitMsg" prepare-commit-msg; then
    echo "installed"
  elif hasMarker "$preCommit" || hasMarker "$prepareCommitMsg"; then
    echo "outdated"
  elif [ -f "$preCommit" ] || [ -f "$prepareCommitMsg" ] || frameworkManaged; then
    echo "foreign-hook-present"
  else
    echo "not-installed"
  fi
}

cmdInstall() {
  if ! enterRepoRoot; then
    echo "not-a-repo"
    return
  fi

  findHooks

  reason="$(refusalReason)"
  if [ -n "$reason" ]; then
    echo "blocked:$reason"
    return
  fi

  if isInstalled "$preCommit" pre-commit && isInstalled "$prepareCommitMsg" prepare-commit-msg; then
    echo "already-installed:$preCommit"
    return
  fi

  result="installed"
  if hasMarker "$preCommit" || hasMarker "$prepareCommitMsg"; then
    result="upgraded"
  fi

  mkdir -p "$(hooksDir)"
  # In this order, so that a half-finished install does nothing harmful.
  writeBlock "$prepareCommitMsg" prepare-commit-msg
  writeBlock "$preCommit" pre-commit
  echo "$result:$preCommit"
}

# Removes our block from a hook file, and the file too if nothing else is left in it.
removeFromHook() {
  removeBlock "$1"
  remainder="$(grep -v '^#!' "$1" | tr -d '[:space:]')"
  if [ -z "$remainder" ]; then
    rm -f "$1"
  fi
}

# Stages anything an interrupted commit left unstaged, since no hook will do it now.
restoreLeftover() {
  record="$(git rev-parse --git-path scratch-dir-staged)"
  [ -f "$record" ] || return 0
  (
    set +eu
    eval "$(sharedBlock)"
    # shellcheck disable=SC2034 # read by the functions just evaluated
    scratchDirRecord="$record"
    GIT_INDEX_FILE="$(git rev-parse --git-path index)"
    export GIT_INDEX_FILE
    scratchDirRestore
  )
  rm -f "$record"
}

cmdUninstall() {
  if ! enterRepoRoot; then
    echo "not-a-repo"
    return
  fi

  findHooks

  if ! hasMarker "$preCommit" && ! hasMarker "$prepareCommitMsg"; then
    echo "not-installed"
    return
  fi

  for file in "$preCommit" "$prepareCommitMsg"; do
    if hasMarker "$file" && ! hasCompleteBlock "$file"; then
      echo "blocked:damaged-block"
      return
    fi
  done

  removed=""
  # pre-commit first, so nothing is unstaged once there's no hook to stage it again.
  for file in "$preCommit" "$prepareCommitMsg"; do
    if hasMarker "$file"; then
      removeFromHook "$file"
      removed="${removed:-$file}"
    fi
  done
  restoreLeftover
  echo "removed:$removed"
}

case "${1:-}" in
  status) cmdStatus ;;
  install) cmdInstall ;;
  uninstall) cmdUninstall ;;
  *)
    echo "usage: scratch-hook.sh {status|install|uninstall}" >&2
    exit 2
    ;;
esac
