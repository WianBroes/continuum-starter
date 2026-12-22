#!/usr/bin/env bash
# Lire, envoyer une consigne ou fermer un pane créé par pane-lancer.sh.
set -euo pipefail

usage() {
  echo "Usage : bash outils/pane.sh {lire|envoyer|fermer} <surface:N|tN> [consigne pour envoyer]" >&2
  exit 1
}

action=${1:-}
cible=${2:-}
case $action in
  lire|fermer) [ "$#" -eq 2 ] || usage ;;
  envoyer) [ "$#" -eq 3 ] || usage ;;
  *) usage ;;
esac

case $cible in
  surface:*)
    CMUX=${CMUX_BIN:-cmux}
    case $action in
      lire) "$CMUX" read-screen --surface "$cible" ;;
      envoyer) "$CMUX" send --surface "$cible" "$3" && "$CMUX" send-key --surface "$cible" enter ;;
      fermer) "$CMUX" close-surface --surface "$cible" ;;
    esac ;;
  t*)
    [[ $cible =~ ^t[0-9]+$ ]] || usage
    case $action in
      lire) hc read "$cible" --lines 100 ;;
      envoyer) hc send "$cible" "$3" ;;
      fermer)
        # Un terminal déjà terminé reste à retirer de l'historique.
        hc kill "$cible" >/dev/null 2>&1 || true
        hc rm "$cible" ;;
    esac ;;
  *) usage ;;
esac
