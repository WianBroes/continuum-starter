#!/usr/bin/env bash
# Rituel Continuum — voir AGENTS.md §1 à §3.
#   session.sh ouvrir <harnais> [modèle]   crée sessions/open/<id>/, clôt les dossiers morts, affiche l'état
#   session.sh etat                        qui est ouvert (vivant/mort/incertain), sur quoi, fusion en attente
#   session.sh moi                         id de ma session ouverte (retrouvé par empreinte)
#   session.sh travail <NN_Projet>         déclare un projet sur lequel je travaille (lu par le hook pre-commit)
#   session.sh journal <type> <texte>      ajoute une entrée au journal (heure et texte écrits tels quels)
#   session.sh envoyer <id> <texte>        message à une autre session ouverte ; session.sh messages : lire (accusé de lecture)
#   session.sh env                         environnement détecté (OS, Termux, panes, outils) et remarques
#   session.sh clore                       clôt ma session (open → closed) puis lance la fusion
#   session.sh verrou prendre|rendre       verrou des écritures communes, pour une réécriture à la main
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
. "$(dirname "${BASH_SOURCE[0]}")/env.sh"

MOI_PID=$(harnais_pid) || { echo "PID du harnais introuvable (définir CONTINUUM_PID)" >&2; exit 1; }
MOI_EMP=$(empreinte "$MOI_PID")
mkdir -p "$SESSIONS/open" "$SESSIONS/closed" "$SESSIONS/sealed"

maintenant() { date '+%F %H:%M'; }

