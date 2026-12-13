#!/bin/bash
# Offline test of `gitea.sh verify` and `gitea.sh restart verify` (d04/apps/gitea/gitea.sh, the one
# copy since Gitea left d03 on 2026-10-16), where a local :3000 failure fails verify (case 5), and
# verify's read-only print of the package cleanup rules, which warns on drift (cases 7-10; theOrg's
# keep pattern in 7a-7d; the pinned theOrg images in 7e-7h), and its read-only check of app.ini's
# [cron.cleanup_packages] (cases 11-15). Also the switches keep-pins-plan and keep-pins (7i-7k).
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
# PINS: the 22 commits of theOrg's rule, a frozen list (asyla #2224): never add one. KEEP_BEFORE is
# the rule as it was in Gitea on 2026-12-13: the first 20 of them and no deploy- tags.
PINS='aa1af97aba037256eb10b0de16bd5b91bcab870e|beff7c55c9880facd23a1c289f667de5c1692795-20261126'
PINS="$PINS|d706369c435a092948f4e86fad36f1a8a74cac51|10b25f3905dd3240cf9651773a17b8d41eb29adb"
PINS="$PINS|19012224e30a1cfa1b53fc42c1d21d95f23e07cf|40afd21b0975e66b9ed69ca3b35c682a77c776db"
PINS="$PINS|696e15527e0dedc6d58f405b920f9382d351e170|3572ad8b14ca020ecf8eace649e9b1b4027a7585"
PINS="$PINS|6ff1842a27931ec34c30abda10803643d984a18c|2c9beed9b87b48d5fd24df784bcac3c18b112afa"
PINS="$PINS|e2f1711931876a0d6c9176319a07adfbdfa4ddfc|4e83164e8d6a8b875cf524c13c90078ccb5bdbd2"
PINS="$PINS|14476a2cb0edd22a1dc553fabf4f49d466589b41|044cc56dd2d39e20f81c085549ca0303ac7998b9"
PINS="$PINS|97cc077e4243effa4ea2dfa12d04e8ca86fba31e|cb177851f7f7fab9957650f732655fa883970b40"
PINS="$PINS|393fefc065fbe69f12eadc5a4654ce082b99caa5|5e3aaea6e456c839a7750bc406398cb27b654591"
PINS="$PINS|ac1e4afbfdea17b8065314755011a0c8dc3387b7|f4a365403e4aea0b8563d9097af9d191b795bde8"
PINS="$PINS|bb6554cd1d3b9c87300410dc776be7554983a12b|da1d0ca01dd8751f996cdaac9b76de941215da21"
HOSTID='hostid-[0-9]{8}(\.[0-9]+)?'
KEEP="($PINS|deploy-.+|$HOSTID)"
KEEP_BEFORE="(${PINS%|*|*}|$HOSTID)"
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
create table user (id integer primary key, name text not null, lower_name text not null);
create table package_cleanup_rule (id integer primary key, enabled integer not null default 0,
  owner_id integer not null default 0, type text not null, keep_count integer not null default 0,
  keep_pattern text not null default '', remove_days integer not null default 0,
  remove_pattern text not null default '', match_full_name integer not null default 0,
  created_unix integer not null default 0, updated_unix integer not null default 0);
insert into user values (5, 'theOrg', 'theorg'), (7, 'asyla', 'asyla'), (9, 'personal', 'personal'), (11, 'shepner', 'shepner');
insert into package_cleanup_rule (id, enabled, owner_id, type, keep_count, keep_pattern, remove_days, remove_pattern)
  values (1, 1, 5, 'container', 0, '', 7, ''), (2, 1, 7, 'container', 0, '', 7, ''), (3, 1, 9, 'container', 0, '', 7, '');
""")
con.execute("update package_cleanup_rule set keep_pattern = ? where id = 1", (sys.argv[3],))
# The tables that keep_pins.py reads, as after a keeper run: by-tag has a frozen commit's tag, by-digest
# the tag that theOrg pushed, and each a deploy- tag on the same digest.
con.executescript("""
create table package (id integer primary key, owner_id integer, type text, lower_name text);
create table package_version (id integer primary key, package_id integer, lower_version text,
  created_unix integer, is_internal integer);
