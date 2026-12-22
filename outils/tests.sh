#!/usr/bin/env bash
# Tests du rituel Continuum. Ne touche jamais au vault : clone jetable dans un
# dossier temporaire, agents simulés par de faux harnais (sleep) via CONTINUUM_PID.
#   outils/tests.sh            lance tout, affiche OK/KO, code de sortie = nb d'échecs
set -uo pipefail
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
V=$(cd "$(mktemp -d)" && pwd -P)/vault
git clone -q "$SRC" "$V" && git -C "$V" remote remove origin
rm -rf "$V/outils" && cp -r "$SRC/outils" "$V/outils"
git -C "$V" config user.name test && git -C "$V" config user.email test@local
# Fixtures : le gabarit est vierge (aucun projet, Historique vide) — on crée de quoi tester.
mkdir -p "$V/01_Exemple" "$V/02_Autre"; echo "# Exemple" > "$V/01_Exemple/CLAUDE.md"; echo "# Autre" > "$V/02_Autre/CLAUDE.md"
printf '\n**[2020-01-01 00:00–00:01] fixture** — JETON-FIXTURE, entrée la plus ancienne.\n' >> "$V/BASE.md"
git -C "$V" add 01_Exemple 02_Autre BASE.md && git -C "$V" commit -q --no-verify -m fixtures
unset HC_TERMINAL_ID HC_SOCKET HERDR_PANE_ID TMUX_PANE CMUX_SURFACE_ID CMUX_WORKSPACE_ID CMUX_SOCKET_PATH ZELLIJ_PANE_ID STY TERMUX_VERSION CONTINUUM_FORCE_OS
export CONTINUUM_VERROU_ATTENTE=30
S=$V/sessions
ok=0; ko=0
# sans pipefail : `… | grep -q` ferme le tube tôt, SIGPIPE en amont ferait échouer un test réussi
# verifie <libellé> <condition> [diagnostic] : le diagnostic (commande) n'est affiché qu'en cas d'échec — faits bruts pour la CI
verifie() { if (set +o pipefail; eval "$2"); then ok=$((ok+1)); echo "  OK  $1"; else ko=$((ko+1)); echo "  KO  $1   [$2]"; [ -z "${3:-}" ] || eval "$3" 2>&1 | sed 's/^/        | /'; fi; }
. "$V/outils/lib.sh"   # couche OS du clone : starttime, mtime, vieillir, CWD_SUPPORTE…
echo "OS : $CONTINUUM_OS"
# Faux harnais vivant (détaché). Sous Windows, les harnais sont des process natifs : on rend le PID
# Windows du sleep, une fois l'exec fait (avant, /proc/<pid>/winpid est celui du bash forké).
if [ "$CONTINUUM_OS" = windows ]; then
  pid_windows() { local i; for i in $(seq 50); do case $(cat "/proc/$1/exename" 2>/dev/null) in *sleep*|*fauxharnais*) break ;; esac; sleep 0.1; done; cat "/proc/$1/winpid"; }
  harnais() { sleep 3600 >/dev/null 2>&1 & pid_windows $!; }
  tuer_pids() { local p; for p in "$@"; do taskkill //F //PID "$p" >/dev/null 2>&1; done; }
else
  harnais() { sleep 3600 >/dev/null 2>&1 & echo $!; }
  tuer_pids() { kill "$@" 2>/dev/null; }
fi
tuer() { tuer_pids "$@"; local p i; for p in "$@"; do for i in $(seq 50); do [ -n "$(starttime "$p")" ] || break; sleep 0.1; done; done; }
saute() { echo "  --  $1 (non pris en charge sous $CONTINUUM_OS)"; }
agent() { local p=$1; shift; CONTINUUM_PID=$p bash "$V/outils/session.sh" "$@"; }
dossier() { CONTINUUM_PID=$1 bash "$V/outils/session.sh" moi; }
nb() { find "$S/$1" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' '; }   # wc BSD : espaces en tête
compte() { grep -c -- "$1" "$2" 2>/dev/null || true; }
PIDS=()
trap 'tuer_pids "${PIDS[@]}"; rm -rf "$(dirname "$V")"' EXIT

echo "T1 — deux ouvertures simultanées"
A=$(harnais); B=$(harnais); PIDS+=("$A" "$B")
agent "$A" ouvrir claude >/dev/null & agent "$B" ouvrir pi >/dev/null & wait
verifie "2 dossiers dans open/" '[ "$(nb open)" = 2 ]'
verifie "B voit A vivant" 'agent "$B" etat | grep -q "claude-p$A.*vivant"'
verifie "aucun dossier de création résiduel" '[ -z "$(ls -A "$S" | grep "^\.creation")" ]'

echo "T2 — orphelin mort clos automatiquement"
IDA=$(dossier "$A"); tuer "$A"
C=$(harnais); PIDS+=("$C")
sortie=$(agent "$C" ouvrir claude); grep -q "clos (orphelin) : $IDA" <<< "$sortie"; r=$?
verifie "C annonce la clôture de A" '[ $r = 0 ]'
verifie "A est dans closed/ avec la note" 'grep -q "harnais mort" "$S/closed/$IDA/SESSION.md"'
verifie "B (vivant) n a pas été touché" '[ -d "$S/open/$(dossier "$B")" ]'

echo "T7 — même process, nouvelle conversation (/clear, /new)"
IDB=$(dossier "$B")   # même minute : l'id reçoit un suffixe -2
agent "$B" ouvrir pi >/dev/null
verifie "ancienne conversation de B close" 'grep -q "même process" "$S/closed/$IDB/SESSION.md"'
verifie "B a un nouveau dossier ouvert" '[ -n "$(dossier "$B")" ] && [ "$(dossier "$B")" != "$IDB" ]'

echo "T3 — 12 clôtures simultanées + fusion"
tuer "$B" "$C"
avant=$(sed -n '/^## Historique/,$p' "$V/BASE.md" | grep '^\*\*\[' | sort | head -1)   # plus ancienne entrée existante (date de début)
N=12; AG=()
for i in $(seq 1 $N); do p=$(harnais); PIDS+=("$p"); AG+=("$p"); agent "$p" ouvrir claude >/dev/null; done
for i in $(seq 1 $N); do
  f=$S/open/$(dossier "${AG[$((i-1))]}")/SESSION.md
  echo "- entrée de journal $i" >> "$f"
  titre=Retour; [ $((i % 2)) = 1 ] && titre=Observations   # ancien nom de section toujours accepté
  printf '\n## Pour BASE\n\nJETON-BASE-%s fait ceci.\nSur deux lignes.\n\n## %s\n\n**[t]** [incident] — JETON-OBS-%s\n\n## STATUT +\n\n| Point | Ouvert depuis | État |\n|---|---|---|\n| JETON-STATUT-%s | 2026-09-23 | ouvert |\n' $i $titre $i $i >> "$f"
  [ $i -le 7 ] && printf '\n## Faits durables\n\nJETON-FAIT-%s\n' $i >> "$f"
  [ $i = 1 ] && printf '\n## Apprises\n\n**JETON-PROP-1** — directive apprise de test.\n' >> "$f"
done
for p in "${AG[@]}"; do agent "$p" clore >/dev/null 2>&1 & done; wait
CONTINUUM_PID=$$ bash "$V/outils/consolide.sh" >/dev/null   # rattrape un éventuel reliquat
verifie "open/ et closed/ vides" '[ "$(nb open)" = 0 ] && [ "$(nb closed)" = 0 ]'
tout=$(cat "$V/BASE.md" "$V"/_archive/*.md)
for i in $(seq 1 $N); do
  [ "$(grep -c "JETON-BASE-$i " <<< "$tout")" = 1 ] || { echo "    JETON-BASE-$i : $(grep -c "JETON-BASE-$i " <<< "$tout")"; manque=1; }
done
verifie "chaque entrée BASE exactement une fois (BASE + archive)" '[ -z "${manque:-}" ]'
verifie "Historique plafonné à 5" '[ "$(sed -n "/^## Historique/,\$p" "$V/BASE.md" | grep -c "^\*\*\[")" = 5 ]'
verifie "Décidé plafonné à 5" '[ "$(sed -n "/^## Décidé/,/^## Historique/p" "$V/BASE.md" | grep -c "^\*\*\[")" = 5 ]'
verifie "placeholder « vide » retiré de Décidé" '! grep -q "première clôture à venir" "$V/BASE.md"'
verifie "ancienne entrée archivée verbatim" 'grep -qxF -- "$avant" <(cat "$V"/_archive/*.md)'
verifie "entrée orpheline de A présente" '[ "$(grep -c "$IDA\*\* — Clos sans synthèse" <<< "$tout")" = 1 ]'
ob=0; st=0; for i in $(seq 1 $N); do [ "$(compte "JETON-OBS-$i\$" "$V/OBSERVATIONS.md")" = 1 ] || ob=1; [ "$(compte "JETON-STATUT-$i " "$V/STATUT.md")" = 1 ] || st=1; done
verifie "observations : chacune exactement une fois" '[ $ob = 0 ]'
verifie "STATUT : chaque ligne exactement une fois" '[ $st = 0 ]'
verifie "STATUT : en-tête du tableau jamais recopié" '[ "$(grep -c "^|---" "$V/STATUT.md")" = "$(git -C "$SRC" show HEAD:./STATUT.md | grep -c "^|---")" ]'
verifie "directive apprise insérée dans §Actives › Apprises (automatique)" 'awk "/^### Apprises \(automatique\)/{p=1;next} p&&/^##/{exit} p&&/JETON-PROP-1/{f=1} END{exit !f}" "$V/DIRECTIVES.md"'
verifie "aucune ligne « fin: » recopiée dans BASE, DIRECTIVES ou l archive" '! grep -q "^fin: " "$V/BASE.md" "$V/DIRECTIVES.md" "$V"/_archive/*.md'
verifie "sealed/ contient les 12 + A + 2 conversations de B" '[ "$(nb sealed)" -ge 15 ]'
verifie "verrou rendu" '[ ! -d "$V/.lock" ]'
verifie "fichiers communs committés" '[ -z "$(git -C "$V" status --porcelain -- BASE.md OBSERVATIONS.md STATUT.md DIRECTIVES.md _archive sessions/sealed sessions/closed)" ]'
verifie "au moins un commit « Fusion »" 'git -C "$V" log --oneline | grep -q "Fusion :"'

echo "T4 — verrous abandonnés, expirés, tenus"
prendre_faux() { mkdir "$V/.lock"; printf 'empreinte: %s\nexpire: %s\nlibelle: test\n' "$1" "$2" > "$V/.lock/owner"; }
futur=$(( $(date +%s) + 600 )); passe=$(( $(date +%s) - 10 ))
m=$(harnais); mort_emp=$(CONTINUUM_PID=$m bash -c ". $V/outils/lib.sh; empreinte $m"); tuer "$m"
prendre_faux "$mort_emp" "$futur"
verifie "détenteur mort → verrou cassé, fusion faite" 'CONTINUUM_PID=$$ bash "$V/outils/consolide.sh" | grep -q "Rien à fusionner"'
verifie "casse tracée dans verrous.log" 'grep -q "cassé par" "$S/verrous.log"'
prendre_faux "autre-machine x 1 1" "$futur"
verifie "autre machine non expiré → occupé" 'CONTINUUM_VERROU_ATTENTE=2 bash "$V/outils/consolide.sh" | grep -q "Verrou occupé"'
rm -rf "$V/.lock"; prendre_faux "autre-machine x 1 1" "$passe"
verifie "autre machine expiré → cassé" 'bash "$V/outils/consolide.sh" | grep -q "Rien à fusionner"'
v=$(harnais); PIDS+=("$v"); agent "$v" verrou prendre >/dev/null
verifie "tenu par un vivant → occupé" 'CONTINUUM_VERROU_ATTENTE=2 bash "$V/outils/consolide.sh" | grep -q "Verrou occupé"'
verifie "seul le détenteur peut rendre" '! agent "$$" verrou rendre 2>/dev/null && agent "$v" verrou rendre | grep -q rendu'
for i in $(seq 1 8); do CONTINUUM_PID=$$ bash "$V/outils/consolide.sh" >/dev/null & done; wait
verifie "8 fusions concurrentes → aucun verrou résiduel" '[ ! -d "$V/.lock" ]'

echo "T6 — hook pre-commit sur projet déclaré"
git -C "$V" config core.hooksPath outils/hooks
D=$(harnais); E=$(harnais); PIDS+=("$D" "$E")
agent "$D" ouvrir claude >/dev/null; agent "$E" ouvrir pi >/dev/null
agent "$D" travail 01_Exemple
echo test >> "$V/01_Exemple/CLAUDE.md"; git -C "$V" add 01_Exemple/CLAUDE.md
verifie "E refusé sur 01_Exemple déclaré par D" '! CONTINUUM_PID=$E git -C "$V" commit -q -m e 2>/dev/null'
verifie "D autorisé sur son propre projet" 'CONTINUUM_PID=$D git -C "$V" commit -q -m d'
echo test2 >> "$V/01_Exemple/CLAUDE.md"; git -C "$V" add 01_Exemple/CLAUDE.md
verifie "E autorisé avec --no-verify" 'CONTINUUM_PID=$E git -C "$V" commit -q --no-verify -m e2'
echo test3 >> "$V/01_Exemple/CLAUDE.md"; git -C "$V" add 01_Exemple/CLAUDE.md; tuer "$D"
verifie "D mort → E autorisé" 'CONTINUUM_PID=$E git -C "$V" commit -q -m e3'
echo test4 >> "$V/02_Autre/CLAUDE.md"; git -C "$V" add 02_Autre/CLAUDE.md
verifie "projet non déclaré → autorisé" 'CONTINUUM_PID=$E git -C "$V" commit -q -m e4'

echo "T9 — agent actif sans dossier de session (rituel jamais lancé)"
if [ "$CWD_SUPPORTE" != 1 ]; then saute "dossier de travail d'un autre process illisible"; else
export CONTINUUM_HARNAIS=sleep
F=$(cd "$V/01_Exemple" && harnais); G=$(cd "$V" && harnais); H=$(cd /tmp && harnais); PIDS+=("$F" "$G" "$H")
agent "$G" ouvrir claude >/dev/null
sortie=$(agent "$G" etat)
verifie "F (dans le vault, sans dossier) signalé" 'grep -q "pid $F " <<< "$sortie"'
verifie "G (dans le vault, avec dossier) non signalé" '! grep -q "pid $G " <<< "$sortie"'
verifie "H (hors du vault) ignoré" '! grep -q "pid $H " <<< "$sortie"'
(cd "$V" && CONTINUUM_PID=$G bash outils/session.sh clore >/dev/null)
sortie=$(agent "$F" etat)
verifie "G clos mais harnais encore ouvert : pas signalé comme « sans dossier »" '! sed -n "/SANS dossier/,/^[^ ]/p" <<< "$sortie" | grep -q "pid $G "'
verifie "G listé comme harnais ouvert après clôture" 'grep -q "pid $G .*clos" <<< "$sortie"'
unset CONTINUUM_HARNAIS
fi

echo "T10 — format de date d une entrée BASE (même jour → heure seule)"
verifie "entrée « [AAAA-MM-JJ HH:MM–HH:MM] id »" 'grep -qE "^\*\*\[[0-9-]{10} [0-9:]{5}–[0-9:]{5}\] " "$V/BASE.md"'

echo "T11 — reprises après clôture (suite_de)"
K=$(harnais); PIDS+=("$K")
agent "$K" ouvrir claude >/dev/null; K1=$(dossier "$K")
printf '\n## Pour BASE\n\nJETON-K1 vrai travail.\n' >> "$S/open/$K1/SESSION.md"; agent "$K" clore >/dev/null
agent "$K" ouvrir claude >/dev/null; K2=$(dossier "$K")
verifie "reprise marquée suite_de la session close" 'grep -qx "suite_de: $K1" "$S/open/$K2/SESSION.md"'
echo "- btw : une question, rien d autre" >> "$S/open/$K2/SESSION.md"; agent "$K" clore >/dev/null
verifie "suite sans « Pour BASE » → aucune entrée BASE" '! grep -q "\] $K2\*\*" "$V/BASE.md" "$V"/_archive/*.md'
verifie "journal de la suite conservé dans sealed/" 'grep -q "btw" "$S/sealed/$K2/SESSION.md"'
agent "$K" ouvrir claude >/dev/null; K3=$(dossier "$K")
printf '\n## Pour BASE\n\nJETON-K3 correction de la clôture.\n' >> "$S/open/$K3/SESSION.md"; agent "$K" clore >/dev/null
verifie "suite avec « Pour BASE » → entrée « (suite de … ) »" 'grep -q "\] $K3\*\* — (suite de $K2) JETON-K3" "$V/BASE.md"'
agent "$K" ouvrir claude >/dev/null; K4=$(dossier "$K"); tuer "$K"
L=$(harnais); PIDS+=("$L"); agent "$L" ouvrir claude >/dev/null; agent "$L" clore >/dev/null
verifie "suite orpheline (pane coupé sans reclôture) → aucune entrée BASE" '! grep -q "\] $K4\*\*" "$V/BASE.md" "$V"/_archive/*.md && [ -d "$S/sealed/$K4" ]'
verifie "première session (pas une suite) → pas de suite_de" '! grep -q "^suite_de: ." "$S/sealed/$K1/SESSION.md"'

echo "T12 — plafond par date de début, pas par position ; note « dernière purge » tenue par la fusion"
printf '\n**[2019-01-01 00:00–00:01] tres-ancien** — JETON-ANCIEN placé en dernière position.\n' >> "$V/BASE.md"
M=$(harnais); PIDS+=("$M"); agent "$M" ouvrir claude >/dev/null
printf '\n## Pour BASE\n\nJETON-T12.\n' >> "$S/open/$(dossier "$M")/SESSION.md"; agent "$M" clore >/dev/null
verifie "la plus ancienne par date (dernière du fichier) est archivée" '! grep -q JETON-ANCIEN "$V/BASE.md" && grep -q JETON-ANCIEN "$V"/_archive/*.md'
verifie "Historique trié par date de début" 'sed -n "/^## Historique/,\$p" "$V/BASE.md" | grep -o "^\*\*\[[0-9-]* [0-9:]*" | sort -c'
verifie "note « dernière purge » mise à jour par la fusion" 'grep -q "dernière purge : $(date +%F).*fusion automatique" "$V/BASE.md"'
verifie "Historique toujours à 5" '[ "$(sed -n "/^## Historique/,\$p" "$V/BASE.md" | grep -c "^\*\*\[")" = 5 ]'

echo "T12b — clôture normale sans « Pour BASE » : rien à transmettre, ni entrée BASE ni archive vide"
rm -f "$V/_archive/$(date +%F)_purge.md"
Q=$(harnais); PIDS+=("$Q"); agent "$Q" ouvrir claude >/dev/null; Q1=$(dossier "$Q"); agent "$Q" clore >/dev/null
verifie "aucune entrée BASE pour une session vide close normalement" '! grep -q "\] $Q1\*\*" "$V/BASE.md" && [ -d "$S/sealed/$Q1" ]'
verifie "pas de fichier d archive quand rien ne déborde" '[ ! -e "$V/_archive/$(date +%F)_purge.md" ]'

echo "T13 — en-tête d'ancien format (sans suite_de:) : la fusion ne doit pas planter"
N13=$(harnais); PIDS+=("$N13"); agent "$N13" ouvrir claude >/dev/null; D13=$(dossier "$N13")
grep -v '^suite_de:' "$S/open/$D13/SESSION.md" > "$S/open/$D13/SESSION.tmp" && mv "$S/open/$D13/SESSION.tmp" "$S/open/$D13/SESSION.md"
printf '\n## Pour BASE\n\nJETON-T13.\n' >> "$S/open/$D13/SESSION.md"
agent "$N13" clore >/dev/null 2>&1; r=$?
verifie "clore réussit (code 0)" '[ $r = 0 ]'
verifie "session fusionnée (sealed/) et entrée présente" '[ -d "$S/sealed/$D13" ] && grep -q JETON-T13 "$V/BASE.md"'

echo "T14 — seuil d'observations non consolidées signalé à l'ouverture"
printf '# OBSERVATIONS\n\n**[2026-01-01 00:00]** [incident] — a\n\n**[2026-01-01 00:01]** [incident] — b [proposé → DIRECTIVES.md]\n\n**[2026-01-01 00:02]** [réussite] — c\n\n**[2026-01-01 00:03]** [incident] [écarté : événement] — d\n' > "$V/OBSERVATIONS.md"
O=$(harnais); PIDS+=("$O")
verifie "2 non marquées, seuil 2 → signalé" 'CONTINUUM_SEUIL_OBS=2 agent "$O" ouvrir claude | grep -q "non consolidées : 2 "'
verifie "seuil 3 → rien" '! CONTINUUM_SEUIL_OBS=3 agent "$O" ouvrir claude | grep -q "non consolidées"'
verifie "seuil atteint → aussi signalé par clore, après la fusion" 'CONTINUUM_SEUIL_OBS=2 agent "$O" clore | grep -q "non consolidées : 2 .*à la clôture"'

echo "T15 — harnais mis à jour après son lancement"
# installé au moins 2 s avant le lancement : btime (/proc/stat) est arrondi à la seconde
EXE=""; [ "$CONTINUUM_OS" = windows ] && EXE=.exe
BIN=$(dirname "$V")/bin; mkdir -p "$BIN"; cp "$(command -v sleep)$EXE" "$BIN/fauxharnais$EXE"; sleep 2
if [ "$CONTINUUM_OS" = windows ]; then   # détaché : sinon le wait de T8 l'attendrait
  Q=$("$BIN/fauxharnais" 3600 >/dev/null 2>&1 & pid_windows $!)
else
  Q=$("$BIN/fauxharnais" 3600 >/dev/null 2>&1 & echo $!)
fi
PIDS+=("$Q")
verifie "exécutable inchangé → rien" '! PATH=$BIN:$PATH agent "$Q" ouvrir claude | grep -q "mis à jour après"'
sleep 2; touch "$BIN/fauxharnais$EXE"
verifie "exécutable remplacé après le lancement → signalé" 'PATH=$BIN:$PATH agent "$Q" ouvrir claude | grep -q "mis à jour après son lancement (.*fauxharnais"'

echo "T16 — verrou dont l'owner n'a pas (ou plus) d'empreinte : jamais de plantage"
# état vu par un agent quand le détenteur rend le verrou entre deux lectures d'owner
mkdir "$V/.lock"; echo "libelle: test" > "$V/.lock/owner"
verifie "owner sans empreinte, verrou récent → occupé, sans plantage" 'CONTINUUM_VERROU_ATTENTE=2 CONTINUUM_PID=$$ bash "$V/outils/consolide.sh" 2>&1 | grep -q "Verrou occupé"'
vieillir "$V/.lock" 120
age16=$(( $(date +%s) - $(mtime "$V/.lock") ))
sortie16=$(CONTINUUM_PID=$$ bash "$V/outils/consolide.sh" 2>&1)
verifie "owner sans empreinte, verrou de plus de 60 s → cassé, fusion faite" 'grep -q "Rien à fusionner\|Fusionné" <<< "$sortie16" && [ ! -d "$V/.lock" ]' \
  'echo "âge du verrou avant : $age16 s"; echo "sortie : $sortie16"; ls -la "$V/.lock" "$V/.lock-casse" 2>&1; tail -3 "$S/verrous.log" 2>&1'

echo "T17 — hook dans un projet à dépôt imbriqué (NN_Projet/.git)"
I=$V/07_Imbrique; mkdir "$I"; git -C "$I" init -q
git -C "$I" config user.name test; git -C "$I" config user.email test@local; git -C "$I" config core.hooksPath ../outils/hooks
R=$(harnais); U=$(harnais); PIDS+=("$R" "$U")
agent "$R" ouvrir claude >/dev/null; agent "$U" ouvrir pi >/dev/null; agent "$R" travail 07_Imbrique
echo a > "$I/f"; git -C "$I" add f
verifie "U refusé dans le dépôt imbriqué déclaré par R" '! CONTINUUM_PID=$U git -C "$I" commit -q -m u 2>/dev/null'
verifie "R autorisé dans son propre projet" 'CONTINUUM_PID=$R git -C "$I" commit -q -m r'

echo "T18 — détection du harnais sans CONTINUUM_PID (vrai process parent)"
# « fauxagent » = copie de bash : lance un bash qui cherche son harnais. « ; true » empêche l'exec direct.
cp "$(command -v bash)$EXE" "$BIN/fauxagent$EXE"
det=$(env -u CONTINUUM_PID "$BIN/fauxagent" -c "bash -c '. \"$V/outils/lib.sh\"; nom \"\$(harnais_pid)\"'; true" 2>&1)
verifie "le harnais détecté est le premier parent non-shell (fauxagent)" 'case $det in fauxagent*) true ;; *) false ;; esac' \
  'echo "détecté : [$det]"; env -u CONTINUUM_PID "$BIN/fauxagent" -c "bash -c '"'"'. \"$V/outils/lib.sh\"; echo mon_pid=\$(mon_pid); chaine_parents'"'"'; true"'

echo "T19 — astuce du jour : une différente à chaque ouverture, plus rien liste épuisée"
W=$(harnais); PIDS+=("$W")
avant=$(( $(nb open) + $(nb closed) + $(nb sealed) ))
printf '# ASTUCES\n\n'"$avant"'. ASTUCE-A\n' > "$V/ASTUCES.md"; for i in $(seq 1 $((avant - 1))); do echo "$i. x$i" >> "$V/ASTUCES.md"; done
echo "$((avant + 1)). ASTUCE-B" >> "$V/ASTUCES.md"
s1=$(agent "$W" ouvrir claude); s2=$(agent "$W" ouvrir claude); s3=$(agent "$W" ouvrir claude)
verifie "ouverture n°$((avant + 1)) : astuce $avant" 'grep -q "^Astuce $avant/$((avant + 1)) .*ASTUCE-A$" <<< "$s1"' 'echo "$s1" | tail -3'
verifie "ouverture suivante : astuce suivante" 'grep -q "^Astuce $((avant + 1))/.*ASTUCE-B$" <<< "$s2"' 'echo "$s2" | tail -3'
verifie "liste épuisée : plus d astuce" '! grep -q "^Astuce" <<< "$s3"' 'echo "$s3" | tail -3'

echo "T20 — conversation reprise après redémarrage de la machine (identifiant de conversation)"
# pane d'un autre process lu dans son environnement : Linux seulement (outils/os/*.sh, pane_de)
if [ "$CONTINUUM_OS" != linux ]; then saute "reprise par identifiant de conversation (herdr)"; else
export CONTINUUM_HARNAIS=sleep
# faux herdr : `herdr agent get <pane>` → l'identifiant de conversation de ce pane, lu dans $CONV
CONV=$(dirname "$V")/conversations; : > "$CONV"
cat > "$(dirname "$V")/herdr" <<EOS
#!/usr/bin/env bash
c=\$(sed -n "s/^\$3 //p" "$CONV" | tail -1)
[ -n "\$c" ] && echo "{\"result\":{\"agent\":{\"agent_session\":{\"kind\":\"id\",\"value\":\"\$c\"},\"pane_id\":\"\$3\"}}}"
exit 0
EOS
chmod +x "$(dirname "$V")/herdr"; export CONTINUUM_HERDR=$(dirname "$V")/herdr
conv() { echo "$1 $2" >> "$CONV"; }                          # conv <pane> <id> : conversation en cours dans ce pane
dans_pane() { (cd "$V" && HERDR_PANE_ID=$1 harnais); }       # harnais vivant lancé depuis ce pane
agent_pane() { local p=$1 pane=$2; shift 2; CONTINUUM_PID=$p HERDR_PANE_ID=$pane bash "$V/outils/session.sh" "$@"; }
reboot() { sed -i "s|^empreinte: .*|empreinte: $(uname -n) boot-perime $2 1|" "$1"; }   # empreinte d'un boot passé
# cas 1 — un autre agent ouvre après le redémarrage : la conversation reprise garde son dossier
conv w6:p1 conv-A; P=$(dans_pane w6:p1); PIDS+=("$P")
agent_pane "$P" w6:p1 ouvrir claude >/dev/null; IDP=$(dossier "$P")
verifie "conversation inscrite dans l en-tête" 'grep -qx "conversation: conv-A" "$S/open/$IDP/SESSION.md"'
reboot "$S/open/$IDP/SESSION.md" "$P"; tuer "$P"; P2=$(dans_pane w6:p1); PIDS+=("$P2")   # herdr relance conv-A
Q=$(harnais); PIDS+=("$Q")
sortie=$(agent "$Q" ouvrir pi)
verifie "dossier repris au lieu d être clos" 'grep -q "repris (conversation reprise) : $IDP" <<< "$sortie"'
verifie "le process repris retrouve son dossier" '[ "$(agent_pane "$P2" w6:p1 moi)" = "$IDP" ]'
# cas 2 — même pane, NOUVELLE conversation (pas une reprise) : l'ancien dossier est clos, pas de suite_de
reboot "$S/open/$IDP/SESSION.md" "$P2"; tuer "$P2"; conv w6:p1 conv-B; P3=$(dans_pane w6:p1); PIDS+=("$P3")
sortie=$(agent_pane "$P3" w6:p1 ouvrir claude); IDP3=$(agent_pane "$P3" w6:p1 moi)
verifie "nouvelle conversation dans le même pane : ancien dossier clos « harnais mort »" 'grep -q "clos (orphelin) : $IDP — harnais mort" <<< "$sortie"'
verifie "… et nouvelle session sans suite_de" '[ "$IDP3" != "$IDP" ] && grep -qx "suite_de: " "$S/open/$IDP3/SESSION.md"'
# cas 3 — clos « harnais mort » par un autre agent alors que la conversation revient ensuite : rouvert
X=$(dans_pane w9:p3); PIDS+=("$X"); conv w9:p3 conv-X
agent_pane "$X" w9:p3 ouvrir claude >/dev/null; IDX=$(dossier "$X")
reboot "$S/open/$IDX/SESSION.md" "$X"; tuer "$X"; : > "$CONV.tmp"; grep -v '^w9:p3 ' "$CONV" > "$CONV.tmp"; mv "$CONV.tmp" "$CONV"
agent "$Q" ouvrir pi >/dev/null                                     # conversation pas encore relancée : close
verifie "sans conversation vivante : clos « harnais mort »" 'grep -q "harnais mort" "$S/closed/$IDX/SESSION.md"'
conv w9:p3 conv-X; X2=$(dans_pane w9:p3); PIDS+=("$X2")
verifie "la conversation revenue retrouve son dossier sans relancer le rituel (moi)" '[ "$(agent_pane "$X2" w9:p3 moi)" = "$IDX" ] && [ -d "$S/open/$IDX" ]'
# cas 4 — c'est ma propre conversation qui relance le rituel : dossier conservé, aucun nouveau
reboot "$S/open/$IDX/SESSION.md" "$X2"
sortie=$(agent_pane "$X2" w9:p3 ouvrir claude)
verifie "ma conversation reprise : « Session reprise », même dossier" 'grep -q "Session reprise : $IDX" <<< "$sortie" && [ "$(agent_pane "$X2" w9:p3 moi)" = "$IDX" ]'
verifie "un seul dossier ouvert pour ce pane" '[ "$(grep -lx "pane: w9:p3" "$S"/open/*/SESSION.md | wc -l)" = 1 ]'
# cas 5 — /clear dans le même process : autre conversation → ancien dossier clos, nouvelle session
conv w9:p3 conv-X-clear
sortie=$(agent_pane "$X2" w9:p3 ouvrir claude); IDX2=$(agent_pane "$X2" w9:p3 moi)
verifie "/clear : ancienne conversation close « même process », nouvelle session" 'grep -q "même process" "$S/closed/$IDX/SESSION.md" && [ "$IDX2" != "$IDX" ]'
# cas 6 — rouvert puis clos normalement : jamais rouvert ; après redémarrage, suite_de exact
agent_pane "$X2" w9:p3 clore >/dev/null
reboot "$S/sealed/$IDX2/SESSION.md" "$X2" 2>/dev/null || reboot "$S/closed/$IDX2/SESSION.md" "$X2"
tuer "$X2"; X3=$(dans_pane w9:p3); PIDS+=("$X3")
sortie=$(agent_pane "$X3" w9:p3 ouvrir claude); IDX3=$(agent_pane "$X3" w9:p3 moi)
verifie "clôture normale jamais rouverte" '[ "$IDX3" != "$IDX2" ] && [ ! -d "$S/open/$IDX2" ]'
verifie "conversation reprise après une vraie clôture → suite_de exact" 'grep -qx "suite_de: $IDX2" "$S/open/$IDX3/SESSION.md"'
# cas 7 — un dossier repris puis clos normalement ne se fait pas rouvrir par sa vieille ligne « harnais mort »
verifie "dossier repris (ligne harnais mort ancienne) non rouvert" '[ ! -d "$S/open/$IDX" ]'
# cas 8 — etat : process d'une conversation close reconnu, pas annoncé « sans dossier »
agent_pane "$X3" w9:p3 clore >/dev/null
f=$(ls "$S"/*/"$IDX3"/SESSION.md); reboot "$f" "$X3"
sortie=$(agent "$Q" etat)
verifie "session close reconnue par conversation, pas « sans dossier »" '! sed -n "/SANS dossier/,/^[^ ]/p" <<< "$sortie" | grep -q "pid $X3 " && grep -q "pid $X3 .*session close : $IDX3" <<< "$sortie"'
unset CONTINUUM_HARNAIS CONTINUUM_HERDR
fi

echo "T21 — clôture réécrite (deux « ## Pour BASE ») : seule la dernière va dans BASE"
Z=$(harnais); PIDS+=("$Z"); agent "$Z" ouvrir claude >/dev/null
printf '\n## Pour BASE\n\nJETON-T21-AVANT.\n\n## Pour BASE\n\nJETON-T21-APRES.\n' >> "$S/open/$(dossier "$Z")/SESSION.md"
agent "$Z" clore >/dev/null
verifie "dernière section retenue, la première ignorée" 'grep -q JETON-T21-APRES "$V/BASE.md" && ! grep -q JETON-T21-AVANT "$V/BASE.md"'


echo "T22 — session.sh journal : heure écrite par l'outil, texte intact (accents graves, $, %), avant les sections de clôture"
J=$(harnais); PIDS+=("$J"); agent "$J" ouvrir claude >/dev/null; JD=$S/open/$(dossier "$J")
agent "$J" journal incident 'Utilisateur : « non » — `ls` coûte $HOME à 100% sans %s et C:\tmp' >/dev/null 2>&1
verifie "journal : la ligne est écrite, texte tel quel (accent grave, dollar, pourcent)" 'grep -qF "[incident] — Utilisateur : « non » — \`ls\` coûte \$HOME à 100% sans %s et C:\\tmp" "$JD/SESSION.md"'
verifie "journal : horodatage au format **[AAAA-MM-JJ HH:MM]**" 'grep -qE "^\*\*\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}\]\*\* \[incident\] — " "$JD/SESSION.md"'
printf '\n## Pour BASE\n\n- fait\n' >> "$JD/SESSION.md"
agent "$J" journal fait 'ajoutée après la clôture' >/dev/null 2>&1
verifie "journal : une entrée tardive passe avant « ## Pour BASE » (la fusion ne la recopie pas)" '[ "$(grep -n "ajoutée après la clôture" "$JD/SESSION.md" | cut -d: -f1)" -lt "$(grep -n "^## Pour BASE" "$JD/SESSION.md" | cut -d: -f1)" ]'
verifie "journal sans texte : refusé" '! agent "$J" journal incident >/dev/null 2>&1'

echo "T23 — messagerie : envoi, lecture, accusé de lecture, non lus signalés"
MA=$(harnais); MB=$(harnais); PIDS+=("$MA" "$MB")
agent "$MA" ouvrir claude >/dev/null; agent "$MB" ouvrir pi >/dev/null
IA=$(dossier "$MA"); IB=$(dossier "$MB")
agent "$MA" envoyer "$IB" 'Salut `B` : 100% de $HOME, C:\tmp' >/dev/null 2>&1
verifie "envoyer : le message arrive dans l'inbox du destinataire" '[ "$(find "$S/open/$IB/inbox" -maxdepth 1 -name "*_de-$IA.md" | wc -l | tr -d " ")" = 1 ]'
verifie "envoyer : texte intact et en-tête de" 'grep -qF "Salut \`B\` : 100% de \$HOME, C:\\tmp" "$S/open/$IB"/inbox/*_de-$IA.md && grep -q "^de: .* — $IA$" "$S/open/$IB"/inbox/*_de-$IA.md'
verifie "non lus : le destinataire les voit dans etat" 'agent "$MB" etat | grep -q "Messages non lus : 1"'
verifie "non lus : l'expéditeur n'en a pas" '! agent "$MA" etat | grep -q "Messages non lus"'
sortie=$(agent "$MB" messages 2>&1)
verifie "messages : affiche le contenu" 'grep -qF "Salut" <<< "$sortie" && grep -q "$IA" <<< "$sortie"'
verifie "messages : le fichier passe dans inbox/lu/, jamais supprimé" '[ "$(find "$S/open/$IB/inbox/lu" -name "*_de-$IA.md" | wc -l | tr -d " ")" = 1 ] && [ "$(find "$S/open/$IB/inbox" -maxdepth 1 -name "*_de-$IA.md" | wc -l | tr -d " ")" = 0 ]'
verifie "accusé : l'expéditeur reçoit un accusé qui nomme le message lu" '[ "$(find "$S/open/$IA/inbox" -maxdepth 1 -name "*_accuse-de-$IB.md" | wc -l | tr -d " ")" = 1 ] && grep -q "^accuse: .*_de-$IA.md$" "$S/open/$IA"/inbox/*_accuse-de-$IB.md'
agent "$MA" messages >/dev/null 2>&1
verifie "accusé : lire un accusé n'en déclenche pas un autre (pas de boucle)" '[ "$(find "$S/open/$IB/inbox" -maxdepth 1 -name "*_accuse-*" | wc -l | tr -d " ")" = 0 ]'
tuer "$MB"
verifie "envoyer vers un dossier absent : refusé, message gardé chez l'expéditeur" '! agent "$MA" envoyer "2026-01-01_00-00_pi-p1" "perdu" >/dev/null 2>&1 && ls "$S/open/$IA"/*_non-livre-* >/dev/null 2>&1'

echo "T24 — la reprise (clôture puis rouverture, ou /clear) reporte le projet où la session précédente travaillait"
R=$(harnais); PIDS+=("$R")
agent "$R" ouvrir claude >/dev/null; R1=$(dossier "$R"); agent "$R" travail 01_Exemple >/dev/null
agent "$R" clore >/dev/null
sortie=$(agent "$R" ouvrir claude 2>&1); R2=$(dossier "$R")
verifie "après clôture : la reprise annonce le projet de la session précédente" 'grep -q "travaillait sur : 01_Exemple" <<< "$sortie"'
verifie "après clôture : la déclaration est reportée dans le nouveau dossier" 'grep -qx "travaille_sur: 01_Exemple" "$S/open/$R2/SESSION.md"'
agent "$R" travail 02_Autre >/dev/null
sortie=$(agent "$R" ouvrir claude 2>&1); R3=$(dossier "$R")
verifie "/clear (sans clôture) : les projets sont reportés" 'grep -qx "travaille_sur: 01_Exemple" "$S/open/$R3/SESSION.md" && grep -qx "travaille_sur: 02_Autre" "$S/open/$R3/SESSION.md" && grep -q "travaillait sur : 01_Exemple 02_Autre" <<< "$sortie"'
verifie "une déclaration reportée n'est pas dupliquée" '[ "$(grep -c "^travaille_sur: 01_Exemple$" "$S/open/$R3/SESSION.md")" = 1 ]'
R4P=$(harnais); PIDS+=("$R4P"); agent "$R4P" ouvrir claude >/dev/null
verifie "première session : rien à reporter" '! grep -q "^travaille_sur:" "$S/open/$(dossier "$R4P")/SESSION.md"'

echo "T25 — deux ouvrir simultanés sur le même dossier périmé : aucun ne meurt, un seul le clôt"
tuer "$R4P"
V1=$(harnais); V2=$(harnais); PIDS+=("$V1" "$V2")
agent "$V1" ouvrir claude >/dev/null 2>&1; IDV=$(dossier "$V1"); tuer "$V1"
sA=$(mktemp); sB=$(mktemp)
agent "$V2" ouvrir pi > "$sA" 2>&1 & W2=$(harnais); PIDS+=("$W2"); agent "$W2" ouvrir pi > "$sB" 2>&1 & wait
verifie "les deux ouvrir ont fini et ouvert leur session" 'grep -q "Session ouverte" "$sA" && grep -q "Session ouverte" "$sB"'
verifie "dossier périmé clos une seule fois, note unique" '[ "$(grep -c "Clos a posteriori" "$S/closed/$IDV/SESSION.md" 2>/dev/null || cat "$S/sealed/$IDV/SESSION.md" | grep -c "Clos a posteriori")" = 1 ]'
rm -f "$sA" "$sB"

echo "T26 — dossier sans SESSION.md : signalé, pas pris pour une session"
mkdir -p "$S/open/2026-01-01_00-00_reste"
verifie "etat dit « sans SESSION.md » au lieu de planter" 'agent "$V2" etat | grep -q "2026-01-01_00-00_reste.*dossier sans SESSION.md"'
rmdir "$S/open/2026-01-01_00-00_reste"

echo "T27 — process issu d'un fork de conversation (Claude Code en arrière-plan) : signalé, jamais silencieux"
if [ ! -r /proc/self/cmdline ]; then saute "ligne de commande d'un autre process illisible"; else
PM=$(harnais); PIDS+=("$PM")
CONV_MERE=aaaaaaaa-1111-2222-3333-444444444444
agent "$PM" ouvrir claude >/dev/null 2>&1
IDM=$(dossier "$PM"); f=$S/open/$IDM/SESSION.md
sed "s|^conversation: .*|conversation: $CONV_MERE|" "$f" > "$f.tmp" && mv "$f.tmp" "$f"   # hors herdr/cmux le rituel n'écrit pas d'identifiant : on le pose
# un seul process (pas de shell + sleep : l'enfant resterait orphelin) dont la ligne de commande est celle d'un fork
FF=$(mktemp -u); mkfifo "$FF"   # le read attend sur un tube ouvert en lecture-écriture : il ne rend jamais la main (stdin d'un job d'arrière-plan = /dev/null, EOF aussitôt)
bash -c 'read -t 3600 <> "$1"' _ "$FF" --fork-session --resume "/home/x/.claude/projects/p/$CONV_MERE.jsonl" >/dev/null 2>&1 &
PF=$!; PIDS+=("$PF"); sleep 0.3
sortie=$(agent "$PF" ouvrir claude 2>&1)
verifie "ouvrir dit que le process est un fork et nomme le dossier de la conversation d'origine" 'grep -q "fork de la conversation" <<< "$sortie" && grep -q "$IDM" <<< "$sortie"'
verifie "le fork reçoit quand même son propre dossier" 'grep -q "Session ouverte :" <<< "$sortie"'
sortie2=$(agent "$PM" ouvrir claude 2>&1)
tuer "$PF"; rm -f "$FF"
verifie "un process normal n'est pas signalé comme fork" '! grep -q "fork de la conversation" <<< "$sortie2"'
fi

echo "T28 — détection de l'environnement : OS, Termux, multiplexeur (panes)"
mx() { (unset HC_TERMINAL_ID HC_SOCKET HERDR_PANE_ID TMUX_PANE CMUX_SURFACE_ID ZELLIJ_PANE_ID STY; env "$@" bash -c '. "$0/outils/lib.sh"; . "$0/outils/env.sh"; multiplexeur_courant' "$V"); }
verifie "aucun multiplexeur : « aucun »" '[ "$(mx)" = aucun ]'
verifie "tmux reconnu, avec son pane" '[ "$(mx TMUX_PANE=%7)" = "tmux %7" ]'
verifie "zellij reconnu" '[ "$(mx ZELLIJ_PANE_ID=4)" = "zellij 4" ]'
verifie "screen reconnu" '[ "$(mx STY=123.pts-0.h)" = "screen 123.pts-0.h" ]'
verifie "cmux reconnu" '[ "$(mx CMUX_SURFACE_ID=abc-def)" = "cmux abc-def" ]'
verifie "Herdr Core reconnu" '[ "$(mx HC_TERMINAL_ID=t7)" = "herdr-core t7" ]'
verifie "herdr prioritaire sur tmux (tmux lancé dans un pane herdr)" '[ "$(mx HERDR_PANE_ID=w1:p2 TMUX_PANE=%7)" = "herdr w1:p2" ]'
TX=$(harnais); PIDS+=("$TX")
sortie=$(TMUX_PANE=%5 CONTINUUM_PID=$TX bash "$V/outils/session.sh" ouvrir claude 2>&1)
verifie "ouvrir annonce l'environnement détecté" 'grep -q "^Environnement : .*panes : tmux (%5)" <<< "$sortie"'
verifie "l'en-tête de session porte l'environnement et le pane" 'f=$(grep -l "^pane: %5$" "$S"/open/*/SESSION.md) && grep -q "^environnement: .*panes : tmux (%5)" "$f"'
verifie "session.sh env : rapport complet" 'agent "$J" env | grep -q "^Système " && agent "$J" env | grep -q "^Panes "'
if [ "$(uname -s)" != Linux ] || [ "$(uname -o 2>/dev/null)" = Android ]; then saute "détection Termux testée depuis un Linux ordinaire"; else
os() { (unset TERMUX_VERSION PREFIX CONTINUUM_FORCE_OS; env "$@" bash -c '. "$0/outils/lib.sh"; echo $CONTINUUM_OS' "$V"); }
verifie "Linux ordinaire : couche linux" '[ "$(os)" = linux ]'
verifie "TERMUX_VERSION → couche android" '[ "$(os TERMUX_VERSION=0.118)" = android ]'
verifie "PREFIX de Termux → couche android" '[ "$(os PREFIX=/data/data/com.termux/files/usr)" = android ]'
verifie "env nomme Termux et avertit d'un dossier dans le stockage partagé" 'r=$(unset CONTINUUM_FORCE_OS; TERMUX_VERSION=1 CONTINUUM_FORCE_OS=android bash -c ". \"$V/outils/lib.sh\"; . \"$V/outils/env.sh\"; RACINE=/storage/emulated/0/Continuum; environnement_detail"); grep -q "^Système .*: termux" <<< "$r" && grep -q "stockage partagé" <<< "$r" && grep -q "wake-lock" <<< "$r"'

echo "T29 — couche Android (Termux), jouée sur ce Linux : /proc direct, sans ps ni pgrep ni /proc/stat"
export CONTINUUM_FORCE_OS=android CONTINUUM_HARNAIS=sleep
verifie "boot_id lisible" '[ -n "$(bash -c ". \"$V/outils/lib.sh\"; boot_id")" ]'
AN1=$(harnais); AN2=$(harnais); PIDS+=("$AN1" "$AN2")
agent "$AN1" ouvrir claude >/dev/null 2>&1; agent "$AN2" ouvrir pi >/dev/null 2>&1
verifie "android : deux agents vivants se voient" 'agent "$AN1" etat | grep -q "pi-p$AN2.*vivant"'
verifie "android : chaîne des parents lue dans /proc (le shell de test est un ancêtre de bash)" 'bash -c ". \"$V/outils/lib.sh\"; chaine_parents" | grep -q "^[0-9][0-9]* "'
verifie "android : pids_nommes retrouve un process par son nom exact (alternation)" 'bash -c ". \"$V/outils/lib.sh\"; pids_nommes \"foo|sleep\"" | grep -qx "$AN1"'
verifie "android : pids_nommes n'accepte que le nom exact" '! bash -c ". \"$V/outils/lib.sh\"; pids_nommes \"slee\"" | grep -qx "$AN1"'
verifie "android : maj_harnais rend « binaire|ctime|début » sans /proc/stat" 'bash -c ". \"$V/outils/lib.sh\"; maj_harnais $AN1" | grep -qE "^/.*\|[0-9]+\|[0-9]+$"'
IDAN=$(dossier "$AN1"); tuer "$AN1"
agent "$AN2" ouvrir pi >/dev/null 2>&1
verifie "android : agent tué → dossier clos « harnais mort »" 'grep -q "harnais mort" "$S/closed/$IDAN/SESSION.md" || grep -q "harnais mort" "$S/sealed/$IDAN/SESSION.md"'
unset CONTINUUM_FORCE_OS CONTINUUM_HARNAIS
fi

echo "T30 — pane_de : herdr, tmux, cmux, zellij, screen lus dans l'environnement d'un process"
if [ ! -r /proc/self/environ ]; then saute "environnement d'un autre process illisible"; else
pane_pour() { local p; p=$(env -u HERDR_PANE_ID -u TMUX_PANE -u CMUX_SURFACE_ID -u ZELLIJ_PANE_ID -u STY "$@" sleep 3600 >/dev/null 2>&1 & echo $!); PIDS+=("$p"); sleep 0.3; bash -c '. "$0/outils/lib.sh"; pane_de "$1"' "$V" "$p"; }
verifie "tmux : id brut" '[ "$(pane_pour TMUX_PANE=%9)" = %9 ]'
verifie "zellij : zellij:<n>" '[ "$(pane_pour ZELLIJ_PANE_ID=2)" = zellij:2 ]'
verifie "cmux : cmux:<surface>" '[ "$(pane_pour CMUX_SURFACE_ID=u-1)" = cmux:u-1 ]'
verifie "screen : screen:<session>" '[ "$(pane_pour STY=5.pts-1.h)" = screen:5.pts-1.h ]'
verifie "aucun : vide" '[ -z "$(pane_pour)" ]'
fi

echo "T31 — rattrapage 2026-12-22 : fusion sans fin:, journal en crochets, travail en en-tête, puces, budget, garde de projet"
mkdir -p "$S/closed/2020-01-01_00-00_claude-p0"
printf '# Session x\n\ndebut: 2020-01-01 00:00\nharnais: claude\nmodele: \npane: aucun\nenvironnement: linux\nempreinte: x\nconversation: \nsuite_de: \n\n## Journal\n\nclos sans section Fin ni champ fin\n' > "$S/closed/2020-01-01_00-00_claude-p0/SESSION.md"
CONTINUUM_PID=$$ bash "$V/outils/consolide.sh" >/dev/null 2>&1; r=$?
verifie "fusion : un dossier clos sans fin: ne bloque plus (code 0, scellé)" '[ $r = 0 ] && [ -d "$S/sealed/2020-01-01_00-00_claude-p0" ]'
K31=$(harnais); PIDS+=("$K31"); agent "$K31" ouvrir claude >/dev/null; K31D=$S/open/$(dossier "$K31")
agent "$K31" journal '[incident]' 'double crochet' >/dev/null
verifie "journal : type passé entre crochets écrit une seule fois" 'grep -q "\[incident\] — double crochet" "$K31D/SESSION.md" && ! grep -q "\[\[incident\]\]" "$K31D/SESSION.md"'
printf '\n## Apprises\n\n- **JETON-T31** — règle.\n' >> "$K31D/SESSION.md"
agent "$K31" travail 01_T31 >/dev/null
verifie "travail : la déclaration précède la première section" '[ "$(grep -n -m1 "^travaille_sur: 01_T31$" "$K31D/SESSION.md" | cut -d: -f1)" -lt "$(grep -n -m1 "^## " "$K31D/SESSION.md" | cut -d: -f1)" ]'
agent "$K31" clore >/dev/null
verifie "fusion : la déclaration n est pas recopiée dans DIRECTIVES" 'grep -q JETON-T31 "$V/DIRECTIVES.md" && ! grep -q "travaille_sur: 01_T31" "$V/DIRECTIVES.md"'
printf '# OBSERVATIONS\n\n**[2026-01-01 00:00]** [incident] — a\n- **[2026-01-01 00:01]** [leçon] — b\n- **[2026-01-01 00:02]** [leçon] [gradué] — c\n' > "$V/OBSERVATIONS.md"
L31=$(harnais); PIDS+=("$L31")
verifie "seuil : les observations en puce comptent" 'CONTINUUM_SEUIL_OBS=2 agent "$L31" ouvrir claude | grep -q "non consolidées : 2 "'
verifie "démarrage au-delà du budget → signalé" 'CONTINUUM_BUDGET_DEMARRAGE=1024 agent "$L31" ouvrir claude | grep -q "^Démarrage : .* (budget 1 Ko)"'
verifie "démarrage sous le budget → rien" '! CONTINUUM_BUDGET_DEMARRAGE=99999999 agent "$L31" ouvrir claude | grep -q "^Démarrage :"'
G31=$V/007_Garde; mkdir -p "$G31/outils"
printf '#!/usr/bin/env bash\nread -r f\ncase $f in *.interdit) echo refuse >&2; exit 1;; esac\n' > "$G31/outils/garde-commit.sh"; chmod +x "$G31/outils/garde-commit.sh"
echo x > "$G31/a.interdit"; git -C "$V" add "$G31/a.interdit"
verifie "pre-commit : garde propre au projet 007_Garde refusée" '! git -C "$V" commit -q -m g 2>/dev/null'
verifie "pre-commit : projet à 3 chiffres reconnu, --no-verify passe" 'git -C "$V" commit -q --no-verify -m g2'

echo "T8 — 50 ajouts concurrents en >> (lignes de 1000 caractères)"
# 1000 : sous macOS, bash 3.2 écrit une ligne par morceaux de 1024 octets — au-delà, deux ajouts concurrents peuvent
# se couper (CI 2026-09-23 : à 3000 puis 1500, un morceau d'exactement 1024 octets déplacé dans une autre ligne).
# Sous Windows (MSYS), O_APPEND n'est pas atomique entre process : 2 lignes sur 50 entremêlées en CI
# (2026-09-23). Continuum n'en dépend pas : chaque agent n'ajoute qu'à son propre journal, les
# fichiers communs ne s'écrivent que sous verrou. Limite documentée (protocols/installation.md).
if [ "$CONTINUUM_OS" = windows ]; then saute "ajouts concurrents dans un même fichier non atomiques"; else
f=$V/ajouts.txt
for i in $(seq 1 50); do ( printf "L%02d:%s\n" $i "$(head -c 1000 /dev/zero | tr '\0' x)" >> "$f" ) & done; wait
# awk et pas grep x{1000} : le grep BSD (macOS) plafonne les répétitions à 255
intactes() { awk 'length($0) == 1004 && /^L[0-9][0-9]:x+$/' "$f" | wc -l | tr -d ' '; }
verifie "50 lignes, toutes intactes" '[ "$(wc -l < "$f")" -eq 50 ] && [ "$(intactes)" = 50 ]' \
  'echo "lignes : $(wc -l < "$f"), intactes : $(intactes)"; echo "longueurs (nb × longueur) :"; awk "{print length}" "$f" | sort -n | uniq -c | head -8'
fi

if command -v python3 >/dev/null && command -v timeout >/dev/null; then
echo "T32 — pane-lancer : démarré (0), écran bloquant signalé (3), lancement refusé (2)"
FC=$V/.fauxcmux; printf '#!/usr/bin/env bash\ncase $1 in new-split) [ -n "${FAUX_REFUS:-}" ] && { echo refus; exit 1; }; echo "OK surface:42 pane:1 workspace:1";; read-screen) cat "$FAUX_ECRAN";; esac\n' > "$FC"; chmod +x "$FC"
printf 'Claude Code\n> consigne\n' > "$V/.ecran-ok"; printf 'Do you trust the files in this folder?\nEnter to confirm\n' > "$V/.ecran-bloque"
pl() { CMUX_BIN=$FC PANE_LANCER_DELAI=0 FAUX_ECRAN=$1 bash "$V/outils/pane-lancer.sh" x; }
verifie "démarré → code 0 et commande d'attente" 'o=$(pl "$V/.ecran-ok"); [ $? = 0 ] && grep -q "attendre-agent.sh surface:42" <<< "$o"'
verifie "écran de confiance → code 3, BLOQUÉ" 'o=$(pl "$V/.ecran-bloque"); [ $? = 3 ] && grep -q "BLOQUÉ" <<< "$o"'
verifie "cmux refuse → code 2" 'FAUX_REFUS=1 pl "$V/.ecran-ok" >/dev/null 2>&1; [ $? = 2 ]'

mkdir -p "$V/.fauxherdr"
cat > "$V/.fauxherdr/hc" <<'EOF'
#!/usr/bin/env bash
case $1 in
  get) printf '{"labels":{%s}}\n' "${FAUX_LABEL:-}" ;;
  run) [[ " $* " == *' --label herdr.space=essai '* ]] || exit 1
       echo '{"address":"t42"}' ;;
  read) cat "$FAUX_ECRAN" ;;
  wait) printf '%s\n' "$FAUX_ATTENTE" ;;
  send|kill|rm) echo "$*" ;;
