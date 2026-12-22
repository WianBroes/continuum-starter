#!/usr/bin/env bash
# Continuum ritual — see AGENTS.md §1 to §3.
#   session.sh open <harness> [model]   creates sessions/open/<id>/, closes dead folders, shows the status
#   session.sh status                   who is open (alive/dead/uncertain), on what, merges pending
#   session.sh me                       id of my open session (found by fingerprint)
#   session.sh work <NN_Project>        declares a project I am working on (read by the pre-commit hook)
#   session.sh journal <type> <text>    adds a log entry (time and text written as they are)
#   session.sh send <id> <text>         message to another open session; session.sh messages: read (read receipt)
#   session.sh env                      detected environment (OS, Termux, panes, tools) and remarks
#   session.sh close                    closes my session (open → closed) then runs the merge
#   session.sh lock take|release        lock for shared writes, for a rewrite by hand
set -euo pipefail
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
. "$(dirname "${BASH_SOURCE[0]}")/env.sh"

MY_PID=$(harness_pid) || { echo "Harness PID not found (set CONTINUUM_PID)" >&2; exit 1; }
MY_FP=$(fingerprint "$MY_PID")
mkdir -p "$SESSIONS/open" "$SESSIONS/closed" "$SESSIONS/sealed"

now() { date '+%F %H:%M'; }

