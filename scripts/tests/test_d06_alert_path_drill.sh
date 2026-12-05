#!/usr/bin/env bash
# d06/apps/observability/theorg/alert_path_drill.sh (asyla #1849, theOrg #1125): theOrg's drill, vendored
# byte-identical. Checks: it is the README's provenance blob and executable; it parses; and, where flock
# exists (Linux; not macOS), `init` writes a clean status file the d03 monitor reads (runner/maint.py
# status_problems: "time", "problems") with no docker call, is safe to repeat, and changes nothing while
# a drill runs. theOrg's tests/test_alert_path_drill.py covers check, start and stop.
# Run: bash scripts/tests/test_d06_alert_path_drill.sh
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
APP="$ROOT/d06/apps/observability"
DRILL="$APP/theorg/alert_path_drill.sh"
fails=0
ok() { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+: $2}"; fails=$((fails + 1)); }

blob="$(sed -n 's/.*alert_path_drill\.sh` is theOrg.s blob `\([0-9a-f]\{40\}\)`.*/\1/p' "$APP/README.md" | head -n 1)"
[ -n "$blob" ] && [ "$(git hash-object "$DRILL")" = "$blob" ] && [ -x "$DRILL" ] \
  && ok "alert_path_drill.sh is the README's provenance blob ($blob), executable" \
  || bad "alert_path_drill.sh provenance" "[$blob]"

bash -n "$DRILL" && ok "alert_path_drill.sh parses" || bad "alert_path_drill.sh parses"

if ! command -v flock >/dev/null; then
  echo "skip init checks: no flock here (the script needs it; d06 has it)"
else
  T="$(mktemp -d)"
  trap 'rm -rf "$T"' EXIT
  mkdir -p "$T/bin"
  printf '#!/bin/sh\necho "$*" >>"%s/docker.calls"\nexit 1\n' "$T" >"$T/bin/docker"
  chmod 755 "$T/bin/docker"
  run() { PATH="$T/bin:$PATH" ALERT_DRILL_DIR="$T/drill" "$DRILL" "$@"; }

  out="$(run init 2>&1)"; rc=$?
  [ "$rc" = 0 ] && python3 - "$T/drill/status.json" <<'PY' && ok "init: a clean status file (time, result clean, no problems)" || bad "init" "rc=$rc $out"
import json, sys, datetime
d = json.load(open(sys.argv[1]))
assert d["result"] == "clean" and d["problems"] == [], d
datetime.datetime.fromisoformat(d["time"])
PY
  [ "$(stat -c %a "$T/drill/status.json" 2>/dev/null)" = 644 ] && ok "init: the status file is 644 (the monitor's ssh user reads it)" || bad "init: mode"
  [ ! -e "$T/docker.calls" ] && ok "init: no docker call" || bad "init: docker was called" "$(cat "$T/docker.calls")"
  run init >/dev/null 2>&1 && ok "init: safe to repeat" || bad "init: repeat"

  echo 'id=X started=Y agent=Z' >"$T/drill/drill.state"
  before="$(cat "$T/drill/status.json")"
  out="$(run init 2>&1)"; rc=$?
  [ "$rc" = 0 ] && [ "$(cat "$T/drill/status.json")" = "$before" ] && [[ "$out" == *"a drill is running"* ]] \
    && ok "init: while a drill runs it says so and changes nothing" || bad "init during a drill" "rc=$rc $out"
fi

[ "$fails" = 0 ] && echo "all passed" || { echo "$fails failed"; exit 1; }
