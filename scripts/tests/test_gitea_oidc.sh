#!/bin/bash
# Offline test of `gitea.sh oidc-plan` and `gitea.sh oidc-apply` (d04/apps/gitea/gitea.sh; asyla #645):
# the Keycloak login source; its client secret on stdin, passed to Gitea as --secret only inside the
# container (by environment-variable name; never on the ssh or docker command line, the output or an
# SQL write; in the in-container gitea CLI's argv, an accepted exception, asyla #645); the
# refusals when registration or auto-registration is on (read fail-closed, as go-ini reads app.ini)
# or discovery fails, that apply clears a drifted value and checks it converged, and that a second
# apply changes nothing.
# Touches no host and no real Gitea: `docker` is a stub on PATH that logs every argv it gets
# (argv.log) and the SQL it gets on stdin (sql.log), and runs the real sqlite3 against a fixture
# gitea.db with Gitea 1.27.3's login_source table (models/auth/source.go). For `exec ... gitea sh -c`
# it runs the real `sh -c`, with the container's environment only what -e names (as docker -e NAME
# does, the value from the stub's own environment). A fake `gitea` on that PATH logs its own argv
# (gitea-argv.log) and emulates `gitea admin auth list|add-oauth|update-oauth` as cmd/admin_auth*.go
# store them (a given flag is set even when empty; a BoolFlag takes --flag or --flag=BOOL). The stub
# serves a fixture discovery document for `curl`. app.ini is a fixture (GITEA_APP_INI). Both stubs,
# and a wrapper around each other host command gitea.sh runs, log every environment entry whose
# value is a fixture value (env.log): only the docker exec for `sh -c ... gitea admin auth`, and the
# gitea it starts in the container, may hold one.
# Needs bash, python3 and sqlite3 with JSON functions. Run from anywhere:
#
#   scripts/tests/test_gitea_oidc.sh
#
# Exit 0 when every case passes.

set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
GITEA_SH="$REPO/d04/apps/gitea/gitea.sh"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/home" "$T/bin" "$T/gbin" "$T/wbin"
ln -s "$REPO" "$T/home/scripts"

# Fixture values only, plain words: nothing in the repo looks like a real client secret.
VAL1="fixture-value-for-oidc-one"
VAL2="fixture-value-for-oidc-two"
printf '%s\n' "$VAL1" "$VAL2" > "$T/fixtures"   # the stubs read them here, not from their environment
ISSUER="https://id.asyla.org/realms/theorg"

cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env python3
"""docker stub: `docker exec [-i] [-u git] [-e NAME[=VALUE]] gitea CMD...` against $STUB_DIR's fixtures."""
import json, os, subprocess, sys

d = os.environ["STUB_DIR"]
with open(os.path.join(d, "argv.log"), "a") as log:
    log.write(json.dumps(sys.argv[1:]) + "\n")
# env.log: each entry of this process's environment whose value is a fixture value, with its argv.
fixtures = open(os.path.join(d, "fixtures")).read().split()
with open(os.path.join(d, "env.log"), "a") as log:
    for k, v in sorted(os.environ.items()):
        if v in fixtures:
            log.write(f"docker {k} {json.dumps(sys.argv[1:])}\n")
a = sys.argv[1:]
if a[:1] != ["exec"]:
    sys.exit(f"stub docker: unexpected {a[:2]}")
a = a[1:]
# The container's environment: its own PATH (the fake gitea first) and what -e names. As docker does,
# -e NAME takes NAME's value from this process's environment, and -e NAME=VALUE the value given.
gbin = os.path.join(d, "gbin")
env = {"PATH": gbin + os.pathsep + os.environ["PATH"], "STUB_DIR": d}
interactive = False
while a and a[0].startswith("-"):
    if a[0] == "-i":
        interactive = True
    if a[0] == "-e":
        name, eq, value = a[1].partition("=")
        if eq:
            env[name] = value
        elif name in os.environ:
            env[name] = os.environ[name]
    a = a[2:] if a[0] in ("-u", "-e", "-w") else a[1:]