my_folder() {
  local d
  for d in "$SESSIONS"/open/*/; do
    [ "$(field fingerprint "$d/SESSION.md")" = "$MY_FP" ] && { basename "$d"; return; }
  done
  # my conversation, resumed after a reboot (stale fingerprint): its folder is attached to me
  [ -n "$MY_CONV" ] || return 1
  local f
  while IFS= read -r f; do
    resume "$f" >/dev/null && { basename "$(dirname "$f")"; return; }
  done < <(grep -lsxF "conversation: $MY_CONV" "$SESSIONS"/open/*/SESSION.md "$SESSIONS"/closed/*/SESSION.md)
  return 1
}

# most_recent: among the paths read on stdin (one per line), the last modified; nothing if none.
# ls -t (GNU and BSD, sub-second precision); no xargs -r (GNU only); paths may contain spaces
most_recent() {
  local f l=()
  while IFS= read -r f; do [ -z "$f" ] || l+=("$f"); done
  [ ${#l[@]} -eq 0 ] || ls -t "${l[@]}" | head -1
}

# close_orphan <id> <reason> — certainly dead: closed without asking (protocols/orphans.md)
# The mv comes first: it is atomic, so only one concurrent `open` can close this folder. Writing the note
# before moving left a race: two simultaneous `open`s aimed at the same stale folder, the second wrote into
# a file already moved, and `set -e` killed it before it had created its own session.
close_orphan() {
  local src=$SESSIONS/open/$1 dst=$SESSIONS/closed/$1
  mv "$src" "$dst" 2>/dev/null || return 0
  printf '\n## End\n\n> Closed after the fact on %s by pid %s — %s.\nend: %s\n' "$(now)" "$MY_PID" "$2" "$(now)" >> "$dst/SESSION.md"
  echo "  closed (orphan): $1 — $2"
  cmux_status "$1" ""   # its status in the cmux sidebar does not outlive it
}

# parent_conversation <pid> — original conversation if this process is a conversation fork
# (`--fork-session --resume <…>/<id>.jsonl`, Claude Code moved to the background), empty otherwise. The fork
# carries a new conversation identifier and the parent stays alive: Continuum sees two distinct agents.
parent_conversation() {
  local a r
  a=$(tr '\0' '\n' < "/proc/$1/cmdline" 2>/dev/null) || return 0
  grep -qxF -- '--fork-session' <<< "$a" || return 0
  r=$(grep -xF -A1 -- '--resume' <<< "$a" | sed -n 2p); r=${r##*/}; echo "${r%.jsonl}"
}
# report_fork — tells the agent (hence the user) it is a fork and of which folder; changes no behaviour
report_fork() {
  local parent d
  parent=$(parent_conversation "$MY_PID"); [ -n "$parent" ] || return 0
  d=$(grep -lsxF "conversation: $parent" "$SESSIONS"/open/*/SESSION.md | head -1) || true
  if [ -n "$d" ]; then d=$(basename "$(dirname "$d")")
    echo "WARNING: this process is a fork of conversation $parent (folder $d, $(liveness "$(field fingerprint "$SESSIONS/open/$d/SESSION.md")")). The hook will see two distinct agents: tell the user before writing in a project declared by $d."
  else
    echo "WARNING: this process is a fork of conversation $parent (no open folder carries it)."
  fi
}

# --- Messaging (protocols/messaging.md): atomic send, read, read receipt ------
msg_stamp() { printf '%s-%04d' "$(date '+%F_%H-%M-%S')" "$RANDOM"; }
# unread <id> — number of files waiting in inbox/ (receipts included)
unread() { find "$SESSIONS/open/$1/inbox" -maxdepth 1 -type f -name '*.md' 2>/dev/null | wc -l | tr -d ' '; }
# send_message <recipient-id> <text> — written in one's own folder, then mv (atomic) into the recipient's inbox;
# recipient absent from open/ → the message stays with the sender, reported (never silently lost)
send_message() {
  local me dest=${1:-} text=${2:-} name f
  me=$(my_folder) || { echo "no open session for this process" >&2; return 1; }
  [ -n "$dest" ] && [ -n "$text" ] || { echo "usage: session.sh send <recipient-id> <text>" >&2; return 1; }
  name=$(msg_stamp)_from-$me.md; f=$SESSIONS/open/$me/$name
  printf -- '---\nfrom: %s — %s\ntimestamp: %s\n---\n\n%s\n' "$(field harness "$SESSIONS/open/$me/SESSION.md")" "$me" "$(now)" "$text" > "$f"
  if [ -d "$SESSIONS/open/$dest/inbox" ] && mv "$f" "$SESSIONS/open/$dest/inbox/$name" 2>/dev/null; then
    echo "message sent to $dest ($name) — the read receipt will arrive in your inbox"
  else
    mv "$f" "$SESSIONS/open/$me/${name%_from-*}_undelivered-to-$dest.md"
    echo "recipient absent from open/ ($dest): message kept in your folder (…_undelivered-to-$dest.md), tell the user if important" >&2
    return 1
  fi
}
# read_messages — reads the inbox (content shown), moves read ones to inbox/read/, drops a receipt with the sender
read_messages() {
  local me ib m b from ack n=0
  me=$(my_folder) || { echo "no open session for this process" >&2; return 1; }
  ib=$SESSIONS/open/$me/inbox; mkdir -p "$ib/read"
  for m in "$ib"/*.md; do
    [ -f "$m" ] || continue
    b=$(basename "$m"); n=$((n+1))
    printf '=== %s\n' "$b"; cat "$m"; echo
    mv "$m" "$ib/read/$b"
    case $b in *_receipt-from-*) continue ;; esac     # a receipt does not call for another
    from=${b##*_from-}; from=${from%.md}
    ack=$(msg_stamp)_receipt-from-$me.md
    if [ -d "$SESSIONS/open/$from/inbox" ]; then
      printf -- '---\nfrom: %s\ntimestamp: %s\nreceipt: %s\n---\n\nRead by %s.\n' "$me" "$(now)" "$b" "$me" > "$SESSIONS/open/$me/$ack"
      mv "$SESSIONS/open/$me/$ack" "$SESSIONS/open/$from/inbox/$ack" 2>/dev/null || { rm -f "$SESSIONS/open/$me/$ack"; echo "(sender $from gone: no receipt)"; }
    else
      echo "(sender $from absent from open/: no receipt)"
    fi
  done
  [ "$n" -gt 0 ] || echo "No unread messages."
}

# --- cmux sidebar: my Continuum status, permanently visible. Without cmux: nothing. ------
# cmux_status <id> <text> — empty text: removes the status.
cmux_status() {
  local c=${CONTINUUM_CMUX:-cmux} surf ws sock
  surf=$(env_of "$MY_PID" CMUX_SURFACE_ID)
  if [ -z "$surf" ] && [ -n "${HC_TERMINAL_ID:-}" ] && command -v hc >/dev/null; then
    if [ -n "$2" ]; then
      timeout 3 hc label "$HC_TERMINAL_ID" "continuum=$1" >/dev/null 2>&1 || true
    fi
    return 0
  fi
  [ -n "$surf" ] && command -v "$c" >/dev/null || return 0
  sock=$(env_of "$MY_PID" CMUX_SOCKET_PATH); ws=$(env_of "$MY_PID" CMUX_WORKSPACE_ID)
  [ -n "$ws" ] || ws=$(timeout 3 "$c" ${sock:+--socket "$sock"} --json list-surfaces 2>/dev/null |
    awk -v s="$surf" '/"uuid"/ {u = index($0, s) > 0} u && /"workspace_uuid"/ {sub(/.*: *"/, ""); sub(/".*/, ""); print; exit}') || true
  [ -n "$ws" ] || return 0
  if [ -n "$2" ]; then
    # purge: continuum-<id> statuses in the workspace without an open/<id> folder (the sidebar grew forever)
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

