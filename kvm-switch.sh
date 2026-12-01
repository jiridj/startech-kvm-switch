#!/usr/bin/env bash
# Stream Deck-safe wrapper for kvm-switch.
# Resolves paths relative to this script so a sparse $PATH does not matter.
# With no arguments (typical Stream Deck Open action), defaults to --wait.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BINARY="${SCRIPT_DIR}/bin/kvm-switch"

if [[ ! -x "${BINARY}" ]]; then
  echo "kvm-switch binary not found at ${BINARY}" >&2
  echo "Build it with: make -C ${SCRIPT_DIR}" >&2
  exit 4
fi

if [[ $# -eq 0 ]]; then
  set -- --wait
fi

exec "${BINARY}" "$@"
