#!/bin/bash
# Nightly update of the Claude Code and Codex CLIs on Linux (user install, no root).
# A new version is used only after it passed the checks here; otherwise the current version stays.
#   cli-autoupdate.sh            update what is needed
#   cli-autoupdate.sh status     show versions and the last log lines
#
# Checks before a new version is used:
#   Claude Code  `claude update`, then a one-line conversation (haiku). If that fails, the previous version is linked back.
#   Codex        the release tarball is downloaded from GitHub and its sha256 is compared with the release's digest,
#                then: it runs on this CPU (older CPUs without AVX have crashed with SIGILL on new releases),
#                it can read and write the work folder in its sandbox, and a one-line conversation works.
#                Optionally (CODEX_SANDBOX_CHECKS=on) the sandbox must still block secrets, the home folder and the network.
#   Codex daemon (remote control) is moved to the new CLI version only when it is connected and idle, and rolled back
#                if it does not reconnect.
# The Codex daemon and the claude-rc service are not touched while they were used within the last hour.
#
# Settings: ~/.config/cli-autoupdate.conf (KEY=value lines, all optional)
#   WORKDIR=/path                  folder the Codex sandbox checks use (default: $HOME)
#   PARTS="claude codex daemon claude_rc"
#   CODEX_SANDBOX_CHECKS=on|off    default off; turn on if your Codex profile denies network and home writes
#   RESTART_CLAUDE_RC=on|off       default off; on = restart claude-rc.service when it runs an old claude binary
#   CLAUDE_RC_UNIT=claude-rc.service
#   CODEX_ASSET=<file name>        release package to download (default: picked from uname -m)
# State: ~/.local/state/cli-autoupdate/ (update.log, tries_*, codex_prev). No login data is read or logged.
# Needs: bash, curl, jq, flock, sha256sum, tar, sort -V. Codex is installed under ~/.local/share/codex/<version>
# and ~/.local/bin/codex is a symlink to the version in use.
set -u
export PATH="$HOME/.local/bin:/usr/local/bin:/usr/bin:/bin"
export XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
# The CLIAU_* overrides are for tests only.
CONF="${CLIAU_CONF:-$HOME/.config/cli-autoupdate.conf}"
setting() { local v; v="$(grep -E "^$1=" "$CONF" 2>/dev/null | tail -n 1 | cut -d= -f2-)"; v="${v%\"}"; v="${v#\"}"; echo "${v:-$2}"; }
BIN="${CLIAU_BIN:-$HOME/.local/bin}"
SHARE="${CLIAU_SHARE:-$HOME/.local/share/codex}"
STATE="${CLIAU_STATE:-$HOME/.local/state/cli-autoupdate}"
API="${CLIAU_API:-https://api.github.com/repos/openai/codex/releases/latest}"
PARTS="${CLIAU_PARTS:-$(setting PARTS 'claude codex daemon claude_rc')}"
MIN_AGE_H="${CLIAU_MIN_AGE_H:-24}"      # a Codex release younger than this waits (broken releases are usually replaced fast)
WORK="$(setting WORKDIR "$HOME")"
SANDBOX_CHECKS="$(setting CODEX_SANDBOX_CHECKS off)"
RESTART_CLAUDE_RC="$(setting RESTART_CLAUDE_RC off)"
CLAUDE_RC_UNIT="$(setting CLAUDE_RC_UNIT claude-rc.service)"
MAX_TRIES=3
case "$(uname -m)" in
  x86_64) ASSET=codex-package-x86_64-unknown-linux-musl.tar.gz ;;
  aarch64|arm64) ASSET=codex-package-aarch64-unknown-linux-musl.tar.gz ;;
  *) ASSET="" ;;
esac
ASSET="$(setting CODEX_ASSET "$ASSET")"   # the release file name, if yours differs

