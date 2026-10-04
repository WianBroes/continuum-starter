# Android OS layer (Termux, or proot-distro on Android) — sourced by tools/lib.sh.
# Linux kernel, so /proc, but: since Android 8, /proc/stat is unreadable; only processes of the same
# user are visible (enough: every agent launched in Termux shares it); no systemd; `ps` and `pgrep` may be
# the limited system ones. So everything is read directly in /proc/<pid>/{stat,comm,environ,cwd}.
# The rest (stat, date, readlink) comes from coreutils (Termux package).
. "$ROOT/tools/os/linux.sh"

# Unreadable (rare): « unknown ». Liveness then rests on pid + start time, which cannot
# coincide after a reboot of the phone.
boot_id() { cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo unknown; }

ppid_of() { sed 's/.*) //' "/proc/$1/stat" 2>/dev/null | cut -d' ' -f2; }
proc_name() { cat "/proc/$1/comm" 2>/dev/null; }
parent_chain() {
  local p=$$
  while p=$(ppid_of "$p") && [ -n "$p" ] && [ "$p" -gt 1 ]; do echo "$p $(proc_name "$p")"; done
}

# pgrep -x <a|b|c> without pgrep: exact process name among an alternation
pids_named() {
  local d c
  for d in /proc/[0-9]*; do
    c=$(cat "$d/comm" 2>/dev/null) || continue
    [[ $c =~ ^($1)$ ]] && echo "${d#/proc/}"
  done
  return 0
}

# « binary|ctime|process start » (epochs). No /proc/stat (btime): start = now − uptime + start time.
harness_update() {
  local bin up clk
  bin=$(command -v "$(proc_name "$1")") || return 0
  bin=$(readlink -f "$bin") || return 0
  up=$(cut -d' ' -f1 /proc/uptime 2>/dev/null | cut -d. -f1); [ -n "$up" ] || return 0
  clk=$(getconf CLK_TCK 2>/dev/null) || clk=100
  echo "$bin|$(stat -c %Z "$bin")|$(( $(date +%s) - up + $(starttime "$1") / clk ))"
}
