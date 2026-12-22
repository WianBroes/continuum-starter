# Environment detection — sourced by session.sh and install.sh, after lib.sh.
# What changes the agent's behaviour: where it runs (OS, Termux), in which multiplexer (panes),
# what the machine can do. Read from the current shell's environment (inherited from the harness):
# works on every OS. Details and what to do about it: protocols/environment.md.

# current_multiplexer — « type pane » of the terminal this shell runs in, « none » otherwise.
# Order: herdr, tmux, cmux, zellij, screen (one launched inside another: the innermost wins).
current_multiplexer() {
  if [ -n "${HERDR_PANE_ID:-}" ]; then echo "herdr $HERDR_PANE_ID"
  elif [ -n "${TMUX_PANE:-}" ]; then echo "tmux $TMUX_PANE"
  elif [ -n "${CMUX_SURFACE_ID:-}" ]; then echo "cmux $CMUX_SURFACE_ID"
  elif [ -n "${HC_TERMINAL_ID:-}" ]; then echo "herdr-core $HC_TERMINAL_ID"
  elif [ -n "${ZELLIJ_PANE_ID:-}" ]; then echo "zellij $ZELLIJ_PANE_ID"
  elif [ -n "${STY:-}" ]; then echo "screen $STY"
  else echo none; fi
}

# current_pane — same format as pane_of (OS layer): raw id for herdr and tmux, « type:id » for the others, « none »
current_pane() {
  local mx; mx=$(current_multiplexer)
  case ${mx%% *} in none) echo none ;; herdr|herdr-core|tmux) echo "${mx#* }" ;; *) echo "${mx%% *}:${mx#* }" ;; esac
}

# environment_os — readable name: linux, macos, windows, termux, android (proot or other, without Termux)
environment_os() {
  if [ "$CONTINUUM_OS" = android ]; then
    if [ -n "${TERMUX_VERSION:-}" ] || case ${PREFIX:-} in */com.termux/*) true ;; *) false ;; esac; then echo termux; else echo android; fi
  else echo "$CONTINUUM_OS"; fi
}

# available <command…> — those that are installed, separated by spaces
available() {
  local c out=""
  for c in "$@"; do if command -v "$c" >/dev/null 2>&1; then out="$out$c "; fi; done
  echo "${out% }"
}

# short one-line summary: session header and welcome line
environment_summary() {
  local mx; mx=$(current_multiplexer)
  printf '%s · %s · panes: %s' "$(environment_os)" "$(uname -m)" "$([ "$mx" = none ] && echo none || echo "${mx%% *} (${mx#* })")"
}

# environment_detail — full report (session.sh env): facts, then actionable remarks
environment_detail() {
  local mx os w=""
  mx=$(current_multiplexer); os=$(environment_os)
  echo "System       : $os ($(uname -s) $(uname -r), $(uname -m)), bash $BASH_VERSION"
  if [ "$mx" = none ]; then echo "Panes        : none"; else echo "Panes        : ${mx%% *}, pane ${mx#* }"; fi
  echo "Multiplexers installed: $(available herdr hc cmux tmux zellij screen | sed 's/^$/none/')"
  echo "Tools        : $(available git ps pgrep timeout flock awk sed ssh systemctl gh | sed 's/^$/—/')"
  [ -z "${SSH_CONNECTION:-}" ] || echo "SSH session  : yes (remote machine)"
  case $os in
    termux)
      echo "Termux       : notify the user → $(command -v termux-notification >/dev/null && echo 'termux-notification (installed)' || echo 'termux-api package (not installed)')"
      case $ROOT in
        /storage/*|/sdcard/*|*/storage/shared/*|*/storage/emulated/*)
          w="$w
WARNING: this folder is in Android shared storage (no execute permission, links and locks unreliable) — move it to Termux's home folder (~)." ;;
      esac
      command -v pgrep >/dev/null || w="$w
To install: pkg install procps (detection of active agents without a session folder)."
      command -v timeout >/dev/null || w="$w
To install: pkg install coreutils."
      w="$w
Android may kill Termux in the background: termux-wake-lock keeps the processor awake; a session whose agent was killed is closed « harness dead » at the next start, with no loss (the log is written as you go). See protocols/environment.md." ;;
    android)
      w="$w
Android without Termux (proot?): /proc may be restricted — if « Harness PID not found », set CONTINUUM_PID." ;;
  esac
  [ "${mx%% *}" = none ] && [ "$(available tmux zellij herdr hc cmux)" != "" ] &&
    w="$w
No pane here, but a multiplexer is installed ($(available herdr hc cmux tmux zellij)): visible parallel work is possible by launching the agent inside it (protocols/environment.md)."
  [ -z "$w" ] || printf 'Remarks:%s\n' "$w"
}
