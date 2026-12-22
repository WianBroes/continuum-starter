#!/usr/bin/env bash
# Launch a visible pane and check its screen in cmux or Herdr Core / Herdr App.
# Usage: bash tools/pane-launch.sh "<command>"
# PANE_LANCER_DELAI controls the startup delay (20 seconds by default).
# Output starts with the pane target. Exit 2 on launch or read failure, 3 on blocked input.
set -uo pipefail
[ $# -eq 1 ] || { sed -n '2,5p' "$0"; exit 1; }
ICI=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
BLOQUE='trust (this|the) folder|do you trust|Enter to confirm|Select a model|Enter select|Yes, proceed|Press Enter|\(y/n\)'
verifier_ecran() {
  local cible=$1 ecran
  shift
  if ! ecran=$("$@" 2>&1); then
    echo "pane-launch : cannot read $cible : $ecran" >&2
    exit 2
  fi
  ecran=$(printf '%s\n' "$ecran" | tail -12)
  printf '%s\n' "$ecran" | sed 's/^/  │ /'
  if grep -qiE "$BLOQUE" <<< "$ecran"; then
    echo "BLOCKED: $cible requires input. Check the pane and tell the user."
    exit 3
  fi
}
if [ -n "${CMUX_SURFACE_ID:-}" ] || { [ -z "${HC_TERMINAL_ID:-}" ] && command -v "${CMUX_BIN:-cmux}" >/dev/null 2>&1; }; then
  CMUX=${CMUX_BIN:-cmux}
  if ! sortie=$("$CMUX" new-split right --command "$1" 2>&1); then
    echo "pane-launch : cmux launch failed : $sortie" >&2; exit 2
  fi
  cible=$(grep -oE 'surface:[0-9]+' <<< "$sortie" | head -1)
  [ -n "$cible" ] || { echo "pane-launch : cmux surface missing : $sortie" >&2; exit 2; }
  lecture=("$CMUX" read-screen --surface "$cible")
elif [ -n "${HC_TERMINAL_ID:-}" ] && command -v hc >/dev/null 2>&1; then
  nom="pane-launch-$(date +%H%M%S)-$$"
  espace=$(timeout 3 hc get "$HC_TERMINAL_ID" --json 2>/dev/null |
    python3 -c "import sys,json; print(json.load(sys.stdin).get('labels',{}).get('herdr.space',''))" 2>/dev/null || true)
  if [ -z "$espace" ] && command -v herdr-app >/dev/null 2>&1; then
    # An app terminal can appear in the layout without the Core label.
    espace=$(timeout 3 herdr-app ls 2>/dev/null | python3 -c '
import json, sys
terminal = sys.argv[1]
espaces = json.load(sys.stdin)["spaces"]
for espace in espaces:
    if not espace.get("machine") and any(
        pane.get("terminal") == terminal
        for onglet in espace["tabs"]
        for pane in onglet["terminals"]
    ):
        print(espace["id"])
        break
' "$HC_TERMINAL_ID" 2>/dev/null || true)
  fi
  [ -n "$espace" ] || { echo "pane-launch : no Herdr App space for $HC_TERMINAL_ID." >&2; exit 2; }
  if ! sortie=$(hc run --bg --no-notify --name "$nom" --cwd "$PWD" --label "herdr.space=$espace" -- bash -lc "$1" 2>&1); then
    echo "pane-launch : hc launch failed : $sortie" >&2; exit 2
  fi
  cible=$(printf '%s' "$sortie" | python3 -c "import sys,json; print(json.load(sys.stdin).get('address',''))" 2>/dev/null || true)
  [[ $cible =~ ^t[0-9]+$ ]] || { echo "pane-launch : Herdr terminal missing : $sortie" >&2; exit 2; }
  lecture=(hc read "$cible" --lines 12)
else
  echo "pane-launch : no cmux (CMUX_SURFACE_ID) or Herdr Core (HC_TERMINAL_ID) environment." >&2; exit 2
fi
echo "$cible"
printf 'Read: bash %q read %q\nClose: bash %q close %q\n' "$ICI/pane.sh" "$cible" "$ICI/pane.sh" "$cible"
sleep "${PANE_LANCER_DELAI:-20}"
verifier_ecran "$cible" "${lecture[@]}"
printf 'Started. Wait for the agent in the background: bash %q %q\n' "$ICI/wait-agent.sh" "$cible"
