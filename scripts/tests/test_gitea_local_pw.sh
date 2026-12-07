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
import json, os, signal, subprocess, sys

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
if cmd[0] == "gitea" and os.path.exists(os.path.join(d, "mint-term")):
    # An interrupted mint: Gitea makes the token, then the script gets TERM before the command
    # substitution returns the value (lost here). The target is the outermost gitea.sh process.
    subprocess.run([os.path.join(gbin, "gitea"), *cmd[1:]], env=env, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
    pid, target = os.getppid(), None
    while pid > 1:
        out = subprocess.run(["ps", "-o", "ppid=,command=", "-p", str(pid)], capture_output=True, text=True).stdout.split(None, 1)
        if len(out) < 2 or "local-password-" not in out[1]:
            break
        target, pid = pid, int(out[0])
    if target:
        os.kill(target, signal.SIGTERM)
    sys.exit(143)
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
    with open(os.path.join(d, "patch.log"), "a") as log:   # the fields and the non-password values only
        log.write(json.dumps({"keys": sorted(form), "must_change_password": form.get("must_change_password"),
                              "source_id": form.get("source_id"), "login_name": form.get("login_name")}) + "\n")
    u = con.execute("select id, login_type from user where lower_name = lower(?)", (m.group(1),)).fetchone()
    if not u:
        reply(404, {"message": "user not found"})
    if form.get("source_id"):   # optional.FromNonDefault: 0 changes nothing
        st = con.execute("select type from login_source where id = ?", (form["source_id"],)).fetchone()
        con.execute("update user set login_source = ?, login_type = ? where id = ?", (form["source_id"], st[0], u[0]))
    if "login_name" in form:   # login-name-drift: a server that stores another login_name than sent
        drift = "-drift" if os.path.exists(os.path.join(d, "login-name-drift")) else ""
        con.execute("update user set login_name = ? where id = ?", (form["login_name"] + drift, u[0]))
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
    p = os.path.join(d, "patch-commit-status")   # Gitea 1.27.3 EditUser: UpdateAuth committed, then a failure
    if os.path.exists(p):
        reply(int(open(p).read()), {"message": "fixture failure after the commit"})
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
  rm -f "$T/gitea.db" "$T/minted" "$T/received" "$T/patch.log" "$T/api.log" "$T/patch-status" "$T/delete-fail" "$T/mint-fail" \
    "$T/patch-commit-status" "$T/login-name-drift" "$T/mint-term"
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
r1=$rc; k1=no   # argv.log is cleared by the next run: check this one now
if has "is not a local account (login_source 1, login_type 6)" && [ "$(dump)" = "$before" ] && no_api; then k1=yes; fi
make_db "UPDATE user SET prohibit_login = 1 WHERE id = 1;"; before="$(dump)"
run "$GITEA_SH" local-password-retire
if [ "$r1" = 1 ] && [ "$k1" = yes ] && [ "$rc" = 1 ] && has "prohibited from signing in" \
   && [ "$(dump)" = "$before" ] && no_api; then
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
   && [ "$(cat "$T/patch.log")" = '{"keys": ["login_name", "must_change_password", "password", "source_id"], "must_change_password": false, "source_id": 0, "login_name": ""}' ] \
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
   && has "local-password-retire failed; the password is unchanged (salt as before; must_change_password 0, was 0)" \
   && ! has "WAS changed" \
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

# 14. an inactive user (is_active 0): refused before any mint.
make_db "UPDATE user SET is_active = 0 WHERE id = 1;"; before="$(dump)"
run "$GITEA_SH" local-password-retire
if [ "$rc" = 1 ] && has "[ERROR] User 'shepner' is not active" && [ "$(dump)" = "$before" ] && no_api; then
  ok "14 inactive user refused before minting"
else bad "14 inactive user (rc=$rc)"; fi

# 15. the PATCH carries source_id 0 and the stored login_name; the re-read checks login_name.
make_db "UPDATE user SET login_name = 'sh.local' WHERE id = 1;"
run "$GITEA_SH" local-password-retire
r1=$rc; k1=no
if has "login_name 'sh.local', must_change_password false" \
   && [ "$(cat "$T/patch.log")" = '{"keys": ["login_name", "must_change_password", "password", "source_id"], "must_change_password": false, "source_id": 0, "login_name": "sh.local"}' ] \
   && [ "$(q "select login_name from user where id = 1")" = "sh.local" ] && [ "$(tokens_left)" = 0 ] && no_leak; then k1=yes; fi
make_db "UPDATE user SET login_name = 'sh.local' WHERE id = 1;"; : > "$T/login-name-drift"
run "$GITEA_SH" local-password-retire
if [ "$r1" = 0 ] && [ "$k1" = yes ] && [ "$rc" = 1 ] && has "[ERROR] Re-read: login_name is 'sh.local-drift', was 'sh.local'" \
   && has "deleted (DELETE /api/v1/token: 204" && [ "$(tokens_left)" = 0 ] && no_leak; then
  ok "15 PATCH keeps source_id 0 and login_name; a changed login_name fails the re-read"
else bad "15 login_name (rc=$r1/$rc, first run checks: $k1)"; fi

# 16. set takes 255 characters and refuses 256, a control character (tab) and a CR; nothing changed.
make_db
run "$GITEA_SH" local-password-set "$(printf '%255s' '' | tr ' ' w)"$'\n'
r1=$rc; k1=no
if [ "$(grep -c '' "$T/received")" = 1 ] && [ "$(wc -c < "$T/received" | tr -d ' ')" = 256 ] && [ "$(tokens_left)" = 0 ]; then k1=yes; fi
make_db; before="$(dump)"; rcs=""; k2=yes
for v in "$(printf '%256s' '' | tr ' ' w)" "fixture words"$'\t'"tab" "fixture words"$'\r'"cr"; do
  run "$GITEA_SH" local-password-set "$v"$'\n'
  rcs="$rcs$rc "
  { has "needs the new password as the first line of stdin (1-255 characters, no control characters)" \
    && [ "$(dump)" = "$before" ] && no_api; } || k2=no
done
if [ "$r1" = 0 ] && [ "$k1" = yes ] && [ "$rcs" = "2 2 2 " ] && [ "$k2" = yes ]; then
  ok "16 set takes 255 characters, refuses 256, a tab and a CR"
else bad "16 set limits (rc=$r1/$rcs, 255 set: $k1, refusals clean: $k2)"; fi

# 17. non-200 after Gitea committed the password (EditUser's UpdateAuth, then a 500): the run says
# the password WAS changed, exits non-zero, revokes the token, and prints no salt or hash.
make_db; printf '500' > "$T/patch-commit-status"; salt0="$(q "select salt from user where id = 1")"
run "$GITEA_SH" local-password-retire
r1=$rc; k1=no
salt1="$(q "select salt from user where id = 1")"; hash1="$(q "select passwd from user where id = 1")"
if has "HTTP '500' (want 200)" && has "the password WAS changed (salt differs); must_change_password is 0 (was 0)" \
   && has "the local password is now the random value, which was not stored or shown" && ! has "the password is unchanged" \
   && has "deleted (DELETE /api/v1/token: 204" && [ "$(tokens_left)" = 0 ] && [ "$salt1" != "$salt0" ] \
   && ! has "$salt0" && ! has "$salt1" && ! has "$hash1" && no_leak; then k1=yes; fi
make_db; printf '500' > "$T/patch-commit-status"
run "$GITEA_SH" local-password-set "$UNDO_VALUE"$'\n'
if [ "$r1" != 0 ] && [ "$k1" = yes ] && [ "$rc" != 0 ] && has "the password WAS changed (salt differs)" \
   && has "'shepner': the password given on stdin is now set" && [ "$(cat "$T/received")" = "$UNDO_VALUE" ] \
   && has "deleted (DELETE /api/v1/token: 204" && [ "$(tokens_left)" = 0 ] && no_leak; then
  ok "17 non-200 after the commit: WAS changed, non-zero exit, token deleted"
else bad "17 non-200 after commit (rc=$r1/$rc, retire checks: $k1)"; fi

# 18. an interrupted mint: Gitea makes the token, then the script gets TERM before the value is
# read. The EXIT trap finds the row by name and prints the loud [ERROR]; exit 143; no API call.
make_db; : > "$T/mint-term"; before_pw="$(q "select passwd || salt from user where id = 1")"
run "$GITEA_SH" local-password-retire
if [ "$rc" = 143 ] && has "[ERROR] Temporary token 'lpw-retire-" && has "may remain (stopped before its value was read" \
   && has "rows of that name: 1)" && has "Settings > Applications" && [ "$(tokens_left)" = 1 ] \
   && ! grep -q '^curl ' "$T/argv.log" && [ "$(q "select passwd || salt from user where id = 1")" = "$before_pw" ] \
   && ! grep -qi 'delete from' "$T/sql.log" && no_leak; then
  ok "18 interrupted mint: the leftover token is reported loudly; exit 143"
else bad "18 interrupted mint (rc=$rc)"; fi

echo
if [ "$fails" -eq 0 ]; then
  echo "All local-password cases passed"
  exit 0
fi
echo "$fails case(s) failed"
exit 1
