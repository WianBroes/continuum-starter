#!/usr/bin/env bash
# Read, send a prompt to, or close a pane created by pane-launch.sh.
set -euo pipefail

usage() {
  echo "Usage : bash tools/pane.sh {read|send|close} <surface:N|tN> [prompt for send]" >&2
  exit 1
}

action=${1:-}
cible=${2:-}
case $action in
  read|close) [ "$#" -eq 2 ] || usage ;;
  send) [ "$#" -eq 3 ] || usage ;;
  *) usage ;;
esac

case $cible in
  surface:*)
    CMUX=${CMUX_BIN:-cmux}
    case $action in
      read) "$CMUX" read-screen --surface "$cible" ;;
      send) "$CMUX" send --surface "$cible" "$3" && "$CMUX" send-key --surface "$cible" enter ;;
      close) "$CMUX" close-surface --surface "$cible" ;;
    esac ;;
  t*)
    [[ $cible =~ ^t[0-9]+$ ]] || usage
    case $action in
      read) hc read "$cible" --lines 100 ;;
      send) hc send "$cible" "$3" ;;
      close)
        # A terminal that has exited still needs to be removed.
        hc kill "$cible" >/dev/null 2>&1 || true
        hc rm "$cible" ;;
    esac ;;
  *) usage ;;
esac
