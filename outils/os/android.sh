# Couche OS Android (Termux, ou proot-distro sur Android) — sourcée par outils/lib.sh.
# Noyau Linux, donc /proc, mais : depuis Android 8, /proc/stat est illisible ; seuls les process du même
# utilisateur sont visibles (suffisant : tous les agents lancés dans Termux partagent le même) ; pas de
# systemd ; `ps` et `pgrep` peuvent être ceux, limités, du système. Tout est donc lu directement dans
# /proc/<pid>/{stat,comm,environ,cwd}. Le reste (stat, date, readlink) vient de coreutils (paquet Termux).
. "$RACINE/outils/os/linux.sh"

# Illisible (rare) : « inconnu ». La vivacité repose alors sur pid + heure de démarrage, qui ne peuvent
# pas coïncider après un redémarrage du téléphone.
boot_id() { cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo inconnu; }

ppid_de() { sed 's/.*) //' "/proc/$1/stat" 2>/dev/null | cut -d' ' -f2; }
nom() { cat "/proc/$1/comm" 2>/dev/null; }
chaine_parents() {
  local p=$$
  while p=$(ppid_de "$p") && [ -n "$p" ] && [ "$p" -gt 1 ]; do echo "$p $(nom "$p")"; done
}

# pgrep -x <a|b|c> sans pgrep : nom exact de process parmi une alternation
pids_nommes() {
  local d c
  for d in /proc/[0-9]*; do
    c=$(cat "$d/comm" 2>/dev/null) || continue
    [[ $c =~ ^($1)$ ]] && echo "${d#/proc/}"
  done
  return 0
}

# « binaire|ctime|début du process » (époques). Pas de /proc/stat (btime) : début = maintenant − uptime + démarrage.
maj_harnais() {
  local bin up clk
  bin=$(command -v "$(nom "$1")") || return 0
  bin=$(readlink -f "$bin") || return 0
  up=$(cut -d' ' -f1 /proc/uptime 2>/dev/null | cut -d. -f1); [ -n "$up" ] || return 0
  clk=$(getconf CLK_TCK 2>/dev/null) || clk=100
  echo "$bin|$(stat -c %Z "$bin")|$(( $(date +%s) - up + $(starttime "$1") / clk ))"
}
