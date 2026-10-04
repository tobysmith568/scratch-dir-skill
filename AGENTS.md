# Working in this repo

## Agents

The skills in this repo target any agent that supports skills. Don't rely on features specific to one vendor or product (Anthropic, Claude, GitHub Copilot, etc.), such as their directory layouts, path variables, or tool names.

## Operating systems

The skills in this repo target Linux, macOS, and Windows.

- Use forward slashes in all file paths.
- Write shipped scripts as `.sh` files that run under both bash on POSIX systems and git-bash on Windows, so stick to syntax and tools available in both. Every consumer is assumed to have git installed, and git-bash comes with it.
- Test scripts and other dev-only scripts don't ship, so they may use bash features that git-bash lacks.
