#!/bin/bash
# Offline test of `gitea.sh local-password-plan|local-password-retire|local-password-set`
# (d04/apps/gitea/gitea.sh; asyla #1988): retiring a user's local password to an unrecoverable random
# value through Gitea's admin API, with a temporary token that deletes itself, and the undo.
# Touches no host and no real Gitea: `docker` is a stub on PATH that logs every argv it gets
# (argv.log) and runs the real sqlite3 against a fixture gitea.db with the tables of Gitea 1.27.3
# this uses (user, external_login_user, login_source, access_token, two_factor, webauthn_credential;
# column names from models/user/user.go, models/user/external_login_user.go, models/auth/source.go,
# models/auth/access_token.go, models/auth/twofactor.go, models/auth/webauthn.go). In the stub
# container, a fake `gitea` emulates `admin user generate-access-token --raw` (a token made at run
# time, recorded in minted) and a fake `curl -K -` emulates the API on the fixture: PATCH
# /api/v1/admin/users/{name} as services/user/update.go UpdateAuth does (recording the password it
# got in received, the server's side) and DELETE /api/v1/token. Every process the script starts
# (docker, the fake gitea and curl, and a wrapper around each host command) logs its argv (argv.log)
# and its whole environment (env.log). Each case then checks that no minted token and no password
# the server got is in any argv, the output, the environment of any process, or any file under the
# test directory (TMPDIR included) but the stubs' own records.
# Needs bash, python3 and sqlite3. Run from anywhere:
#
#   scripts/tests/test_gitea_local_pw.sh
# (not *password*: .gitignore keeps every such name out of the repo)
#
# Exit 0 when every case passes.

set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GITEA_SH="$REPO/d04/apps/gitea/gitea.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/home" "$T/bin" "$T/gbin" "$T/wbin" "$T/tmp"
ln -s "$REPO" "$T/home/scripts"

# The undo's new value: plain words, nothing that looks like a real one. It holds a double quote and
# a backslash, which JSON and curl's config quoting both escape, so case 11 proves the round trip.
# UNDO_WORDS is a plain part of it, found by no_leak in any escaped copy too.
UNDO_WORDS="fixture-words-for-the-undo-step"
UNDO_VALUE="$UNDO_WORDS \"quoted\" back\\slash"

cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env python3
"""docker stub: `docker exec [-i] [-u git] [-e NAME] gitea CMD...` against $STUB_DIR's fixtures."""
import json, os, subprocess, sys

d = os.environ["STUB_DIR"]
with open(os.path.join(d, "argv.log"), "a") as log:
    log.write("docker " + json.dumps(sys.argv[1:]) + "\n")
with open(os.path.join(d, "env.log"), "a") as log:
    for k, v in sorted(os.environ.items()):
        log.write(f"docker {k}={v}\n")
a = sys.argv[1:]
if a[:1] != ["exec"]:
    sys.exit(f"stub docker: unexpected {a[:2]}")
a = a[1:]
gbin = os.path.join(d, "gbin")
env = {"PATH": gbin + os.pathsep + os.environ["PATH"], "STUB_DIR": d}
interactive = False
while a and a[0].startswith("-"):
    if a[0] == "-i":
        interactive = True
    if a[0] == "-e":
        name, eq, value = a[1].partition("=")
        env[name] = value if eq else os.environ.get(name, "")
    a = a[2:] if a[0] in ("-u", "-e", "-w") else a[1:]
if a[:1] != ["gitea"]:
    sys.exit(f"stub docker: container {a[:1]}")
cmd = a[1:]
db = os.path.join(d, "gitea.db")
if cmd[0] == "sqlite3":
    args = [x if x != "/data/gitea/gitea.db" else db for x in cmd[1:]]
    with open(os.path.join(d, "sql.log"), "a") as log:
        log.write(json.dumps(args) + "\n")
    sys.exit(subprocess.run(["sqlite3", *args], stdin=sys.stdin if interactive else subprocess.DEVNULL).returncode)