if a[:1] != ["gitea"]:
    sys.exit(f"stub docker: container {a[:1]}")
cmd = a[1:]
db = os.path.join(d, "gitea.db")

if cmd[0] == "sqlite3":
    args = [x if x != "/data/gitea/gitea.db" else db for x in cmd[1:]]
    sql = sys.stdin.read() if interactive else ""
    with open(os.path.join(d, "sql.log"), "a") as log:
        log.write(sql)
    sys.exit(subprocess.run(["sqlite3", *args], input=sql, text=True).returncode)

if cmd[0] == "curl":
    p = os.path.join(d, "discovery.json")
    if not os.path.exists(p):
        sys.exit(7)
    sys.stdout.write(open(p).read())
    sys.exit(0)

if cmd[0] in ("sh", "gitea"):
    run = cmd if cmd[0] == "sh" else [os.path.join(gbin, "gitea"), *cmd[1:]]
    sys.exit(subprocess.run(run, env=env, stdin=sys.stdin if interactive else subprocess.DEVNULL).returncode)
sys.exit(f"stub docker: unexpected {cmd}")
STUB
chmod +x "$T/bin/docker"

cat > "$T/gbin/gitea" <<'STUB'
#!/usr/bin/env python3
"""fake gitea CLI in the stub container: logs its argv, emulates `gitea admin auth ...`."""
import json, os, sqlite3, sys

d = os.environ["STUB_DIR"]
with open(os.path.join(d, "gitea-argv.log"), "a") as log:
    log.write(json.dumps(sys.argv[1:]) + "\n")
fixtures = open(os.path.join(d, "fixtures")).read().split()
with open(os.path.join(d, "env.log"), "a") as log:
    for k, v in sorted(os.environ.items()):
        if v in fixtures:
            log.write(f"gitea {k} {json.dumps(sys.argv[1:])}\n")
cmd = ["gitea", *sys.argv[1:]]
db = os.path.join(d, "gitea.db")

