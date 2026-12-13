#!/bin/bash
# Offline test of `gitea.sh verify` and `gitea.sh restart verify` (d04/apps/gitea/gitea.sh, the one
# copy since Gitea left d03 on 2026-10-16), where a local :3000 failure fails verify (case 5), and
# verify's read-only print of the package cleanup rules, which warns on drift (cases 7-10; theOrg's
# keep pattern in 7a-7d), and its
# read-only check of app.ini's [cron.cleanup_packages] (cases 11-15).
# Touches no host and no real Gitea: `docker` is a stub on PATH, Gitea is a stand-in HTTP
# server on a free local port that starts answering a few seconds after the stub's `up`, as the
# real container does, its DB is a fixture with d04's rules, and its app.ini (GITEA_APP_INI) a
# fixture with the cron section as the README has it. Needs bash, curl and python3.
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

# Gitea's DB for verify's cleanup-rule read: the tables and columns it reads, as d04's gitea.db
# has them (1.27.3, read 2026-11-04), with d04's three rules. User ids differ from rule ids so a
# wrong join shows. theOrg's keep pattern is the README's, with the hostid releases (asyla #1745).
# `sqlite_stub.py DB QUERY` prints rows as sqlite3's default list mode does.
# PINS_1126 is the rule's content from 2026-11-26 on; d05's pin of 2026-12-01 is the fourth, in the
# rule since 2026-12-03 with the hostid releases (KEEP_1203). The fifth is d06's emporia-collector
# (asyla #1811), in the rule since 2026-12-04 (KEEP_1204). The sixth is d06's scrape-proxy and
# loki-gateway, one commit (asyla #1835), in the rule since 2026-12-05 (KEEP_1205). The seventh is
# d06's communications vector (asyla #1844; KEEP_1844 with it). The eighth is d06's alert-relay
# (asyla #1849), theOrg observability PR 403's merge (KEEP_1849 with it). The ninth is d06's
# mail-relay (asyla #1861), theOrg communications PR 57's merge (KEEP_1861 with it). The tenth is
# d05's identity-platform pin with keycloak-spiffe (theOrg #1716), theOrg identity-platform's merged
# main; d05's pin before it, the fourth, stays for the back-out (KEEP_1716 with it). The eleventh
# is d05's IDENTITY_PLATFORM_TAG at theOrg identity-platform #116 (theOrg #1891); the tenth stays
# (keycloak-spiffe's and the cutover bundle's pin; KEEP_1891 with it). The twelfth is d06's
# communications-vector-spiffe (theOrg #1892), theOrg communications PR 61's merge; the seventh
# stays for its back-out (KEEP_1892 with it). The thirteenth is d06's observability-vector-spiffe
# for vector-1 (asyla #1935), theOrg observability PR 407's merge (KEEP_1935 with it). The
# fourteenth is d06's living-ops-collector and living-ops-nginx-tls (asyla #1948), theOrg
# living-ops main at its hand-off (KEEP_1948 with it). The fifteenth is d06's living-ops with
# oauth2-proxy (asyla #1948, theOrg #1635), theOrg living-ops main with sign-in; the fourteenth
# stays for its back-out (KEEP_1635 with it). The sixteenth is d05's IDENTITY_PLATFORM_TAG at theOrg
# identity-platform #119 (Keycloak client living-ops; theOrg #1634); the eleventh stays for its
# back-out (KEEP_1634 with it). The seventeenth is d06's living-ops at theOrg living-ops PR #15's
# merge, the blank-panels fix (asyla #1948); the fifteenth stays for its back-out (KEEP_1948B with
# it). The eighteenth is d06's communications at theOrg communications PR 63's merge (theOrg #1031);
# the second stays for its back-out (KEEP_1031 with it). The nineteenth is d06's living-ops at theOrg
# living-ops PR #17's merge, the open tickets (theOrg #1638, asyla #2192); the seventeenth stays for
# its back-out (KEEP_2192 with it). The twentieth is d06's living-ops at theOrg living-ops PR #18's
# merge, the Staff harness debugger (asyla #2209); the nineteenth stays for its back-out (KEEP_2209
# with it). The twenty-first is d06's communications at theOrg communications PR 64's merge (theOrg
# #1031); the eighteenth stays for its back-out. The twenty-second is d05's keycloak-configure at
# theOrg identity-platform PR 120's merge (theOrg #1031); the sixteenth stays.
PINS_1126='aa1af97aba037256eb10b0de16bd5b91bcab870e|beff7c55c9880facd23a1c289f667de5c1692795-20261126|d706369c435a092948f4e86fad36f1a8a74cac51'
PINS_1203="$PINS_1126|10b25f3905dd3240cf9651773a17b8d41eb29adb"
KEEP_1203="($PINS_1203"'|hostid-[0-9]{8}(\.[0-9]+)?)'
PINS_1204="$PINS_1203|19012224e30a1cfa1b53fc42c1d21d95f23e07cf"
KEEP_1204="($PINS_1204"'|hostid-[0-9]{8}(\.[0-9]+)?)'
PINS_1205="$PINS_1204|40afd21b0975e66b9ed69ca3b35c682a77c776db"
KEEP_1205="($PINS_1205"'|hostid-[0-9]{8}(\.[0-9]+)?)'
VECTOR_PIN=696e15527e0dedc6d58f405b920f9382d351e170
PINS_1844="$PINS_1205|$VECTOR_PIN"
KEEP_1844="($PINS_1844"'|hostid-[0-9]{8}(\.[0-9]+)?)'
PINS_1849="$PINS_1844|3572ad8b14ca020ecf8eace649e9b1b4027a7585"
KEEP_1849="($PINS_1849"'|hostid-[0-9]{8}(\.[0-9]+)?)'
RELAY_PIN=6ff1842a27931ec34c30abda10803643d984a18c
PINS_1861="$PINS_1849|$RELAY_PIN"
KEEP_1861="($PINS_1861"'|hostid-[0-9]{8}(\.[0-9]+)?)'
SPIFFE_PIN=2c9beed9b87b48d5fd24df784bcac3c18b112afa
PINS_1716="$PINS_1861|$SPIFFE_PIN"
KEEP_1716="($PINS_1716"'|hostid-[0-9]{8}(\.[0-9]+)?)'
IDP_PIN=e2f1711931876a0d6c9176319a07adfbdfa4ddfc
PINS_1891="$PINS_1716|$IDP_PIN"
KEEP_1891="($PINS_1891"'|hostid-[0-9]{8}(\.[0-9]+)?)'
VSPIFFE_PIN=4e83164e8d6a8b875cf524c13c90078ccb5bdbd2
PINS_1892="$PINS_1891|$VSPIFFE_PIN"
KEEP_1892="($PINS_1892"'|hostid-[0-9]{8}(\.[0-9]+)?)'
OVSPIFFE_PIN=14476a2cb0edd22a1dc553fabf4f49d466589b41
PINS_1935="$PINS_1892|$OVSPIFFE_PIN"
KEEP_1935="($PINS_1935"'|hostid-[0-9]{8}(\.[0-9]+)?)'
LIVING_OPS_PIN=044cc56dd2d39e20f81c085549ca0303ac7998b9
PINS_1948="$PINS_1935|$LIVING_OPS_PIN"
KEEP_1948="($PINS_1948"'|hostid-[0-9]{8}(\.[0-9]+)?)'
LIVING_OPS_SSO_PIN=97cc077e4243effa4ea2dfa12d04e8ca86fba31e
PINS_1635="$PINS_1948|$LIVING_OPS_SSO_PIN"
KEEP_1635="($PINS_1635"'|hostid-[0-9]{8}(\.[0-9]+)?)'
IDP_1634_PIN=cb177851f7f7fab9957650f732655fa883970b40
PINS_1634="$PINS_1635|$IDP_1634_PIN"
KEEP_1634="($PINS_1634"'|hostid-[0-9]{8}(\.[0-9]+)?)'
LIVING_OPS_FIX_PIN=393fefc065fbe69f12eadc5a4654ce082b99caa5
PINS_1948B="$PINS_1634|$LIVING_OPS_FIX_PIN"
KEEP_1948B="($PINS_1948B"'|hostid-[0-9]{8}(\.[0-9]+)?)'
COMMS_PIN=5e3aaea6e456c839a7750bc406398cb27b654591
PINS_1031="$PINS_1948B|$COMMS_PIN"
KEEP_1031="($PINS_1031"'|hostid-[0-9]{8}(\.[0-9]+)?)'
LIVING_OPS_TICKETS_PIN=ac1e4afbfdea17b8065314755011a0c8dc3387b7
PINS_2192="$PINS_1031|$LIVING_OPS_TICKETS_PIN"
KEEP_2192="($PINS_2192"'|hostid-[0-9]{8}(\.[0-9]+)?)'
LIVING_OPS_HARNESS_PIN=f4a365403e4aea0b8563d9097af9d191b795bde8
PINS_2209="$PINS_2192|$LIVING_OPS_HARNESS_PIN"
KEEP_2209="($PINS_2209"'|hostid-[0-9]{8}(\.[0-9]+)?)'
COMMS_LINKS_PIN=bb6554cd1d3b9c87300410dc776be7554983a12b
IDP_SESSION_PIN=da1d0ca01dd8751f996cdaac9b76de941215da21
PINS="$PINS_2209|$COMMS_LINKS_PIN|$IDP_SESSION_PIN"
KEEP="($PINS"'|hostid-[0-9]{8}(\.[0-9]+)?)'
cat > "$T/sqlite_stub.py" <<'PY'
import sqlite3, sys
try:
    con = sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True)
    for row in con.execute(sys.argv[2]):
        print("|".join("" if v is None else str(v) for v in row))