if cmd[0] in ("gitea", "curl"):
    sys.exit(subprocess.run([os.path.join(gbin, cmd[0]), *cmd[1:]], env=env,
                            stdin=sys.stdin if interactive else subprocess.DEVNULL).returncode)
sys.exit(f"stub docker: unexpected {cmd}")
STUB

cat > "$T/gbin/gitea" <<'STUB'
#!/usr/bin/env python3
"""fake gitea CLI in the stub container: `admin user generate-access-token -u U -t NAME --scopes S --raw`."""
import hashlib, json, os, sqlite3, sys, time

d = os.environ["STUB_DIR"]
with open(os.path.join(d, "argv.log"), "a") as log:
    log.write("gitea " + json.dumps(sys.argv[1:]) + "\n")
with open(os.path.join(d, "env.log"), "a") as log:
    for k, v in sorted(os.environ.items()):
        log.write(f"gitea {k}={v}\n")
a = sys.argv[1:]
if a[:3] != ["admin", "user", "generate-access-token"]:
    sys.exit(f"stub gitea: unexpected {a[:3]}")
opts, i = {}, 3
while i < len(a):
    if a[i] == "--raw":
        opts["raw"] = True
        i += 1
    else:
        opts[a[i].lstrip("-")] = a[i + 1]
        i += 2
if os.path.exists(os.path.join(d, "mint-fail")):
    sys.exit("stub gitea: mint refused (fixture)")
con = sqlite3.connect(os.path.join(d, "gitea.db"))
row = con.execute("select id from user where lower_name = lower(?)", (opts["u"],)).fetchone()
if not row:
    sys.exit("user does not exist")
if con.execute("select 1 from access_token where uid = ? and name = ?", (row[0], opts["t"])).fetchone():
    sys.exit("access token name has been used already")
made = hashlib.sha1(f"{opts['t']}{time.time_ns()}".encode()).hexdigest()
con.execute("insert into access_token (uid, name, token_hash, token_salt, token_last_eight, scope) values (?, ?, ?, '', ?, ?)",
            (row[0], opts["t"], hashlib.sha256(made.encode()).hexdigest(), made[-8:], opts["scopes"]))
con.commit()
with open(os.path.join(d, "minted"), "a") as f:
    f.write(made + "\n")
print(made if opts.get("raw") else f"Access token was successfully created: {made}")
STUB

cat > "$T/gbin/curl" <<'STUB'
#!/usr/bin/env python3
"""fake curl in the stub container: `curl -K -`, its config on stdin, against a fake Gitea API."""
import hashlib, json, os, re, sqlite3, sys, uuid

d = os.environ["STUB_DIR"]
with open(os.path.join(d, "argv.log"), "a") as log:
    log.write("curl " + json.dumps(sys.argv[1:]) + "\n")
with open(os.path.join(d, "env.log"), "a") as log:
    for k, v in sorted(os.environ.items()):
        log.write(f"curl {k}={v}\n")
if sys.argv[1:] != ["-K", "-"]:
    sys.exit(f"stub curl: unexpected argv {sys.argv[1:]}")

def unquote(v):
    if not (v.startswith('"') and v.endswith('"')):
        return v
    out, i, s = [], 0, v[1:-1]
    while i < len(s):
        if s[i] == "\\" and i + 1 < len(s):
            out.append({"n": "\n", "t": "\t", "r": "\r", "v": "\v"}.get(s[i + 1], s[i + 1]))
            i += 2
        else:
            out.append(s[i])
            i += 1
    return "".join(out)

cfg = {"header": []}
for line in sys.stdin.read().splitlines():
    m = re.match(r'^([a-z-]+)(?:\s*=\s*(.*))?$', line)
    if not m:
        sys.exit(f"stub curl: bad config line")
    key, val = m.group(1), unquote(m.group(2) or "")
    if key == "header":
        cfg["header"].append(val)
    else:
        cfg[key] = val
