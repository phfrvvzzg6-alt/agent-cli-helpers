#!/bin/bash
# Keep the Codex remote-control daemon running. Calls `codex remote-control start` every minute;
# start does nothing while the daemon runs. Meant to run as a systemd user service (see systemd/codex-rc.service).
#
# Before each start, if the daemon release selected under ~/.codex/packages/app-server-daemon cannot run on this
# machine, "current" is switched back to the newest release that does. (Background: an auto-updated daemon release
# died with SIGILL, exit 132, on a CPU without AVX, and kept dying on every restart.)
#
# Settings (environment, for example in the service file):
#   CODEX_RC_WORKDIR   folder the daemon starts in (default: $HOME). Waited for up to a minute (a network mount
#                      may appear a little after boot); if it is still missing, the script exits and systemd restarts it.
# The log (~/.codex/remote-keepalive.log) keeps times and short failure text only.
export PATH="$HOME/.local/bin:$PATH"
WORKDIR="${CODEX_RC_WORKDIR:-$HOME}"
LOG="$HOME/.codex/remote-keepalive.log"
PKG="$HOME/.codex/packages/app-server-daemon"
mkdir -p "$HOME/.codex"
log() { echo "$(date '+%F %T') $*" >> "$LOG"; }
[ -f "$LOG" ] && [ "$(stat -c %s "$LOG")" -gt 1048576 ] && mv -f "$LOG" "$LOG.1"
# "--version" still runs on a broken release; the crash comes when TLS is set up. "login status" reaches that point.
# Broken = killed by a signal (132 = SIGILL). A timeout (124) is not counted as broken. Output is discarded.
runs() { timeout 20 "$1/bin/codex" login status >/dev/null 2>&1 < /dev/null; r=$?; [ "$r" -lt 128 ] || [ "$r" -eq 124 ] || return "$r"; return 0; }
guard_release() {
  [ -L "$PKG/current" ] || return 0
  cur=$(readlink -f "$PKG/current")
  runs "$cur" && return 0
  rc=$?
  for d in $(ls -1d "$PKG"/releases/*/ 2>/dev/null | sed 's#/$##' | sort -V -r); do
    [ "$d" = "$cur" ] && continue
    if runs "$d"; then
      ln -sfn "$d" "$PKG/current"
      log "release guard: $(basename "$cur") does not run (rc=$rc); switched back to $(basename "$d")"
      codex app-server daemon stop < /dev/null > /dev/null 2>&1
      return 0
    fi
  done
  log "release guard: $(basename "$cur") does not run (rc=$rc), and no release that runs was found"
}
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do [ -d "$WORKDIR" ] && break; sleep 5; done
cd "$WORKDIR" 2>/dev/null || { log "$WORKDIR is not there; exit (systemd restarts this)"; exit 1; }
log "keepalive start pid=$$ cwd=$(pwd)"
last=""
while true; do
  guard_release
  out=$(codex remote-control start 2>&1 < /dev/null)
  rc=$?
  if [ "$rc" -ne 0 ]; then
    now="start failed rc=$rc: $(echo "$out" | grep -v '^{"timestampMs"' | tr '\n' ' ' | cut -c1-300)"
  elif ! pgrep -u "$(id -u)" -f 'codex app-server' >/dev/null; then
    now="start succeeded but no app-server process was found"
  else
    now="running $(basename "$(readlink -f "$PKG/current")")"
  fi
  [ "$now" != "$last" ] && log "$now"
  last="$now"
  sleep 60
done