if cmd[:3] == ["gitea", "admin", "auth"]:
    sub, rest = cmd[3], cmd[4:]
    con = sqlite3.connect(db)
    if sub == "list":
        print("ID\tName\tType\tEnabled")
        names = {1: "Plain", 2: "LDAP (via BindDN)", 6: "OAuth2"}
        for i, n, t, act in con.execute("select id, name, type, is_active from login_source order by id"):
            print(f"{i}\t{n}\t{names.get(t, t)}\t{'true' if act else 'false'}")
        sys.exit(0)
    # urfave/cli v3: a given flag is IsSet even when its value is empty; a BoolFlag is --flag or
    # --flag=BOOL (strconv.ParseBool), never --flag BOOL.
    BOOLS = ("skip-local-2fa", "group-team-map-removal")
    flags, scopes, i = {}, [], 0
    while i < len(rest):
        if not rest[i].startswith("--"):
            sys.exit(f"stub docker: not a flag: {rest[i]!r}")
        k = rest[i][2:]
        if "=" in k:
            k, v = k.split("=", 1)
            i += 1
            if k in BOOLS:
                if v in ("1", "t", "T", "TRUE", "true", "True"):
                    v = True
                elif v in ("0", "f", "F", "FALSE", "false", "False"):
                    v = False
                else:
                    sys.exit(f"stub docker: invalid boolean {v!r} for --{k}")
        elif k in BOOLS:
            v = True
            i += 1
        else:
            if i + 1 >= len(rest):
                sys.exit(f"stub docker: --{k} needs a value")
            v = rest[i + 1]
            i += 2
        if k == "scopes":
            scopes.append(v)
        else:
            flags[k] = v
    key = {"provider": "Provider", "key": "ClientID", "secret": "ClientSecret",
           "auto-discover-url": "OpenIDConnectAutoDiscoveryURL", "icon-url": "IconURL",
           "required-claim-name": "RequiredClaimName", "required-claim-value": "RequiredClaimValue",
           "group-claim-name": "GroupClaimName", "admin-group": "AdminGroup",
           "restricted-group": "RestrictedGroup", "group-team-map": "GroupTeamMap",
           "group-team-map-removal": "GroupTeamMapRemoval"}
    if sub == "add-oauth":
        cfg = {"Provider": "", "ClientID": "", "ClientSecret": "", "OpenIDConnectAutoDiscoveryURL": "",
               "CustomURLMapping": None, "IconURL": "", "Scopes": scopes or None, "RequiredClaimName": "",
               "RequiredClaimValue": "", "GroupClaimName": "", "AdminGroup": "", "GroupTeamMap": "",
               "GroupTeamMapRemoval": False, "RestrictedGroup": "", "SSHPublicKeyClaimName": "",
               "FullNameClaimName": "", "ExternalIDClaim": ""}
        for k, v in flags.items():
            if k in key:
                cfg[key[k]] = v
        if os.path.exists(os.path.join(d, "fail-register")):
            print("Unable to register source", file=sys.stderr)
            sys.exit(1)
        con.execute("insert into login_source (type, name, is_active, is_sync_enabled, two_factor_policy, cfg, created_unix, updated_unix) "
                    "values (6, ?, 1, 0, '', ?, 1, 1)", (flags["name"], json.dumps(cfg)))
        con.commit()
        sys.exit(0)
    if sub == "update-oauth":
        sid = int(flags.pop("id"))
        name, cfg = con.execute("select name, cfg from login_source where id = ?", (sid,)).fetchone()
        cfg = json.loads(cfg)
        # ignore-empty: an older CLI that skips an empty value, so the convergence check must catch it.
        ignore_empty = os.path.exists(os.path.join(d, "ignore-empty"))
        for k, v in flags.items():
            if k in key and not (ignore_empty and v == ""):
                cfg[key[k]] = v
        if scopes:
            cfg["Scopes"] = scopes
        cfg["CustomURLMapping"] = {"AuthURL": "", "TokenURL": "", "ProfileURL": "", "EmailURL": "", "Tenant": ""}
        con.execute("update login_source set name = ?, cfg = ?, two_factor_policy = ? where id = ?",
                    (flags.get("name", name), json.dumps(cfg), "skip" if flags.get("skip-local-2fa") else "", sid))
        con.commit()
        sys.exit(0)
sys.exit(f"stub gitea: unexpected {cmd}")
STUB
chmod +x "$T/gbin/gitea"

# The host commands gitea.sh runs besides docker go through a wrapper that adds to env.log each
# exported variable whose value is a fixture value, then runs the real command. python3 running a
# stub is that stub's own process, which logs itself.
cat > "$T/logenv.sh" <<'STUB'
while IFS= read -r v; do
  for n in $(compgen -e); do
    [ "${!n}" = "$v" ] && printf 'host %s %s\n' "$1" "$n" >> "$STUB_DIR/env.log"
  done
done < "$STUB_DIR/fixtures"
STUB
for c in python3 sed grep tail; do
  printf '#!/bin/bash\ncase "${1:-}" in %s/bin/*|%s/gbin/*) ;; *) . %s/logenv.sh %s ;; esac\nexec %s "$@"\n' \
    "$T" "$T" "$T" "$c" "$(command -v "$c")" > "$T/wbin/$c"
  chmod +x "$T/wbin/$c"
done