for k in ("silent", "show-error", "url", "request", "write-out"):
    if k not in cfg:
        sys.exit(f"stub curl: config lacks {k}")
con = sqlite3.connect(os.path.join(d, "gitea.db"))

def reply(code, body=None):
    if body is not None:
        sys.stdout.write(json.dumps(body))
    sys.stdout.write(cfg["write-out"].replace("%{http_code}", str(code)))
    with open(os.path.join(d, "api.log"), "a") as log:
        log.write(f"{cfg['request']} {cfg['url']} {code}\n")
    sys.exit(0)

bearer = None
for h in cfg["header"]:
    name, _, v = h.partition(":")
    parts = v.split()
    if name.lower() == "authorization" and len(parts) == 2 and parts[0].lower() in ("token", "bearer"):
        bearer = parts[1]
row = None
if bearer:
    row = con.execute("select a.id, a.uid, a.scope, u.is_admin, u.must_change_password from access_token a join user u on u.id = a.uid where a.token_hash = ?",
                      (hashlib.sha256(bearer.encode()).hexdigest(),)).fetchone()
if not row:
    reply(401, {"message": "token is required"})
tid, uid, scope, is_admin, mcp = row
if mcp:
    reply(403, {"message": "You must change your password."})
path = cfg["url"].split("/api/v1", 1)[1]

if cfg["request"] == "DELETE" and path == "/token":
    if os.path.exists(os.path.join(d, "delete-fail")):
        reply(500, {"message": "fixture failure"})
    con.execute("delete from access_token where id = ?", (tid,))
    con.commit()
    reply(204)

m = re.fullmatch(r"/admin/users/([^/]+)", path)
if cfg["request"] == "PATCH" and m:
    if "write:admin" not in scope.split(",") and scope != "all":
        reply(403, {"message": "token does not have required scope"})
    if not is_admin:
        reply(403, {"message": "user should be the site admin"})
    if "Content-Type: application/json" not in cfg["header"]:
        reply(422, {"message": "not JSON"})
    p = os.path.join(d, "patch-status")
    if os.path.exists(p):
        reply(int(open(p).read()), {"message": "fixture refusal"})
    form = json.loads(cfg.get("data", "{}"))
    with open(os.path.join(d, "patch.log"), "a") as log:   # the fields and must_change_password only
        log.write(json.dumps({"keys": sorted(form), "must_change_password": form.get("must_change_password")}) + "\n")
    u = con.execute("select id, login_type from user where lower_name = lower(?)", (m.group(1),)).fetchone()
    if not u:
        reply(404, {"message": "user not found"})
    if form.get("source_id"):   # optional.FromNonDefault: 0 changes nothing
        st = con.execute("select type from login_source where id = ?", (form["source_id"],)).fetchone()
        con.execute("update user set login_source = ?, login_type = ? where id = ?", (form["source_id"], st[0], u[0]))
    if "login_name" in form:
        con.execute("update user set login_name = ? where id = ?", (form["login_name"], u[0]))
    pw = form.get("password", "")
    if pw and u[1] in (0, 1, 6):
        if len(pw) < 8:
            reply(400, {"message": "password must be at least 8 characters"})
        salt = uuid.uuid4().hex[:10]
        con.execute("update user set passwd = ?, salt = ? where id = ?", (hashlib.sha256((salt + pw).encode()).hexdigest(), salt, u[0]))
        with open(os.path.join(d, "received"), "a") as f:
            f.write(pw + "\n")
    if form.get("must_change_password") is not None:   # optional.FromPtr: omitted leaves it
        con.execute("update user set must_change_password = ? where id = ?", (1 if form["must_change_password"] else 0, u[0]))
    con.commit()
    reply(200, {"id": u[0], "login": m.group(1)})
reply(404, {"message": "not found"})
STUB
chmod +x "$T/bin/docker" "$T/gbin/gitea" "$T/gbin/curl"

