#!/usr/bin/env bash
# One local macOS Cyberware anchor entry. Docker is optional for workloads;
# this role uses the existing launchd govd owner setup, never a Linux exod VM.
# Usage: bash deploy/install-mac-anchor.sh check|install|status
set -euo pipefail
umask 077
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO="$(cd "$HERE/.." && pwd -P)"
MODE="${1:-}"
PORT="${GOVD_PORT:-5773}"
VENV="${CYBERWARE_MAC_VENV:-$HOME/.cyberware/mac-anchor/venv}"
LABEL="com.cyberware.govd"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

die() { printf 'mac-anchor: %s\n' "$*" >&2; exit 1; }
usage() { printf 'usage: bash deploy/install-mac-anchor.sh check|install|status\n' >&2; exit 2; }
[ "$MODE" = check ] || [ "$MODE" = install ] || [ "$MODE" = status ] || usage
[ "$(uname -s)" = Darwin ] || die 'run this on the MacBook, not inside a Linux container'
[[ "$PORT" =~ ^[0-9]+$ ]] && [ "$PORT" -ge 1 ] && [ "$PORT" -le 65535 ] || die 'GOVD_PORT must be a valid TCP port'
[ -f "$REPO/requirements.txt" ] && [ -f "$REPO/skillChip/index.json" ] || die 'complete Cyberware checkout with skillChip required'

# Do not use /usr/bin/python3: on a fresh Mac that can be an Xcode/CLT stub.
BASE_PY="${PY:-$(command -v python3 || true)}"
[ -n "$BASE_PY" ] && [ -x "$BASE_PY" ] || die 'install a standalone Python 3.9+ (or set PY=/absolute/path/to/python3)'
PY_REAL="$(/bin/realpath "$BASE_PY" 2>/dev/null || true)"
[ -n "$PY_REAL" ] && [ "$PY_REAL" != /usr/bin/python3 ] \
  || die 'use a standalone Python, not the /usr/bin/python3 Xcode/CLT stub'
"$BASE_PY" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)' \
  || die 'Python 3.9+ required'

TS="$(command -v tailscale || true)"
[ -n "$TS" ] || TS=/Applications/Tailscale.app/Contents/MacOS/Tailscale
[ -x "$TS" ] || die 'Tailscale CLI not available on this Mac'
TS_IP="$("$TS" ip -4 2>/dev/null | /usr/bin/head -1 || true)"
[ -n "$TS_IP" ] || die 'Tailscale is not connected; refusing loopback fallback for a fleet anchor'
"$BASE_PY" -c 'import ipaddress,sys; assert ipaddress.ip_address(sys.argv[1]) in ipaddress.ip_network("100.64.0.0/10")' "$TS_IP" \
  || die 'Tailscale IPv4 address invalid'
SELF_DNS="$("$TS" status --json | "$BASE_PY" -c 'import json,sys; print(json.load(sys.stdin)["Self"].get("DNSName", "").split(".")[0])')" \
  || die 'cannot resolve this Mac DNS name from Tailscale'
[[ "$SELF_DNS" =~ ^[a-z0-9-]+$ ]] || die 'Tailscale machine name must be a stable DNS label'
# A client installation requires an operator-selected node identity obtained
# from the mothership's peer inventory, never inferred from this host alone.
if [ "$MODE" = install ]; then
  [[ "${CYBERWARE_EXPECTED_NODE:-}" =~ ^[a-z0-9-]+$ ]] \
    || die 'set CYBERWARE_EXPECTED_NODE to the MacBook Tailscale DNS label'
  [ "$SELF_DNS" = "$CYBERWARE_EXPECTED_NODE" ] \
    || die 'this host does not match the selected MacBook node; no installation performed'
fi
# The mothership already owns a multi-node roster. Never deploy a second
# mac-anchor onto it while onboarding a client Mac.
if [ -f "$HOME/.cyberware/fleet.json" ] && "$BASE_PY" - "$HOME/.cyberware/fleet.json" <<'PY'
import json, sys
try:
    nodes = json.load(open(sys.argv[1])).get("nodes", [])
    sys.exit(0 if len(nodes) > 1 else 1)
except (OSError, ValueError, TypeError):
    sys.exit(0)  # a corrupt fleet file also refuses takeover
PY
then
  die 'this host already owns the fleet roster; refusing client-Mac installation here'
fi
URL="http://$TS_IP:$PORT"