make_db() {   # make_db [extra SQL]
  rm -f "$T/gitea.db"
  sqlite3 "$T/gitea.db" "CREATE TABLE login_source (id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, type INTEGER NULL, name TEXT NULL, is_active INTEGER DEFAULT 0 NOT NULL, is_sync_enabled INTEGER DEFAULT 0 NOT NULL, two_factor_policy TEXT DEFAULT '' NOT NULL, cfg TEXT NULL, created_unix INTEGER NULL, updated_unix INTEGER NULL); CREATE UNIQUE INDEX UQE_login_source_name ON login_source (name); ${1:-}"
}
make_ini() {   # make_ini [extra lines]: d04's [service] as environment-to-ini writes it
  printf '[server]\nROOT_URL = https://gitea.asyla.org/\n\n[service]\nDISABLE_REGISTRATION = true\n\n%s\n' "${1:-}" > "$T/app.ini"
}
make_disc() { printf '{"issuer":"%s","token_endpoint":"%s/protocol/openid-connect/token"}\n' "${1:-$ISSUER}" "$ISSUER" > "$T/discovery.json"; }

run() {   # run SWITCH STDIN: output in $T/out, exit in $rc
  : > "$T/argv.log"; : > "$T/gitea-argv.log"; : > "$T/sql.log"; : > "$T/env.log"
  printf '%s' "$2" | env HOME="$T/home" PATH="$T/bin:$T/wbin:$PATH" STUB_DIR="$T" GITEA_APP_INI="$T/app.ini" \
    bash "$GITEA_SH" "$1" > "$T/out" 2>&1
  rc=$?
}
q() { sqlite3 "$T/gitea.db" "$1"; }

fails=0
ok()   { echo "[PASS] $1"; }
bad()  { echo "[FAIL] $1"; sed 's/^/       /' "$T/out"; fails=$((fails + 1)); }
has()  { grep -qF -- "$1" "$T/out"; }
# The fixture values are in no docker argv and no output, and no SQL writes a source.
no_secret_in_argv() { ! grep -qF -- "$VAL1" "$T/argv.log" && ! grep -qF -- "$VAL2" "$T/argv.log" \
  && ! grep -qF -- "$VAL1" "$T/out" && ! grep -qF -- "$VAL2" "$T/out" \
  && ! grep -qi 'update login_source' "$T/sql.log" && ! grep -qi 'update login_source' "$T/argv.log"; }
# gitea_got VAL: the gitea CLI in the container got VAL as one --secret=VAL token, and no other
# fixture value.
gitea_got() { local other="$VAL1"; [ "$1" = "$VAL1" ] && other="$VAL2"
  grep -qF -- "\"--secret=$1\"" "$T/gitea-argv.log" && ! grep -qF -- "$other" "$T/gitea-argv.log"; }
gitea_got_none() { ! grep -qF -- "$VAL1" "$T/gitea-argv.log" && ! grep -qF -- "$VAL2" "$T/gitea-argv.log"; }
# env_only_in_exec: a fixture value is in the environment of each docker exec that runs
# `sh -c ... gitea admin auth` (as GITEA_OIDC_SECRET) and of the gitea add-oauth/update-oauth it starts
# in the container, and of nothing else: no other docker call (sqlite3, curl, auth list), no other
# gitea and no host command gitea.sh runs (env.log).
env_only_in_exec() {
  local execs d g
  execs="$(grep -cF '"sh", "-c", "exec gitea admin auth ' "$T/argv.log")"
  d="$(grep -cE '^docker GITEA_OIDC_SECRET \[.*"sh", "-c", "exec gitea admin auth ' "$T/env.log")"
  g="$(grep -cE '^gitea GITEA_OIDC_SECRET \["admin", "auth", "(add|update)-oauth", ' "$T/env.log")"
  [ "$d" = "$execs" ] && [ "$g" = "$execs" ] && [ "$(grep -c '' "$T/env.log")" = $((d + g)) ]
}

FLAGS_SHOWN="--name keycloak --provider openidConnect --key gitea --auto-discover-url $ISSUER/.well-known/openid-configuration --group-claim-name groups --admin-group forge-admin --icon-url '' --required-claim-name '' --required-claim-value '' --restricted-group '' --group-team-map '' --group-team-map-removal=false --scopes openid --scopes profile --scopes email"