# Each host command gitea.sh runs besides docker goes through a wrapper that logs its argv and its
# whole environment (bash builtins only, so a wrapper never calls another), then runs the real command.
for c in head base64 date tr sed grep tail cat python3; do
  printf '#!/bin/bash\nprintf "host %s %%s\\n" "$*" >> "$STUB_DIR/argv.log"\nwhile IFS= read -r l; do printf "host %s %%s\\n" "$l"; done < <(compgen -e | while IFS= read -r n; do printf "%%s=%%s\\n" "$n" "${!n}"; done) >> "$STUB_DIR/env.log"\nexec %s "$@"\n' \
    "$c" "$c" "$(command -v "$c")" > "$T/wbin/$c"
  chmod +x "$T/wbin/$c"
done

make_db() {   # make_db [extra SQL]: shepner (id 1, site admin, local) linked to keycloak; opsadmin (id 2)
  rm -f "$T/gitea.db" "$T/minted" "$T/received" "$T/patch.log" "$T/api.log" "$T/patch-status" "$T/delete-fail" "$T/mint-fail"
  sqlite3 "$T/gitea.db" "
CREATE TABLE user (id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, lower_name TEXT NOT NULL, name TEXT NOT NULL, type INTEGER NULL, login_type INTEGER NULL, login_source INTEGER DEFAULT 0 NOT NULL, login_name TEXT NULL, passwd TEXT NOT NULL, passwd_hash_algo TEXT DEFAULT 'argon2' NOT NULL, salt TEXT NULL, must_change_password INTEGER DEFAULT 0 NOT NULL, is_active INTEGER NULL, is_admin INTEGER NULL, prohibit_login INTEGER DEFAULT 0 NOT NULL);
CREATE TABLE login_source (id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, type INTEGER NULL, name TEXT NULL, is_active INTEGER DEFAULT 0 NOT NULL, is_sync_enabled INTEGER DEFAULT 0 NOT NULL, two_factor_policy TEXT DEFAULT '' NOT NULL, cfg TEXT NULL);
CREATE TABLE external_login_user (external_id TEXT NOT NULL, user_id INTEGER NOT NULL, login_source_id INTEGER NOT NULL, provider TEXT NULL, email TEXT NULL, name TEXT NULL, PRIMARY KEY (external_id, login_source_id));
CREATE TABLE access_token (id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, uid INTEGER NULL, name TEXT NULL, token_hash TEXT NULL, token_salt TEXT NULL, token_last_eight TEXT NULL, scope TEXT NULL, created_unix INTEGER NULL, updated_unix INTEGER NULL);
CREATE TABLE two_factor (id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, uid INTEGER NULL, secret TEXT NULL, scratch_salt TEXT NULL, scratch_hash TEXT NULL);
CREATE TABLE webauthn_credential (id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, name TEXT NULL, lower_name TEXT NULL, user_id INTEGER NULL, credential_id BLOB NULL);
INSERT INTO user (id, lower_name, name, type, login_type, login_source, login_name, passwd, salt, must_change_password, is_active, is_admin, prohibit_login)
  VALUES (1, 'shepner', 'shepner', 0, 1, 0, '', 'fixture-stored-hash-one', 'saltone', 0, 1, 1, 0),
         (2, 'opsadmin', 'opsadmin', 0, 1, 0, '', 'fixture-stored-hash-two', 'salttwo', 0, 1, 1, 0);
INSERT INTO login_source (id, type, name, is_active, cfg) VALUES (1, 6, 'keycloak', 1, '{}');
INSERT INTO external_login_user (external_id, user_id, login_source_id, provider, email, name) VALUES ('kc-subject-one', 1, 1, 'openidConnect', 'shepner@example.org', 'shepner');
INSERT INTO access_token (uid, name, token_hash, token_salt, token_last_eight, scope) VALUES (1, 'laptop-git', 'fixture-hash-of-laptop-git', 'x', 'lastei8a', 'write:repository'), (1, 'ci-pusher', 'fixture-hash-of-ci-pusher', 'x', 'lastei8b', 'write:package');
INSERT INTO two_factor (uid, secret) VALUES (1, 'fixture-not-a-totp-key');
${1:-}"
}
dump() { sqlite3 "$T/gitea.db" .dump; }
q() { sqlite3 "$T/gitea.db" "$1"; }

