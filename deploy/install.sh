#!/usr/bin/env bash
# Install only Cyberware's Python runtime on macOS or Linux.
# Fleet role, service launch, tokens, roster, and enrollment are separate setup.
# Usage: bash deploy/install.sh check|install|status
set -euo pipefail
umask 077
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(cd "$HERE/.." && pwd -P)"
MODE="${1:-}"
RUNTIME_HOME="${CYBERWARE_RUNTIME_HOME:-$HOME/.cyberware/runtime}"
VENV="$RUNTIME_HOME/venv"
die() { printf 'cyberware-install: %s\n' "$*" >&2; exit 1; }
[ "$MODE" = check ] || [ "$MODE" = install ] || [ "$MODE" = status ] \
  || die 'usage: bash deploy/install.sh check|install|status'
OS="$(uname -s)"
[ "$OS" = Darwin ] || [ "$OS" = Linux ] || die 'supported hosts: macOS or Linux'
[ "$(id -u)" -ne 0 ] || die 'run as the owning user, not root'
[ -f "$REPO/requirements.txt" ] && [ -f "$REPO/skillChip/index.json" ] \
  || die 'complete trusted Cyberware checkout with skillChip required'
[[ "$RUNTIME_HOME" = /* ]] && [ "$RUNTIME_HOME" != / ] && [ ! -L "$RUNTIME_HOME" ] \
  || die 'CYBERWARE_RUNTIME_HOME must be an absolute non-symlink directory'
if [ -e "$RUNTIME_HOME" ]; then
  [ -d "$RUNTIME_HOME" ] || die 'runtime home is not a directory'
fi
[ ! -L "$VENV" ] || die 'venv symlink refused'
if [ -e "$VENV" ]; then
  [ -f "$VENV/pyvenv.cfg" ] \
    || die 'existing runtime venv is not an owned Python environment'
fi
BASE_PY="${PY:-$(command -v python3 || true)}"
[ -n "$BASE_PY" ] && [ -x "$BASE_PY" ] \
  || die 'Python 3.9+ is required; set PY=/absolute/path/to/python3'
if [ "$OS" = Darwin ]; then
  REAL_PY="$(/bin/realpath "$BASE_PY" 2>/dev/null || true)"
  [ -n "$REAL_PY" ] && [ "$REAL_PY" != /usr/bin/python3 ] \
    || die 'use standalone macOS Python, not the Xcode/CLT stub at /usr/bin/python3'
fi
"$BASE_PY" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)' \
  || die 'Python 3.9+ required'
check_imports() {
  (cd "$REPO" && "$VENV/bin/python" -c '
import cryptography
from infra.govern import govd
from infra.tool import skill_index
assert list(skill_index.all_skills()), "empty skillChip registry"
') >/dev/null 2>&1
}
case "$MODE" in
  check)
    printf 'cyberware-install: os=%s python=ready source=ready; no host changes\n' "$OS"
    ;;
  status)
    [ -x "$VENV/bin/python" ] && check_imports \
      || die 'runtime not installed/complete; this does not report fleet activation'
    printf 'cyberware-install: runtime=ready; fleet setup and service activation are separate\n'
    ;;
  install)
    if [ -x "$VENV/bin/python" ] && check_imports; then
      printf 'cyberware-install: reusing existing healthy runtime; no service or roster changed\n'
      exit 0
    fi
    /bin/mkdir -p "$RUNTIME_HOME"
    [ -e "$VENV" ] || "$BASE_PY" -m venv "$VENV" \
      || die 'Python venv creation failed; no service or fleet node was started'
    [ -x "$VENV/bin/python" ] || die 'venv incomplete: Python executable absent'
    # Use binary wheels only. Never invoke Xcode or a source build on the Mac.
    "$VENV/bin/python" -m pip install --disable-pip-version-check --only-binary=:all: \
      -r "$REPO/requirements.txt" \
      || die 'binary dependency install failed; no service or fleet node was started'
    check_imports || die 'runtime import/registry check failed; no service or fleet node was started'
    printf 'cyberware-install: runtime=ready; fleet setup and service activation are separate\n'
    ;;
esac