# Harnesses active on this machine whose working directory is in the vault
# but that have no session folder (ritual never run). Linux, macOS (CWD_SUPPORTED).
KNOWN_HARNESSES=${CONTINUUM_HARNESSES:-claude|pi|codex|opencode|gemini|aider|hermes}

# --- Resuming a conversation that survived a reboot of the machine -----------------------
# The fingerprint (machine boot_id pid starttime) changes on reboot, while herdr relaunches the
# conversation (`--resume <id>`) in a new process. The exact link is the harness's conversation
# identifier, which herdr keeps per pane (`agent_session`, reported by its claude/pi/… integrations):
# same id = same conversation; a new agent in the same pane, or a /clear, has another id. The pane
# alone is not enough. Without herdr (or without integration, or outside Linux): no id, no
# resuming — the folder is closed « harness dead » as before.

# conversation <pid> — identifier of the conversation this process carries (via herdr or cmux), empty if unknown
conversation() {
  local pane
  # Codex gives the identifier to tools and hooks, not necessarily to its own process:
  # never attribute it to the other inspected PIDs.
  if [ "$1" = "$MY_PID" ]; then
    local native=${CONTINUUM_CONVERSATION:-}
    if [ -z "$native" ] && [ "$(proc_name "$1")" = codex ]; then native=${CODEX_THREAD_ID:-${CODEX_SESSION_ID:-}}; fi
    [ -z "$native" ] || { printf '%s' "$native"; return 0; }
  fi
  pane=$(pane_of "$1"); [ -n "$pane" ] || return 0
  if [ "${pane#cmux:}" != "$pane" ]; then
    # cmux: its hooks (`cmux hooks setup claude|pi`) write the conversation identifier on the surface
    local sock; sock=$(env_of "$1" CMUX_SOCKET_PATH)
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
MY_CONV=$(conversation "$MY_PID")

# pid_of_conversation <id> — live harness, working directory in the vault, carrying this conversation
pid_of_conversation() {
  local p cwd
  [ -n "$1" ] && [ "$CWD_SUPPORTED" = 1 ] || return 1
  for p in $(pids_named "$KNOWN_HARNESSES"); do
    cwd=$(cwd_of "$p") && [ -n "$cwd" ] || continue
    case $cwd/ in "$ROOT"/*) ;; *) continue ;; esac
    [ "$(conversation "$p")" = "$1" ] && { echo "$p"; return 0; }
  done
  return 1
}

# resumable <SESSION.md> — folder whose process died without a real close: open with a dead
# fingerprint, or closed after the fact « harness dead » — only the *last* « ## End » section
# counts (a folder resumed then closed normally is never reopened).
resumable() {
  case $1 in
    "$SESSIONS"/open/*) [ "$(liveness "$(field fingerprint "$1")")" = dead ] ;;
    "$SESSIONS"/closed/*) awk '/^## End/ {s=""} {s=s $0 "\n"} END {printf "%s", s}' "$1" |
                            grep -q '^> Closed after the fact.* — harness dead\.$' ;;
    *) return 1 ;;
  esac
}

# resume <SESSION.md> — resumable folder whose conversation still runs in a new process:
# fingerprint moved to that process, put back in open/ if it had been closed. Returns 0 if resumed.
resume() {
  local f=$1 d id conv p
  resumable "$f" || return 1
  conv=$(field conversation "$f"); [ -n "$conv" ] || return 1
  p=$(pid_of_conversation "$conv") || return 1
  # one folder per process: if it already has an open one, attach nothing
  grep -qsxF "fingerprint: $(fingerprint "$p")" "$SESSIONS"/open/*/SESSION.md && return 1
  d=$(dirname "$f"); id=$(basename "$d")
  # no sed -i (options differ between GNU and BSD)
  sed "s|^fingerprint: .*|fingerprint: $(fingerprint "$p")|" "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  # note in the log, before the closing sections: otherwise the merge copies it along with the last one
  NOTE=$(printf '> Resumed on %s by pid %s — conversation %s still running in pid %s (fingerprint changed: machine or multiplexer restarted): folder attached to the resumed process.' \
      "$(now)" "$MY_PID" "$conv" "$p") awk '
    !done && /^## (For BASE|Durable facts|Feedback|STATUS \+|Learned)$/ { print ENVIRON["NOTE"]; print ""; done=1 }
    { print }
    END { if (!done) { print ""; print ENVIRON["NOTE"] } }' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  case $d in
    "$SESSIONS"/closed/*) mv "$d" "$SESSIONS/open/$id" 2>/dev/null && echo "  reopened (resumed conversation): $id — pid $p" ;;
    *) echo "  resumed (resumed conversation): $id — pid $p" ;;
  esac
  return 0
}

# resume_all — every resumable folder whose conversation is still running
resume_all() {
  local f
  for f in "$SESSIONS"/open/*/SESSION.md "$SESSIONS"/closed/*/SESSION.md; do
    [ -e "$f" ] || continue
    resume "$f" || true
  done
}

# A harness whose session is already closed (pane left open) is not invisible:
# listed apart, it will open a new session if it resumes (AGENTS.md §3.4).
without_folder() {
  local p cwd fp closed conv n=0 idle=""
  [ "$CWD_SUPPORTED" = 1 ] || return 0
  for p in $(pids_named "$KNOWN_HARNESSES"); do
    cwd=$(cwd_of "$p") && [ -n "$cwd" ] || continue
    case $cwd/ in "$ROOT"/*) ;; *) continue ;; esac
    fp=$(fingerprint "$p")
    grep -qsxF "fingerprint: $fp" "$SESSIONS"/open/*/SESSION.md && continue
    # || true: no match (or empty closed/*/ glob) must not make the script exit (set -e + pipefail)
    closed=$(grep -lsxF "fingerprint: $fp" "$SESSIONS"/closed/*/SESSION.md "$SESSIONS"/sealed/*/SESSION.md | tail -1) || true
    # after a reboot of the machine, the fingerprint matches nothing any more: the conversation makes the link
    conv=$(conversation "$p")
    if [ -z "$closed" ] && [ -n "$conv" ]; then
      closed=$(grep -lsxF "conversation: $conv" "$SESSIONS"/open/*/SESSION.md | head -1) || true
      if [ -n "$closed" ]; then
        idle+="  pid $p ($(proc_name "$p")) — resumed conversation, folder to be attached at the next ritual call: $(basename "$(dirname "$closed")")"$'\n'
        continue
      fi
      closed=$(grep -lsxF "conversation: $conv" "$SESSIONS"/closed/*/SESSION.md "$SESSIONS"/sealed/*/SESSION.md | most_recent) || true
    fi
    if [ -n "$closed" ]; then
      idle+="  pid $p ($(proc_name "$p")) — session closed: $(basename "$(dirname "$closed")")"$'\n'
      continue
    fi
    [ $n = 0 ] && echo "Active agents WITHOUT a session folder (invisible, tell the user):"
    echo "  pid $p ($(proc_name "$p")) — working directory: $cwd"; n=$((n + 1))
  done
  [ -z "$idle" ] || printf 'Harnesses still open after closing (idle, new session if they resume):\n%s' "$idle"
  return 0
}

status() {
  local d id fp v f
  echo "Open sessions:"
  for d in "$SESSIONS"/open/*/; do
    [ -d "$d" ] || continue
    id=$(basename "$d"); f=$d/SESSION.md
    # folder without SESSION.md (interrupted creation, manual move): not a session
    [ -f "$f" ] || { printf '  %-45s %s\n' "$id" "folder without SESSION.md (leftover, to delete)"; continue; }
    fp=$(field fingerprint "$f")
    if [ "$fp" = "$MY_FP" ]; then v=me; else v=$(liveness "$fp"); fi
    printf '  %-45s %-9s %s | working on: %s | last activity: %s\n' "$id" "$v" \
      "$(field harness "$f")" "$(grep '^working_on:' "$f" | cut -d' ' -f2- | sort -u | paste -sd' ' -)" \
      "$(file_date "$f")"
  done
  without_folder
  local mine; mine=$(my_folder 2>/dev/null) && [ "$(unread "$mine")" -gt 0 ] &&
    echo "Unread messages: $(unread "$mine")  → bash tools/session.sh messages (reads, files, sends the receipt)"
  echo "Waiting for merge (closed/): $(find "$SESSIONS/closed" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' ')"
  [ -d "$LOCK" ] && echo "Lock held: $(field label "$LOCK/owner") ($(field fingerprint "$LOCK/owner"))"
  return 0
}

# Startup budget: bytes of the files every agent reads on opening (AGENTS.md §1). Past the budget, one
# line says so at each opening until it is lightened. 2026 guides (Anthropic docs): longer = less followed.
STARTUP_BUDGET=${CONTINUUM_STARTUP_BUDGET:-40960}
startup_budget() {
  local n
  n=$(cat "$ROOT"/{AGENTS,CLAUDE,BASE,PROFILE,TRAITS,DIRECTIVES}.md 2>/dev/null | wc -c)
  [ "${n:-0}" -gt "$STARTUP_BUDGET" ] && echo "Startup: $((n / 1024)) KB read on opening (budget $((STARTUP_BUDGET / 1024)) KB) — lighten the files read at startup"
  return 0
}

# Observations not yet consolidated, bulleted or not (no [proposed …], [graduated] or [dismissed …] marker):
# past the threshold, the learning loop starts by itself at close (protocols/learning.md).
OBS_THRESHOLD=${CONTINUUM_OBS_THRESHOLD:-20}
to_consolidate() {
  local n
  n=$(grep '^\(- \)\?\*\*\[' "$ROOT/OBSERVATIONS.md" 2>/dev/null | grep -vc '\[proposed\|\[graduated\]\|\[dismissed') || true
  [ "${n:-0}" -ge "$OBS_THRESHOLD" ] && echo "Unconsolidated observations: $n (threshold $OBS_THRESHOLD) — automatic learning loop at close (protocols/learning.md)"
  return 0
}

# Harness updated after it was launched: the process still runs the old version.
pending_update() {
  local r bin upd start
  r=$(harness_update "$MY_PID") && [ -n "$r" ] || return 0
  bin=${r%%|*}; r=${r#*|}; upd=${r%%|*}; start=${r#*|}
  [ -n "$upd" ] && [ -n "$start" ] && [ "$upd" -gt "$start" ] && echo "Harness updated after launch ($bin, $(epoch_date "$upd")): this process still runs the old version — tell the user (restart the harness)"
  return 0
}

# Tip of the day (TIPS.md): the n-th, n = sessions already opened before this one (open + closed + sealed).
# First session: none (it has its welcome); list exhausted: nothing more, the system is broken in.
tip() {
  local f=$ROOT/TIPS.md n total
  [ -f "$f" ] || return 0
  n=$(( $(find "$SESSIONS/open" "$SESSIONS/closed" "$SESSIONS/sealed" -mindepth 1 -maxdepth 1 -type d | wc -l) - 1 ))
  total=$(grep -c '^[0-9][0-9]*\. ' "$f")
  [ "$n" -ge 1 ] && [ "$n" -le "$total" ] || return 0
  echo "Tip $n/$total (pass it on to the user, one line): $(sed -n "s/^$n\. //p" "$f")"
}

open_session() {
  local harness=${1:?usage: session.sh open <harness> [model]} model=${2:-} d id fp pane mx suffix follows carried kept= n=1
  report_fork
  echo "Checking open folders:"
  # first the conversations resumed after a reboot (mine included): attached, not closed
  resume_all
  for d in "$SESSIONS"/open/*/; do
    [ -d "$d" ] || continue
    id=$(basename "$d"); fp=$(field fingerprint "$d/SESSION.md")
    if [ "$fp" = "$MY_FP" ]; then
      if [ -n "$MY_CONV" ] && [ "$(field conversation "$d/SESSION.md")" = "$MY_CONV" ]; then
        kept=$id   # same conversation (resumed, or ritual run again): it keeps its folder
      else
        close_orphan "$id" "same process as the new session (previous conversation, /clear or /new)"
      fi
    elif [ "$(liveness "$fp")" = dead ]; then
      close_orphan "$id" "harness dead"
    fi
  done
  if [ -n "$kept" ]; then
    echo "Session resumed: $kept (same conversation, folder kept)"
    cmux_status "$kept" "Continuum: $kept"
    status; to_consolidate; startup_budget; pending_update
    return 0
  fi
  # Resuming after close: follows the last closed session of this process, or of this conversation
  # (conversation resumed after a reboot, whose session had been closed normally)
  follows=$({ grep -lsxF "fingerprint: $MY_FP" "$SESSIONS"/closed/*/SESSION.md "$SESSIONS"/sealed/*/SESSION.md || true
              [ -z "$MY_CONV" ] || grep -lsxF "conversation: $MY_CONV" "$SESSIONS"/closed/*/SESSION.md "$SESSIONS"/sealed/*/SESSION.md || true
            } | sort -u | most_recent)
  [ -z "$follows" ] || follows=$(basename "$(dirname "$follows")")
  # Resuming (close then reopen, /clear, reboot): work goes on where it was — the project declared by the
  # previous session is carried over (after a /clear, the agent used to infer its project from the shell's
  # current folder, wrong as soon as a `cd` had drifted).
  carried=""
  if [ -n "$follows" ]; then
    for d in "$SESSIONS/closed/$follows" "$SESSIONS/sealed/$follows"; do
      [ -f "$d/SESSION.md" ] && { carried=$(grep '^working_on:' "$d/SESSION.md" | sort -u || true); break; }
    done
  fi
  mx=$(current_multiplexer)
  # pane id usable in a folder name: herdr, tmux, zellij (numeric); cmux (uuid), screen: no
  case ${mx%% *} in herdr|tmux|zellij) pane=${mx#* }; pane=${pane//[:%]/} ;; *) pane="" ;; esac
  suffix=${pane:-p$MY_PID}
  id="$(date +%F_%H-%M)_${harness}-${suffix}"
  while [ -e "$SESSIONS/open/$id" ] || [ -e "$SESSIONS/closed/$id" ] || [ -e "$SESSIONS/sealed/$id" ]; do
    n=$((n + 1)); id="$(date +%F_%H-%M)_${harness}-${suffix}-$n"
  done
  # prepared outside open/ then moved: never visible half-created
  mkdir -p "$SESSIONS/.creating-$id/inbox"
  cat > "$SESSIONS/.creating-$id/SESSION.md" <<EOF
# Session $id

start: $(now)
harness: $harness
model: $model
pane: $(current_pane)
environment: $(environment_summary)
fingerprint: $MY_FP
conversation: $MY_CONV
follows: $follows
${carried:+$carried
}
## Log

EOF
  mv "$SESSIONS/.creating-$id" "$SESSIONS/open/$id"
  echo "Session opened: $id"
  cmux_status "$id" "Continuum: $id"
  echo "Environment: $(environment_summary) — details: bash tools/session.sh env"
  [ -z "$follows" ] || echo "Resuming after close: follows $follows (without « ## For BASE », no BASE entry)"
  [ -z "$carried" ] || echo "The previous session was working on: $(cut -d' ' -f2- <<< "$carried" | paste -sd' ' -) — declaration carried over; if the request has changed, tell the user and declare the right project (bash tools/session.sh work NN_Project)."
  status
  to_consolidate
  startup_budget
  pending_update
  tip
}

case ${1:-} in
  open) shift; open_session "$@" ;;
  status) status ;;
  env) environment_detail ;;
  send) shift; send_message "$@" ;;
  messages) read_messages ;;
  journal)
    # journal <type> <text> — the tool writes the time and the text as they are (no echo/printf by hand:
    # backticks, $ and % were eaten there; times typed from memory were sometimes wrong). The entry goes
    # before the closing sections if they already exist: otherwise the merge would copy them along.
    id=$(my_folder) || { echo "no open session for this process" >&2; exit 1; }
    [ -n "${2:-}" ] && [ -n "${3:-}" ] || { echo "usage: session.sh journal <type> <text>  (type: incident, success, gap, lesson, fact, effect…)" >&2; exit 1; }
    f=$SESSIONS/open/$id/SESSION.md
    # type given with its brackets ("[incident]"): the tool adds them, otherwise [[incident]]
    kind=${2#\[}; kind=${kind%\]}
    line=$(printf '**[%s]** [%s] — %s' "$(date '+%F %H:%M')" "$kind" "$3")
    # ENVIRON and not -v: awk -v interprets the \ of the text
    LINE=$line awk '
      !done && /^## (For BASE|Durable facts|Feedback|STATUS \+|Learned|End)$/ { print ENVIRON["LINE"]; print ""; done=1 }
      { print }
      END { if (!done) print ENVIRON["LINE"] }' "$f" > "$f.tmp" && mv "$f.tmp" "$f" ;;
  me) my_folder || { echo "no open session for this process" >&2; exit 1; } ;;
  work)
    id=$(my_folder) || { echo "no open session for this process" >&2; exit 1; }
    # in the header, before the first section: at the end of the file, after the closing sections,
    # the merge would copy it along (→ DIRECTIVES, STATUS)
    f=$SESSIONS/open/$id/SESSION.md
    LINE="working_on: ${2:?usage: session.sh work <NN_Project>}" awk '
      !done && /^## / { print ENVIRON["LINE"]; print ""; done=1 }
      { print }
      END { if (!done) print ENVIRON["LINE"] }' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
    cmux_status "$id" "Continuum: $id · $(grep '^working_on:' "$SESSIONS/open/$id/SESSION.md" | cut -d' ' -f2- | sort -u | paste -sd' ' -)" ;;
  close)
    id=$(my_folder) || { echo "no open session for this process" >&2; exit 1; }
    [ "$(unread "$id")" -eq 0 ] || echo "WARNING: $(unread "$id") unread message(s) in your inbox — they will stay unread in sealed/ (bash tools/session.sh messages)" >&2
    # separate section: otherwise « end: » would fall into the last closing section (→ BASE, DIRECTIVES)
    printf '\n## End\n\nend: %s\n' "$(now)" >> "$SESSIONS/open/$id/SESSION.md"
    mv "$SESSIONS/open/$id" "$SESSIONS/closed/$id"
    echo "Session closed: $id"
    cmux_status "$id" ""
    "$(dirname "${BASH_SOURCE[0]}")/consolidate.sh"
    # loud signal: the pane can be closed; the sealed status in the sidebar is purged by the next
    # session opened in the workspace (cmux_status)
    if [ -d "$SESSIONS/sealed/$id" ]; then
      printf '\n════════════════════════════════════════\n  ✅ SESSION SEALED: %s\n  Nothing running — you can close this pane.\n════════════════════════════════════════\n' "$id"
      cmux_status "$id" "✅ sealed — to close" emblem-ok-symbolic
    else
      printf '\n════════════════════════════════════════\n  ✅ SESSION CLOSED: %s (merge pending, lock held)\n  Nothing running — you can close this pane.\n════════════════════════════════════════\n' "$id"
    fi
    to_consolidate ;;   # threshold reached → the agent runs the loop now (AGENTS.md §3)
  lock)
    case ${2:-} in
      take) lock_take "$MY_PID" "rewrite ${3:-by hand}" && echo "lock taken (expires in ${LOCK_TTL}s)" ;;
      release) lock_release "$MY_PID" && echo "lock released" ;;
      *) echo "usage: session.sh lock take|release" >&2; exit 1 ;;
    esac ;;
  *) sed -n '2,12p' "${BASH_SOURCE[0]}"; exit 1 ;;
esac
