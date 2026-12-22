# Protocole — Environnement : téléphone (Termux) et panes

> Pas chargé par défaut. Déclencheur (`AGENTS.md` §0) : la ligne `Environnement : …` affichée par `session.sh ouvrir` montre **termux** ou **android**, ou un **multiplexeur** (herdr, tmux, cmux, zellij, screen) ; ou l'agent s'apprête à lancer un travail parallèle. Détail à tout moment : `bash outils/session.sh env`.

Continuum ne devine pas l'environnement de mémoire : `outils/env.sh` le lit (variables d'environnement du shell, `uname`, commandes présentes) et `outils/lib.sh` choisit la couche OS (`outils/os/<linux|macos|windows|android>.sh`). L'agent adapte sa conduite ; les scripts, eux, ne font que des gestes mécaniques.

## Termux (Android)

**Ce qui est détecté** : `TERMUX_VERSION`, `PREFIX` en `…/com.termux/…`, `uname -o` = Android, ou un noyau « android » (proot-distro sur un téléphone : traité comme Android, remarque en plus). La couche `android.sh` lit tout dans `/proc/<pid>/` (le `ps`/`pgrep` d'Android sont limités, `/proc/stat` est illisible depuis Android 8) ; elle ne voit que les process du même utilisateur — c'est suffisant, tous les agents lancés dans Termux le partagent.

**Mise en place** (une fois) : `pkg install git coreutils findutils gawk grep sed procps util-linux` ; `tmux` si l'on veut des panes ; `termux-api` (+ l'appli Termux:API) pour les notifications. Mettre ce dossier dans `~` (le dossier personnel de Termux), **jamais** dans le stockage partagé (`~/storage`, `/sdcard`) : pas de droit d'exécution, pas de liens, verrous et `git` peu fiables — `session.sh env` avertit si c'est le cas.

