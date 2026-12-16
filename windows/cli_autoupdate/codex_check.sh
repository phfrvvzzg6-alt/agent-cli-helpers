#!/usr/bin/env bash
# Used by cli_autoupdate.ps1 on Windows. Runs in WSL as the normal user (never root) and never changes the installed codex.
#   codex_check.sh check         newest codex on npm: install it side by side in the home folder and run a conversation check with it
#   codex_check.sh idle          is codex in use now
#   codex_check.sh verify <v>    is the installed codex <v>, and does it run
# The last line is the answer: PASS <new> <old> | CURRENT <v> | SKIP <why> | FAIL <why> | OK <v> | BAD <why>   (ASCII only)
set -u
SYS=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH="$SYS" LC_ALL=C.UTF-8
STATE="${CXA_STATE:-$HOME/.local/state/cli-autoupdate}"
OPT="${CXA_OPT:-$HOME/.local/opt/cli-autoupdate}"
MIN_AGE_H="${CXA_MIN_AGE_H:-24}"
MAX_TRIES=3
PKG=@openai/codex
[ "$(id -u)" -ne 0 ] || { echo "BAD must not run as root"; exit 1; }
mkdir -p "$STATE"
ver() { timeout 60 codex --version < /dev/null 2>/dev/null | grep -o -E '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1; }
isver() { [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; }
in_use() { [ -n "${CXA_BUSY:-}" ] || ps -eo args | grep -E 'codex(\.js)?"? +(exec|sandbox|resume)|codex(\.js)?"? *$' | grep -v -E 'grep|codex_check' | grep -q .; }
# The conversation check: the codex first on PATH runs one shell command in a throwaway folder and must report its output.
# CXA_SMOKE (tests only) names a script to run instead.
smoke() {
  if [ -n "${CXA_SMOKE:-}" ]; then bash "$CXA_SMOKE"; return; fi
  local t r; t="$(mktemp -d)" || return 1
  ( cd "$t" && timeout 300 codex exec --ephemeral --skip-git-repo-check -c model_reasoning_effort=low -o "$t/last.md" \
      'Run this shell command once and reply with its output only: echo hello-$((40+2))' < /dev/null > /dev/null 2>&1 )
  grep -q 'hello-42' "$t/last.md" 2>/dev/null; r=$?; rm -rf -- "$t"; return $r
}
tries() { cat "$STATE/tries_codex_$1" 2>/dev/null || echo 0; }
answer() { echo "$*"; exit 0; }

case "${1:-}" in
  idle) in_use && answer "SKIP codex is in use"; answer "OK idle" ;;
  verify)
    v="$(ver)"; [ "$v" = "${2:-}" ] || answer "BAD installed version is ${v:-unreadable}"
    [ -w "$(dirname "$(readlink -f /usr/local/bin/codex)")" ] && answer "BAD the installed codex is writable by this user"
    # not from "/": the sandbox wants to make .codex in the current folder
    (cd "$HOME" && codex sandbox -- true < /dev/null > /dev/null 2>&1) || answer "BAD the sandbox does not start"
    answer "OK $v" ;;
  check) ;;
  *) answer "BAD usage" ;;
esac

old="${CXA_OLD:-$(ver)}"      # the CXA_* overrides are for the tests only
new="${CXA_LATEST:-$(npm view "$PKG" dist-tags.latest < /dev/null 2>/dev/null)}"
isver "$old" && isver "$new" || answer "SKIP cannot read the versions (now ${old:-?})"
[ "$new" != "$old" ] && [ "$(printf '%s\n%s\n' "$old" "$new" | sort -V | tail -n 1)" = "$new" ] || answer "CURRENT $old"
t="$(npm view "$PKG" time --json < /dev/null 2>/dev/null | python3 -I -c 'import json,sys; print(json.load(sys.stdin).get(sys.argv[1],""))' "$new" 2>/dev/null)"
[ -n "$t" ] || answer "SKIP cannot read when $new was published"
age=$(( ( $(date +%s) - $(date -d "$t" +%s) ) / 3600 ))
[ "$age" -ge "$MIN_AGE_H" ] || answer "SKIP $new is only $age hours old (stays $old)"
[ -f "$STATE/passed_codex_$new" ] && answer "PASS $new $old"          # tested on an earlier night, not installed yet
[ "$(tries "$new")" -lt "$MAX_TRIES" ] || answer "SKIP $new failed $MAX_TRIES times (stays $old)"
in_use && answer "SKIP codex is in use (stays $old)"

P="$OPT/$new"; rm -rf -- "$P"; mkdir -p "$P"
trap 'rm -rf -- "$P"' EXIT
(cd "$HOME" && timeout 900 npm install -g --prefix "$P" --no-fund --no-audit "$PKG@$new" < /dev/null > "$STATE/npm.out" 2>&1) || answer "SKIP cannot download $new (stays $old)"
export PATH="$P/bin:$SYS"; cd "$HOME" || answer "SKIP no home folder"
[ "$(ver)" = "$new" ] || { echo $(( $(tries "$new") + 1 )) > "$STATE/tries_codex_$new"; answer "FAIL $new does not start (stays $old)"; }
if smoke; then rm -f "$STATE"/passed_codex_*; date '+%F %T' > "$STATE/passed_codex_$new"; answer "PASS $new $old"; fi
# Does the version in use still answer? If not, this is the usage limit or the network and says nothing about the new version.
export PATH="$SYS"
if smoke; then
  echo $(( $(tries "$new") + 1 )) > "$STATE/tries_codex_$new"; answer "FAIL $new did not pass the conversation check (stays $old)"
fi
answer "SKIP $old does not answer either (usage limit or network); again next night"
