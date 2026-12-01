#!/bin/bash
# Offline test of `gitea.sh oidc-plan` and `gitea.sh oidc-apply` (d04/apps/gitea/gitea.sh; asyla #645):
# the Keycloak login source, its client secret on stdin and never in an argv, the refusals when
# registration or auto-registration is on (read fail-closed, as go-ini reads app.ini) or discovery
# fails, that apply clears a drifted value and checks it converged, and that a second apply changes
# nothing.
# Touches no host and no real Gitea: `docker` is a stub on PATH that runs the real sqlite3 against a
# fixture gitea.db with Gitea 1.27.3's login_source table (models/auth/source.go), emulates
# `gitea admin auth list|add-oauth|update-oauth` as cmd/admin_auth*.go store them (a given flag is
# set even when empty; a BoolFlag takes --flag or --flag=BOOL), serves a fixture discovery document
# for `curl`, and logs every argv it gets. app.ini is a fixture (GITEA_APP_INI).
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

mkdir -p "$T/home" "$T/bin"
ln -s "$REPO" "$T/home/scripts"

# Fixture values only, plain words: nothing in the repo looks like a real client secret.
VAL1="fixture-value-for-oidc-one"
VAL2="fixture-value-for-oidc-two"
ISSUER="https://id.asyla.org/realms/theorg"

cat > "$T/bin/docker" <<'STUB'
#!/usr/bin/env python3
"""docker stub: `docker exec [-i] [-u git] gitea CMD...` against $STUB_DIR's fixtures."""
import json, os, sqlite3, subprocess, sys

d = os.environ["STUB_DIR"]
with open(os.path.join(d, "argv.log"), "a") as log:
    log.write(json.dumps(sys.argv[1:]) + "\n")
a = sys.argv[1:]
if a[:1] != ["exec"]:
    sys.exit(f"stub docker: unexpected {a[:2]}")
a = a[1:]
while a and a[0].startswith("-"):
    a = a[2:] if a[0] in ("-u", "-e", "-w") else a[1:]
if a[:1] != ["gitea"]:
    sys.exit(f"stub docker: container {a[:1]}")
cmd = a[1:]
db = os.path.join(d, "gitea.db")

if cmd[0] == "sqlite3":
    args = [x if x != "/data/gitea/gitea.db" else db for x in cmd[1:]]
    sys.exit(subprocess.run(["sqlite3", *args], stdin=sys.stdin).returncode)

if cmd[0] == "curl":
    p = os.path.join(d, "discovery.json")
    if not os.path.exists(p):
        sys.exit(7)
    sys.stdout.write(open(p).read())
    sys.exit(0)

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
sys.exit(f"stub docker: unexpected {cmd}")
STUB
chmod +x "$T/bin/docker"

make_db() {   # make_db [extra SQL]
  rm -f "$T/gitea.db"
  sqlite3 "$T/gitea.db" "CREATE TABLE login_source (id INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL, type INTEGER NULL, name TEXT NULL, is_active INTEGER DEFAULT 0 NOT NULL, is_sync_enabled INTEGER DEFAULT 0 NOT NULL, two_factor_policy TEXT DEFAULT '' NOT NULL, cfg TEXT NULL, created_unix INTEGER NULL, updated_unix INTEGER NULL); CREATE UNIQUE INDEX UQE_login_source_name ON login_source (name); ${1:-}"
}
make_ini() {   # make_ini [extra lines]: d04's [service] as environment-to-ini writes it
  printf '[server]\nROOT_URL = https://gitea.asyla.org/\n\n[service]\nDISABLE_REGISTRATION = true\n\n%s\n' "${1:-}" > "$T/app.ini"
}
make_disc() { printf '{"issuer":"%s","token_endpoint":"%s/protocol/openid-connect/token"}\n' "${1:-$ISSUER}" "$ISSUER" > "$T/discovery.json"; }

run() {   # run SWITCH STDIN: output in $T/out, exit in $rc
  : > "$T/argv.log"
  printf '%s' "$2" | env HOME="$T/home" PATH="$T/bin:$PATH" STUB_DIR="$T" GITEA_APP_INI="$T/app.ini" \
    bash "$GITEA_SH" "$1" > "$T/out" 2>&1
  rc=$?
}
q() { sqlite3 "$T/gitea.db" "$1"; }

fails=0
ok()   { echo "[PASS] $1"; }
bad()  { echo "[FAIL] $1"; sed 's/^/       /' "$T/out"; fails=$((fails + 1)); }
has()  { grep -qF -- "$1" "$T/out"; }
no_secret_in_argv() { ! grep -qF -- "$VAL1" "$T/argv.log" && ! grep -qF -- "$VAL2" "$T/argv.log" \
  && ! grep -qF -- "$VAL1" "$T/out" && ! grep -qF -- "$VAL2" "$T/out"; }

FLAGS_SHOWN="--name keycloak --provider openidConnect --key gitea --auto-discover-url $ISSUER/.well-known/openid-configuration --group-claim-name groups --admin-group forge-admin --icon-url '' --required-claim-name '' --required-claim-value '' --restricted-group '' --group-team-map '' --group-team-map-removal=false --scopes openid --scopes profile --scopes email"