except sqlite3.Error as e:
    print(f"Error: {e}", file=sys.stderr)
    sys.exit(1)
PY
make_db() {  # make_db [extra SQL]: d04's rules, then the extra SQL
  rm -f "$T/gitea.db"
  python3 - "$T/gitea.db" "${1:-}" "$KEEP" <<'PY'
import sqlite3, sys
con = sqlite3.connect(sys.argv[1])
con.executescript("""
create table user (id integer primary key, name text not null);
create table package_cleanup_rule (id integer primary key, enabled integer not null default 0,
  owner_id integer not null default 0, type text not null, keep_count integer not null default 0,
  keep_pattern text not null default '', remove_days integer not null default 0,
  remove_pattern text not null default '', match_full_name integer not null default 0,
  created_unix integer not null default 0, updated_unix integer not null default 0);
insert into user values (5, 'theOrg'), (7, 'asyla'), (9, 'personal'), (11, 'shepner');
insert into package_cleanup_rule (id, enabled, owner_id, type, keep_count, keep_pattern, remove_days, remove_pattern)
  values (1, 1, 5, 'container', 0, '', 7, ''), (2, 1, 7, 'container', 0, '', 7, ''), (3, 1, 9, 'container', 0, '', 7, '');
""")
con.execute("update package_cleanup_rule set keep_pattern = ? where id = 1", (sys.argv[3],))
con.executescript(sys.argv[2])
con.commit()
PY
}
make_db

