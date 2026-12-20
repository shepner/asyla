#!/bin/bash
# Offline test of `gitea.sh verify` and `gitea.sh restart verify` (d04/apps/gitea/gitea.sh, the one
# copy since Gitea left d03 on 2026-10-16), where a local :3000 failure fails verify (case 5), and
# verify's read-only check of app.ini's [cron.cleanup_packages] (cases 7-12). verify reads no
# cleanup rules and no pins any more: Gitea has no cleanup rules, and prune_images.py prunes the
# registry (asyla #2395; its tests: test_gitea_prune_images.py).
# Touches no host and no real Gitea: `docker` is a stub on PATH, Gitea is a stand-in HTTP
# server on a free local port that starts answering a few seconds after the stub's `up`, as the
# real container does, and its app.ini (GITEA_APP_INI) is a fixture with the cron section as the
# README has it. Needs bash, curl and python3.
# Run from anywhere:
#
#   scripts/tests/test_gitea_verify.sh
#
# Exit 0 when every case passes.

set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GITEA_SH="$REPO/d04/apps/gitea/gitea.sh"
GITEA_SH_D04="$GITEA_SH"
T="$(mktemp -d)"
trap 'stop_standin; rm -rf "$T"' EXIT

# gitea.sh loads ~/scripts/docker/{common.env,backup_lib.sh}: give it a HOME whose scripts/ is
# this checkout.
mkdir -p "$T/home" "$T/bin"
ln -s "$REPO" "$T/home/scripts"

free_port() { python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'; }
PORT="$(free_port)"
DEAD_PORT="$(free_port)"   # nothing listens here: a Gitea whose local :3000 does not answer

cat > "$T/standin.py" <<'PY'
import http.server, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"ok\n")
    def log_message(self, *a):
        pass
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY

# Gitea's app.ini for verify's cron check: [cron.cleanup_packages] as the README has it, after
# d04's one other cron section. make_ini [lines for the section] replaces the section's keys.
make_ini() {
  printf '[server]\nHTTP_PORT = 3000\n\n[cron.update_checker]\nENABLED = false\n\n[cron.cleanup_packages]\n%s\n' \
    "${1:-RUN_AT_START = false
SCHEDULE = 10 3 * * *}" > "$T/app.ini"
}
make_ini

# The stub: `docker compose ... up -d` starts the stand-in STANDIN_DELAY seconds later (never,
# when STANDIN_DELAY is "never"); `down` stops it. Anything else is a no-op, except `inspect`,
# which for .State.Running prints true, and else prints STANDIN_STARTED (Gitea's start time) when
# it is set.
cat > "$T/bin/docker" <<STUB
#!/bin/bash
case " \$* " in
  *" inspect "*State.Running*) echo true ;;
  *" inspect "*) [ -n "\${STANDIN_STARTED:-}" ] && echo "\$STANDIN_STARTED" ;;
  *" down "*) [ -f "$T/standin.pid" ] && kill "\$(cat "$T/standin.pid")" 2>/dev/null; rm -f "$T/standin.pid" ;;
  *" up "*)
    [ "\${STANDIN_DELAY:-0}" = never ] && exit 0
    ( sleep "\${STANDIN_DELAY:-0}"; exec python3 "$T/standin.py" "$PORT" ) >/dev/null 2>&1 &
    echo \$! > "$T/standin.pid" ;;
esac
exit 0
STUB
chmod +x "$T/bin/docker"

stop_standin() {
  [ -f "$T/standin.pid" ] && kill "$(cat "$T/standin.pid")" 2>/dev/null
  rm -f "$T/standin.pid"
}

# run_gitea <wait seconds> <standin delay> <switch ...>: sets RC, OUT and TOOK. SH and LOCAL_PORT
# pick the copy under test and its local port (default: d04's, the stand-in's port).
run_gitea() {
  local wait_s="$1" delay="$2" t0=$SECONDS
  shift 2
  OUT="$(HOME="$T/home" PATH="$T/bin:$PATH" STANDIN_DELAY="$delay" \
    GITEA_VERIFY_WAIT_S="$wait_s" GITEA_LOCAL_URL="http://127.0.0.1:${LOCAL_PORT:-$PORT}" \
    GITEA_PUBLIC_URL="http://127.0.0.1:$PORT" GITEA_APP_INI="$T/app.ini" \
    bash "${SH:-$GITEA_SH}" "$@" 2>&1)"
  RC=$?
  TOOK=$((SECONDS - t0))
}

fails=0
check() {  # check <name> <condition as a string>
  if eval "$2"; then
    echo "ok    $1 (exit $RC, ${TOOK}s)"
  else
    echo "FAIL  $1 (exit $RC, ${TOOK}s): expected $2"
    echo "$OUT" | sed 's/^/        /'
    fails=$((fails + 1))
  fi
}

# 1. Gitea already answering: verify passes at once and does not announce a wait.
run_gitea 30 0 up
sleep 1
run_gitea 30 0 verify
check "verify, Gitea already up" '[ "$RC" -eq 0 ] && [ "$TOOK" -le 3 ] && ! grep -q "Waiting" <<<"$OUT"'
stop_standin