mon_dossier() {
  local d
  for d in "$SESSIONS"/open/*/; do
    [ "$(champ empreinte "$d/SESSION.md")" = "$MOI_EMP" ] && { basename "$d"; return; }
  done
  # ma conversation, reprise après un redémarrage (empreinte périmée) : son dossier m'est rattaché
  [ -n "$MOI_CONV" ] || return 1
  local f
  while IFS= read -r f; do
    reprendre "$f" >/dev/null && { basename "$(dirname "$f")"; return; }
  done < <(grep -lsxF "conversation: $MOI_CONV" "$SESSIONS"/open/*/SESSION.md "$SESSIONS"/closed/*/SESSION.md)
  return 1
}

# plus_recent : parmi les chemins lus sur l'entrée (un par ligne), le dernier modifié ; rien si aucun.
# ls -t (GNU et BSD, précision sub-seconde) ; pas de xargs -r (GNU seulement) ; chemins avec espaces possibles
plus_recent() {
  local f l=()
  while IFS= read -r f; do [ -z "$f" ] || l+=("$f"); done
  [ ${#l[@]} -eq 0 ] || ls -t "${l[@]}" | head -1
}

# clore_orphelin <id> <raison> — mort certain : clos sans demander (protocols/orphelins.md)
# Le mv passe en premier : il est atomique, donc un seul `ouvrir` concurrent peut clore ce dossier. Écrire la
# note avant de déplacer laissait une course : deux `ouvrir` simultanés visaient le même dossier périmé, le
# second écrivait dans un fichier déjà déplacé, et `set -e` le tuait avant qu'il ait créé sa propre session.
clore_orphelin() {
  local src=$SESSIONS/open/$1 dst=$SESSIONS/closed/$1
  mv "$src" "$dst" 2>/dev/null || return 0
  printf '\n## Fin\n\n> Clos a posteriori le %s par pid %s — %s.\nfin: %s\n' "$(maintenant)" "$MOI_PID" "$2" "$(maintenant)" >> "$dst/SESSION.md"
  echo "  clos (orphelin) : $1 — $2"
  statut_cmux "$1" ""   # son statut dans la barre latérale cmux ne lui survit pas
}

# conversation_mere <pid> — conversation d'origine si ce process est un fork de conversation
# (`--fork-session --resume <…>/<id>.jsonl`, Claude Code passé en arrière-plan), vide sinon. Le fork porte un
# nouvel identifiant de conversation et la mère reste vivante : Continuum y voit deux agents distincts.
conversation_mere() {
  local a r
  a=$(tr '\0' '\n' < "/proc/$1/cmdline" 2>/dev/null) || return 0
  grep -qxF -- '--fork-session' <<< "$a" || return 0
  r=$(grep -xF -A1 -- '--resume' <<< "$a" | sed -n 2p); r=${r##*/}; echo "${r%.jsonl}"
}
# signale_fork — dit à l'agent (donc à l'utilisateur) qu'il est un fork et de quel dossier ; ne change aucun comportement
signale_fork() {
  local mere d
  mere=$(conversation_mere "$MOI_PID"); [ -n "$mere" ] || return 0
  d=$(grep -lsxF "conversation: $mere" "$SESSIONS"/open/*/SESSION.md | head -1) || true
  if [ -n "$d" ]; then d=$(basename "$(dirname "$d")")
    echo "ATTENTION : ce process est un fork de la conversation $mere (dossier $d, $(vivant "$(champ empreinte "$SESSIONS/open/$d/SESSION.md")")). Le hook verra deux agents distincts : le dire à l'utilisateur avant d'écrire dans un projet déclaré par $d."
  else
    echo "ATTENTION : ce process est un fork de la conversation $mere (aucun dossier ouvert ne la porte)."
  fi
}

# --- Messagerie (protocols/messagerie.md) : envoi atomique, lecture, accusé de lecture ------
horo_msg() { printf '%s-%04d' "$(date '+%F_%H-%M-%S')" "$RANDOM"; }
# non_lus <id> — nombre de fichiers en attente dans inbox/ (accusés compris)
non_lus() { find "$SESSIONS/open/$1/inbox" -maxdepth 1 -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' '; }
# envoyer <id-destinataire> <texte> — écrit chez soi, puis mv (atomique) dans l'inbox du destinataire ;
# destinataire absent de open/ → le message reste chez l'expéditeur, signalé (jamais perdu en silence)
envoyer() {
  local moi dest=${1:-} texte=${2:-} nom f
  moi=$(mon_dossier) || { echo "aucune session ouverte pour ce process" >&2; return 1; }
  [ -n "$dest" ] && [ -n "$texte" ] || { echo "usage : session.sh envoyer <id-destinataire> <texte>" >&2; return 1; }
  nom=$(horo_msg)_de-$moi.md; f=$SESSIONS/open/$moi/$nom
  printf -- '---\nde: %s — %s\nhorodatage: %s\n---\n\n%s\n' "$(champ harnais "$SESSIONS/open/$moi/SESSION.md")" "$moi" "$(maintenant)" "$texte" > "$f"
  if [ -d "$SESSIONS/open/$dest/inbox" ] && mv "$f" "$SESSIONS/open/$dest/inbox/$nom" 2>/dev/null; then
    echo "message envoyé à $dest ($nom) — l'accusé de lecture arrivera dans ton inbox"
  else
    mv "$f" "$SESSIONS/open/$moi/${nom%_de-*}_non-livre-vers-$dest.md"
    echo "destinataire absent de open/ ($dest) : message gardé dans ton dossier (…_non-livre-vers-$dest.md), à signaler à l'utilisateur si important" >&2
    return 1
  fi
}
# messages — lit l'inbox (contenu affiché), range les lus dans inbox/lu/, dépose un accusé chez l'expéditeur
messages() {
  local moi ib m b exp acc n=0
  moi=$(mon_dossier) || { echo "aucune session ouverte pour ce process" >&2; return 1; }
  ib=$SESSIONS/open/$moi/inbox; mkdir -p "$ib/lu"
  for m in "$ib"/*.md; do
    [ -f "$m" ] || continue
    b=$(basename "$m"); n=$((n+1))
    printf '=== %s\n' "$b"; cat "$m"; echo
    mv "$m" "$ib/lu/$b"
    case $b in *_accuse-de-*) continue ;; esac     # un accusé n'en appelle pas un autre
    exp=${b##*_de-}; exp=${exp%.md}
    acc=$(horo_msg)_accuse-de-$moi.md
    if [ -d "$SESSIONS/open/$exp/inbox" ]; then
      printf -- '---\nde: %s\nhorodatage: %s\naccuse: %s\n---\n\nLu par %s.\n' "$moi" "$(maintenant)" "$b" "$moi" > "$SESSIONS/open/$moi/$acc"
      mv "$SESSIONS/open/$moi/$acc" "$SESSIONS/open/$exp/inbox/$acc" 2>/dev/null || { rm -f "$SESSIONS/open/$moi/$acc"; echo "(expéditeur $exp parti : pas d'accusé)"; }
    else
      echo "(expéditeur $exp absent de open/ : pas d'accusé)"
    fi
  done
  [ "$n" -gt 0 ] || echo "Aucun message non lu."
}

# --- Barre latérale cmux : l'état Continuum de ma surface, visible en permanence. Sans cmux : rien. ------
# statut_cmux <id> <texte> — texte vide : retire le statut.
statut_cmux() {
  local c=${CONTINUUM_CMUX:-cmux} surf ws sock
  surf=$(env_de "$MOI_PID" CMUX_SURFACE_ID)
  if [ -z "$surf" ] && [ -n "${HC_TERMINAL_ID:-}" ] && command -v hc >/dev/null; then
    if [ -n "$2" ]; then
      timeout 3 hc label "$HC_TERMINAL_ID" "continuum=$1" >/dev/null 2>&1 || true
    fi
    return 0
  fi
  [ -n "$surf" ] && command -v "$c" >/dev/null || return 0
  sock=$(env_de "$MOI_PID" CMUX_SOCKET_PATH); ws=$(env_de "$MOI_PID" CMUX_WORKSPACE_ID)
  [ -n "$ws" ] || ws=$(timeout 3 "$c" ${sock:+--socket "$sock"} --json list-surfaces 2>/dev/null |
    awk -v s="$surf" '/"uuid"/ {u = index($0, s) > 0} u && /"workspace_uuid"/ {sub(/.*: *"/, ""); sub(/".*/, ""); print; exit}') || true
  [ -n "$ws" ] || return 0
  if [ -n "$2" ]; then
    # purge : statuts continuum-<id> du workspace sans dossier open/<id> (la barre latérale grossissait sans fin)
    local k
    for k in $(timeout 3 "$c" ${sock:+--socket "$sock"} list-status --workspace "$ws" 2>/dev/null |
      sed -n 's/^ *"continuum-\(.*\)": {$/\1/p'); do
      [ "$k" = "$1" ] || [ -d "$SESSIONS/open/$k" ] ||
        timeout 3 "$c" ${sock:+--socket "$sock"} clear-status "continuum-$k" --workspace "$ws" >/dev/null 2>&1 || true
    done
    timeout 3 "$c" ${sock:+--socket "$sock"} set-status "continuum-$1" "$2" --icon "${3:-emblem-system-symbolic}" --workspace "$ws" >/dev/null 2>&1 || true
  else
    timeout 3 "$c" ${sock:+--socket "$sock"} clear-status "continuum-$1" --workspace "$ws" >/dev/null 2>&1 || true
  fi
  return 0
}