# Check the actual node process, not merely an open port. Never print a token
# or the private address. /health and /catalog are the owner read-only routes.
health() {
  /usr/bin/curl -fsS --max-time 5 "$URL/health" 2>/dev/null | "$BASE_PY" -c '
import json,sys
try:
    h=json.load(sys.stdin)
    ok=(h.get("service")=="cyberware-govd" and h.get("status")=="ok"
        and h.get("mode")=="remote" and h.get("exec_mode")=="cooperative"
        and h.get("host")==sys.argv[1] and h.get("port")==int(sys.argv[2]))
    sys.exit(0 if ok else 1)
except (ValueError,TypeError):
    sys.exit(1)
' "$TS_IP" "$PORT"
}
catalog() {
  /usr/bin/curl -fsS --max-time 5 "$URL/catalog" 2>/dev/null | "$BASE_PY" -c '
import json,sys
try:
    s=json.load(sys.stdin).get("skills", [])
    sys.exit(0 if s and all(x.get("verified") is True and not x.get("drift") for x in s) else 1)
except (ValueError,TypeError):
    sys.exit(1)
'
}
agent_loaded() { /bin/launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; }

if [ "$MODE" = check ]; then
  printf 'mac-anchor: host=macOS python=ready tailscale=ready checkout=ready\n'
  if health && catalog && agent_loaded; then
    printf 'mac-anchor: already active (cooperative govd + verified catalog)\n'
  elif [ -e "$PLIST" ] || [ -L "$PLIST" ] || agent_loaded; then
    die 'existing LaunchAgent is not verified; refusing implicit replacement'
  elif /usr/sbin/lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
    die 'port occupied but not a verified existing mac-anchor; no takeover'
  else
    printf 'mac-anchor: not installed or not active; install is eligible\n'
  fi
  exit 0
fi
if [ "$MODE" = status ]; then
  health && catalog && agent_loaded || die 'not active: health/catalog/LaunchAgent check failed'
  printf 'mac-anchor: active, cooperative, verified catalog; mothership registration is a separate readback\n'
  exit 0
fi

if health && catalog && agent_loaded; then
  printf 'mac-anchor: reusing healthy existing launchd govd; no replacement\n'
  exit 0
fi
if [ -e "$PLIST" ] || [ -L "$PLIST" ]; then
  die 'existing LaunchAgent is not verified; refusing implicit replacement'
fi
if /usr/sbin/lsof -nP -iTCP:"$PORT" -sTCP:LISTEN >/dev/null 2>&1; then
  die 'port occupied by an unverified process; refusing to replace it'
fi
if agent_loaded; then
  die 'a LaunchAgent already exists but is unhealthy; refusing implicit restart'
fi
[ "$VENV" = "$HOME/.cyberware/mac-anchor/venv" ] || {
  [ "${VENV:0:1}" = / ] || die 'CYBERWARE_MAC_VENV must be absolute'
  [ ! -L "$VENV" ] || die 'venv symlink refused'
}
[ ! -e "$VENV" ] || [ -f "$VENV/pyvenv.cfg" ] || die 'existing venv path is not a Python environment'
[ -e "$VENV" ] || "$BASE_PY" -m venv "$VENV"
# Binary wheels only: never invoke Xcode or compile an unqualified dependency.
"$VENV/bin/python" -m pip install --disable-pip-version-check --only-binary=:all: -r "$REPO/requirements.txt" \
  || die 'Python dependency wheel unavailable; no service was started'
"$VENV/bin/python" -c 'import cryptography' || die 'cryptography import failed'
LOG="$HOME/.cyberware/mac-anchor/log/install.log"
/bin/mkdir -p "$(dirname "$LOG")"
/bin/chmod 700 "$(dirname "$LOG")"
# The established Cyberware setup alone owns keys, configuration and launchd.
if ! (cd "$REPO" && PATH="$VENV/bin:$PATH" PY="$VENV/bin/python" REPO="$REPO" NODE_NAME="$SELF_DNS" GOVD_PORT="$PORT" \
        /bin/bash "$HERE/fleet-setup.sh" mac-anchor) >"$LOG" 2>&1; then
  die "owner setup failed; inspect the private log at $LOG"
fi
/bin/chmod 600 "$LOG"
health && catalog && agent_loaded || die "owner setup returned, but govd is not verified; inspect $LOG"
printf 'mac-anchor: installed and verified locally (cooperative govd, verified catalog)\n'
printf 'mac-anchor: monitor token stays in ~/.cyberware/mac-anchor/etc/monitor.token\n'
printf 'mac-anchor: mothership roster update is PENDING until that file is securely transferred and the node is read back there\n'