# 1. plan with no source: plans an add, changes nothing.
make_db; make_ini; make_disc
run oidc-plan "$VAL1"$'\n'
if [ "$rc" = 0 ] && has "[PLAN] No login source named 'keycloak': add it" \
   && has "add-oauth $FLAGS_SHOWN" \
   && has "[PLAN] ClientSecret: passed as --secret to the gitea CLI inside the container (not on the ssh or docker command line; visible in d04's process list while that CLI runs: an accepted exception, asyla #645)" \
   && has "Plan only: nothing changed" \
   && [ "$(q 'select count(*) from login_source')" = 0 ] && no_secret_in_argv && gitea_got_none; then
  ok "1 plan, no source: add planned, nothing changed"
else bad "1 plan, no source (rc=$rc)"; fi

# 2. apply adds the source with the secret as --secret inside the container (on no ssh or docker
# command line, in no output, no SQL write); the re-read converges.
run oidc-apply "$VAL1"$'\n'
if [ "$rc" = 0 ] && has "ClientSecret passed to Gitea as --secret for source 1 (in the in-container gitea CLI's argv, visible in d04's process list while it ran: an accepted exception, asyla #645)" && has "New source" \
   && has "Re-read source 1: every value is as wanted and the stored secret is the given one" \
   && [ "$(q "select json_extract(cfg, '\$.ClientSecret') from login_source where name = 'keycloak'")" = "$VAL1" ] \
   && [ "$(q "select type || '|' || is_active || '|' || json_extract(cfg, '\$.Provider') || '|' || json_extract(cfg, '\$.ClientID') || '|' || json_extract(cfg, '\$.AdminGroup') || '|' || json_extract(cfg, '\$.GroupClaimName') || '|' || json(json_extract(cfg, '\$.Scopes')) from login_source")" = '6|1|openidConnect|gitea|forge-admin|groups|["openid","profile","email"]' ] \
   && grep -q '"add-oauth"' "$T/argv.log" && grep -qF '"--group-team-map-removal=false"' "$T/argv.log" \
   && grep -q '"add-oauth".*"--secret=' "$T/gitea-argv.log" \
   && no_secret_in_argv && gitea_got "$VAL1" && env_only_in_exec; then
  ok "2 apply adds keycloak, secret as --secret in the container only, converged"
else bad "2 apply adds (rc=$rc)"; fi

# 3. a second apply changes nothing.
run oidc-apply "$VAL1"$'\n'
if [ "$rc" = 0 ] && has "Nothing to change" && ! grep -q 'oauth"' "$T/argv.log" \
   && no_secret_in_argv && gitea_got_none && [ ! -s "$T/env.log" ]; then
  ok "3 second apply: nothing to change"
else bad "3 second apply (rc=$rc)"; fi

# 4. a new secret: planned, then set by update-oauth --secret; the other values untouched.
run oidc-plan "$VAL2"$'\n'
if [ "$rc" = 0 ] && has "[PLAN] ClientSecret: differs from the given one; update-oauth --secret, passed to the gitea CLI inside the container (not on the ssh or docker command line; visible in d04's process list while that CLI runs: an accepted exception, asyla #645)" \
   && has "Every value but the secret is as wanted" \
   && [ "$(q "select json_extract(cfg, '\$.ClientSecret') from login_source")" = "$VAL1" ] \
   && no_secret_in_argv && gitea_got_none; then
  ok "4a plan with a new secret"
else bad "4a plan with a new secret (rc=$rc)"; fi
run oidc-apply "$VAL2"$'\n'
if [ "$rc" = 0 ] && has "Changed an existing source" && grep -q '"update-oauth"' "$T/argv.log" \
   && [ "$(q "select json_extract(cfg, '\$.ClientSecret') from login_source")" = "$VAL2" ] \
   && no_secret_in_argv && gitea_got "$VAL2" && env_only_in_exec; then
  ok "4b apply sets the new secret only"
