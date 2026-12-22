# Détection de l'environnement — sourcé par session.sh et installer.sh, après lib.sh.
# Ce qui change le comportement de l'agent : où il tourne (OS, Termux), dans quel multiplexeur (panes),
# ce que la machine sait faire. Lu dans l'environnement du shell courant (hérité du harnais) : marche sur
# tous les OS. Détail et conduite à tenir : protocols/environnement.md.

# multiplexeur_courant — « type pane » du terminal où tourne ce shell, « aucun » sinon.
# Ordre : herdr, tmux, cmux, zellij, screen (un multiplexeur lancé dans un autre : le plus interne gagne).
multiplexeur_courant() {
  if [ -n "${HERDR_PANE_ID:-}" ]; then echo "herdr $HERDR_PANE_ID"
  elif [ -n "${TMUX_PANE:-}" ]; then echo "tmux $TMUX_PANE"
  elif [ -n "${CMUX_SURFACE_ID:-}" ]; then echo "cmux $CMUX_SURFACE_ID"
  elif [ -n "${HC_TERMINAL_ID:-}" ]; then echo "herdr-core $HC_TERMINAL_ID"
  elif [ -n "${ZELLIJ_PANE_ID:-}" ]; then echo "zellij $ZELLIJ_PANE_ID"
  elif [ -n "${STY:-}" ]; then echo "screen $STY"
  else echo aucun; fi
}

# pane_courant — même format que pane_de (couche OS) : id brut pour herdr et tmux, « type:id » pour les autres, « aucun »
pane_courant() {
  local mx; mx=$(multiplexeur_courant)
  case ${mx%% *} in aucun) echo aucun ;; herdr|herdr-core|tmux) echo "${mx#* }" ;; *) echo "${mx%% *}:${mx#* }" ;; esac
}

# environnement_os — nom lisible : linux, macos, windows, termux, android (proot ou autre, sans Termux)
environnement_os() {
  if [ "$CONTINUUM_OS" = android ]; then
    if [ -n "${TERMUX_VERSION:-}" ] || case ${PREFIX:-} in */com.termux/*) true ;; *) false ;; esac; then echo termux; else echo android; fi
  else echo "$CONTINUUM_OS"; fi
}

# disponibles <commande…> — celles qui sont installées, séparées par des espaces
disponibles() {
  local c out=""
  for c in "$@"; do if command -v "$c" >/dev/null 2>&1; then out="$out$c "; fi; done
  echo "${out% }"
}

# résumé court, une ligne : sert d'en-tête de session et de ligne d'accueil
environnement_resume() {
  local mx; mx=$(multiplexeur_courant)
  printf '%s · %s · panes : %s' "$(environnement_os)" "$(uname -m)" "$([ "$mx" = aucun ] && echo aucun || echo "${mx%% *} (${mx#* })")"
}

# environnement_detail — rapport complet (session.sh env) : faits, puis avertissements actionnables
environnement_detail() {
  local mx os w=""
  mx=$(multiplexeur_courant); os=$(environnement_os)
  echo "Système      : $os ($(uname -s) $(uname -r), $(uname -m)), bash $BASH_VERSION"
  if [ "$mx" = aucun ]; then echo "Panes        : aucun"; else echo "Panes        : ${mx%% *}, pane ${mx#* }"; fi
  echo "Multiplexeurs installés : $(disponibles herdr hc cmux tmux zellij screen | sed 's/^$/aucun/')"
  echo "Outils       : $(disponibles git ps pgrep timeout flock awk sed ssh systemctl gh | sed 's/^$/—/')"
  [ -z "${SSH_CONNECTION:-}" ] || echo "Session SSH  : oui (machine distante)"
  case $os in
    termux)
      echo "Termux       : notifier l'utilisateur → $(command -v termux-notification >/dev/null && echo 'termux-notification (installé)' || echo 'paquet termux-api (non installé)')"
      case $RACINE in
        /storage/*|/sdcard/*|*/storage/shared/*|*/storage/emulated/*)
          w="$w
ATTENTION : ce dossier est dans le stockage partagé Android (pas de droits d'exécution, liens et verrous peu fiables) — le déplacer dans le dossier personnel de Termux (~)." ;;
      esac
      command -v pgrep >/dev/null || w="$w
À installer : pkg install procps (détection des agents actifs sans dossier de session)."
      command -v timeout >/dev/null || w="$w
À installer : pkg install coreutils."
      w="$w
Android peut tuer Termux en arrière-plan : termux-wake-lock tient le processeur éveillé ; une session dont l'agent a été tué est close « harnais mort » au prochain démarrage, sans perte (journal écrit au fil de l'eau). Voir protocols/environnement.md." ;;
    android)
      w="$w
Android hors Termux (proot ?) : /proc peut être restreint — si « PID du harnais introuvable », définir CONTINUUM_PID." ;;
  esac
  [ "${mx%% *}" = aucun ] && [ "$(disponibles tmux zellij herdr hc cmux)" != "" ] &&
    w="$w
Aucun pane ici, mais un multiplexeur est installé ($(disponibles herdr hc cmux tmux zellij)) : travail en parallèle visible possible en lançant l'agent dedans (protocols/environnement.md)."
  [ -z "$w" ] || printf 'Remarques :%s\n' "$w"
}