run() {   # run SCRIPT SWITCH [STDIN]: output in $T/out, exit in $rc
  : > "$T/argv.log"; : > "$T/env.log"; : > "$T/sql.log"
  printf '%s' "${3:-}" | env HOME="$T/home" PATH="$T/bin:$T/wbin:$PATH" STUB_DIR="$T" TMPDIR="$T/tmp" \
    bash "$1" "$2" > "$T/out" 2>&1
  rc=$?
}

fails=0
ok()   { echo "[PASS] $1"; }
bad()  { echo "[FAIL] $1"; sed 's/^/       /' "$T/out"; fails=$((fails + 1)); }
has()  { grep -qF -- "$1" "$T/out"; }
# no_leak: no minted token, no password the server got and not the undo value is in any argv, the
# output, any process's environment, or any file under $T but the stubs' records and the fixture db.
no_leak() {
  local v
  while IFS= read -r v; do
    [ -n "$v" ] || continue
    if grep -rlF --exclude=minted --exclude=received --exclude=gitea.db --exclude-dir=home -- "$v" "$T" >/dev/null; then
      echo "       leak: a fixture value is in $(grep -rlF --exclude=minted --exclude=received --exclude=gitea.db --exclude-dir=home -- "$v" "$T" | tr '\n' ' ')"
      return 1
    fi
  done < <(cat "$T/minted" "$T/received" 2>/dev/null; printf '%s\n' "$UNDO_VALUE" "$UNDO_WORDS")
}
no_api() { ! grep -q 'generate-access-token' "$T/argv.log" && ! grep -q '^curl ' "$T/argv.log"; }
tokens_left() { q "select count(*) from access_token where name like 'lpw-%'"; }

# 1. plan: reports, changes nothing, mints nothing.
make_db; before="$(dump)"
run "$GITEA_SH" local-password-plan
if [ "$rc" = 0 ] && has "[INFO] User 'shepner': id 1, active 1, prohibit_login 0, login_type 1, login_source 0, must_change_password 0, site admin 1" \
   && has "Active OAuth2 source 'keycloak': 1; links from 'shepner' to it: 1" \
   && has "Access tokens of 'shepner' (names only; they keep working): laptop-git ci-pusher" \
   && has "2FA (TOTP) enrolled: 1; WebAuthn keys: 0" \
   && has "PATCH http://127.0.0.1:3000/api/v1/admin/users/shepner with source_id 0, login_name '', must_change_password false" \
   && has "Plan only: nothing changed" && ! has "fixture-hash" \
   && [ "$(dump)" = "$before" ] && no_api && no_leak; then
  ok "1 plan reports and changes nothing"
else bad "1 plan (rc=$rc)"; fi

# 2. no Keycloak link: plan and retire refuse; nothing minted or changed.
make_db "DELETE FROM external_login_user;"; before="$(dump)"
run "$GITEA_SH" local-password-plan
r1=$rc; o1="$(cat "$T/out")"
run "$GITEA_SH" local-password-retire
if [ "$r1" = 1 ] && [ "$rc" = 1 ] && has "has no link to the active Keycloak source 'keycloak'" \
   && grep -qF "has no link to the active Keycloak source" <<< "$o1" \
   && [ "$(dump)" = "$before" ] && no_api && no_leak; then
  ok "2 missing Keycloak link refused (plan and retire); nothing changed"
else bad "2 missing link (rc=$r1/$rc)"; fi

