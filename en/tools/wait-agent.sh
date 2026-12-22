#!/usr/bin/env bash
# Wait for the agent in a cmux surface or a Herdr Core terminal.
# Usage: bash tools/wait-agent.sh <surface:N | UUID | tN | name> [timeout in seconds]
# Prints the underlying event as JSON. Exit 124 on timeout, 75 on a Herdr message.
set -euo pipefail
[ $# -ge 1 ] || { sed -n '2,4p' "$0"; exit 1; }
cible=$1; delai=${2:-3600}
# A tN target belongs to Herdr even if the terminal has disappeared.
if [[ $cible =~ ^t[0-9]+$ ]] || { [[ $cible != surface:* ]] && command -v hc >/dev/null 2>&1 && timeout 3 hc get "$cible" --json >/dev/null 2>&1; }; then
  [ "$delai" -ne 0 ] || exit 124
  code=0
  res=$(timeout "$delai" hc wait "$cible" --json --timeout "$delai") || code=$?
  [ "$code" -ne 124 ] || exit 124
  case $res in
    *'"ended":true'*) printf '%s\n' "$res"; exit 0 ;;
    *'"reason":"timeout"'*) exit 124 ;;
    *'"reason":"message"'*) printf '%s\n' "$res"; exit 75 ;;
    *) echo "wait-agent : unexpected Herdr response for « $cible » : $res" >&2; exit 2 ;;
  esac
fi
CMUX=${CMUX_BIN:-cmux}
if [[ $cible == surface:* ]]; then
    uuid=$("$CMUX" list-surfaces --json --id-format both 2>/dev/null | python3 -c '
import json, sys
ref = sys.argv[1]
def walk(x):
    if isinstance(x, dict):
        if x.get("ref") == ref:
            print(x.get("id") or x.get("uuid") or ""); sys.exit(0)
        for v in x.values(): walk(v)
    elif isinstance(x, list):
        for v in x: walk(v)
walk(json.load(sys.stdin))' "$cible" || true)
    [ -n "$uuid" ] || { echo "wait-agent : unknown cmux surface: $cible" >&2; exit 2; }
else
    uuid=$cible
fi
timeout "$delai" "$CMUX" events --json --category agent --no-ack --no-heartbeat 2>/dev/null | python3 -u -c '
import json, sys
uuid = sys.argv[1]
for ligne in sys.stdin:
    try:
        e = json.loads(ligne)
    except Exception:
        continue
    sid = e.get("surface_id") or (e.get("payload") or {}).get("surface_id")
    if sid == uuid and e.get("name") in ("agent.hook.Stop", "agent.hook.Notification"):
        print(ligne.strip()); sys.exit(0)
sys.exit(124)' "$uuid"