# Gitea's app.ini for verify's cron check: [cron.cleanup_packages] as the README has it, after
# d04's one other cron section. make_ini [lines for the section] replaces the section's keys.
make_ini() {
  printf '[server]\nHTTP_PORT = 3000\n\n[cron.update_checker]\nENABLED = false\n\n[cron.cleanup_packages]\n%s\n' \
    "${1:-RUN_AT_START = false
SCHEDULE = 10 3 * * *}" > "$T/app.ini"
}
make_ini

# The stub: `docker compose ... up -d` starts the stand-in STANDIN_DELAY seconds later (never,
# when STANDIN_DELAY is "never"); `down` stops it. `docker exec -u git gitea sqlite3 ... QUERY`
# runs QUERY on the fixture DB, and refuses unless sqlite3 was given -readonly. Anything else is a
# no-op, except `inspect`, which prints STANDIN_STARTED (Gitea's start time) when it is set.
cat > "$T/bin/docker" <<STUB
#!/bin/bash
case " \$* " in
  *" inspect "*) [ -n "\${STANDIN_STARTED:-}" ] && echo "\$STANDIN_STARTED" ;;
  *" exec "*)
    case " \$* " in *" sqlite3 -readonly "*) ;; *) echo "stub: sqlite3 without -readonly" >&2; exit 1 ;; esac
    exec python3 "$T/sqlite_stub.py" "$T/gitea.db" "\${@: -1}" ;;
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
    GITEA_PUBLIC_URL="http://127.0.0.1:$PORT" GITEA_APP_INI="$T/app.ini" bash "${SH:-$GITEA_SH}" "$@" 2>&1)"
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

# 7. Cleanup rules and the cron section as on d04: verify prints each rule and the cron keys, and
#    does not warn.
run_gitea 1 0 verify
check "verify prints the three cleanup rules and the cron keys, no warning" \
  '[ "$RC" -eq 0 ] && grep -qF "1|theOrg|1|container|0|7|'"'\$KEEP'|''"'" <<<"$OUT" && grep -qF "2|asyla|1|container|0|7|" <<<"$OUT" && grep -qF "3|personal|1|container|0|7|" <<<"$OUT" && grep -qF "Cleanup rules for theOrg, asyla, personal as in the README" <<<"$OUT" && grep -qF "[INFO] app.ini [cron.cleanup_packages]: RUN_AT_START = false, SCHEDULE = 10 3 * * * as in the README" <<<"$OUT" && ! grep -q "WARN" <<<"$OUT"'