else bad "4b apply with a new secret (rc=$rc)"; fi

# 5. drift in a value: planned as update-oauth, then fixed; the secret kept.
q "update login_source set cfg = json_set(cfg, '\$.AdminGroup', '', '\$.Scopes', json('[\"openid\"]'))"
run oidc-plan "$VAL2"$'\n'
if [ "$rc" = 0 ] && has "AdminGroup: '' -> 'forge-admin'" && has "update-oauth --id 1 --name keycloak" \
   && has "ClientSecret: the stored one is the given one"; then
  ok "5a drift planned as update-oauth"
else bad "5a drift plan (rc=$rc)"; fi
run oidc-apply "$VAL2"$'\n'
if [ "$rc" = 0 ] && grep -q '"update-oauth"' "$T/argv.log" \
   && [ "$(q "select json_extract(cfg, '\$.AdminGroup') || '|' || json_extract(cfg, '\$.ClientSecret') from login_source")" = "forge-admin|$VAL2" ] \
   && no_secret_in_argv && gitea_got_none && [ ! -s "$T/env.log" ]; then
  ok "5b drift fixed, secret kept"
else bad "5b drift apply (rc=$rc)"; fi
run oidc-apply "$VAL2"$'\n'
if [ "$rc" = 0 ] && has "Nothing to change"; then ok "5c then nothing to change"; else bad "5c (rc=$rc)"; fi

# 6. auto-registration on: refused, nothing changed.
make_db; make_ini $'[oauth2_client]\nENABLE_AUTO_REGISTRATION = true'; make_disc
run oidc-apply "$VAL1"$'\n'
if [ "$rc" = 1 ] && has "ENABLE_AUTO_REGISTRATION is 'true', not unset or a false literal" && has "stops here" \
   && [ "$(q 'select count(*) from login_source')" = 0 ]; then
  ok "6 auto-registration on: refused"
else bad "6 auto-registration (rc=$rc)"; fi

# 7. registration not disabled, and account linking auto: refused.
make_db; printf '[service]\n\n[oauth2_client]\nACCOUNT_LINKING = auto\n' > "$T/app.ini"; make_disc
run oidc-plan "$VAL1"$'\n'
if [ "$rc" = 1 ] && has "DISABLE_REGISTRATION is unset, not a true literal" \
   && has "ACCOUNT_LINKING is 'auto', not unset, login or disabled"; then
  ok "7 registration on, linking auto: refused"
else bad "7 registration/linking (rc=$rc)"; fi

# 8. discovery fails or names another issuer: refused.
make_db; make_ini; rm -f "$T/discovery.json"
run oidc-apply "$VAL1"$'\n'
if [ "$rc" = 1 ] && has "could not read the discovery document" && [ "$(q 'select count(*) from login_source')" = 0 ]; then
  ok "8a no discovery: refused"
else bad "8a no discovery (rc=$rc)"; fi
make_disc "https://elsewhere.example/realms/x"
run oidc-plan "$VAL1"$'\n'
if [ "$rc" = 1 ] && has "got 'https://elsewhere.example/realms/x'"; then ok "8b wrong issuer: refused"; else bad "8b wrong issuer (rc=$rc)"; fi

# 9. no secret, or one that could break the SQL: exit 2 before any docker call.
make_disc
run oidc-plan ""
if [ "$rc" = 2 ] && [ ! -s "$T/argv.log" ] && [ ! -s "$T/gitea-argv.log" ]; then ok "9a no secret: exit 2"; else bad "9a no secret (rc=$rc)"; fi
run oidc-apply "fixture'value-for-oidc-one"$'\n'
if [ "$rc" = 2 ] && [ ! -s "$T/argv.log" ] && [ ! -s "$T/gitea-argv.log" ]; then ok "9b quote in secret: exit 2"; else bad "9b quote (rc=$rc)"; fi