# 1. plan with no source: plans an add, changes nothing.
make_db; make_ini; make_disc
run oidc-plan "$VAL1"$'\n'
if [ "$rc" = 0 ] && has "[PLAN] No login source named 'keycloak': add it" \
   && has "add-oauth $FLAGS_SHOWN" \
   && has "[PLAN] ClientSecret: set" && has "Plan only: nothing changed" \
   && [ "$(q 'select count(*) from login_source')" = 0 ] && no_secret_in_argv; then
  ok "1 plan, no source: add planned, nothing changed"
else bad "1 plan, no source (rc=$rc)"; fi

# 2. apply adds the source and sets the secret, which is in no argv or output; the re-read converges.
run oidc-apply "$VAL1"$'\n'
if [ "$rc" = 0 ] && has "ClientSecret set on source 1" && has "New source" \
   && has "Re-read source 1: every value is as wanted and the stored secret is the given one" \
   && [ "$(q "select json_extract(cfg, '\$.ClientSecret') from login_source where name = 'keycloak'")" = "$VAL1" ] \
   && [ "$(q "select type || '|' || is_active || '|' || json_extract(cfg, '\$.Provider') || '|' || json_extract(cfg, '\$.ClientID') || '|' || json_extract(cfg, '\$.AdminGroup') || '|' || json_extract(cfg, '\$.GroupClaimName') || '|' || json(json_extract(cfg, '\$.Scopes')) from login_source")" = '6|1|openidConnect|gitea|forge-admin|groups|["openid","profile","email"]' ] \
   && grep -q '"add-oauth"' "$T/argv.log" && grep -qF '"--group-team-map-removal=false"' "$T/argv.log" \
   && no_secret_in_argv; then
  ok "2 apply adds keycloak, secret set via stdin only, converged"
else bad "2 apply adds (rc=$rc)"; fi

# 3. a second apply changes nothing.
run oidc-apply "$VAL1"$'\n'
if [ "$rc" = 0 ] && has "Nothing to change" && ! grep -q 'oauth"' "$T/argv.log" \
   && ! grep -q 'update login_source' "$T/argv.log"; then
  ok "3 second apply: nothing to change"
else bad "3 second apply (rc=$rc)"; fi

# 4. a new secret: planned, then set; the other values untouched (no CLI call).
run oidc-plan "$VAL2"$'\n'
if [ "$rc" = 0 ] && has "[PLAN] ClientSecret: set" && has "Every value but the secret is as wanted" \
   && [ "$(q "select json_extract(cfg, '\$.ClientSecret') from login_source")" = "$VAL1" ]; then
  ok "4a plan with a new secret"
else bad "4a plan with a new secret (rc=$rc)"; fi
run oidc-apply "$VAL2"$'\n'
if [ "$rc" = 0 ] && has "Changed an existing source" && ! grep -q 'oauth"' "$T/argv.log" \
   && [ "$(q "select json_extract(cfg, '\$.ClientSecret') from login_source")" = "$VAL2" ] && no_secret_in_argv; then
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
   && no_secret_in_argv; then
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
if [ "$rc" = 2 ] && [ ! -s "$T/argv.log" ]; then ok "9a no secret: exit 2"; else bad "9a no secret (rc=$rc)"; fi
run oidc-apply "fixture'value-for-oidc-one"$'\n'
if [ "$rc" = 2 ] && [ ! -s "$T/argv.log" ]; then ok "9b quote in secret: exit 2"; else bad "9b quote (rc=$rc)"; fi

# 10. a source named keycloak that is not OAuth2: refused, not touched.
make_db "insert into login_source (type, name, is_active, cfg) values (2, 'keycloak', 1, '{}');"
run oidc-apply "$VAL1"$'\n'
if [ "$rc" = 1 ] && has "not OAuth2" && [ "$(q 'select type from login_source')" = 2 ]; then
  ok "10 non-OAuth2 keycloak: refused"
else bad "10 non-OAuth2 (rc=$rc)"; fi

# 11. Gitea cannot register the source (add-oauth fails): exit 1, no secret write.
make_db; touch "$T/fail-register"
run oidc-apply "$VAL1"$'\n'
rm -f "$T/fail-register"
if [ "$rc" = 1 ] && has "add-oauth failed" && [ "$(q 'select count(*) from login_source')" = 0 ]; then
  ok "11 add-oauth fails: exit 1"
else bad "11 add-oauth fails (rc=$rc)"; fi

# 12. other sources are left alone.
make_db "insert into login_source (type, name, is_active, cfg) values (6, 'other', 1, '{\"Provider\":\"github\",\"ClientSecret\":\"x\"}');"
run oidc-apply "$VAL1"$'\n'
if [ "$rc" = 0 ] && [ "$(q "select cfg from login_source where name = 'other'")" = '{"Provider":"github","ClientSecret":"x"}' ] \
   && [ "$(q "select json_extract(cfg, '\$.ClientSecret') from login_source where name = 'keycloak'")" = "$VAL1" ]; then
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
   && [ "$(q "select json_extract(cfg, '\$.ClientSecret') from login_source")" = "$VAL1" ] && no_secret_in_argv; then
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
if [ "$rc" = 1 ] && has "oidc-apply did not converge" && has "RestrictedGroup: 'x' -> ''" && no_secret_in_argv; then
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

if [ "$fails" -eq 0 ]; then echo "All cases passed"; exit 0; fi
echo "$fails case(s) failed"; exit 1