# 7a. The change-over (theOrg #1031): theOrg's rule is still the one with living-ops' f4a36540,
#     without d06's new communications pin and d05's new keycloak-configure pin. verify warns for
#     theOrg only, prints the pattern to set, and still exits 0.
make_db "update package_cleanup_rule set keep_pattern = '$KEEP_2209' where id = 1;"
run_gitea 1 0 verify
check "verify warns for theOrg until its rule has the new pattern, exit 0" \
  '[ "$RC" -eq 0 ] && grep -qE "^\[WARN\] No enabled .* for: theOrg \(README" <<<"$OUT" && grep -qF "[WARN] theOrg'"'"'s keep pattern in the README: $KEEP" <<<"$OUT" && ! grep -q "Cleanup rules for .* as in the README" <<<"$OUT"'

# 7b. Drift too: every pin but no hostid, the pins of 2026-11-26 alone and with hostid, the rule of
#     2026-12-03, of 2026-12-04 and of 2026-12-05, hostid alone (the pins lost), no pattern at all,
#     the rules of #1844, #1849, #1861, #1716, #1891, #1892, #1935, #1948, #1635, #1634, #1948's fix, #1031
#     and #2192, the right alternatives in another order (the new pins typed before the last
#     parenthesis), and one of the two new pins without the other: verify compares the text.
for p in "($PINS)" "($PINS_1126)" "($PINS_1126"'|hostid-[0-9]{8}(\.[0-9]+)?)' "$KEEP_1203" \
  "$KEEP_1204" "$KEEP_1205" 'hostid-[0-9]{8}(\.[0-9]+)?' '' "$KEEP_1844" "$KEEP_1849" "$KEEP_1861" \
  "$KEEP_1716" "$KEEP_1891" "$KEEP_1892" "$KEEP_1935" "$KEEP_1948" "$KEEP_1635" "$KEEP_1634" "$KEEP_1948B" "$KEEP_1031" "$KEEP_2192" "${KEEP_1849%)}|$RELAY_PIN)" "${KEEP_1861%)}|$SPIFFE_PIN)" \
  "${KEEP_1716%)}|$IDP_PIN)" "${KEEP_1891%)}|$VSPIFFE_PIN)" "${KEEP_1892%)}|$OVSPIFFE_PIN)" \
  "${KEEP_1935%)}|$LIVING_OPS_PIN)" "${KEEP_1948%)}|$LIVING_OPS_SSO_PIN)" "${KEEP_1635%)}|$IDP_1634_PIN)" \
  "${KEEP_1634%)}|$LIVING_OPS_FIX_PIN)" "${KEEP_1948B%)}|$COMMS_PIN)" "${KEEP_1031%)}|$LIVING_OPS_TICKETS_PIN)" "${KEEP_2192%)}|$LIVING_OPS_HARNESS_PIN)" \
  "${KEEP_2209%)}|$COMMS_LINKS_PIN|$IDP_SESSION_PIN)" "($PINS_2209|$COMMS_LINKS_PIN"'|hostid-[0-9]{8}(\.[0-9]+)?)' \
  "($PINS_2209|$IDP_SESSION_PIN"'|hostid-[0-9]{8}(\.[0-9]+)?)'; do
  make_db "update package_cleanup_rule set keep_pattern = '$p' where id = 1;"
  run_gitea 1 0 verify
  check "verify warns for theOrg with keep pattern '$p', exit 0" \
    '[ "$RC" -eq 0 ] && grep -qE "for: theOrg \(README" <<<"$OUT"'
done

# 7c. theOrg's pattern on another owner's rule is drift: theirs stays empty.
make_db "update package_cleanup_rule set keep_pattern = '$KEEP' where id = 2;"
run_gitea 1 0 verify
check "verify warns for asyla with theOrg's keep pattern, exit 0" \
  '[ "$RC" -eq 0 ] && grep -qE "for: asyla \(README" <<<"$OUT" && ! grep -qF "theOrg'"'"'s keep pattern in the README" <<<"$OUT"'