esac
EOF
cat > "$V/.fauxherdr/herdr-app" <<'EOF'
#!/usr/bin/env bash
if [ -n "${FAUX_APP:-}" ]; then printf '%s\n' "$FAUX_APP"; else echo '{"spaces":[]}'; fi
EOF
chmod +x "$V/.fauxherdr/"{hc,herdr-app}
FAUX_LABEL='"herdr.space":"essai"'
ph() { PATH="$V/.fauxherdr:$PATH" HC_TERMINAL_ID=t1 PANE_LANCER_DELAI=0 FAUX_LABEL=$FAUX_LABEL FAUX_ECRAN=$1 bash "$V/outils/pane-lancer.sh" x; }
verifie "herdr visible → même commande d’attente" 'o=$(ph "$V/.ecran-ok"); [ $? = 0 ] && grep -q "attendre-agent.sh t42" <<< "$o"'
verifie "herdr bloqué → code 3" 'ph "$V/.ecran-bloque" >/dev/null; [ $? = 3 ]'
FAUX_APP_PRESENT='{"spaces":[{"id":"essai","tabs":[{"terminals":[{"terminal":"t1"}]}]}]}'
verifie "herdr sans label retrouve son espace dans l’app" 'FAUX_LABEL="" FAUX_APP=$FAUX_APP_PRESENT ph "$V/.ecran-ok" >/dev/null'
verifie "herdr sans espace → code 2" 'FAUX_LABEL="" ph "$V/.ecran-ok" >/dev/null 2>&1; [ $? = 2 ]'
verifie "herdr écran illisible → code 2, aucune annonce de démarrage" 'o=$(ph "$V/.introuvable" 2>&1); [ $? = 2 ] && ! grep -q "Démarré" <<< "$o"'
verifie "cmux écran illisible → code 2" 'pl "$V/.introuvable" >/dev/null 2>&1; [ $? = 2 ]'
verifie "attente herdr terminée → code 0" 'PATH="$V/.fauxherdr:$PATH" FAUX_ATTENTE=\{\"ended\":true\} bash "$V/outils/attendre-agent.sh" t42 2'
verifie "attente herdr expirée → code 124" 'PATH="$V/.fauxherdr:$PATH" FAUX_ATTENTE=\{\"reason\":\"timeout\"\} bash "$V/outils/attendre-agent.sh" t42 2; [ $? = 124 ]'
verifie "consigne envoyée au terminal herdr explicite" 'PATH="$V/.fauxherdr:$PATH" bash "$V/outils/pane.sh" envoyer t42 "deux mots" | grep -qx "send t42 deux mots"'
else saute "les commandes de pane nécessitent Python 3 et GNU timeout"; fi

echo
echo "Résultat : $ok OK, $ko KO"
exit $ko