# 3. the keycloak source inactive: refused like a missing link.
make_db "UPDATE login_source SET is_active = 0;"; before="$(dump)"
run "$GITEA_SH" local-password-retire
if [ "$rc" = 1 ] && has "Active OAuth2 source 'keycloak': 0" && [ "$(dump)" = "$before" ] && no_api; then
  ok "3 inactive keycloak source refused"
else bad "3 inactive source (rc=$rc)"; fi

# 4. not a local account, or prohibited: refused.
make_db "UPDATE user SET login_source = 1, login_type = 6 WHERE id = 1;"; before="$(dump)"
run "$GITEA_SH" local-password-retire
r1=$rc
make_db "UPDATE user SET prohibit_login = 1 WHERE id = 1;"
run "$GITEA_SH" local-password-retire
if [ "$r1" = 1 ] && [ "$rc" = 1 ] && has "prohibited from signing in" && no_api; then
  ok "4 non-local or prohibited user refused"
else bad "4 non-local/prohibited (rc=$r1/$rc)"; fi

# 5. retire: one PATCH with must_change_password false, a 64-character random value set (new salt),
# login_source, admin and link unchanged, the token deleted, and no value anywhere.
make_db; salt0="$(q "select salt from user where id = 1")"
run "$GITEA_SH" local-password-retire
got="$(cat "$T/received" 2>/dev/null)"
if [ "$rc" = 0 ] && has "[INFO] 'shepner': password set to an unrecoverable random value; not stored or shown" \
   && has "PATCH http://127.0.0.1:3000/api/v1/admin/users/shepner: 200" && has "deleted (DELETE /api/v1/token: 204" \
   && [ "$(grep -c '' "$T/received")" = 1 ] && [ "${#got}" = 64 ] \
   && [ "$(q "select login_source || login_type || must_change_password || is_admin || is_active from user where id = 1")" = "01011" ] \
   && [ "$(q "select salt from user where id = 1")" != "$salt0" ] \
   && [ "$(q "select count(*) from external_login_user where user_id = 1")" = 1 ] \
   && [ "$(tokens_left)" = 0 ] && [ "$(q "select group_concat(name) from access_token")" = "laptop-git,ci-pusher" ] \
   && [ "$(cat "$T/patch.log")" = '{"keys": ["login_name", "must_change_password", "password", "source_id"], "must_change_password": false}' ] \
   && grep -q '"--scopes", "write:admin", "--raw"' "$T/argv.log" && [ "$(grep -c '' "$T/minted")" = 1 ] \
   && no_leak; then
  ok "5 retire sets a random value, token deleted, nothing leaked"
else bad "5 retire (rc=$rc)"; fi

# 6. a second retire sets a different value.
run "$GITEA_SH" local-password-retire
if [ "$rc" = 0 ] && [ "$(grep -c '' "$T/received")" = 2 ] && [ "$(sort -u "$T/received" | grep -c '')" = 2 ] \
   && [ "$(tokens_left)" = 0 ] && no_leak; then
  ok "6 second retire: another random value"
else bad "6 second retire (rc=$rc)"; fi

# 7. the API answers non-200: fails cleanly, password unchanged, token deleted, nothing leaked.
make_db; printf '500' > "$T/patch-status"; before_pw="$(q "select passwd || salt from user where id = 1")"
run "$GITEA_SH" local-password-retire
if [ "$rc" = 1 ] && has "HTTP '500' (want 200)" && has "fixture refusal" && has "deleted (DELETE /api/v1/token: 204" \
   && [ "$(q "select passwd || salt from user where id = 1")" = "$before_pw" ] && [ ! -s "$T/received" ] \
   && [ "$(tokens_left)" = 0 ] && no_leak; then
  ok "7 API non-200 fails cleanly; token deleted"
else bad "7 API non-200 (rc=$rc)"; fi