mkdir -p "$STATE" "$SHARE" || exit 1
LOG="$STATE/update.log"
[ -f "$LOG" ] && [ "$(stat -c %s "$LOG")" -gt 524288 ] && mv -f "$LOG" "$LOG.1"
log() { echo "$(date '+%F %T') $*" | tee -a "$LOG"; }
ver() { timeout 30 "$1" --version < /dev/null 2>/dev/null | grep -o -E '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1; }
isver() { [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; }
newer() { [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | tail -n 1)" = "$1" ]; }   # $1 newer than $2
tries() { cat "$STATE/tries_$1" 2>/dev/null || echo 0; }
count_try() { echo $(( $(tries "$1") + 1 )) > "$STATE/tries_$1"; }
link() { ln -sfn "$1" "$2.new.$$" && mv -Tf "$2.new.$$" "$2"; }

if [ "${1:-}" = status ]; then
  echo "claude $(ver "$BIN/claude")  codex $(ver "$BIN/codex")  workdir=$WORK  restart_claude_rc=$RESTART_CLAUDE_RC"
  tail -n 12 "$LOG" 2>/dev/null; exit 0
fi
exec 9>>"$STATE/lock"; flock -n 9 || { log "another update is running; exit"; exit 0; }
# The work folder may be a network mount that appears a little after boot.
for i in 1 2 3 4 5 6; do [ -d "$WORK" ] && break; sleep 10; done
[ -d "$WORK" ] || { log "work folder $WORK is not there; nothing done"; exit 1; }

# Busy = a conversation was written to within the last 60 minutes (looked at before our own checks run)
busy() { [ -n "$(find "$1" -name '*.jsonl' -mmin -60 -print -quit 2>/dev/null)" ]; }
CX_BUSY="${CLIAU_CX_BUSY:-}"; [ -n "$CX_BUSY" ] || { busy "$HOME/.codex/sessions" && CX_BUSY=1 || CX_BUSY=0; }
CL_BUSY="${CLIAU_CL_BUSY:-}"; [ -n "$CL_BUSY" ] || { busy "$HOME/.claude/projects" && CL_BUSY=1 || CL_BUSY=0; }
RC=0

# ---------------------------------------------------------------- Claude Code
claude_smoke() { ( cd "$HOME" && timeout 180 "$1" -p 'Reply with exactly: OK-42' --model haiku --no-session-persistence < /dev/null 2>/dev/null ) | grep -q 'OK-42'; }
claude_part() {
  local old oldv latest newv
  old="$(readlink -f "$BIN/claude")"; oldv="$(ver "$old")"
  latest="$(curl -fsS -m 30 https://registry.npmjs.org/@anthropic-ai/claude-code < /dev/null 2>/dev/null | jq -r '."dist-tags".latest // empty')"
  isver "$latest" && isver "$oldv" || { log "Claude: cannot read the versions (now ${oldv:-?})"; RC=1; return; }
  newer "$latest" "$oldv" || { log "Claude: $oldv is the latest"; return; }
  [ "$(tries "claude_$latest")" -lt "$MAX_TRIES" ] || { log "Claude: $latest failed $MAX_TRIES times, skipped (stays $oldv)"; return; }
  timeout 900 "$BIN/claude" update < /dev/null > "$STATE/claude_update.out" 2>&1
  newv="$(ver "$BIN/claude")"
  if [ "$newv" = "$oldv" ]; then count_try "claude_$latest"; log "Claude: the update did not change the version (stays $oldv)"; RC=1; return; fi
  if claude_smoke "$BIN/claude"; then log "Claude: $oldv -> $newv"; return; fi
  if [ ! -x "$old" ]; then log "Claude: $newv fails the conversation check, and $oldv is gone, so it cannot be put back"; RC=1; return; fi
  link "$old" "$BIN/claude"; RC=1
  if claude_smoke "$old"; then count_try "claude_$latest"; log "Claude: $newv fails the conversation check; back to $oldv"
  else log "Claude: the previous version fails the check too (usage limit or network?); back to $oldv, again next night"; fi
}

# ---------------------------------------------------------------- Codex CLI
codex_smoke() {
  local t r; t="$(mktemp -d)" || return 1
  ( cd "$t" && timeout 300 "$1" exec --ephemeral --skip-git-repo-check -c model_reasoning_effort=low -o "$t/last.md" \
      'Run this shell command once and reply with its output only: echo hello-$((40+2))' < /dev/null > /dev/null 2>&1 )
  grep -q 'hello-42' "$t/last.md" 2>/dev/null; r=$?; rm -rf -- "$t"; return $r
}
# Prints what is wrong with this binary (nothing = ok)
codex_check() {
  local b="$1" v="$2" r s=".cli_autoupdate_probe_$$"
  [ "$(ver "$b")" = "$v" ] || { echo "version is not $v"; return; }
  timeout 60 "$b" login status < /dev/null > /dev/null 2>&1; r=$?
  [ "$r" -eq 0 ] || { echo "login status ended with $r (132 = an instruction this CPU does not have)"; return; }
  sb() { ( cd "$WORK" && timeout 60 "$b" sandbox -- bash -c "$1" < /dev/null > /dev/null 2>&1 ); }
  sb "mkdir $s && rmdir $s" || echo "cannot write the work folder"
  sb "ls . > /dev/null" || echo "cannot read the work folder"
  if [ "$SANDBOX_CHECKS" = on ]; then
    sb 'ls ~/.ssh' && echo "~/.ssh is readable"
    sb 'head -c1 ~/.codex/auth.json' && echo "the Codex login file is readable"
    sb 'head -c1 ~/.claude/.credentials.json' && echo "the Claude login file is readable"
    [ "$WORK" != "$HOME" ] && sb "mkdir ~/$s" && echo "the home folder is writable"
    sb 'curl -s -m 8 -o /dev/null https://example.com/' && echo "the network is reachable"
  fi
  rmdir "$WORK/$s" 2>/dev/null; [ "$WORK" != "$HOME" ] && rmdir "$HOME/$s" 2>/dev/null
}
codex_part() {
  local old oldv j tag v url sha age t d got bad
  [ -n "$ASSET" ] || { log "Codex: no release package for $(uname -m)"; RC=1; return; }
  old="$(readlink -f "$BIN/codex")"; oldv="$(ver "$old")"
  j="$(curl -fsS -m 30 "$API" < /dev/null 2>/dev/null)"
  tag="$(jq -r 'select(.prerelease==false and .draft==false) | .tag_name // empty' <<< "$j" 2>/dev/null)"; v="${tag#rust-v}"
  isver "$v" && isver "$oldv" || { log "Codex: cannot read the versions (now ${oldv:-?})"; RC=1; return; }
  newer "$v" "$oldv" || { log "Codex: $oldv is the latest"; return; }
  age=$(( ( $(date +%s) - $(date -d "$(jq -r .published_at <<< "$j")" +%s) ) / 3600 ))
  [ "$age" -ge "$MIN_AGE_H" ] || { log "Codex: $v is only $age hours old; waiting for $MIN_AGE_H (stays $oldv)"; return; }
  [ "$(tries "codex_$v")" -lt "$MAX_TRIES" ] || { log "Codex: $v failed $MAX_TRIES times, skipped (stays $oldv)"; return; }
  url="$(jq -r --arg n "$ASSET" '.assets[] | select(.name==$n) | .browser_download_url' <<< "$j")"
  sha="$(jq -r --arg n "$ASSET" '.assets[] | select(.name==$n) | .digest // empty' <<< "$j")"; sha="${sha#sha256:}"
  [ -n "$url" ] && [[ "$sha" =~ ^[0-9a-f]{64}$ ]] || { log "Codex: $v has no package or no digest (stays $oldv)"; RC=1; return; }
  d="$SHARE/$v"; t="$(mktemp -d "$SHARE/.new.XXXXXX")" || { RC=1; return; }
  if ! curl -fsSL -m 1200 -o "$t/pkg.tgz" "$url" < /dev/null 2>/dev/null; then rm -rf -- "$t"; log "Codex: cannot download $v (stays $oldv)"; RC=1; return; fi
  got="$(sha256sum "$t/pkg.tgz" | cut -d' ' -f1)"
  if [ "$got" != "$sha" ]; then rm -rf -- "$t"; count_try "codex_$v"; log "Codex: $v does not match its digest; deleted (stays $oldv)"; RC=1; return; fi
  mkdir "$t/x" && tar -xzf "$t/pkg.tgz" -C "$t/x" --no-same-owner && [ -x "$t/x/bin/codex" ] || { rm -rf -- "$t"; log "Codex: cannot unpack $v (stays $oldv)"; RC=1; return; }
  bad="$(codex_check "$t/x/bin/codex" "$v" | paste -sd ',')"
  if [ -n "$bad" ]; then rm -rf -- "$t"; count_try "codex_$v"; log "Codex: $v failed ($bad); stays $oldv"; RC=1; return; fi
  if ! codex_smoke "$t/x/bin/codex"; then
    if codex_smoke "$old"; then count_try "codex_$v"; log "Codex: $v fails the conversation check; stays $oldv"
    else log "Codex: the current version fails the check too (usage limit or network?); stays $oldv, again next night"; fi
    rm -rf -- "$t"; RC=1; return
  fi
  rm -rf -- "$d"; mv -T "$t/x" "$d" && rm -rf -- "$t" || { log "Codex: cannot put $v in place (stays $oldv)"; RC=1; return; }
  echo "$old" > "$STATE/codex_prev"
  link "$d/bin/codex" "$BIN/codex"; log "Codex: $oldv -> $v (digest, runs on this CPU, sandbox, conversation: all passed)"
}

# ---------------------------------------------------------------- Codex daemon (remote control). Pinned to the CLI version.
dver() { timeout 60 "$BIN/codex" app-server daemon version < /dev/null 2>/dev/null | jq -r '.appServerVersion // empty' 2>/dev/null; }
connected() { timeout 120 "$1" remote-control start < /dev/null > /dev/null 2>&1; }
daemon_part() {
  local v dv prev i
  v="$(ver "$BIN/codex")"; dv="$(dver)"
  isver "$v" || { RC=1; return; }
  [ "$dv" != "$v" ] || return 0
  [ "$CX_BUSY" = 0 ] || { log "Codex daemon: Codex was used within the hour; moving it to $v next night (now ${dv:-?})"; return; }
  connected "$BIN/codex" || { log "Codex daemon: not connected, left alone (now ${dv:-?})"; RC=1; return; }
  timeout 300 "$BIN/codex" app-server daemon update --from-cli -y < /dev/null > "$STATE/daemon_update.out" 2>&1
  for i in 1 2 3; do sleep "${CLIAU_WAIT:-15}"; connected "$BIN/codex" && [ "$(dver)" = "$v" ] && { log "Codex daemon: ${dv:-?} -> $v (connected)"; return; }; done
  RC=1; prev="$(cat "$STATE/codex_prev" 2>/dev/null)"
  if [ -n "$prev" ] && [ -x "$prev" ]; then
    count_try "codex_$v"; echo "$MAX_TRIES" > "$STATE/tries_codex_$v"
    link "$prev" "$BIN/codex"; timeout 300 "$prev" app-server daemon update --from-cli -y < /dev/null > "$STATE/daemon_update.out" 2>&1
    sleep "${CLIAU_WAIT:-15}"; connected "$prev" && i="connected" || i="not connected"
    log "Codex daemon: does not connect with $v; CLI and daemon put back to $(ver "$prev") ($i)"
  else log "Codex daemon: does not connect with $v, and there is no version to go back to"; fi
}
# Keep the version in use, the one before it, and nothing else
prune() {
  local keep1 keep2 x
  keep1="$(readlink -f "$BIN/codex")"; keep2="$(cat "$STATE/codex_prev" 2>/dev/null)"
  for x in "$SHARE"/*/; do
    x="${x%/}"; isver "$(basename "$x")" || continue
    case "$keep1" in "$x"/*) continue ;; esac
    case "$keep2" in "$x"/*|"") continue ;; esac
    rm -rf -- "$x" && log "Codex: deleted old $(basename "$x")"
  done
}

# ---------------------------------------------------------------- claude remote-control service: only when switched on
claude_rc_part() {
  local pid run want
  pid="$(systemctl --user show "$CLAUDE_RC_UNIT" -p MainPID --value < /dev/null 2>/dev/null)"
  [ -n "$pid" ] && [ "$pid" != 0 ] || return 0
  run="$(readlink "/proc/$pid/exe")"; want="$(readlink -f "$BIN/claude")"
  [ "${run% (deleted)}" != "$want" ] || return 0
  [ "$RESTART_CLAUDE_RC" = on ] || { log "$CLAUDE_RC_UNIT: still runs $(basename "${run% (deleted)}") (RESTART_CLAUDE_RC is off)"; return; }
  [ "$CL_BUSY" = 0 ] || { log "$CLAUDE_RC_UNIT: Claude was used within the hour; restart next night"; return; }
  systemctl --user restart "$CLAUDE_RC_UNIT" < /dev/null; sleep "${CLIAU_WAIT:-15}"
  if systemctl --user is-active --quiet "$CLAUDE_RC_UNIT" < /dev/null; then log "$CLAUDE_RC_UNIT: restarted ($(basename "$want"))"; else log "$CLAUDE_RC_UNIT: restarted but not running"; RC=1; fi
}

# fd 9 is closed for the work itself: the Codex daemon started from here lives on and would keep the lock
( for p in $PARTS; do case "$p" in claude) claude_part ;; codex) codex_part; prune ;; daemon) daemon_part ;; claude_rc) claude_rc_part ;; *) log "unknown part $p" ;; esac; done
  exit $RC ) 9>&-