create table package_file (id integer primary key, version_id integer, lower_name text, is_lead integer);
create table package_property (id integer primary key, ref_type integer, ref_id integer, name text, value text);
create table access_token (id integer primary key, uid integer, name text, created_unix integer);
insert into package values (1, 5, 'container', 'by-tag'), (2, 5, 'container', 'by-digest');
""")
frozen = sys.argv[3].strip("(").split("|")[0]
tags = [(1, frozen, "a"), (1, "deploy-" + frozen, "a"), (2, "c" * 40, "b"), (2, "deploy-%s.%s" % ("c" * 40, "b" * 12), "b")]
for n, (package, tag, digest) in enumerate(tags, 1):
    con.execute("insert into package_version values (?, ?, ?, unixepoch(), 0)", (n, package, tag))
    con.execute("insert into package_file values (?, ?, 'manifest.json', 1)", (100 + n, n))
    con.execute("insert into package_property values (?, 0, ?, 'container.manifest.tagged', 'true')", (200 + n, n))
    con.execute("insert into package_property values (?, 1, ?, 'container.digest', ?)", (300 + n, 100 + n, "sha256:" + digest * 64))
con.executescript(sys.argv[2])
con.commit()
PY
}
make_db

# The pin list that d04's update_scripts.sh writes, with the fixture's two images. make_pins [ref ...]
# adds more.
PIN_BY_DIGEST="gitea.asyla.org/theorg/by-digest:$(printf 'c%.0s' {1..40})@sha256:$(printf 'b%.0s' {1..64})"
make_pins() {
  local ref
  printf '# theOrg image pins: commit=%040d time=%s count=%s\n' 0 "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(($# + 2))" > "$T/theorg-pins.txt"
  for ref in "$PIN_BY_DIGEST" "gitea.asyla.org/theorg/by-tag:${PINS%%|*}" "$@"; do
    printf '%s\td06/apps/x/compose.yml\n' "$ref" >> "$T/theorg-pins.txt"
  done
}
make_pins

# `keep-pins` asks getent where gitea.asyla.org is (FAKE_RESOLVES=none: nowhere) and hostname for this
# host's addresses.
printf '#!/bin/bash\n[ "${FAKE_RESOLVES:-}" = none ] && exit 2\nprintf "%%s STREAM\\n" "${FAKE_RESOLVES:-192.0.2.1}"\n' > "$T/bin/getent"
printf '#!/bin/bash\necho "192.0.2.1 "\n' > "$T/bin/hostname"
chmod +x "$T/bin/getent" "$T/bin/hostname"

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
# no-op, except `inspect`, which for .State.Running prints STANDIN_RUNNING (default true) or fails with
# INSPECT_ERROR, and else prints STANDIN_STARTED (Gitea's start time) when it is set.
cat > "$T/bin/docker" <<STUB
#!/bin/bash
case " \$* " in
  *" inspect "*State.Running*)
    [ -z "\${INSPECT_ERROR:-}" ] || { printf '\\n%s\\n' "\$INSPECT_ERROR" >&2; exit 1; }
    echo "\${STANDIN_RUNNING:-true}" ;;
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
    GITEA_PUBLIC_URL="http://127.0.0.1:$PORT" GITEA_APP_INI="$T/app.ini" \
    GITEA_PINS_FILE="$T/theorg-pins.txt" bash "${SH:-$GITEA_SH}" "$@" 2>&1)"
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

# 7. Cleanup rules, pinned images and the cron section as on d04: verify prints each rule, the pins'
#    result and the cron keys, and does not warn.
run_gitea 1 0 verify
check "verify prints the three cleanup rules, the pins and the cron keys, no warning" \
  '[ "$RC" -eq 0 ] && grep -qF "All 2 pinned theOrg images have a tag that the cleanup rule keeps" <<<"$OUT" && grep -qF "1|theOrg|1|container|0|7|'"'\$KEEP'|''"'" <<<"$OUT" && grep -qF "2|asyla|1|container|0|7|" <<<"$OUT" && grep -qF "3|personal|1|container|0|7|" <<<"$OUT" && grep -qF "Cleanup rules for theOrg, asyla, personal as in the README" <<<"$OUT" && grep -qF "[INFO] app.ini [cron.cleanup_packages]: RUN_AT_START = false, SCHEDULE = 10 3 * * * as in the README" <<<"$OUT" && ! grep -q "WARN" <<<"$OUT"'

# 7a. Before the operator has pasted the final text (asyla #2224), theOrg's rule is the one of 20
#     commits. verify warns for theOrg only, prints the pattern to set, and still exits 0. It judges
#     the pins by that live rule, which keeps the frozen commit but no deploy- tag.
make_db "update package_cleanup_rule set keep_pattern = '$KEEP_BEFORE' where id = 1;"
run_gitea 1 0 verify
check "verify warns for theOrg until its rule has the final pattern, and for the pin that the live rule does not keep, exit 0" \
  '[ "$RC" -eq 0 ] && [ "$(grep -c "is not covered" <<<"$OUT")" -eq 1 ] && grep -qF "[WARN] theOrg image $PIN_BY_DIGEST is not covered" <<<"$OUT" && grep -qE "^\[WARN\] No enabled .* for: theOrg \(README" <<<"$OUT" && grep -qF "[WARN] theOrg'"'"'s keep pattern in the README: $KEEP" <<<"$OUT" && ! grep -q "Cleanup rules for .* as in the README" <<<"$OUT"'

# 7b. Drift too: the 20 commits with deploy-, the 22 without deploy-, the 22 without hostid, deploy-
#     alone (the commits lost), no pattern at all, and the right alternatives in another order: verify
#     compares the text.
for p in "(${PINS%|*|*}|deploy-.+|$HOSTID)" "($PINS|$HOSTID)" "($PINS|deploy-.+)" '(deploy-.+)' '' \
  "($PINS|$HOSTID|deploy-.+)"; do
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
#     ((?i)\A<pattern>\z on the tag), deploy- tags, hostid releases and the frozen commits, and no
#     other tag.
OUT="$(python3 - "$REPO/d04/apps/gitea/README.md" "$KEEP" "${PINS//|/ }" <<'PY' 2>&1
import re, sys
readme, keep, pins = open(sys.argv[1], encoding="utf-8").read(), sys.argv[2], sys.argv[3].split()
assert f"```text\n{keep}\n```" in readme, "README's keep pattern differs"
assert len(pins) == 22, pins
rx = re.compile(r"(?i)\A%s\Z" % keep)   # Python's \Z is Go's \z
for tag in pins + ["hostid-20261202", "hostid-20261202.2", "hostid-20261202.10",
                   "deploy-x", "deploy-" + "f" * 40, "deploy-" + "f" * 40 + "." + "a" * 12]:
    assert rx.search(tag), f"not kept: {tag}"
for tag in ["xdeploy-1", "deploy-", "deploy","hostid-2026120", "hostid-202612021", "hostid-20261202.", "hostid-20261202-x", "xhostid-20261202",
            "workload-identity-hostid/hostid-20261202", "hostid-", "f" * 40, "sha256:" + "a" * 64, "latest",
            pins[1].split("-")[0], *(p + "0" for p in pins), *("0" + p for p in pins), *(p[:-1] for p in pins)]:
    assert not rx.search(tag), f"kept: {tag}"
PY
)"
RC=$?; TOOK=0
check "the README's keep pattern is verify's; it keeps deploy- tags, hostid releases and the frozen commits only" '[ "$RC" -eq 0 ]'

# 7e. No deploy- tags: by-digest's image has only a tag that the rule does not keep. One warning that
#     names it and its file, none for by-tag, exit 0.
make_db "delete from package_version where lower_version like 'deploy-%';"
run_gitea 1 0 verify
check "verify warns for the pinned image that no kept tag covers, exit 0" \
  '[ "$RC" -eq 0 ] && [ "$(grep -c WARN <<<"$OUT")" -eq 1 ] && grep -qE "^\[WARN\] theOrg image $PIN_BY_DIGEST is not covered: .*d06/apps/x/compose.yml" <<<"$OUT"'
make_db

# 7f. A pin that the registry does not have: the same.
make_pins "gitea.asyla.org/theorg/gone:deploy-1"
run_gitea 1 0 verify
check "verify warns for a pin that the registry does not have, exit 0" \
  '[ "$RC" -eq 0 ] && [ "$(grep -c WARN <<<"$OUT")" -eq 1 ] && grep -qF "[WARN] theOrg image gitea.asyla.org/theorg/gone:deploy-1 is not covered" <<<"$OUT"'
make_pins

# 7g. No pin list (before the first nightly scripts run), and a damaged one: one warning, exit 0.
rm -f "$T/theorg-pins.txt"
run_gitea 1 0 verify
check "verify warns when the pin list is missing, exit 0" \
  '[ "$RC" -eq 0 ] && [ "$(grep -c WARN <<<"$OUT")" -eq 1 ] && grep -qF "no pin list $T/theorg-pins.txt" <<<"$OUT"'
echo "not a list" > "$T/theorg-pins.txt"
run_gitea 1 0 verify
check "verify warns when the pin list is damaged, exit 0" \
  '[ "$RC" -eq 0 ] && [ "$(grep -c WARN <<<"$OUT")" -eq 1 ] && grep -qF "is damaged" <<<"$OUT"'
make_pins

# 7h. No keeper beside gitea.sh, and one that breaks: a warning, exit 0.
mkdir "$T/alone"
cp "$GITEA_SH" "$T/alone/gitea.sh"
SH="$T/alone/gitea.sh" run_gitea 1 0 verify
check "verify warns when keep_pins.py is missing, exit 0" \
  '[ "$RC" -eq 0 ] && [ "$(grep -c WARN <<<"$OUT")" -eq 1 ] && grep -qF "$T/alone/keep_pins.py is missing" <<<"$OUT"'
echo "raise SystemExit(3)" > "$T/alone/keep_pins.py"
SH="$T/alone/gitea.sh" run_gitea 1 0 verify
check "verify warns when keep_pins.py breaks, exit 0" \
  '[ "$RC" -eq 0 ] && [ "$(grep -c WARN <<<"$OUT")" -eq 1 ] && grep -qF "[WARN] Pinned theOrg images not checked: see above" <<<"$OUT"'

# 7i. keep-pins where it does not apply: refused with exit 3 before the keeper runs, in one line, with no
#     word of a backup and no usage text. Another host serves gitea.asyla.org; no container, a stopped
#     one, or no docker daemon (docker's own texts, Docker 29.10.1 and older). Exit 1 when the question
#     has no answer: docker refuses, or the name does not resolve. keep-pins-plan only reads, so it runs.
refused='[ "$(wc -l <<<"$OUT")" -eq 1 ] && grep -q "^\[ERROR\].*; not changing image tags" <<<"$OUT" && ! grep -qE "backing up|Usage" <<<"$OUT"'
FAKE_RESOLVES=192.0.2.9 run_gitea 1 0 keep-pins
check "keep-pins, name resolves elsewhere: refused, exit 3" \
  '[ "$RC" -eq 3 ] && grep -q "resolves to 192.0.2.9" <<<"$OUT" && '"$refused"
STANDIN_RUNNING=false run_gitea 1 0 keep-pins
check "keep-pins, Gitea is stopped: refused, exit 3" '[ "$RC" -eq 3 ] && '"$refused"
for e in "Error response from daemon: No such container: gitea" \
  "Cannot connect to the Docker daemon at unix:///var/run/docker.sock. Is the docker daemon running?" \
  "failed to connect to the docker API at unix:///var/run/docker.sock; check if the path is correct and if the daemon is running: dial unix /var/run/docker.sock: connect: no such file or directory"; do
  # The name does not resolve either: the container is asked first, as on a new host.
  INSPECT_ERROR="$e" FAKE_RESOLVES=none run_gitea 1 0 keep-pins
  check "keep-pins, '${e:0:42}...': refused, exit 3" '[ "$RC" -eq 3 ] && grep -qF "$e" <<<"$OUT" && '"$refused"
done
for e in "permission denied while trying to connect to the docker API at unix:///var/run/docker.sock" \
  "Error response from daemon: some other failure"; do
  INSPECT_ERROR="$e" FAKE_RESOLVES=192.0.2.9 run_gitea 1 0 keep-pins
  check "keep-pins, '${e:0:42}...': exit 1" '[ "$RC" -eq 1 ] && grep -qF "$e" <<<"$OUT" && '"$refused"
done
FAKE_RESOLVES=none run_gitea 1 0 keep-pins
check "keep-pins, the name does not resolve: exit 1" \
  '[ "$RC" -eq 1 ] && grep -q "does not resolve here" <<<"$OUT" && '"$refused"
FAKE_RESOLVES=192.0.2.9 run_gitea 1 0 keep-pins-plan
check "keep-pins-plan, name resolves elsewhere: runs" \
  '[ "$RC" -eq 0 ] && grep -qF "[PLAN] no change" <<<"$OUT" && grep -qF "All 2 pins are covered" <<<"$OUT"'

# 7j. keep-pins on the serving host (control for 7i): nothing to change, exit 0. With the live rule not
#     yet changed it fails although the deploy- tag is there, and prints no usage text. (keep_pins.py's
#     own changes: test_gitea_keep_pins.py.)
run_gitea 1 0 keep-pins
check "keep-pins, every pin kept: no change, exit 0" \
  '[ "$RC" -eq 0 ] && grep -qF "No change needed" <<<"$OUT" && grep -qF "All 2 pins are covered" <<<"$OUT"'
make_db "update package_cleanup_rule set keep_pattern = '$KEEP_BEFORE' where id = 1;"
for sw in keep-pins keep-pins-plan; do
  run_gitea 1 0 "$sw"
  check "$sw, the live rule keeps no deploy- tag: exit 1" \
    '[ "$RC" -eq 1 ] && grep -qF "[ERROR] $PIN_BY_DIGEST is not covered" <<<"$OUT" && ! grep -q "Usage" <<<"$OUT"'
done
rm -f "$T/gitea.db"
run_gitea 1 0 keep-pins
check "keep-pins, the DB cannot be read: exit 1" \
  '[ "$RC" -eq 1 ] && grep -qF "[ERROR] Could not read theOrg" <<<"$OUT" && ! grep -q "Usage" <<<"$OUT"'

# 7k. "Match full name" is on in theOrg's rule, its text unchanged: Gitea matches no tag then. verify
#     prints the column (last), warns for theOrg and for every pin and passes; the keeper's switches
#     fail, also when the only pin is latest, which no pattern has to keep. Controls: 7, 7j, and here
#     the same list with it off.
make_db "update package_cleanup_rule set match_full_name = 1 where id = 1;"
run_gitea 1 0 verify
check "verify warns when theOrg's rule matches the full name, exit 0" \
  '[ "$RC" -eq 0 ] && grep -qF "|remove_pattern|match_full_name):" <<<"$OUT" && grep -qF "1|theOrg|1|container|0|7|'"'\$KEEP'|''|1"'" <<<"$OUT" && grep -qE "^\[WARN\] No enabled .*\"Match full name\" off for: theOrg \(README" <<<"$OUT" && grep -qF "[WARN] \"Match full name\" is ON" <<<"$OUT" && [ "$(grep -c "is not covered" <<<"$OUT")" -eq 2 ]'
for sw in keep-pins keep-pins-plan; do
  run_gitea 1 0 "$sw"
  check "$sw, the rule matches the full name: exit 1, every pin uncovered" \
    '[ "$RC" -eq 1 ] && grep -qF "[ERROR] \"Match full name\" is ON" <<<"$OUT" && [ "$(grep -c "is not covered" <<<"$OUT")" -eq 2 ] && ! grep -q "Usage" <<<"$OUT"'
done
latest="insert into package_version values (9, 1, 'latest', unixepoch(), 0); insert into package_file values (109, 9, 'manifest.json', 1);
  insert into package_property values (209, 0, 9, 'container.manifest.tagged', 'true'), (309, 1, 109, 'container.digest', 'sha256:$(printf 'a%.0s' {1..64})');"
printf '# theOrg image pins: commit=%040d time=%s count=1\ngitea.asyla.org/theorg/by-tag:latest\tx\n' 0 "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$T/theorg-pins.txt"
for full in 1 0; do
  make_db "$latest update package_cleanup_rule set match_full_name = $full where id = 1;"
  for sw in keep-pins keep-pins-plan; do
    run_gitea 1 0 "$sw"
    check "$sw, only latest is pinned, match_full_name $full: exit $full" \
      '[ "$RC" -eq "$full" ] && grep -qF "All 1 pins are covered" <<<"$OUT" && [ "$(grep -cF "[ERROR]" <<<"$OUT")" -eq "$full" ]'
  done
done
make_pins
make_db "update package_cleanup_rule set match_full_name = 1 where id = 3;"
run_gitea 1 0 verify
check "verify warns for personal only when its rule matches the full name, exit 0" \
  '[ "$RC" -eq 0 ] && [ "$(grep -c WARN <<<"$OUT")" -eq 1 ] && grep -qE "off for: personal \(README" <<<"$OUT"'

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
