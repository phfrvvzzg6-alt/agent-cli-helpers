#!/usr/bin/env bash
# codex_check.sh with a stand-in conversation check (WSL or Linux, normal user). The installed codex is not changed.
# It does install one published codex side by side in a temp folder (npm and network needed).
#   bash test_codex_check.sh          stand-in conversation check only
#   bash test_codex_check.sh real     also the real conversation check with the newest codex (uses your Codex account)
set -u
H="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"; C="$H/codex_check.sh"
mkdir -p "$HOME/.cache"; X="$(mktemp -d "$HOME/.cache/cxa.XXXXXX")"; trap 'rm -rf -- "$X"' EXIT
ok=0; ng=0
chk() { if [[ "$2" == $3 ]]; then ok=$((ok+1)); echo "OK $1"; else ng=$((ng+1)); echo "NG $1 got=[$2] want=[$3]"; fi; }
CUR="$(/usr/local/bin/codex --version 2>/dev/null | grep -o -E '[0-9]+\.[0-9]+\.[0-9]+')"
V=0.177.4   # a published version to install side by side
# stand-in check: notes which codex it saw; the new one (under opt/) answers with $1, the one in use with $2
smoke() { mkdir -p "$X/$1"; printf '#!/bin/bash\nc="$(command -v codex)"; echo "$c" >> "%s/used"\ncase "$c" in */opt/*) exit %s ;; *) exit %s ;; esac\n' "$X/$1" "$2" "$3" > "$X/$1/smoke.sh"; }
run() { c="$1"; shift; env CXA_STATE="$X/$c/state" CXA_SMOKE="$X/$c/smoke.sh" CXA_OPT="$X/$c/opt" CXA_MIN_AGE_H=0 CXA_LATEST=$V CXA_OLD=0.1.0 "$@" bash "$C" check 2>/dev/null | tail -n 1; }
smoke good 0 0;  chk good "$(run good)" "PASS $V 0.1.0"; chk good:new_codex_was_used "$(head -n 1 "$X/good/used")" "$X/good/opt/$V/bin/codex"; chk good:cleaned "$(ls -A "$X/good/opt")" ""
rm -f "$X/good/used"; chk good:second_night_no_check "$(run good)" "PASS $V 0.1.0"; chk good:not_run_again "$([ -e "$X/good/used" ] && echo yes || echo no)" no
smoke bad 1 0;   chk bad "$(run bad)" "FAIL $V did not pass the conversation check*"; chk bad:tries "$(cat "$X/bad/state/tries_codex_$V")" 1
echo 3 > "$X/bad/state/tries_codex_$V"; chk bad:skipped "$(run bad)" "SKIP $V failed 3 times*"
smoke lim 1 1;   chk limit "$(run lim)" "SKIP 0.1.0 does not answer either*"; chk limit:not_counted "$(ls "$X/lim/state" | grep -c tries)" 0
smoke etc 0 0
chk current "$(run etc CXA_OLD=$V)" "CURRENT $V"
chk older_on_npm "$(run etc CXA_OLD=9.9.9)" "CURRENT 9.9.9"
chk young "$(run etc CXA_MIN_AGE_H=9999999)" "SKIP $V is only * hours old*"
chk unknown_version "$(run etc CXA_LATEST=9.9.9)" "SKIP cannot read when 9.9.9*"
chk odd_version "$(run etc 'CXA_LATEST=1.0.0;id')" "SKIP cannot read the versions*"
(exec -a 'codex exec -' sleep 8) & sleep 0.3; chk busy "$(run etc)" "SKIP codex is in use*"; chk idle:busy "$(bash "$C" idle | tail -n 1)" "SKIP codex is in use"; wait
chk idle "$(bash "$C" idle | tail -n 1)" "OK idle"
if [ -n "$CUR" ]; then
  chk verify "$(bash "$C" verify "$CUR" | tail -n 1)" "OK $CUR"
  chk verify:other "$(bash "$C" verify 0.0.1 | tail -n 1)" "BAD installed version is $CUR"
fi
chk usage "$(bash "$C" x | tail -n 1)" "BAD usage"
if [ "${1:-}" = real ]; then
  got="$(env CXA_STATE="$X/real/state" CXA_OPT="$X/real/opt" CXA_MIN_AGE_H=0 CXA_OLD=0.1.0 bash "$C" check 2>/dev/null | tail -n 1)"; chk real "$got" "PASS * 0.1.0"
fi
echo "RESULT test_codex_check OK=$ok NG=$ng"; [ "$ng" -eq 0 ]