# 2. The race: Gitea answers 5 s after `up`. `restart verify` in one call must pass.
run_gitea 30 5 restart verify
check "restart verify, Gitea answers after 5s" '[ "$RC" -eq 0 ] && grep -q "Waiting" <<<"$OUT" && grep -q "Local :3000 OK" <<<"$OUT"'
stop_standin

# 3. Negative control: the same restart with no wait fails, as the script did before the fix.
#    If this passes, case 2 proves nothing.
run_gitea 0 5 restart verify
check "restart verify with no wait fails (control)" '[ "$RC" -ne 0 ]'
stop_standin

# 4. Gitea never comes up: verify still fails, after the bounded wait and not before.
run_gitea 4 never restart verify
check "restart verify, Gitea never answers" '[ "$RC" -ne 0 ] && [ "$TOOK" -ge 4 ] && [ "$TOOK" -le 15 ] && grep -q "check failed" <<<"$OUT"'
stop_standin

# 5. The public URL answers (as another host's Gitea could) but local :3000 does not. verify must
#    fail. (Its control, d03's copy passing in this state, left with that copy.)
run_gitea 0 0 up
sleep 1
SH="$GITEA_SH_D04" LOCAL_PORT="$DEAD_PORT" run_gitea 1 0 verify
check "d04 verify, local :3000 down, public up: fails" '[ "$RC" -eq 1 ] && grep -q "Local :3000 check failed" <<<"$OUT"'

# 6. d04's copy with both answering passes.
SH="$GITEA_SH_D04" run_gitea 1 0 verify
check "d04 verify, local and public up: passes" '[ "$RC" -eq 0 ] && grep -q "Local :3000 OK" <<<"$OUT"'

# 7. The cron section as on d04: verify prints the cron keys and does not warn. It prints no
#    cleanup rules and no pins (asyla #2395).
run_gitea 1 0 verify
check "verify prints the cron keys, no rules or pins, no warning" \
  '[ "$RC" -eq 0 ] && grep -qF "[INFO] app.ini [cron.cleanup_packages]: RUN_AT_START = false, SCHEDULE = 10 3 * * * as in the README" <<<"$OUT" && ! grep -qiE "cleanup rule|pinned|pins" <<<"$OUT" && ! grep -q "WARN" <<<"$OUT"'

# 8. Cron drift (control for 7): SCHEDULE at Gitea's default and RUN_AT_START unset. verify warns
#    naming both keys and the fix, and still exits 0.
make_ini "SCHEDULE = @midnight"
run_gitea 1 0 verify
check "verify warns on cron drift, exit 0" \
  '[ "$RC" -eq 0 ] && grep -qF "[WARN] app.ini [cron.cleanup_packages] differs from the README" <<<"$OUT" && grep -qF "RUN_AT_START is unset (Gitea'"'"'s default true)" <<<"$OUT" && grep -qF "SCHEDULE is '"'"'@midnight'"'"'" <<<"$OUT" && grep -qF "gitea.sh cron-config sets it" <<<"$OUT"'

# 9. No app.ini (a host before Gitea's first start): a warning, exit 0.
rm -f "$T/app.ini"
run_gitea 1 0 verify
check "verify warns when app.ini cannot be read, exit 0" \
  '[ "$RC" -eq 0 ] && grep -qF "[WARN] Could not read $T/app.ini" <<<"$OUT"'

# 10. ENABLED = false with the two keys right: a warning that the job does not run, exit 0.
make_ini "ENABLED = false
RUN_AT_START = false
SCHEDULE = 10 3 * * *"
run_gitea 1 0 verify
check "verify warns when the cleanup job is off, exit 0" \
  '[ "$RC" -eq 0 ] && grep -qF "[WARN] app.ini [cron.cleanup_packages] ENABLED is '"'"'false'"'"'" <<<"$OUT"'

# 11. app.ini written after Gitea started: verify notes the running Gitea has the old schedule.
make_ini
STANDIN_STARTED="2026-01-01T00:00:00.123456789Z" run_gitea 1 0 verify
check "verify notes app.ini changed after Gitea started" \
  '[ "$RC" -eq 0 ] && grep -qF "[INFO] app.ini changed after Gitea started (2026-01-01T00:00:00Z)" <<<"$OUT" && ! grep -q "WARN" <<<"$OUT"'

# 12. Control for 11: Gitea started after app.ini was written, so no note.
STANDIN_STARTED="2099-01-01T00:00:00.000000000Z" run_gitea 1 0 verify
check "verify has no note when Gitea started after app.ini changed" \
  '[ "$RC" -eq 0 ] && grep -qF "SCHEDULE = 10 3 * * * as in the README" <<<"$OUT" && ! grep -q "changed after Gitea started" <<<"$OUT"'
stop_standin

if [ "$fails" -eq 0 ]; then
  echo "all cases passed"
else
  echo "$fails case(s) failed"
  exit 1
fi
