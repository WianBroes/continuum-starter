# Protocol — Environment: phone (Termux) and panes

> Not loaded by default. Trigger (`AGENTS.md` §0): the `Environment: …` line shown by `session.sh open` shows **termux** or **android**, or a **multiplexer** (herdr, tmux, cmux, zellij, screen); or the agent is about to launch parallel work. Details at any time: `bash tools/session.sh env`.

Continuum does not guess the environment from memory: `tools/env.sh` reads it (environment variables of the shell, `uname`, commands present) and `tools/lib.sh` picks the OS layer (`tools/os/<linux|macos|windows|android>.sh`). The agent adapts its conduct; the scripts only do mechanical steps.

## Termux (Android)

**What is detected**: `TERMUX_VERSION`, `PREFIX` as `…/com.termux/…`, `uname -o` = Android, or an « android » kernel (proot-distro on a phone: treated as Android, with an extra remark). The `android.sh` layer reads everything in `/proc/<pid>/` (Android's `ps`/`pgrep` are limited, `/proc/stat` is unreadable since Android 8); it only sees processes of the same user — enough, every agent launched in Termux shares it.

**Setup** (once): `pkg install git coreutils findutils gawk grep sed procps util-linux tar`; `tmux` if you want panes; `termux-api` (+ the Termux:API app) for notifications. Put this folder in `~` (Termux's home folder), **never** in shared storage (`~/storage`, `/sdcard`): no execute permission, no links, unreliable locks and `git` — `session.sh env` warns if that is the case.

**What to do**
- **Android kills background apps** (and, since Android 12, Termux child processes that use too much). `termux-wake-lock` (or Termux's « Acquire wakelock » notification) keeps the processor awake; without it, a long task stops when the screen locks. If the agent is killed: nothing is lost — the log is written as you go —, but the session is closed « harness dead » at the next opening, **without `## For BASE`**. So: **close before leaving**, log at each commit.
- **No systemd** (`systemctl` absent): a background service is started by hand (`tmux`, `nohup`) or through `termux-services`. Assume nothing about a unit registry.
- **Notify the user** of a finished task or a decision awaited: `termux-notification --title "…" --content "…"` if present (`session.sh env` report), otherwise say it in the reply.
- **Narrow screen**: short replies, avoid tables and long lines; the user reads on a phone. One agent at a time in general (battery, memory); several only if asked.
- **Keyboard**: the user types little and badly on a phone — a multiple-choice question beats an open one.
- **Battery / network**: no heavy task or big download without saying so; the mobile network drops.
- **Harness**: under Termux, an agent written in Node often shows up as `node` (or its own name if the program renames its process). If « Harness PID not found » or the agent is not recognized as active: `CONTINUUM_PID` (pid of the agent) and `CONTINUUM_HARNESSES=node|claude|pi|…` (names to watch, separated by `|`).
- **proot-distro** (Debian/Ubuntu inside Termux): `/proc` there is the phone's, Android detection goes through the kernel; if a command of the layer fails, try `CONTINUUM_FORCE_OS=linux`.

## Panes (multiplexers)

**What is detected** (innermost wins): `HERDR_PANE_ID` → herdr; `TMUX_PANE` → tmux; `CMUX_SURFACE_ID` → cmux; `ZELLIJ_PANE_ID` → zellij; `STY` → screen. The pane is written in the header of `SESSION.md` (`pane:`) and, for herdr, tmux, zellij, in the session id.

**One pane = one agent.** Two panes that run the ritual give two sessions; they see each other (`session.sh status`) and can write to each other (`protocols/messaging.md`). Agent launched in a pane, never « the active one »: always target a pane **by its identifier**.

**Conversation resumed after a reboot**: reading the conversation identifier is only possible under **herdr** (the agent's integration installed: `herdr integration status`) and **cmux** (`cmux hooks setup <agent>`). Under tmux, zellij, screen or without a multiplexer: no identifier, the pre-reboot session is closed « harness dead » (normal behaviour, nothing is lost).

**Visible parallel work**: a search or a long sub-task can open in a neighbouring pane rather than in an invisible sub-agent — the user watches it work, and it outlives the agent's context. Outside a multiplexer: sub-agent as before.

**Shared commands for cmux and Herdr Core with Herdr App**. Run `bash tools/pane-launch.sh "<command>"`
and keep the target it prints (`surface:N` or `tN`). Use `bash tools/pane.sh read <target>`,
`bash tools/pane.sh send <target> "<prompt>"`, `bash tools/wait-agent.sh <target>` and
`bash tools/pane.sh close <target>`. The launcher reports a blocked prompt (exit 3) or a failed launch/read (exit 2).
Herdr Core is detected via `HC_TERMINAL_ID`. Its terminal must belong to a Herdr App space for a visible launch.
Herdr Core does not provide the agent conversation identifier used to reattach a session after reboot.
These commands require Bash, Python 3 and GNU `timeout`, plus the chosen multiplexer.

| | Open a pane running `<command>` | Read its screen | Write to it |
|---|---|---|---|
| **tmux** | `tmux split-window -h '<command>'` (`-P -F '#{pane_id}'` to get the id) | `tmux capture-pane -p -t %N` | `tmux send-keys -t %N '<text>' Enter` |
| **zellij** | `zellij run -d right -- <command>` (returns the id `terminal_N`) | `zellij action dump-screen -p terminal_N` | `zellij action write-chars` (targeted pane: focus required) |
| **herdr** | `herdr pane split --pane $HERDR_PANE_ID …` (see `herdr pane split --help`) | `herdr pane read <id>` | `herdr pane send-text <id> '<text>'` |
| **screen** | `screen -X screen <command>` (new window) | `screen -X hardcopy <file>` | `screen -X stuff '<text>\n'` |

**Rules for delegated work** (agent launched in another pane, or another tool):
- Instruction for a search or check: « **read-only — no command that writes, installs or restores**; only `--help` and reading ». Re-read its report before believing its claims.
- An agent that asks a question does not end its turn: ask it to write the question in a file (`QUESTION.md`, options, recommendation) and to **end its turn**; watch the pane's screen rather than assume.
- Typing into another agent's pane is **not** a message channel (no reply, indistinguishable from the user's keystrokes): to talk to a session, `session.sh send`.
- A process launched in an ordinary pane dies with the pane (or the app); for a long job to survive closing the terminal: tmux or herdr (persistent server), `nohup`, or — under Termux — `tmux` + `termux-wake-lock`.
- Tell the user a long job is done: the multiplexer's notification if it has one (`cmux notify`, `herdr notification …`), `termux-notification` under Termux, otherwise in the reply.

## Known limits

- Detection reads the agent's shell environment: an agent launched by a service or `cron` has no pane variables.
- Android layer tested by replaying its functions on an ordinary Linux (`tests.sh`, T29); **not yet proven on a real phone** — note it in `## STATUS +` at the first try (Android version, Termux version, installer result).
- Zellij, screen: detected and documented, never proven with a real agent.
