#!/usr/bin/env bash
# Lancer un agent ou une commande dans un pane visible — cmux ou herdr — et vérifier qu'il a vraiment démarré.
#   outils/pane-lancer.sh "<commande>"
# cmux si CMUX_SURFACE_ID est posé ; sinon herdr-core (HC_TERMINAL_ID) : terminal hc lancé avec le label
# herdr.space du terminal courant, donc visible dans un nouvel onglet de mon espace herdr-app (protocols/environnement.md).
# Sortie : « surface:N » (cmux) ou « tN » (herdr) + dernières lignes de l'écran ; code 0 démarré, 3 écran bloquant
# (vérifier le pane et prévenir l’utilisateur), 2 lancement refusé ou écran illisible.
set -uo pipefail
[ $# -eq 1 ] || { sed -n '2,7p' "$0"; exit 1; }
ICI=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
BLOQUE='trust (this|the) folder|do you trust|Enter to confirm|Select a model|Enter select|Yes, proceed|Press Enter|\(y/n\)'
verifier_ecran() {
  local cible=$1 ecran
  shift
  if ! ecran=$("$@" 2>&1); then
    echo "pane-lancer : lecture de $cible impossible : $ecran" >&2
    exit 2
  fi
  ecran=$(printf '%s\n' "$ecran" | tail -12)
  printf '%s\n' "$ecran" | sed 's/^/  │ /'
  if grep -qiE "$BLOQUE" <<< "$ecran"; then
    echo "BLOQUÉ : $cible attend une réponse à l'écran — vérifier le pane et prévenir l’utilisateur."
    exit 3
  fi
}
if [ -n "${CMUX_SURFACE_ID:-}" ] || { [ -z "${HC_TERMINAL_ID:-}" ] && command -v "${CMUX_BIN:-cmux}" >/dev/null 2>&1; }; then
  CMUX=${CMUX_BIN:-cmux}
  if ! sortie=$("$CMUX" new-split right --command "$1" 2>&1); then
    echo "pane-lancer : cmux a refusé le lancement : $sortie" >&2; exit 2
  fi
  cible=$(grep -oE 'surface:[0-9]+' <<< "$sortie" | head -1)
  [ -n "$cible" ] || { echo "pane-lancer : surface cmux introuvable : $sortie" >&2; exit 2; }
  lecture=("$CMUX" read-screen --surface "$cible")
elif [ -n "${HC_TERMINAL_ID:-}" ] && command -v hc >/dev/null 2>&1; then
  nom="pane-lancer-$(date +%H%M%S)-$$"
  espace=$(timeout 3 hc get "$HC_TERMINAL_ID" --json 2>/dev/null |
    python3 -c "import sys,json; print(json.load(sys.stdin).get('labels',{}).get('herdr.space',''))" 2>/dev/null || true)
  if [ -z "$espace" ] && command -v herdr-app >/dev/null 2>&1; then
    # Un terminal ouvert par l'app peut figurer dans sa mise en page sans porter le label Core.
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
  [ -n "$espace" ] || { echo "pane-lancer : aucun espace herdr-app associé à $HC_TERMINAL_ID." >&2; exit 2; }
  if ! sortie=$(hc run --bg --no-notify --name "$nom" --cwd "$PWD" --label "herdr.space=$espace" -- bash -lc "$1" 2>&1); then
    echo "pane-lancer : hc a refusé le lancement : $sortie" >&2; exit 2
  fi
  cible=$(printf '%s' "$sortie" | python3 -c "import sys,json; print(json.load(sys.stdin).get('address',''))" 2>/dev/null || true)
  [[ $cible =~ ^t[0-9]+$ ]] || { echo "pane-lancer : terminal herdr introuvable : $sortie" >&2; exit 2; }
  lecture=(hc read "$cible" --lines 12)
else
  echo "pane-lancer : ni cmux (CMUX_SURFACE_ID) ni herdr-core (HC_TERMINAL_ID) ici." >&2; exit 2
fi
echo "$cible"
printf 'Lire : bash %q lire %q\nFermer : bash %q fermer %q\n' "$ICI/pane.sh" "$cible" "$ICI/pane.sh" "$cible"
sleep "${PANE_LANCER_DELAI:-20}"
verifier_ecran "$cible" "${lecture[@]}"
printf 'Démarré. Attente de fin, à lancer en arrière-plan : bash %q %q\n' "$ICI/attendre-agent.sh" "$cible"