# 7d. The README's code block is the pattern verify expects, and it matches, as Gitea does
#     ((?i)\A<pattern>\z on the tag), hostid releases and the pins, and no other tag.
OUT="$(python3 - "$REPO/d04/apps/gitea/README.md" "$KEEP" "${PINS//|/ }" <<'PY' 2>&1
import re, sys
readme, keep, pins = open(sys.argv[1], encoding="utf-8").read(), sys.argv[2], sys.argv[3].split()
assert f"```text\n{keep}\n```" in readme, "README's keep pattern differs"
assert len(pins) == 22, pins
rx = re.compile(r"(?i)\A%s\Z" % keep)   # Python's \Z is Go's \z
for tag in pins + ["hostid-20261202", "hostid-20261202.2", "hostid-20261202.10"]:
    assert rx.search(tag), f"not kept: {tag}"
for tag in ["hostid-2026120", "hostid-202612021", "hostid-20261202.", "hostid-20261202-x", "xhostid-20261202",
            "workload-identity-hostid/hostid-20261202", "hostid-", "f" * 40, "sha256:" + "a" * 64, "latest",
            pins[1].split("-")[0], *(p + "0" for p in pins), *("0" + p for p in pins), *(p[:-1] for p in pins)]:
    assert not rx.search(tag), f"kept: {tag}"
PY
)"
RC=$?; TOOK=0
check "the README's keep pattern is verify's; it keeps hostid releases and the pins only" '[ "$RC" -eq 0 ]'

# 8. Drift (control for 7): personal's rule off, asyla's at 30 days, theOrg's with another pattern,
#    and shepner's extra rule. verify warns naming the three owners, and still exits 0.
make_db "update package_cleanup_rule set enabled = 0 where id = 3;
  update package_cleanup_rule set remove_days = 30 where id = 2;
  update package_cleanup_rule set keep_pattern = '^v' where id = 1;
  insert into package_cleanup_rule (id, enabled, owner_id, type, keep_count, remove_days) values (4, 1, 11, 'container', 0, 7);"
run_gitea 1 0 verify
check "verify warns on cleanup-rule drift, exit 0" \
  '[ "$RC" -eq 0 ] && grep -qF "[WARN] No enabled container cleanup rule" <<<"$OUT" && grep -qE "for: theOrg asyla personal " <<<"$OUT" && grep -qF "4|shepner|1|container|0|7|" <<<"$OUT" && ! grep -q "Cleanup rules for .* as in the README" <<<"$OUT"'

# 9. One owner's rule missing: the warning names only that owner.
make_db "delete from package_cleanup_rule where id = 2;"
run_gitea 1 0 verify
check "verify warns for the owner with no rule only" \
  '[ "$RC" -eq 0 ] && grep -qE "for: asyla \(README" <<<"$OUT"'

# 10. The DB cannot be read (no Gitea DB yet, or the container is down): a warning, exit 0.
rm -f "$T/gitea.db"
run_gitea 1 0 verify
check "verify warns when the rules cannot be read, exit 0" \
  '[ "$RC" -eq 0 ] && grep -qF "[WARN] Could not read the package cleanup rules" <<<"$OUT"'
make_db

# 11. Cron drift (control for 7): SCHEDULE at Gitea's default and RUN_AT_START unset. verify warns
#     naming both keys and the fix, and still exits 0.
make_ini "SCHEDULE = @midnight"
run_gitea 1 0 verify
check "verify warns on cron drift, exit 0" \
  '[ "$RC" -eq 0 ] && grep -qF "[WARN] app.ini [cron.cleanup_packages] differs from the README" <<<"$OUT" && grep -qF "RUN_AT_START is unset (Gitea'"'"'s default true)" <<<"$OUT" && grep -qF "SCHEDULE is '"'"'@midnight'"'"'" <<<"$OUT" && grep -qF "gitea.sh cron-config sets it" <<<"$OUT" && grep -qF "Cleanup rules for theOrg, asyla, personal as in the README" <<<"$OUT"'

# 12. No app.ini (a host before Gitea's first start): a warning, exit 0.
rm -f "$T/app.ini"
run_gitea 1 0 verify
check "verify warns when app.ini cannot be read, exit 0" \
  '[ "$RC" -eq 0 ] && grep -qF "[WARN] Could not read $T/app.ini" <<<"$OUT"'

# 13. ENABLED = false with the two keys right: a warning that the job does not run, exit 0.
make_ini "ENABLED = false
RUN_AT_START = false
SCHEDULE = 10 3 * * *"
run_gitea 1 0 verify
check "verify warns when the cleanup job is off, exit 0" \
  '[ "$RC" -eq 0 ] && grep -qF "[WARN] app.ini [cron.cleanup_packages] ENABLED is '"'"'false'"'"'" <<<"$OUT"'

# 14. app.ini written after Gitea started: verify notes the running Gitea has the old schedule.
make_ini
STANDIN_STARTED="2026-01-01T00:00:00.123456789Z" run_gitea 1 0 verify
check "verify notes app.ini changed after Gitea started" \
  '[ "$RC" -eq 0 ] && grep -qF "[INFO] app.ini changed after Gitea started (2026-01-01T00:00:00Z)" <<<"$OUT" && ! grep -q "WARN" <<<"$OUT"'

# 15. Control for 14: Gitea started after app.ini was written, so no note.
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
