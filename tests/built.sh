#!/usr/bin/env bash

if [ -n "${REPOSITORY_LEAKS_BUILT-}" ] && [ -d "$REPOSITORY_LEAKS_BUILT/claude/hooks" ]; then
  BUILT_HOOKS="$REPOSITORY_LEAKS_BUILT/claude/hooks"
else
  BUILT_ROOT="$(mktemp -d)"
  trap 'rm -rf "$BUILT_ROOT"' EXIT
  "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/build" \
    "$BUILT_ROOT/distributions" "$BUILT_ROOT/INSTALL.md" >/dev/null
  BUILT_HOOKS="$BUILT_ROOT/distributions/claude/hooks"
fi
