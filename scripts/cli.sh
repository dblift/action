#!/bin/bash
# Sourced by both CLI steps. Helpers, pipes and command substitutions must
# not inherit the caller's key. Only the installed CLI receives it.
export -n DBLIFT_LICENSE_KEY
if [[ -n "${DBLIFT_LICENSE_KEY:-}" && -n "${DBLIFT_BIN:-}" ]]; then
  echo "A custom DBLIFT_BIN cannot be used with a license key." >&2
  exit 2
fi

invoke_cli() {
  if [ -n "${DBLIFT_LICENSE_KEY:-}" ]; then
    DBLIFT_LICENSE_KEY="$DBLIFT_LICENSE_KEY" command "$@"
  else
    "$@"
  fi
}
