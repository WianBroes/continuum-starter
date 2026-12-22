#!/usr/bin/env bash
# Tests of the Continuum ritual. Never touches the vault: throwaway copy in a
# temporary folder, agents simulated by fake harnesses (sleep) through CONTINUUM_PID.
#   tools/tests.sh            runs everything, prints OK/KO, exit code = number of failures
set -uo pipefail
SRC=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)
V=$(cd "$(mktemp -d)" && pwd -P)/vault
# Copy of the files git tracks in this folder (not a clone: this folder may still be a sub-folder of
# the template's repository), with tools/ as it is on disk — the tests check the current scripts.
mkdir -p "$V"
( cd "$SRC" && git ls-files -z | tar --null -T - -cf - 2>/dev/null ) | ( cd "$V" && tar -xf - )
rm -rf "$V/tools" && cp -R "$SRC/tools" "$V/tools"
rm -rf "$V"/sessions/open/*/ "$V"/sessions/closed/*/
git -C "$V" init -q && git -C "$V" config user.name test && git -C "$V" config user.email test@local
# Fixtures: the template is blank (no project, empty History) — create something to test.
mkdir -p "$V/01_Example" "$V/02_Other"; echo "# Example" > "$V/01_Example/CLAUDE.md"; echo "# Other" > "$V/02_Other/CLAUDE.md"
printf '\n**[2020-01-01 00:00–00:01] fixture** — TOKEN-FIXTURE, oldest entry.\n' >> "$V/BASE.md"
git -C "$V" add -A && git -C "$V" commit -q --no-verify -m fixtures
unset HC_TERMINAL_ID HC_SOCKET HERDR_PANE_ID TMUX_PANE CMUX_SURFACE_ID CMUX_WORKSPACE_ID CMUX_SOCKET_PATH ZELLIJ_PANE_ID STY TERMUX_VERSION CONTINUUM_FORCE_OS
export CONTINUUM_LOCK_WAIT=30
S=$V/sessions
ok=0; ko=0
# without pipefail: `… | grep -q` closes the pipe early, SIGPIPE upstream would fail a passing test
# check <label> <condition> [diagnostic]: the diagnostic (command) is only shown on failure — raw facts for CI
check() { if (set +o pipefail; eval "$2"); then ok=$((ok+1)); echo "  OK  $1"; else ko=$((ko+1)); echo "  KO  $1   [$2]"; [ -z "${3:-}" ] || eval "$3" 2>&1 | sed 's/^/        | /'; fi; }
. "$V/tools/lib.sh"   # OS layer of the copy: starttime, mtime, age_file, CWD_SUPPORTED…
echo "OS: $CONTINUUM_OS"
# Fake live harness (detached). On Windows, harnesses are native processes: we return the
# Windows PID of the sleep, once the exec is done (before that, /proc/<pid>/winpid is the forked bash's).
if [ "$CONTINUUM_OS" = windows ]; then
  windows_pid() { local i; for i in $(seq 50); do case $(cat "/proc/$1/exename" 2>/dev/null) in *sleep*|*fakeharness*) break ;; esac; sleep 0.1; done; cat "/proc/$1/winpid"; }
  harness() { sleep 3600 >/dev/null 2>&1 & windows_pid $!; }
  kill_pids() { local p; for p in "$@"; do taskkill //F //PID "$p" >/dev/null 2>&1; done; }
else
  harness() { sleep 3600 >/dev/null 2>&1 & echo $!; }
  kill_pids() { kill "$@" 2>/dev/null; }
fi
kill_wait() { kill_pids "$@"; local p i; for p in "$@"; do for i in $(seq 50); do [ -n "$(starttime "$p")" ] || break; sleep 0.1; done; done; }
skip() { echo "  --  $1 (not supported on $CONTINUUM_OS)"; }
agent() { local p=$1; shift; CONTINUUM_PID=$p bash "$V/tools/session.sh" "$@"; }
folder() { CONTINUUM_PID=$1 bash "$V/tools/session.sh" me; }
nb() { find "$S/$1" -mindepth 1 -maxdepth 1 -type d | wc -l | tr -d ' '; }   # BSD wc: leading spaces
count() { grep -c -- "$1" "$2" 2>/dev/null || true; }
PIDS=()
trap 'kill_pids "${PIDS[@]}"; rm -rf "$(dirname "$V")"' EXIT

echo "T1 — two simultaneous openings"
A=$(harness); B=$(harness); PIDS+=("$A" "$B")
agent "$A" open claude >/dev/null & agent "$B" open pi >/dev/null & wait
check "2 folders in open/" '[ "$(nb open)" = 2 ]'
check "B sees A alive" 'agent "$B" status | grep -q "claude-p$A.*alive"'
check "no leftover creation folder" '[ -z "$(ls -A "$S" | grep "^\.creating")" ]'

echo "T2 — dead orphan closed automatically"
IDA=$(folder "$A"); kill_wait "$A"
C=$(harness); PIDS+=("$C")
out=$(agent "$C" open claude); grep -q "closed (orphan): $IDA" <<< "$out"; r=$?
check "C announces closing A" '[ $r = 0 ]'
check "A is in closed/ with the note" 'grep -q "harness dead" "$S/closed/$IDA/SESSION.md"'
check "B (alive) was not touched" '[ -d "$S/open/$(folder "$B")" ]'

echo "T7 — same process, new conversation (/clear, /new)"
IDB=$(folder "$B")   # same minute: the id gets a -2 suffix
agent "$B" open pi >/dev/null
check "B's previous conversation closed" 'grep -q "same process" "$S/closed/$IDB/SESSION.md"'
check "B has a new open folder" '[ -n "$(folder "$B")" ] && [ "$(folder "$B")" != "$IDB" ]'

echo "T3 — 12 simultaneous closes + merge"
kill_wait "$B" "$C"
before=$(sed -n '/^## History/,$p' "$V/BASE.md" | grep '^\*\*\[' | sort | head -1)   # oldest existing entry (start date)
N=12; AG=()
for i in $(seq 1 $N); do p=$(harness); PIDS+=("$p"); AG+=("$p"); agent "$p" open claude >/dev/null; done
for i in $(seq 1 $N); do
  f=$S/open/$(folder "${AG[$((i-1))]}")/SESSION.md
  echo "- log entry $i" >> "$f"
  printf '\n## For BASE\n\nTOKEN-BASE-%s did this.\nOn two lines.\n\n## Feedback\n\n**[t]** [incident] — TOKEN-OBS-%s\n\n## STATUS +\n\n| Point | Open since | State |\n|---|---|---|\n| TOKEN-STATUS-%s | 2026-09-23 | open |\n' $i $i $i >> "$f"
  [ $i -le 7 ] && printf '\n## Durable facts\n\nTOKEN-FACT-%s\n' $i >> "$f"
  [ $i = 1 ] && printf '\n## Learned\n\n**TOKEN-LEARNED-1** — test learned directive.\n' >> "$f"
done
for p in "${AG[@]}"; do agent "$p" close >/dev/null 2>&1 & done; wait
CONTINUUM_PID=$$ bash "$V/tools/consolidate.sh" >/dev/null   # catches any leftover
check "open/ and closed/ empty" '[ "$(nb open)" = 0 ] && [ "$(nb closed)" = 0 ]'
all=$(cat "$V/BASE.md" "$V"/_archive/*.md)
for i in $(seq 1 $N); do
  [ "$(grep -c "TOKEN-BASE-$i " <<< "$all")" = 1 ] || { echo "    TOKEN-BASE-$i: $(grep -c "TOKEN-BASE-$i " <<< "$all")"; missing=1; }
done
check "each BASE entry exactly once (BASE + archive)" '[ -z "${missing:-}" ]'
check "History capped at 5" '[ "$(sed -n "/^## History/,\$p" "$V/BASE.md" | grep -c "^\*\*\[")" = 5 ]'
check "Decided capped at 5" '[ "$(sed -n "/^## Decided/,/^## History/p" "$V/BASE.md" | grep -c "^\*\*\[")" = 5 ]'
check "« empty » placeholder removed from Decided" '! grep -q "first close to come" "$V/BASE.md"'
check "old entry archived verbatim" 'grep -qxF -- "$before" <(cat "$V"/_archive/*.md)'
check "A's orphan entry present" '[ "$(grep -c "$IDA\*\* — Closed without summary" <<< "$all")" = 1 ]'
ob=0; st=0; for i in $(seq 1 $N); do [ "$(count "TOKEN-OBS-$i\$" "$V/OBSERVATIONS.md")" = 1 ] || ob=1; [ "$(count "TOKEN-STATUS-$i " "$V/STATUS.md")" = 1 ] || st=1; done
check "observations: each exactly once" '[ $ob = 0 ]'
check "STATUS: each line exactly once" '[ $st = 0 ]'
check "STATUS: table header never copied" '[ "$(grep -c "^|---" "$V/STATUS.md")" = "$(git -C "$SRC" show HEAD:./STATUS.md | grep -c "^|---")" ]'
check "learned directive inserted in §Active › Learned (automatic)" 'awk "/^### Learned \(automatic\)/{p=1;next} p&&/^##/{exit} p&&/TOKEN-LEARNED-1/{f=1} END{exit !f}" "$V/DIRECTIVES.md"'
check "no « end: » line copied into BASE, DIRECTIVES or the archive" '! grep -q "^end: " "$V/BASE.md" "$V/DIRECTIVES.md" "$V"/_archive/*.md'
check "sealed/ holds the 12 + A + B's 2 conversations" '[ "$(nb sealed)" -ge 15 ]'
check "lock released" '[ ! -d "$V/.lock" ]'
check "shared files committed" '[ -z "$(git -C "$V" status --porcelain -- BASE.md OBSERVATIONS.md STATUS.md DIRECTIVES.md _archive sessions/sealed sessions/closed)" ]'
check "at least one « Merge » commit" 'git -C "$V" log --oneline | grep -q "Merge:"'

echo "T4 — abandoned, expired, held locks"
fake_take() { mkdir "$V/.lock"; printf 'fingerprint: %s\nexpires: %s\nlabel: test\n' "$1" "$2" > "$V/.lock/owner"; }
future=$(( $(date +%s) + 600 )); past=$(( $(date +%s) - 10 ))
m=$(harness); dead_fp=$(CONTINUUM_PID=$m bash -c ". $V/tools/lib.sh; fingerprint $m"); kill_wait "$m"
fake_take "$dead_fp" "$future"
check "dead holder → lock broken, merge done" 'CONTINUUM_PID=$$ bash "$V/tools/consolidate.sh" | grep -q "Nothing to merge"'
check "break logged in locks.log" 'grep -q "broken by" "$S/locks.log"'
fake_take "other-machine x 1 1" "$future"
check "other machine not expired → busy" 'CONTINUUM_LOCK_WAIT=2 bash "$V/tools/consolidate.sh" | grep -q "Lock busy"'
rm -rf "$V/.lock"; fake_take "other-machine x 1 1" "$past"
check "other machine expired → broken" 'bash "$V/tools/consolidate.sh" | grep -q "Nothing to merge"'
v=$(harness); PIDS+=("$v"); agent "$v" lock take >/dev/null
check "held by a live process → busy" 'CONTINUUM_LOCK_WAIT=2 bash "$V/tools/consolidate.sh" | grep -q "Lock busy"'
check "only the holder can release" '! agent "$$" lock release 2>/dev/null && agent "$v" lock release | grep -q released'
for i in $(seq 1 8); do CONTINUUM_PID=$$ bash "$V/tools/consolidate.sh" >/dev/null & done; wait
check "8 concurrent merges → no leftover lock" '[ ! -d "$V/.lock" ]'

echo "T6 — pre-commit hook on a declared project"
git -C "$V" config core.hooksPath tools/hooks
D=$(harness); E=$(harness); PIDS+=("$D" "$E")
agent "$D" open claude >/dev/null; agent "$E" open pi >/dev/null
agent "$D" work 01_Example
echo test >> "$V/01_Example/CLAUDE.md"; git -C "$V" add 01_Example/CLAUDE.md
check "E refused on 01_Example declared by D" '! CONTINUUM_PID=$E git -C "$V" commit -q -m e 2>/dev/null'
check "D allowed on its own project" 'CONTINUUM_PID=$D git -C "$V" commit -q -m d'
echo test2 >> "$V/01_Example/CLAUDE.md"; git -C "$V" add 01_Example/CLAUDE.md
check "E allowed with --no-verify" 'CONTINUUM_PID=$E git -C "$V" commit -q --no-verify -m e2'
echo test3 >> "$V/01_Example/CLAUDE.md"; git -C "$V" add 01_Example/CLAUDE.md; kill_wait "$D"
check "D dead → E allowed" 'CONTINUUM_PID=$E git -C "$V" commit -q -m e3'
echo test4 >> "$V/02_Other/CLAUDE.md"; git -C "$V" add 02_Other/CLAUDE.md
check "undeclared project → allowed" 'CONTINUUM_PID=$E git -C "$V" commit -q -m e4'

echo "T9 — active agent without a session folder (ritual never run)"
if [ "$CWD_SUPPORTED" != 1 ]; then skip "another process's working directory unreadable"; else
export CONTINUUM_HARNESSES=sleep
F=$(cd "$V/01_Example" && harness); G=$(cd "$V" && harness); H=$(cd /tmp && harness); PIDS+=("$F" "$G" "$H")
agent "$G" open claude >/dev/null
out=$(agent "$G" status)
check "F (in the vault, no folder) reported" 'grep -q "pid $F " <<< "$out"'
check "G (in the vault, with folder) not reported" '! grep -q "pid $G " <<< "$out"'
check "H (outside the vault) ignored" '! grep -q "pid $H " <<< "$out"'
(cd "$V" && CONTINUUM_PID=$G bash tools/session.sh close >/dev/null)
out=$(agent "$F" status)
check "G closed but harness still open: not reported as « without a folder »" '! sed -n "/WITHOUT a session/,/^[^ ]/p" <<< "$out" | grep -q "pid $G "'
check "G listed as a harness still open after closing" 'grep -q "pid $G .*closed" <<< "$out"'
unset CONTINUUM_HARNESSES
fi

echo "T10 — date format of a BASE entry (same day → time only)"
check "entry « [YYYY-MM-DD HH:MM–HH:MM] id »" 'grep -qE "^\*\*\[[0-9-]{10} [0-9:]{5}–[0-9:]{5}\] " "$V/BASE.md"'

echo "T11 — resuming after close (follows)"
K=$(harness); PIDS+=("$K")
agent "$K" open claude >/dev/null; K1=$(folder "$K")
printf '\n## For BASE\n\nTOKEN-K1 real work.\n' >> "$S/open/$K1/SESSION.md"; agent "$K" close >/dev/null
agent "$K" open claude >/dev/null; K2=$(folder "$K")
check "resumed session marked follows the closed one" 'grep -qx "follows: $K1" "$S/open/$K2/SESSION.md"'
echo "- btw: a question, nothing else" >> "$S/open/$K2/SESSION.md"; agent "$K" close >/dev/null
check "follow-up without « For BASE » → no BASE entry" '! grep -q "\] $K2\*\*" "$V/BASE.md" "$V"/_archive/*.md'
check "follow-up log kept in sealed/" 'grep -q "btw" "$S/sealed/$K2/SESSION.md"'
agent "$K" open claude >/dev/null; K3=$(folder "$K")
printf '\n## For BASE\n\nTOKEN-K3 correction of the close.\n' >> "$S/open/$K3/SESSION.md"; agent "$K" close >/dev/null
check "follow-up with « For BASE » → « (follows … ) » entry" 'grep -q "\] $K3\*\* — (follows $K2) TOKEN-K3" "$V/BASE.md"'
agent "$K" open claude >/dev/null; K4=$(folder "$K"); kill_wait "$K"
L=$(harness); PIDS+=("$L"); agent "$L" open claude >/dev/null; agent "$L" close >/dev/null
check "orphan follow-up (pane closed without re-closing) → no BASE entry" '! grep -q "\] $K4\*\*" "$V/BASE.md" "$V"/_archive/*.md && [ -d "$S/sealed/$K4" ]'
check "first session (not a follow-up) → no follows" '! grep -q "^follows: ." "$S/sealed/$K1/SESSION.md"'

echo "T12 — cap by start date, not by position; « last purge » note kept by the merge"
printf '\n**[2019-01-01 00:00–00:01] very-old** — TOKEN-OLD placed in last position.\n' >> "$V/BASE.md"
M=$(harness); PIDS+=("$M"); agent "$M" open claude >/dev/null
printf '\n## For BASE\n\nTOKEN-T12.\n' >> "$S/open/$(folder "$M")/SESSION.md"; agent "$M" close >/dev/null
check "the oldest by date (last in the file) is archived" '! grep -q TOKEN-OLD "$V/BASE.md" && grep -q TOKEN-OLD "$V"/_archive/*.md'
check "History sorted by start date" 'sed -n "/^## History/,\$p" "$V/BASE.md" | grep -o "^\*\*\[[0-9-]* [0-9:]*" | sort -c'
check "« last purge » note updated by the merge" 'grep -q "last purge: $(date +%F).*automatic merge" "$V/BASE.md"'
check "History still at 5" '[ "$(sed -n "/^## History/,\$p" "$V/BASE.md" | grep -c "^\*\*\[")" = 5 ]'

echo "T12b — normal close without « For BASE »: nothing to pass on, no BASE entry, no empty archive"
rm -f "$V/_archive/$(date +%F)_purge.md"
Q=$(harness); PIDS+=("$Q"); agent "$Q" open claude >/dev/null; Q1=$(folder "$Q"); agent "$Q" close >/dev/null
check "no BASE entry for an empty session closed normally" '! grep -q "\] $Q1\*\*" "$V/BASE.md" && [ -d "$S/sealed/$Q1" ]'
check "no archive file when nothing overflows" '[ ! -e "$V/_archive/$(date +%F)_purge.md" ]'

echo "T13 — old-format header (no follows:): the merge must not crash"
N13=$(harness); PIDS+=("$N13"); agent "$N13" open claude >/dev/null; D13=$(folder "$N13")
grep -v '^follows:' "$S/open/$D13/SESSION.md" > "$S/open/$D13/SESSION.tmp" && mv "$S/open/$D13/SESSION.tmp" "$S/open/$D13/SESSION.md"
printf '\n## For BASE\n\nTOKEN-T13.\n' >> "$S/open/$D13/SESSION.md"
agent "$N13" close >/dev/null 2>&1; r=$?
check "close succeeds (code 0)" '[ $r = 0 ]'
check "session merged (sealed/) and entry present" '[ -d "$S/sealed/$D13" ] && grep -q TOKEN-T13 "$V/BASE.md"'

echo "T14 — threshold of unconsolidated observations reported at opening"
printf '# OBSERVATIONS\n\n**[2026-01-01 00:00]** [incident] — a\n\n**[2026-01-01 00:01]** [incident] — b [proposed → DIRECTIVES.md]\n\n**[2026-01-01 00:02]** [success] — c\n\n**[2026-01-01 00:03]** [incident] [dismissed: event] — d\n' > "$V/OBSERVATIONS.md"
O=$(harness); PIDS+=("$O")
check "2 unmarked, threshold 2 → reported" 'CONTINUUM_OBS_THRESHOLD=2 agent "$O" open claude | grep -q "Unconsolidated observations: 2 "'
check "threshold 3 → nothing" '! CONTINUUM_OBS_THRESHOLD=3 agent "$O" open claude | grep -q "Unconsolidated"'
check "threshold reached → also reported by close, after the merge" 'CONTINUUM_OBS_THRESHOLD=2 agent "$O" close | grep -q "Unconsolidated observations: 2 .*at close"'

echo "T15 — harness updated after it was launched"
# installed at least 2 s before launch: btime (/proc/stat) is rounded to the second
EXE=""; [ "$CONTINUUM_OS" = windows ] && EXE=.exe
BIN=$(dirname "$V")/bin; mkdir -p "$BIN"; cp "$(command -v sleep)$EXE" "$BIN/fakeharness$EXE"; sleep 2
if [ "$CONTINUUM_OS" = windows ]; then   # detached: otherwise T8's wait would wait for it
  Q=$("$BIN/fakeharness" 3600 >/dev/null 2>&1 & windows_pid $!)
else
  Q=$("$BIN/fakeharness" 3600 >/dev/null 2>&1 & echo $!)
fi
PIDS+=("$Q")
check "executable unchanged → nothing" '! PATH=$BIN:$PATH agent "$Q" open claude | grep -q "updated after launch"'
sleep 2; touch "$BIN/fakeharness$EXE"
check "executable replaced after launch → reported" 'PATH=$BIN:$PATH agent "$Q" open claude | grep -q "updated after launch (.*fakeharness"'

echo "T16 — lock whose owner has no (or no longer a) fingerprint: never a crash"
# state seen by an agent when the holder releases the lock between two reads of owner
mkdir "$V/.lock"; echo "label: test" > "$V/.lock/owner"
check "owner without fingerprint, recent lock → busy, no crash" 'CONTINUUM_LOCK_WAIT=2 CONTINUUM_PID=$$ bash "$V/tools/consolidate.sh" 2>&1 | grep -q "Lock busy"'
age_file "$V/.lock" 120
age16=$(( $(date +%s) - $(mtime "$V/.lock") ))
out16=$(CONTINUUM_PID=$$ bash "$V/tools/consolidate.sh" 2>&1)
check "owner without fingerprint, lock older than 60 s → broken, merge done" 'grep -q "Nothing to merge\|Merged" <<< "$out16" && [ ! -d "$V/.lock" ]' \
  'echo "lock age before: $age16 s"; echo "output: $out16"; ls -la "$V/.lock" "$V/.lock-break" 2>&1; tail -3 "$S/locks.log" 2>&1'

echo "T17 — hook in a project with a nested repository (NN_Project/.git)"
I=$V/07_Nested; mkdir "$I"; git -C "$I" init -q
git -C "$I" config user.name test; git -C "$I" config user.email test@local; git -C "$I" config core.hooksPath ../tools/hooks
R=$(harness); U=$(harness); PIDS+=("$R" "$U")
agent "$R" open claude >/dev/null; agent "$U" open pi >/dev/null; agent "$R" work 07_Nested
echo a > "$I/f"; git -C "$I" add f
check "U refused in the nested repository declared by R" '! CONTINUUM_PID=$U git -C "$I" commit -q -m u 2>/dev/null'
check "R allowed in its own project" 'CONTINUUM_PID=$R git -C "$I" commit -q -m r'

echo "T18 — harness detection without CONTINUUM_PID (real parent process)"
# « fakeagent » = copy of bash: runs a bash that looks for its harness. « ; true » prevents a direct exec.
cp "$(command -v bash)$EXE" "$BIN/fakeagent$EXE"
det=$(env -u CONTINUUM_PID "$BIN/fakeagent" -c "bash -c '. \"$V/tools/lib.sh\"; proc_name \"\$(harness_pid)\"'; true" 2>&1)
check "the detected harness is the first non-shell parent (fakeagent)" 'case $det in fakeagent*) true ;; *) false ;; esac' \
  'echo "detected: [$det]"; env -u CONTINUUM_PID "$BIN/fakeagent" -c "bash -c '"'"'. \"$V/tools/lib.sh\"; echo my_pid=\$(my_pid); parent_chain'"'"'; true"'

echo "T19 — tip of the day: a different one at each opening, nothing once the list is exhausted"
W=$(harness); PIDS+=("$W")
before=$(( $(nb open) + $(nb closed) + $(nb sealed) ))
printf '# TIPS\n\n'"$before"'. TIP-A\n' > "$V/TIPS.md"; for i in $(seq 1 $((before - 1))); do echo "$i. x$i" >> "$V/TIPS.md"; done
echo "$((before + 1)). TIP-B" >> "$V/TIPS.md"
s1=$(agent "$W" open claude); s2=$(agent "$W" open claude); s3=$(agent "$W" open claude)
check "opening no. $((before + 1)): tip $before" 'grep -q "^Tip $before/$((before + 1)) .*TIP-A$" <<< "$s1"' 'echo "$s1" | tail -3'
check "next opening: next tip" 'grep -q "^Tip $((before + 1))/.*TIP-B$" <<< "$s2"' 'echo "$s2" | tail -3'
check "list exhausted: no more tips" '! grep -q "^Tip" <<< "$s3"' 'echo "$s3" | tail -3'

echo "T20 — conversation resumed after a reboot of the machine (conversation identifier)"
# another process's pane is read from its environment: Linux only (tools/os/*.sh, pane_of)
if [ "$CONTINUUM_OS" != linux ]; then skip "resuming by conversation identifier (herdr)"; else
export CONTINUUM_HARNESSES=sleep
# fake herdr: `herdr agent get <pane>` → the conversation identifier of that pane, read from $CONV
CONV=$(dirname "$V")/conversations; : > "$CONV"
cat > "$(dirname "$V")/herdr" <<EOS
#!/usr/bin/env bash
c=\$(sed -n "s/^\$3 //p" "$CONV" | tail -1)
[ -n "\$c" ] && echo "{\"result\":{\"agent\":{\"agent_session\":{\"kind\":\"id\",\"value\":\"\$c\"},\"pane_id\":\"\$3\"}}}"
exit 0
EOS
chmod +x "$(dirname "$V")/herdr"; export CONTINUUM_HERDR=$(dirname "$V")/herdr
conv() { echo "$1 $2" >> "$CONV"; }                          # conv <pane> <id>: conversation running in that pane
in_pane() { (cd "$V" && HERDR_PANE_ID=$1 harness); }        # live harness launched from that pane
agent_pane() { local p=$1 pane=$2; shift 2; CONTINUUM_PID=$p HERDR_PANE_ID=$pane bash "$V/tools/session.sh" "$@"; }
reboot() { sed -i "s|^fingerprint: .*|fingerprint: $(uname -n) stale-boot $2 1|" "$1"; }   # fingerprint of a past boot
# case 1 — another agent opens after the reboot: the resumed conversation keeps its folder
conv w6:p1 conv-A; P=$(in_pane w6:p1); PIDS+=("$P")
agent_pane "$P" w6:p1 open claude >/dev/null; IDP=$(folder "$P")
check "conversation written in the header" 'grep -qx "conversation: conv-A" "$S/open/$IDP/SESSION.md"'
reboot "$S/open/$IDP/SESSION.md" "$P"; kill_wait "$P"; P2=$(in_pane w6:p1); PIDS+=("$P2")   # herdr relaunches conv-A
Q=$(harness); PIDS+=("$Q")
out=$(agent "$Q" open pi)
check "folder resumed instead of being closed" 'grep -q "resumed (resumed conversation): $IDP" <<< "$out"'
check "the resumed process finds its folder" '[ "$(agent_pane "$P2" w6:p1 me)" = "$IDP" ]'
# case 2 — same pane, NEW conversation (not a resume): the old folder is closed, no follows
reboot "$S/open/$IDP/SESSION.md" "$P2"; kill_wait "$P2"; conv w6:p1 conv-B; P3=$(in_pane w6:p1); PIDS+=("$P3")
out=$(agent_pane "$P3" w6:p1 open claude); IDP3=$(agent_pane "$P3" w6:p1 me)
check "new conversation in the same pane: old folder closed « harness dead »" 'grep -q "closed (orphan): $IDP — harness dead" <<< "$out"'
check "… and new session without follows" '[ "$IDP3" != "$IDP" ] && grep -qx "follows: " "$S/open/$IDP3/SESSION.md"'
# case 3 — closed « harness dead » by another agent while the conversation comes back later: reopened
X=$(in_pane w9:p3); PIDS+=("$X"); conv w9:p3 conv-X
agent_pane "$X" w9:p3 open claude >/dev/null; IDX=$(folder "$X")
reboot "$S/open/$IDX/SESSION.md" "$X"; kill_wait "$X"; grep -v '^w9:p3 ' "$CONV" > "$CONV.tmp"; mv "$CONV.tmp" "$CONV"
agent "$Q" open pi >/dev/null                                       # conversation not relaunched yet: closed
check "no live conversation: closed « harness dead »" 'grep -q "harness dead" "$S/closed/$IDX/SESSION.md"'
conv w9:p3 conv-X; X2=$(in_pane w9:p3); PIDS+=("$X2")
check "the returning conversation finds its folder without rerunning the ritual (me)" '[ "$(agent_pane "$X2" w9:p3 me)" = "$IDX" ] && [ -d "$S/open/$IDX" ]'
# case 4 — my own conversation reruns the ritual: folder kept, no new one
reboot "$S/open/$IDX/SESSION.md" "$X2"
out=$(agent_pane "$X2" w9:p3 open claude)
check "my resumed conversation: « Session resumed », same folder" 'grep -q "Session resumed: $IDX" <<< "$out" && [ "$(agent_pane "$X2" w9:p3 me)" = "$IDX" ]'
check "a single open folder for this pane" '[ "$(grep -lx "pane: w9:p3" "$S"/open/*/SESSION.md | wc -l)" = 1 ]'
# case 5 — /clear in the same process: another conversation → old folder closed, new session
conv w9:p3 conv-X-clear
out=$(agent_pane "$X2" w9:p3 open claude); IDX2=$(agent_pane "$X2" w9:p3 me)
check "/clear: previous conversation closed « same process », new session" 'grep -q "same process" "$S/closed/$IDX/SESSION.md" && [ "$IDX2" != "$IDX" ]'
# case 6 — reopened then closed normally: never reopened; after a reboot, exact follows
agent_pane "$X2" w9:p3 close >/dev/null
reboot "$S/sealed/$IDX2/SESSION.md" "$X2" 2>/dev/null || reboot "$S/closed/$IDX2/SESSION.md" "$X2"
kill_wait "$X2"; X3=$(in_pane w9:p3); PIDS+=("$X3")
out=$(agent_pane "$X3" w9:p3 open claude); IDX3=$(agent_pane "$X3" w9:p3 me)
check "normal close never reopened" '[ "$IDX3" != "$IDX2" ] && [ ! -d "$S/open/$IDX2" ]'
check "conversation resumed after a real close → exact follows" 'grep -qx "follows: $IDX2" "$S/open/$IDX3/SESSION.md"'
# case 7 — a folder resumed then closed normally is not reopened because of its old « harness dead » line
check "resumed folder (old harness dead line) not reopened" '[ ! -d "$S/open/$IDX" ]'
# case 8 — status: process of a closed conversation recognized, not announced « without a folder »
agent_pane "$X3" w9:p3 close >/dev/null
f=$(ls "$S"/*/"$IDX3"/SESSION.md); reboot "$f" "$X3"
out=$(agent "$Q" status)
check "closed session recognized by conversation, not « without a folder »" '! sed -n "/WITHOUT a session/,/^[^ ]/p" <<< "$out" | grep -q "pid $X3 " && grep -q "pid $X3 .*session closed: $IDX3" <<< "$out"'
unset CONTINUUM_HARNESSES CONTINUUM_HERDR
fi

echo "T21 — rewritten close (two « ## For BASE »): only the last one goes to BASE"
Z=$(harness); PIDS+=("$Z"); agent "$Z" open claude >/dev/null
printf '\n## For BASE\n\nTOKEN-T21-BEFORE.\n\n## For BASE\n\nTOKEN-T21-AFTER.\n' >> "$S/open/$(folder "$Z")/SESSION.md"
agent "$Z" close >/dev/null
check "last section kept, the first one ignored" 'grep -q TOKEN-T21-AFTER "$V/BASE.md" && ! grep -q TOKEN-T21-BEFORE "$V/BASE.md"'

echo "T22 — session.sh journal: time written by the tool, text intact (backticks, $, %), before the closing sections"
J=$(harness); PIDS+=("$J"); agent "$J" open claude >/dev/null; JD=$S/open/$(folder "$J")
agent "$J" journal incident 'User: « no » — `ls` costs $HOME at 100% without %s and C:\tmp' >/dev/null 2>&1
check "journal: the line is written, text as is (backtick, dollar, percent)" 'grep -qF "[incident] — User: « no » — \`ls\` costs \$HOME at 100% without %s and C:\\tmp" "$JD/SESSION.md"'
check "journal: timestamp in the format **[YYYY-MM-DD HH:MM]**" 'grep -qE "^\*\*\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}\]\*\* \[incident\] — " "$JD/SESSION.md"'
printf '\n## For BASE\n\n- done\n' >> "$JD/SESSION.md"
agent "$J" journal fact 'added after the closing' >/dev/null 2>&1
check "journal: a late entry goes before « ## For BASE » (the merge does not copy it)" '[ "$(grep -n "added after the closing" "$JD/SESSION.md" | cut -d: -f1)" -lt "$(grep -n "^## For BASE" "$JD/SESSION.md" | cut -d: -f1)" ]'
check "journal without text: refused" '! agent "$J" journal incident >/dev/null 2>&1'

echo "T23 — messaging: send, read, read receipt, unread reported"
MA=$(harness); MB=$(harness); PIDS+=("$MA" "$MB")
agent "$MA" open claude >/dev/null; agent "$MB" open pi >/dev/null
IA=$(folder "$MA"); IB=$(folder "$MB")
agent "$MA" send "$IB" 'Hi `B`: 100% of $HOME, C:\tmp' >/dev/null 2>&1
check "send: the message arrives in the recipient's inbox" '[ "$(find "$S/open/$IB/inbox" -maxdepth 1 -name "*_from-$IA.md" | wc -l | tr -d " ")" = 1 ]'
check "send: text intact and header from" 'grep -qF "Hi \`B\`: 100% of \$HOME, C:\\tmp" "$S/open/$IB"/inbox/*_from-$IA.md && grep -q "^from: .* — $IA$" "$S/open/$IB"/inbox/*_from-$IA.md'
check "unread: the recipient sees them in status" 'agent "$MB" status | grep -q "Unread messages: 1"'
check "unread: the sender has none" '! agent "$MA" status | grep -q "Unread messages"'
out=$(agent "$MB" messages 2>&1)
check "messages: shows the content" 'grep -qF "Hi" <<< "$out" && grep -q "$IA" <<< "$out"'
check "messages: the file moves to inbox/read/, never deleted" '[ "$(find "$S/open/$IB/inbox/read" -name "*_from-$IA.md" | wc -l | tr -d " ")" = 1 ] && [ "$(find "$S/open/$IB/inbox" -maxdepth 1 -name "*_from-$IA.md" | wc -l | tr -d " ")" = 0 ]'
check "receipt: the sender gets a receipt naming the message read" '[ "$(find "$S/open/$IA/inbox" -maxdepth 1 -name "*_receipt-from-$IB.md" | wc -l | tr -d " ")" = 1 ] && grep -q "^receipt: .*_from-$IA.md$" "$S/open/$IA"/inbox/*_receipt-from-$IB.md'
agent "$MA" messages >/dev/null 2>&1
check "receipt: reading a receipt does not trigger another (no loop)" '[ "$(find "$S/open/$IB/inbox" -maxdepth 1 -name "*_receipt-*" | wc -l | tr -d " ")" = 0 ]'
kill_wait "$MB"
check "send to an absent folder: refused, message kept with the sender" '! agent "$MA" send "2026-01-01_00-00_pi-p1" "lost" >/dev/null 2>&1 && ls "$S/open/$IA"/*_undelivered-to-* >/dev/null 2>&1'

echo "T24 — resuming (close then reopen, or /clear) carries over the project the previous session was working on"
R=$(harness); PIDS+=("$R")
agent "$R" open claude >/dev/null; R1=$(folder "$R"); agent "$R" work 01_Example >/dev/null
agent "$R" close >/dev/null
out=$(agent "$R" open claude 2>&1); R2=$(folder "$R")
check "after close: the resume announces the previous session's project" 'grep -q "was working on: 01_Example" <<< "$out"'
check "after close: the declaration is carried into the new folder" 'grep -qx "working_on: 01_Example" "$S/open/$R2/SESSION.md"'
agent "$R" work 02_Other >/dev/null
out=$(agent "$R" open claude 2>&1); R3=$(folder "$R")
check "/clear (without close): the projects are carried over" 'grep -qx "working_on: 01_Example" "$S/open/$R3/SESSION.md" && grep -qx "working_on: 02_Other" "$S/open/$R3/SESSION.md" && grep -q "was working on: 01_Example 02_Other" <<< "$out"'
check "a carried declaration is not duplicated" '[ "$(grep -c "^working_on: 01_Example$" "$S/open/$R3/SESSION.md")" = 1 ]'
R4P=$(harness); PIDS+=("$R4P"); agent "$R4P" open claude >/dev/null
check "first session: nothing to carry" '! grep -q "^working_on:" "$S/open/$(folder "$R4P")/SESSION.md"'

echo "T25 — two simultaneous opens on the same stale folder: none dies, only one closes it"
kill_wait "$R4P"
V1=$(harness); V2=$(harness); PIDS+=("$V1" "$V2")
agent "$V1" open claude >/dev/null 2>&1; IDV=$(folder "$V1"); kill_wait "$V1"
sA=$(mktemp); sB=$(mktemp)
agent "$V2" open pi > "$sA" 2>&1 & W2=$(harness); PIDS+=("$W2"); agent "$W2" open pi > "$sB" 2>&1 & wait
check "both opens finished and opened their session" 'grep -q "Session opened" "$sA" && grep -q "Session opened" "$sB"'
check "stale folder closed once, single note" '[ "$(cat "$S/closed/$IDV/SESSION.md" "$S/sealed/$IDV/SESSION.md" 2>/dev/null | grep -c "Closed after the fact")" = 1 ]'
rm -f "$sA" "$sB"

echo "T26 — folder without SESSION.md: reported, not taken for a session"
mkdir -p "$S/open/2026-01-01_00-00_leftover"
check "status says « without SESSION.md » instead of crashing" 'agent "$V2" status | grep -q "2026-01-01_00-00_leftover.*folder without SESSION.md"'
rmdir "$S/open/2026-01-01_00-00_leftover"

echo "T27 — process coming from a conversation fork (Claude Code in the background): reported, never silent"
if [ ! -r /proc/self/cmdline ]; then skip "another process's command line unreadable"; else
PM=$(harness); PIDS+=("$PM")
CONV_PARENT=aaaaaaaa-1111-2222-3333-444444444444
agent "$PM" open claude >/dev/null 2>&1
IDM=$(folder "$PM"); f=$S/open/$IDM/SESSION.md
sed "s|^conversation: .*|conversation: $CONV_PARENT|" "$f" > "$f.tmp" && mv "$f.tmp" "$f"   # outside herdr/cmux the ritual writes no identifier: we set it
# a single process (no shell + sleep: the child would stay orphaned) whose command line is that of a fork
FF=$(mktemp -u); mkfifo "$FF"   # the read waits on a pipe opened read-write: it never returns (stdin of a background job = /dev/null, immediate EOF)
bash -c 'read -t 3600 <> "$1"' _ "$FF" --fork-session --resume "/home/x/.claude/projects/p/$CONV_PARENT.jsonl" >/dev/null 2>&1 &
PF=$!; PIDS+=("$PF"); sleep 0.3
out=$(agent "$PF" open claude 2>&1)
check "open says the process is a fork and names the original conversation's folder" 'grep -q "fork of conversation" <<< "$out" && grep -q "$IDM" <<< "$out"'
check "the fork still gets its own folder" 'grep -q "Session opened:" <<< "$out"'
out2=$(agent "$PM" open claude 2>&1)
kill_wait "$PF"; rm -f "$FF"
check "a normal process is not reported as a fork" '! grep -q "fork of conversation" <<< "$out2"'
fi

echo "T28 — environment detection: OS, Termux, multiplexer (panes)"
mx() { (unset HC_TERMINAL_ID HC_SOCKET HERDR_PANE_ID TMUX_PANE CMUX_SURFACE_ID ZELLIJ_PANE_ID STY; env "$@" bash -c '. "$0/tools/lib.sh"; . "$0/tools/env.sh"; current_multiplexer' "$V"); }
check "no multiplexer: « none »" '[ "$(mx)" = none ]'
check "tmux recognised, with its pane" '[ "$(mx TMUX_PANE=%7)" = "tmux %7" ]'
check "zellij recognised" '[ "$(mx ZELLIJ_PANE_ID=4)" = "zellij 4" ]'
check "screen recognised" '[ "$(mx STY=123.pts-0.h)" = "screen 123.pts-0.h" ]'
check "cmux recognised" '[ "$(mx CMUX_SURFACE_ID=abc-def)" = "cmux abc-def" ]'
check "Herdr Core detected" '[ "$(mx HC_TERMINAL_ID=t7)" = "herdr-core t7" ]'
check "herdr takes priority over tmux (tmux launched inside a herdr pane)" '[ "$(mx HERDR_PANE_ID=w1:p2 TMUX_PANE=%7)" = "herdr w1:p2" ]'
TX=$(harness); PIDS+=("$TX")
out=$(TMUX_PANE=%5 CONTINUUM_PID=$TX bash "$V/tools/session.sh" open claude 2>&1)
check "open announces the detected environment" 'grep -q "^Environment: .*panes: tmux (%5)" <<< "$out"'
check "the session header carries the environment and the pane" 'f=$(grep -l "^pane: %5$" "$S"/open/*/SESSION.md) && grep -q "^environment: .*panes: tmux (%5)" "$f"'
check "session.sh env: full report" 'agent "$J" env | grep -q "^System " && agent "$J" env | grep -q "^Panes "'
if [ "$(uname -s)" != Linux ] || [ "$(uname -o 2>/dev/null)" = Android ]; then skip "Termux detection tested from an ordinary Linux"; else
os() { (unset TERMUX_VERSION PREFIX CONTINUUM_FORCE_OS; env "$@" bash -c '. "$0/tools/lib.sh"; echo $CONTINUUM_OS' "$V"); }
check "ordinary Linux: linux layer" '[ "$(os)" = linux ]'
check "TERMUX_VERSION → android layer" '[ "$(os TERMUX_VERSION=0.118)" = android ]'
check "Termux PREFIX → android layer" '[ "$(os PREFIX=/data/data/com.termux/files/usr)" = android ]'
check "env names Termux and warns about a folder in shared storage" 'r=$(unset CONTINUUM_FORCE_OS; TERMUX_VERSION=1 CONTINUUM_FORCE_OS=android bash -c ". \"$V/tools/lib.sh\"; . \"$V/tools/env.sh\"; ROOT=/storage/emulated/0/Continuum; environment_detail"); grep -q "^System .*: termux" <<< "$r" && grep -q "shared storage" <<< "$r" && grep -q "wake-lock" <<< "$r"'

echo "T29 — Android (Termux) layer, played on this Linux: /proc directly, without ps, pgrep or /proc/stat"
export CONTINUUM_FORCE_OS=android CONTINUUM_HARNESSES=sleep
check "boot_id readable" '[ -n "$(bash -c ". \"$V/tools/lib.sh\"; boot_id")" ]'
AN1=$(harness); AN2=$(harness); PIDS+=("$AN1" "$AN2")
agent "$AN1" open claude >/dev/null 2>&1; agent "$AN2" open pi >/dev/null 2>&1
check "android: two live agents see each other" 'agent "$AN1" status | grep -q "pi-p$AN2.*alive"'
check "android: parent chain read from /proc (the test shell is an ancestor of bash)" 'bash -c ". \"$V/tools/lib.sh\"; parent_chain" | grep -q "^[0-9][0-9]* "'
check "android: pids_named finds a process by its exact name (alternation)" 'bash -c ". \"$V/tools/lib.sh\"; pids_named \"foo|sleep\"" | grep -qx "$AN1"'
check "android: pids_named accepts only the exact name" '! bash -c ". \"$V/tools/lib.sh\"; pids_named \"slee\"" | grep -qx "$AN1"'
check "android: harness_update returns « binary|ctime|start » without /proc/stat" 'bash -c ". \"$V/tools/lib.sh\"; harness_update $AN1" | grep -qE "^/.*\|[0-9]+\|[0-9]+$"'
IDAN=$(folder "$AN1"); kill_wait "$AN1"
agent "$AN2" open pi >/dev/null 2>&1
check "android: killed agent → folder closed « harness dead »" 'grep -q "harness dead" "$S/closed/$IDAN/SESSION.md" || grep -q "harness dead" "$S/sealed/$IDAN/SESSION.md"'
unset CONTINUUM_FORCE_OS CONTINUUM_HARNESSES
fi

echo "T30 — pane_of: herdr, tmux, cmux, zellij, screen read from a process's environment"
if [ ! -r /proc/self/environ ]; then skip "another process's environment unreadable"; else
pane_for() { local p; p=$(env -u HERDR_PANE_ID -u TMUX_PANE -u CMUX_SURFACE_ID -u ZELLIJ_PANE_ID -u STY "$@" sleep 3600 >/dev/null 2>&1 & echo $!); PIDS+=("$p"); sleep 0.3; bash -c '. "$0/tools/lib.sh"; pane_of "$1"' "$V" "$p"; }
check "tmux: raw id" '[ "$(pane_for TMUX_PANE=%9)" = %9 ]'
check "zellij: zellij:<n>" '[ "$(pane_for ZELLIJ_PANE_ID=2)" = zellij:2 ]'
check "cmux: cmux:<surface>" '[ "$(pane_for CMUX_SURFACE_ID=u-1)" = cmux:u-1 ]'
check "screen: screen:<session>" '[ "$(pane_for STY=5.pts-1.h)" = screen:5.pts-1.h ]'
check "none: empty" '[ -z "$(pane_for)" ]'
fi

echo "T31 — 2026-12-22 catch-up: merge without end:, bracketed journal, work in header, bullets, budget, project guard"
mkdir -p "$S/closed/2020-01-01_00-00_claude-p0"
printf '# Session x\n\nstart: 2020-01-01 00:00\nharness: claude\nmodel: \npane: none\nenvironment: linux\nfingerprint: x\nconversation: \nfollows: \n\n## Log\n\nclosed without an End section or end field\n' > "$S/closed/2020-01-01_00-00_claude-p0/SESSION.md"
CONTINUUM_PID=$$ bash "$V/tools/consolidate.sh" >/dev/null 2>&1; r=$?
check "merge: a folder closed without end: no longer blocks (code 0, sealed)" '[ $r = 0 ] && [ -d "$S/sealed/2020-01-01_00-00_claude-p0" ]'
K31=$(harness); PIDS+=("$K31"); agent "$K31" open claude >/dev/null; K31D=$S/open/$(folder "$K31")
agent "$K31" journal '[incident]' 'double bracket' >/dev/null
check "journal: bracketed type written once" 'grep -q "\[incident\] — double bracket" "$K31D/SESSION.md" && ! grep -q "\[\[incident\]\]" "$K31D/SESSION.md"'
printf '\n## Learned\n\n- **TOKEN-T31** — rule.\n' >> "$K31D/SESSION.md"
agent "$K31" work 01_T31 >/dev/null
check "work: the declaration precedes the first section" '[ "$(grep -n -m1 "^working_on: 01_T31$" "$K31D/SESSION.md" | cut -d: -f1)" -lt "$(grep -n -m1 "^## " "$K31D/SESSION.md" | cut -d: -f1)" ]'
agent "$K31" close >/dev/null
check "merge: the declaration is not copied into DIRECTIVES" 'grep -q TOKEN-T31 "$V/DIRECTIVES.md" && ! grep -q "working_on: 01_T31" "$V/DIRECTIVES.md"'
printf '# OBSERVATIONS\n\n**[2026-01-01 00:00]** [incident] — a\n- **[2026-01-01 00:01]** [lesson] — b\n- **[2026-01-01 00:02]** [lesson] [graduated] — c\n' > "$V/OBSERVATIONS.md"
L31=$(harness); PIDS+=("$L31")
check "threshold: bulleted observations count" 'CONTINUUM_OBS_THRESHOLD=2 agent "$L31" open claude | grep -q "Unconsolidated observations: 2 "'
check "startup above budget → reported" 'CONTINUUM_STARTUP_BUDGET=1024 agent "$L31" open claude | grep -q "^Startup: .* (budget 1 KB)"'
check "startup below budget → nothing" '! CONTINUUM_STARTUP_BUDGET=99999999 agent "$L31" open claude | grep -q "^Startup:"'
G31=$V/007_Guard; mkdir -p "$G31/tools"
printf '#!/usr/bin/env bash\nread -r f\ncase $f in *.forbidden) echo refused >&2; exit 1;; esac\n' > "$G31/tools/guard-commit.sh"; chmod +x "$G31/tools/guard-commit.sh"
echo x > "$G31/a.forbidden"; git -C "$V" add "$G31/a.forbidden"
check "pre-commit: the 007_Guard project guard refuses" '! git -C "$V" commit -q -m g 2>/dev/null'
check "pre-commit: 3-digit project recognised, --no-verify passes" 'git -C "$V" commit -q --no-verify -m g2'

echo "T8 — 50 concurrent >> appends (lines of 1000 characters)"
# 1000: on macOS, bash 3.2 writes a line in chunks of 1024 bytes — beyond that, two concurrent appends can
# split each other (a chunk of exactly 1024 bytes moved into another line).
# On Windows (MSYS), O_APPEND is not atomic between processes: 2 lines out of 50 interleaved in CI.
# Continuum does not depend on it: each agent only appends to its own log, the shared files are only
# written under lock. Documented limit (protocols/installation.md).
if [ "$CONTINUUM_OS" = windows ]; then skip "concurrent appends to the same file not atomic"; else
f=$V/appends.txt
for i in $(seq 1 50); do ( printf "L%02d:%s\n" $i "$(head -c 1000 /dev/zero | tr '\0' x)" >> "$f" ) & done; wait
# awk and not grep x{1000}: BSD grep (macOS) caps repetitions at 255
intact() { awk 'length($0) == 1004 && /^L[0-9][0-9]:x+$/' "$f" | wc -l | tr -d ' '; }
check "50 lines, all intact" '[ "$(wc -l < "$f")" -eq 50 ] && [ "$(intact)" = 50 ]' \
  'echo "lines: $(wc -l < "$f"), intact: $(intact)"; echo "lengths (count × length):"; awk "{print length}" "$f" | sort -n | uniq -c | head -8'
fi

if command -v python3 >/dev/null && command -v timeout >/dev/null; then
echo "T32 — pane launch, read, send and wait"
FC=$V/.fauxcmux; printf '#!/usr/bin/env bash\ncase $1 in new-split) [ -n "${FAUX_REFUS:-}" ] && { echo refus; exit 1; }; echo "OK surface:42 pane:1 workspace:1";; read-screen) cat "$FAUX_ECRAN";; esac\n' > "$FC"; chmod +x "$FC"
printf 'Claude Code\n> consigne\n' > "$V/.ecran-ok"; printf 'Do you trust the files in this folder?\nEnter to confirm\n' > "$V/.ecran-bloque"
pl() { CMUX_BIN=$FC PANE_LANCER_DELAI=0 FAUX_ECRAN=$1 bash "$V/tools/pane-launch.sh" x; }
check "started → status 0 and wait command" 'o=$(pl "$V/.ecran-ok"); [ $? = 0 ] && grep -q "wait-agent.sh surface:42" <<< "$o"'
check "trust prompt → status 3, BLOCKED" 'o=$(pl "$V/.ecran-bloque"); [ $? = 3 ] && grep -q "BLOCKED" <<< "$o"'
check "cmux launch failure → status 2" 'FAUX_REFUS=1 pl "$V/.ecran-ok" >/dev/null 2>&1; [ $? = 2 ]'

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
ph() { PATH="$V/.fauxherdr:$PATH" HC_TERMINAL_ID=t1 PANE_LANCER_DELAI=0 FAUX_LABEL=$FAUX_LABEL FAUX_ECRAN=$1 bash "$V/tools/pane-launch.sh" x; }
check "visible Herdr pane → same wait command" 'o=$(ph "$V/.ecran-ok"); [ $? = 0 ] && grep -q "wait-agent.sh t42" <<< "$o"'
check "blocked Herdr pane → status 3" 'ph "$V/.ecran-bloque" >/dev/null; [ $? = 3 ]'
FAUX_APP_PRESENT='{"spaces":[{"id":"essai","tabs":[{"terminals":[{"terminal":"t1"}]}]}]}'
check "Herdr resolves the app space without a label" 'FAUX_LABEL="" FAUX_APP=$FAUX_APP_PRESENT ph "$V/.ecran-ok" >/dev/null'
check "no Herdr App space → status 2" 'FAUX_LABEL="" ph "$V/.ecran-ok" >/dev/null 2>&1; [ $? = 2 ]'
check "failed Herdr read → status 2 with no startup notice" 'o=$(ph "$V/.introuvable" 2>&1); [ $? = 2 ] && ! grep -q "Started" <<< "$o"'
check "failed cmux read → status 2" 'pl "$V/.introuvable" >/dev/null 2>&1; [ $? = 2 ]'
check "Herdr wait complete → status 0" 'PATH="$V/.fauxherdr:$PATH" FAUX_ATTENTE=\{\"ended\":true\} bash "$V/tools/wait-agent.sh" t42 2'
check "Herdr wait timed out → status 124" 'PATH="$V/.fauxherdr:$PATH" FAUX_ATTENTE=\{\"reason\":\"timeout\"\} bash "$V/tools/wait-agent.sh" t42 2; [ $? = 124 ]'
check "prompt sent to the requested Herdr terminal" 'PATH="$V/.fauxherdr:$PATH" bash "$V/tools/pane.sh" send t42 "deux mots" | grep -qx "send t42 deux mots"'
else skip "pane commands require Python 3 and GNU timeout"; fi

echo
echo "Result: $ok OK, $ko KO"
exit $ko
