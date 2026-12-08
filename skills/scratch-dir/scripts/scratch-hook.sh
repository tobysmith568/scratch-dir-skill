#!/bin/sh
# Manages the pre-commit hook that blocks committing files under _scratch/.
# Usage: scratch-hook.sh {status|install|uninstall}
#
# status output (one line): not-a-repo | skip-global | skip-repo | installed |
#                            foreign-hook-present | not-installed
# install output (one line): not-a-repo | already-installed:<path> |
#                             blocked:framework-managed | installed:<path>
# uninstall output (one line): not-a-repo | not-installed | removed:<path>

set -eu

markerBegin='# >>> scratch-dir-skill >>>'
markerEnd='# <<< scratch-dir-skill <<<'

hookBlock() {
  printf '%s\n' "$markerBegin"
  cat <<'EOF'
offending=$(git -c core.quotePath=false diff --cached --name-only --no-renames --diff-filter=A -- _scratch/)
if [ -n "$offending" ]; then
  echo "Commit blocked: staged scratch file(s) under _scratch/ (never committed by convention):"
  printf '%s\n' "$offending" | sed 's/^/  /'
  echo "Unstage with: git restore --staged <file>"
  exit 1
fi
EOF
  printf '%s\n' "$markerEnd"
}

# Fails outside a work tree, including inside .git/ itself. Otherwise moves to the
# repo root, so framework config files are found wherever the script was run from.
enterRepoRoot() {
  [ "$(git rev-parse --is-inside-work-tree 2>/dev/null)" = "true" ] || return 1
  cd "$(git rev-parse --show-toplevel)"
}

# Respects core.hooksPath, so this resolves to .husky/ automatically once Husky has
# wired that up (during `husky`/`husky install`). Deliberately does not special-case
# a bare `.husky/` directory: on a repo where those files are checked in but
# `npm install` hasn't run yet, core.hooksPath isn't set, and writing into
# `.husky/pre-commit` in that state would produce a file git never actually executes.
hooksDir() {
  git rev-parse --git-path hooks
}

hasMarker() {
  [ -f "$1" ] && grep -qF "$markerBegin" "$1" 2>/dev/null
}

frameworkManaged() {
  [ -f .pre-commit-config.yaml ] || [ -f lefthook.yml ] || [ -f lefthook.yaml ]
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

  hookFile="$(hooksDir)/pre-commit"

  if hasMarker "$hookFile"; then
    echo "installed"
    return
  fi

  if [ -f "$hookFile" ]; then
    echo "foreign-hook-present"
    return
  fi

  if frameworkManaged; then
    echo "foreign-hook-present"
    return
  fi

  echo "not-installed"
}

cmdInstall() {
  if ! enterRepoRoot; then
    echo "not-a-repo"
    return
  fi

  hookFile="$(hooksDir)/pre-commit"

  if hasMarker "$hookFile"; then
    echo "already-installed:$hookFile"
    return
  fi

  if frameworkManaged; then
    echo "blocked:framework-managed"
    return
  fi

  mkdir -p "$(dirname "$hookFile")"

  if [ ! -f "$hookFile" ]; then
    printf '#!/bin/sh\n' > "$hookFile"
  fi

  # Goes at the top (below any shebang) so that an existing hook which exits early
  # can't skip it. Written back with cat to keep the file's mode and any symlink.
  tmp="$(mktemp)"
  firstLine="$(head -n 1 "$hookFile")"
  case "$firstLine" in
    '#!'*)
      {
        printf '%s\n' "$firstLine"
        hookBlock
        tail -n +2 "$hookFile"
      } > "$tmp"
      ;;
    *)
      {
        hookBlock
        cat "$hookFile"
      } > "$tmp"
      ;;
  esac
  cat "$tmp" > "$hookFile"
  rm -f "$tmp"
  chmod +x "$hookFile"
  echo "installed:$hookFile"
}

cmdUninstall() {
  if ! enterRepoRoot; then
    echo "not-a-repo"
    return
  fi

  hookFile="$(hooksDir)/pre-commit"

  if ! hasMarker "$hookFile"; then
    echo "not-installed"
    return
  fi

  tmp="$(mktemp)"
  awk -v b="$markerBegin" -v e="$markerEnd" '
    $0 == b { skip = 1; next }
    $0 == e { skip = 0; next }
    !skip { print }
  ' "$hookFile" > "$tmp"

  remainder="$(grep -v '^#!' "$tmp" | tr -d '[:space:]')"
  if [ -z "$remainder" ]; then
    rm -f "$hookFile"
  else
    # Not mv: the temp file's 0600 mode would stop git running the hook.
    cat "$tmp" > "$hookFile"
  fi
  rm -f "$tmp"
  echo "removed:$hookFile"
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