# Harnais actifs sur cette machine dont le dossier de travail est dans le vault
# mais qui n'ont pas de dossier de session (rituel jamais lancé). Linux, macOS (CWD_SUPPORTE).
HARNAIS_CONNUS=${CONTINUUM_HARNAIS:-claude|pi|codex|opencode|gemini|aider|hermes}

# --- Reprise d'une conversation qui a survécu à un redémarrage de la machine -------------
# L'empreinte (machine boot_id pid starttime) change au redémarrage, alors que herdr relance la
# conversation (`--resume <id>`) dans un process neuf. Le lien exact est l'identifiant de
# conversation du harnais, que herdr tient par pane (`agent_session`, rapporté par ses intégrations
# claude/pi/…) : même id = même conversation ; un nouvel agent dans le même pane, ou un /clear, a
# un autre id. Le pane seul ne suffit pas. Sans herdr (ou sans intégration, ou hors Linux) : pas
# d'id, pas de reprise — le dossier est clos « harnais mort » comme avant.

# conversation <pid> — identifiant de la conversation portée par ce process (via herdr ou cmux), vide si inconnu
conversation() {
  local pane
  # Codex fournit l'identifiant aux outils et aux hooks, pas forcément à son propre processus :
  # ne jamais l'attribuer aux autres PID inspectés.
  if [ "$1" = "$MOI_PID" ]; then
    local native=${CONTINUUM_CONVERSATION:-}
    if [ -z "$native" ] && [ "$(nom "$1")" = codex ]; then native=${CODEX_THREAD_ID:-${CODEX_SESSION_ID:-}}; fi
    [ -z "$native" ] || { printf '%s' "$native"; return 0; }
  fi
  pane=$(pane_de "$1"); [ -n "$pane" ] || return 0
  if [ "${pane#cmux:}" != "$pane" ]; then
    # cmux : ses hooks (`cmux hooks setup claude|pi`) inscrivent l'identifiant de conversation sur la surface
    local sock; sock=$(env_de "$1" CMUX_SOCKET_PATH)
    command -v "${CONTINUUM_CMUX:-cmux}" >/dev/null || return 0
    { timeout 3 "${CONTINUUM_CMUX:-cmux}" ${sock:+--socket "$sock"} --json surface resume show --surface "${pane#cmux:}" 2>/dev/null |
        sed -n 's/.*"checkpoint_id": *"\([^"]*\)".*/\1/p' | head -1; } || true
    return 0
  fi
  [[ $pane =~ ^t[0-9]+$ ]] && return 0
  command -v "${CONTINUUM_HERDR:-herdr}" >/dev/null || return 0
  { timeout 3 "${CONTINUUM_HERDR:-herdr}" agent get "$pane" 2>/dev/null |
      grep -o '"agent_session":{[^}]*}' | sed -n 's/.*"value":"\([^"]*\)".*/\1/p' | head -1; } || true
}
MOI_CONV=$(conversation "$MOI_PID")