# 10. a source named keycloak that is not OAuth2: refused, not touched.
make_db "insert into login_source (type, name, is_active, cfg) values (2, 'keycloak', 1, '{}');"
run oidc-apply "$VAL1"$'\n'
if [ "$rc" = 1 ] && has "not OAuth2" && [ "$(q 'select type from login_source')" = 2 ]; then
  ok "10 non-OAuth2 keycloak: refused"
else bad "10 non-OAuth2 (rc=$rc)"; fi

# 11. Gitea cannot register the source (add-oauth fails): exit 1, no SQL write.
make_db; touch "$T/fail-register"
run oidc-apply "$VAL1"$'\n'
rm -f "$T/fail-register"
if [ "$rc" = 1 ] && has "add-oauth failed" && [ "$(q 'select count(*) from login_source')" = 0 ] \
   && no_secret_in_argv && env_only_in_exec; then
  ok "11 add-oauth fails: exit 1"
else bad "11 add-oauth fails (rc=$rc)"; fi

# 12. other sources are left alone.
make_db "insert into login_source (type, name, is_active, cfg) values (6, 'other', 1, '{\"Provider\":\"github\",\"ClientSecret\":\"x\"}');"
run oidc-apply "$VAL1"$'\n'
if [ "$rc" = 0 ] && [ "$(q "select cfg from login_source where name = 'other'")" = '{"Provider":"github","ClientSecret":"x"}' ] \
   && [ "$(q "select json_extract(cfg, '\$.ClientSecret') from login_source where name = 'keycloak'")" = "$VAL1" ] \
   && no_secret_in_argv && gitea_got "$VAL1" && env_only_in_exec; then
  ok "12 other sources untouched"
else bad "12 other sources (rc=$rc)"; fi

# 13. drift to a value the CLI used not to be given (RestrictedGroup 'x'): planned, cleared by
# update-oauth's empty flag, then nothing to change.
make_db; make_ini; make_disc
run oidc-apply "$VAL1"$'\n'
q "update login_source set cfg = json_set(cfg, '\$.RestrictedGroup', 'x')"
run oidc-plan "$VAL1"$'\n'
if [ "$rc" = 0 ] && has "RestrictedGroup: 'x' -> ''" && has "update-oauth --id 1 $FLAGS_SHOWN"; then
  ok "13a RestrictedGroup drift planned"
else bad "13a RestrictedGroup drift plan (rc=$rc)"; fi
run oidc-apply "$VAL1"$'\n'
if [ "$rc" = 0 ] && grep -q '"update-oauth"' "$T/argv.log" && grep -qF '"--restricted-group", ""' "$T/argv.log" \
   && has "Re-read source 1: every value is as wanted" \
   && [ "$(q "select json_extract(cfg, '\$.RestrictedGroup') = '' from login_source")" = 1 ] \
   && [ "$(q "select json_extract(cfg, '\$.ClientSecret') from login_source")" = "$VAL1" ] \
   && no_secret_in_argv && gitea_got_none && [ ! -s "$T/env.log" ]; then
  ok "13b apply clears RestrictedGroup"
else bad "13b RestrictedGroup apply (rc=$rc)"; fi
run oidc-apply "$VAL1"$'\n'
if [ "$rc" = 0 ] && has "Nothing to change" && ! grep -q 'oauth"' "$T/argv.log"; then
  ok "13c then nothing to change"
else bad "13c (rc=$rc)"; fi

# 13d. a CLI that leaves the drift in place: apply exits 1, saying it did not converge.
q "update login_source set cfg = json_set(cfg, '\$.RestrictedGroup', 'x')"
touch "$T/ignore-empty"
run oidc-apply "$VAL1"$'\n'
rm -f "$T/ignore-empty"
if [ "$rc" = 1 ] && has "oidc-apply did not converge" && has "RestrictedGroup: 'x' -> ''" \
   && no_secret_in_argv && gitea_got_none && [ ! -s "$T/env.log" ]; then
  ok "13d not converged: exit 1"