# 8. the token cannot be deleted: reported with the web route, never a DB write; exit 1.
make_db; : > "$T/delete-fail"
run "$GITEA_SH" local-password-retire
if [ "$rc" = 1 ] && has "may remain (DELETE /api/v1/token: '500'; rows of that name: 1)" && has "Settings > Applications" \
   && [ "$(tokens_left)" = 1 ] && ! grep -qi 'delete from' "$T/sql.log" && no_leak; then
  ok "8 token delete failure reported, no DB write"
else bad "8 token delete failure (rc=$rc)"; fi

# 9. minting fails: nothing changed, no API call.
make_db; : > "$T/mint-fail"; before="$(dump)"
run "$GITEA_SH" local-password-retire
if [ "$rc" = 1 ] && has "Could not mint the temporary token" && [ "$(dump)" = "$before" ] && ! grep -q '^curl ' "$T/argv.log"; then
  ok "9 mint failure: nothing changed"
else bad "9 mint failure (rc=$rc)"; fi

# 10. the admin is must-change-password (its API calls would get 403): refused before minting.
make_db "UPDATE user SET must_change_password = 1 WHERE id = 1;"; before="$(dump)"
run "$GITEA_SH" local-password-retire
if [ "$rc" = 1 ] && has "cannot make the API calls" && [ "$(dump)" = "$before" ] && no_api; then
  ok "10 must-change-password admin refused before minting"
else bad "10 must-change admin (rc=$rc)"; fi

# 11. undo: set takes stdin's first line and sets must_change_password false. A copy whose admin is
# opsadmin, so the user can start must-change-password (its own token would get 403).
sed 's/^LPW_ADMIN="shepner"/LPW_ADMIN="opsadmin"/' "$GITEA_SH" > "$T/gitea-alt.sh"
make_db "UPDATE user SET must_change_password = 1 WHERE id = 1; DELETE FROM external_login_user;"
run "$T/gitea-alt.sh" local-password-set "$UNDO_VALUE"$'\n'
if [ "$rc" = 0 ] && grep -q '^LPW_ADMIN="opsadmin"' "$T/gitea-alt.sh" \
   && has "password set to the value given on stdin; must_change_password false" \
   && [ "$(cat "$T/received")" = "$UNDO_VALUE" ] \
   && [ "$(q "select must_change_password || login_source || is_admin from user where id = 1")" = "001" ] \
   && grep -q '"must_change_password": false' "$T/patch.log" && grep -q '"-u", "opsadmin"' "$T/argv.log" \
   && [ "$(tokens_left)" = 0 ] && no_leak; then
  ok "11 undo sets the given value, must_change_password false, nothing leaked"
else bad "11 undo (rc=$rc)"; fi

# 12. undo with no value on stdin: refused, nothing changed.
make_db; before="$(dump)"
run "$GITEA_SH" local-password-set ""
if [ "$rc" = 2 ] && has "needs the new password as the first line of stdin" && [ "$(dump)" = "$before" ] && no_api; then
  ok "12 undo with empty stdin refused"
else bad "12 undo empty (rc=$rc)"; fi

# 13. d04/host.toml allows the three switches through app_switch.sh: plan and retire with no VAR,
# set with GITEA_LOCAL_PASSWORD; no switch_args for them.
out="$(python3 - "$REPO/d04/host.toml" <<'PY'
import sys, tomllib
app = [a for a in tomllib.load(open(sys.argv[1], "rb"))["app"] if a["name"] == "gitea"][0]
env, args = app["switch_env"], app.get("switch_args", {})
print(env.get("local-password-plan"), env.get("local-password-retire"), env.get("local-password-set"),
      any(k.startswith("local-password") for k in args))
PY
)"
if [ "$out" = "[] [] ['GITEA_LOCAL_PASSWORD'] False" ]; then
  ok "13 host.toml switch_env lists the three switches"
else echo "[FAIL] 13 host.toml switch_env: $out"; fails=$((fails + 1)); fi

echo
if [ "$fails" -eq 0 ]; then
  echo "All local-password cases passed"
  exit 0
fi
echo "$fails case(s) failed"
exit 1