# pid_de_conversation <id> — harnais vivant, dossier de travail dans le vault, qui porte cette conversation
pid_de_conversation() {
  local p cwd
  [ -n "$1" ] && [ "$CWD_SUPPORTE" = 1 ] || return 1
  for p in $(pids_nommes "$HARNAIS_CONNUS"); do
    cwd=$(cwd_de "$p") && [ -n "$cwd" ] || continue
    case $cwd/ in "$RACINE"/*) ;; *) continue ;; esac
    [ "$(conversation "$p")" = "$1" ] && { echo "$p"; return 0; }
  done
  return 1
}

# reprenable <SESSION.md> — dossier dont le process est mort sans vraie clôture : ouvert à empreinte
# morte, ou clos a posteriori « harnais mort » — seule la *dernière* section « ## Fin » compte (un
# dossier repris puis clos normalement n'est jamais rouvert).
reprenable() {
  case $1 in
    "$SESSIONS"/open/*) [ "$(vivant "$(champ empreinte "$1")")" = mort ] ;;
    "$SESSIONS"/closed/*) awk '/^## Fin/ {s=""} {s=s $0 "\n"} END {printf "%s", s}' "$1" |
                            grep -q '^> Clos a posteriori.* — harnais mort\.$' ;;
    *) return 1 ;;
  esac
}

# reprendre <SESSION.md> — dossier reprenable dont la conversation tourne encore dans un process neuf :
# empreinte remise sur ce process, rendu à open/ s'il avait été clos. Renvoie 0 si repris.
reprendre() {
  local f=$1 d id conv p
  reprenable "$f" || return 1
  conv=$(champ conversation "$f"); [ -n "$conv" ] || return 1
  p=$(pid_de_conversation "$conv") || return 1
  # un dossier par process : s'il en a déjà un ouvert, ne rien rattacher
  grep -qsxF "empreinte: $(empreinte "$p")" "$SESSIONS"/open/*/SESSION.md && return 1
  d=$(dirname "$f"); id=$(basename "$d")
  # pas de sed -i (options différentes GNU/BSD)
  sed "s|^empreinte: .*|empreinte: $(empreinte "$p")|" "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  # note dans le journal, avant les sections de clôture : sinon la fusion la recopie avec la dernière
  NOTE=$(printf '> Repris le %s par pid %s — conversation %s toujours en cours dans le pid %s (empreinte changée : redémarrage de la machine ou du multiplexeur) : dossier rattaché au process repris.' \
      "$(maintenant)" "$MOI_PID" "$conv" "$p") awk '
    !fait && /^## (Pour BASE|Faits durables|Retour|STATUT \+|Apprises)$/ { print ENVIRON["NOTE"]; print ""; fait=1 }
    { print }
    END { if (!fait) { print ""; print ENVIRON["NOTE"] } }' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  case $d in
    "$SESSIONS"/closed/*) mv "$d" "$SESSIONS/open/$id" 2>/dev/null && echo "  rouvert (conversation reprise) : $id — pid $p" ;;
    *) echo "  repris (conversation reprise) : $id — pid $p" ;;
  esac
  return 0
}

# reprendre_tous — tous les dossiers reprenables dont la conversation tourne encore
reprendre_tous() {
  local f
  for f in "$SESSIONS"/open/*/SESSION.md "$SESSIONS"/closed/*/SESSION.md; do
    [ -e "$f" ] || continue
    reprendre "$f" || true
  done
}

# Un harnais dont la session est déjà close (pane laissé ouvert) n'est pas invisible :
# listé à part, il ouvrira une nouvelle session s'il reprend (AGENTS.md §3.3).
sans_dossier() {
  local p cwd emp clos conv n=0 inactifs=""
  [ "$CWD_SUPPORTE" = 1 ] || return 0
  for p in $(pids_nommes "$HARNAIS_CONNUS"); do
    cwd=$(cwd_de "$p") && [ -n "$cwd" ] || continue
    case $cwd/ in "$RACINE"/*) ;; *) continue ;; esac
    emp=$(empreinte "$p")
    grep -qsxF "empreinte: $emp" "$SESSIONS"/open/*/SESSION.md && continue
    # || true : aucune correspondance (ou motif closed/*/ vide) ne doit pas faire quitter le script (set -e + pipefail)
    clos=$(grep -lsxF "empreinte: $emp" "$SESSIONS"/closed/*/SESSION.md "$SESSIONS"/sealed/*/SESSION.md | tail -1) || true
    # après un redémarrage de la machine, l'empreinte ne correspond plus à rien : la conversation fait le lien
    conv=$(conversation "$p")
    if [ -z "$clos" ] && [ -n "$conv" ]; then
      clos=$(grep -lsxF "conversation: $conv" "$SESSIONS"/open/*/SESSION.md | head -1) || true
      if [ -n "$clos" ]; then
        inactifs+="  pid $p ($(nom "$p")) — conversation reprise, dossier à rattacher au prochain appel du rituel : $(basename "$(dirname "$clos")")"$'\n'
        continue
      fi
      clos=$(grep -lsxF "conversation: $conv" "$SESSIONS"/closed/*/SESSION.md "$SESSIONS"/sealed/*/SESSION.md | plus_recent) || true
    fi
    if [ -n "$clos" ]; then
      inactifs+="  pid $p ($(nom "$p")) — session close : $(basename "$(dirname "$clos")")"$'\n'
      continue
    fi
    [ $n = 0 ] && echo "Agents actifs SANS dossier de session (invisibles, à signaler à l'utilisateur) :"
    echo "  pid $p ($(nom "$p")) — dossier de travail : $cwd"; n=$((n + 1))
  done
  [ -z "$inactifs" ] || printf 'Harnais encore ouverts après clôture (inactifs, nouvelle session s ils reprennent) :\n%s' "$inactifs"
  return 0
}

etat() {
  local d id emp v f
  echo "Sessions ouvertes :"
  for d in "$SESSIONS"/open/*/; do
    [ -d "$d" ] || continue
    id=$(basename "$d"); f=$d/SESSION.md
    # dossier sans SESSION.md (création interrompue, déplacement à la main) : pas une session
    [ -f "$f" ] || { printf '  %-45s %s\n' "$id" "dossier sans SESSION.md (reste, à supprimer)"; continue; }
    emp=$(champ empreinte "$f")
    if [ "$emp" = "$MOI_EMP" ]; then v=moi; else v=$(vivant "$emp"); fi
    printf '  %-45s %-9s %s | travaille sur : %s | dernière activité : %s\n' "$id" "$v" \
      "$(champ harnais "$f")" "$(grep '^travaille_sur:' "$f" | cut -d' ' -f2- | sort -u | paste -sd' ' -)" \
      "$(date_fichier "$f")"
  done
  sans_dossier
  local mien; mien=$(mon_dossier 2>/dev/null) && [ "$(non_lus "$mien")" -gt 0 ] &&
    echo "Messages non lus : $(non_lus "$mien")  → bash outils/session.sh messages (lit, range, envoie l'accusé)"
  echo "En attente de fusion (closed/) : $(find "$SESSIONS/closed" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
  [ -d "$VERROU" ] && echo "Verrou tenu : $(champ libelle "$VERROU/owner") ($(champ empreinte "$VERROU/owner"))"
  return 0
}

# Budget du démarrage : octets des fichiers lus par tout agent à l'ouverture (AGENTS.md §1). Au-delà du
# budget, une ligne le dit à chaque ouverture, jusqu'à ce qu'on allège. Les guides 2026 (doc Anthropic) :
# plus long = moins bien suivi.
BUDGET_DEMARRAGE=${CONTINUUM_BUDGET_DEMARRAGE:-40960}
budget_demarrage() {
  local n
  n=$(cat "$RACINE"/{AGENTS,CLAUDE,BASE,PROFIL,TRAITS,DIRECTIVES}.md 2>/dev/null | wc -c)
  [ "${n:-0}" -gt "$BUDGET_DEMARRAGE" ] && echo "Démarrage : $((n / 1024)) Ko lus à l'ouverture (budget $((BUDGET_DEMARRAGE / 1024)) Ko) — alléger les fichiers lus au démarrage"
  return 0
}

# Observations pas encore consolidées, en puce ou non (sans marqueur [proposé …], [gradué] ni [écarté …]) :
# au-delà du seuil, la boucle d'apprentissage se lance d'elle-même à la clôture (protocols/apprentissage.md).
SEUIL_OBS=${CONTINUUM_SEUIL_OBS:-20}
a_consolider() {
  local n
  n=$(grep '^\(- \)\?\*\*\[' "$RACINE/OBSERVATIONS.md" 2>/dev/null | grep -vc '\[proposé\|\[gradué\]\|\[écarté') || true
  [ "${n:-0}" -ge "$SEUIL_OBS" ] && echo "Observations non consolidées : $n (seuil $SEUIL_OBS) — boucle d'apprentissage automatique à la clôture (protocols/apprentissage.md)"
  return 0
}

# Harnais mis à jour après son lancement : le process tourne encore sur l'ancienne version.
maj_en_attente() {
  local r bin maj debut
  r=$(maj_harnais "$MOI_PID") && [ -n "$r" ] || return 0
  bin=${r%%|*}; r=${r#*|}; maj=${r%%|*}; debut=${r#*|}
  [ -n "$maj" ] && [ -n "$debut" ] && [ "$maj" -gt "$debut" ] && echo "Harnais mis à jour après son lancement ($bin, $(date_epoch "$maj")) : ce process tourne sur l'ancienne version — à signaler à l'utilisateur (relancer le harnais)"
  return 0
}

# Astuce du jour (ASTUCES.md) : la n-ième, n = sessions déjà ouvertes avant celle-ci (open + closed + sealed).
# Première session : aucune (elle a son accueil) ; liste épuisée : plus rien, le système est rodé.
astuce() {
  local f=$RACINE/ASTUCES.md n total
  [ -f "$f" ] || return 0
  n=$(( $(find "$SESSIONS/open" "$SESSIONS/closed" "$SESSIONS/sealed" -mindepth 1 -maxdepth 1 -type d | wc -l) - 1 ))
  total=$(grep -c '^[0-9][0-9]*\. ' "$f")
  [ "$n" -ge 1 ] && [ "$n" -le "$total" ] || return 0
  echo "Astuce $n/$total (à transmettre à l'utilisateur, une ligne) : $(sed -n "s/^$n\. //p" "$f")"
}

ouvrir() {
  local harnais=${1:?usage: session.sh ouvrir <harnais> [modèle]} modele=${2:-} d id emp pane mx suffixe suite reporte garde= n=1
  signale_fork
  echo "Contrôle des dossiers ouverts :"
  # d'abord les conversations reprises après un redémarrage (la mienne comprise) : rattachées, pas closes
  reprendre_tous
  for d in "$SESSIONS"/open/*/; do
    [ -d "$d" ] || continue
    id=$(basename "$d"); emp=$(champ empreinte "$d/SESSION.md")
    if [ "$emp" = "$MOI_EMP" ]; then
      if [ -n "$MOI_CONV" ] && [ "$(champ conversation "$d/SESSION.md")" = "$MOI_CONV" ]; then
        garde=$id   # même conversation (reprise, ou rituel relancé) : elle garde son dossier
      else
        clore_orphelin "$id" "même process que la nouvelle session (conversation précédente, /clear ou /new)"
      fi
    elif [ "$(vivant "$emp")" = mort ]; then
      clore_orphelin "$id" "harnais mort"
    fi
  done
  if [ -n "$garde" ]; then
    echo "Session reprise : $garde (même conversation, dossier conservé)"
    statut_cmux "$garde" "Continuum : $garde"
    etat; a_consolider; budget_demarrage; maj_en_attente
    return 0
  fi
  # Reprise après clôture : suite de la dernière session close de ce process, ou de cette conversation
  # (conversation reprise après un redémarrage, dont la session avait été close normalement)
  suite=$({ grep -lsxF "empreinte: $MOI_EMP" "$SESSIONS"/closed/*/SESSION.md "$SESSIONS"/sealed/*/SESSION.md || true
            [ -z "$MOI_CONV" ] || grep -lsxF "conversation: $MOI_CONV" "$SESSIONS"/closed/*/SESSION.md "$SESSIONS"/sealed/*/SESSION.md || true
          } | sort -u | plus_recent)
  [ -z "$suite" ] || suite=$(basename "$(dirname "$suite")")
  # Reprise (clôture puis rouverture, /clear, redémarrage) : le travail continue là où il en était — le
  # projet déclaré par la session précédente est reporté (après un /clear, l'agent déduisait son projet
  # du dossier courant du shell, faux dès qu'un `cd` avait dérivé).
  reporte=""
  if [ -n "$suite" ]; then
    for d in "$SESSIONS/closed/$suite" "$SESSIONS/sealed/$suite"; do
      [ -f "$d/SESSION.md" ] && { reporte=$(grep '^travaille_sur:' "$d/SESSION.md" | sort -u || true); break; }
    done
  fi
  mx=$(multiplexeur_courant)
  # id de pane utilisable dans un nom de dossier : herdr, tmux, zellij (numérique) ; cmux (uuid), screen : non
  case ${mx%% *} in herdr|tmux|zellij) pane=${mx#* }; pane=${pane//[:%]/} ;; *) pane="" ;; esac
  suffixe=${pane:-p$MOI_PID}
  id="$(date +%F_%H-%M)_${harnais}-${suffixe}"
  while [ -e "$SESSIONS/open/$id" ] || [ -e "$SESSIONS/closed/$id" ] || [ -e "$SESSIONS/sealed/$id" ]; do
    n=$((n + 1)); id="$(date +%F_%H-%M)_${harnais}-${suffixe}-$n"
  done
  # préparé hors de open/ puis déplacé : jamais visible à moitié créé
  mkdir -p "$SESSIONS/.creation-$id/inbox"
  cat > "$SESSIONS/.creation-$id/SESSION.md" <<EOF
# Session $id

debut: $(maintenant)
harnais: $harnais
modele: $modele
pane: $(pane_courant)
environnement: $(environnement_resume)
empreinte: $MOI_EMP
conversation: $MOI_CONV
suite_de: $suite
${reporte:+$reporte
}
## Journal

EOF
  mv "$SESSIONS/.creation-$id" "$SESSIONS/open/$id"
  echo "Session ouverte : $id"
  statut_cmux "$id" "Continuum : $id"
  echo "Environnement : $(environnement_resume) — détail : bash outils/session.sh env"
  [ -z "$suite" ] || echo "Reprise après clôture : suite de $suite (sans « ## Pour BASE », pas d'entrée BASE)"
  [ -z "$reporte" ] || echo "La session précédente travaillait sur : $(cut -d' ' -f2- <<< "$reporte" | paste -sd' ' -) — déclaration reportée ; si la demande a changé, le dire à l'utilisateur et déclarer le bon projet (bash outils/session.sh travail NN_Projet)."
  etat
  a_consolider
  budget_demarrage
  maj_en_attente
  astuce
}

case ${1:-} in
  ouvrir) shift; ouvrir "$@" ;;
  etat) etat ;;
  env) environnement_detail ;;
  envoyer) shift; envoyer "$@" ;;
  messages) messages ;;
  journal)
    # journal <type> <texte> — l'outil écrit l'heure et le texte tels quels (pas de echo/printf à la main :
    # accents graves, $ et % y étaient mangés ; heures saisies de tête, parfois fausses). L'entrée passe
    # avant les sections de clôture si elles existent déjà : sinon la fusion les recopierait.
    id=$(mon_dossier) || { echo "aucune session ouverte pour ce process" >&2; exit 1; }
    [ -n "${2:-}" ] && [ -n "${3:-}" ] || { echo "usage : session.sh journal <type> <texte>  (type : incident, réussite, écart, leçon, fait, effet…)" >&2; exit 1; }
    f=$SESSIONS/open/$id/SESSION.md
    # type passé avec ses crochets (« [incident] ») : l'outil les ajoute, sinon [[incident]]
    type=${2#\[}; type=${type%\]}
    ligne=$(printf '**[%s]** [%s] — %s' "$(date '+%F %H:%M')" "$type" "$3")
    # ENVIRON et non -v : awk -v interprète les \ du texte
    LIGNE=$ligne awk '
      !fait && /^## (Pour BASE|Faits durables|Retour|STATUT \+|Apprises|Fin)$/ { print ENVIRON["LIGNE"]; print ""; fait=1 }
      { print }
      END { if (!fait) print ENVIRON["LIGNE"] }' "$f" > "$f.tmp" && mv "$f.tmp" "$f" ;;
  moi) mon_dossier || { echo "aucune session ouverte pour ce process" >&2; exit 1; } ;;
  travail)
    id=$(mon_dossier) || { echo "aucune session ouverte pour ce process" >&2; exit 1; }
    # dans l'en-tête, avant la première section : en fin de fichier, après les sections de clôture,
    # la fusion la recopierait (→ DIRECTIVES, STATUT)
    f=$SESSIONS/open/$id/SESSION.md
    LIGNE="travaille_sur: ${2:?usage: session.sh travail <NN_Projet>}" awk '
      !fait && /^## / { print ENVIRON["LIGNE"]; print ""; fait=1 }
      { print }
      END { if (!fait) print ENVIRON["LIGNE"] }' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
    statut_cmux "$id" "Continuum : $id · $(grep '^travaille_sur:' "$SESSIONS/open/$id/SESSION.md" | cut -d' ' -f2- | sort -u | paste -sd' ' -)" ;;
  clore)
    id=$(mon_dossier) || { echo "aucune session ouverte pour ce process" >&2; exit 1; }
    [ "$(non_lus "$id")" -eq 0 ] || echo "ATTENTION : $(non_lus "$id") message(s) non lu(s) dans ton inbox — ils resteront non lus dans sealed/ (bash outils/session.sh messages)" >&2
    # section à part : sinon « fin: » tomberait dans la dernière section de clôture (→ BASE, DIRECTIVES)
    printf '\n## Fin\n\nfin: %s\n' "$(maintenant)" >> "$SESSIONS/open/$id/SESSION.md"
    mv "$SESSIONS/open/$id" "$SESSIONS/closed/$id"
    echo "Session close : $id"
    statut_cmux "$id" ""
    "$(dirname "${BASH_SOURCE[0]}")/consolide.sh"
    # signal flagrant : le pane peut être fermé ; le statut « scellée » de la barre latérale est purgé
    # par la prochaine session ouverte dans l'espace de travail (statut_cmux)
    if [ -d "$SESSIONS/sealed/$id" ]; then
      printf '\n════════════════════════════════════════\n  ✅ SESSION SCELLÉE : %s\n  Rien en cours — tu peux fermer ce pane.\n════════════════════════════════════════\n' "$id"
      statut_cmux "$id" "✅ scellée — à fermer" emblem-ok-symbolic
    else
      printf '\n════════════════════════════════════════\n  ✅ SESSION CLOSE : %s (fusion en attente, verrou occupé)\n  Rien en cours — tu peux fermer ce pane.\n════════════════════════════════════════\n' "$id"
    fi
    a_consolider ;;   # seuil atteint → l'agent lance la boucle maintenant (AGENTS.md §3)
  verrou)
    case ${2:-} in
      prendre) verrou_prendre "$MOI_PID" "réécriture ${3:-à la main}" && echo "verrou pris (expire dans ${VERROU_TTL}s)" ;;
      rendre) verrou_rendre "$MOI_PID" && echo "verrou rendu" ;;
      *) echo "usage: session.sh verrou prendre|rendre" >&2; exit 1 ;;
    esac ;;
  *) sed -n '2,12p' "${BASH_SOURCE[0]}"; exit 1 ;;
esac