**Conduite à tenir**
- **Android tue les applications en arrière-plan** (et, depuis Android 12, les process fils de Termux qui consomment trop). `termux-wake-lock` (ou la notification de Termux « Acquire wakelock ») garde le processeur éveillé ; sans cela, une longue tâche s'arrête quand l'écran se verrouille. Si l'agent est tué : rien n'est perdu — le journal est écrit au fil de l'eau —, mais la session est close « harnais mort » à la prochaine ouverture, **sans `## Pour BASE`**. Donc : **clore avant de quitter**, journaliser à chaque commit.
- **Pas de systemd** (`systemctl` absent) : un service de fond se lance à la main (`tmux`, `nohup`) ou via `termux-services`. Ne rien supposer d'un registre d'unités.
- **Notifier l'utilisateur** d'une fin de tâche ou d'une décision attendue : `termux-notification --title "…" --content "…"` si présent (rapport `session.sh env`), sinon le dire dans la réponse.
- **Écran étroit** : réponses courtes, tableaux et lignes longues à éviter ; l'utilisateur lit sur un téléphone. Un seul agent à la fois en général (batterie, mémoire) ; plusieurs seulement s'il le demande.
- **Clavier** : l'utilisateur tape peu et mal sur un téléphone — une question à choix vaut mieux qu'une question ouverte.
- **Batterie / réseau** : pas de tâche lourde ni de gros téléchargement sans le dire ; le réseau mobile coupe.
- **Harnais** : sous Termux, un agent écrit en Node apparaît souvent comme `node` (ou son propre nom si le programme renomme son process). Si « PID du harnais introuvable » ou si l'agent n'est pas reconnu comme actif : `CONTINUUM_PID` (pid de l'agent) et `CONTINUUM_HARNAIS=node|claude|pi|…` (noms à surveiller, séparés par `|`).
- **proot-distro** (Debian/Ubuntu dans Termux) : `/proc` y est celui du téléphone, la détection d'Android passe par le noyau ; si une commande de la couche échoue, essayer `CONTINUUM_FORCE_OS=linux`.

## Panes (multiplexeurs)

**Ce qui est détecté** (le plus interne gagne) : `HERDR_PANE_ID` → herdr ; `TMUX_PANE` → tmux ; `CMUX_SURFACE_ID` → cmux ; `ZELLIJ_PANE_ID` → zellij ; `STY` → screen. Le pane est inscrit dans l'en-tête de `SESSION.md` (`pane:`) et, pour herdr, tmux, zellij, dans l'id de la session.

**Un pane = un agent.** Deux panes qui lancent le rituel donnent deux sessions ; elles se voient (`session.sh etat`) et peuvent s'écrire (`protocols/messagerie.md`). Agent lancé dans un pane, jamais « celui qui est actif » : toujours viser un pane **par son identifiant**.

**Conversation reprise après un redémarrage** : lire l'identifiant de conversation n'est possible que sous **herdr** (intégration de l'agent installée : `herdr integration status`) et **cmux** (`cmux hooks setup <agent>`). Sous tmux, zellij, screen ou sans multiplexeur : pas d'identifiant, la session d'avant le redémarrage est close « harnais mort » (comportement normal, rien n'est perdu).

**Travail parallèle visible** : une recherche ou une sous-tâche longue peut s'ouvrir dans un pane voisin plutôt que dans un sous-agent invisible — l'utilisateur la regarde faire, et elle survit au contexte de l'agent. Hors multiplexeur : sous-agent comme avant.

**Commandes communes à cmux et Herdr Core avec Herdr App**. Lancer `bash outils/pane-lancer.sh "<commande>"`
et garder la cible affichée (`surface:N` ou `tN`). Utiliser `bash outils/pane.sh lire <cible>`,
`bash outils/pane.sh envoyer <cible> "<consigne>"`, `bash outils/attendre-agent.sh <cible>` et
`bash outils/pane.sh fermer <cible>`. Le lanceur signale un écran bloqué (code 3) ou un échec de lancement ou de lecture (code 2).
Continuum détecte Herdr Core via `HC_TERMINAL_ID`. Le terminal doit appartenir à un espace Herdr App pour ouvrir un onglet visible.
Herdr Core ne fournit pas l'identifiant de conversation que Continuum utilise pour retrouver une session après redémarrage.
Ces commandes nécessitent Bash, Python 3 et `timeout` de GNU, ainsi que le multiplexeur choisi.

| | Ouvrir un pane qui lance `<commande>` | Lire son écran | Lui écrire |
|---|---|---|---|
| **tmux** | `tmux split-window -h '<commande>'` (`-P -F '#{pane_id}'` pour récupérer l'id) | `tmux capture-pane -p -t %N` | `tmux send-keys -t %N '<texte>' Enter` |
| **zellij** | `zellij run -d right -- <commande>` (rend l'id `terminal_N`) | `zellij action dump-screen -p terminal_N` | `zellij action write-chars` (pane ciblé : focus requis) |
| **herdr** | `herdr pane split --pane $HERDR_PANE_ID …` (voir `herdr pane split --help`) | `herdr pane read <id>` | `herdr pane send-text <id> '<texte>'` |
| **screen** | `screen -X screen <commande>` (nouvelle fenêtre) | `screen -X hardcopy <fichier>` | `screen -X stuff '<texte>\n'` |

**Règles du travail délégué** (agent lancé dans un autre pane, ou autre outil) :
- Consigne d'une recherche ou vérification : « **lecture seule — aucune commande qui écrit, installe ou restaure** ; seulement `--help` et lecture ». Relire son rapport avant de croire ses affirmations.
- Un agent qui pose une question ne finit pas son tour : lui demander d'écrire la question dans un fichier (`QUESTION.md`, options, recommandation) et de **terminer son tour** ; surveiller l'écran du pane plutôt que de supposer.
- Taper dans le pane d'un autre agent n'est **pas** un canal de message (pas de retour, indiscernable d'une frappe de l'utilisateur) : pour parler à une session, `session.sh envoyer`.
- Un process lancé dans un pane ordinaire meurt avec le pane (ou l'application) ; pour qu'un travail long survive à la fermeture du terminal : tmux ou herdr (serveur persistant), `nohup`, ou — sous Termux — `tmux` + `termux-wake-lock`.
- Signaler à l'utilisateur la fin d'un travail long : notification du multiplexeur si elle existe (`cmux notify`, `herdr notification …`), `termux-notification` sous Termux, sinon dans la réponse.

## Limites connues

- Détection dans l'environnement du shell de l'agent : un agent lancé par un service ou `cron` n'a pas les variables de pane.
- Couche Android testée en rejouant ses fonctions sur un Linux ordinaire (`tests.sh`, T29) ; **pas encore éprouvée sur un vrai téléphone** — à noter dans `## STATUT +` au premier essai (version d'Android, de Termux, résultat de l'installeur).
- Zellij, screen : détectés et documentés, jamais éprouvés avec un agent réel.