else bad "13d not converged (rc=$rc)"; fi

# 14. auto-registration "true", quoted: refused (go-ini strips the quotes).
make_db; make_ini $'[oauth2_client]\nENABLE_AUTO_REGISTRATION = "true"'; make_disc
run oidc-apply "$VAL1"$'\n'
if [ "$rc" = 1 ] && has "ENABLE_AUTO_REGISTRATION is 'true', not unset or a false literal" \
   && [ "$(q 'select count(*) from login_source')" = 0 ]; then
  ok "14 quoted auto-registration: refused"
else bad "14 quoted auto-registration (rc=$rc)"; fi

# 15. account linking auto with an inline comment: refused.
make_db; make_ini $'[oauth2_client]\nACCOUNT_LINKING = auto # note'; make_disc
run oidc-apply "$VAL1"$'\n'
if [ "$rc" = 1 ] && has "ACCOUNT_LINKING is 'auto', not unset, login or disabled" \
   && [ "$(q 'select count(*) from login_source')" = 0 ]; then
  ok "15 linking auto with a comment: refused"
else bad "15 linking auto with a comment (rc=$rc)"; fi

# 16. auto-registration neither true nor false: refused (fail closed).
make_db; make_ini $'[oauth2_client]\nENABLE_AUTO_REGISTRATION = maybe'; make_disc
run oidc-apply "$VAL1"$'\n'
if [ "$rc" = 1 ] && has "ENABLE_AUTO_REGISTRATION is 'maybe', not unset or a false literal" \
   && [ "$(q 'select count(*) from login_source')" = 0 ]; then
  ok "16 auto-registration maybe: refused"
else bad "16 auto-registration maybe (rc=$rc)"; fi

# 17. only the secret differs: update-oauth --id 1 runs with --secret alone, inside the container;
# docker gets the subcommand and --id only.
make_db; make_ini; make_disc
run oidc-apply "$VAL1"$'\n'
run oidc-apply "$VAL2"$'\n'
want='["admin", "auth", "update-oauth", "--id", "1", "--secret='"$VAL2"'"]'
if [ "$rc" = 0 ] && [ "$(grep -c '"update-oauth"' "$T/gitea-argv.log")" = 1 ] \
   && grep -qxF -- "$want" "$T/gitea-argv.log" && grep -qF '"sh", "update-oauth", "--id", "1"]' "$T/argv.log" \
   && [ "$(q "select json_extract(cfg, '\$.AdminGroup') || '|' || json_extract(cfg, '\$.ClientSecret') from login_source")" = "forge-admin|$VAL2" ] \
   && no_secret_in_argv && gitea_got "$VAL2" && env_only_in_exec; then
  ok "17a only the secret differs: update-oauth --secret alone"
else bad "17a only the secret differs (rc=$rc)"; fi

# 17b. a drifted value plus a changed secret value, so update-oauth gets every flag plus --secret.
q "update login_source set cfg = json_set(cfg, '\$.AdminGroup', '')"
run oidc-apply "$VAL1"$'\n'
if [ "$rc" = 0 ] && grep -qF '"update-oauth", "--id", "1", "--name", "keycloak"' "$T/gitea-argv.log" \
   && grep -qF "\"--scopes\", \"email\", \"--secret=$VAL1\"]" "$T/gitea-argv.log" \
   && [ "$(q "select json_extract(cfg, '\$.AdminGroup') || '|' || json_extract(cfg, '\$.ClientSecret') from login_source")" = "forge-admin|$VAL1" ] \
   && no_secret_in_argv && gitea_got "$VAL1" && env_only_in_exec; then
  ok "17b drift and a new secret: every flag plus --secret"
else bad "17b drift and a new secret (rc=$rc)"; fi

if [ "$fails" -eq 0 ]; then echo "All cases passed"; exit 0; fi
echo "$fails case(s) failed"; exit 1
