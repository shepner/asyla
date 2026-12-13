#!/bin/bash
# d05/apps/identity-platform/identity-platform.sh against stubs (docker, hostname): M1 only. up creates
# the two networks once (edge with --internal) and refuses one whose IPAM differs at all; up starts keycloak-db
# alone, never openldap, keycloak or an ops one-shot, and never creates openldap's data dirs;
# restore refuses (configure: below); a root CA copy with another fingerprint is
# refused; a missing openldap-tls leaf is reported, not fatal; up takes no value and refuses an empty
# keycloak-db/ (no PG_VERSION: "run init-db"); init-db (theOrg #1891) reads keycloak-db's value on
# stdin, starts it once with compose.keycloak-db-init.yml and that value in that compose call's
# environment alone, then recreates it without; its refusals (past cutover-done, a replica, a
# symlink, the lock, the image, an unreadable dir, a terminal, an ARG) and failures (each up, the TCP
# wait, the environment check), the value nowhere; the replica mode (a host not named d05: an empty
# keycloak-db/ initialised with a throwaway) and images (build_host.py's replica guard); usage only for
# an unknown switch. Plus compose.yml's rules (networks external, secrets by name only, the restored
# profile, keycloak's address, no ports, its proxy, theOrg's digests; the default services from a
# real `docker compose config` when docker is here) and the pull through the credential helper.
# The openldap leaf: leaf-issue reads the provisioner password as one line on its stdin and writes
# it to openldap-leaf.sh issue's stdin alone (never in an environment, an argv, the output or a
# file; the real copy hands it to docker run -i on stdin, no -e); it refuses (exit 3, no docker call,
# no status write) with LDAP_PROVISIONER_PASSWORD set in its environment, a terminal on stdin, an
# empty read, or another switch beside it, and on a replica. up never issues, leaf-renew takes no
# secret, and the renew schedule is installed only by leaf-schedule-install (never by up).
# openldap-leaf.sh is the README's provenance blob.
# fetch-bundle (the M5 cutover bundle) reads the theorg-registry pull token as one line on stdin: it
# reaches curl on its config stdin (-K -) alone, and the cutover image's docker pull (only when the
# image is missing) through the credential helper; refused (exit 3, no call, nothing written) with
# either pull-token name in its environment, a terminal, an empty read or a value outside
# [A-Za-z0-9_.-], over an existing bundle or unpacked marker, or beside another switch; exit 2 for
# a bad VERSION; also under xtrace (SHELLOPTS and bash -x). curl is a stub.
# unpack-bundle reads the age identity as one line on stdin: it reaches the image's unpack on docker
# run -i's stdin alone, in the contract's exact docker run; refused (exit 3, no docker run, nothing
# written) with IDP_CUTOVER_BUNDLE_IDENTITY in its environment, a terminal, an empty read, no fetched
# marker or bundle, a bundle sha256 not the fetched one, a fetched version not m5-<12 hex of the
# manifests ARG>, an unpacked marker, a non-empty target (lost+found alone is empty), a missing image,
# or beside another switch; exit 2 for ARGs not three 64-hex; unpack's exits 1-4 kept; after exit 0
# the four lines must match or no marker is written; also under xtrace. Both cutover switches refuse
# on a replica before reading stdin. unpack-bundle writes unpack-started right before its docker
# run (--pull never) and refuses a stale one; reset-cutover deletes only what an unpack wrote (no
# unpack-started or unpacked: refused over files, a no-op over empty targets), refuses past
# cutover-done, a restored-* marker, a restored or ops container, and a symlinked target or
# cutover-state; cutover-clean refuses past cutover-done; fetch-bundle, unpack-bundle, reset-cutover
# and cutover-clean refuse once any mirror-path marker exists; the gate refuses an empty or
# version-mismatched unpacked and an empty restored-*; a held cutover-state/.lock refuses every
# cutover switch (the flock stub is a real flock(2) through python3).
# restore-openldap and restore-keycloak run the exact compose ops one-shots (openldap's with
# OPENLDAP_BACKUP_CONFIG_MOUNT=rw; keycloak's with no value, nothing on its stdin: it uses
# keycloak-db's socket, theOrg #1891), write
# their restored-* marker on 0 and pass the restore's own exit through without one; each refuses
# (exit 3, no docker run, nothing changed) on a replica, without a valid unpacked marker, past its
# own marker or cutover-done, over a symlink, combined, with the lock held; restore-keycloak also
# with the value's name in its environment or keycloak-db not healthy (an empty stdin or a terminal
# is no bar: it reads none); also under xtrace. reset-cutover refuses after each marker they write.
# start-openldap and start-keycloak run the exact `--profile restored up -d --no-deps --wait`;
# start-openldap with its value (one line on stdin) in that call's environment alone, under
# compose.yml's names, and its admin bind gets it on docker exec -i's stdin with no newline;
# start-keycloak takes no value (theOrg #1716: keycloak reads its database password from OpenBao by
# its SPIFFE identity): no stdin read, no password name in its up's environment, and before the up it
# creates the socket volume when absent (a failed create: exit 1, no up). Each writes its started-*
# marker, and a failed bind or up writes none (exit 1, openldap left running); each refuses (exit 3,
# no up, nothing changed) on a replica, a missing marker (start-keycloak: started-openldap too), past
# its own marker or cutover-done, a symlinked cutover-state, combined, the lock held; start-openldap
# also with the value's name in its environment, a terminal or an empty read; also under xtrace.
# check-admin-bind (theOrg #1891) runs start-openldap's bind alone, read-only: openldap's ps and the
# bind, the value on its stdin alone, before or past cutover-done or with the lock held; exit 1 on a
# failed bind (49); refused (3) with openldap not running, the name in its environment, an empty
# read, a terminal, on a replica or combined; 2 for an ARG; nothing changed; also under xtrace.
# configure reads two values (one line each on stdin) and writes both, as theOrg's
# LDAP_ADMIN_PASSWORD= and VAULT_DEX_CLIENT_SECRET= lines, to the exact keycloak-configure apply's
# stdin, then reconcile's, alone (in no environment, argv, output or file); writes configured on
# both 0; a failed apply skips reconcile, either failing passes its exit with no marker; a re-run
# removes an earlier configured and counted before apply (a refusal keeps them); re-runs,
# after cutover-done too; refuses (exit 3, no run, nothing changed) with either name in its
# environment, on a replica, a missing marker (both restored-* and both started-*), keycloak not
# healthy, a symlinked cutover-state, combined, the lock held, a terminal, or an empty or blank
# line; exit 2 for an ARG; also under xtrace.
# cutover-done (the go-live record) runs only past every marker (unpacked, both restored-* naming
# unpacked's manifests-sha256, both started-*, configured with apply ok and reconcile ok, counted
# with counts equal and unpacked's manifests-sha256; count-check's own cases: the backup test) and with
# openldap and keycloak healthy (the exact ps and inspect calls, nothing else); writes cutover-done
# (date, manifests-sha256); a re-run says it exists (0, no call); refuses (exit 3, no up or run,
# nothing written) on a replica, a symlinked cutover-state, an invalid marker, either service not
# healthy, combined, the lock held; exit 2 for an ARG. Past cutover-done on d05, up creates the
# socket volume when absent, then starts keycloak-db, openldap and keycloak in one `--profile
# restored up -d --wait` with no password name at all (no POSTGRES_PASSWORD, KC_DB_PASSWORD or LDAP
# name, even when IDP_* values are given by hand), and (exit 1, no compose up; configure: exit 3, no run) when openldap-data,
# openldap-config or keycloak-db is missing or empty; before it, up
# ignores the LDAP value; on a replica up stays M1's whatever cutover-state holds. verify then
# checks openldap and keycloak too (d05 only), and that keycloak runs compose.keycloak-spiffe.yml's
# image with no KC_DB_PASSWORD or TOKEN name in its environment (names read by a docker template,
# never a value), printing exactly its SecretSpec line. Every compose call names compose.yml, then
# compose.keycloak-spiffe.yml (its static rules: above, and a real merged `config` when docker is
# here). image-id keycloak prints the local id of the override's image (exit 1 missing, 2 bad ARG,
# 3 combined).
# Nothing here reaches a registry, the vault or a host; every value is a plain stand-in word made
# at run time. Run: bash scripts/tests/test_identity_platform_sh.sh
set -uo pipefail
unset IDP_KEYCLOAK_DB_PASSWORD IDP_LDAP_ADMIN_PASSWORD IDP_DEPLOY_DEX_CLIENT_SECRET \
  KC_DB_PASSWORD POSTGRES_PASSWORD PGPASSWORD LDAP_ADMIN_PASSWORD LDAP_CONFIG_PASSWORD VAULT_DEX_CLIENT_SECRET \
  IDENTITY_PLATFORM_REGISTRY_PULL_TOKEN IDENTITY_PLATFORM_TAG_OVERRIDE STUB_MISSING STUB_DB_RUNNING \
  STUB_HOST STUB_PW_FILE LDAP_PROVISIONER_PASSWORD STUB_LEAF_RC STUB_LEAF_PW_FILE STUB_RUN_PW_FILE \
  IDENTITY_PLATFORM_SYSTEMD_DIR IDP_CUTOVER_BUNDLE_IDENTITY THEORG_REGISTRY_PULL_TOKEN STUB_CUT_MISSING \
  STUB_ID_FILE STUB_UNPACK_RC STUB_UNPACK_OUT STUB_OPS_CT STUB_RESTORED_CT STUB_PS_FAIL STUB_FIND_RC \
  STUB_RESTORE_RC STUB_DB_HEALTH OPENLDAP_BACKUP_CONFIG_MOUNT \
  STUB_ENV_NAMES STUB_UP_ENV STUB_UP_RC STUB_BIND_FILE STUB_BIND_RC STUB_NO_OL IDENTITY_PLATFORM_START_WAIT_S \
  STUB_KC_RUNNING STUB_KC_HEALTH STUB_CONF_IN STUB_APPLY_RC STUB_RECONCILE_RC CONF_STDIN STUB_OL_HEALTH \
  STUB_DATA_RC STUB_RESETOFF_RC STUB_DHPARAM_PRESENT STUB_DHPARAM_FAIL \
  STUB_VOL_CREATE_RC STUB_KC_REF STUB_KC_ID STUB_KC_RUN_ID STUB_KC_ENV STUB_KCDB_STATE STUB_DB_ENV STUB_UP_ENVS \
  STUB_UP_FAIL_N STUB_PG_READY_RC STUB_ENVLEAK

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SRC="$REPO/d05/apps/identity-platform"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+: $2}"; fail=1; }

mkdir -p "$T/home/scripts/docker" "$T/bin" "$T/app" "$T/dl" "$T/net" "$T/systemd"
printf 'DOCKER_DL=%s\n' "$T/dl" > "$T/home/scripts/docker/common.env"
cp "$SRC"/{compose.yml,compose.keycloak-spiffe.yml,compose.keycloak-db-init.yml,identity-platform.sh,docker-credential-identity-platform-env,theorg-v2-root.crt} "$T/app/"
cp "$SRC"/identity-platform-leaf-renew.{service,timer} "$T/app/"
# openldap-leaf.sh in the app copy is a stub that logs its argv and whether LDAP_PROVISIONER_PASSWORD
# is in its environment (never a value); for issue it reads one line on stdin, as the real one does,
# and with STUB_LEAF_PW_FILE keeps that line there (a temp file read only by the checks); exit
# STUB_LEAF_RC. The real copy is swapped in for its own checks below.
cat > "$T/leaf-stub.sh" <<'EOF'
#!/bin/bash
echo "LEAF $* pw=${LDAP_PROVISIONER_PASSWORD+set}" >> "$STUB_LOG"
if [ "$1" = issue ]; then
  line=""
  IFS= read -r line || true
  [ -z "${STUB_LEAF_PW_FILE:-}" ] || printf '%s' "$line" > "$STUB_LEAF_PW_FILE"
fi
exit "${STUB_LEAF_RC:-0}"
EOF
chmod +x "$T/leaf-stub.sh"
cp "$T/leaf-stub.sh" "$T/app/openldap-leaf.sh"
ROOT="$T/dl/IdentityPlatform"
DB_NAME="IDP_KEYCLOAK_DB_PASSWORD"
PULL_NAME="IDENTITY_PLATFORM_REGISTRY_PULL_TOKEN"

# docker: logs every call (paths shortened). Networks live as files in $STUB_NET: `network create`
# writes "DRIVER INTERNAL SUBNET GATEWAY IPRANGE" from its arguments, as Docker's inspect format
# prints it ("invalid Prefix" for no ip-range, as Docker 29 does; a gateway left to Docker reads auto-gateway, so the script must
# name its own); `network inspect` of a missing one fails. `config --images` lists both stand-in
# images with a --profile, keycloak-db's alone without. Like compose, a compose call fails when a
# `${...:?}` compose.yml uses is empty. `image inspect` says present unless STUB_MISSING; a pull
# logs its DOCKER_CONFIG and asks the credential helper there, as Docker would. `compose ... up`
# logs whether POSTGRES_PASSWORD and the LDAP names are set (never a value); with STUB_PW_FILE it
# also keeps POSTGRES_PASSWORD there when set (a temp file, read only by the replica checks, never printed).
cat > "$T/bin/docker" <<'EOF'
#!/bin/bash
echo "docker $*" | sed -E "s#-f [^ ]*/compose.yml#-f compose.yml#; s#-f [^ ]*/compose.keycloak-spiffe.yml#-f compose.keycloak-spiffe.yml#; s#-f [^ ]*/compose.keycloak-db-init.yml#-f compose.keycloak-db-init.yml#; s# --project-directory [^ ]*##" >> "$STUB_LOG"
[ -z "${LDAP_PROVISIONER_PASSWORD+x}" ] || echo "ENVPW $1 $2" >> "$STUB_LOG"
# STUB_ENVLEAK: every call appends "N docker ARG1 ARG2" to that file, N the lines of its environment
# holding the stdin marker in $STUB_ENVLEAK.mark (a file, so the marker is in no environment by this
# stub's doing; the lines themselves are never written). Not counted: the test's own words
# (LEAF_STDIN, LEAF_EXTRA, START_EXTRA, CAB_EXTRA, CAB_STDIN: a prefix assignment to a function
# exports them), and init-db's POSTGRES_PASSWORD on the init up alone (by design).
if [ -n "${STUB_ENVLEAK:-}" ]; then
  own='LEAF_STDIN|LEAF_EXTRA|START_EXTRA|CAB_EXTRA|CAB_STDIN'
  case " $* " in *compose.keycloak-db-init.yml*" up "*) own="$own|POSTGRES_PASSWORD" ;; esac
  echo "$(env | grep -vE "^($own)=" | grep -cF -- "$(cat "$STUB_ENVLEAK.mark")") docker $1 $2" >> "$STUB_ENVLEAK"
fi
# STUB_ENV_NAMES: after each call, the secret names set in its environment (never a value).
if [ -n "${STUB_ENV_NAMES:-}" ]; then
  s=""
  for v in LDAP_ADMIN_PASSWORD LDAP_CONFIG_PASSWORD KC_DB_PASSWORD POSTGRES_PASSWORD IDP_LDAP_ADMIN_PASSWORD IDP_KEYCLOAK_DB_PASSWORD \
    VAULT_DEX_CLIENT_SECRET IDP_DEPLOY_DEX_CLIENT_SECRET; do
    [ -z "${!v+x}" ] || s="$s $v"
  done
  echo "ENVNAMES$s" >> "$STUB_LOG"
fi
if [ "$1" = compose ]; then
  for v in IDENTITY_PLATFORM_ROOT IDENTITY_PLATFORM_TAG; do
    [ -n "${!v:-}" ] || { echo "required variable $v is missing a value" >&2; echo "INTERPOLATION $v" >> "$STUB_LOG"; exit 1; }
  done
  echo "TAG $IDENTITY_PLATFORM_TAG" >> "$STUB_LOG"
fi
if [ "$1 $2" = "network inspect" ]; then
  name="${!#}"
  [ -f "$STUB_NET/$name" ] || { echo "Error: network $name not found" >&2; exit 1; }
  cat "$STUB_NET/$name"; exit 0
fi
if [ "$1 $2" = "network create" ]; then
  shift 2
  drv=bridge internal=false subnet="" gw="" range=""
  while [ $# -gt 1 ]; do
    case "$1" in
      --driver) drv="$2"; shift 2 ;;
      --internal) internal=true; shift ;;
      --subnet) subnet="$2"; shift 2 ;;
      --gateway) gw="$2"; shift 2 ;;
      --ip-range) range="$2"; shift 2 ;;
      *) shift ;;
    esac
  done
  [ -n "$gw" ] || gw="auto-gateway"
  [ -n "$range" ] || range="invalid Prefix"   # what Docker 29 prints for no ip-range (d05, ws01)
  echo "$drv $internal $subnet $gw $range" > "$STUB_NET/$1"; echo "netid-$1"; exit 0
fi
case "$*" in
  # The override's socket volume (ensure_volume): present while $STUB_NET/volume.NAME exists; a
  # create writes that file and exits STUB_VOL_CREATE_RC (default 0; non-zero writes nothing).
  "volume inspect "*) [ -f "$STUB_NET/volume.${!#}" ]; exit ;;
  "volume create "*)
    [ "${STUB_VOL_CREATE_RC:-0}" -eq 0 ] || exit "$STUB_VOL_CREATE_RC"
    : > "$STUB_NET/volume.${!#}"; echo "${!#}"; exit 0 ;;
  # kc_image (image-id, verify): keycloak's list holds keycloak-db's image too (its depends_on), then
  # the override's (STUB_KC_REF; set empty, none); keycloak-db's list holds its own alone.
  *"--profile restored config --images keycloak-db") echo 'postgres:16@sha256:aa' ;;
  *"--profile restored config --images keycloak")
    printf 'postgres:16@sha256:aa\n%s\n' "${STUB_KC_REF-gitea.asyla.org/theorg/identity-platform-keycloak-spiffe:standin}" ;;
  # image-id: the local image's id (STUB_KC_ID, default sha256: and 64 hex made here), missing with
  # STUB_MISSING.
  "image inspect -f {{.Id}} "*)
    [ -z "${STUB_MISSING:-}" ] || { echo "Error: No such image: ${!#}" >&2; exit 1; }
    echo "${STUB_KC_ID:-sha256:$(printf 'ab%.0s' {1..32})}"; exit 0 ;;
  # verify's SecretSpec check on keycloak's container: its image (STUB_KC_RUN_ID, default the id
  # above) and its environment's names (STUB_KC_ENV, space-separated). Any other inspect format of
  # kcid prints a stand-in value, so a check that read values would show it.
  "inspect -f {{.Image}} kcid") echo "${STUB_KC_RUN_ID:-${STUB_KC_ID:-sha256:$(printf 'ab%.0s' {1..32})}}" ;;
  "inspect -f {{range .Config.Env}}{{index (split . \"=\") 0}}{{\"\\n\"}}{{end}} kcid")
    printf '%s\n' ${STUB_KC_ENV:-PATH KC_DB KC_DB_URL_HOST OPENBAO_ADDR OPENBAO_SPIFFE_ROLE} ;;
  "inspect -f "*Env*kcid|"inspect -f "*Config*kcid|"inspect "*json*kcid) echo "KC_DB_URL_HOST=kc-env-value-marker" ;;
  # start-openldap's dhparam one-offs: the check parses only with STUB_DHPARAM_PRESENT; the
  # generate exits STUB_DHPARAM_FAIL (default 0); the stale .tmp rm and the chown/chmod/rename pass.
  "run "*"--entrypoint openssl "*"dhparam -in "*) [ -n "${STUB_DHPARAM_PRESENT:-}" ]; exit ;;
  "run "*"--entrypoint openssl "*"dhparam -out "*) exit "${STUB_DHPARAM_FAIL:-0}" ;;
  # kc_db_state's PG_VERSION check answers STUB_KCDB_STATE (default initialised; fail exits 1, a
  # docker failure; real runs the script's own sh -c check here, on the mounted host dir as /d).
  # The post-cutover data check: lists the mounted host dir here as the image's sh would
  # (lost+found aside); STUB_DATA_RC exits that instead (a docker failure).
  "run "*":/d:ro "*PG_VERSION*)
    if [ "${STUB_KCDB_STATE:-}" = real ]; then
      d=""; for a in "$@"; do case "$a" in *:/d:ro) d="${a%:/d:ro}" ;; esac; done
      c="${!#}"; exec sh -c "${c//\/d/$d}"
    fi
    [ "${STUB_KCDB_STATE:-initialised}" != fail ] || exit 1
    echo "${STUB_KCDB_STATE:-initialised}" ;;
  "run "*":/d:ro "*)
    [ -z "${STUB_DATA_RC:-}" ] || exit "$STUB_DATA_RC"
    d=""; for a in "$@"; do case "$a" in *:/d:ro) d="${a%:/d:ro}" ;; esac; done
    [ -n "$(ls -A "$d" 2>/dev/null | grep -vx lost+found)" ]; exit ;;
  # openldap-leaf.sh's one-offs (the real copy): no swap marker, no valid leaf, the issue succeeds.
  "run "*"test -e"*) exit 1 ;;
  "run "*"certificate verify"*) exit 1 ;;
  "run "*"bash -c"*)
    echo "RUNENV ${LDAP_PROVISIONER_PASSWORD+set}" >> "$STUB_LOG"
    if [ -n "${STUB_RUN_PW_FILE:-}" ]; then cat > "$STUB_RUN_PW_FILE"; else cat > /dev/null; fi ;;
  "ps -q --filter"*) ;;
  *"--profile"*"config --images"*) printf 'postgres:16@sha256:aa\ngitea.asyla.org/theorg/identity-platform-openldap:%s\n' "$IDENTITY_PLATFORM_TAG" ;;
  *"config --images"*) echo 'postgres:16@sha256:aa' ;;
  "image inspect "*cutover-bundle*)
    echo "INSPECTENV ${IDENTITY_PLATFORM_REGISTRY_PULL_TOKEN+set}" >> "$STUB_LOG"
    [ -z "${STUB_CUT_MISSING:-}" ]; exit ;;
  "image inspect"*) [ -z "${STUB_MISSING:-}" ]; exit ;;
  # The cutover image's pull (fetch-bundle), through the credential helper as compose's pulls.
  "pull "*)
    echo "PULLCFG $(cat "$DOCKER_CONFIG/config.json" 2>/dev/null)" >> "$STUB_LOG"
    printf 'gitea.asyla.org' | docker-credential-identity-platform-env get | grep -q '"Username":"theorg-registry"' \
      && echo "HELPER_OK" >> "$STUB_LOG"
    exit "${STUB_PULL_RC:-0}" ;;
  # unpack (unpack-bundle): the identity line from stdin into STUB_ID_FILE (a temp file read only by
  # the checks); STUB_UNPACK_RC 0 writes both STATUS files and prints the four lines (from its own
  # ARGs, or STUB_UNPACK_OUT), 1 or 4 leaves a file without STATUS, 2 or 3 writes nothing.
  "run "*cutover-bundle*" unpack "*)
    echo "UNPACKENV ${IDP_CUTOVER_BUNDLE_IDENTITY+set}" >> "$STUB_LOG"
    if [ -n "${STUB_ID_FILE:-}" ]; then cat > "$STUB_ID_FILE"; else cat > /dev/null; fi
    m="" k="" o=""
    while [ $# -gt 0 ]; do
      case "$1" in
        --expect-manifests-sha256) m="$2" ;; --expect-keycloak-summary) k="$2" ;; --expect-openldap-summary) o="$2" ;;
      esac
      shift
    done
    case "${STUB_UNPACK_RC:-0}" in
      0) echo OK > "$IDENTITY_PLATFORM_ROOT/backup/STATUS"; echo OK > "$IDENTITY_PLATFORM_ROOT/openldap-backup/STATUS"
         if [ -n "${STUB_UNPACK_OUT:-}" ]; then printf '%s\n' "$STUB_UNPACK_OUT"
         else printf 'version m5-%s\nmanifests-sha256 %s\nkeycloak-summary-sha256 %s\nopenldap-summary-sha256 %s\n' "${m:0:12}" "$m" "$k" "$o"; fi ;;
      1|4) echo partial > "$IDENTITY_PLATFORM_ROOT/backup/summary.txt" ;;
    esac
    exit "${STUB_UNPACK_RC:-0}" ;;
  # reset-cutover's find in the image: run here on the mounted dir (STUB_FIND_RC: removes nothing, exits that).
  "run "*"--entrypoint find"*)
    [ -z "${STUB_FIND_RC:-}" ] || exit "$STUB_FIND_RC"
    d=""; for a in "$@"; do case "$a" in *:/t) d="${a%:/t}" ;; esac; done
    find "$d" -mindepth 1 -maxdepth 1 ! -name lost+found -exec rm -rf -- {} + ;;
  # The restores (restore-keycloak, restore-openldap): log which secret names are set (never a
  # value) and OPENLDAP_BACKUP_CONFIG_MOUNT; each one's stdin byte count is logged; exit STUB_RESTORE_RC.
  *"--profile ops run --rm -T keycloak-backup restore"|*"--profile ops run --rm -T openldap-backup restore")
    s=""
    for v in IDP_KEYCLOAK_DB_PASSWORD PGPASSWORD POSTGRES_PASSWORD KC_DB_PASSWORD LDAP_ADMIN_PASSWORD LDAP_PROVISIONER_PASSWORD; do
      [ -z "${!v+x}" ] || s="$s $v"
    done
    echo "RESTENV$s" >> "$STUB_LOG"
    echo "MOUNT ${OPENLDAP_BACKUP_CONFIG_MOUNT-unset}" >> "$STUB_LOG"
    echo "STDIN $(wc -c | tr -d ' ')" >> "$STUB_LOG"
    exit "${STUB_RESTORE_RC:-0}" ;;
  *"ps -a -q openldap keycloak"*)
    [ -z "${STUB_PS_FAIL:-}" ] || exit 1
    [ -z "${STUB_RESTORED_CT:-}" ] || echo ctid
    # STUB_OPS_CT: an ops one-shot's container, listed only when the call names that profile and both.
    case "$*" in
      *"--profile ops ps -a -q openldap keycloak keycloak-backup openldap-backup") [ -z "${STUB_OPS_CT:-}" ] || echo opsid ;;
    esac ;;
  *" pull"*)
    echo "PULLCFG $(cat "$DOCKER_CONFIG/config.json" 2>/dev/null)" >> "$STUB_LOG"
    printf 'gitea.asyla.org' | docker-credential-identity-platform-env get | grep -q '"Username":"theorg-registry"' \
      && echo "HELPER_OK" >> "$STUB_LOG" ;;
  *" up "*)
    for v in POSTGRES_PASSWORD KC_DB_PASSWORD LDAP_ADMIN_PASSWORD LDAP_CONFIG_PASSWORD PGPASSWORD VAULT_DEX_CLIENT_SECRET; do
      [ -n "${!v:-}" ] && echo "SET $v" >> "$STUB_LOG"
    done
    [ -z "${STUB_PW_FILE:-}" ] || [ -z "${POSTGRES_PASSWORD+x}" ] || printf '%s' "$POSTGRES_PASSWORD" > "$STUB_PW_FILE"
    # The starts: the call's environment to STUB_UP_ENV (a temp file read only by the checks), and
    # its exported names alone (never a value) to $STUB_UP_ENVS/N, N counting the up calls from 1; exit STUB_UP_RC
    # (with STUB_UP_ENVS, the Nth call alone exits 1 when STUB_UP_FAIL_N is N).
    [ -z "${STUB_UP_ENV:-}" ] || env >> "$STUB_UP_ENV"
    if [ -n "${STUB_UP_ENVS:-}" ]; then
      mkdir -p "$STUB_UP_ENVS"; n=1; while [ -e "$STUB_UP_ENVS/$n" ]; do n=$((n + 1)); done
      compgen -e > "$STUB_UP_ENVS/$n"
      [ "${STUB_UP_FAIL_N:-}" != "$n" ] || exit 1
    fi
    exit "${STUB_UP_RC:-0}" ;;
  # db_tcp_ready's TCP pg_isready in keycloak-db: exit STUB_PG_READY_RC (default 0, ready).
  "exec dbid pg_isready "*) exit "${STUB_PG_READY_RC:-0}" ;;
  # start-openldap's admin bind: its stdin to STUB_BIND_FILE (a temp file read only by the checks); exit STUB_BIND_RC.
  "exec -i "*ldapwhoami*)
    if [ -n "${STUB_BIND_FILE:-}" ]; then cat > "$STUB_BIND_FILE"; else cat > /dev/null; fi
    exit "${STUB_BIND_RC:-0}" ;;
  # configure's keycloak-configure runs: stdin to $STUB_CONF_IN.CMD and the call's environment to
  # $STUB_CONF_IN.CMD.env (temp files read only by the checks); exit STUB_APPLY_RC or STUB_RECONCILE_RC
  # (check-reset-off's run, the same files: STUB_RESETOFF_RC; check-mail-off's, the files
  # check-mail-off and check-mail-off--without-realm by mode: STUB_MAILOFF_RC).
  *"--profile ops run --rm -T keycloak-configure "*)
    c="${!#}"
    [ "$c" != --without-realm ] || c="check-mail-off--without-realm"
    if [ -n "${STUB_CONF_IN:-}" ]; then cat > "$STUB_CONF_IN.$c"; env > "$STUB_CONF_IN.$c.env"; else cat > /dev/null; fi
    case "$c" in
      apply) exit "${STUB_APPLY_RC:-0}" ;;
      reconcile) exit "${STUB_RECONCILE_RC:-0}" ;;
      check-reset-off) exit "${STUB_RESETOFF_RC:-0}" ;;
      check-mail-off|check-mail-off--without-realm) exit "${STUB_MAILOFF_RC:-0}" ;;
    esac ;;
  *"ps -q openldap") [ -n "${STUB_NO_OL:-}" ] || echo olid ;;
  *"ps -q keycloak") if [ -n "${STUB_KC_RUNNING:-}" ]; then echo kcid; fi ;;
  *"ps -q keycloak-db"*) if [ -n "${STUB_DB_RUNNING:-}" ]; then echo dbid; fi ;;
  # db_env_clean's read of keycloak-db's environment, names only (STUB_DB_ENV, space-separated).
  "inspect -f {{range .Config.Env}}{{index (split . \"=\") 0}}{{\"\\n\"}}{{end}} dbid")
    printf '%s\n' ${STUB_DB_ENV:-PATH PGDATA POSTGRES_DB POSTGRES_USER} ;;
  "inspect "*kcid) echo "${STUB_KC_HEALTH:-healthy}" ;;
  "inspect "*olid) echo "${STUB_OL_HEALTH:-healthy}" ;;
  "inspect "*) echo "${STUB_DB_HEALTH:-healthy}" ;;
esac
exit 0
EOF
cat > "$T/bin/hostname" <<'EOF'
#!/bin/bash
[ "$1" = -s ] && echo "$STUB_HOST"
EOF
# sudo runs its command (install writes under $IDENTITY_PLATFORM_SYSTEMD_DIR, a temp dir) after
# logging it; systemctl only logs; flock (util-linux, not on macOS) takes any lock.
cat > "$T/bin/sudo" <<'EOF'
#!/bin/bash
echo "sudo $*" >> "$STUB_LOG"
exec "$@"
EOF
cat > "$T/bin/systemctl" <<'EOF'
#!/bin/bash
echo "systemctl $*" >> "$STUB_LOG"
case "$1" in is-enabled|is-active) exit 1 ;; esac
exit 0
EOF
# flock: `flock -n FD` (the form both scripts use) is a real non-blocking flock(2) on that inherited
# fd, through python3's fcntl (util-linux flock is not on macOS): exit 1 while another open of the
# file holds it, as flock(1) -n. Any other form takes the lock.
cat > "$T/bin/flock" <<'EOF'
#!/bin/bash
[ "${1:-}" = -n ] && [[ ${2:-} =~ ^[0-9]+$ ]] || exit 0
exec python3 -I -c 'import fcntl, sys
try:
    fcntl.flock(int(sys.argv[1]), fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    sys.exit(1)' "$2"
EOF
# curl (fetch-bundle's download): logs its argv and which pull-token names are in its environment
# (never a value), dumps its environment to STUB_CURL_ENV, keeps its `-K -` config (its stdin) in
# STUB_CURL_CFG (a temp file read only by the checks), writes a fixed stand-in body to its -o path
# and exits STUB_CURL_RC (the body written even then: a partial download).
cat > "$T/bin/curl" <<'EOF'
#!/bin/bash
echo "curl $*" >> "$STUB_LOG"
echo "CURLENV ${IDENTITY_PLATFORM_REGISTRY_PULL_TOKEN+set}${THEORG_REGISTRY_PULL_TOKEN+set}" >> "$STUB_LOG"
[ -z "${STUB_CURL_ENV:-}" ] || env >> "$STUB_CURL_ENV"
if [ -n "${STUB_CURL_CFG:-}" ]; then cat > "$STUB_CURL_CFG"; else cat > /dev/null; fi
o=""
while [ $# -gt 0 ]; do [ "$1" != -o ] || o="${2:-}"; shift; done
[ -z "$o" ] || printf 'stand-in bundle body\n' > "$o"
exit "${STUB_CURL_RC:-0}"
EOF
chmod +x "$T/bin/docker" "$T/bin/hostname" "$T/bin/sudo" "$T/bin/systemctl" "$T/bin/flock" "$T/bin/curl"
# bash skips a file on PATH it cannot run (a noexec temp dir) and takes the next one: the real
# docker would then act on this machine. Refuse to run then.
for s in docker hostname sudo systemctl flock curl; do
  [ "$(PATH="$T/bin:$PATH" command -v "$s")" = "$T/bin/$s" ] || { echo "stub $s not runnable in $T/bin" >&2; exit 2; }
done

run() {   # run SWITCH...: output in $OUT, docker calls in $T/log, status returned; on d05 unless STUB_HOST
  # stdin is /dev/null, never the caller's: a switch that reads stdin (start-openldap) would block on
  # an open pipe with no data (the suite run as `... | bash test_identity_platform_sh.sh`).
  : > "$T/log"
  local set=() n rc
  for n in ${STUB_SET:-}; do set+=("$n=stand-in"); done
  OUT="$(env ${set[@]+"${set[@]}"} HOME="$T/home" PATH="$T/bin:$PATH" STUB_LOG="$T/log" STUB_NET="$T/net" STUB_HOST="${STUB_HOST:-d05}" \
    IDENTITY_PLATFORM_DB_WAIT_S=120 IDENTITY_PLATFORM_SYSTEMD_DIR="$T/systemd" bash "$T/app/identity-platform.sh" "$@" 2>&1 </dev/null)"
  rc=$?
  return "$rc"
}
reset_host() { rm -rf "$T/net"/* "$T/dl"/* "$T/systemd"/*; }
NET_OK="bridge false 10.213.5.64/26 10.213.5.65 -"
NET_RAW="bridge false 10.213.5.64/26 10.213.5.65 invalid Prefix"   # as Docker 29 stores it
EDGE_OK="bridge true 10.213.5.0/29 10.213.5.1 10.213.5.4/30"

# --- compose.yml's rules (static) ---
C="$T/compose.nocomments.yml"   # compose.yml without its comment lines (its header quotes the example)
grep -vE '^[[:space:]]*#' "$SRC/compose.yml" > "$C"
for n in identity-platform-net identity-platform-edge; do
  awk -v n="$n" '/^networks:/ {s=1} s && $0 ~ "^  "n":" {f=1; next} f && /^  [^ ]/ {f=0} f && /external: true/ {e=1} END {exit !e}' "$C" \
    && ok "compose.yml: $n is external" || bad "compose.yml: $n external"
done
! grep -qE '\$\{[A-Z_]*(PASSWORD|SECRET|TOKEN)[A-Z_]*' "$C" \
  && ok "compose.yml: no secret is interpolated (an M1 compose call needs none)" || bad "compose.yml interpolates a secret" "$(grep -nE '\$\{[A-Z_]*(PASSWORD|SECRET|TOKEN)' "$C")"
grep -qE "^      - KC_DB_PASSWORD\$" "$C" && ok "compose.yml: KC_DB_PASSWORD by name only" || bad "compose.yml: KC_DB_PASSWORD not by name"
# theOrg #1891: keycloak-db's environment names no POSTGRES_PASSWORD (only init-db's compose call
# passes it, through compose.keycloak-db-init.yml); it shares its socket dir with keycloak-backup.
svc_body() { awk -v s="$1" '$0 ~ "^  "s":$" {f=1; next} f && /^  [^ ]/ {f=0} /^[a-z]/ {f=0} f' "$2"; }
KDB_SVC="$(svc_body keycloak-db "$C")"
[ -n "$KDB_SVC" ] && ! grep -q POSTGRES_PASSWORD <<< "$KDB_SVC" \
  && grep -qxF '      - keycloak-db-socket:/var/run/postgresql' <<< "$KDB_SVC" \
  && ok "compose.yml: keycloak-db names no POSTGRES_PASSWORD and mounts keycloak-db-socket at /var/run/postgresql (#1891)" \
  || bad "compose.yml: keycloak-db (#1891)" "$(grep -nE 'POSTGRES_PASSWORD|postgresql' <<< "$KDB_SVC")"
KBK_SVC="$(svc_body keycloak-backup "$C")"
[ -n "$KBK_SVC" ] && grep -qxF '    network_mode: none' <<< "$KBK_SVC" \
  && grep -qxF '      - PGHOST=/var/run/postgresql' <<< "$KBK_SVC" \
  && grep -qxF '      - keycloak-db-socket:/var/run/postgresql' <<< "$KBK_SVC" \
  && ok "compose.yml: keycloak-backup has network_mode none, PGHOST=/var/run/postgresql and keycloak-db's socket (#1891)" \
  || bad "compose.yml: keycloak-backup (#1891)" "$(grep -nE 'network|PGHOST|postgresql' <<< "$KBK_SVC")"
CI="$T/compose.keycloak-db-init.nocomments.yml"
grep -vE '^[[:space:]]*#' "$SRC/compose.keycloak-db-init.yml" > "$CI"
[ "$(grep -E '^  [a-z][a-z0-9-]*:$' "$CI")" = "  keycloak-db:" ] \
  && [ "$(grep -c POSTGRES_PASSWORD "$CI")" -eq 1 ] && grep -qxF '      - POSTGRES_PASSWORD' <<< "$(svc_body keycloak-db "$CI")" \
  && ok "compose.keycloak-db-init.yml: POSTGRES_PASSWORD by name only, for keycloak-db alone (#1891)" \
  || bad "compose.keycloak-db-init.yml (#1891)" "$(grep -nE '^  [a-z]|POSTGRES_PASSWORD' "$CI")"
unset KDB_SVC KBK_SVC CI
# theOrg #1891: openldap takes no password from its environment, not even a bare name, and runs
# with KEEP_EXISTING_CONFIG=true (it keeps the passwords its directory holds). No compose file
# names either LDAP name, outside comments.
OL_SVC="$(awk '/^  [a-z][a-z0-9-]*:$/ {s=($1 == "openldap:")} /^[a-z]/ {s=0} s' "$C")"
[ "$(sed -n 1p <<< "$OL_SVC")" = "  openldap:" ] && grep -qxF '    environment:' <<< "$OL_SVC" \
  && ! grep -qE 'LDAP_(ADMIN|CONFIG)_PASSWORD' <<< "$OL_SVC" \
  && [ "$(grep -cE '^      - KEEP_EXISTING_CONFIG' <<< "$OL_SVC")" -eq 1 ] && grep -qxF '      - KEEP_EXISTING_CONFIG=true' <<< "$OL_SVC" \
  && ok "compose.yml: openldap lists neither LDAP_ADMIN_PASSWORD nor LDAP_CONFIG_PASSWORD (not even by name); KEEP_EXISTING_CONFIG=true (#1891)" \
  || bad "compose.yml: openldap's environment (#1891)" "$(grep -nE 'LDAP_(ADMIN|CONFIG)_PASSWORD|KEEP_EXISTING' <<< "$OL_SVC")"
for f in compose.yml compose.keycloak-spiffe.yml; do
  ! grep -vE '^[[:space:]]*#' "$SRC/$f" | grep -qE 'LDAP_(ADMIN|CONFIG)_PASSWORD' \
    && ok "$f: no LDAP_ADMIN_PASSWORD or LDAP_CONFIG_PASSWORD outside comments (#1891)" \
    || bad "$f names an LDAP password name" "$(grep -vE '^[[:space:]]*#' "$SRC/$f" | grep -nE 'LDAP_(ADMIN|CONFIG)_PASSWORD')"
done
unset OL_SVC
# theOrg 5dd8de6: keycloak-backup's password and keycloak-configure's secrets go on stdin.
for n in PGPASSWORD VAULT_DEX_CLIENT_SECRET; do
  ! grep -q "$n" "$C" && ok "compose.yml: $n is not listed (stdin, 5dd8de6)" || bad "compose.yml lists $n" "$(grep -n "$n" "$C")"
done
# The operator's rule (2026-11-16): no one-shot (profile ops) names a secret variable, in a list
# entry, a map key or an interpolation.
ops_svcs="$(awk '/^  [a-z][a-z0-9-]*:$/ {s=$1; sub(/:$/, "", s)} /^    profiles: \[ops\]$/ {print s}' "$C" | sort | tr '\n' ' ')"
[ "$ops_svcs" = "keycloak-backup keycloak-configure openldap-backup " ] \
  && ok "compose.yml: the ops one-shots are keycloak-backup, keycloak-configure and openldap-backup" || bad "ops services" "[$ops_svcs]"
for s in $ops_svcs; do
  body="$(awk -v s="$s" '$0 ~ "^  "s":$" {f=1; next} f && /^  [^ ]/ {f=0} f' "$C")"
  # A secret's name ends in PASSWORD, SECRET or TOKEN (VAULT_DEX_TOKEN_URL is a URL, not one).
  [ -n "$body" ] && ! grep -qE '(PASSWORD|SECRET|TOKEN)([=:}[:space:]]|$)' <<< "$body" \
    && ok "compose.yml: ops one-shot $s names no secret variable" || bad "compose.yml: $s names a secret" "$(grep -nE '(PASSWORD|SECRET|TOKEN)([=:}[:space:]]|$)' <<< "$body")"
done
OL_HC="$(awk '/^  openldap:$/ {f=1; next} f && /^  [^ ]/ {f=0} f && /^      test:/' "$C")"
grep -qF 'ldapsearch -x -H ldaps://localhost:636 -b \"\" -s base -LLL namingContexts' <<< "$OL_HC" \
  && ! grep -q '\$' <<< "$OL_HC" && ! grep -qE -- '(-w|-y|-D) ' <<< "$OL_HC" \
  && ok "compose.yml: openldap's healthcheck is the anonymous rootDSE read, no \$-expanded password (5dd8de6)" \
  || bad "compose.yml: openldap healthcheck" "$OL_HC"
! grep -q 'KC_BOOTSTRAP_ADMIN' "$C" && ok "compose.yml: no KC_BOOTSTRAP_ADMIN_*" || bad "KC_BOOTSTRAP_ADMIN present"
for s in keycloak openldap; do
  awk -v s="$s" '$0 ~ "^  "s":$" {f=1; next} f && /^  [^ ]/ {f=0} f && /profiles: \[restored\]/ {p=1} END {exit !p}' "$C" \
    && ok "compose.yml: $s is in the restored profile (theOrg's name since 47f65add)" || bad "compose.yml: $s profile"
done
! grep -q 'cutover' "$C" && ! grep -qE -- '--profile cutover' "$SRC/identity-platform.sh" \
  && ok "no profile named cutover is left in compose.yml or identity-platform.sh" || bad "a cutover profile is left"
! grep -qE '^[^#]*COMPOSE_PROFILES=' "$SRC/identity-platform.sh" \
  && ok "identity-platform.sh never sets COMPOSE_PROFILES (M1 starts neither restored service)" || bad "COMPOSE_PROFILES set"

fp_compose="$(sed -nE 's/^ *- KEYCLOAK_CA_FINGERPRINT=//p' "$C")"
fp_script="$(sed -nE 's/^CA_FINGERPRINT="(.*)"$/\1/p' "$SRC/identity-platform.sh")"
[ -n "$fp_compose" ] && [ "$fp_compose" = "$fp_script" ] \
  && ok "KEYCLOAK_CA_FINGERPRINT in compose.yml equals the script's check" || bad "fingerprints differ" "[$fp_compose] [$fp_script]"
svc() { awk -v s="$1" '$0 ~ "^  "s":$" {f=1; next} f && /^  [^ ]/ {f=0} f' "$C"; }   # one service's lines
KC="$(svc keycloak)" DB="$(svc keycloak-db)"
[ -n "$KC" ] && [ -n "$DB" ] || bad "compose.yml: keycloak or keycloak-db not found"
awk '/^      identity-platform-edge:$/ {getline; if ($0 ~ /^        ipv4_address: 10\.213\.5\.3$/) e=1} END {exit !e}' <<< "$KC" \
  && ok "compose.yml: keycloak at 10.213.5.3 on identity-platform-edge" || bad "compose.yml: keycloak edge address" "$KC"
! grep -qE '^    ports:' <<< "$KC" && ok "compose.yml: keycloak publishes no port" || bad "compose.yml: keycloak has ports"
grep -qxF '      - KC_PROXY_TRUSTED_ADDRESSES=10.213.5.2' <<< "$KC" \
  && ok "compose.yml: KC_PROXY_TRUSTED_ADDRESSES=10.213.5.2 (Caddy alone)" || bad "compose.yml: KC_PROXY_TRUSTED_ADDRESSES"
# theOrg identity-platform deploy/d05/compose.example.yml, read 2026-11-14 (git show): the same at
# 701e893, 47f65add and fcbed3fe; read again 2026-11-20: the same at 5dd8de6; 2026-11-21: at bb456ee;
# 2026-11-22: at d706369c; 2026-12-01: at 10b25f39 (nothing under deploy/d05/ changed); 2026-12-05: at
# 2c9beed9 (compose.example.yml unchanged; deploy/d05/compose.keycloak-spiffe.yml added: its own checks);
# 2026-12-06: at e2f17119 (#116: the example's environments changed, its two upstream digests did not);
# 2026-12-08: at cb177851 (#119: nothing under deploy/d05/ changed).
KC_IMAGE="quay.io/keycloak/keycloak:26.8.2@sha256:3879c623248408de29a5303178b5816c77e8dfef3890c361f8c0bbeaa979ba3b"
DB_IMAGE="postgres:16.14-bookworm@sha256:64154d0babcb1741988719e703419af0382b19953706149f9872fbd0f438efa8"
[ "$(grep -E '^    image:' <<< "$KC")" = "    image: $KC_IMAGE" ] \
  && ok "compose.yml: keycloak's image is cb177851's digest" || bad "compose.yml: keycloak image" "$(grep -E '^    image:' <<< "$KC")"
[ "$(grep -E '^    image:' <<< "$DB")" = "    image: $DB_IMAGE" ] \
  && ok "compose.yml: keycloak-db's image is cb177851's digest" || bad "compose.yml: keycloak-db image" "$(grep -E '^    image:' <<< "$DB")"
db_img_script="$(sed -nE 's/^KC_DB_IMAGE="(.*)"$/\1/p' "$SRC/identity-platform.sh")"
[ "    image: $db_img_script" = "$(grep -E '^    image:' <<< "$DB")" ] \
  && ok "identity-platform.sh's KC_DB_IMAGE (the data check's image) equals compose.yml's keycloak-db image" \
  || bad "KC_DB_IMAGE differs from compose.yml's keycloak-db image" "[$db_img_script]"
! grep -q 'profiles:' <<< "$DB" && ok "compose.yml: keycloak-db has no profile (the one M1 service)" || bad "compose.yml: keycloak-db has a profile"

# --- compose.keycloak-spiffe.yml's rules (static; theOrg #1716) ---
O="$T/override.nocomments.yml"
grep -vE '^[[:space:]]*#' "$SRC/compose.keycloak-spiffe.yml" > "$O"
O_SVCS="$(awk '/^services:$/ {f=1; next} f && /^[^ ]/ {f=0} f && /^  [a-z][a-z0-9-]*:$/ {print $1}' "$O" | tr '\n' ' ')"
[ "$O_SVCS" = "keycloak: " ] && ok "compose.keycloak-spiffe.yml: keycloak is its one service" || bad "override services" "[$O_SVCS]"
OKC="$(awk '$0 ~ "^  keycloak:$" {f=1; next} f && /^  [^ ]/ {f=0} f && /^[^ ]/ {f=0} f' "$O")"
# Its environment: compose.yml keycloak's entries, in order, without KC_DB_PASSWORD, then where
# SecretSpec finds OpenBao (four names), and nothing else; the list replaces compose.yml's.
O_ENV="$(awk '/^    environment: !override$/ {f=1; next} f && /^    [^ ]/ {f=0} f && /^      - / {print}' <<< "$OKC")"
KC_ENV_NOPW="$(awk '/^    environment:$/ {f=1; next} f && /^    [^ ]/ {f=0} f && /^      - / {print}' <<< "$KC" | grep -vx '      - KC_DB_PASSWORD')"
O_NEW="$(sed -E 's/^      - ([A-Z_]+)=.*/\1/' <<< "$(grep -vxF -f <(printf '%s\n' "$KC_ENV_NOPW") <<< "$O_ENV")" | tr '\n' ' ')"
[ -n "$KC_ENV_NOPW" ] && [ "$(grep -xF -f <(printf '%s\n' "$KC_ENV_NOPW") <<< "$O_ENV")" = "$KC_ENV_NOPW" ] \
  && [ "$O_NEW" = "OPENBAO_ADDR OPENBAO_SPIFFE_ROLE OPENBAO_CACERT KEYCLOAK_SECRETSPEC_PROFILE " ] \
  && ok "compose.keycloak-spiffe.yml: keycloak's environment (!override) is compose.yml's without KC_DB_PASSWORD, plus OPENBAO_ADDR, OPENBAO_SPIFFE_ROLE, OPENBAO_CACERT and KEYCLOAK_SECRETSPEC_PROFILE" \
  || bad "override environment" "[$O_NEW] $O_ENV"
! grep -q 'KC_DB_PASSWORD' "$O" && ok "compose.keycloak-spiffe.yml: no KC_DB_PASSWORD on any non-comment line" || bad "override names KC_DB_PASSWORD" "$(grep -n KC_DB_PASSWORD "$O")"
! grep -q 'KC_BOOTSTRAP_ADMIN' "$O" && ok "compose.keycloak-spiffe.yml: no KC_BOOTSTRAP_ADMIN_* (as compose.yml)" || bad "override has KC_BOOTSTRAP_ADMIN"
# (SECRET as a whole name part: KEYCLOAK_SECRETSPEC_PROFILE names the SecretSpec profile, no secret.)
SECRET_RE='\$\{[A-Z0-9_]*(PASSWORD|TOKEN)|\$\{([A-Z0-9]+_)*SECRET([_:}?-]|$)'
! grep -qE "$SECRET_RE" "$O" \
  && ok "compose.keycloak-spiffe.yml: no secret is interpolated" || bad "override interpolates a secret" "$(grep -nE "$SECRET_RE" "$O")"
grep -qx '      - OPENBAO_CACERT=${KEYCLOAK_OPENBAO_CACERT:-}' <<< "$OKC" \
  && ok "compose.keycloak-spiffe.yml: OPENBAO_CACERT is empty by default (vault.asyla.org is Let's Encrypt)" || bad "override OPENBAO_CACERT" "$(grep CACERT <<< "$OKC")"
grep -qx '    init: true' <<< "$OKC" && ok "compose.keycloak-spiffe.yml: keycloak has init: true" || bad "override init" "$OKC"
O_VOLS="$(awk '/^    volumes:$/ {f=1; next} f && /^    [^ ]/ {f=0} f && /^      - / {print}' <<< "$OKC")"
[ "$O_VOLS" = "      - workload-identity-agent-socket:/run/spire/agent/public:ro" ] \
  && ok "compose.keycloak-spiffe.yml: keycloak mounts the socket volume alone, read-only" || bad "override volumes" "[$O_VOLS]"
awk '/^volumes:$/ {v=1; next} v && /^[^ ]/ {v=0} v && /^  workload-identity-agent-socket:$/ {f=1; next} f && /^  [^ ]/ {f=0} f && /^    external: true$/ {e=1} END {exit !e}' "$O" \
  && ok "compose.keycloak-spiffe.yml: workload-identity-agent-socket is external (workload-identity's)" || bad "override volume not external"
sock_script="$(sed -nE 's/^SOCKET_VOLUME="(.*)"$/\1/p' "$SRC/identity-platform.sh")"
[ "$sock_script" = workload-identity-agent-socket ] \
  && ok "identity-platform.sh's SOCKET_VOLUME (ensure_volume's) is the override's volume" || bad "SOCKET_VOLUME" "[$sock_script]"
O_IMG="$(sed -nE 's/^    image: (.*)$/\1/p' <<< "$OKC")"
tag_script="$(sed -nE 's/^IDENTITY_PLATFORM_TAG="\$\{IDENTITY_PLATFORM_TAG_OVERRIDE:-([0-9a-f]{40}|deploy-[A-Za-z0-9_.-]+)\}"$/\1/p' "$SRC/identity-platform.sh")"
# Gitea keeps a pin of one of three forms (d04/apps/gitea/README.md, How a pinned image is kept): by
# digest, a deploy-... tag, or one of the fixed commits in gitea.sh's theOrg keep pattern.
keep_line="$(grep -E '^GITEA_THEORG_KEEP_PATTERN=' "$REPO/d04/apps/gitea/gitea.sh")"
kept_pin() {   # kept_pin NAME:TAG[@sha256:DIGEST]
  [[ $1 =~ :[A-Za-z0-9_.-]+@sha256:[0-9a-f]{64}$ || $1 =~ :deploy-[A-Za-z0-9_.-]+$ ]] && return 0
  [[ $1 =~ :([0-9a-f]{40})$ ]] && [[ $keep_line == *[\(\|]"${BASH_REMATCH[1]}"\|* ]]
}
D64="$(printf '0%.0s' {1..64})"
kept_pin "x:$(printf '1%.0s' {1..40})@sha256:$D64" && kept_pin x:deploy-1 && kept_pin x:2c9beed9b87b48d5fd24df784bcac3c18b112afa \
  && ! kept_pin "x:$(printf '1%.0s' {1..40})" && ! kept_pin x:2c9beed9 && ! kept_pin x:latest && ! kept_pin "x:main@sha256:0" \
  && ok "kept_pin: by digest, deploy-... or a fixed commit; no other tag" || bad "kept_pin"
# keycloak-spiffe's pin is its own (2c9beed9 since IDENTITY_PLATFORM_TAG moved to e2f17119, then cb177851: equal
# content, and a new digest needs keycloak_holder.py), and always by digest: SPIRE lists the image's id.
[[ $O_IMG =~ ^gitea\.asyla\.org/theorg/identity-platform-keycloak-spiffe:([0-9a-f]{40}|deploy-[A-Za-z0-9_.-]+)@sha256:[0-9a-f]{64}$ ]] \
  && [ -n "$tag_script" ] && kept_pin "theorg:$tag_script" \
  && ok "compose.keycloak-spiffe.yml: keycloak-spiffe pinned by tag and digest; the script's IDENTITY_PLATFORM_TAG default is a tag that Gitea keeps" \
  || bad "override image pin" "[$O_IMG] [$tag_script]"
grep -q 'IDENTITY_PLATFORM_TAG' <<< "$OKC" && bad "override image uses \${IDENTITY_PLATFORM_TAG}" || ok "compose.keycloak-spiffe.yml: the image names no \${IDENTITY_PLATFORM_TAG} (a hand pin cannot move it)"
# keycloak-configure's pin is its own too (theOrg #1031), in compose.yml and, for check-mail-off's
# image check, in the script: one text, a pin that Gitea keeps.
CONF_IMG="$(sed -nE 's/^    image: (.*identity-platform-keycloak-configure:.*)$/\1/p' "$SRC/compose.yml")"
[[ $CONF_IMG =~ ^gitea\.asyla\.org/theorg/identity-platform-keycloak-configure:[A-Za-z0-9_.-]+(@sha256:[0-9a-f]{64})?$ ]] \
  && kept_pin "$CONF_IMG" \
  && ok "compose.yml: keycloak-configure has its own pin (no \${IDENTITY_PLATFORM_TAG}), which Gitea keeps" \
  || bad "keycloak-configure image pin" "[$CONF_IMG]"
conf_script="$(sed -nE 's/^KEYCLOAK_CONFIGURE_IMAGE="(.*)"$/\1/p' "$SRC/identity-platform.sh")"
[ -n "$CONF_IMG" ] && [ "${conf_script/#\$REGISTRY/gitea.asyla.org}" = "$CONF_IMG" ] \
  && ok "identity-platform.sh's KEYCLOAK_CONFIGURE_IMAGE equals compose.yml's keycloak-configure image" \
  || bad "KEYCLOAK_CONFIGURE_IMAGE differs from compose.yml's" "[$conf_script] [$CONF_IMG]"
# Every compose call names both files, compose.yml first (COMPOSE_F); no call names compose.yml alone.
grep -qxF 'COMPOSE_F=(-f "$SCRIPT_DIR/compose.yml" -f "$SCRIPT_DIR/compose.keycloak-spiffe.yml")' "$SRC/identity-platform.sh" \
  && ! grep -vE '^[[:space:]]*#' "$SRC/identity-platform.sh" | grep -qE 'COMPOSE_FILE|docker compose -f ' \
  && ok "identity-platform.sh: every compose call takes COMPOSE_F (compose.yml, then the override)" \
  || bad "compose calls" "$(grep -nE 'COMPOSE_FILE|docker compose -f ' "$SRC/identity-platform.sh")"
# The real compose, when docker is here: no daemon is asked (config only), every value a stand-in.
if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  # Both files, as identity-platform.sh's COMPOSE_F names them on every compose call.
  dc() { env -u DOCKER_HOST -u DOCKER_CONTEXT -u COMPOSE_PROFILES -u COMPOSE_FILE -u LDAP_ADMIN_PASSWORD \
    -u KC_DB_PASSWORD -u POSTGRES_PASSWORD IDENTITY_PLATFORM_ROOT="$T/cfg-root" IDENTITY_PLATFORM_TAG=standin-tag \
    docker compose -f "$T/app/compose.yml" -f "$T/app/compose.keycloak-spiffe.yml" --project-directory "$T/app" "$@"; }
  cfg() { dc "$@" config --services 2>&1 | sort | tr '\n' ' '; }
  got="$(cfg)"
  [ "$got" = "keycloak-db " ] && ok "docker compose config (both files): keycloak-db is the only service without a profile" || bad "compose config default services" "[$got]"
  got="$(cfg --profile restored)"
  [ "$got" = "keycloak keycloak-db openldap " ] && ok "docker compose config (both files): restored adds keycloak and openldap only" || bad "compose config restored" "[$got]"
  # The merged keycloak: the override's image, its environment's names (no KC_DB_PASSWORD), init.
  got="$(dc --profile restored config --images keycloak 2>&1 | grep -v '^postgres:' | tr '\n' ' ')"
  want_img="$(sed -nE 's/^    image: (.*)$/\1/p' "$SRC/compose.keycloak-spiffe.yml")"
  [ -n "$want_img" ] && [ "$got" = "$want_img " ] \
    && ok "docker compose config (both files): keycloak's image is compose.keycloak-spiffe.yml's" || bad "merged keycloak image" "[$got] [$want_img]"
  got="$(dc --profile restored config --format json 2>/dev/null | python3 -I -c 'import json, sys
k = json.load(sys.stdin)["services"]["keycloak"]
print(" ".join(sorted(k.get("environment") or {})), k.get("init"))')"
  want="$(sed -E 's/^      - //; s/=.*//' <<< "$KC_ENV_NOPW"; printf '%s\n' OPENBAO_ADDR OPENBAO_SPIFFE_ROLE OPENBAO_CACERT KEYCLOAK_SECRETSPEC_PROFILE)"
  want="$(LC_ALL=C sort <<< "$want" | tr '\n' ' ')True"
  [ "$got" = "$want" ] \
    && ok "docker compose config (both files): keycloak's environment is compose.yml's without KC_DB_PASSWORD plus the 4 OpenBao names; init true" \
    || bad "merged keycloak environment" "[$got] [$want]"
else
  echo "skip docker compose config (no docker compose here)"
fi

# --- up: networks, idempotent, edge internal ---
reset_host
STUB_SET="$DB_NAME" run up; rc=$?
creates="$(grep -c '^docker network create' "$T/log")"
grep -qE '^docker network create .*--internal .*identity-platform-edge$' "$T/log"; edge_int=$?
grep -E '^docker network create .*identity-platform-net$' "$T/log" | grep -q -- '--internal'; net_int=$?
[ "$rc" -eq 0 ] && [ "$creates" -eq 2 ] && [ "$edge_int" -eq 0 ] && [ "$net_int" -ne 0 ] \
  && [ "$(cat "$T/net/identity-platform-edge")" = "$EDGE_OK" ] \
  && [ "$(cat "$T/net/identity-platform-net")" = "$NET_RAW" ] \
  && ok "up on a fresh host: creates both networks, edge with --internal, net without" \
  || bad "up creates networks" "rc=$rc creates=$creates; $OUT; $(cat "$T/log")"
STUB_SET="$DB_NAME" run up; rc=$?
[ "$rc" -eq 0 ] && ! grep -q '^docker network create' "$T/log" \
  && ok "up again: both networks exist, nothing created (idempotent)" || bad "up idempotent" "rc=$rc; $(cat "$T/log")"
echo "bridge false 10.213.5.0/29 10.213.5.1 10.213.5.4/30" > "$T/net/identity-platform-edge"
STUB_SET="$DB_NAME" run up; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'identity-platform-edge is "bridge false' && ! grep -qE ' up |network (create|rm)' "$T/log" \
  && ok "up with an edge network that is not internal: refused, nothing changed or started" || bad "edge not internal" "rc=$rc; $OUT; $(cat "$T/log")"
echo "$EDGE_OK fd00:5::/64 fd00:5::1 -" > "$T/net/identity-platform-edge"
STUB_SET="$DB_NAME" run up; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'identity-platform-edge is ' && ! grep -qE ' up |network (create|rm)' "$T/log" \
  && ok "up with an extra IPAM entry on edge: refused" || bad "edge extra IPAM" "rc=$rc; $OUT"
# identity-platform-net drift: each refused, nothing changed or started, and verify fails too.
while IFS='|' read -r label state; do
  reset_host
  echo "$EDGE_OK" > "$T/net/identity-platform-edge"
  echo "$state" > "$T/net/identity-platform-net"
  STUB_SET="$DB_NAME" run up; rc=$?
  [ "$rc" -ne 0 ] && echo "$OUT" | grep -q "identity-platform-net is \"$state\"" && ! grep -qE ' up |network (create|rm)' "$T/log" \
    && ok "up with identity-platform-net $label: refused, nothing changed or started" || bad "net $label" "rc=$rc; $OUT; $(cat "$T/log")"
  STUB_DB_RUNNING=1 run verify; rc=$?
  [ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'ERROR\] network identity-platform-net is' \
    && ok "verify with identity-platform-net $label: fails" || bad "verify net $label" "rc=$rc; $OUT"
done <<EOF
with another gateway|bridge false 10.213.5.64/26 10.213.5.66 -
with an extra IPAM entry|$NET_OK fd00:5::/64 fd00:5::1 -
with an ip-range|bridge false 10.213.5.64/26 10.213.5.65 10.213.5.96/27
with another subnet|bridge false 10.213.6.64/26 10.213.6.65 -
internal|bridge true 10.213.5.64/26 10.213.5.65 -
EOF

# --- up: keycloak-db alone ---
reset_host
STUB_SET="$DB_NAME" run up; rc=$?
starts="$(grep -E '^docker compose .* (up|run|start|create)( |$)' "$T/log" | sed -E 's/^docker compose -f compose.yml -f compose.keycloak-spiffe.yml //')"
[ "$rc" -eq 0 ] && [ "$starts" = "up -d --no-deps --wait --wait-timeout 120 keycloak-db" ] \
  && ok "up starts keycloak-db alone (--no-deps), waiting until healthy" || bad "up start calls" "rc=$rc; [$starts]"
! grep -E '^docker compose .* (up|run|start)( |$)' "$T/log" | grep -qE 'openldap|keycloak( |$)|keycloak-(backup|configure)|--profile' \
  && ok "up never starts openldap, keycloak or an ops one-shot" || bad "up started more" "$(cat "$T/log")"
! grep -E '^docker compose ' "$T/log" | grep -vq -- '^docker compose -f compose.yml -f compose.keycloak-spiffe.yml ' \
  && ok "up: every compose call names compose.yml, then compose.keycloak-spiffe.yml" || bad "up compose files" "$(grep '^docker compose' "$T/log")"
! grep -q '^docker volume ' "$T/log" && [ ! -e "$T/net/volume.workload-identity-agent-socket" ] \
  && ok "up before cutover-done (M1): no socket volume call (keycloak does not start)" || bad "M1 up volume" "$(grep '^docker volume' "$T/log")"
! grep -q '^SET ' "$T/log" \
  && ok "up sets no POSTGRES_PASSWORD or other secret name, even with IDP_KEYCLOAK_DB_PASSWORD set by hand (#1891)" || bad "up secret names" "$(grep '^SET' "$T/log")"
kc_chk="$(grep -nF ':/d:ro ' "$T/log" | grep -F PG_VERSION | head -1 | cut -d: -f1)"
kc_up="$(grep -nE '^docker compose .* up ' "$T/log" | head -1 | cut -d: -f1)"
[ -n "$kc_chk" ] && [ -n "$kc_up" ] && [ "$kc_chk" -lt "$kc_up" ] && grep -F PG_VERSION "$T/log" | grep -qF ' --network none ' \
  && ok "up checks keycloak-db's dir for PG_VERSION (no network) before keycloak-db starts (#1891)" || bad "up PG_VERSION check" "[$kc_chk] [$kc_up]; $(grep -F ':/d:ro' "$T/log")"
unset kc_chk kc_up
STUB_SET="$DB_NAME IDP_LDAP_ADMIN_PASSWORD IDP_DEPLOY_DEX_CLIENT_SECRET" run up; rc=$?
[ "$rc" -eq 0 ] && ! grep -q '^SET ' "$T/log" \
  && ok "up before cutover-done ignores the keycloak-db and LDAP values when sent; never exports POSTGRES_PASSWORD, PGPASSWORD or VAULT_DEX_CLIENT_SECRET" \
  || bad "optional mapping" "rc=$rc; $(grep '^SET' "$T/log")"
[ ! -e "$ROOT/openldap-data" ] && [ ! -e "$ROOT/openldap-config" ] && [ -d "$ROOT/keycloak-db" ] \
  && ok "up creates keycloak-db's dir, never openldap-data or openldap-config" || bad "up dirs" "$(ls "$ROOT")"
cmp -s "$SRC/theorg-v2-root.crt" "$ROOT/ca/root_ca.crt" && echo "$OUT" | grep -q 'theOrg-v2 Root CA, SHA-256 CD:39' \
  && ok "up places theOrg's root CA at ca/root_ca.crt, fingerprint checked" || bad "CA placed" "$OUT"
echo "$OUT" | grep -q "^\[ERROR\]\|password\|stand-in" && bad "up output names a value or an error" "$OUT" || ok "up output names no value"

# --- up on keycloak-db's dir without PG_VERSION: refused before keycloak-db starts (#1891) ---
# empty: init-db's (run init-db); other: a half-done initialisation; fail: the check itself failed.
reset_host
while IFS='|' read -r st want; do
  STUB_KCDB_STATE="$st" run up; rc=$?
  [ "$rc" -eq 1 ] && echo "$OUT" | grep -qF "$want" && echo "$OUT" | grep -q 'nothing started' \
    && ! grep -qE '^docker compose .* up ' "$T/log" && ! grep -q '^SET ' "$T/log" \
    && ok "up with keycloak-db's dir $st: refused (exit 1), nothing started" || bad "up kcdb $st" "rc=$rc; $OUT; $(grep '^docker compose' "$T/log")"
done <<EOF
empty|has no PG_VERSION (empty volume: run init-db
other|has no PG_VERSION but is not empty
unreadable|keycloak-db could not be listed
fail|could not check $ROOT/keycloak-db for PG_VERSION
EOF
# kc_db_state's own check (STUB_KCDB_STATE=real: the script's sh -c, run here on the host dir): a dir
# ls cannot list is unreadable, never empty; lost+found alone is empty; a stray file is other.
if [ "$(id -u)" -ne 0 ]; then
  while IFS='|' read -r how want; do
    reset_host; mkdir -p "$ROOT/keycloak-db"
    case "$how" in
      unlistable) chmod 000 "$ROOT/keycloak-db" ;;
      lost+found) mkdir "$ROOT/keycloak-db/lost+found" ;;
      stray-file) : > "$ROOT/keycloak-db/stray" ;;
    esac
    STUB_KCDB_STATE=real run up; rc=$?
    chmod 700 "$ROOT/keycloak-db"
    [ "$rc" -eq 1 ] && echo "$OUT" | grep -qF "$want" && ! grep -qE '^docker compose .* up ' "$T/log" \
      && ok "kc_db_state's own check, keycloak-db/ $how: up refused (exit 1) with \"$want\"" \
      || bad "kc_db_state real $how" "rc=$rc; $OUT"
  done <<EOF
unlistable|keycloak-db could not be listed
lost+found|has no PG_VERSION (empty volume: run init-db
stray-file|has no PG_VERSION but is not empty
EOF
  reset_host
else
  echo "skip kc_db_state's own unreadable check: running as root (chmod 000 does not stop root)"
fi
run no-such-switch; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'unknown switch: no-such-switch' && echo "$OUT" | grep -q 'Usage:' && [ ! -s "$T/log" ] \
  && ok "an unknown switch: usage, exit $rc, no docker call" || bad "unknown switch" "rc=$rc; $OUT"
run; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'Usage:' && ok "no switch: usage" || bad "no switch" "rc=$rc; $OUT"

# --- replica (a host not named d05): an empty keycloak-db initialised with a throwaway, keycloak-db alone ---
# db_init: the start with compose.keycloak-db-init.yml and POSTGRES_PASSWORD in that call's
# environment alone, the recreate without it, then up's own start.
reset_host
rm -rf "$T/upenvs"
STUB_HOST=test01 STUB_KCDB_STATE=empty STUB_DB_RUNNING=1 STUB_UP_ENVS="$T/upenvs" STUB_PW_FILE="$T/pw1" run up; rc=$?
starts="$(grep -E '^docker compose .* (up|run|start|create)( |$)' "$T/log" | sed -E 's/^docker compose -f compose.yml -f compose.keycloak-spiffe.yml //')"
[ "$rc" -eq 0 ] && [ "$starts" = "-f compose.keycloak-db-init.yml up -d --no-deps --force-recreate --wait --wait-timeout 120 keycloak-db
up -d --no-deps --force-recreate --wait --wait-timeout 120 keycloak-db
up -d --no-deps --wait --wait-timeout 120 keycloak-db" ] \
  && echo "$OUT" | grep -q 'Replica of d05 (test01): keycloak-db initialised with a throwaway' \
  && ok "up on a replica, keycloak-db empty: the init start (init file, --force-recreate), the recreate, then up's start; keycloak-db alone" \
  || bad "replica up" "rc=$rc; $OUT; [$starts]"
[ "$(cat "$T/net/identity-platform-net")" = "$NET_RAW" ] && [ "$(cat "$T/net/identity-platform-edge")" = "$EDGE_OK" ] \
  && cmp -s "$SRC/theorg-v2-root.crt" "$ROOT/ca/root_ca.crt" \
  && ok "up on a replica: both networks made, the root CA placed" || bad "replica networks and CA" "$(ls "$T/net")"
[ "$(grep -c '^SET ' "$T/log")" -eq 1 ] && grep -q '^SET POSTGRES_PASSWORD' "$T/log" \
  && grep -qx POSTGRES_PASSWORD "$T/upenvs/1" 2>/dev/null && ! grep -q POSTGRES_PASSWORD "$T/upenvs/2" "$T/upenvs/3" 2>/dev/null \
  && [ -e "$T/upenvs/3" ] && [ ! -e "$T/upenvs/4" ] && ! grep -qE 'LDAP_ADMIN_PASSWORD|VAULT_DEX_CLIENT_SECRET' "$T/upenvs"/* \
  && ok "up on a replica: POSTGRES_PASSWORD in the init start's environment alone, no LDAP or Dex name" \
  || bad "replica secret names" "$(grep '^SET' "$T/log"); $(grep -l POSTGRES_PASSWORD "$T/upenvs"/* 2>/dev/null)"
pw1="$(cat "$T/pw1" 2>/dev/null)"
STUB_HOST=test01 STUB_KCDB_STATE=empty STUB_DB_RUNNING=1 STUB_PW_FILE="$T/pw2" STUB_SET="$DB_NAME IDP_LDAP_ADMIN_PASSWORD" run up; rc=$?
pw2="$(cat "$T/pw2" 2>/dev/null)"
[ "$rc" -eq 0 ] && [ "${#pw1}" -eq 48 ] && [ "${#pw2}" -eq 48 ] && [ "$pw1" != "$pw2" ] && [ "$pw2" != stand-in ] \
  && ! grep -qE '^SET LDAP_ADMIN_PASSWORD' "$T/log" \
  && ok "replica password: 48 hex characters, new each run, never the IDP_* value even when one is set" \
  || bad "replica password" "rc=$rc; lengths ${#pw1} ${#pw2}; same=$([ "$pw1" = "$pw2" ] && echo yes || echo no)"
leak=no
for pw in "$pw1" "$pw2"; do
  { [ -z "$pw" ] || grep -rqF -- "$pw" "$T/dl" "$T/app" "$T/home" || grep -qF -- "$pw" <<< "$OUT"; } && leak=yes
done
[ "$leak" = no ] && ok "the replica passwords are in no file and not in the output" || bad "the replica password is in a file or the output"
rm -rf "$T/pw1" "$T/pw2" "$T/upenvs"; unset pw pw1 pw2 leak
STUB_HOST=test01 run up; rc=$?
starts="$(grep -E '^docker compose .* (up|run|start|create)( |$)' "$T/log" | sed -E 's/^docker compose -f compose.yml -f compose.keycloak-spiffe.yml //')"
[ "$rc" -eq 0 ] && [ "$starts" = "up -d --no-deps --wait --wait-timeout 120 keycloak-db" ] && ! grep -q '^SET ' "$T/log" \
  && ! echo "$OUT" | grep -q throwaway \
  && ok "up on a replica, keycloak-db initialised: up's start alone, no throwaway, no secret name" || bad "replica up initialised" "rc=$rc; $OUT; [$starts]"
STUB_HOST=test01 run start-keycloak; rc=$?
[ "$rc" -eq 3 ] && echo "$OUT" | grep -q 'start-keycloak: refused: not on a replica (test01)' && [ ! -s "$T/log" ] \
  && ok "start-keycloak on a replica: refused" || bad "replica start-keycloak" "rc=$rc; $OUT"

# --- images (build_host.py's replica guard): pull missing through the helper, names alone on stdout ---
: > "$T/log"
IMGS="$(env "$PULL_NAME=stand-in" HOME="$T/home" PATH="$T/bin:$PATH" STUB_LOG="$T/log" STUB_NET="$T/net" STUB_HOST=test01 \
  STUB_MISSING=1 bash "$T/app/identity-platform.sh" images 2>/dev/null)"; rc=$?
[ "$rc" -eq 0 ] && [ "$IMGS" = "postgres:16@sha256:aa" ] && grep -q HELPER_OK "$T/log" \
  && grep -q '^docker compose -f compose.yml -f compose.keycloak-spiffe.yml --profile ops --profile restored pull$' "$T/log" \
  && ok "images: pulls the missing ones through the helper, prints keycloak-db's image alone" || bad "images" "rc=$rc; [$IMGS]; $(cat "$T/log")"
STUB_HOST=test01 STUB_MISSING=1 run images; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q "$PULL_NAME is not in" && ! grep -q ' pull' "$T/log" \
  && ok "images with an image missing and no pull token: fails" || bad "images no token" "rc=$rc; $OUT"
grep -qE '^[[:space:]]+([a-z_|-]+\|)?images(\|[a-z_|-]+)?\)' "$SRC/identity-platform.sh" \
  && ok "build_host.py's app_has finds the images switch" || bad "images switch not found by app_has's pattern"

# --- the M5 switches refuse (the gate's every case: below, after unpack-bundle) ---
for sw in start-openldap start-keycloak configure; do
  # Each refuses its values' names in the environment first (below): run them without.
  run "$sw"; rc=$?
  [ "$rc" -eq 3 ] && echo "$OUT" | grep -q "$sw: refused: cutover marker missing" && [ ! -s "$T/log" ] \
    && ok "$sw with no cutover marker: refused by the gate (3), no docker call" || bad "$sw refusal" "rc=$rc; $OUT; $(cat "$T/log")"
done
STUB_SET="$DB_NAME IDP_LDAP_ADMIN_PASSWORD" run restore; rc=$?
[ "$rc" -eq 1 ] && echo "$OUT" | grep -qF "restore: refused: the M5 restores are restore-openldap then restore-keycloak" \
  && [ ! -s "$T/log" ] && ok "restore: refused (1), pointing at restore-openldap and restore-keycloak, no docker call" || bad "restore refusal" "rc=$rc; $OUT; $(cat "$T/log")"
# build_host.py reads exit 3 from a restore as "skipped, data present": the refusal must not be 3.
run restore; rc=$?
[ "$rc" -ne 3 ] && ok "restore's refusal is not build_host.py's skip status (3)" || bad "restore exit 3"

# --- a CA copy with another fingerprint is refused ---
reset_host
cp "$T/app/theorg-v2-root.crt" "$T/root.keep"
{ echo "-----BEGIN CERTIFICATE-----"; printf 'not theOrg root, a stand-in' | base64; echo "-----END CERTIFICATE-----"; } > "$T/app/theorg-v2-root.crt"
STUB_SET="$DB_NAME" run up; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'does not hold one certificate with SHA-256' && [ ! -e "$ROOT/ca/root_ca.crt" ] \
  && ! grep -q ' up ' "$T/log" \
  && ok "up with a root CA copy of another fingerprint: refused, nothing placed, keycloak-db not started" || bad "CA mismatch" "rc=$rc; $OUT"
cat "$T/root.keep" "$T/root.keep" > "$T/app/theorg-v2-root.crt"
STUB_SET="$DB_NAME" run up; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'does not hold one certificate' \
  && ok "up with two certificates in the root CA copy: refused" || bad "CA two certs" "rc=$rc; $OUT"
cp "$T/root.keep" "$T/app/theorg-v2-root.crt"
# A placed copy that someone changed is replaced by the checked one.
STUB_SET="$DB_NAME" run up >/dev/null; echo "changed" > "$ROOT/ca/root_ca.crt"
STUB_SET="$DB_NAME" run up; rc=$?
[ "$rc" -eq 0 ] && cmp -s "$SRC/theorg-v2-root.crt" "$ROOT/ca/root_ca.crt" \
  && ok "up replaces a changed ca/root_ca.crt with the checked copy" || bad "CA replaced" "rc=$rc; $OUT"

# --- the openldap leaf: reported, not fatal ---
reset_host
STUB_SET="$DB_NAME" run up; rc=$?
[ "$rc" -eq 0 ] && echo "$OUT" | grep -q 'WARN\] openldap leaf: .*openldap-tls is missing' && [ ! -e "$ROOT/openldap-tls" ] \
  && ok "up with no openldap-tls: the missing leaf is reported, up passes, the dir is not created" || bad "leaf missing" "rc=$rc; $OUT"
mkdir -p "$ROOT/openldap-tls"
{ echo "-----BEGIN CERTIFICATE-----"; printf 'stand-in leaf' | base64; echo "-----END CERTIFICATE-----"; } > "$ROOT/openldap-tls/ldap.crt"
cp "$SRC/theorg-v2-root.crt" "$ROOT/openldap-tls/ca.crt"
STUB_SET="$DB_NAME" run up; rc=$?
[ "$rc" -eq 0 ] && echo "$OUT" | grep -q 'ldap.key is missing' && echo "$OUT" | grep -q 'ldap.crt holds 1 certificate' \
  && echo "$OUT" | grep -q 'ca.crt present' \
  && ok "up with a partial leaf: no key and no intermediate reported, up passes" || bad "leaf partial" "rc=$rc; $OUT"

# --- verify ---
reset_host
STUB_SET="$DB_NAME" run up >/dev/null
STUB_DB_RUNNING=1 run verify; rc=$?
[ "$rc" -eq 0 ] && echo "$OUT" | grep -q 'keycloak-db healthy' && echo "$OUT" | grep -q 'identity-platform-edge OK (internal)' \
  && echo "$OUT" | grep -q 'WARN\] openldap leaf' \
  && ok "verify after up: networks, CA, keycloak-db healthy pass; the leaf is reported only" || bad "verify" "rc=$rc; $OUT"
run verify; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'keycloak-db: not running' && ok "verify with keycloak-db not running: fails" || bad "verify db down" "rc=$rc; $OUT"
! echo "$OUT" | grep -q 'Usage:' && ok "a switch that fails (verify) prints no usage" || bad "usage after a failed switch" "$OUT"
STUB_DB_RUNNING=1 STUB_DB_HEALTH=starting run verify; rc=$?
[ "$rc" -ne 0 ] && ok "verify with keycloak-db not yet healthy: fails" || bad "verify db starting" "rc=$rc"

# --- down: keycloak-db only, nothing removed ---
run down; rc=$?
calls="$(grep -v '^TAG ' "$T/log" | sed -E 's/^docker compose -f compose.yml -f compose.keycloak-spiffe.yml //')"
[ "$rc" -eq 0 ] && [ "$calls" = "stop keycloak-db" ] && [ -d "$ROOT/keycloak-db" ] \
  && ok "down: stops keycloak-db alone; no down, rm, volume or network call" || bad "down" "rc=$rc; [$calls]"

# --- pulls ---
STUB_SET="$PULL_NAME" run pull; rc=$?
[ "$rc" -eq 0 ] && grep -q '^docker compose -f compose.yml -f compose.keycloak-spiffe.yml --profile ops --profile restored pull$' "$T/log" \
  && grep -q 'PULLCFG {"credHelpers":{"gitea.asyla.org":"identity-platform-env"}}' "$T/log" && grep -q HELPER_OK "$T/log" \
  && ok "pull: all six images, through the credential helper under a throwaway DOCKER_CONFIG" || bad "pull" "rc=$rc; $(cat "$T/log")"
run pull; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q "$PULL_NAME is not in" && ! grep -q ' pull' "$T/log" \
  && ok "pull without the pull token: refused" || bad "pull no token" "rc=$rc; $OUT"
reset_host
STUB_MISSING=1 STUB_SET="$DB_NAME" run up; rc=$?
[ "$rc" -ne 0 ] && ! grep -q ' up ' "$T/log" && ok "up with an image missing and no pull token: fails before keycloak-db" || bad "up missing image" "rc=$rc"
STUB_MISSING=1 STUB_SET="$DB_NAME $PULL_NAME" run up; rc=$?
[ "$rc" -eq 0 ] && grep -q HELPER_OK "$T/log" && ok "up with an image missing: pulls it through the helper, then starts" || bad "up pulls missing" "rc=$rc; $OUT"
tags="$(awk '/^TAG / {print $2}' "$T/log" | sort -u)"
[ "$tags" = "cb177851f7f7fab9957650f732655fa883970b40" ] \
  && ok "theOrg's images are pinned to merged main cb177851's full sha in every compose call" || bad "tag pin" "[$tags]"
# The cutover bundle stays at 2c9beed9 (d05's cutover is done; one of the fixed commits that Gitea keeps).
cut_commit="$(sed -nE 's/^CUTOVER_BUNDLE_COMMIT="([0-9a-f]{40})"$/\1/p' "$SRC/identity-platform.sh")"
[ "$cut_commit" = "2c9beed9b87b48d5fd24df784bcac3c18b112afa" ] \
  && ok "the cutover-bundle image is pinned to merged main 2c9beed9's full sha" || bad "cutover pin" "[$cut_commit]"
# KEYCLOAK_MAIL=on (operator yes; asyla #657, theOrg #1097): exactly one non-comment line names it,
# `- KEYCLOAK_MAIL=on` under keycloak-configure in compose.yml (theOrg's accepted on | off); none in
# identity-platform.sh, so no other service or compose call passes it.
mail_lines="$(grep -vE '^[[:space:]]*#' "$SRC/compose.yml" | grep -F KEYCLOAK_MAIL || true)"
mail_svc="$(awk '/^  [A-Za-z0-9_-]+:[[:space:]]*$/ {svc=$1} /^[[:space:]]*#/ {next} /KEYCLOAK_MAIL/ {print svc}' "$SRC/compose.yml")"
[ "$mail_lines" = "      - KEYCLOAK_MAIL=on" ] && [ "$mail_svc" = "keycloak-configure:" ] \
  && ok "compose.yml has exactly one non-comment KEYCLOAK_MAIL line, '- KEYCLOAK_MAIL=on', under keycloak-configure" || bad "KEYCLOAK_MAIL in compose.yml" "[$mail_lines] in [$mail_svc]"
sh_mail="$(grep -vE '^[[:space:]]*#' "$SRC/identity-platform.sh" | grep -F KEYCLOAK_MAIL || true)"
[ -z "$sh_mail" ] \
  && ok "KEYCLOAK_MAIL is on no non-comment line of identity-platform.sh" || bad "KEYCLOAK_MAIL in identity-platform.sh" "[$sh_mail]"

# The credential helper: read-only, and it never takes a value with unexpected characters.
H="$SRC/docker-credential-identity-platform-env"
for v in store erase list; do
  "$H" "$v" </dev/null >/dev/null 2>&1 && bad "helper $v accepted" || ok "helper refuses $v"
done
printf 'gitea.asyla.org' | env -u "$PULL_NAME" "$H" get >/dev/null 2>&1 && bad "helper get with no token passed" || ok "helper get with no token: refused"
out="$(printf 'gitea.asyla.org' | env "$PULL_NAME=stand-in" "$H" get 2>/dev/null)"
grep -q '"Username":"theorg-registry"' <<< "$out" && ok "helper get hands Docker the token from its environment" || bad "helper get" "[$out]"

# --- the openldap leaf ---
# A plain stand-in word made at run time, unlike any real value.
LEAF_VAL="stand-in-value-$$"
# leaf_run SWITCH...: as run, with $LEAF_VAL as one line on the script's stdin (LEAF_BASH_X=1 runs it
# under bash -x; LEAF_STDIN, when set,
# is written instead, as is: LEAF_STDIN= gives an empty stdin). LEAF_IN_ENV=1 also puts
# LDAP_PROVISIONER_PASSWORD=$LEAF_VAL in its environment, LEAF_IN_ENV=empty puts it there empty.
# LEAF_DB_WAIT_S sets IDENTITY_PLATFORM_DB_WAIT_S (default 120).
leaf_run() {
  local rc envset=()
  case "${LEAF_IN_ENV:-}" in
    1) envset=("LDAP_PROVISIONER_PASSWORD=$LEAF_VAL") ;;
    empty) envset=("LDAP_PROVISIONER_PASSWORD=") ;;
  esac
  : > "$T/log"
  # shellcheck disable=SC2086  # LEAF_EXTRA is NAME=value words
  OUT="$(leaf_stdin | env ${envset[@]+"${envset[@]}"} ${LEAF_EXTRA:-} HOME="$T/home" PATH="$T/bin:$PATH" STUB_LOG="$T/log" \
    STUB_NET="$T/net" STUB_HOST="${STUB_HOST:-d05}" IDENTITY_PLATFORM_DB_WAIT_S="${LEAF_DB_WAIT_S:-120}" \
    IDENTITY_PLATFORM_SYSTEMD_DIR="$T/systemd" bash ${LEAF_BASH_X:+-x} ${LEAF_BASH_A:+-a} "$T/app/identity-platform.sh" "$@" 2>&1)"
  rc=$?
  return "$rc"
}
# envleak_set MARKER: the next run's docker calls each record whether MARKER is in their environment
# (STUB_ENVLEAK=$T/envleak, in LEAF_EXTRA); envleak_ok: a line in $T/envleak for every docker call,
# each with the marker in none of that call's environment.
envleak_set() { rm -f "$T/envleak"; printf '%s' "$1" > "$T/envleak.mark"; }
envleak_ok() {
  [ -s "$T/envleak" ] && [ "$(grep -c . "$T/envleak")" -eq "$(grep -c '^docker ' "$T/log")" ] && ! grep -qv '^0 docker ' "$T/envleak"
}
leaf_stdin() { if [ -n "${LEAF_STDIN+x}" ]; then printf '%s' "$LEAF_STDIN"; else printf '%s\n' "$LEAF_VAL"; fi; }
# tty_run SWITCH...: as leaf_run with no value anywhere, stdin a terminal (a pty python3 opens).
tty_run() {
  local rc
  : > "$T/log"
  OUT="$(python3 -c 'import os, subprocess, sys; m, s = os.openpty(); sys.exit(subprocess.call(sys.argv[1:], stdin=s))' \
    env HOME="$T/home" PATH="$T/bin:$PATH" STUB_LOG="$T/log" STUB_NET="$T/net" STUB_HOST=d05 \
    IDENTITY_PLATFORM_SYSTEMD_DIR="$T/systemd" bash "$T/app/identity-platform.sh" "$@" 2>&1)"
  rc=$?
  return "$rc"
}
no_value() {   # the value in no output, docker argv, leaf argv or file under the host's dirs
  ! grep -qF -- "$LEAF_VAL" <<< "$OUT" && ! grep -qF -- "$LEAF_VAL" "$T/log" \
    && ! grep -rqF -- "$LEAF_VAL" "$T/dl" "$T/systemd" "$T/home"
}
refused3() {   # refused3 WHAT PATTERN: exit 3, PATTERN in the output, no docker or openldap-leaf.sh call, no status file
  [ "$rc" -eq 3 ] && echo "$OUT" | grep -q -- "$2" && [ ! -s "$T/log" ] && [ ! -e "$ROOT/leaf-status.json" ] \
    && [ ! -e "$ROOT/openldap-tls" ] && no_value \
    && ok "leaf-issue $1: refused (3), no docker or openldap-leaf.sh call, no status file" \
    || bad "leaf-issue $1" "rc=$rc; $OUT; $(cat "$T/log")"
}

# leaf-issue's refusals, each before any docker or openldap-leaf.sh call and without a status write.
reset_host
LEAF_IN_ENV=1 leaf_run leaf-issue; rc=$?
refused3 "with LDAP_PROVISIONER_PASSWORD in its environment" 'LDAP_PROVISIONER_PASSWORD is set in the environment'
reset_host
LEAF_IN_ENV=empty leaf_run leaf-issue; rc=$?
refused3 "with LDAP_PROVISIONER_PASSWORD set but empty" 'LDAP_PROVISIONER_PASSWORD is set in the environment'
reset_host
tty_run leaf-issue; rc=$?
refused3 "with a terminal on stdin" 'stdin is a terminal'
reset_host
LEAF_STDIN= leaf_run leaf-issue; rc=$?
refused3 "with an empty stdin" 'no provisioner password read on stdin'
reset_host
LEAF_STDIN=$'\n' leaf_run leaf-issue; rc=$?
refused3 "with an empty line on stdin" 'no provisioner password read on stdin'
for order in "up leaf-issue" "leaf-issue up" "leaf-issue leaf-schedule-install" "leaf-renew leaf-issue" "leaf-issue leaf-issue"; do
  reset_host
  # shellcheck disable=SC2086
  LEAF_EXTRA="$DB_NAME=stand-in" leaf_run $order; rc=$?
  refused3 "combined ($order)" 'leaf-issue: refused: run it alone'
done

# leaf-issue: networks, CA and openldap-tls, then openldap-leaf.sh issue, which alone gets the line
# on its stdin (never in its environment).
reset_host
LEAF_EXTRA="STUB_LEAF_PW_FILE=$T/leafpw" leaf_run leaf-issue; rc=$?
got="$(cat "$T/leafpw" 2>/dev/null)"; rm -f "$T/leafpw"
[ "$rc" -eq 0 ] && grep -qx 'LEAF issue pw=' "$T/log" && [ "$got" = "$LEAF_VAL" ] && [ -d "$ROOT/openldap-tls" ] \
  && cmp -s "$SRC/theorg-v2-root.crt" "$ROOT/ca/root_ca.crt" && [ -f "$T/net/identity-platform-net" ] \
  && ok "leaf-issue: networks, root CA and openldap-tls in place, then openldap-leaf.sh issue reads the value on stdin, not in its environment" \
  || bad "leaf-issue" "rc=$rc; same=$([ "$got" = "$LEAF_VAL" ] && echo yes || echo no); $OUT; $(cat "$T/log")"
! grep -q '^ENVPW' "$T/log" && ok "leaf-issue: no docker call of identity-platform.sh's own has the name in its environment" \
  || bad "leaf-issue docker env" "$(grep '^ENVPW' "$T/log")"
no_value && ok "leaf-issue: the value is in no output, argv or file" || bad "leaf-issue leaks the value"
[ ! -e "$ROOT/openldap-data" ] && [ ! -e "$ROOT/openldap-config" ] \
  && ok "leaf-issue never creates openldap-data or openldap-config" || bad "leaf-issue dirs" "$(ls "$ROOT")"
# openldap-leaf.sh's exit is kept (3: refused, e.g. a valid leaf on disk).
LEAF_EXTRA="STUB_LEAF_RC=3" leaf_run leaf-issue; rc=$?
[ "$rc" -eq 3 ] && ok "leaf-issue keeps openldap-leaf.sh's exit status (3)" || bad "leaf-issue exit" "rc=$rc; $OUT"
# On a replica: refused, nothing called.
reset_host
STUB_HOST=test01 leaf_run leaf-issue; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'leaf-issue: not on a replica' && [ ! -s "$T/log" ] && no_value \
  && ok "leaf-issue on a replica: refused, no call" || bad "replica leaf-issue" "rc=$rc; $OUT"

# The real openldap-leaf.sh (the README's copy) under leaf-issue: the value reaches docker run -i on
# its stdin alone (no -e), never in an environment, an argv or the output.
reset_host
cp "$SRC/openldap-leaf.sh" "$T/app/openldap-leaf.sh"
LEAF_EXTRA="STUB_RUN_PW_FILE=$T/runpw" leaf_run leaf-issue; rc=$?
got="$(cat "$T/runpw" 2>/dev/null)"; rm -f "$T/runpw"
runline="$(grep -E '^docker run --rm --network identity-platform-net ' "$T/log")"
[ "$rc" -eq 0 ] && grep -qE ' -i smallstep/step-cli[:@]' <<< "$runline" && ! grep -qE ' -e ' <<< "$runline" \
  && ! grep -qF -- '-e LDAP_PROVISIONER_PASSWORD' "$T/log" && grep -qx 'RUNENV ' "$T/log" && ! grep -q '^ENVPW' "$T/log" \
  && [ "$got" = "$LEAF_VAL" ] && echo "$OUT" | grep -q 'openldap is not running' \
  && ok "real openldap-leaf.sh issue: docker run -i, no -e, the name unset; the value on the container's stdin alone" \
  || bad "real leaf issue" "rc=$rc; same=$([ "$got" = "$LEAF_VAL" ] && echo yes || echo no); $OUT; $(cut -c1-200 "$T/log")"
no_value && ok "real openldap-leaf.sh issue: the value is in no output, argv or file" || bad "real leaf issue leaks the value"
cp "$T/leaf-stub.sh" "$T/app/openldap-leaf.sh"

# up never issues and never hands the value on, even when it is set in its environment.
reset_host
LEAF_IN_ENV=1 LEAF_STDIN= LEAF_EXTRA="$DB_NAME=stand-in" leaf_run up; rc=$?
[ "$rc" -eq 0 ] && ! grep -q '^LEAF ' "$T/log" && ! grep -q '^ENVPW' "$T/log" && [ ! -e "$ROOT/openldap-tls" ] \
  && echo "$OUT" | grep -q 'WARN\] openldap leaf: .*missing (.*leaf-issue' && no_value \
  && ok "up with LDAP_PROVISIONER_PASSWORD set: no issue, no openldap-tls, the name in no child's environment, up passes" \
  || bad "up issues" "rc=$rc; $OUT; $(cat "$T/log")"
! grep -qE '(^|[^a-z-])(issue|renew)\b' <(sed -n '/^do_up()/,/^}/p' "$SRC/identity-platform.sh") \
  && ok "do_up names no issue or renew" || bad "do_up mentions issue/renew"

# leaf-renew: no secret, openldap-leaf.sh renew; refused when the value is set, and on a replica.
reset_host
run leaf-renew; rc=$?
[ "$rc" -eq 0 ] && grep -qx 'LEAF renew pw=' "$T/log" && ok "leaf-renew: openldap-leaf.sh renew without any value" || bad "leaf-renew" "rc=$rc; $OUT; $(cat "$T/log")"
LEAF_IN_ENV=1 LEAF_STDIN= leaf_run leaf-renew; rc=$?
[ "$rc" -eq 3 ] && ! grep -q '^LEAF ' "$T/log" && echo "$OUT" | grep -q 'needs no provisioner password' \
  && ok "leaf-renew with LDAP_PROVISIONER_PASSWORD set: refused (3), not run" || bad "leaf-renew with value" "rc=$rc; $OUT"
STUB_HOST=test01 run leaf-renew; rc=$?
[ "$rc" -ne 0 ] && [ ! -s "$T/log" ] && ok "leaf-renew on a replica: refused" || bad "replica leaf-renew" "rc=$rc; $OUT"

# The schedule: never installed by up; leaf-schedule-install only, after a leaf exists.
reset_host
STUB_SET="$DB_NAME" run up; rc=$?
[ "$rc" -eq 0 ] && ! grep -qE '^(sudo|systemctl) ' "$T/log" && [ -z "$(ls -A "$T/systemd")" ] \
  && ok "up installs no schedule (no sudo, no systemctl, no unit)" || bad "up schedule" "rc=$rc; $(ls "$T/systemd"); $(cat "$T/log")"
STUB_DB_RUNNING=1 run verify; rc=$?
! grep -qE '^(sudo|systemctl) ' "$T/log" && ok "verify installs no schedule" || bad "verify schedule" "$(cat "$T/log")"
run leaf-schedule-install; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'run leaf-issue first' && [ -z "$(ls -A "$T/systemd")" ] && ! grep -q '^sudo' "$T/log" \
  && ok "leaf-schedule-install with no leaf: refused, nothing installed" || bad "schedule no leaf" "rc=$rc; $OUT"
mkdir -p "$ROOT/openldap-tls"; echo "stand-in leaf" > "$ROOT/openldap-tls/ldap.crt"
run leaf-schedule-install; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'records no successful leaf-issue' && [ -z "$(ls -A "$T/systemd")" ] \
  && ok "leaf-schedule-install with a leaf but no successful leaf-issue recorded: refused" || bad "schedule no issue" "rc=$rc; $OUT"
leaf_run leaf-issue >/dev/null; echo "stand-in leaf" > "$ROOT/openldap-tls/ldap.crt"
grep -qE '^  "issued_ok": "[0-9]{4}-' "$ROOT/leaf-status.json" && grep -q '"result": "ok"' "$ROOT/leaf-status.json" \
  && ok "leaf-issue writes leaf-status.json: result ok, issued_ok" || bad "issue status" "$(cat "$ROOT/leaf-status.json" 2>/dev/null)"
run leaf-schedule-install; rc=$?
svc_file="$T/systemd/identity-platform-leaf-renew.service"
[ "$rc" -eq 0 ] && grep -qx "ExecStart=$T/app/identity-platform.sh leaf-renew" "$svc_file" \
  && grep -qx "User=$(id -un)" "$svc_file" && ! grep -q '@' "$svc_file" \
  && grep -qx 'RequiresMountsFor=/mnt/docker' "$svc_file" \
  && [ "$(sed -n '/^\[Unit\]/,/^\[/p' "$svc_file" | grep -c '^RequiresMountsFor=/mnt/docker$')" -eq 1 ] \
  && cmp -s "$SRC/identity-platform-leaf-renew.timer" "$T/systemd/identity-platform-leaf-renew.timer" \
  && grep -q '^systemctl enable --now identity-platform-leaf-renew.timer$' "$T/log" \
  && ok "leaf-schedule-install: the service filled in (user, script, leaf-renew; RequiresMountsFor=/mnt/docker in [Unit]), the timer as committed, enabled" \
  || bad "schedule install" "rc=$rc; $OUT; $(cat "$svc_file" 2>/dev/null); $(cat "$T/log")"
grep -qx 'OnCalendar=\*-\*-\* 00/3:17:00' "$SRC/identity-platform-leaf-renew.timer" \
  && grep -qx 'Persistent=true' "$SRC/identity-platform-leaf-renew.timer" \
  && ok "the timer runs every 3 hours, persistent" || bad "timer schedule"
! grep -qiE 'PASSWORD|Environment' "$SRC/identity-platform-leaf-renew.service" \
  && ok "the renew service carries no secret or environment" || bad "service env"
# Idempotent: the first install above wrote both units and daemon-reloaded once; a second one
# installs nothing and does not reload, and enables again; a changed template installs that unit
# alone and reloads once.
[ "$(grep -c '^systemctl daemon-reload$' "$T/log")" -eq 1 ] && [ "$(grep -c '^sudo install ' "$T/log")" -eq 2 ] \
  && ok "leaf-schedule-install (first): both units installed, one daemon-reload" || bad "schedule first install" "$(cat "$T/log")"
run leaf-schedule-install; rc=$?
[ "$rc" -eq 0 ] && ! grep -q '^sudo install ' "$T/log" && ! grep -q 'daemon-reload' "$T/log" \
  && grep -q '^systemctl enable --now identity-platform-leaf-renew.timer$' "$T/log" && echo "$OUT" | grep -q 'unchanged; no daemon-reload' \
  && ok "leaf-schedule-install (second): nothing installed, no daemon-reload, enabled again" || bad "schedule second install" "rc=$rc; $OUT; $(cat "$T/log")"
cp "$T/app/identity-platform-leaf-renew.timer" "$T/timer.orig"
echo "# a template change" >> "$T/app/identity-platform-leaf-renew.timer"
run leaf-schedule-install; rc=$?
[ "$rc" -eq 0 ] && [ "$(grep -c '^sudo install ' "$T/log")" -eq 1 ] && grep -q '^sudo install .*leaf-renew.timer ' "$T/log" \
  && [ "$(grep -c '^systemctl daemon-reload$' "$T/log")" -eq 1 ] && cmp -s "$T/app/identity-platform-leaf-renew.timer" "$T/systemd/identity-platform-leaf-renew.timer" \
  && ok "leaf-schedule-install after a timer template change: the timer alone installed, one daemon-reload" || bad "schedule template change" "rc=$rc; $(cat "$T/log")"
cp "$T/timer.orig" "$T/app/identity-platform-leaf-renew.timer"
run leaf-schedule-remove; rc=$?
[ "$rc" -eq 0 ] && [ -z "$(ls -A "$T/systemd")" ] && grep -q '^systemctl disable --now identity-platform-leaf-renew.timer$' "$T/log" \
  && ok "leaf-schedule-remove: disabled and removed" || bad "schedule remove" "rc=$rc; $OUT"

# --- leaf-status.json: what host-maintenance's monitor reads (runner/maint.py status_problems) ---
# A throwaway self-signed certificate as the leaf, made here at run time, ending MINUTES from now;
# its key stays under $T/keys and is removed with $T.
mkdir -p "$T/keys"
mkcert() {   # mkcert MINUTES
  local na
  na="$(python3 -c 'import datetime as d, sys; print((d.datetime.now(d.timezone.utc) + d.timedelta(minutes=int(sys.argv[1]))).strftime("%Y%m%d%H%M%SZ"))' "$1")"
  mkdir -p "$ROOT/openldap-tls"
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$T/keys/leaf.key" \
    -out "$ROOT/openldap-tls/ldap.crt" -subj /CN=leaf-standin -not_after "$na" >/dev/null 2>&1
}
stcheck() {   # stcheck ACTION RESULT EXIT SEVERITY|- NOT_AFTER(set|null) ISSUED_OK|-: the file as maint.py reads it
  python3 - "$ROOT/leaf-status.json" "$@" <<'PY'
import datetime as dt, json, re, sys
d = json.load(open(sys.argv[1]))
action, result, rc, sev, na, issued = sys.argv[2:8]
assert (d["action"], d["result"], d["exit"]) == (action, result, int(rc)), d
# maint.py parse_iso is datetime.fromisoformat (python:3.12 in its CI): it reads "...Z" as UTC.
assert re.fullmatch(r"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ", d["time"]), d["time"]
t = dt.datetime.fromisoformat(d["time"])
assert t.utcoffset() == dt.timedelta(0) and abs((dt.datetime.now(dt.timezone.utc) - t).total_seconds()) < 300, d["time"]
assert (d["not_after"] is not None) == (na == "set"), d["not_after"]
assert issued == "-" or d["issued_ok"] == issued, (d["issued_ok"], issued)
if sev == "-":
    assert d["problems"] == [], d["problems"]
else:
    assert len(d["problems"]) == 1 and d["problems"][0]["key"] == "leaf" and d["problems"][0]["severity"] == sev, d["problems"]
    assert action in d["problems"][0]["message"] and f"exit {rc}" in d["problems"][0]["message"], d["problems"]
PY
}
reset_host
leaf_run leaf-issue >/dev/null
issued="$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["issued_ok"])' "$ROOT/leaf-status.json" 2>/dev/null)"
if mkcert 1200 && [ -n "$issued" ]; then
  run leaf-renew; rc=$?
  [ "$rc" -eq 0 ] && stcheck leaf-renew ok 0 - set "$issued" \
    && ok "leaf-renew ok: result ok, exit 0, no problem, notAfter, issued_ok carried, time ...Z (UTC, fromisoformat)" \
    || bad "renew ok status" "rc=$rc; $(cat "$ROOT/leaf-status.json")"
  mkcert 370   # 6h10m: outside the 6h boundary
  STUB_LEAF_RC=1 run leaf-renew; rc=$?
  [ "$rc" -eq 1 ] && stcheck leaf-renew fail 1 warn set "$issued" \
    && ok "leaf-renew failed, leaf 6h10m from notAfter: result fail, exit 1, problem leaf warn" \
    || bad "renew fail warn" "rc=$rc; $(cat "$ROOT/leaf-status.json")"
  mkcert 350   # 5h50m: inside it
  STUB_LEAF_RC=1 run leaf-renew; rc=$?
  [ "$rc" -eq 1 ] && stcheck leaf-renew fail 1 urgent set "$issued" \
    && ok "leaf-renew failed, leaf 5h50m from notAfter: problem leaf urgent" \
    || bad "renew fail urgent" "rc=$rc; $(cat "$ROOT/leaf-status.json")"
  mkcert -10   # past
  STUB_LEAF_RC=1 run leaf-renew; rc=$?
  [ "$rc" -eq 1 ] && stcheck leaf-renew fail 1 urgent set "$issued" \
    && ok "leaf-renew failed, leaf expired: problem leaf urgent" || bad "renew fail expired" "rc=$rc; $(cat "$ROOT/leaf-status.json")"
  echo "stand-in leaf" > "$ROOT/openldap-tls/ldap.crt"
  STUB_LEAF_RC=1 run leaf-renew; rc=$?
  [ "$rc" -eq 1 ] && stcheck leaf-renew fail 1 urgent null "$issued" \
    && ok "leaf-renew failed, leaf unreadable: problem leaf urgent, not_after null" || bad "renew fail unreadable" "rc=$rc; $(cat "$ROOT/leaf-status.json")"
  # leaf-issue that openldap-leaf.sh refuses (3: a valid leaf, or its lock held): result refused,
  # the previous file's problems carried forward unchanged (no new work item), issued_ok kept.
  refcheck() {   # refcheck BEFORE ISSUED_OK: refused, exit 3, problems as in BEFORE ("[]" when none)
    python3 - "$ROOT/leaf-status.json" "$1" "$2" <<'PY'
import json, os, sys
d = json.load(open(sys.argv[1]))
before = json.load(open(sys.argv[2]))["problems"] if os.path.getsize(sys.argv[2]) else []
assert (d["action"], d["result"], d["exit"]) == ("leaf-issue", "refused", 3), d
assert d["problems"] == before, (d["problems"], before)
want = None if sys.argv[3] == "null" else sys.argv[3]
assert sys.argv[3] == "-" or d["issued_ok"] == want, d["issued_ok"]
PY
  }
  mkcert 1200
  cp "$ROOT/leaf-status.json" "$T/status.before"
  LEAF_EXTRA="STUB_LEAF_RC=3" leaf_run leaf-issue; rc=$?
  [ "$rc" -eq 3 ] && grep -q '"severity": "urgent"' "$T/status.before" && refcheck "$T/status.before" "$issued" \
    && ok "leaf-issue refused (3) by openldap-leaf.sh after a failed renew: result refused, the renew's urgent problem kept as it was, issued_ok kept" \
    || bad "issue refused status (problem kept)" "rc=$rc; $(cat "$ROOT/leaf-status.json")"
  run leaf-renew >/dev/null
  cp "$ROOT/leaf-status.json" "$T/status.before"
  LEAF_EXTRA="STUB_LEAF_RC=3" leaf_run leaf-issue; rc=$?
  [ "$rc" -eq 3 ] && grep -q '"problems": \[\]' "$T/status.before" && refcheck "$T/status.before" "$issued" \
    && ok "leaf-issue refused (3) over a valid leaf after an ok renew: result refused, no problem (no work item), issued_ok kept" \
    || bad "issue refused status (no problem)" "rc=$rc; $(cat "$ROOT/leaf-status.json")"
  rm -f "$ROOT/leaf-status.json"; : > "$T/status.before"
  LEAF_EXTRA="STUB_LEAF_RC=3" leaf_run leaf-issue; rc=$?
  [ "$rc" -eq 3 ] && refcheck "$T/status.before" null \
    && ok "leaf-issue refused (3) with no status file before: result refused, no problem, issued_ok null" \
    || bad "issue refused status (no file)" "rc=$rc; $(cat "$ROOT/leaf-status.json" 2>/dev/null)"
  LEAF_EXTRA="STUB_LEAF_RC=1" leaf_run leaf-issue; rc=$?
  [ "$rc" -eq 1 ] && stcheck leaf-issue fail 1 warn set - \
    && ok "leaf-issue failing otherwise (1): result fail, problem leaf warn (still a work item)" \
    || bad "issue fail status" "rc=$rc; $(cat "$ROOT/leaf-status.json")"
  STUB_LEAF_RC=3 run leaf-renew; rc=$?
  [ "$rc" -eq 3 ] && stcheck leaf-renew fail 3 warn set - \
    && ok "leaf-renew refused (3, run issue): still result fail with a problem" || bad "renew rc3 status" "rc=$rc; $(cat "$ROOT/leaf-status.json")"
else
  bad "a throwaway certificate with -not_after (openssl $(openssl version 2>&1)) or the first issue" "[$issued]"
fi

# The write is atomic: a temp file in the same directory, then mv. With mv failing the old file is
# kept byte for byte, no temp file is left, and the switch exits 1 though openldap-leaf.sh passed
# (or keeps openldap-leaf.sh's own failure).
mkdir -p "$T/mvfail"
printf '#!/bin/bash\nexit 1\n' > "$T/mvfail/mv"; chmod +x "$T/mvfail/mv"
reset_host
leaf_run leaf-issue >/dev/null
cp "$ROOT/leaf-status.json" "$T/status.before"
PATH="$T/mvfail:$PATH" run leaf-renew; rc=$?
[ "$rc" -eq 1 ] && cmp -s "$T/status.before" "$ROOT/leaf-status.json" && [ -z "$(ls -A "$ROOT" | grep '^\.leaf-status')" ] \
  && echo "$OUT" | grep -q 'ERROR\] could not write .*leaf-status.json' \
  && ok "leaf-renew ok but mv fails: exit 1, the old status file unchanged, no temp file left" \
  || bad "atomic mv" "rc=$rc; $(ls -A "$ROOT"); $OUT"
STUB_LEAF_RC=3 PATH="$T/mvfail:$PATH" run leaf-renew; rc=$?
[ "$rc" -eq 3 ] && cmp -s "$T/status.before" "$ROOT/leaf-status.json" \
  && ok "leaf-renew refused (3) and mv fails: exit 3 kept, old file unchanged" || bad "atomic mv rc3" "rc=$rc"
chmod 0555 "$ROOT"
run leaf-renew; rc=$?
chmod 0755 "$ROOT"
[ "$rc" -eq 1 ] && cmp -s "$T/status.before" "$ROOT/leaf-status.json" && [ -z "$(ls -A "$ROOT" | grep '^\.leaf-status')" ] \
  && ok "leaf-renew ok but no temp file can be made: exit 1, old file unchanged" || bad "atomic mktemp" "rc=$rc; $OUT"
rm -f "$ROOT/leaf-status.json"
PATH="$T/mvfail:$PATH" run leaf-renew; rc=$?
[ "$rc" -eq 1 ] && [ ! -e "$ROOT/leaf-status.json" ] && [ -z "$(ls -A "$ROOT" | grep '^\.leaf-status')" ] \
  && ok "no status file before and mv fails: none after (never a partial one)" || bad "atomic none" "rc=$rc; $(ls -A "$ROOT")"

# --- fetch-bundle: the M5 cutover bundle's download ---
# The pull token is $LEAF_VAL, one line on stdin. It reaches curl on its config stdin (-K -) alone,
# and the cutover image's docker pull (only when the image is missing) through the credential
# helper, in that pull's environment alone. Never an argv, a log, the output or a file under the
# host's dirs.
CUT_NAME="THEORG_REGISTRY_PULL_TOKEN"
CUT_VER="m5-0123456789ab"
CUT_IMAGE="gitea.asyla.org/theorg/identity-platform-cutover-bundle:$(sed -nE 's/^CUTOVER_BUNDLE_COMMIT="([0-9a-f]{40})"$/\1/p' "$SRC/identity-platform.sh")"
CUT_URL="https://gitea.asyla.org/api/packages/theorg/generic/identity-platform-cutover/$CUT_VER/bundle.tar.age"
CUT_SCHEME="token"   # the Authorization scheme Gitea takes
printf 'stand-in bundle body\n' > "$T/body"
BODY_SUM="$(if command -v sha256sum >/dev/null 2>&1; then sha256sum; else shasum -a 256; fi < "$T/body" | awk '{print $1}')"
BODY_SIZE="$(wc -c < "$T/body" | tr -d ' ')"
# fetch_run SWITCH...: leaf_run with curl's config kept in $T/curlcfg and its environment in $T/curlenv
# (FETCH_EXTRA: more NAME=value words).
fetch_run() {
  rm -f "$T/curlcfg"; : > "$T/curlenv"
  LEAF_EXTRA="${FETCH_EXTRA:-} STUB_CURL_CFG=$T/curlcfg STUB_CURL_ENV=$T/curlenv" leaf_run "$@"
}
cfg_ok() { [ "$(cat "$T/curlcfg" 2>/dev/null)" = "header = \"Authorization: $CUT_SCHEME $LEAF_VAL\"" ]; }
no_cut_left() {   # no bundle, no temp download and no fetched marker (or temp marker)
  [ ! -e "$ROOT/cutover/bundle.tar.age" ] && [ -z "$(ls -A "$ROOT/cutover" 2>/dev/null)" ] \
    && [ ! -e "$ROOT/cutover-state/fetched" ] && [ -z "$(ls -A "$ROOT/cutover-state" 2>/dev/null | grep '^\.' | grep -vxF .lock)" ]
}
fetched_ok() {   # the bundle is the body, the marker names the version and its sha256, the output its size and sum
  cmp -s "$T/body" "$ROOT/cutover/bundle.tar.age" && [ "$(ls -A "$ROOT/cutover")" = "bundle.tar.age" ] \
    && [ "$(cat "$ROOT/cutover-state/fetched")" = "$(printf 'version %s\nsha256 %s' "$CUT_VER" "$BODY_SUM")" ] \
    && [ -z "$(ls -A "$ROOT/cutover-state" | grep '^\.' | grep -vxF .lock)" ] \
    && echo "$OUT" | grep -qF "$CUT_VER, $BODY_SIZE bytes, sha256 $BODY_SUM"
}
curl_ok() {   # one curl call: -q first, the config on stdin, https only, the package URL last; no pull-token name in its env
  [ "$(grep -c '^curl ' "$T/log")" -eq 1 ] \
    && grep -qE "^curl -q -K - --fail --silent --show-error --proto =https --connect-timeout 20 -o $ROOT/cutover/\.bundle\.[A-Za-z0-9]+ $CUT_URL\$" "$T/log" \
    && grep -qx 'CURLENV ' "$T/log" && [ "$(grep -c '^PATH=' "$T/curlenv")" -eq 1 ] && ! grep -qF -- "$LEAF_VAL" "$T/curlenv" \
    && ! grep -qE "^($CUT_NAME|$PULL_NAME)=" "$T/curlenv" && cfg_ok
}
fetch_refused() {   # fetch_refused CODE WHAT PATTERN: that exit, PATTERN in the output, no docker or curl call, nothing written
  [ "$rc" -eq "$1" ] && echo "$OUT" | grep -q -- "$3" && [ ! -s "$T/log" ] && [ ! -e "$T/curlcfg" ] && no_cut_left && no_value \
    && ok "fetch-bundle $2: refused ($1), no docker or curl call, nothing written" \
    || bad "fetch-bundle $2" "rc=$rc; $OUT; $(cat "$T/log")"
}

# The image present: no pull; the bundle and the fetched marker written.
reset_host
fetch_run fetch-bundle "$CUT_VER"; rc=$?
[ "$rc" -eq 0 ] && fetched_ok && curl_ok && no_value \
  && [ "$(grep -c '^docker ' "$T/log")" -eq 1 ] && grep -qx "docker image inspect $CUT_IMAGE" "$T/log" && grep -qx 'INSPECTENV ' "$T/log" \
  && ok "fetch-bundle with the image present: no pull; curl gets the value on its config stdin alone; bundle, size, sha256 and fetched marker" \
  || bad "fetch-bundle present" "rc=$rc; cfg=$(cfg_ok && echo ok || echo wrong); $OUT; $(cat "$T/log")"
# The image missing: pulled first, through the credential helper (the value in that pull's env alone).
reset_host
FETCH_EXTRA="STUB_CUT_MISSING=1" fetch_run fetch-bundle "$CUT_VER"; rc=$?
[ "$rc" -eq 0 ] && fetched_ok && curl_ok && no_value \
  && grep -qx "docker pull $CUT_IMAGE" "$T/log" && grep -q '^PULLCFG {"credHelpers":{"gitea.asyla.org":"identity-platform-env"}}' "$T/log" \
  && grep -qx HELPER_OK "$T/log" && grep -qx 'INSPECTENV ' "$T/log" \
  && [ "$(grep -n "^docker pull" "$T/log" | cut -d: -f1)" -lt "$(grep -n '^curl ' "$T/log" | cut -d: -f1)" ] \
  && ok "fetch-bundle with the image missing: pulls it through the credential helper first, then downloads" \
  || bad "fetch-bundle missing" "rc=$rc; $OUT; $(cat "$T/log")"
reset_host
FETCH_EXTRA="STUB_CUT_MISSING=1 STUB_PULL_RC=1" fetch_run fetch-bundle "$CUT_VER"; rc=$?
[ "$rc" -eq 1 ] && ! grep -q '^curl ' "$T/log" && no_cut_left && no_value && echo "$OUT" | grep -q 'docker pull .* failed' \
  && ok "fetch-bundle: a failed image pull exits 1 before any download" || bad "fetch-bundle pull fails" "rc=$rc; $OUT; $(cat "$T/log")"
reset_host
FETCH_EXTRA="STUB_CURL_RC=22" fetch_run fetch-bundle "$CUT_VER"; rc=$?
[ "$rc" -eq 1 ] && grep -q '^curl ' "$T/log" && no_cut_left && no_value && echo "$OUT" | grep -q 'download of .* failed (curl exit 22); nothing kept' \
  && ok "fetch-bundle: a failed download exits 1 and keeps no bundle, temp file or marker" || bad "fetch-bundle curl fails" "rc=$rc; $OUT; $(ls -A "$ROOT/cutover" 2>/dev/null)"

# The refusals, each before any docker or curl call.
reset_host
FETCH_EXTRA="$CUT_NAME=$LEAF_VAL" fetch_run fetch-bundle "$CUT_VER"; rc=$?
fetch_refused 3 "with $CUT_NAME in its environment" 'the pull token is set in the environment'
reset_host
FETCH_EXTRA="$CUT_NAME=" fetch_run fetch-bundle "$CUT_VER"; rc=$?
fetch_refused 3 "with $CUT_NAME set but empty" 'the pull token is set in the environment'
reset_host
FETCH_EXTRA="$PULL_NAME=$LEAF_VAL" fetch_run fetch-bundle "$CUT_VER"; rc=$?
fetch_refused 3 "with $PULL_NAME in its environment" 'the pull token is set in the environment'
reset_host
tty_run fetch-bundle "$CUT_VER"; rc=$?
rm -f "$T/curlcfg"; fetch_refused 3 "with a terminal on stdin" 'stdin is a terminal'
reset_host
LEAF_STDIN= fetch_run fetch-bundle "$CUT_VER"; rc=$?
fetch_refused 3 "with an empty stdin" 'no pull token read on stdin'
reset_host
LEAF_STDIN=$'\n' fetch_run fetch-bundle "$CUT_VER"; rc=$?
fetch_refused 3 "with an empty line on stdin" 'no pull token read on stdin'
for bad_val in "stand in" "stand-in/value" "stand-in\"value" 'stand-in\value'; do
  reset_host
  LEAF_STDIN="$bad_val"$'\n' fetch_run fetch-bundle "$CUT_VER"; rc=$?
  ! grep -qF -- "$bad_val" <<< "$OUT" || rc=99
  fetch_refused 3 "with a value outside [A-Za-z0-9_.-] ($(printf '%q' "$bad_val"))" 'holds characters outside'
done
for args in "" "m5-0123456789a" "m5-0123456789AB" "m6-0123456789ab" "$CUT_VER $CUT_VER" "$CUT_VER up" "fetch-bundle"; do
  reset_host
  # shellcheck disable=SC2086
  fetch_run fetch-bundle $args; rc=$?
  fetch_refused 2 "with VERSION [$args]" 'fetch-bundle: usage: fetch-bundle VERSION'
done
for order in "up fetch-bundle" "leaf-renew fetch-bundle" "status fetch-bundle $CUT_VER"; do
  reset_host
  # shellcheck disable=SC2086
  fetch_run $order; rc=$?
  fetch_refused 3 "combined ($order)" 'fetch-bundle: refused: run it alone'
done
reset_host
mkdir -p "$ROOT/cutover"; echo old > "$ROOT/cutover/bundle.tar.age"
fetch_run fetch-bundle "$CUT_VER"; rc=$?
[ "$rc" -eq 3 ] && echo "$OUT" | grep -q 'bundle.tar.age exists; run cutover-clean first' && [ ! -s "$T/log" ] \
  && [ "$(cat "$ROOT/cutover/bundle.tar.age")" = old ] && [ ! -e "$ROOT/cutover-state/fetched" ] && no_value \
  && ok "fetch-bundle over an existing bundle: refused (3), no call, the bundle kept" || bad "fetch-bundle existing" "rc=$rc; $OUT"
reset_host
mkdir -p "$ROOT/cutover-state"; echo "version $CUT_VER" > "$ROOT/cutover-state/unpacked"
fetch_run fetch-bundle "$CUT_VER"; rc=$?
[ "$rc" -eq 3 ] && echo "$OUT" | grep -q 'unpacked exists .*run reset-cutover first' && [ ! -s "$T/log" ] \
  && [ ! -e "$ROOT/cutover/bundle.tar.age" ] && [ ! -e "$ROOT/cutover-state/fetched" ] && no_value \
  && ok "fetch-bundle with an unpacked marker: refused (3), no call, nothing written" || bad "fetch-bundle unpacked" "rc=$rc; $OUT"

# Under xtrace (SHELLOPTS=xtrace inherited, or bash -x), the image missing: the trace runs up to the
# read, and the value is in no output, argv or file; curl and the pull still get it.
for mode in SHELLOPTS bash-x; do
  reset_host
  if [ "$mode" = SHELLOPTS ]; then
    FETCH_EXTRA="SHELLOPTS=xtrace STUB_CUT_MISSING=1" fetch_run fetch-bundle "$CUT_VER"; rc=$?
  else
    LEAF_BASH_X=1 FETCH_EXTRA="STUB_CUT_MISSING=1" fetch_run fetch-bundle "$CUT_VER"; rc=$?
  fi
  [ "$rc" -eq 0 ] && grep -q '^+.*do_fetch_bundle' <<< "$OUT" && fetched_ok && curl_ok && grep -qx HELPER_OK "$T/log" && no_value \
    && ok "fetch-bundle under xtrace ($mode): traced up to the read, the value in no trace, argv or file; bundle fetched" \
    || bad "fetch-bundle xtrace $mode" "rc=$rc; leaked=$(grep -cF -- "$LEAF_VAL" <<< "$OUT"); $(grep -c '^+' <<< "$OUT") trace lines; $(cat "$T/log")"
done
# On a replica: refused before stdin is read, nothing called or written.
reset_host
STUB_HOST=test01 fetch_run fetch-bundle "$CUT_VER"; rc=$?
fetch_refused 3 "on a replica" 'fetch-bundle: refused: not on a replica (test01).*stdin not read'

# --- unpack-bundle: the M5 cutover bundle's unpack ---
# The age identity is $LEAF_VAL (a stand-in, not an AGE-SECRET-KEY line), one line on stdin. It
# reaches the image's unpack on docker run -i's stdin alone (the stub keeps it in STUB_ID_FILE, a temp
# file read only by the checks). Never an argv, an environment, a log, the output or a file under the
# host's dirs. The fetched bundle is the stand-in body under version CUT_VER, so MANIFESTS_SHA256
# starts with CUT_VER's 12 hex.
ID_NAME="IDP_CUTOVER_BUNDLE_IDENTITY"
UNP_M="0123456789ab$(printf '0%.0s' {1..52})"
UNP_K="$(printf 'b%.0s' {1..64})"
UNP_O="$(printf 'c%.0s' {1..64})"
UNP_RUN="docker run --rm -i --pull never --network none -v $ROOT/cutover/bundle.tar.age:/in/bundle.tar.age:ro -v $ROOT/backup:/dst/keycloak -v $ROOT/openldap-backup:/dst/openldap $CUT_IMAGE unpack --expect-manifests-sha256 $UNP_M --expect-keycloak-summary $UNP_K --expect-openldap-summary $UNP_O"
UNP_LINES="$(printf 'version %s\nmanifests-sha256 %s\nkeycloak-summary-sha256 %s\nopenldap-summary-sha256 %s' "$CUT_VER" "$UNP_M" "$UNP_K" "$UNP_O")"
unpack_setup() {   # a fresh host holding what fetch-bundle leaves: the bundle and its fetched marker
  reset_host
  rm -f "$T/idfile"
  mkdir -p "$ROOT/cutover" "$ROOT/cutover-state"
  cp "$T/body" "$ROOT/cutover/bundle.tar.age"
  printf 'version %s\nsha256 %s\n' "$CUT_VER" "$BODY_SUM" > "$ROOT/cutover-state/fetched"
}
# unpack_run SWITCH...: leaf_run with unpack's stdin kept in $T/idfile (UNP_EXTRA: more NAME=value words).
unpack_run() {
  rm -f "$T/idfile"
  LEAF_EXTRA="${UNP_EXTRA:-} STUB_ID_FILE=$T/idfile" leaf_run "$@"
}
# The cutover lock file (cutover-state/.lock, made by every cutover switch past its replica check) is
# no change.
snap() { find "$ROOT" ! -path "$ROOT/cutover-state/.lock" | LC_ALL=C sort; cat "$ROOT/cutover-state/"* 2>/dev/null; }
UNP_STARTED="$(printf 'version %s\nmanifests-sha256 %s' "$CUT_VER" "$UNP_M")"
unpacked_ok() {   # the unpacked and unpack-started markers, no temp marker; one docker run, the contract's argv; unpack got the value on stdin
  [ "$(cat "$ROOT/cutover-state/unpacked" 2>/dev/null)" = "$UNP_LINES" ] && [ -z "$(ls -A "$ROOT/cutover-state" | grep '^\.' | grep -vxF .lock)" ] \
    && [ "$(cat "$ROOT/cutover-state/unpack-started" 2>/dev/null)" = "$UNP_STARTED" ] \
    && [ "$(grep -c '^docker run' "$T/log")" -eq 1 ] && grep -qxF "$UNP_RUN" "$T/log" && grep -qx 'UNPACKENV ' "$T/log" \
    && grep -qx "docker image inspect $CUT_IMAGE" "$T/log" \
    && [ "$(cat "$T/idfile" 2>/dev/null)" = "$LEAF_VAL" ]
}
unp_refused() {   # unp_refused CODE WHAT PATTERN: that exit, PATTERN in the output, no docker run, nothing written
  [ "$rc" -eq "$1" ] && echo "$OUT" | grep -q -- "$3" && ! grep -q '^docker run' "$T/log" && [ ! -e "$T/idfile" ] \
    && [ "$(snap)" = "$before" ] && no_value \
    && ok "unpack-bundle $2: refused ($1), no docker run, nothing written" \
    || bad "unpack-bundle $2" "rc=$rc; $OUT; $(cat "$T/log")"
}

# The happy path: the contract's docker run, the four lines checked, the unpacked marker.
unpack_setup
unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
[ "$rc" -eq 0 ] && unpacked_ok && no_value && [ -f "$ROOT/backup/STATUS" ] && [ -f "$ROOT/openldap-backup/STATUS" ] \
  && cmp -s "$T/body" "$ROOT/cutover/bundle.tar.age" \
  && ok "unpack-bundle: the contract's docker run, the value on unpack's stdin alone, four lines checked, unpacked marker" \
  || bad "unpack-bundle happy" "rc=$rc; $OUT; $(cat "$T/log")"
# Targets holding lost+found alone count as empty.
unpack_setup
mkdir -p "$ROOT/backup/lost+found" "$ROOT/openldap-backup/lost+found"
unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
[ "$rc" -eq 0 ] && unpacked_ok && no_value \
  && ok "unpack-bundle: targets holding lost+found alone count as empty" || bad "unpack-bundle lost+found" "rc=$rc; $OUT"

# The refusals: each exits 3 (2 for bad ARGs) with no docker run and nothing written.
unpack_setup; before="$(snap)"
UNP_EXTRA="$ID_NAME=$LEAF_VAL" unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
unp_refused 3 "with $ID_NAME in its environment" "$ID_NAME is set in the environment"
unpack_setup; before="$(snap)"
UNP_EXTRA="$ID_NAME=" unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
unp_refused 3 "with $ID_NAME set but empty" "$ID_NAME is set in the environment"
unpack_setup; before="$(snap)"
tty_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
unp_refused 3 "with a terminal on stdin" 'stdin is a terminal'
unpack_setup; before="$(snap)"
LEAF_STDIN= unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
unp_refused 3 "with an empty stdin" 'no identity read on stdin; nothing changed'
unpack_setup; before="$(snap)"
LEAF_STDIN=$'\n' unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
unp_refused 3 "with an empty line on stdin" 'no identity read on stdin; nothing changed'
unpack_setup; before="$(snap)"
STUB_HOST=test01 unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
[ ! -s "$T/log" ] || rc=99
unp_refused 3 "on a replica (no docker call at all)" 'unpack-bundle: refused: not on a replica (test01).*stdin not read'
unpack_setup; rm -f "$ROOT/cutover-state/fetched"; before="$(snap)"
unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
unp_refused 3 "with no fetched marker" 'no fetched bundle'
unpack_setup; rm -f "$ROOT/cutover/bundle.tar.age"; before="$(snap)"
unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
unp_refused 3 "with no bundle" 'no fetched bundle'
unpack_setup; echo "another body" > "$ROOT/cutover/bundle.tar.age"; before="$(snap)"
unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
unp_refused 3 "with a bundle whose sha256 is not the fetched one" 'is not the one fetch-bundle recorded'
unpack_setup; before="$(snap)"
UNP_M2="fedcba987654${UNP_M:12}"
unpack_run unpack-bundle "$UNP_M2" "$UNP_K" "$UNP_O"; rc=$?
unp_refused 3 "with a MANIFESTS_SHA256 that is not the fetched version's (a wrong bundle)" "the fetched version ($CUT_VER) is not m5-fedcba987654"
unpack_setup; printf '%s\n' "$UNP_LINES" > "$ROOT/cutover-state/unpacked"; before="$(snap)"
unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
unp_refused 3 "with an unpacked marker" 'unpacked exists'
unpack_setup; printf '%s\n' "$UNP_STARTED" > "$ROOT/cutover-state/unpack-started"; before="$(snap)"
unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
unp_refused 3 "with a stale unpack-started marker (no unpacked)" 'a previous unpack did not finish: run reset-cutover'
for tgt in backup openldap-backup cutover-state; do
  unpack_setup; mkdir -p "$ROOT/$tgt"; mv "$ROOT/$tgt" "$ROOT/$tgt.real"; ln -s "$ROOT/$tgt.real" "$ROOT/$tgt"; before="$(snap)"
  unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
  [ ! -e "$ROOT/$tgt.real/.lock" ] || rc=99
  unp_refused 3 "with $tgt a symlink" "refused: $ROOT/$tgt is a symlink"
done
for tgt in backup openldap-backup; do
  unpack_setup; mkdir -p "$ROOT/$tgt"; echo partial > "$ROOT/$tgt/summary.txt"; before="$(snap)"
  unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
  unp_refused 3 "with $tgt not empty" 'is not empty (or cannot be listed); run reset-cutover'
done
unpack_setup; before="$(snap)"
UNP_EXTRA="STUB_CUT_MISSING=1" unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
unp_refused 3 "with the image missing" 'is not here; run fetch-bundle'
UNP_UP="$(printf '%s' "$UNP_M" | tr a-f A-F)"
for args in "" "$UNP_M" "$UNP_M $UNP_K" "${UNP_M:1} $UNP_K $UNP_O" "$UNP_UP $UNP_K $UNP_O" "$UNP_M ${UNP_K}0 $UNP_O" \
    "$UNP_M $UNP_K $UNP_O $UNP_O" "$UNP_M $UNP_K $UNP_O up" "$UNP_M $UNP_K g${UNP_O:1}"; do
  unpack_setup; before="$(snap)"
  # shellcheck disable=SC2086
  unpack_run unpack-bundle $args; rc=$?
  unp_refused 2 "with ARGs [${args:0:20}...] ($(wc -w <<< "$args" | tr -d ' ') words)" 'unpack-bundle: usage: unpack-bundle MANIFESTS_SHA256 KC_SUM OL_SUM'
done
for order in "up unpack-bundle" "leaf-renew unpack-bundle" "status unpack-bundle $UNP_M $UNP_K $UNP_O"; do
  unpack_setup; before="$(snap)"
  # shellcheck disable=SC2086
  unpack_run $order; rc=$?
  unp_refused 3 "combined (${order:0:28})" 'unpack-bundle: refused: run it alone'
done

# unpack's own exit is kept: 1 and 4 leave files (reset-cutover before a retry), 2 and 3 changed nothing.
for code in 1 4; do
  unpack_setup
  UNP_EXTRA="STUB_UNPACK_RC=$code" unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
  [ "$rc" -eq "$code" ] && echo "$OUT" | grep -q "unpack failed (exit $code).*run reset-cutover before a retry" \
    && [ ! -e "$ROOT/cutover-state/unpacked" ] && grep -qxF "$UNP_RUN" "$T/log" && [ "$(cat "$T/idfile")" = "$LEAF_VAL" ] && no_value \
    && [ "$(cat "$ROOT/cutover-state/unpack-started" 2>/dev/null)" = "$UNP_STARTED" ] \
    && ok "unpack-bundle: unpack's exit $code kept, no unpacked marker, unpack-started kept, run reset-cutover before a retry" \
    || bad "unpack-bundle exit $code" "rc=$rc; $OUT"
done
for code in 2 3; do
  unpack_setup
  UNP_EXTRA="STUB_UNPACK_RC=$code" unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
  [ "$rc" -eq "$code" ] && echo "$OUT" | grep -q "unpack refused (exit $code); nothing changed" \
    && [ ! -e "$ROOT/cutover-state/unpacked" ] && [ -z "$(ls -A "$ROOT/backup" "$ROOT/openldap-backup" | grep -v ':$' | grep .)" ] \
    && [ ! -e "$ROOT/cutover-state/unpack-started" ] && grep -qxF "$UNP_RUN" "$T/log" && no_value \
    && ok "unpack-bundle: unpack's exit $code kept, no unpacked or unpack-started marker, nothing changed" \
    || bad "unpack-bundle exit $code" "rc=$rc; $OUT"
done
# Exit 0 with lines that are not the fetched version and the three ARGs, in order: no marker, exit 1.
for case_ in wrong-version wrong-summary order three-lines extra-line; do
  case "$case_" in
    wrong-version) lines="${UNP_LINES/version $CUT_VER/version m5-fedcba987654}" ;;
    wrong-summary) lines="${UNP_LINES/openldap-summary-sha256 $UNP_O/openldap-summary-sha256 $UNP_K}" ;;
    order) lines="$(printf '%s\n' "$UNP_LINES" | awk 'NR == 1 {a = $0; next} NR == 2 {print; print a; next} {print}')" ;;
    three-lines) lines="$(printf '%s\n' "$UNP_LINES" | head -n 3)" ;;
    extra-line) lines="$UNP_LINES"$'\nextra 1' ;;
  esac
  unpack_setup
  STUB_UNPACK_OUT="$lines" UNP_EXTRA="STUB_UNPACK_RC=0" unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
  [ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'are not the fetched version and the three ARGs.*run reset-cutover' \
    && [ ! -e "$ROOT/cutover-state/unpacked" ] && [ -z "$(ls -A "$ROOT/cutover-state" | grep '^\.' | grep -vxF .lock)" ] && no_value \
    && ok "unpack-bundle: exit 0 with its lines $case_: no unpacked marker, nonzero, run reset-cutover" \
    || bad "unpack-bundle lines $case_" "rc=$rc; $OUT"
done
unset STUB_UNPACK_OUT

# --- reset-cutover, cutover-clean and the cutover gate ---
# The docker stub runs reset-cutover's find here on the mounted dir; STUB_CUT_MISSING says the
# cutover image is not here; STUB_RESTORED_CT lists a container, STUB_OPS_CT an ops one-shot's,
# STUB_PS_FAIL fails compose ps.
reset_find() { printf 'docker run --rm --network none --pull never --entrypoint find -v %s:/t %s /t -xdev -mindepth 1 -maxdepth 1 ! -name lost+found -exec rm -rf --one-file-system --preserve-root=all {} +' "$1" "$CUT_IMAGE"; }
RESET_PS="docker compose -f compose.yml -f compose.keycloak-spiffe.yml --profile restored --profile ops ps -a -q openldap keycloak keycloak-backup openldap-backup"
reset_setup() {   # what an unpack leaves: the bundle, its three markers, files (lost+found too) in both targets
  unpack_setup
  mkdir -p "$ROOT/backup/lost+found" "$ROOT/openldap-backup/lost+found" "$ROOT/backup/sub"
  echo one > "$ROOT/backup/STATUS"; echo two > "$ROOT/backup/sub/file"
  echo three > "$ROOT/openldap-backup/STATUS"; echo four > "$ROOT/openldap-backup/.dotfile"
  printf '%s\n' "$UNP_STARTED" > "$ROOT/cutover-state/unpack-started"
  printf '%s\n' "$UNP_LINES" > "$ROOT/cutover-state/unpacked"
}
no_unp_markers() { [ ! -e "$ROOT/cutover-state/unpacked" ] && [ ! -e "$ROOT/cutover-state/unpack-started" ]; }
targets_reset() { [ "$(ls -A "$ROOT/backup")" = "lost+found" ] && [ "$(ls -A "$ROOT/openldap-backup")" = "lost+found" ]; }
cut_kept() { cmp -s "$T/body" "$ROOT/cutover/bundle.tar.age" && [ "$(cat "$ROOT/cutover-state/fetched")" = "$(printf 'version %s\nsha256 %s' "$CUT_VER" "$BODY_SUM")" ]; }
reset_refused() {   # reset_refused WHAT PATTERN: exit 3, PATTERN in the output, no docker run, nothing changed
  [ "$rc" -eq 3 ] && echo "$OUT" | grep -q -- "$2" && ! grep -q '^docker run' "$T/log" && [ "$(snap)" = "$before" ] \
    && ok "reset-cutover $1: refused (3), no docker run, nothing changed" || bad "reset-cutover $1" "rc=$rc; $OUT; $(cat "$T/log")"
}

reset_setup
run reset-cutover; rc=$?
[ "$rc" -eq 0 ] && targets_reset && no_unp_markers && cut_kept \
  && grep -qxF "$RESET_PS" "$T/log" && [ "$(grep -c '^docker run' "$T/log")" -eq 2 ] \
  && grep -qxF "$(reset_find "$ROOT/backup")" "$T/log" && grep -qxF "$(reset_find "$ROOT/openldap-backup")" "$T/log" \
  && ok "reset-cutover: both targets emptied by the pinned image's find (lost+found kept), no unpacked or unpack-started marker, bundle and fetched kept" \
  || bad "reset-cutover happy" "rc=$rc; $OUT; $(cat "$T/log")"
[ "$(grep -c -- '--entrypoint find ' "$T/log")" -eq 2 ] \
  && ! grep -F -- '--entrypoint find ' "$T/log" | grep -vF -- ' /t -xdev -mindepth 1 -maxdepth 1 ' | grep -q . \
  && ! grep -F -- '--entrypoint find ' "$T/log" | grep -vF -- ' -exec rm -rf --one-file-system --preserve-root=all {} +' | grep -q . \
  && ok "reset-cutover: each root find has -xdev and rm -rf --one-file-system --preserve-root=all in the docker argv (a mount below a target is left)" \
  || bad "reset-cutover flags" "$(cat "$T/log")"
# A failed unpack (unpack-started, no unpacked marker), files in the targets: the reset empties them.
reset_setup; rm -f "$ROOT/cutover-state/unpacked"
run reset-cutover; rc=$?
[ "$rc" -eq 0 ] && targets_reset && no_unp_markers && cut_kept && [ "$(grep -c '^docker run' "$T/log")" -eq 2 ] \
  && ok "reset-cutover after a failed unpack (unpack-started alone): targets emptied, unpack-started gone" || bad "reset-cutover failed unpack" "rc=$rc; $OUT"
# Targets holding lost+found alone, unpack-started: still a clean reset.
reset_setup; rm -f "$ROOT/cutover-state/unpacked" "$ROOT/backup/STATUS" "$ROOT/openldap-backup/STATUS" "$ROOT/openldap-backup/.dotfile"
rm -rf "$ROOT/backup/sub"
run reset-cutover; rc=$?
[ "$rc" -eq 0 ] && targets_reset && cut_kept && no_unp_markers && [ "$(grep -c '^docker run' "$T/log")" -eq 2 ] \
  && ok "reset-cutover: targets holding lost+found alone, no unpacked marker: succeeds, lost+found kept" || bad "reset-cutover lost+found" "rc=$rc; $OUT"
# No unpack marker at all: targets with files are not unpack's (refused, files kept); empty ones are a no-op.
reset_setup; rm -f "$ROOT/cutover-state/unpacked" "$ROOT/cutover-state/unpack-started"; before="$(snap)"
run reset-cutover; rc=$?
reset_refused "with no unpack-started or unpacked marker and files in the targets" 'refused: no unpack-started or unpacked marker'
reset_setup; rm -f "$ROOT/cutover-state/unpacked" "$ROOT/cutover-state/unpack-started"
rm -rf "$ROOT/backup/sub" "$ROOT/backup/STATUS" "$ROOT/openldap-backup/STATUS" "$ROOT/openldap-backup/.dotfile"; before="$(snap)"
run reset-cutover; rc=$?
[ "$rc" -eq 0 ] && ! grep -q '^docker run' "$T/log" && [ "$(snap)" = "$before" ] && echo "$OUT" | grep -q 'nothing to do' \
  && ok "reset-cutover with no unpack marker and empty targets: a no-op (0), no docker run, nothing changed" || bad "reset-cutover no marker empty" "rc=$rc; $OUT"
# No target at all: nothing to empty, no docker run, no target made.
unpack_setup
run reset-cutover; rc=$?
[ "$rc" -eq 0 ] && ! grep -q '^docker run' "$T/log" && [ ! -e "$ROOT/backup" ] && [ ! -e "$ROOT/openldap-backup" ] && cut_kept \
  && ok "reset-cutover: no target yet: succeeds, no docker run, none made" || bad "reset-cutover no targets" "rc=$rc; $OUT"
# The refusals, each before anything changes.
reset_setup; before="$(snap)"
STUB_HOST=test01 run reset-cutover; rc=$?
[ ! -s "$T/log" ] || bad "reset-cutover on a replica called docker" "$(cat "$T/log")"
reset_refused "on a replica (no docker call at all)" 'reset-cutover: refused: not on a replica (test01)'
for m in restored-openldap restored-keycloak; do
  reset_setup; echo done > "$ROOT/cutover-state/$m"; before="$(snap)"
  run reset-cutover; rc=$?
  reset_refused "with $m" "refused: .*/$m exists"
done
reset_setup; echo done > "$ROOT/cutover-state/cutover-done"; before="$(snap)"
run reset-cutover; rc=$?
reset_refused "with cutover-done" 'refused: .*/cutover-done exists (the cutover is done)'
reset_setup; before="$(snap)"
STUB_RESTORED_CT=1 run reset-cutover; rc=$?
reset_refused "with a restored container" 'an openldap, keycloak or backup one-shot container exists'
reset_setup; before="$(snap)"
STUB_OPS_CT=1 run reset-cutover; rc=$?
reset_refused "with an ops one-shot's container" 'an openldap, keycloak or backup one-shot container exists'
reset_setup; before="$(snap)"
STUB_PS_FAIL=1 run reset-cutover; rc=$?
reset_refused "when compose ps fails" 'docker compose ps for openldap, keycloak and the backup one-shots failed'
for tgt in backup openldap-backup cutover-state; do
  reset_setup; mv "$ROOT/$tgt" "$ROOT/$tgt.real"; ln -s "$ROOT/$tgt.real" "$ROOT/$tgt"; before="$(snap)"
  run reset-cutover; rc=$?
  [ ! -e "$ROOT/$tgt.real/.lock" ] && [ ! -s "$T/log" ] || rc=99
  reset_refused "with $tgt a symlink (no docker call at all)" "refused: $ROOT/$tgt is a symlink"
done
# One cutover switch at a time: with cutover-state/.lock held by another open (fd 7 here, locked by
# the flock stub: a real flock(2)), each switch refuses (3) with no docker or curl call, nothing changed.
reset_setup; before="$(snap)"
exec 7> "$ROOT/cutover-state/.lock"
if "$T/bin/flock" -n 7; then
  for sw in reset-cutover cutover-clean "fetch-bundle $CUT_VER" "unpack-bundle $UNP_M $UNP_K $UNP_O" restore-keycloak restore-openldap start-openldap start-keycloak configure check-reset-off check-mail-off count-check cutover-done restore-mirror restore-mirror-accept-age reset-mirror mirror-check rollback-stop rollback-reset; do
    # shellcheck disable=SC2086
    run $sw; rc=$?
    [ "$rc" -eq 3 ] && echo "$OUT" | grep -q "${sw%% *}: refused: another cutover switch is running" && [ ! -s "$T/log" ] \
      && [ "$(snap)" = "$before" ] && ok "${sw%% *} with the cutover lock held: refused (3), no call, nothing changed" \
      || bad "${sw%% *} lock held" "rc=$rc; $OUT; $(cat "$T/log")"
  done
else
  bad "the test could not take the cutover lock"
fi
exec 7>&-
run reset-cutover; rc=$?
[ "$rc" -eq 0 ] && targets_reset && ok "reset-cutover once the lock is released: runs (0)" || bad "reset-cutover after the lock" "rc=$rc; $OUT"
reset_setup; before="$(snap)"
run verify reset-cutover; rc=$?
reset_refused "combined with another switch" 'reset-cutover: refused: run it alone'
reset_setup; before="$(snap)"
run reset-cutover extra; rc=$?
[ "$rc" -eq 2 ] && echo "$OUT" | grep -q 'usage: reset-cutover (no ARG)' && [ ! -s "$T/log" ] && [ "$(snap)" = "$before" ] \
  && ok "reset-cutover with an ARG: usage (2), nothing changed" || bad "reset-cutover ARG" "rc=$rc; $OUT"
# The mirror path (asyla #1101, review R2): with any mirror-path marker (a file, or a dangling
# symlink), fetch-bundle, unpack-bundle, reset-cutover and cutover-clean each refuse (3) with no
# docker or curl call and nothing changed (the bundle and both targets' files kept).
for mk in mirror-restored-openldap mirror-restored-keycloak mirror-checked "mirror-checked link"; do
  reset_setup; rm -f "$ROOT/cutover-state/fetched" "$ROOT/cutover-state/unpacked" "$ROOT/cutover-state/unpack-started"
  if [ "$mk" = "mirror-checked link" ]; then ln -s "$ROOT/nowhere" "$ROOT/cutover-state/mirror-checked"; mk=mirror-checked
  else echo "date 2026-11-21T00:00:00Z" > "$ROOT/cutover-state/$mk"; fi
  before="$(snap)"
  for sw in "fetch-bundle $CUT_VER" "unpack-bundle $UNP_M $UNP_K $UNP_O" reset-cutover cutover-clean; do
    # shellcheck disable=SC2086
    run $sw </dev/null; rc=$?
    [ "$rc" -eq 3 ] && echo "$OUT" | grep -qF "${sw%% *}: refused: $ROOT/cutover-state/$mk exists (cutover-state/ is on the mirror path" \
      && [ ! -s "$T/log" ] && [ "$(snap)" = "$before" ] \
      && ok "${sw%% *} with $mk$([ -L "$ROOT/cutover-state/$mk" ] && echo ' (a dangling symlink)'): refused (3), no call, nothing changed" \
      || bad "${sw%% *} with $mk" "rc=$rc; $OUT; $(cat "$T/log")"
  done
done
# The image missing: empty targets succeed; a target holding files fails (1), files kept, marker gone.
reset_setup; rm -rf "$ROOT/backup"/* "$ROOT/backup/sub" "$ROOT/openldap-backup"/* "$ROOT/openldap-backup/.dotfile"
mkdir -p "$ROOT/backup/lost+found"
STUB_CUT_MISSING=1 run reset-cutover; rc=$?
[ "$rc" -eq 0 ] && ! grep -q '^docker run' "$T/log" && no_unp_markers && cut_kept \
  && echo "$OUT" | grep -q 'both targets are empty already' \
  && ok "reset-cutover, image missing, targets empty: succeeds, no docker run, no unpacked or unpack-started marker" || bad "reset-cutover image missing empty" "rc=$rc; $OUT; $(ls -A "$ROOT/backup" "$ROOT/openldap-backup")"
reset_setup
STUB_CUT_MISSING=1 run reset-cutover; rc=$?
[ "$rc" -eq 1 ] && echo "$OUT" | grep -q 'run cutover-clean and fetch-bundle VERSION (it pulls the image), then reset-cutover again' \
  && ! grep -q '^docker run' "$T/log" && [ ! -e "$ROOT/cutover-state/unpacked" ] && [ -f "$ROOT/backup/sub/file" ] \
  && [ -f "$ROOT/openldap-backup/STATUS" ] && cut_kept && [ -f "$ROOT/cutover-state/unpack-started" ] \
  && ok "reset-cutover, image missing, targets holding files: fails (1), run fetch-bundle, files kept, no unpacked marker, unpack-started kept" \
  || bad "reset-cutover image missing files" "rc=$rc; $OUT"
# A find that leaves files: the check afterwards fails it (1).
reset_setup
STUB_FIND_RC=1 run reset-cutover; rc=$?
[ "$rc" -eq 1 ] && echo "$OUT" | grep -q 'a target still holds files (find exit 1)' && [ ! -e "$ROOT/cutover-state/unpacked" ] \
  && [ -f "$ROOT/cutover-state/unpack-started" ] \
  && ok "reset-cutover: a target not empty afterwards fails it (1), unpack-started kept" || bad "reset-cutover check after" "rc=$rc; $OUT"

# cutover-clean: the bundle and temp downloads go, the fetched marker stays (its temp file goes); twice is the same; nothing else touched.
reset_setup
echo part > "$ROOT/cutover/.bundle.Ab12Cd"; echo part > "$ROOT/cutover-state/.fetched.Ab12Cd"
for pass in 1 2; do
  run cutover-clean; rc=$?
  [ "$rc" -eq 0 ] && [ -z "$(ls -A "$ROOT/cutover")" ] \
    && [ "$(ls -A "$ROOT/cutover-state" | grep -vxF .lock | LC_ALL=C sort | tr '\n' ' ')" = "fetched unpack-started unpacked " ] \
    && [ "$(cat "$ROOT/cutover-state/unpacked")" = "$UNP_LINES" ] && [ -f "$ROOT/backup/sub/file" ] && [ ! -s "$T/log" ] \
    && ok "cutover-clean (run $pass): no bundle or temp file; fetched, unpack-started, unpacked and the targets kept; no docker call" \
    || bad "cutover-clean run $pass" "rc=$rc; $OUT; $(ls -A "$ROOT/cutover" "$ROOT/cutover-state")"
done
reset_host
run cutover-clean; rc=$?
[ "$rc" -eq 0 ] && [ ! -s "$T/log" ] && ok "cutover-clean on a host with no cutover dirs: succeeds" || bad "cutover-clean empty host" "rc=$rc; $OUT"
reset_setup; before="$(snap)"
STUB_HOST=test01 run cutover-clean; rc=$?
[ "$rc" -eq 3 ] && echo "$OUT" | grep -q 'cutover-clean: refused: not on a replica (test01)' && [ ! -s "$T/log" ] && [ "$(snap)" = "$before" ] \
  && ok "cutover-clean on a replica: refused (3), nothing changed" || bad "cutover-clean replica" "rc=$rc; $OUT"
reset_setup; before="$(snap)"
run cutover-clean extra; rc=$?
[ "$rc" -eq 2 ] && [ "$(snap)" = "$before" ] && ok "cutover-clean with an ARG: usage (2), nothing changed" || bad "cutover-clean ARG" "rc=$rc; $OUT"
run verify cutover-clean; rc=$?
[ "$rc" -eq 3 ] && echo "$OUT" | grep -q 'cutover-clean: refused: run it alone' && [ "$(snap)" = "$before" ] \
  && ok "cutover-clean combined with another switch: refused (3)" || bad "cutover-clean combined" "rc=$rc; $OUT"
reset_setup; echo done > "$ROOT/cutover-state/cutover-done"; before="$(snap)"
run cutover-clean; rc=$?
[ "$rc" -eq 3 ] && echo "$OUT" | grep -q 'cutover-clean: refused: .*/cutover-done exists' && [ ! -s "$T/log" ] && [ "$(snap)" = "$before" ] \
  && ok "cutover-clean with cutover-done: refused (3), nothing changed" || bad "cutover-clean cutover-done" "rc=$rc; $OUT"

# cutover_gate: each switch's markers; a missing one is named (3); all present, the switch's next check refuses (3).
gate_case() {   # gate_case SWITCH "MARKERS" MISSING|pass (GATE_UNPACKED: unpacked's content; GATE_EMPTY: a marker written empty; GATE_CONF: configured's lines after its date)
  local m pat
  reset_host; mkdir -p "$ROOT/cutover-state"
  printf 'version %s\nsha256 %s\n' "$CUT_VER" "$BODY_SUM" > "$ROOT/cutover-state/fetched"
  for m in $2; do
    if [ "$m" = "${GATE_EMPTY:-}" ]; then : > "$ROOT/cutover-state/$m"
    elif [ "$m" = unpacked ]; then printf '%s\n' "${GATE_UNPACKED-$UNP_LINES}" > "$ROOT/cutover-state/$m"
    elif [ "$m" = started-openldap ]; then printf 'date 2026-11-16T00:00:00Z\n%s\n' "${GATE_BIND-admin-bind ok}" > "$ROOT/cutover-state/$m"
    elif [ "$m" = configured ]; then printf 'date 2026-11-16T00:00:00Z\n%s\n' "${GATE_CONF-$'apply ok\nreconcile ok'}" > "$ROOT/cutover-state/$m"
    elif [ "$m" = counted ]; then printf 'date 2026-11-16T00:00:00Z\nmanifests-sha256 %s\n%s\n' "$UNP_M" "${GATE_COUNTED-counts equal}" > "$ROOT/cutover-state/$m"
    elif [ "$m" = reset-off ]; then printf 'date 2026-11-16T00:00:00Z\n%s\n' "${GATE_RESETOFF-resetPasswordAllowed false}" > "$ROOT/cutover-state/$m"
    elif [[ $m == restored-* ]]; then printf 'date 2026-11-16T00:00:00Z\nmanifests-sha256 %s\n' "$UNP_M" > "$ROOT/cutover-state/$m"
    else echo "started from the stand-in bundle" > "$ROOT/cutover-state/$m"; fi
  done
  run "$1"; rc=$?
  # A switch past its gate goes on to its own checks (keycloak-db's or keycloak's health, stdin:
  # empty here, or a terminal), each a refusal (3) with no up or run; configure's, check-reset-off's,
  # check-mail-off's (realm mode) and cutover-done's is keycloak's (openldap is running and healthy
  # in the stub).
  if [ "$3" != pass ]; then pat="$1: refused: cutover marker missing or invalid: $3 ("
  elif [ "$1" = configure ] || [ "$1" = check-reset-off ] || [ "$1" = check-mail-off ] || [ "$1" = cutover-done ]; then pat="$1: refused: keycloak is not running"
  else pat="$1: refused: "; fi
  [ "$rc" -eq 3 ] && echo "$OUT" | grep -qF -- "$pat" && { [ "$3" != pass ] || ! echo "$OUT" | grep -q 'marker missing'; } \
    && { [ ! -s "$T/log" ] || { [ "$3" = pass ] && ! grep -qE ' up | run |exec -i' "$T/log"; }; } \
    && ok "cutover_gate $1 with [${2}]: $([ "$3" = pass ] && echo 'passes, then refused later (3), no up or run' || echo "names $3 (3), no docker call")" \
    || bad "cutover_gate $1 [$2]" "rc=$rc; $OUT; $(cat "$T/log")"
}
gate_case start-openldap "" "unpacked restored-openldap"
gate_case start-openldap "unpacked restored-keycloak" "restored-openldap"
gate_case start-openldap "restored-openldap restored-keycloak" "unpacked"
gate_case start-openldap "unpacked restored-openldap" pass
gate_case start-keycloak "" "unpacked restored-keycloak started-openldap"
gate_case start-keycloak "unpacked restored-openldap started-openldap" "restored-keycloak"
gate_case start-keycloak "restored-keycloak restored-openldap started-openldap" "unpacked"
gate_case start-keycloak "unpacked restored-keycloak" "started-openldap"
gate_case start-keycloak "unpacked restored-keycloak started-openldap" pass
GATE_BIND="admin-bind failed" gate_case start-keycloak "unpacked restored-keycloak started-openldap" "started-openldap (no admin-bind ok)"
GATE_EMPTY=started-openldap gate_case start-keycloak "unpacked restored-keycloak started-openldap" "started-openldap (empty)"
CONF_ALL="restored-openldap restored-keycloak started-openldap started-keycloak"
gate_case configure "" "$CONF_ALL"
for m in $CONF_ALL; do
  gate_case configure "unpacked $(echo " $CONF_ALL " | sed "s/ $m / /; s/^ //; s/ $//")" "$m"
done
gate_case configure "$CONF_ALL" pass
GATE_BIND="admin-bind failed" gate_case configure "$CONF_ALL" "started-openldap (no admin-bind ok)"
GATE_EMPTY=started-keycloak gate_case configure "$CONF_ALL" "started-keycloak (empty)"
# A marker that is there but not valid: an empty unpacked, an unpacked with no or another version
# than fetched's, an empty restored-* marker.
GATE_EMPTY=unpacked gate_case start-openldap "unpacked restored-openldap" "unpacked (empty)"
GATE_UNPACKED="manifests-sha256 $UNP_M" gate_case start-keycloak "unpacked restored-keycloak started-openldap" "unpacked (version '' is not fetched's '$CUT_VER')"
GATE_UNPACKED="version m5-fedcba987654" gate_case start-openldap "unpacked restored-openldap" "unpacked (version 'm5-fedcba987654' is not fetched's '$CUT_VER')"
GATE_EMPTY=restored-openldap gate_case start-openldap "unpacked restored-openldap" "restored-openldap (empty)"
GATE_EMPTY=restored-keycloak gate_case configure "$CONF_ALL" "restored-keycloak (empty)"
# check-reset-off: configure's markers and configured (with apply ok and reconcile ok).
RO_ALL="$CONF_ALL configured"
gate_case check-reset-off "" "$RO_ALL"
for m in $RO_ALL; do
  gate_case check-reset-off "$(echo " $RO_ALL " | sed "s/ $m / /; s/^ //; s/ $//")" "$m"
done
GATE_CONF="apply ok" gate_case check-reset-off "$RO_ALL" "configured (no apply ok and reconcile ok)"
GATE_EMPTY=configured gate_case check-reset-off "$RO_ALL" "configured (empty)"
gate_case check-reset-off "$RO_ALL" pass
# check-mail-off in realm mode (configured present, as a file): check-reset-off's markers. With no
# configured it is without-realm mode and takes no gate (its own tests below).
for m in $CONF_ALL; do
  gate_case check-mail-off "$(echo " $RO_ALL " | sed "s/ $m / /; s/^ //; s/ $//")" "$m"
done
GATE_CONF="apply ok" gate_case check-mail-off "$RO_ALL" "configured (no apply ok and reconcile ok)"
GATE_EMPTY=configured gate_case check-mail-off "$RO_ALL" "configured (empty)"
gate_case check-mail-off "$RO_ALL" pass
# cutover-done: unpacked, both restored-*, both started-*, configured (with apply ok and reconcile
# ok), reset-off (with resetPasswordAllowed false) and counted (with counts equal). count-check's
# gate (the same less counted) is in the backup test.
DONE_ALL="unpacked $CONF_ALL configured reset-off counted"
for m in $DONE_ALL; do
  gate_case cutover-done "$(echo " $DONE_ALL " | sed "s/ $m / /; s/^ //; s/ $//")" "$m"
done
GATE_RESETOFF="resetPasswordAllowed true" gate_case cutover-done "$DONE_ALL" "reset-off (no resetPasswordAllowed false)"
GATE_EMPTY=reset-off gate_case cutover-done "$DONE_ALL" "reset-off (empty)"
GATE_CONF="apply ok" gate_case cutover-done "$DONE_ALL" "configured (no apply ok and reconcile ok)"
GATE_COUNTED="counts differ" gate_case cutover-done "$DONE_ALL" "counted (no counts equal)"
GATE_EMPTY=counted gate_case cutover-done "$DONE_ALL" "counted (empty)"
gate_case cutover-done "$DONE_ALL" pass

# Under xtrace (SHELLOPTS=xtrace inherited, or bash -x): traced up to the read, the value in no
# output, argv or file; unpack still gets it.
for mode in SHELLOPTS bash-x; do
  unpack_setup
  if [ "$mode" = SHELLOPTS ]; then
    UNP_EXTRA="SHELLOPTS=xtrace" unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
  else
    LEAF_BASH_X=1 unpack_run unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
  fi
  [ "$rc" -eq 0 ] && grep -q '^+.*do_unpack_bundle' <<< "$OUT" && unpacked_ok && no_value \
    && ok "unpack-bundle under xtrace ($mode): traced up to the read, the value in no trace, argv or file; unpacked" \
    || bad "unpack-bundle xtrace $mode" "rc=$rc; leaked=$(grep -cF -- "$LEAF_VAL" <<< "$OUT"); $(grep -c '^+' <<< "$OUT") trace lines; $(cat "$T/log")"
done

# --- restore-openldap and restore-keycloak: the M5 restores (cutover step 5) ---
# Neither restore takes a value (theOrg #1891): keycloak-backup reaches keycloak-db over its socket
# volume, and each restore's stdin is /dev/null (the stub logs `STDIN 0`). The runs still get
# $LEAF_VAL as one line on the script's stdin, which no switch here reads: it must reach no restore,
# environment, argv, log, output or file under the host's dirs. The setup is what unpack-bundle
# leaves (reset_setup: the unpacked marker, files in both targets).
KC_RESTORE="docker compose -f compose.yml -f compose.keycloak-spiffe.yml --profile ops run --rm -T keycloak-backup restore"
OL_RESTORE="docker compose -f compose.yml -f compose.keycloak-spiffe.yml --profile ops run --rm -T openldap-backup restore"
# rest_run SWITCH...: leaf_run with keycloak-db running and healthy unless REST_EXTRA (more
# NAME=value words) is set, which replaces STUB_DB_RUNNING=1.
rest_run() {
  LEAF_EXTRA="${REST_EXTRA-STUB_DB_RUNNING=1}" leaf_run "$@"
}
restored_ok() {   # restored_ok MARKER: two lines (a UTC date, the unpacked manifests-sha256), no temp marker
  local f="$ROOT/cutover-state/$1"
  [ -f "$f" ] && [ "$(wc -l < "$f" | tr -d ' ')" -eq 2 ] \
    && grep -qE '^date [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' "$f" \
    && [ "$(sed -n 2p "$f")" = "manifests-sha256 $UNP_M" ] \
    && [ -z "$(ls -A "$ROOT/cutover-state" | grep '^\.' | grep -vxF .lock)" ]
}
kc_ok() {   # one restore run, the contract's argv; no secret name in its env; empty stdin
  [ "$(grep -c ' run ' "$T/log")" -eq 1 ] && grep -qxF "$KC_RESTORE" "$T/log" && grep -qx 'RESTENV' "$T/log" \
    && grep -qx 'MOUNT unset' "$T/log" && grep -qx 'STDIN 0' "$T/log"
}
ol_ok() {   # one restore run, the exact argv; OPENLDAP_BACKUP_CONFIG_MOUNT=rw; no secret name; empty stdin
  [ "$(grep -c ' run ' "$T/log")" -eq 1 ] && grep -qxF "$OL_RESTORE" "$T/log" && grep -qx 'RESTENV' "$T/log" \
    && grep -qx 'MOUNT rw' "$T/log" && grep -qx 'STDIN 0' "$T/log"
}
rest_refused() {   # rest_refused CODE SWITCH WHAT PATTERN: that exit, PATTERN in the output, no docker run, nothing changed
  [ "$rc" -eq "$1" ] && echo "$OUT" | grep -q -- "$4" && ! grep -q ' run ' "$T/log" && ! grep -q '^RESTENV' "$T/log" \
    && [ "$(snap)" = "$before" ] && no_value \
    && ok "$2 $3: refused ($1), no docker run, nothing changed" || bad "$2 $3" "rc=$rc; $OUT; $(cat "$T/log")"
}

# The happy paths. restore-openldap with keycloak-db not running (it need not run).
reset_setup
REST_EXTRA="" rest_run restore-openldap; rc=$?
[ "$rc" -eq 0 ] && ol_ok && restored_ok restored-openldap && [ ! -e "$ROOT/cutover-state/restored-keycloak" ] \
  && ! grep -q 'ps -q keycloak-db' "$T/log" && no_value \
  && ok "restore-openldap: the exact compose run, OPENLDAP_BACKUP_CONFIG_MOUNT=rw, no secret, empty stdin; restored-openldap (date, manifests-sha256)" \
  || bad "restore-openldap happy" "rc=$rc; $OUT; $(cat "$T/log")"
before="$(snap)"
run reset-cutover; rc=$?
reset_refused "after restore-openldap wrote restored-openldap" "refused: .*/restored-openldap exists"
before="$(snap)"
rest_run restore-openldap; rc=$?
rest_refused 3 restore-openldap "a second time (its own marker)" 'restored-openldap exists (already restored'
reset_setup
rest_run restore-keycloak; rc=$?
[ "$rc" -eq 0 ] && kc_ok && restored_ok restored-keycloak && [ ! -e "$ROOT/cutover-state/restored-openldap" ] && no_value \
  && ok "restore-keycloak: the contract's compose run, empty stdin, no secret name in its env; restored-keycloak (date, manifests-sha256)" \
  || bad "restore-keycloak happy" "rc=$rc; $OUT; $(cat "$T/log")"
before="$(snap)"
run reset-cutover; rc=$?
reset_refused "after restore-keycloak wrote restored-keycloak" "refused: .*/restored-keycloak exists"
before="$(snap)"
rest_run restore-keycloak; rc=$?
rest_refused 3 restore-keycloak "a second time (its own marker)" 'restored-keycloak exists (already restored'
# Each restores alone: the other's marker is no bar.
reset_setup; echo done > "$ROOT/cutover-state/restored-openldap"
rest_run restore-keycloak; rc=$?
[ "$rc" -eq 0 ] && kc_ok && restored_ok restored-keycloak \
  && ok "restore-keycloak after restore-openldap: runs (0)" || bad "restore-keycloak after openldap" "rc=$rc; $OUT"

# The restore's own exit passes through (3: a target not empty; 2: mount or usage; 1: failed), no marker.
for sw in restore-openldap restore-keycloak; do
  for code in 1 2 3; do
    reset_setup
    REST_EXTRA="STUB_DB_RUNNING=1 STUB_RESTORE_RC=$code" rest_run "$sw"; rc=$?
    [ "$rc" -eq "$code" ] && grep -q '^RESTENV' "$T/log" && [ ! -e "$ROOT/cutover-state/restored-${sw#restore-}" ] \
      && echo "$OUT" | grep -q "$sw: the restore exited $code" && no_value \
      && grep -qx 'STDIN 0' "$T/log" \
      && ok "$sw: the restore's exit $code passed through, no marker" || bad "$sw exit $code" "rc=$rc; $OUT; $(cat "$T/log")"
  done
done

# The refusals both share: each exits 3 (2 for an ARG) with no docker run and nothing changed.
for sw in restore-openldap restore-keycloak; do
  own="restored-${sw#restore-}"
  reset_setup; before="$(snap)"
  STUB_HOST=test01 rest_run "$sw"; rc=$?
  [ ! -s "$T/log" ] || bad "$sw on a replica called docker" "$(cat "$T/log")"
  rest_refused 3 "$sw" "on a replica" "$sw: refused: not on a replica (test01)"
  reset_setup; rm -f "$ROOT/cutover-state/unpacked"; before="$(snap)"
  rest_run "$sw"; rc=$?
  rest_refused 3 "$sw" "with no unpacked marker (the gate)" "$sw: refused: cutover marker missing or invalid: unpacked ("
  reset_setup; : > "$ROOT/cutover-state/unpacked"; before="$(snap)"
  rest_run "$sw"; rc=$?
  rest_refused 3 "$sw" "with an empty unpacked marker (the gate)" "$sw: refused: cutover marker missing or invalid: unpacked (empty)"
  reset_setup; printf '%s\n' "${UNP_LINES/version $CUT_VER/version m5-fedcba987654}" > "$ROOT/cutover-state/unpacked"; before="$(snap)"
  rest_run "$sw"; rc=$?
  rest_refused 3 "$sw" "with an unpacked version not fetched's (the gate)" "unpacked (version 'm5-fedcba987654' is not fetched's"
  reset_setup; printf '%s\n' "${UNP_LINES/manifests-sha256 $UNP_M/manifests-sha256 short}" > "$ROOT/cutover-state/unpacked"; before="$(snap)"
  rest_run "$sw"; rc=$?
  rest_refused 3 "$sw" "with an unpacked manifests-sha256 not 64 hex" "unpacked (manifests-sha256 'short' is not 64 hex)"
  reset_setup; echo done > "$ROOT/cutover-state/$own"; before="$(snap)"
  rest_run "$sw"; rc=$?
  rest_refused 3 "$sw" "with $own present" "$own exists (already restored"
  reset_setup; echo done > "$ROOT/cutover-state/cutover-done"; before="$(snap)"
  rest_run "$sw"; rc=$?
  rest_refused 3 "$sw" "with cutover-done present" "cutover-done exists (the cutover is done)"
  for tgt in backup openldap-backup cutover-state; do
    reset_setup; mv "$ROOT/$tgt" "$ROOT/$tgt.real"; ln -s "$ROOT/$tgt.real" "$ROOT/$tgt"; before="$(snap)"
    rest_run "$sw"; rc=$?
    rest_refused 3 "$sw" "with $tgt a symlink" "$ROOT/$tgt is a symlink"
  done
  reset_setup; before="$(snap)"
  rest_run "$sw" extra; rc=$?
  rest_refused 2 "$sw" "with an ARG" "usage: $sw (no ARG)"
  for order in "up $sw" "verify $sw"; do
    reset_setup; before="$(snap)"
    # shellcheck disable=SC2086
    rest_run $order; rc=$?
    rest_refused 3 "$sw" "combined (${order%% *} first)" "$sw: refused: run it alone"
  done
done

# restore-keycloak's own refusals: IDP_KEYCLOAK_DB_PASSWORD in its environment (set, or set empty:
# recorded as KCDB_IN_ENV and unset before any child runs), keycloak-db not running or not healthy.
for how in set empty; do
  if [ "$how" = set ]; then e="IDP_KEYCLOAK_DB_PASSWORD=$LEAF_VAL"; else e="IDP_KEYCLOAK_DB_PASSWORD="; fi
  reset_setup; before="$(snap)"
  REST_EXTRA="STUB_DB_RUNNING=1 $e" rest_run restore-keycloak; rc=$?
  [ ! -s "$T/log" ] || bad "restore-keycloak with the name in its env called docker" "$(cat "$T/log")"
  rest_refused 3 restore-keycloak "with IDP_KEYCLOAK_DB_PASSWORD in its environment ($how)" \
    'restore-keycloak: refused: IDP_KEYCLOAK_DB_PASSWORD is set in the environment'
done
reset_setup; before="$(snap)"
REST_EXTRA="" rest_run restore-keycloak; rc=$?
rest_refused 3 restore-keycloak "with keycloak-db not running" 'restore-keycloak: refused: keycloak-db is not running, not running and healthy'
reset_setup; before="$(snap)"
REST_EXTRA="STUB_DB_RUNNING=1 STUB_DB_HEALTH=starting" rest_run restore-keycloak; rc=$?
rest_refused 3 restore-keycloak "with keycloak-db starting" 'restore-keycloak: refused: keycloak-db is starting'
# It reads no stdin: an empty one, or a terminal, is no bar; keycloak-backup's stdin is still empty.
reset_setup
LEAF_STDIN= rest_run restore-keycloak; rc=$?
[ "$rc" -eq 0 ] && kc_ok && restored_ok restored-keycloak && no_value \
  && ok "restore-keycloak with an empty stdin: runs (0), reads nothing; restored-keycloak" \
  || bad "restore-keycloak empty stdin" "rc=$rc; $OUT; $(cat "$T/log")"
reset_setup
STUB_DB_RUNNING=1 tty_run restore-keycloak; rc=$?
[ "$rc" -eq 0 ] && kc_ok && restored_ok restored-keycloak \
  && ok "restore-keycloak with a terminal on stdin: runs (0), reads nothing; restored-keycloak" \
  || bad "restore-keycloak terminal" "rc=$rc; $OUT; $(cat "$T/log")"

# Under xtrace (SHELLOPTS=xtrace inherited, or bash -x): traced, nothing read, the stdin line in no
# trace, argv or file; keycloak-backup's stdin empty.
for mode in SHELLOPTS bash-x; do
  reset_setup
  if [ "$mode" = SHELLOPTS ]; then
    REST_EXTRA="STUB_DB_RUNNING=1 SHELLOPTS=xtrace" rest_run restore-keycloak; rc=$?
  else
    LEAF_BASH_X=1 rest_run restore-keycloak; rc=$?
  fi
  [ "$rc" -eq 0 ] && grep -q '^+.*do_restore_keycloak' <<< "$OUT" && kc_ok && restored_ok restored-keycloak && no_value \
    && ok "restore-keycloak under xtrace ($mode): traced, nothing read, the stdin line in no trace, argv or file; restored" \
    || bad "restore-keycloak xtrace $mode" "rc=$rc; leaked=$(grep -cF -- "$LEAF_VAL" <<< "$OUT"); $(grep -c '^+' <<< "$OUT") trace lines; $(cat "$T/log")"
done

# --- init-db (theOrg #1891): keycloak-db's value, once, on stdin, into an empty data dir ---
# The value is $KCDB_MARK, a plain stand-in word made at run time, as one line on stdin. It reaches
# the init start's environment alone (the stub writes that call's POSTGRES_PASSWORD to $T/kcdb-in,
# a temp file read only by the checks, and each up call's names to $T/upenvs/N); never a log, an
# argv, the output or a file under the host's dirs. keycloak-db/ exists, so the PG_VERSION check runs.
KCDB_MARK="kcdb-stdin-marker-$$"
idb_setup() { reset_host; mkdir -p "$ROOT/keycloak-db"; rm -rf "$T/upenvs" "$T/kcdb-in"; }
no_marker() {   # $KCDB_MARK in no output, docker argv or log, or file under the host's dirs
  ! grep -qF -- "$KCDB_MARK" <<< "$OUT" && ! grep -qF -- "$KCDB_MARK" "$T/log" \
    && ! grep -rqF -- "$KCDB_MARK" "$T/dl" "$T/systemd" "$T/home"
}
idb_refused() {   # idb_refused WHAT PATTERN: exit 3, PATTERN in the output, no up, no value anywhere
  [ "$rc" -eq 3 ] && echo "$OUT" | grep -q -- "$2" && ! grep -q ' up ' "$T/log" && [ ! -e "$T/upenvs" ] \
    && [ ! -e "$T/kcdb-in" ] && no_marker \
    && ok "init-db $1: refused (3), no compose up, the value nowhere" || bad "init-db $1" "rc=$rc; $OUT; $(cat "$T/log")"
}
IDB_ENV="STUB_DB_RUNNING=1 STUB_UP_ENVS=$T/upenvs STUB_PW_FILE=$T/kcdb-in"

# A data dir that is not empty (initialised, other) or cannot be checked: refused before the read.
for st in initialised other fail; do
  idb_setup
  if [ "$st" = fail ]; then want="is not checkable, not empty"; else want="is $st, not empty"; fi
  LEAF_STDIN="$KCDB_MARK"$'\n' LEAF_EXTRA="$IDB_ENV STUB_KCDB_STATE=$st" leaf_run init-db; rc=$?
  idb_refused "with keycloak-db/ $st" "init-db: refused: .*/keycloak-db $want; init-db only initialises an empty data dir"
done
# IDP_KEYCLOAK_DB_PASSWORD in its environment (set, or set empty): refused before any docker call.
for how in set empty; do
  idb_setup
  if [ "$how" = set ]; then e="IDP_KEYCLOAK_DB_PASSWORD=$KCDB_MARK"; else e="IDP_KEYCLOAK_DB_PASSWORD="; fi
  LEAF_STDIN="$KCDB_MARK"$'\n' LEAF_EXTRA="$IDB_ENV STUB_KCDB_STATE=empty $e" leaf_run init-db; rc=$?
  [ ! -s "$T/log" ] || bad "init-db with the name in its env called docker" "$(cat "$T/log")"
  idb_refused "with IDP_KEYCLOAK_DB_PASSWORD in its environment ($how)" \
    'init-db: refused: IDP_KEYCLOAK_DB_PASSWORD is set in the environment'
done
# An empty stdin, or an empty line: refused after the checks, before any network, dir or up.
for in_how in empty empty-line; do
  idb_setup
  if [ "$in_how" = empty ]; then in_v=""; else in_v=$'\n'; fi
  LEAF_STDIN="$in_v" LEAF_EXTRA="$IDB_ENV STUB_KCDB_STATE=empty" leaf_run init-db; rc=$?
  idb_refused "with an $in_how stdin" 'init-db: refused: no database password read on stdin'
done

# On an empty dir: the init start (init file, --force-recreate, POSTGRES_PASSWORD in its environment
# alone), then the recreate with neither; the value in no log, argv, output or file.
idb_setup
LEAF_STDIN="$KCDB_MARK"$'\n' LEAF_EXTRA="$IDB_ENV STUB_KCDB_STATE=empty" leaf_run init-db; rc=$?
starts="$(grep -E '^docker compose .* (up|run|start|create)( |$)' "$T/log" | sed -E 's/^docker compose -f compose.yml -f compose.keycloak-spiffe.yml //')"
first="$(sed -n 1p <<< "$starts")"; second="$(sed -n 2p <<< "$starts")"
[ "$rc" -eq 0 ] && [ "$(wc -l <<< "$starts" | tr -d ' ')" -eq 2 ] \
  && [ "$first" = "-f compose.keycloak-db-init.yml up -d --no-deps --force-recreate --wait --wait-timeout 120 keycloak-db" ] \
  && grep -qx POSTGRES_PASSWORD "$T/upenvs/1" 2>/dev/null && [ "$(cat "$T/kcdb-in" 2>/dev/null)" = "$KCDB_MARK" ] \
  && grep -qx 'SET POSTGRES_PASSWORD' "$T/log" && [ "$(grep -c '^SET ' "$T/log")" -eq 1 ] \
  && echo "$OUT" | grep -q 'init-db: keycloak-db initialised; its environment names no POSTGRES_PASSWORD' \
  && ok "init-db on an empty dir: the first up carries compose.keycloak-db-init.yml and --force-recreate, POSTGRES_PASSWORD (the stdin line) in its environment alone" \
  || bad "init-db first up" "rc=$rc; $OUT; [$starts]; $(grep '^SET' "$T/log")"
[ "$second" = "up -d --no-deps --force-recreate --wait --wait-timeout 120 keycloak-db" ] \
  && [ -e "$T/upenvs/2" ] && ! grep -q POSTGRES_PASSWORD "$T/upenvs/2" && [ ! -e "$T/upenvs/3" ] \
  && ok "init-db: the second up (the recreate) has neither the init file nor POSTGRES_PASSWORD" \
  || bad "init-db second up" "[$second]; $(cat "$T/upenvs/2" 2>/dev/null | tr '\n' ' ')"
no_marker && ok "init-db: the stdin value is in no output, log, docker argv or file under the host's dirs" \
  || bad "init-db leaks the value" "$(grep -cF -- "$KCDB_MARK" "$T/log") log lines"
# Under xtrace (SHELLOPTS=xtrace inherited, or bash -x): the same, the value in no trace.
for mode in SHELLOPTS bash-x; do
  idb_setup
  if [ "$mode" = SHELLOPTS ]; then
    LEAF_STDIN="$KCDB_MARK"$'\n' LEAF_EXTRA="$IDB_ENV STUB_KCDB_STATE=empty SHELLOPTS=xtrace" leaf_run init-db; rc=$?
  else
    LEAF_BASH_X=1 LEAF_STDIN="$KCDB_MARK"$'\n' LEAF_EXTRA="$IDB_ENV STUB_KCDB_STATE=empty" leaf_run init-db; rc=$?
  fi
  [ "$rc" -eq 0 ] && grep -q '^+.*do_init_db' <<< "$OUT" && [ "$(cat "$T/kcdb-in" 2>/dev/null)" = "$KCDB_MARK" ] && no_marker \
    && ok "init-db under xtrace ($mode): traced up to the read, the value in no trace, argv or file; initialised" \
    || bad "init-db xtrace $mode" "rc=$rc; leaked=$(grep -cF -- "$KCDB_MARK" <<< "$OUT"); $(grep -c '^+' <<< "$OUT") trace lines"
done
# Under allexport (SHELLOPTS=allexport inherited, or bash -a): initialised as before, the value in no
# docker call's environment but the init up's POSTGRES_PASSWORD (#1891 review).
for mode in SHELLOPTS bash-a; do
  idb_setup; envleak_set "$KCDB_MARK"
  if [ "$mode" = SHELLOPTS ]; then
    LEAF_STDIN="$KCDB_MARK"$'\n' LEAF_EXTRA="$IDB_ENV STUB_KCDB_STATE=empty STUB_ENVLEAK=$T/envleak SHELLOPTS=allexport" leaf_run init-db; rc=$?
  else
    LEAF_BASH_A=1 LEAF_STDIN="$KCDB_MARK"$'\n' LEAF_EXTRA="$IDB_ENV STUB_KCDB_STATE=empty STUB_ENVLEAK=$T/envleak" leaf_run init-db; rc=$?
  fi
  [ "$rc" -eq 0 ] && grep -qx POSTGRES_PASSWORD "$T/upenvs/1" 2>/dev/null && ! grep -q POSTGRES_PASSWORD "$T/upenvs/2" 2>/dev/null \
    && [ "$(cat "$T/kcdb-in" 2>/dev/null)" = "$KCDB_MARK" ] && no_marker && envleak_ok \
    && echo "$OUT" | grep -q 'init-db: keycloak-db initialised; its environment names no POSTGRES_PASSWORD' \
    && ok "init-db under allexport ($mode): initialised; the value in no docker call's environment but the init up's POSTGRES_PASSWORD" \
    || bad "init-db allexport $mode" "rc=$rc; $OUT; $(cat "$T/envleak" 2>/dev/null | tr '\n' ' ')"
done

# More refusals, each exit 3 (2 for an ARG) with no compose up and the value nowhere: past
# cutover-done (pointing at restore-mirror and rollback-reset), on a replica, keycloak-db/ a symlink,
# the cutover lock held, keycloak-db's image missing, keycloak-db/ unreadable, a terminal on stdin.
idb_setup; mkdir -p "$ROOT/cutover-state"; echo done > "$ROOT/cutover-state/cutover-done"
LEAF_STDIN="$KCDB_MARK"$'\n' LEAF_EXTRA="$IDB_ENV STUB_KCDB_STATE=empty" leaf_run init-db; rc=$?
idb_refused "past cutover-done" 'init-db: refused: .*cutover-done exists (the cutover is done.*restore-mirror.*rollback-reset (it removes cutover-done), then init-db; nothing changed'
[ "$(cat "$ROOT/cutover-state/cutover-done")" = done ] || bad "init-db past cutover-done touched the marker"
idb_setup
STUB_HOST=test01 LEAF_STDIN="$KCDB_MARK"$'\n' LEAF_EXTRA="$IDB_ENV STUB_KCDB_STATE=empty" leaf_run init-db; rc=$?
idb_refused "on a replica" 'init-db: refused: not on a replica (test01)'
idb_setup; rmdir "$ROOT/keycloak-db"; mkdir -p "$ROOT/keycloak-db.real"; ln -s "$ROOT/keycloak-db.real" "$ROOT/keycloak-db"
LEAF_STDIN="$KCDB_MARK"$'\n' LEAF_EXTRA="$IDB_ENV STUB_KCDB_STATE=empty" leaf_run init-db; rc=$?
idb_refused "with keycloak-db/ a symlink" "init-db: refused: $ROOT/keycloak-db is a symlink"
idb_setup; mkdir -p "$ROOT/cutover-state"
exec 7> "$ROOT/cutover-state/.lock"
if "$T/bin/flock" -n 7; then
  LEAF_STDIN="$KCDB_MARK"$'\n' LEAF_EXTRA="$IDB_ENV STUB_KCDB_STATE=empty" leaf_run init-db; rc=$?
  idb_refused "with the cutover lock held" 'init-db: refused: another cutover switch is running'
else
  bad "the test could not take the cutover lock for init-db"
fi
exec 7>&-
idb_setup
LEAF_STDIN="$KCDB_MARK"$'\n' LEAF_EXTRA="$IDB_ENV STUB_KCDB_STATE=empty STUB_MISSING=1" leaf_run init-db; rc=$?
idb_refused "with keycloak-db's image missing" "init-db: refused: keycloak-db's image is missing here"
idb_setup
LEAF_STDIN="$KCDB_MARK"$'\n' LEAF_EXTRA="$IDB_ENV STUB_KCDB_STATE=unreadable" leaf_run init-db; rc=$?
idb_refused "with keycloak-db/ unreadable" 'init-db: refused: .*/keycloak-db could not be listed'
idb_setup
STUB_KCDB_STATE=empty tty_run init-db; rc=$?
idb_refused "with a terminal on stdin" 'init-db: refused: stdin is a terminal'
idb_setup
LEAF_STDIN="$KCDB_MARK"$'\n' LEAF_EXTRA="$IDB_ENV STUB_KCDB_STATE=empty" leaf_run init-db extra-arg; rc=$?
[ "$rc" -eq 2 ] && echo "$OUT" | grep -q 'init-db: usage: init-db (no ARG)' && [ ! -s "$T/log" ] && no_marker \
  && ok "init-db with an ARG: usage (2), no docker call, the value nowhere" || bad "init-db ARG" "rc=$rc; $OUT; $(cat "$T/log")"

# db_init's failures after the read, each exit 1 with its message and the value in no output, log,
# argv or file: the first up fails (no second); db_tcp_ready times out (no second up; the message
# names the plain up and the wipe of a dir left other); the second up fails; db_env_clean finds
# POSTGRES_PASSWORD still named.
idb_failed() {   # idb_failed WHAT PATTERN UPS: exit 1, PATTERN in the output, UPS up calls, no value anywhere
  [ "$rc" -eq 1 ] && echo "$OUT" | grep -q -- "$2" && [ "$(ls "$T/upenvs" 2>/dev/null | wc -l | tr -d ' ')" -eq "$3" ] \
    && ! echo "$OUT" | grep -q 'keycloak-db initialised; its environment' && no_marker \
    && ok "init-db $1: exit 1, $3 up call(s), the value nowhere" || bad "init-db $1" "rc=$rc; $OUT; $(ls "$T/upenvs" 2>/dev/null)"
}
idb_setup
LEAF_STDIN="$KCDB_MARK"$'\n' LEAF_EXTRA="$IDB_ENV STUB_KCDB_STATE=empty STUB_UP_RC=1" leaf_run init-db; rc=$?
idb_failed "with the first up failing" 'init-db: keycloak-db did not initialise and become healthy within 120s (docker compose exited 1)' 1
idb_setup
LEAF_DB_WAIT_S=2 LEAF_STDIN="$KCDB_MARK"$'\n' LEAF_EXTRA="$IDB_ENV STUB_KCDB_STATE=empty STUB_PG_READY_RC=1" leaf_run init-db; rc=$?
idb_failed "with no TCP answer in time" "init-db: keycloak-db's initialisation did not finish within 2s (no TCP answer); not recreated" 1
echo "$OUT" | grep -q 'A plain up (or build_host.py d05 build --only apps --app identity-platform --apply) recreates keycloak-db without the name' \
  && echo "$OUT" | grep -q 'a dir left in state other (files, no PG_VERSION) must be wiped by hand before init-db again' \
  && grep -q '^docker exec dbid pg_isready ' "$T/log" \
  && ok "init-db's TCP timeout names the recovery: a plain up, or a hand wipe of a dir left other" \
  || bad "init-db TCP timeout message" "$OUT"
idb_setup
LEAF_STDIN="$KCDB_MARK"$'\n' LEAF_EXTRA="$IDB_ENV STUB_KCDB_STATE=empty STUB_UP_FAIL_N=2" leaf_run init-db; rc=$?
idb_failed "with the second up failing" 'init-db: keycloak-db did not come back healthy within 120s after its recreate without POSTGRES_PASSWORD' 2
idb_setup
LEAF_STDIN="$KCDB_MARK"$'\n' LEAF_EXTRA="$IDB_ENV STUB_KCDB_STATE=empty STUB_DB_ENV=POSTGRES_PASSWORD" leaf_run init-db; rc=$?
idb_failed "with POSTGRES_PASSWORD still named after the recreate" "init-db: keycloak-db's environment still names POSTGRES_PASSWORD (or could not be read) after the recreate" 2
# A replica's up under xtrace (SHELLOPTS=xtrace inherited, or bash -x), keycloak-db empty: traced up
# to kc_db_ready, the throwaway (made with xtrace off) in no trace; initialised.
for mode in SHELLOPTS bash-x; do
  idb_setup; rm -f "$T/pw3"
  if [ "$mode" = SHELLOPTS ]; then
    STUB_HOST=test01 LEAF_STDIN= LEAF_EXTRA="$IDB_ENV STUB_PW_FILE=$T/pw3 STUB_KCDB_STATE=empty SHELLOPTS=xtrace" leaf_run up; rc=$?
  else
    STUB_HOST=test01 LEAF_BASH_X=1 LEAF_STDIN= LEAF_EXTRA="$IDB_ENV STUB_PW_FILE=$T/pw3 STUB_KCDB_STATE=empty" leaf_run up; rc=$?
  fi
  pw3="$(cat "$T/pw3" 2>/dev/null)"
  [ "$rc" -eq 0 ] && grep -q '^+.*kc_db_ready' <<< "$OUT" && [ "${#pw3}" -eq 48 ] && ! grep -qF -- "$pw3" <<< "$OUT" \
    && ! grep -qF -- "$pw3" "$T/log" && echo "$OUT" | grep -q 'keycloak-db initialised with a throwaway' \
    && ok "up on a replica under xtrace ($mode): traced up to kc_db_ready, the throwaway in no trace or log; initialised" \
    || bad "replica up xtrace $mode" "rc=$rc; length ${#pw3}; $(grep -c '^+' <<< "$OUT") trace lines"
done
rm -rf "$T/upenvs" "$T/kcdb-in" "$T/pw3"; unset pw3

# --- start-openldap and start-keycloak (cutover steps 5-6) ---
# start-openldap's value is $LEAF_VAL, one line on stdin. It reaches no docker call's environment
# (theOrg #1891: openldap runs with KEEP_EXISTING_CONFIG=true; the stub dumps the `up` call's
# environment to $T/upenv, and logs every call's secret names, never a value); start-openldap's
# admin bind alone gets it, on docker exec -i's stdin with no newline ($T/bindin). Both are temp
# files read only by the checks. start-keycloak
# takes no value (theOrg #1716): keycloak reads its database password from OpenBao by its SPIFFE
# identity (compose.keycloak-spiffe.yml), so it reads no stdin, refuses no name in its environment,
# and its up gets no password name; it ensures the socket volume first (ensure_volume).
SOCK_VOL=workload-identity-agent-socket
OL_UP="docker compose -f compose.yml -f compose.keycloak-spiffe.yml --profile restored up -d --no-deps --wait --wait-timeout 300 openldap"
KC_UP="docker compose -f compose.yml -f compose.keycloak-spiffe.yml --profile restored up -d --no-deps --wait --wait-timeout 300 keycloak"
OL_PS="docker compose -f compose.yml -f compose.keycloak-spiffe.yml --profile restored ps -q openldap"
OL_BIND="docker exec -i olid ldapwhoami -x -H ldaps://localhost:636 -D cn=admin,dc=theorg,dc=local -y /dev/stdin"
start_setup() {   # what the restores leave (start-keycloak: started-openldap too)
  reset_setup
  printf 'date 2026-11-16T00:00:00Z\nmanifests-sha256 %s\n' "$UNP_M" > "$ROOT/cutover-state/restored-openldap"
  printf 'date 2026-11-16T00:00:00Z\nmanifests-sha256 %s\n' "$UNP_M" > "$ROOT/cutover-state/restored-keycloak"
  [ "${1:-}" != keycloak ] || printf 'date 2026-11-16T00:00:00Z\nadmin-bind ok\n' > "$ROOT/cutover-state/started-openldap"
  mkdir -p "$ROOT/openldap-tls"
}
# start_run SWITCH...: leaf_run with the stub's env names, up env and bind stdin kept; keycloak-db
# running and healthy unless START_EXTRA (more NAME=value words) is set, which replaces STUB_DB_RUNNING=1.
start_run() {
  rm -f "$T/upenv" "$T/bindin"
  LEAF_EXTRA="${START_EXTRA-STUB_DB_RUNNING=1} STUB_ENV_NAMES=1 STUB_UP_ENV=$T/upenv STUB_BIND_FILE=$T/bindin" leaf_run "$@"
}
ol_docker() { grep '^docker ' "$T/log" | grep -vF dhparam; }   # the docker calls but dhparam's
ol_start_ok() {   # the exact up, ps and bind; no password name or value in any docker call's env
  # (theOrg #1891: KEEP_EXISTING_CONFIG=true); the bind's stdin the value, no newline
  [ "$(ol_docker | grep -c .)" -eq 3 ] && [ "$(ol_docker | sed -n 1p)" = "$OL_UP" ] \
    && grep -qxF "$OL_PS" "$T/log" && grep -qxF "$OL_BIND" "$T/log" \
    && [ "$(grep -c '^ENVNAMES ' "$T/log")" -eq 0 ] && [ "$(grep -A1 -xF -- "$OL_UP" "$T/log" | sed -n 2p)" = ENVNAMES ] \
    && [ -s "$T/upenv" ] && ! grep -qE '^(LDAP_ADMIN_PASSWORD|LDAP_CONFIG_PASSWORD|IDP_LDAP_ADMIN_PASSWORD)=' "$T/upenv" \
    && ! grep -vE '^(START|LEAF)_EXTRA=' "$T/upenv" | grep -qF -- "$LEAF_VAL" \
    && [ "$(cat "$T/bindin" 2>/dev/null)" = "$LEAF_VAL" ] && [ "$(wc -c < "$T/bindin" | tr -d ' ')" -eq "${#LEAF_VAL}" ]
}
kc_start_ok() {   # kc_start_ok [present]: db_health's two calls, the socket volume's inspect (and one
  # create, unless present), then the exact up as the last docker call; up's environment has no
  # password name and no value (its ENVNAMES line bare); no bind
  local n=5 vol="docker volume inspect $SOCK_VOL"$'\n'"docker volume create $SOCK_VOL"
  if [ "${1:-}" = present ]; then n=4 vol="docker volume inspect $SOCK_VOL"; fi
  [ "$(grep -c '^docker ' "$T/log")" -eq "$n" ] && [ "$(grep '^docker ' "$T/log" | tail -n 1)" = "$KC_UP" ] \
    && [ "$(grep '^docker volume ' "$T/log")" = "$vol" ] && [ -f "$T/net/volume.$SOCK_VOL" ] \
    && [ "$(grep -A1 -xF -- "$KC_UP" "$T/log" | sed -n 2p)" = ENVNAMES ] && [ -s "$T/upenv" ] \
    && ! grep -qE '^(KC_DB_PASSWORD|IDP_KEYCLOAK_DB_PASSWORD|POSTGRES_PASSWORD)=' "$T/upenv" \
    && ! grep -vE '^(START|LEAF)_EXTRA=' "$T/upenv" | grep -qF -- "$LEAF_VAL" && [ ! -e "$T/bindin" ] && ! grep -q 'exec -i' "$T/log"
}
# (START_EXTRA and LEAF_EXTRA are this test's own words, exported into the script's environment by
# bash's prefix assignment to a function call; they are not the script's doing.)
started_ok() {   # started_ok MARKER [LINE2]: a UTC date (and LINE2), nothing else; no temp marker
  local f="$ROOT/cutover-state/$1"
  [ -f "$f" ] && [ "$(wc -l < "$f" | tr -d ' ')" -eq "$(( $# ))" ] \
    && grep -qE '^date [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' "$f" \
    && { [ $# -eq 1 ] || [ "$(sed -n 2p "$f")" = "$2" ]; } \
    && [ -z "$(ls -A "$ROOT/cutover-state" | grep '^\.' | grep -vxF .lock)" ]
}
start_refused() {   # start_refused CODE SWITCH WHAT PATTERN: that exit, PATTERN in the output, no up or bind, nothing changed
  [ "$rc" -eq "$1" ] && echo "$OUT" | grep -q -- "$4" && ! grep -qE ' up |exec -i|^docker volume create' "$T/log" \
    && [ ! -e "$T/upenv" ] && [ ! -e "$T/bindin" ] && [ "$(snap)" = "$before" ] && no_value \
    && ok "$2 $3: refused ($1), no up, nothing changed" || bad "$2 $3" "rc=$rc; $OUT; $(cat "$T/log")"
}

# The happy paths: start-openldap (keycloak-db need not run), then start-keycloak.
start_setup
START_EXTRA="" start_run start-openldap; rc=$?
[ "$rc" -eq 0 ] && ol_start_ok && started_ok started-openldap "admin-bind ok" && [ ! -e "$ROOT/cutover-state/started-keycloak" ] && no_value \
  && ok "start-openldap: the exact up (profile restored, --no-deps, --wait) with no LDAP name or value in its env (#1891); the value read on stdin reaches the admin bind alone, on its stdin with no newline; started-openldap" \
  || bad "start-openldap happy" "rc=$rc; $OUT; $(cat "$T/log")"
before="$(snap)"
start_run start-openldap; rc=$?
start_refused 3 start-openldap "a second time (its own marker)" 'started-openldap exists (already started'
start_run start-keycloak; rc=$?
[ "$rc" -eq 0 ] && kc_start_ok && started_ok started-keycloak && no_value \
  && echo "$OUT" | grep -qxF "[INFO] volume $SOCK_VOL: creating (workload-identity's SPIRE agent has not made it; keycloak gets no database password until that agent runs)" \
  && ok "start-keycloak after start-openldap: the socket volume made once (absent), then the exact up with no password name or value in its env (the value on stdin unread); started-keycloak" \
  || bad "start-keycloak happy" "rc=$rc; $OUT; $(cat "$T/log")"
before="$(snap)"
start_run start-keycloak; rc=$?
start_refused 3 start-keycloak "a second time (its own marker)" 'started-keycloak exists (already started'
grep -qxF 'do_start_keycloak() { do_start start-keycloak - keycloak started-keycloak "$@"; }' "$SRC/identity-platform.sh" \
  && ok "identity-platform.sh: start-keycloak is do_start with no value name (-)" || bad "do_start_keycloak" "$(grep -n 'do_start_keycloak()' "$SRC/identity-platform.sh")"
# The socket volume already there: inspected, not created; the up runs.
start_setup keycloak; : > "$T/net/volume.$SOCK_VOL"
start_run start-keycloak; rc=$?
[ "$rc" -eq 0 ] && kc_start_ok present && started_ok started-keycloak && no_value && ! echo "$OUT" | grep -q "volume $SOCK_VOL: creating" \
  && ok "start-keycloak with the socket volume present: no create, the exact up; started-keycloak" \
  || bad "start-keycloak volume present" "rc=$rc; $OUT; $(cat "$T/log")"
# The volume create fails: exit 1, no up, no marker.
start_setup keycloak
START_EXTRA="STUB_DB_RUNNING=1 STUB_VOL_CREATE_RC=1" start_run start-keycloak; rc=$?
[ "$rc" -eq 1 ] && grep -qxF "docker volume create $SOCK_VOL" "$T/log" && ! grep -q ' up ' "$T/log" && [ ! -e "$T/upenv" ] \
  && [ ! -e "$T/net/volume.$SOCK_VOL" ] && [ ! -e "$ROOT/cutover-state/started-keycloak" ] \
  && echo "$OUT" | grep -qxF "[ERROR] cannot create volume $SOCK_VOL; keycloak cannot start without it" \
  && echo "$OUT" | grep -qxF "[ERROR] start-keycloak: keycloak not started (its socket volume $SOCK_VOL is missing); no started-keycloak marker" \
  && no_value && ok "start-keycloak with the volume create failing: exit 1, no up, no started-keycloak marker" \
  || bad "start-keycloak volume create failure" "rc=$rc; $OUT; $(cat "$T/log")"
start_setup
IDENTITY_PLATFORM_START_WAIT_S=42 START_EXTRA="" start_run start-openldap; rc=$?
[ "$rc" -eq 0 ] && [ "$(ol_docker | sed -n 1p)" = "${OL_UP/--wait-timeout 300/--wait-timeout 42}" ] \
  && ok "start-openldap: IDENTITY_PLATFORM_START_WAIT_S sets --wait-timeout" || bad "start wait timeout" "rc=$rc; $(cat "$T/log")"

# A failed admin bind: openldap left running (no stop, down or rm), no marker, exit 1.
start_setup
START_EXTRA="STUB_BIND_RC=49" start_run start-openldap; rc=$?
[ "$rc" -eq 1 ] && grep -qxF "$OL_BIND" "$T/log" && [ -z "$(grep -vF dhparam "$T/log" | grep -E ' (stop|down|rm|kill)( |$)')" ] \
  && [ ! -e "$ROOT/cutover-state/started-openldap" ] && echo "$OUT" | grep -q 'admin bind as cn=admin,dc=theorg,dc=local failed (ldapwhoami exited 49' \
  && echo "$OUT" | grep -q 'openldap left running' && no_value \
  && ok "start-openldap with a failed admin bind (49): openldap left running, no marker, exit 1" || bad "start-openldap bind failure" "rc=$rc; $OUT; $(cat "$T/log")"
# No openldap container after the start: no bind, no marker, exit 1.
start_setup
START_EXTRA="STUB_NO_OL=1" start_run start-openldap; rc=$?
[ "$rc" -eq 1 ] && ! grep -q 'exec -i' "$T/log" && [ ! -e "$ROOT/cutover-state/started-openldap" ] \
  && echo "$OUT" | grep -q "openldap's container not found" && no_value \
  && ok "start-openldap with no container after the start: no bind, no marker, exit 1" || bad "start-openldap no container" "rc=$rc; $OUT"

# dhparam.pem (asyla #654): every step a one-off of the pinned openldap image as root, no network,
# openldap-tls at /certs; then the up.
OL_IMG="gitea.asyla.org/theorg/identity-platform-openldap:cb177851f7f7fab9957650f732655fa883970b40"
DH_PRE="docker run --rm --network none --user 0 -v $ROOT/openldap-tls:/certs --entrypoint"
DH_CHECK="$DH_PRE openssl $OL_IMG dhparam -in /certs/dhparam.pem -noout"
DH_RM="$DH_PRE rm $OL_IMG -f /certs/dhparam.pem.tmp"
DH_GEN="$DH_PRE openssl $OL_IMG dhparam -out /certs/dhparam.pem.tmp 2048"
DH_FIN="$DH_PRE sh $OL_IMG -c chown 911:911 /certs/dhparam.pem.tmp && chmod 0600 /certs/dhparam.pem.tmp && mv -f /certs/dhparam.pem.tmp /certs/dhparam.pem"
# (a) Missing (the check does not parse): check, stale .tmp removed, generate, owner/mode/rename, then the up.
start_setup
START_EXTRA="" start_run start-openldap; rc=$?
dh_calls="$(grep '^docker ' "$T/log" | sed -n 1,5p)"
[ "$rc" -eq 0 ] && [ "$dh_calls" = "$(printf '%s\n' "$DH_CHECK" "$DH_RM" "$DH_GEN" "$DH_FIN" "$OL_UP")" ] \
  && echo "$OUT" | grep -qxF '[INFO] start-openldap: dhparam.pem written (2048-bit, 911:911 0600)' \
  && ! echo "$OUT" | grep -q 'dhparam.pem present' && ol_start_ok && started_ok started-openldap "admin-bind ok" && no_value \
  && ok "start-openldap with no dhparam.pem: openssl dhparam 2048 in the pinned openldap image (--network none, root), chown 911:911, chmod 0600, rename, then the up; started-openldap" \
  || bad "start-openldap dhparam missing" "rc=$rc; $OUT; $(cat "$T/log")"
# (d) The stale dhparam.pem.tmp is removed before the generate writes a new one.
rm_n="$(grep -nxF "$DH_RM" "$T/log" | cut -d: -f1)" gen_n="$(grep -nxF "$DH_GEN" "$T/log" | cut -d: -f1)"
[ -n "$rm_n" ] && [ -n "$gen_n" ] && [ "$rm_n" -lt "$gen_n" ] \
  && ok "start-openldap: a stale dhparam.pem.tmp is removed (rm -f in the image) before the generate" \
  || bad "start-openldap stale dhparam tmp" "$(cat "$T/log")"
# (b) Present and parsing: no generate, rm or rename; the up still runs.
start_setup
START_EXTRA="STUB_DHPARAM_PRESENT=1" start_run start-openldap; rc=$?
[ "$rc" -eq 0 ] && [ "$(grep '^docker ' "$T/log" | grep -cF dhparam)" -eq 1 ] && grep -qxF "$DH_CHECK" "$T/log" \
  && echo "$OUT" | grep -qxF '[INFO] start-openldap: dhparam.pem present' && ! echo "$OUT" | grep -q 'dhparam.pem written' \
  && ol_start_ok && started_ok started-openldap "admin-bind ok" && no_value \
  && ok "start-openldap with a dhparam.pem that parses: kept (no generate, rm or rename), the up runs; started-openldap" \
  || bad "start-openldap dhparam present" "rc=$rc; $OUT; $(cat "$T/log")"
# (c) The generate fails: exit 1, no rename, no up, no bind, no marker.
start_setup
START_EXTRA="STUB_DHPARAM_FAIL=1" start_run start-openldap; rc=$?
[ "$rc" -eq 1 ] && grep -qxF "$DH_GEN" "$T/log" && ! grep -qxF "$DH_FIN" "$T/log" && ! grep -qE ' up |exec -i' "$T/log" \
  && [ ! -e "$ROOT/cutover-state/started-openldap" ] && [ ! -e "$T/upenv" ] \
  && echo "$OUT" | grep -qF 'start-openldap: openssl dhparam 2048 in the openldap image failed (exit 1)' \
  && echo "$OUT" | grep -qF 'openldap not started; no started-openldap marker' && no_value \
  && ok "start-openldap with the dhparam generate failing: exit 1, no rename, no up, no started-openldap marker" \
  || bad "start-openldap dhparam failure" "rc=$rc; $OUT; $(cat "$T/log")"
# No openldap-tls directory: exit 1 before any dhparam call (docker would create it root-owned).
start_setup; mv "$ROOT/openldap-tls" "$ROOT/openldap-tls.aside"
START_EXTRA="" start_run start-openldap; rc=$?
mv "$ROOT/openldap-tls.aside" "$ROOT/openldap-tls"
[ "$rc" -eq 1 ] && ! grep -qF dhparam "$T/log" && ! grep -qE ' up |exec -i' "$T/log" && [ ! -e "$ROOT/cutover-state/started-openldap" ] \
  && echo "$OUT" | grep -qF "openldap-tls is not a directory (run leaf-issue first)" \
  && ok "start-openldap with no openldap-tls: exit 1, no dhparam call, no up, no marker" || bad "start-openldap no tls dir" "rc=$rc; $OUT; $(cat "$T/log")"
# The up fails (not healthy in time): no bind, no marker, exit 1.
for sw in start-openldap start-keycloak; do
  start_setup "${sw#start-}"
  START_EXTRA="STUB_DB_RUNNING=1 STUB_UP_RC=1" start_run "$sw"; rc=$?
  [ "$rc" -eq 1 ] && grep -q ' up ' "$T/log" && ! grep -q 'exec -i' "$T/log" && [ ! -e "$ROOT/cutover-state/started-${sw#start-}" ] \
    && echo "$OUT" | grep -q "${sw#start-} did not start and become healthy within 300s" && no_value \
    && ok "$sw with the up failing: no marker, exit 1" || bad "$sw up failure" "rc=$rc; $OUT; $(cat "$T/log")"
done

# The refusals both share: each exits 3 (2 for an ARG) with no up and nothing changed. start-openldap
# alone refuses its value's name in its environment, an empty read and a terminal on stdin;
# start-keycloak reads nothing, so with each of those it starts keycloak, and its up never gets the name.
for pair in start-openldap:IDP_LDAP_ADMIN_PASSWORD start-keycloak:IDP_KEYCLOAK_DB_PASSWORD; do
  sw="${pair%%:*}" var="${pair#*:}"
  for how in set empty; do
    if [ "$how" = set ]; then e="$var=$LEAF_VAL"; else e="$var="; fi
    start_setup "${sw#start-}"; before="$(snap)"
    START_EXTRA="STUB_DB_RUNNING=1 $e" start_run "$sw"; rc=$?
    if [ "$sw" = start-keycloak ]; then
      [ "$rc" -eq 0 ] && kc_start_ok && started_ok started-keycloak && no_value \
        && ok "start-keycloak with $var in its environment ($how): not refused; its up gets neither $var nor KC_DB_PASSWORD; started-keycloak" \
        || bad "start-keycloak with $var in its environment ($how)" "rc=$rc; $OUT; $(cat "$T/log")"
      continue
    fi
    [ ! -s "$T/log" ] || bad "$sw with the name in its env called docker" "$(cat "$T/log")"
    start_refused 3 "$sw" "with $var in its environment ($how)" "$sw: refused: $var is set in the environment"
  done
  start_setup "${sw#start-}"; before="$(snap)"
  STUB_HOST=test01 start_run "$sw"; rc=$?
  [ ! -s "$T/log" ] || bad "$sw on a replica called docker" "$(cat "$T/log")"
  start_refused 3 "$sw" "on a replica" "$sw: refused: not on a replica (test01)"
  start_setup "${sw#start-}"; rm -f "$ROOT/cutover-state/restored-${sw#start-}"; before="$(snap)"
  start_run "$sw"; rc=$?
  start_refused 3 "$sw" "with no restored-${sw#start-} marker (the gate)" "$sw: refused: cutover marker missing or invalid: restored-${sw#start-} ("
  start_setup "${sw#start-}"; echo done > "$ROOT/cutover-state/cutover-done"; before="$(snap)"
  start_run "$sw"; rc=$?
  start_refused 3 "$sw" "with cutover-done present" "cutover-done exists (the cutover is done)"
  start_setup "${sw#start-}"; mv "$ROOT/cutover-state" "$ROOT/cutover-state.real"; ln -s "$ROOT/cutover-state.real" "$ROOT/cutover-state"; before="$(snap)"
  start_run "$sw"; rc=$?
  start_refused 3 "$sw" "with cutover-state a symlink" "$ROOT/cutover-state is a symlink"
  start_setup "${sw#start-}"; before="$(snap)"
  start_run "$sw" extra; rc=$?
  start_refused 2 "$sw" "with an ARG" "usage: $sw (no ARG)"
  for order in "up $sw" "verify $sw"; do
    start_setup "${sw#start-}"; before="$(snap)"
    # shellcheck disable=SC2086
    start_run $order; rc=$?
    start_refused 3 "$sw" "combined (${order%% *} first)" "$sw: refused: run it alone"
  done
  start_setup "${sw#start-}"; before="$(snap)"
  LEAF_STDIN= start_run "$sw"; rc=$?
  if [ "$sw" = start-keycloak ]; then
    [ "$rc" -eq 0 ] && kc_start_ok && started_ok started-keycloak && no_value \
      && ok "start-keycloak with an empty stdin: not refused (no read); started-keycloak" || bad "start-keycloak empty stdin" "rc=$rc; $OUT; $(cat "$T/log")"
  else
    start_refused 3 "$sw" "with an empty read" "$sw: refused: no value read on stdin"
  fi
  start_setup "${sw#start-}"; before="$(snap)"; rm -f "$T/upenv" "$T/bindin"
  STUB_DB_RUNNING=1 tty_run "$sw"; rc=$?
  if [ "$sw" = start-keycloak ]; then
    [ "$rc" -eq 0 ] && [ "$(grep '^docker ' "$T/log" | tail -n 1)" = "$KC_UP" ] && started_ok started-keycloak \
      && ! echo "$OUT" | grep -q 'stdin is a terminal' \
      && ok "start-keycloak with a terminal on stdin: not refused (no read); the exact up; started-keycloak" \
      || bad "start-keycloak terminal stdin" "rc=$rc; $OUT; $(cat "$T/log")"
  else
    start_refused 3 "$sw" "with a terminal on stdin" "$sw: refused: stdin is a terminal"
  fi
done
# start-keycloak's own: keycloak-db not running or not healthy; started-openldap missing.
start_setup keycloak; before="$(snap)"
START_EXTRA="" start_run start-keycloak; rc=$?
start_refused 3 start-keycloak "with keycloak-db not running" 'start-keycloak: refused: keycloak-db is not running, not running and healthy'
start_setup keycloak; before="$(snap)"
START_EXTRA="STUB_DB_RUNNING=1 STUB_DB_HEALTH=starting" start_run start-keycloak; rc=$?
start_refused 3 start-keycloak "with keycloak-db starting" 'start-keycloak: refused: keycloak-db is starting'
start_setup; before="$(snap)"
start_run start-keycloak; rc=$?
start_refused 3 start-keycloak "with no started-openldap marker (the gate)" 'start-keycloak: refused: cutover marker missing or invalid: started-openldap ('

# Under xtrace (SHELLOPTS=xtrace inherited, or bash -x): traced up to the read, the value in no
# trace, argv or file; the bind still gets it, the up never (#1891). start-keycloak reads none: the value on
# its stdin is in no trace either, and its up gets no password name.
for sw in start-openldap start-keycloak; do
  for mode in SHELLOPTS bash-x; do
    start_setup "${sw#start-}"
    if [ "$mode" = SHELLOPTS ]; then
      START_EXTRA="STUB_DB_RUNNING=1 SHELLOPTS=xtrace" start_run "$sw"; rc=$?
    else
      LEAF_BASH_X=1 start_run "$sw"; rc=$?
    fi
    if [ "$sw" = start-openldap ]; then sw_ok() { ol_start_ok && started_ok started-openldap "admin-bind ok"; }
    else sw_ok() { kc_start_ok && started_ok started-keycloak; }; fi
    [ "$rc" -eq 0 ] && grep -q '^+.*do_start' <<< "$OUT" && sw_ok && no_value \
      && ok "$sw under xtrace ($mode): traced up to the read, the value in no trace, argv or file; started" \
      || bad "$sw xtrace $mode" "rc=$rc; leaked=$(grep -cF -- "$LEAF_VAL" <<< "$OUT"); $(grep -c '^+' <<< "$OUT") trace lines; $(cat "$T/log")"
  done
done
# Under allexport (SHELLOPTS=allexport inherited, or bash -a): started as before, the value read on
# stdin in no docker call's environment (the ps and the bind included; #1891 review).
for mode in SHELLOPTS bash-a; do
  start_setup; envleak_set "$LEAF_VAL"
  if [ "$mode" = SHELLOPTS ]; then
    START_EXTRA="STUB_ENVLEAK=$T/envleak SHELLOPTS=allexport" start_run start-openldap; rc=$?
  else
    LEAF_BASH_A=1 START_EXTRA="STUB_ENVLEAK=$T/envleak" start_run start-openldap; rc=$?
  fi
  [ "$rc" -eq 0 ] && ol_start_ok && started_ok started-openldap "admin-bind ok" && no_value && envleak_ok \
    && ok "start-openldap under allexport ($mode): started; the value in no docker call's environment, on the bind's stdin alone" \
    || bad "start-openldap allexport $mode" "rc=$rc; $OUT; $(cat "$T/envleak" 2>/dev/null | tr '\n' ' ')"
done
rm -f "$T/upenv" "$T/bindin"

# --- check-admin-bind (theOrg #1891): start-openldap's admin bind check alone, read-only ---
# The value is $LDAP_MARK, a plain stand-in word made at run time, as one line on stdin. It reaches
# the bind's stdin alone ($T/bindin, a temp file read only by the checks), with no newline: in no
# output, docker argv or log, or file under the host's dirs. Two docker calls (openldap's ps, the
# bind), no up, run or recreate, no marker, nothing changed; before or past cutover-done.
LDAP_MARK="ldap-stdin-marker-$$"
no_ldap_mark() {
  ! grep -qF -- "$LDAP_MARK" <<< "$OUT" && ! grep -qF -- "$LDAP_MARK" "$T/log" \
    && ! grep -rqF -- "$LDAP_MARK" "$T/dl" "$T/systemd" "$T/home"
}
# cab_run [ARG...]: check-admin-bind with $LDAP_MARK as one line on stdin (CAB_STDIN, a plain global,
# replaces it as is when set: CAB_STDIN= gives an empty stdin); CAB_EXTRA: more NAME=value words.
cab_run() {
  local nl=$'\n'
  local LEAF_STDIN="${CAB_STDIN-$LDAP_MARK$nl}"
  rm -f "$T/bindin"
  LEAF_EXTRA="STUB_ENV_NAMES=1 STUB_BIND_FILE=$T/bindin ${CAB_EXTRA:-}" leaf_run check-admin-bind "$@"
}
cab_ok() {   # openldap's ps, then the exact bind, alone; no secret name in any call's env; the bind's stdin the value, no newline; nothing changed
  [ "$(grep -c '^docker ' "$T/log")" -eq 2 ] && [ "$(grep '^docker ' "$T/log" | sed -n 1p)" = "$OL_PS" ] \
    && [ "$(grep '^docker ' "$T/log" | sed -n 2p)" = "$OL_BIND" ] && [ "$(grep -c '^ENVNAMES ' "$T/log")" -eq 0 ] \
    && ! grep -qE ' (up|run|create|start|restart|stop|rm|kill)( |$)|--force-recreate' "$T/log" \
    && [ "$(cat "$T/bindin" 2>/dev/null)" = "$LDAP_MARK" ] && [ "$(wc -c < "$T/bindin" | tr -d ' ')" -eq "${#LDAP_MARK}" ] \
    && [ "$(snap)" = "$before" ] && no_ldap_mark \
    && echo "$OUT" | grep -qxF "[INFO] check-admin-bind: the admin bind as cn=admin,dc=theorg,dc=local works with OpenBao's IDP_LDAP_ADMIN_PASSWORD"
}
cab_refused() {   # cab_refused CODE WHAT PATTERN [ps]: that exit, PATTERN in the output, no docker call (ps: openldap's ps alone), no bind, nothing changed
  local calls=""
  [ "${4:-}" != ps ] || calls="$OL_PS"
  [ "$rc" -eq "$1" ] && echo "$OUT" | grep -qF -- "$3" && [ "$(grep '^docker ' "$T/log")" = "$calls" ] \
    && ! grep -q 'exec -i' "$T/log" && [ ! -e "$T/bindin" ] && [ "$(snap)" = "$before" ] && no_ldap_mark \
    && ok "check-admin-bind $2: refused ($1), no bind, nothing changed" || bad "check-admin-bind $2" "rc=$rc; $OUT; $(cat "$T/log")"
}
unset CAB_STDIN CAB_EXTRA
# openldap started (started-openldap), before cutover-done: the bind, exit 0.
start_setup; printf 'date 2026-11-16T00:00:00Z\nadmin-bind ok\n' > "$ROOT/cutover-state/started-openldap"; before="$(snap)"
cab_run; rc=$?
[ "$rc" -eq 0 ] && cab_ok \
  && ok "check-admin-bind before cutover-done: openldap's ps, then the exact bind with the value on its stdin alone (no newline); no up, no marker, nothing changed" \
  || bad "check-admin-bind before cutover-done" "rc=$rc; $OUT; $(cat "$T/log")"
# Past cutover-done (start-openldap is refused there): the same, exit 0.
echo done > "$ROOT/cutover-state/cutover-done"; before="$(snap)"
cab_run; rc=$?
[ "$rc" -eq 0 ] && cab_ok \
  && ok "check-admin-bind with cutover-done present: allowed (not a cutover switch); the same bind; nothing changed" \
  || bad "check-admin-bind past cutover-done" "rc=$rc; $OUT; $(cat "$T/log")"
# Not a cutover switch: it takes no cutover lock, so a held one does not refuse it.
before="$(snap)"
exec 7> "$ROOT/cutover-state/.lock"
if "$T/bin/flock" -n 7; then
  cab_run; rc=$?
  [ "$rc" -eq 0 ] && cab_ok && ok "check-admin-bind with the cutover lock held: runs (no lock), the same bind" \
    || bad "check-admin-bind lock held" "rc=$rc; $OUT; $(cat "$T/log")"
else
  bad "the test could not take the cutover lock (check-admin-bind)"
fi
exec 7>&-
# A failed bind (49): exit 1, the message, nothing changed.
before="$(snap)"
CAB_EXTRA="STUB_BIND_RC=49" cab_run; rc=$?
[ "$rc" -eq 1 ] && grep -qxF "$OL_BIND" "$T/log" && [ "$(grep -c '^docker ' "$T/log")" -eq 2 ] \
  && echo "$OUT" | grep -qF "[ERROR] check-admin-bind: the admin bind as cn=admin,dc=theorg,dc=local failed (ldapwhoami exited 49; 49: the directory's admin password is not OpenBao's IDP_LDAP_ADMIN_PASSWORD); nothing changed" \
  && ! grep -qE ' (up|run|create|start|restart|stop|rm|kill)( |$)' "$T/log" && [ "$(snap)" = "$before" ] && no_ldap_mark \
  && ok "check-admin-bind with a failed bind (49): exit 1, the 49 message, nothing changed" \
  || bad "check-admin-bind bind failure" "rc=$rc; $OUT; $(cat "$T/log")"
# openldap not running: refused after the read (its ps alone), no bind.
before="$(snap)"
CAB_EXTRA="STUB_NO_OL=1" cab_run; rc=$?
cab_refused 3 "with openldap not running" "check-admin-bind: refused: openldap's container is not running" ps
# Refused before any docker call: the name in the environment (set, empty), an empty read, a
# terminal on stdin, a replica, an ARG; combined with another switch.
for how in set empty; do
  if [ "$how" = set ]; then e="IDP_LDAP_ADMIN_PASSWORD=$LDAP_MARK"; else e="IDP_LDAP_ADMIN_PASSWORD="; fi
  before="$(snap)"
  CAB_EXTRA="$e" cab_run; rc=$?
  cab_refused 3 "with IDP_LDAP_ADMIN_PASSWORD in its environment ($how)" "check-admin-bind: refused: IDP_LDAP_ADMIN_PASSWORD is set in the environment"
done
before="$(snap)"
CAB_STDIN= cab_run; rc=$?
cab_refused 3 "with an empty read" "check-admin-bind: refused: no value read on stdin"
before="$(snap)"; rm -f "$T/bindin"
tty_run check-admin-bind; rc=$?
cab_refused 3 "with a terminal on stdin" "check-admin-bind: refused: stdin is a terminal"
before="$(snap)"
STUB_HOST=test01 cab_run; rc=$?
cab_refused 3 "on a replica" "check-admin-bind: refused: not on a replica (test01)"
before="$(snap)"
cab_run extra; rc=$?
cab_refused 2 "with an ARG" "usage: check-admin-bind (no ARG)"
before="$(snap)"; rm -f "$T/bindin"
run verify check-admin-bind; rc=$?
cab_refused 3 "combined (verify first)" "check-admin-bind: refused: run it alone"
# Under xtrace (SHELLOPTS=xtrace inherited, or bash -x): traced up to the read, the value in no
# trace, argv or file; the bind still gets it.
for mode in SHELLOPTS bash-x; do
  before="$(snap)"
  if [ "$mode" = SHELLOPTS ]; then
    CAB_EXTRA="SHELLOPTS=xtrace" cab_run; rc=$?
  else
    LEAF_BASH_X=1 cab_run; rc=$?
  fi
  [ "$rc" -eq 0 ] && grep -q '^+.*do_check_admin_bind' <<< "$OUT" && cab_ok \
    && ok "check-admin-bind under xtrace ($mode): traced up to the read, the value in no trace, argv or file; bound" \
    || bad "check-admin-bind xtrace $mode" "rc=$rc; leaked=$(grep -cF -- "$LDAP_MARK" <<< "$OUT"); $(grep -c '^+' <<< "$OUT") trace lines; $(cat "$T/log")"
done
# Under allexport (SHELLOPTS=allexport inherited, or bash -a): bound as before, the value in no
# docker call's environment (openldap's ps and the bind's docker exec; #1891 review).
for mode in SHELLOPTS bash-a; do
  before="$(snap)"; envleak_set "$LDAP_MARK"
  if [ "$mode" = SHELLOPTS ]; then
    CAB_EXTRA="STUB_ENVLEAK=$T/envleak SHELLOPTS=allexport" cab_run; rc=$?
  else
    LEAF_BASH_A=1 CAB_EXTRA="STUB_ENVLEAK=$T/envleak" cab_run; rc=$?
  fi
  [ "$rc" -eq 0 ] && cab_ok && envleak_ok \
    && ok "check-admin-bind under allexport ($mode): bound; the value in no docker call's environment, on the bind's stdin alone" \
    || bad "check-admin-bind allexport $mode" "rc=$rc; $OUT; $(cat "$T/envleak" 2>/dev/null | tr '\n' ' ')"
done
rm -f "$T/bindin" "$T/envleak" "$T/envleak.mark"

# --- configure (cutover step 6): keycloak-configure apply, then reconcile ---
# Two stand-in values, one line each on stdin (CONF_STDIN, a plain global, replaces both lines when
# set; a prefix assignment to a function would export it into the script's environment). Each run's
# stdin goes to $T/confin.CMD and its environment to $T/confin.CMD.env (temp files read only by the
# checks); the stub logs every call's secret names, never a value.
CL="stand-in-ldap-$$" CD="stand-in-dex-$$"
KC_PS="docker compose -f compose.yml -f compose.keycloak-spiffe.yml --profile restored ps -q keycloak"
KC_INSPECT="docker inspect -f {{if .State.Health}}{{.State.Health.Status}}{{else}}no healthcheck{{end}} kcid"
CONF_RUN="docker compose -f compose.yml -f compose.keycloak-spiffe.yml --profile ops run --rm -T keycloak-configure"
printf 'LDAP_ADMIN_PASSWORD=%s\nVAULT_DEX_CLIENT_SECRET=%s\n' "$CL" "$CD" > "$T/confwant"
conf_setup() {   # what the two starts leave
  start_setup keycloak
  printf 'date 2026-11-16T00:00:00Z\n' > "$ROOT/cutover-state/started-keycloak"
}
# conf_run SWITCH...: leaf_run with the two values on stdin; keycloak running and healthy unless
# CONF_EXTRA (more NAME=value words) is set, which replaces STUB_KC_RUNNING=1.
conf_run() {
  local LEAF_STDIN
  if [ -n "${CONF_STDIN+x}" ]; then LEAF_STDIN="$CONF_STDIN"; else LEAF_STDIN="$CL"$'\n'"$CD"$'\n'; fi
  rm -f "$T/confin".*
  LEAF_EXTRA="${CONF_EXTRA-STUB_KC_RUNNING=1} STUB_ENV_NAMES=1 STUB_CONF_IN=$T/confin" leaf_run "$@"
}
conf_no_value() {   # neither value in the output, any docker argv, a run's environment or a file under the host's dirs
  local v f
  for v in "$CL" "$CD"; do
    ! grep -qF -- "$v" <<< "$OUT" && ! grep -qF -- "$v" "$T/log" && ! grep -rqF -- "$v" "$T/dl" "$T/systemd" "$T/home" || return 1
    for f in "$T/confin".*.env; do [ ! -e "$f" ] || ! grep -qF -- "$v" "$f" || return 1; done
  done
}
# The post-cutover data check's docker run for one data dir (DIR under $ROOT), as the stub logs it.
dchk() { printf 'docker run --rm --pull never --network none --user 0:0 --entrypoint sh -v %s:/d:ro %s -c %s' \
  "$ROOT/$1" "$DB_IMAGE" 'test -n "$(ls -A /d | grep -vx lost+found)"'; }
DCHK_ALL="$(printf '%s\n%s\n%s' "$(dchk openldap-data)" "$(dchk openldap-config)" "$(dchk keycloak-db)")"
data_dirs() {   # data_dirs: the three post-cutover data dirs, each holding a file (lost+found too)
  local d
  for d in openldap-data openldap-config keycloak-db; do mkdir -p "$ROOT/$d/lost+found"; echo data > "$ROOT/$d/f"; done
}
conf_calls_ok() {   # conf_calls_ok CMD...: CONF_PRE's calls (none unset), kc_health's two calls, then exactly those runs; no secret name in any call's env
  local want c npre=0
  want="$(printf '%s\n%s' "$KC_PS" "$KC_INSPECT")"
  if [ -n "${CONF_PRE:-}" ]; then want="$CONF_PRE"$'\n'"$want"; npre="$(grep -c . <<< "$CONF_PRE")"; fi
  for c in "$@"; do want="$want"$'\n'"$CONF_RUN $c"; done
  [ "$(grep '^docker ' "$T/log")" = "$want" ] \
    && [ "$(grep -c '^ENVNAMES' "$T/log")" -eq "$(( $# + 2 + npre ))" ] && [ "$(grep '^ENVNAMES' "$T/log" | sort -u)" = "ENVNAMES" ] \
    && for c in "$@"; do cmp -s "$T/confwant" "$T/confin.$c" || return 1; done
}
configured_ok() {   # configured: a UTC date, apply ok, reconcile ok; no temp marker
  local f="$ROOT/cutover-state/configured"
  [ -f "$f" ] && [ "$(wc -l < "$f" | tr -d ' ')" -eq 3 ] \
    && grep -qE '^date [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' "$f" \
    && [ "$(sed -n 2,3p "$f")" = "$(printf 'apply ok\nreconcile ok')" ] \
    && [ -z "$(ls -A "$ROOT/cutover-state" | grep '^\.' | grep -vxF .lock)" ]
}
conf_refused() {   # conf_refused CODE WHAT PATTERN: that exit, PATTERN in the output, no run, nothing changed
  [ "$rc" -eq "$1" ] && echo "$OUT" | grep -q -- "$3" && ! grep -q ' run ' "$T/log" \
    && [ -z "$(ls "$T" | grep '^confin\.')" ] && [ "$(snap)" = "$before" ] && conf_no_value \
    && ok "configure $2: refused ($1), no run, nothing changed" || bad "configure $2" "rc=$rc; $OUT; $(cat "$T/log")"
}

# The happy path, a re-run, and a re-run after cutover-done.
conf_setup
conf_run configure; rc=$?
[ "$rc" -eq 0 ] && conf_calls_ok apply reconcile && configured_ok && conf_no_value \
  && ok "configure: keycloak healthy, then the exact apply and reconcile runs, each with both values on its stdin alone in theOrg's NAME=value form; configured" \
  || bad "configure happy" "rc=$rc; $OUT; $(cat "$T/log")"
conf_run configure; rc=$?
[ "$rc" -eq 0 ] && conf_calls_ok apply reconcile && configured_ok && conf_no_value \
  && ok "configure a second time (idempotent): runs again (0)" || bad "configure re-run" "rc=$rc; $OUT; $(cat "$T/log")"
echo done > "$ROOT/cutover-state/cutover-done"
data_dirs
conf_run configure; rc=$?
[ "$rc" -eq 0 ] && CONF_PRE="$DCHK_ALL" conf_calls_ok apply reconcile && configured_ok && conf_no_value \
  && echo "$OUT" | grep -q 'configure: .*/cutover-done exists: a re-run after the cutover' \
  && ok "configure after cutover-done: the three data checks, then runs (0), noted" || bad "configure after cutover-done" "rc=$rc; $OUT; $(cat "$T/log")"
# Past cutover-done, a data dir missing or empty (or the check failing) refuses (3) before
# kc_health: no compose call, no run, nothing changed.
conf_data_refused() {   # conf_data_refused WHAT PATTERN CALLS: exit 3, PATTERN in the output, the log's docker lines exactly CALLS
  [ "$rc" -eq 3 ] && echo "$OUT" | grep -qF -- "$2" && [ "$(grep '^docker ' "$T/log")" = "$3" ] \
    && [ -z "$(ls "$T" | grep '^confin\.')" ] && [ "$(snap)" = "$before" ] && conf_no_value \
    && ok "configure after cutover-done with $1: refused (3), no compose call or run, nothing changed" \
    || bad "configure after cutover-done with $1" "rc=$rc; $OUT; $(cat "$T/log")"
}
for d in openldap-data openldap-config keycloak-db; do
  conf_setup; echo done > "$ROOT/cutover-state/cutover-done"; data_dirs
  rm -f "$ROOT/$d/f"; before="$(snap)"
  conf_run configure; rc=$?
  conf_data_refused "$d empty (lost+found aside)" "configure: refused: $ROOT/$d is empty" "$(grep -B9 -xF -- "$(dchk "$d")" <<< "$DCHK_ALL")"
done
conf_setup; echo done > "$ROOT/cutover-state/cutover-done"; data_dirs
rm -rf "${ROOT:?}/openldap-config"; before="$(snap)"
conf_run configure; rc=$?
conf_data_refused "openldap-config missing" "configure: refused: $ROOT/openldap-config is missing" "$(dchk openldap-data)"
conf_setup; echo done > "$ROOT/cutover-state/cutover-done"; data_dirs; before="$(snap)"
CONF_EXTRA="STUB_KC_RUNNING=1 STUB_DATA_RC=125" conf_run configure; rc=$?
conf_data_refused "the data check failing (docker 125)" "could not check that $ROOT/openldap-data holds data (docker run exited 125)" "$(dchk openldap-data)"

# A failed apply skips reconcile; a failed reconcile; each passes its exit through, no marker.
conf_setup
CONF_EXTRA="STUB_KC_RUNNING=1 STUB_APPLY_RC=3" conf_run configure; rc=$?
[ "$rc" -eq 3 ] && conf_calls_ok apply && [ ! -e "$T/confin.reconcile" ] && [ ! -e "$ROOT/cutover-state/configured" ] \
  && echo "$OUT" | grep -q 'keycloak-configure apply exited 3 .*reconcile not run' && conf_no_value \
  && ok "configure with apply exiting 3: no reconcile, no marker, exit 3" || bad "configure apply failure" "rc=$rc; $OUT; $(cat "$T/log")"
# A re-run leaves no stale marker: counted, reset-off and configured removed before apply; a failed
# apply leaves none, a passing run only the new configured.
stale_markers() {   # an earlier run's configured, check-reset-off's reset-off and count-check's counted
  printf 'date 2026-11-15T00:00:00Z\napply ok\nreconcile ok\n' > "$ROOT/cutover-state/configured"
  printf 'date 2026-11-15T00:00:00Z\nresetPasswordAllowed false\n' > "$ROOT/cutover-state/reset-off"
  printf 'date 2026-11-15T00:00:00Z\nmanifests-sha256 %s\ncounts equal\n' "$UNP_M" > "$ROOT/cutover-state/counted"
}
conf_setup; stale_markers
CONF_EXTRA="STUB_KC_RUNNING=1 STUB_APPLY_RC=1" conf_run configure; rc=$?
[ "$rc" -eq 1 ] && conf_calls_ok apply && [ ! -e "$ROOT/cutover-state/configured" ] && [ ! -e "$ROOT/cutover-state/counted" ] \
  && [ ! -e "$ROOT/cutover-state/reset-off" ] && conf_no_value \
  && ok "configure re-run with apply failing: the earlier configured, reset-off and counted removed, no marker, exit 1" \
  || bad "configure stale markers on failure" "rc=$rc; $OUT; $(ls -A "$ROOT/cutover-state")"
conf_setup; stale_markers
conf_run configure; rc=$?
[ "$rc" -eq 0 ] && conf_calls_ok apply reconcile && configured_ok && ! grep -q 2026-11-15 "$ROOT/cutover-state/configured" \
  && [ ! -e "$ROOT/cutover-state/counted" ] && [ ! -e "$ROOT/cutover-state/reset-off" ] && conf_no_value \
  && ok "configure re-run: counted and reset-off removed (check-reset-off and count-check run again), configured rewritten" \
  || bad "configure stale markers on success" "rc=$rc; $OUT; $(ls -A "$ROOT/cutover-state")"
conf_setup; stale_markers; before="$(snap)"
CONF_EXTRA="" conf_run configure; rc=$?
[ "$rc" -eq 3 ] && echo "$OUT" | grep -qF "configure: refused: keycloak is not running" && [ -e "$ROOT/cutover-state/configured" ] \
  && [ -e "$ROOT/cutover-state/counted" ] && [ -e "$ROOT/cutover-state/reset-off" ] && [ "$(snap)" = "$before" ] \
  && ok "configure refused (keycloak not healthy): configured, reset-off and counted kept, nothing changed" \
  || bad "configure refusal kept markers" "rc=$rc; $OUT; $(ls -A "$ROOT/cutover-state")"
conf_setup
CONF_EXTRA="STUB_KC_RUNNING=1 STUB_RECONCILE_RC=1" conf_run configure; rc=$?
[ "$rc" -eq 1 ] && conf_calls_ok apply reconcile && [ ! -e "$ROOT/cutover-state/configured" ] \
  && echo "$OUT" | grep -q 'keycloak-configure reconcile exited 1' && conf_no_value \
  && ok "configure with reconcile exiting 1: no marker, exit 1" || bad "configure reconcile failure" "rc=$rc; $OUT; $(cat "$T/log")"

# The refusals: each exits 3 (2 for an ARG) with no run and nothing changed.
for var in IDP_LDAP_ADMIN_PASSWORD IDP_DEPLOY_DEX_CLIENT_SECRET; do
  for how in set empty; do
    if [ "$how" = set ]; then e="$var=$CL"; else e="$var="; fi
    conf_setup; before="$(snap)"
    CONF_EXTRA="STUB_KC_RUNNING=1 $e" conf_run configure; rc=$?
    [ ! -s "$T/log" ] || bad "configure with $var in its env called docker" "$(cat "$T/log")"
    conf_refused 3 "with $var in its environment ($how)" "configure: refused: $var is set in the environment"
  done
done
conf_setup; before="$(snap)"
conf_run configure extra; rc=$?
conf_refused 2 "with an ARG" "configure: usage: configure (no ARG)"
conf_setup; before="$(snap)"
STUB_HOST=test01 conf_run configure; rc=$?
[ ! -s "$T/log" ] || bad "configure on a replica called docker" "$(cat "$T/log")"
conf_refused 3 "on a replica" "configure: refused: not on a replica (test01)"
conf_setup; mv "$ROOT/cutover-state" "$ROOT/cutover-state.real"; ln -s "$ROOT/cutover-state.real" "$ROOT/cutover-state"; before="$(snap)"
conf_run configure; rc=$?
conf_refused 3 "with cutover-state a symlink" "$ROOT/cutover-state is a symlink"
conf_setup; rm -f "$ROOT/cutover-state/started-keycloak"; before="$(snap)"
conf_run configure; rc=$?
conf_refused 3 "with no started-keycloak marker (the gate)" "configure: refused: cutover marker missing or invalid: started-keycloak ("
conf_setup; before="$(snap)"
CONF_EXTRA="" conf_run configure; rc=$?
conf_refused 3 "with keycloak not running" "configure: refused: keycloak is not running, not running and healthy"
conf_setup; before="$(snap)"
CONF_EXTRA="STUB_KC_RUNNING=1 STUB_KC_HEALTH=starting" conf_run configure; rc=$?
conf_refused 3 "with keycloak starting" "configure: refused: keycloak is starting"
conf_setup; before="$(snap)"; rm -f "$T/confin".*
STUB_KC_RUNNING=1 tty_run configure; rc=$?
conf_refused 3 "with a terminal on stdin" "configure: refused: stdin is a terminal"
for c in "empty stdin::1" "a blank line 1:"$'\n'"$CD"$'\n'":1" "no line 2:$CL"$'\n'":2" "a blank line 2:$CL"$'\n\n'":2"; do
  conf_setup; before="$(snap)"
  CONF_STDIN="${c#*:}"; CONF_STDIN="${CONF_STDIN%:*}"
  conf_run configure; rc=$?
  unset CONF_STDIN
  if [ "${c##*:}" = 1 ]; then n=IDP_LDAP_ADMIN_PASSWORD; else n=IDP_DEPLOY_DEX_CLIENT_SECRET; fi
  conf_refused 3 "with ${c%%:*}" "configure: refused: no $n value read on stdin (line ${c##*:})"
done
for order in "up configure" "verify configure"; do
  conf_setup; before="$(snap)"
  # shellcheck disable=SC2086
  conf_run $order; rc=$?
  conf_refused 3 "combined (${order%% *} first)" "configure: refused: run it alone"
done

# Under xtrace (SHELLOPTS=xtrace inherited, or bash -x): traced up to the reads, neither value in
# any trace, argv or file; both runs still get them.
for mode in SHELLOPTS bash-x; do
  conf_setup
  if [ "$mode" = SHELLOPTS ]; then
    CONF_EXTRA="STUB_KC_RUNNING=1 SHELLOPTS=xtrace" conf_run configure; rc=$?
  else
    LEAF_BASH_X=1 conf_run configure; rc=$?
  fi
  [ "$rc" -eq 0 ] && grep -q '^+.*do_configure' <<< "$OUT" && conf_calls_ok apply reconcile && configured_ok && conf_no_value \
    && ok "configure under xtrace ($mode): traced up to the reads, neither value in any trace, argv or file; configured" \
    || bad "configure xtrace $mode" "rc=$rc; $(grep -c '^+' <<< "$OUT") trace lines; $(cat "$T/log")"
done
rm -f "$T/confin".* "$T/confwant"

# --- check-reset-off (cutover step 6, after configure): keycloak-configure check-reset-off ---
# One stand-in value (CD) as one line on stdin (RO_STDIN, a plain global, replaces it when set). The
# run's stdin goes to $T/confin.check-reset-off: exactly theOrg's one VAULT_DEX_CLIENT_SECRET= line.
printf 'VAULT_DEX_CLIENT_SECRET=%s\n' "$CD" > "$T/rowant"
ro_setup() {   # what configure leaves, and an earlier check's reset-off (2026-11-15)
  conf_setup
  printf 'date 2026-11-16T00:00:00Z\napply ok\nreconcile ok\n' > "$ROOT/cutover-state/configured"
  printf 'date 2026-11-15T00:00:00Z\nresetPasswordAllowed false\n' > "$ROOT/cutover-state/reset-off"
}
ro_run() {   # ro_run SWITCH...: conf_run's form with the one value on stdin
  local LEAF_STDIN
  if [ -n "${RO_STDIN+x}" ]; then LEAF_STDIN="$RO_STDIN"; else LEAF_STDIN="$CD"$'\n'; fi
  rm -f "$T/confin".*
  LEAF_EXTRA="${CONF_EXTRA-STUB_KC_RUNNING=1} STUB_ENV_NAMES=1 STUB_CONF_IN=$T/confin" leaf_run "$@"
}
ro_calls_ok() {   # kc_health's two calls, then exactly the one run; no secret name in any call's env; its stdin exactly one line
  [ "$(grep '^docker ' "$T/log")" = "$(printf '%s\n%s\n%s' "$KC_PS" "$KC_INSPECT" "$CONF_RUN check-reset-off")" ] \
    && [ "$(grep -c '^ENVNAMES' "$T/log")" -eq 3 ] && [ "$(grep '^ENVNAMES' "$T/log" | sort -u)" = "ENVNAMES" ] \
    && cmp -s "$T/rowant" "$T/confin.check-reset-off" && [ "$(wc -l < "$T/confin.check-reset-off" | tr -d ' ')" -eq 1 ] \
    && [ "$(ls "$T" | grep -c '^confin\.[^.]*$')" -eq 1 ]
}
reset_off_ok() {   # reset-off: a new UTC date, resetPasswordAllowed false; configured kept; no temp marker
  local f="$ROOT/cutover-state/reset-off"
  [ -f "$f" ] && [ "$(wc -l < "$f" | tr -d ' ')" -eq 2 ] \
    && grep -qE '^date [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' "$f" && ! grep -q 2026-11-15 "$f" \
    && [ "$(sed -n 2p "$f")" = "resetPasswordAllowed false" ] && configured_ok \
    && [ -z "$(ls -A "$ROOT/cutover-state" | grep '^\.' | grep -vxF .lock)" ]
}
ro_refused() {   # ro_refused CODE WHAT PATTERN: that exit, PATTERN in the output, no run, nothing changed
  [ "$rc" -eq "$1" ] && echo "$OUT" | grep -q -- "$3" && ! grep -q ' run ' "$T/log" \
    && [ -z "$(ls "$T" | grep '^confin\.')" ] && [ "$(snap)" = "$before" ] && conf_no_value \
    && ok "check-reset-off $2: refused ($1), no run, nothing changed" || bad "check-reset-off $2" "rc=$rc; $OUT; $(cat "$T/log")"
}

# The happy path, a re-run, and a re-run after cutover-done (no data check: it only reads).
ro_setup
ro_run check-reset-off; rc=$?
[ "$rc" -eq 0 ] && ro_calls_ok && reset_off_ok && conf_no_value \
  && ok "check-reset-off: keycloak healthy, then the exact run with one VAULT_DEX_CLIENT_SECRET= line on its stdin alone; reset-off rewritten" \
  || bad "check-reset-off happy" "rc=$rc; $OUT; $(cat "$T/log")"
ro_run check-reset-off; rc=$?
[ "$rc" -eq 0 ] && ro_calls_ok && reset_off_ok && conf_no_value \
  && ok "check-reset-off a second time (read-only): runs again (0)" || bad "check-reset-off re-run" "rc=$rc; $OUT; $(cat "$T/log")"
echo done > "$ROOT/cutover-state/cutover-done"
ro_run check-reset-off; rc=$?
[ "$rc" -eq 0 ] && ro_calls_ok && reset_off_ok && conf_no_value \
  && ok "check-reset-off after cutover-done: runs (0), no data check" || bad "check-reset-off after cutover-done" "rc=$rc; $OUT; $(cat "$T/log")"

# theOrg's exit 1 (not false) and 3 (refused its stdin) pass through; the earlier reset-off is gone.
for code in 1 3; do
  ro_setup
  CONF_EXTRA="STUB_KC_RUNNING=1 STUB_RESETOFF_RC=$code" ro_run check-reset-off; rc=$?
  [ "$rc" -eq "$code" ] && ro_calls_ok && [ ! -e "$ROOT/cutover-state/reset-off" ] && configured_ok \
    && echo "$OUT" | grep -q "keycloak-configure check-reset-off exited $code .*no reset-off marker" && conf_no_value \
    && ok "check-reset-off with the check exiting $code: exit $code, the earlier reset-off removed, no marker" \
    || bad "check-reset-off exit $code" "rc=$rc; $OUT; $(ls -A "$ROOT/cutover-state")"
done

# The refusals: each exits 3 (2 for an ARG) with no run and nothing changed (the earlier reset-off kept).
for how in set empty; do
  if [ "$how" = set ]; then e="IDP_DEPLOY_DEX_CLIENT_SECRET=$CD"; else e="IDP_DEPLOY_DEX_CLIENT_SECRET="; fi
  ro_setup; before="$(snap)"
  CONF_EXTRA="STUB_KC_RUNNING=1 $e" ro_run check-reset-off; rc=$?
  [ ! -s "$T/log" ] || bad "check-reset-off with the value in its env called docker" "$(cat "$T/log")"
  ro_refused 3 "with IDP_DEPLOY_DEX_CLIENT_SECRET in its environment ($how)" "check-reset-off: refused: IDP_DEPLOY_DEX_CLIENT_SECRET is set in the environment"
done
ro_setup; before="$(snap)"
ro_run check-reset-off extra; rc=$?
ro_refused 2 "with an ARG" "check-reset-off: usage: check-reset-off (no ARG)"
ro_setup; before="$(snap)"
STUB_HOST=test01 ro_run check-reset-off; rc=$?
[ ! -s "$T/log" ] || bad "check-reset-off on a replica called docker" "$(cat "$T/log")"
ro_refused 3 "on a replica" "check-reset-off: refused: not on a replica (test01)"
ro_setup; mv "$ROOT/cutover-state" "$ROOT/cutover-state.real"; ln -s "$ROOT/cutover-state.real" "$ROOT/cutover-state"; before="$(snap)"
ro_run check-reset-off; rc=$?
ro_refused 3 "with cutover-state a symlink" "$ROOT/cutover-state is a symlink"
ro_setup; rm -f "$ROOT/cutover-state/configured"; before="$(snap)"
ro_run check-reset-off; rc=$?
ro_refused 3 "with no configured marker (the gate)" "check-reset-off: refused: cutover marker missing or invalid: configured ("
ro_setup; before="$(snap)"
CONF_EXTRA="" ro_run check-reset-off; rc=$?
ro_refused 3 "with keycloak not running" "check-reset-off: refused: keycloak is not running, not running and healthy"
ro_setup; before="$(snap)"
CONF_EXTRA="STUB_KC_RUNNING=1 STUB_KC_HEALTH=starting" ro_run check-reset-off; rc=$?
ro_refused 3 "with keycloak starting" "check-reset-off: refused: keycloak is starting"
ro_setup; before="$(snap)"; rm -f "$T/confin".*
STUB_KC_RUNNING=1 tty_run check-reset-off; rc=$?
ro_refused 3 "with a terminal on stdin" "check-reset-off: refused: stdin is a terminal"
for c in "empty stdin:" "a blank line:"$'\n'; do
  ro_setup; before="$(snap)"
  RO_STDIN="${c#*:}"
  ro_run check-reset-off; rc=$?
  unset RO_STDIN
  ro_refused 3 "with ${c%%:*}" "check-reset-off: refused: no IDP_DEPLOY_DEX_CLIENT_SECRET value read on stdin"
done
for order in "up check-reset-off" "verify check-reset-off"; do
  ro_setup; before="$(snap)"
  # shellcheck disable=SC2086
  ro_run $order; rc=$?
  ro_refused 3 "combined (${order%% *} first)" "check-reset-off: refused: run it alone"
done

# Under xtrace (SHELLOPTS=xtrace inherited, or bash -x): traced up to the read, the value in no
# trace, argv or file; the run still gets it.
for mode in SHELLOPTS bash-x; do
  ro_setup
  if [ "$mode" = SHELLOPTS ]; then
    CONF_EXTRA="STUB_KC_RUNNING=1 SHELLOPTS=xtrace" ro_run check-reset-off; rc=$?
  else
    LEAF_BASH_X=1 ro_run check-reset-off; rc=$?
  fi
  [ "$rc" -eq 0 ] && grep -q '^+.*do_check_reset_off' <<< "$OUT" && ro_calls_ok && reset_off_ok && conf_no_value \
    && ok "check-reset-off under xtrace ($mode): traced up to the read, the value in no trace, argv or file; reset-off" \
    || bad "check-reset-off xtrace $mode" "rc=$rc; $(grep -c '^+' <<< "$OUT") trace lines; $(cat "$T/log")"
done

# --- check-mail-off (theOrg #98 at d706369c, cutover step 6): read-only, the mode by configured ---
# Realm mode (configured present): kc_health's two calls, then `check-mail-off`; without-realm mode
# (no configured): `check-mail-off --without-realm` alone, no keycloak read. The run's stdin goes to
# $T/confin.check-mail-off or $T/confin.check-mail-off--without-realm (the stub's names by mode):
# exactly the one VAULT_DEX_CLIENT_SECRET= line ($T/rowant). No marker is written or removed.
mo_setup() {   # mo_setup realm|without-realm: ro_setup's markers (configured removed for without-realm)
  ro_setup
  [ "$1" = realm ] || rm -f "$ROOT/cutover-state/configured"
}
mo_state() { ls -A "$ROOT/cutover-state" | grep -vxF .lock; cat "$ROOT/cutover-state/"* 2>/dev/null; }
# Before the run, the image check: `docker image inspect` of compose.yml's keycloak-configure image.
MO_INSPECT="docker image inspect $CONF_IMG"
grep -qE ':[0-9a-f]{40}@sha256:[0-9a-f]{64}$' <<< "$MO_INSPECT" || bad "check-mail-off image name" "no keycloak-configure image read from compose.yml: $MO_INSPECT"
mo_calls_ok() {   # mo_calls_ok MODE: that mode's calls; no secret name in any call's env; the run's stdin exactly one line
  local want n f
  if [ "$1" = realm ]; then
    want="$(printf '%s\n%s\n%s\n%s' "$KC_PS" "$KC_INSPECT" "$MO_INSPECT" "$CONF_RUN check-mail-off")"; n=4; f="$T/confin.check-mail-off"
  else
    want="$(printf '%s\n%s' "$MO_INSPECT" "$CONF_RUN check-mail-off --without-realm")"; n=2; f="$T/confin.check-mail-off--without-realm"
  fi
  [ "$(grep '^docker ' "$T/log")" = "$want" ] \
    && [ "$(grep -c '^ENVNAMES' "$T/log")" -eq "$n" ] && [ "$(grep '^ENVNAMES' "$T/log" | sort -u)" = "ENVNAMES" ] \
    && cmp -s "$T/rowant" "$f" && [ "$(wc -l < "$f" | tr -d ' ')" -eq 1 ] \
    && [ "$(ls "$T" | grep -c '^confin\.[^.]*$')" -eq 1 ]
}
mo_refused() {   # mo_refused CODE WHAT PATTERN: that exit, PATTERN in the output, no run, nothing changed
  [ "$rc" -eq "$1" ] && echo "$OUT" | grep -q -- "$3" && ! grep -q ' run ' "$T/log" \
    && [ -z "$(ls "$T" | grep '^confin\.')" ] && [ "$(snap)" = "$before" ] && conf_no_value \
    && ok "check-mail-off $2: refused ($1), no run, nothing changed" || bad "check-mail-off $2" "rc=$rc; $OUT; $(cat "$T/log")"
}

# Both modes: the exact run (no argv tail in realm mode, --without-realm otherwise), the value on its
# stdin alone and in no argv, the mode named, 0 passed through, no marker written or removed.
# Without-realm runs with keycloak not running (it reads no Keycloak).
for mode in realm without-realm; do
  mo_setup "$mode"; mbefore="$(mo_state)"
  if [ "$mode" = realm ]; then ro_run check-mail-off; rc=$?; else CONF_EXTRA="" ro_run check-mail-off; rc=$?; fi
  [ "$rc" -eq 0 ] && mo_calls_ok "$mode" && [ "$(mo_state)" = "$mbefore" ] && conf_no_value \
    && echo "$OUT" | grep -qF "check-mail-off: $mode mode (" && echo "$OUT" | grep -qF "mail is off ($mode mode); no marker written" \
    && ok "check-mail-off ($mode mode): the exact run with one VAULT_DEX_CLIENT_SECRET= line on its stdin alone, 0, no marker written or removed" \
    || bad "check-mail-off $mode happy" "rc=$rc; $OUT; $(cat "$T/log")"
  # Without-realm says plainly that the live realm was not read; realm mode does not.
  if [ "$mode" = realm ]; then
    ! echo "$OUT" | grep -q 'live realm.*not read' && ok "check-mail-off (realm mode): no unread-realm notice" \
      || bad "check-mail-off realm notice" "$OUT"
  else
    echo "$OUT" | grep -qF "check-mail-off: without-realm mode (live realm not read; run again after configure)" \
      && echo "$OUT" | grep -qF "no marker written; the live realm was not read: run again after configure" \
      && ok "check-mail-off (without-realm mode): the output says the live realm was not read" \
      || bad "check-mail-off without-realm notice" "$OUT"
  fi
done
# Under xtrace (SHELLOPTS=xtrace inherited, or bash -x), realm mode: traced up to the read, the
# value in no trace, argv or file; the run still gets it; no marker change.
for xm in SHELLOPTS bash-x; do
  mo_setup realm; mbefore="$(mo_state)"
  if [ "$xm" = SHELLOPTS ]; then
    CONF_EXTRA="STUB_KC_RUNNING=1 SHELLOPTS=xtrace" ro_run check-mail-off; rc=$?
  else
    LEAF_BASH_X=1 ro_run check-mail-off; rc=$?
  fi
  [ "$rc" -eq 0 ] && grep -q '^+.*do_check_mail_off' <<< "$OUT" && mo_calls_ok realm && [ "$(mo_state)" = "$mbefore" ] && conf_no_value \
    && ok "check-mail-off under xtrace ($xm): traced up to the read, the value in no trace, argv or file; no marker change" \
    || bad "check-mail-off xtrace $xm" "rc=$rc; $(grep -c '^+' <<< "$OUT") trace lines; $(cat "$T/log")"
done
# A re-run in realm mode after cutover-done (read-only): runs again (0), no data check.
mo_setup realm; echo done > "$ROOT/cutover-state/cutover-done"; mbefore="$(mo_state)"
ro_run check-mail-off; rc=$?
[ "$rc" -eq 0 ] && mo_calls_ok realm && [ "$(mo_state)" = "$mbefore" ] && conf_no_value \
  && ok "check-mail-off after cutover-done: runs (0), no data check, no marker change" || bad "check-mail-off after cutover-done" "rc=$rc; $OUT; $(cat "$T/log")"

# theOrg's exit 1 (mail on or not proven off) and 3 (refused its stdin) pass through, each mode; no marker change.
for mode in realm without-realm; do
  for code in 1 3; do
    mo_setup "$mode"; mbefore="$(mo_state)"
    if [ "$mode" = realm ]; then x="STUB_KC_RUNNING=1 STUB_MAILOFF_RC=$code"; else x="STUB_MAILOFF_RC=$code"; fi
    CONF_EXTRA="$x" ro_run check-mail-off; rc=$?
    [ "$rc" -eq "$code" ] && mo_calls_ok "$mode" && [ "$(mo_state)" = "$mbefore" ] && conf_no_value \
      && echo "$OUT" | grep -q "keycloak-configure check-mail-off ($mode mode) exited $code" && ! echo "$OUT" | grep -q 'mail is off' \
      && ok "check-mail-off ($mode mode) with the check exiting $code: exit $code, no marker written or removed" \
      || bad "check-mail-off $mode exit $code" "rc=$rc; $OUT; $(ls -A "$ROOT/cutover-state")"
  done
done

# The refusals: each exits 3 (2 for an ARG) with no run and nothing changed.
for how in set empty; do
  if [ "$how" = set ]; then e="IDP_DEPLOY_DEX_CLIENT_SECRET=$CD"; else e="IDP_DEPLOY_DEX_CLIENT_SECRET="; fi
  mo_setup realm; before="$(snap)"
  CONF_EXTRA="STUB_KC_RUNNING=1 $e" ro_run check-mail-off; rc=$?
  [ ! -s "$T/log" ] || bad "check-mail-off with the value in its env called docker" "$(cat "$T/log")"
  mo_refused 3 "with IDP_DEPLOY_DEX_CLIENT_SECRET in its environment ($how)" "check-mail-off: refused: IDP_DEPLOY_DEX_CLIENT_SECRET is set in the environment"
done
for a in extra --without-realm; do
  mo_setup without-realm; before="$(snap)"
  ro_run check-mail-off "$a"; rc=$?
  mo_refused 2 "with an ARG ($a)" "check-mail-off: usage: check-mail-off (no ARG"
done
mo_setup realm; before="$(snap)"
STUB_HOST=test01 ro_run check-mail-off; rc=$?
[ ! -s "$T/log" ] || bad "check-mail-off on a replica called docker" "$(cat "$T/log")"
mo_refused 3 "on a replica" "check-mail-off: refused: not on a replica (test01)"
for mode in realm without-realm; do
  mo_setup "$mode"; echo "rolled back to the Mini" > "$ROOT/cutover-state/rolled-back"; before="$(snap)"
  ro_run check-mail-off; rc=$?
  mo_refused 3 "rolled back ($mode mode's markers)" "check-mail-off: refused: .*/rolled-back exists"
done
mo_setup realm; before="$(snap)"
CONF_EXTRA="" ro_run check-mail-off; rc=$?
mo_refused 3 "in realm mode with keycloak not running" "check-mail-off: refused: keycloak is not running, not running and healthy (realm mode needs it)"
# configured a dangling symlink still chooses realm mode: its gate refuses (configured is not a
# file), never a without-realm run.
mo_setup realm; rm -f "$ROOT/cutover-state/configured"; ln -s "$ROOT/nowhere" "$ROOT/cutover-state/configured"; before="$(snap)"
ro_run check-mail-off; rc=$?
! echo "$OUT" | grep -q 'without-realm' || bad "check-mail-off with configured a dangling symlink ran without-realm" "$OUT"
mo_refused 3 "with configured a dangling symlink (realm mode: its gate)" "check-mail-off: refused: cutover marker missing or invalid: configured (in"
# The keycloak-configure image not on d05 (a pull failure would read as theOrg's exit 1): refused
# after the image check, before any compose run, each mode.
for mode in realm without-realm; do
  mo_setup "$mode"; before="$(snap)"
  if [ "$mode" = realm ]; then x="STUB_KC_RUNNING=1 STUB_MISSING=1"; else x="STUB_MISSING=1"; fi
  CONF_EXTRA="$x" ro_run check-mail-off; rc=$?
  [ "$(grep '^docker ' "$T/log" | tail -n 1)" = "$MO_INSPECT" ] || bad "check-mail-off $mode image missing: last call not the image check" "$(cat "$T/log")"
  mo_refused 3 "($mode mode) with the keycloak-configure image not on d05" "check-mail-off: refused: the keycloak-configure image is not on d05; pull it first (the apps phase)"
done
mo_setup without-realm; before="$(snap)"; rm -f "$T/confin".*
tty_run check-mail-off; rc=$?
mo_refused 3 "with a terminal on stdin" "check-mail-off: refused: stdin is a terminal"
mo_setup without-realm; before="$(snap)"
RO_STDIN=""
ro_run check-mail-off; rc=$?
unset RO_STDIN
mo_refused 3 "with empty stdin" "check-mail-off: refused: no IDP_DEPLOY_DEX_CLIENT_SECRET value read on stdin"
rm -f "$T/confin".* "$T/rowant"

# --- up and verify past cutover-done (d05): keycloak-db, openldap and keycloak together ---
# Two distinct stand-in values by prefix assignment (exported into run's environment for that call
# alone); the up call's environment goes to $T/upenv (a temp file read only by the checks).
UPD="stand-in-db-$$" UPL="stand-in-ldap-$$"
DONE_UP="--profile restored up -d --wait --wait-timeout 300 keycloak-db openldap keycloak"
done_host() {   # a fresh host whose cutover-state holds cutover-done, and the three data dirs holding data
  reset_host; rm -f "$T/upenv"
  mkdir -p "$ROOT/cutover-state"
  printf 'date 2026-11-16T00:00:00Z\nmanifests-sha256 %s\n' "$UNP_M" > "$ROOT/cutover-state/cutover-done"
  data_dirs
}
up_starts() { grep -E '^docker compose .* (up|run|start|create)( |$)' "$T/log" | sed -E 's/^docker compose -f compose.yml -f compose.keycloak-spiffe.yml //'; }
# up_env_ok: the up call's environment has no POSTGRES_PASSWORD (keycloak-db needs it only for its
# init, init-db's), no KC_DB_PASSWORD (keycloak: SecretSpec), no by-hand IDP_KEYCLOAK_DB_PASSWORD,
# and no LDAP name and neither value (theOrg #1891: openldap runs with KEEP_EXISTING_CONFIG=true).
up_env_ok() {
  [ -s "$T/upenv" ] \
    && ! grep -qE '^(POSTGRES_PASSWORD|KC_DB_PASSWORD|IDP_KEYCLOAK_DB_PASSWORD|PGPASSWORD|VAULT_DEX_CLIENT_SECRET)=' "$T/upenv" \
    && ! grep -qE '^(LDAP_ADMIN_PASSWORD|LDAP_CONFIG_PASSWORD|IDP_LDAP_ADMIN_PASSWORD)=' "$T/upenv" \
    && ! grep -qF -- "$UPD" "$T/upenv" && ! grep -qF -- "$UPL" "$T/upenv"
}
done_host
IDP_KEYCLOAK_DB_PASSWORD="$UPD" IDP_LDAP_ADMIN_PASSWORD="$UPL" STUB_UP_ENV="$T/upenv" run up; rc=$?
[ "$rc" -eq 0 ] && [ "$(up_starts)" = "$DONE_UP" ] && echo "$OUT" | grep -q 'keycloak-db, openldap and keycloak are healthy' \
  && ok "up past cutover-done: one start, $DONE_UP" || bad "post-cutover up start" "rc=$rc; $OUT; $(cat "$T/log")"
up_env_ok \
  && ok "up past cutover-done with both values given by hand: no POSTGRES_PASSWORD, KC_DB_PASSWORD or LDAP name, and neither value, reaches compose (#1891)" \
  || bad "post-cutover up environment" "$(grep -oE '^[A-Z_]*(PASSWORD|SECRET)=' "$T/upenv" 2>/dev/null | tr '\n' ' ')"
vol_n="$(grep -nxF "docker volume create $SOCK_VOL" "$T/log" | cut -d: -f1)"
up_n="$(grep -nE '^docker compose .* up ' "$T/log" | cut -d: -f1)"
[ "$(grep -c '^docker volume create ' "$T/log")" -eq 1 ] && [ -n "$vol_n" ] && [ -n "$up_n" ] && [ "$vol_n" -lt "$up_n" ] \
  && [ -f "$T/net/volume.$SOCK_VOL" ] \
  && ok "up past cutover-done: the absent socket volume made once, before the compose up" || bad "post-cutover up volume" "$(cat "$T/log")"
done_host; : > "$T/net/volume.$SOCK_VOL"
IDP_KEYCLOAK_DB_PASSWORD="$UPD" IDP_LDAP_ADMIN_PASSWORD="$UPL" run up; rc=$?
[ "$rc" -eq 0 ] && [ "$(up_starts)" = "$DONE_UP" ] && grep -qxF "docker volume inspect $SOCK_VOL" "$T/log" \
  && ! grep -q '^docker volume create ' "$T/log" && ! echo "$OUT" | grep -q "volume $SOCK_VOL: creating" \
  && ok "up past cutover-done with the socket volume present: inspected, not created; the one start" || bad "post-cutover up volume present" "rc=$rc; $OUT; $(cat "$T/log")"
done_host
IDP_KEYCLOAK_DB_PASSWORD="$UPD" IDP_LDAP_ADMIN_PASSWORD="$UPL" STUB_VOL_CREATE_RC=1 run up; rc=$?
[ "$rc" -eq 1 ] && [ -z "$(up_starts)" ] && [ ! -e "$T/net/volume.$SOCK_VOL" ] \
  && echo "$OUT" | grep -qxF "[ERROR] cannot create volume $SOCK_VOL; keycloak cannot start without it" && ! grep -qF stand-in <<< "$OUT" \
  && ok "up past cutover-done with the volume create failing: exit 1, no compose up" || bad "post-cutover up volume create failure" "rc=$rc; $OUT; $(cat "$T/log")"
done_host
IDP_KEYCLOAK_DB_PASSWORD="$UPD" IDP_LDAP_ADMIN_PASSWORD="$UPL" STUB_UP_ENV="$T/upenv" run up; rc=$?
! grep -qF stand-in "$T/log" && ! grep -qF stand-in <<< "$OUT" \
  && ok "up past cutover-done: neither value in any docker argv or the output" || bad "post-cutover up leaks a value"
[ "$(grep -F ':/d:ro ' "$T/log" | grep -vF PG_VERSION)" = "$DCHK_ALL" ] \
  && [ "$(grep -F ':/d:ro ' "$T/log" | grep -cF PG_VERSION)" -eq 1 ] \
  && [ "$(grep -F ':/d:ro ' "$T/log" | tail -1 | grep -cF "$ROOT/keycloak-db:/d:ro $DB_IMAGE -c if test -f /d/PG_VERSION")" -eq 1 ] \
  && ok "up past cutover-done: the three data checks, then keycloak-db's PG_VERSION check; read-only, no pull, no network, keycloak-db's image" \
  || bad "post-cutover up data checks" "$(grep '^docker run' "$T/log")"
# A data dir missing or empty (or the check failing): exit 1, no compose up, no value in the output;
# a missing dir is never created (no docker -v, no ensure_dirs).
up_data_refused() {   # up_data_refused WHAT PATTERN
  [ "$rc" -eq 1 ] && echo "$OUT" | grep -qF -- "$2" && [ -z "$(up_starts)" ] && ! grep -qF stand-in <<< "$OUT" \
    && ! grep -q '^docker volume ' "$T/log" \
    && ok "up past cutover-done with $1: refused (1), no volume call, no compose up" || bad "post-cutover up with $1" "rc=$rc; $OUT; $(cat "$T/log")"
}
for d in openldap-data openldap-config keycloak-db; do
  done_host; rm -f "$ROOT/$d/f"
  IDP_KEYCLOAK_DB_PASSWORD="$UPD" IDP_LDAP_ADMIN_PASSWORD="$UPL" run up; rc=$?
  up_data_refused "$d empty (lost+found aside)" "up: refused: $ROOT/$d is empty"
done
for d in openldap-data keycloak-db; do
  done_host; rm -rf "${ROOT:?}/$d"
  IDP_KEYCLOAK_DB_PASSWORD="$UPD" IDP_LDAP_ADMIN_PASSWORD="$UPL" run up; rc=$?
  up_data_refused "$d missing" "up: refused: $ROOT/$d is missing"
  [ ! -e "$ROOT/$d" ] && ! grep -qF "$ROOT/$d:/d:ro" "$T/log" \
    && ok "up past cutover-done with $d missing: not created, never mounted" || bad "post-cutover up created $d" "$(ls "$ROOT")"
done
done_host
IDP_KEYCLOAK_DB_PASSWORD="$UPD" IDP_LDAP_ADMIN_PASSWORD="$UPL" STUB_DATA_RC=125 run up; rc=$?
up_data_refused "the data check failing (docker 125)" "could not check that $ROOT/openldap-data holds data (docker run exited 125)"
# theOrg #1891: up needs no IDP_LDAP_ADMIN_PASSWORD (d05/host.toml start_env no longer sends it);
# without it, or with it empty, up starts all three and openldap's up gets no LDAP name.
for how in absent empty; do
  done_host
  if [ "$how" = absent ]; then
    IDP_KEYCLOAK_DB_PASSWORD="$UPD" STUB_UP_ENV="$T/upenv" run up; rc=$?
  else
    IDP_KEYCLOAK_DB_PASSWORD="$UPD" IDP_LDAP_ADMIN_PASSWORD="" STUB_UP_ENV="$T/upenv" run up; rc=$?
  fi
  [ "$rc" -eq 0 ] && [ "$(up_starts)" = "$DONE_UP" ] && echo "$OUT" | grep -q 'keycloak-db, openldap and keycloak are healthy' \
    && ! echo "$OUT" | grep -q 'IDP_LDAP_ADMIN_PASSWORD' && up_env_ok \
    && ok "up past cutover-done with IDP_LDAP_ADMIN_PASSWORD $how: not refused; one start, no LDAP name or value in compose's environment (#1891)" \
    || bad "post-cutover up with IDP_LDAP_ADMIN_PASSWORD $how" "rc=$rc; $OUT; $(grep -oE '^[A-Z_]*(PASSWORD|SECRET)=' "$T/upenv" 2>/dev/null | tr '\n' ' ')"
done
# theOrg #1891: up takes no keycloak-db value; without one it starts all three all the same.
done_host
STUB_UP_ENV="$T/upenv" run up; rc=$?
[ "$rc" -eq 0 ] && [ "$(up_starts)" = "$DONE_UP" ] && up_env_ok \
  && ok "up past cutover-done with no value at all: one start, no secret name in compose's environment (#1891)" \
  || bad "post-cutover up without values" "rc=$rc; $OUT; $(grep -oE '^[A-Z_]*(PASSWORD|SECRET)=' "$T/upenv" 2>/dev/null | tr '\n' ' ')"
# keycloak-db's dir holding data but no PG_VERSION: refused after the data checks, before the volume.
done_host
STUB_KCDB_STATE=other run up; rc=$?
up_data_refused "keycloak-db holding no PG_VERSION" "up: refused: $ROOT/keycloak-db has no PG_VERSION but is not empty"
done_host
STUB_HOST=test01 run up; rc=$?
[ "$rc" -eq 0 ] && [ "$(up_starts)" = "up -d --no-deps --wait --wait-timeout 120 keycloak-db" ] && ! grep -q '^SET ' "$T/log" \
  && ! grep -q '^docker volume ' "$T/log" \
  && ok "up on a replica with cutover-done and no value: keycloak-db alone (M1), no secret name set, no volume call" || bad "replica up past cutover-done" "rc=$rc; $OUT; $(cat "$T/log")"
done_host
STUB_HOST=test01 IDP_KEYCLOAK_DB_PASSWORD="$UPD" IDP_LDAP_ADMIN_PASSWORD="$UPL" run up; rc=$?
[ "$rc" -eq 0 ] && [ "$(up_starts)" = "up -d --no-deps --wait --wait-timeout 120 keycloak-db" ] && ! grep -q '^SET ' "$T/log" \
  && ! grep -q '^docker volume ' "$T/log" && ! grep -qF stand-in <<< "$OUT" \
  && ok "up on a replica with cutover-done and both values by hand: keycloak-db alone (M1), no secret name set, no volume call" || bad "replica up past cutover-done with values" "rc=$rc; $OUT; $(cat "$T/log")"
done_host
IDP_KEYCLOAK_DB_PASSWORD="$UPD" IDP_LDAP_ADMIN_PASSWORD="$UPL" STUB_UP_RC=1 run up; rc=$?
[ "$rc" -eq 1 ] && echo "$OUT" | grep -q 'did not all become healthy' \
  && ok "up past cutover-done with the start failing: exit 1, named" || bad "post-cutover up failing" "rc=$rc; $OUT"
# verify past cutover-done: openldap and keycloak fatal too, on d05 alone.
done_host
IDP_KEYCLOAK_DB_PASSWORD="$UPD" IDP_LDAP_ADMIN_PASSWORD="$UPL" run up >/dev/null
STUB_DB_RUNNING=1 STUB_KC_RUNNING=1 run verify; rc=$?
[ "$rc" -eq 0 ] && echo "$OUT" | grep -q '\] openldap healthy' && echo "$OUT" | grep -q '\] keycloak healthy' \
  && ok "verify past cutover-done: openldap and keycloak healthy pass" || bad "post-cutover verify" "rc=$rc; $OUT"
# keycloak's SecretSpec check (check_kc_spiffe; theOrg #1716): its container's image is image-id
# keycloak's, its environment's names (a docker template, names only) have no KC_DB_PASSWORD and no
# name containing TOKEN; then exactly KC_SPIFFE_OK. The stub prints a name with the value
# kc-env-value-marker for any other inspect format of kcid, so a check that read a value would show it
# (a marker on a name that is no secret's, so the fixture never looks like a secret).
KC_SPIFFE_OK="[INFO] keycloak healthy, started through SecretSpec by its SPIFFE identity"
KC_ENVNAMES='docker inspect -f {{range .Config.Env}}{{index (split . "=") 0}}{{"\n"}}{{end}} kcid'
KC_ID_AB="sha256:$(printf 'ab%.0s' {1..32})" KC_ID_CD="sha256:$(printf 'cd%.0s' {1..32})"
kc_inspects_ok() {   # every docker inspect of kcid is the health, .Image or names-only template; no value printed
  [ -z "$(grep '^docker inspect ' "$T/log" | grep ' kcid$' | grep -vxF -e "$KC_INSPECT" -e "docker inspect -f {{.Image}} kcid" -e "$KC_ENVNAMES")" ] \
    && ! grep -qF kc-env-value-marker <<< "$OUT" && ! grep -qF kc-env-value-marker "$T/log"
}
[ "$rc" -eq 0 ] && [ "$(grep -cxF "$KC_SPIFFE_OK" <<< "$OUT")" -eq 1 ] && grep -qxF "docker inspect -f {{.Image}} kcid" "$T/log" \
  && grep -qxF "$KC_ENVNAMES" "$T/log" && kc_inspects_ok \
  && grep -qxF "docker compose -f compose.yml -f compose.keycloak-spiffe.yml --profile restored config --images keycloak" "$T/log" \
  && grep -qxF "docker image inspect -f {{.Id}} gitea.asyla.org/theorg/identity-platform-keycloak-spiffe:standin" "$T/log" \
  && ok "verify past cutover-done: keycloak runs compose.keycloak-spiffe.yml's image with no KC_DB_PASSWORD or TOKEN name; prints exactly '$KC_SPIFFE_OK'; no value read" \
  || bad "post-cutover verify SecretSpec" "rc=$rc; $OUT; $(cat "$T/log")"
kc_spiffe_bad() {   # kc_spiffe_bad WHAT PATTERN: rc 1, PATTERN in an [ERROR] line, no KC_SPIFFE_OK, no value
  [ "$rc" -eq 1 ] && echo "$OUT" | grep -F '[ERROR] keycloak: ' | grep -qF -- "$2" && ! grep -qxF "$KC_SPIFFE_OK" <<< "$OUT" \
    && kc_inspects_ok && ok "verify past cutover-done with $1: fails (1), named, no SecretSpec line, no value" \
    || bad "post-cutover verify $1" "rc=$rc; $OUT; $(cat "$T/log")"
}
STUB_DB_RUNNING=1 STUB_KC_RUNNING=1 STUB_KC_ENV="PATH KC_DB KC_DB_PASSWORD OPENBAO_ADDR" run verify; rc=$?
kc_spiffe_bad "KC_DB_PASSWORD in keycloak's environment" "its environment names KC_DB_PASSWORD (KC_DB_PASSWORD or a name containing TOKEN)"
STUB_DB_RUNNING=1 STUB_KC_RUNNING=1 STUB_KC_ENV="PATH KC_DB OPENBAO_ADDR SPIFFE_TOKEN_FILE" run verify; rc=$?
kc_spiffe_bad "a name containing TOKEN in keycloak's environment" "its environment names SPIFFE_TOKEN_FILE (KC_DB_PASSWORD"
STUB_DB_RUNNING=1 STUB_KC_RUNNING=1 STUB_KC_RUN_ID="$KC_ID_CD" run verify; rc=$?
kc_spiffe_bad "keycloak on another image" "its container runs image $KC_ID_CD, not $KC_ID_AB (compose.keycloak-spiffe.yml's); up recreates it"
STUB_DB_RUNNING=1 STUB_KC_RUNNING=1 STUB_KC_ENV=" " run verify; rc=$?
kc_spiffe_bad "keycloak's environment names unreadable" "its environment's names could not be read"
STUB_DB_RUNNING=1 STUB_KC_RUNNING=1 STUB_MISSING=1 run verify; rc=$?
kc_spiffe_bad "compose.keycloak-spiffe.yml's image missing here" "the id of compose.keycloak-spiffe.yml's image could not be read here"
STUB_DB_RUNNING=1 run verify; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'keycloak: not running (cutover-done exists)' \
  && ok "verify past cutover-done with keycloak not running: fails" || bad "post-cutover verify keycloak down" "rc=$rc; $OUT"
STUB_DB_RUNNING=1 STUB_KC_RUNNING=1 STUB_NO_OL=1 run verify; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'openldap: not running (cutover-done exists)' \
  && ok "verify past cutover-done with openldap not running: fails" || bad "post-cutover verify openldap down" "rc=$rc; $OUT"
STUB_DB_RUNNING=1 STUB_KC_RUNNING=1 STUB_OL_HEALTH=unhealthy run verify; rc=$?
[ "$rc" -ne 0 ] && echo "$OUT" | grep -q 'openldap: unhealthy (cutover-done exists)' \
  && ok "verify past cutover-done with openldap unhealthy: fails" || bad "post-cutover verify openldap unhealthy" "rc=$rc; $OUT"
STUB_HOST=test01 STUB_DB_RUNNING=1 run verify; rc=$?
[ "$rc" -eq 0 ] && ! echo "$OUT" | grep -qE '\] (openldap|keycloak)( healthy|:)' \
  && ok "verify on a replica with cutover-done: keycloak-db alone, no openldap or keycloak check" || bad "replica verify past cutover-done" "rc=$rc; $OUT"
rm -f "$ROOT/cutover-state/cutover-done"
STUB_DB_RUNNING=1 run verify; rc=$?
[ "$rc" -eq 0 ] && ! echo "$OUT" | grep -qE '\] (openldap|keycloak)( healthy|:)' \
  && ok "verify without cutover-done: keycloak not running is not checked (M1)" || bad "verify without cutover-done" "rc=$rc; $OUT"

# --- image-id keycloak (theOrg #1716; keycloak_holder.py's): the local id of the image the merged
# compose config names for keycloak, alone on stdout; local only (no pull, no token, no start) ---
KC_CFG="docker compose -f compose.yml -f compose.keycloak-spiffe.yml --profile restored config --images"
KC_REF_STANDIN="gitea.asyla.org/theorg/identity-platform-keycloak-spiffe:standin"
run image-id keycloak; rc=$?
[ "$rc" -eq 0 ] && [ "$OUT" = "$KC_ID_AB" ] \
  && [ "$(grep '^docker ' "$T/log")" = "$(printf '%s\n' "$KC_CFG keycloak" "$KC_CFG keycloak-db" "docker image inspect -f {{.Id}} $KC_REF_STANDIN")" ] \
  && ok "image-id keycloak: the id of the override's image alone (keycloak-db's image, its depends_on, set aside); no pull or start" \
  || bad "image-id" "rc=$rc; [$OUT]; $(cat "$T/log")"
STUB_KC_ID="$KC_ID_CD" run image-id keycloak; rc=$?
[ "$rc" -eq 0 ] && [ "$OUT" = "$KC_ID_CD" ] && ok "image-id keycloak: prints what docker image inspect gives" || bad "image-id other id" "rc=$rc; [$OUT]"
STUB_MISSING=1 run image-id keycloak; rc=$?
[ "$rc" -eq 1 ] && [ "$OUT" = "[ERROR] image-id: no image $KC_REF_STANDIN on this host (\`images\` pulls it)" ] && ! grep -q ' pull' "$T/log" \
  && ok "image-id keycloak with the image missing here: [ERROR], exit 1, no pull" || bad "image-id missing" "rc=$rc; [$OUT]; $(cat "$T/log")"
STUB_KC_ID="sha256:abc" run image-id keycloak; rc=$?
[ "$rc" -eq 1 ] && echo "$OUT" | grep -qF '[ERROR] image-id: no image' && ! grep -qx 'sha256:abc' <<< "$OUT" \
  && ok "image-id keycloak with an id not sha256 and 64 hex: exit 1" || bad "image-id bad id" "rc=$rc; [$OUT]"
STUB_KC_REF="" run image-id keycloak; rc=$?
[ "$rc" -eq 1 ] && echo "$OUT" | grep -qF '[ERROR] the compose config names 0 images for keycloak besides keycloak-db' \
  && ! grep -q 'image inspect' "$T/log" && ok "image-id keycloak with no image of keycloak's own in the config: exit 1" || bad "image-id no ref" "rc=$rc; [$OUT]"
for args in "" openldap "keycloak extra" "keycloak-db"; do
  # shellcheck disable=SC2086
  run image-id $args; rc=$?
  [ "$rc" -eq 2 ] && [ "$OUT" = "[ERROR] image-id: usage: image-id keycloak (the one service here with a SPIFFE identity)" ] && [ ! -s "$T/log" ] \
    && ok "image-id ${args:-(no ARG)}: one usage line, exit 2, no docker call" || bad "image-id ARG [$args]" "rc=$rc; [$OUT]; $(cat "$T/log")"
done
run up image-id keycloak; rc=$?
[ "$rc" -eq 3 ] && echo "$OUT" | grep -qF '[ERROR] image-id: refused: run it alone' && [ ! -s "$T/log" ] \
  && ok "image-id combined with another switch: refused (3), no docker call" || bad "image-id combined" "rc=$rc; [$OUT]; $(cat "$T/log")"

# --- cutover-done (the go-live record): every marker, openldap and keycloak healthy ---
OL_INSPECT="docker inspect -f {{if .State.Health}}{{.State.Health.Status}}{{else}}no healthcheck{{end}} olid"
cd_setup() {   # what configure, then check-reset-off and count-check, leave
  conf_setup
  printf 'date 2026-11-16T00:00:00Z\napply ok\nreconcile ok\n' > "$ROOT/cutover-state/configured"
  printf 'date 2026-11-16T00:00:00Z\nresetPasswordAllowed false\n' > "$ROOT/cutover-state/reset-off"
  printf 'date 2026-11-16T00:00:00Z\nmanifests-sha256 %s\ncounts equal\n' "$UNP_M" > "$ROOT/cutover-state/counted"
}
done_ok() {   # cutover-done: a UTC date and unpacked's manifests-sha256; no temp marker
  local f="$ROOT/cutover-state/cutover-done"
  [ -f "$f" ] && [ "$(wc -l < "$f" | tr -d ' ')" -eq 2 ] \
    && grep -qE '^date [0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' "$f" \
    && [ "$(sed -n 2p "$f")" = "manifests-sha256 $UNP_M" ] \
    && [ -z "$(ls -A "$ROOT/cutover-state" | grep '^\.' | grep -vxF .lock)" ]
}
cd_refused() {   # cd_refused CODE WHAT PATTERN: that exit, PATTERN in the output, no up or run, no marker, nothing changed
  [ "$rc" -eq "$1" ] && echo "$OUT" | grep -qF -- "$3" && ! grep -qE ' up | run |exec -i' "$T/log" \
    && [ ! -e "$ROOT/cutover-state/cutover-done" ] && [ "$(snap)" = "$before" ] \
    && ok "cutover-done $2: refused ($1), no up or run, nothing written" || bad "cutover-done $2" "rc=$rc; $OUT; $(cat "$T/log")"
}
cd_setup
STUB_KC_RUNNING=1 run cutover-done; rc=$?
[ "$rc" -eq 0 ] && [ "$(grep '^docker ' "$T/log")" = "$(printf '%s\n%s\n%s\n%s' "$OL_PS" "$OL_INSPECT" "$KC_PS" "$KC_INSPECT")" ] \
  && done_ok && echo "$OUT" | grep -q 'cutover-done: recorded' \
  && ok "cutover-done: openldap and keycloak healthy (the exact ps and inspect calls alone), then cutover-done (date, manifests-sha256)" \
  || bad "cutover-done happy" "rc=$rc; $OUT; $(cat "$T/log")"
before="$(snap)"
STUB_KC_RUNNING=1 run cutover-done; rc=$?
[ "$rc" -eq 0 ] && echo "$OUT" | grep -q 'cutover-done: .*/cutover-done exists already' && [ ! -s "$T/log" ] && [ "$(snap)" = "$before" ] \
  && ok "cutover-done a second time: exists already (0), no docker call, nothing changed" || bad "cutover-done re-run" "rc=$rc; $OUT; $(cat "$T/log")"
cd_setup; before="$(snap)"
STUB_HOST=test01 STUB_KC_RUNNING=1 run cutover-done; rc=$?
cd_refused 3 "on a replica" "cutover-done: refused: not on a replica (test01)"
cd_setup; mv "$ROOT/cutover-state" "$ROOT/cutover-state.real"; ln -s "$ROOT/cutover-state.real" "$ROOT/cutover-state"; before="$(snap)"
STUB_KC_RUNNING=1 run cutover-done; rc=$?
cd_refused 3 "with cutover-state a symlink" "$ROOT/cutover-state is a symlink"
cd_setup; printf '%s\n' "${UNP_LINES/$CUT_VER/m5-fedcba987654}" > "$ROOT/cutover-state/unpacked"; before="$(snap)"
STUB_KC_RUNNING=1 run cutover-done; rc=$?
cd_refused 3 "with unpacked naming another version" "cutover-done: refused: cutover marker missing or invalid: unpacked (version 'm5-fedcba987654'"
cd_setup; printf '%s\n' "${UNP_LINES/$UNP_M/0123}" > "$ROOT/cutover-state/unpacked"; before="$(snap)"
STUB_KC_RUNNING=1 run cutover-done; rc=$?
cd_refused 3 "with unpacked's manifests-sha256 not 64 hex" "unpacked (manifests-sha256 '0123' is not 64 hex)"
cd_setup; printf 'date 2026-11-16T00:00:00Z\nmanifests-sha256 %s\n' "$UNP_K" > "$ROOT/cutover-state/restored-keycloak"; before="$(snap)"
STUB_KC_RUNNING=1 run cutover-done; rc=$?
cd_refused 3 "with restored-keycloak naming another manifests-sha256" "restored-keycloak (its manifests-sha256 is not unpacked's)"
cd_setup; rm -f "$ROOT/cutover-state/counted"; before="$(snap)"
STUB_KC_RUNNING=1 run cutover-done; rc=$?
cd_refused 3 "without counted (count-check not run or not equal)" "cutover-done: refused: cutover marker missing or invalid: counted ("
cd_setup; printf 'date 2026-11-16T00:00:00Z\nmanifests-sha256 %s\ncounts equal\n' "$UNP_K" > "$ROOT/cutover-state/counted"; before="$(snap)"
STUB_KC_RUNNING=1 run cutover-done; rc=$?
cd_refused 3 "with counted naming another manifests-sha256" "counted (its manifests-sha256 is not unpacked's)"
cd_setup; printf 'date 2026-11-16T00:00:00Z\nadmin-bind failed\n' > "$ROOT/cutover-state/started-openldap"; before="$(snap)"
STUB_KC_RUNNING=1 run cutover-done; rc=$?
cd_refused 3 "with started-openldap without admin-bind ok" "started-openldap (no admin-bind ok)"
cd_setup; before="$(snap)"
STUB_KC_RUNNING=1 STUB_NO_OL=1 run cutover-done; rc=$?
cd_refused 3 "with openldap not running" "cutover-done: refused: openldap is not running, not running and healthy"
cd_setup; before="$(snap)"
STUB_KC_RUNNING=1 STUB_OL_HEALTH=starting run cutover-done; rc=$?
cd_refused 3 "with openldap starting" "cutover-done: refused: openldap is starting"
cd_setup; before="$(snap)"
run cutover-done; rc=$?
cd_refused 3 "with keycloak not running" "cutover-done: refused: keycloak is not running, not running and healthy"
cd_setup; before="$(snap)"
STUB_KC_RUNNING=1 STUB_KC_HEALTH=unhealthy run cutover-done; rc=$?
cd_refused 3 "with keycloak unhealthy" "cutover-done: refused: keycloak is unhealthy"
cd_setup; before="$(snap)"
STUB_KC_RUNNING=1 run verify cutover-done; rc=$?
cd_refused 3 "combined with verify" "cutover-done: refused: run it alone"
cd_setup; before="$(snap)"
STUB_KC_RUNNING=1 run cutover-done extra; rc=$?
cd_refused 2 "with an ARG" "cutover-done: usage: cutover-done (no ARG)"
unset UPD UPL

# --- LDAP_PROVISIONER_PASSWORD reaches openldap-leaf.sh issue and no other child ---
# PATH wrappers for every outside command the script may run dump their environment to
# $T/envdump, then run the real one; the $T/bin stubs (docker, hostname, sudo, systemctl, flock)
# dump theirs there too; the openldap-leaf.sh stub dumps its own to $T/leafenv. common.env is a
# probe that records whether the name is set when it is sourced, and every exported variable.
mkdir -p "$T/envbin"
for c in dirname basename mkdir mktemp chmod mv rm cp cmp date sed head tail grep tr cat openssl id \
    install awk sort cut wc ls stat sleep tee touch ln readlink realpath uname whoami sha256sum shasum base64 timeout; do
  real="$(command -v "$c" 2>/dev/null)" || continue
  case "$real" in /*) ;; *) continue ;; esac
  printf '#!/bin/bash\n[ -z "${STUB_ENVDUMP:-}" ] || %q >> "$STUB_ENVDUMP"\nexec %q "$@"\n' "$(command -v env)" "$real" > "$T/envbin/$c"
  chmod +x "$T/envbin/$c"
done
for s in docker hostname sudo systemctl flock; do
  sed -i.orig '1a\
[ -z "${STUB_ENVDUMP:-}" ] || env >> "$STUB_ENVDUMP"
' "$T/bin/$s" && rm -f "$T/bin/$s.orig"
done
# docker: a marker line in the dump before a compose up's own environment (the L1 check below).
sed -i.orig '1a\
case "$*" in *" up "*) [ -z "${STUB_ENVDUMP:-}" ] || echo "MARK compose up" >> "$STUB_ENVDUMP" ;; esac
' "$T/bin/docker" && rm -f "$T/bin/docker.orig"
sed -i.orig '1a\
[ -z "${STUB_LEAF_ENV:-}" ] || env >> "$STUB_LEAF_ENV"
' "$T/app/openldap-leaf.sh" && rm -f "$T/app/openldap-leaf.sh.orig"
cp "$T/home/scripts/docker/common.env" "$T/common.env.orig"
cat > "$T/home/scripts/docker/common.env" <<EOF
DOCKER_DL=$T/dl
echo "probe pw=\${LDAP_PROVISIONER_PASSWORD+set}" >> "\$STUB_PROBE"
export -p >> "\$STUB_PROBE"
EOF
envrun() {   # envrun SWITCH...: leaf_run with the wrappers first on PATH and fresh dumps
  : > "$T/envdump"; : > "$T/leafenv"; : > "$T/probe"
  LEAF_EXTRA="${ENV_EXTRA:-} STUB_ENVDUMP=$T/envdump STUB_LEAF_ENV=$T/leafenv STUB_PROBE=$T/probe" PATH="$T/envbin:$PATH" leaf_run "$@"
}
reset_host
ENV_EXTRA="STUB_LEAF_PW_FILE=$T/leafpw" envrun leaf-issue; rc=$?
got="$(cat "$T/leafpw" 2>/dev/null)"; rm -f "$T/leafpw"
n="$(grep -c '^PATH=' "$T/envdump")"
[ "$rc" -eq 0 ] && [ "$n" -ge 10 ] && ! grep -qF -- "$LEAF_VAL" "$T/envdump" && ! grep -qF -- "$LEAF_VAL" "$T/leafenv" \
  && ! grep -q '^LDAP_PROVISIONER_PASSWORD=' "$T/envdump" "$T/leafenv" && [ "$(grep -c '^PATH=' "$T/leafenv")" -eq 1 ] \
  && [ "$got" = "$LEAF_VAL" ] \
  && ok "leaf-issue: the value on openldap-leaf.sh issue's stdin alone, in no environment of it or of $n other children" \
  || bad "leaf-issue env" "rc=$rc; n=$n; dump=$(grep -cF -- "$LEAF_VAL" "$T/envdump"); leaf=$(grep -c '^PATH=' "$T/leafenv"); $(cat "$T/log")"
grep -qx 'probe pw=' "$T/probe" && ! grep -qF -- "$LEAF_VAL" "$T/probe" \
  && ok "leaf-issue: common.env is sourced with LDAP_PROVISIONER_PASSWORD unset and nothing exported holding the value" \
  || bad "leaf-issue common.env probe" "$(grep '^probe' "$T/probe")"
# A same-named variable exported into the script's environment (pw=x): bash's local would keep its
# export flag and hand the value to every child; the script unsets it and declares the local +x.
reset_host
ENV_EXTRA="pw=x STUB_LEAF_PW_FILE=$T/leafpw" envrun leaf-issue; rc=$?
got="$(cat "$T/leafpw" 2>/dev/null)"; rm -f "$T/leafpw"
[ "$rc" -eq 0 ] && [ "$got" = "$LEAF_VAL" ] && [ "$(grep -c '^PATH=' "$T/envdump")" -ge 10 ] \
  && ! grep -qF -- "$LEAF_VAL" "$T/envdump" && ! grep -qF -- "$LEAF_VAL" "$T/leafenv" && ! grep -qF -- "$LEAF_VAL" "$T/probe" \
  && ! grep -q '^pw=' "$T/leafenv" \
  && ok "leaf-issue with pw=x exported in its environment: the value in no child's environment (pw unset, the local never exported)" \
  || bad "leaf-issue exported pw" "rc=$rc; dump=$(grep -cF -- "$LEAF_VAL" "$T/envdump"); leaf=$(grep -cF -- "$LEAF_VAL" "$T/leafenv")"
reset_host
LEAF_IN_ENV=1 envrun leaf-issue; rc=$?
[ "$rc" -eq 3 ] && ! grep -qF -- "$LEAF_VAL" "$T/envdump" && [ ! -s "$T/leafenv" ] && grep -qx 'probe pw=' "$T/probe" \
  && ok "leaf-issue with the value in its environment: refused (3), no child has it, openldap-leaf.sh not run" \
  || bad "leaf-issue env refused" "rc=$rc; dump=$(grep -cF -- "$LEAF_VAL" "$T/envdump")"
reset_host
LEAF_IN_ENV=1 LEAF_STDIN= envrun leaf-renew; rc=$?
[ "$rc" -eq 3 ] && [ "$(grep -c '^PATH=' "$T/envdump")" -ge 1 ] && ! grep -qF -- "$LEAF_VAL" "$T/envdump" && [ ! -s "$T/leafenv" ] \
  && grep -qx 'probe pw=' "$T/probe" \
  && ok "leaf-renew with the value set: refused (3), no child has it, openldap-leaf.sh not run" || bad "renew env" "rc=$rc"
# fetch-bundle, with tok=x exported in its environment (the local is never exported): the image
# present, the value in no child's environment; the image missing, it is in the docker pull's
# environment (and so its children's: the stub's grep, cat, the helper) under the pull-token name
# alone, never in curl's.
for missing in "" 1; do
  reset_host
  rm -f "$T/curlcfg"; : > "$T/curlenv"
  ENV_EXTRA="tok=x STUB_CUT_MISSING=$missing STUB_CURL_CFG=$T/curlcfg STUB_CURL_ENV=$T/curlenv" envrun fetch-bundle "$CUT_VER"; rc=$?
  if [ -z "$missing" ]; then
    leakok=true; ! grep -qF -- "$LEAF_VAL" "$T/envdump" || leakok=false
  else
    leakok=true
    grep -qx "$PULL_NAME=$LEAF_VAL" "$T/envdump" || leakok=false
    [ -z "$(grep -F -- "$LEAF_VAL" "$T/envdump" | grep -vx "$PULL_NAME=$LEAF_VAL")" ] || leakok=false
  fi
  [ "$rc" -eq 0 ] && $leakok && [ "$(grep -c '^PATH=' "$T/envdump")" -ge 5 ] && ! grep -qF -- "$LEAF_VAL" "$T/curlenv" \
    && ! grep -q '^tok=' "$T/curlenv" && ! grep -qF -- "$LEAF_VAL" "$T/probe" && fetched_ok && curl_ok && no_value \
    && ok "fetch-bundle (image $([ -n "$missing" ] && echo missing || echo present)) with tok=x exported: the value in curl's config alone$([ -n "$missing" ] && echo ' and the pull'"'"'s environment under the pull-token name')" \
    || bad "fetch-bundle env (missing=$missing)" "rc=$rc; dump=$(grep -cF -- "$LEAF_VAL" "$T/envdump"); curl=$(grep -cF -- "$LEAF_VAL" "$T/curlenv"); $(cat "$T/log")"
done
# unpack-bundle, with ident=x exported in its environment (the local is never exported): the value
# in no child's environment, docker's included (unpack gets it on stdin alone).
unpack_setup
ENV_EXTRA="ident=x STUB_ID_FILE=$T/idfile" envrun unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
[ "$rc" -eq 0 ] && [ "$(grep -c '^PATH=' "$T/envdump")" -ge 5 ] && ! grep -qF -- "$LEAF_VAL" "$T/envdump" \
  && ! grep -qF -- "$LEAF_VAL" "$T/probe" && ! grep -q "^$ID_NAME=" "$T/envdump" && unpacked_ok && no_value \
  && ok "unpack-bundle with ident=x exported: the value on unpack's stdin alone, in no child's environment ($(grep -c '^PATH=' "$T/envdump") dumps)" \
  || bad "unpack-bundle env" "rc=$rc; dump=$(grep -cF -- "$LEAF_VAL" "$T/envdump"); $OUT; $(cat "$T/log")"
unpack_setup
# The name as a prefix (exported to envrun's children): ENV_EXTRA would itself be in every child's env.
IDP_CUTOVER_BUNDLE_IDENTITY="$LEAF_VAL" envrun unpack-bundle "$UNP_M" "$UNP_K" "$UNP_O"; rc=$?
[ "$rc" -eq 3 ] && ! grep -qF -- "$LEAF_VAL" "$T/envdump" && ! grep -qF -- "$LEAF_VAL" "$T/probe" && ! grep -q '^docker run' "$T/log" \
  && ok "unpack-bundle with $ID_NAME in its environment: refused (3), no child has it, no docker run" \
  || bad "unpack-bundle env refused" "rc=$rc; dump=$(grep -cF -- "$LEAF_VAL" "$T/envdump"); $(grep -F -- "$LEAF_VAL" "$T/envdump" | cut -d= -f1)"
# IDP_LDAP_ADMIN_PASSWORD (L1): unset at the top. Given by hand, it reaches no child at all, compose
# up included (theOrg #1891: openldap takes no password): no LDAP name and no value in any dump
# (dirname, hostname, the data checks' docker runs, compose up, every wrapped command) or in the
# sourced common.env. IDP_KEYCLOAK_DB_PASSWORD by hand likewise reaches no child, and no child
# gets POSTGRES_PASSWORD (up takes no keycloak-db value, #1891). The names as a prefix, as above;
# the stub marks the dump before compose up's own environment, so the check also sees compose up was dumped.
done_host
L1_DB="stand-in-db-$$"
IDP_KEYCLOAK_DB_PASSWORD="$L1_DB" IDP_LDAP_ADMIN_PASSWORD="$LEAF_VAL" LEAF_STDIN= envrun up; rc=$?
pre="$(sed -n '/^MARK compose up$/q;p' "$T/envdump")"
post="$(sed -n '/^MARK compose up$/,$p' "$T/envdump")"
[ "$rc" -eq 0 ] && [ "$(up_starts)" = "$DONE_UP" ] && [ "$(grep -cx 'MARK compose up' "$T/envdump")" -eq 1 ] \
  && [ "$(grep -c '^PATH=' <<< "$pre")" -ge 5 ] && [ "$(grep -c '^PATH=' <<< "$post")" -ge 1 ] \
  && ! grep -qE '^(POSTGRES_PASSWORD|KC_DB_PASSWORD|IDP_KEYCLOAK_DB_PASSWORD)=' <<< "$post" && ! grep -qF -- "$L1_DB" <<< "$post" \
  && ! grep -qE '^(POSTGRES_PASSWORD|KC_DB_PASSWORD)=' "$T/envdump" && ! grep -qF -- "$LEAF_VAL" "$T/envdump" \
  && ! grep -qE '^(IDP_LDAP_ADMIN_PASSWORD|LDAP_ADMIN_KEPT|LDAP_ADMIN_PASSWORD|LDAP_CONFIG_PASSWORD)=' "$T/envdump" \
  && ! grep -qF -- "$LEAF_VAL" "$T/probe" && ! grep -q 'IDP_LDAP_ADMIN_PASSWORD' "$T/probe" && no_value \
  && ok "up past cutover-done: IDP_LDAP_ADMIN_PASSWORD given by hand reaches no child, IDP_KEYCLOAK_DB_PASSWORD not compose up; no LDAP name or POSTGRES_PASSWORD in any child's environment (#1891; $(grep -c '^PATH=' <<< "$pre") dumps before compose up)" \
  || bad "post-cutover up env" "rc=$rc; pre=$(grep -cF -- "$LEAF_VAL" <<< "$pre"); $(grep -F -- "$LEAF_VAL" "$T/envdump" | cut -d= -f1 | sort -u | tr '\n' ' '); $(grep -oE '^(POSTGRES_PASSWORD|KC_DB_PASSWORD)=' "$T/envdump" | sort -u | tr '\n' ' '); $OUT"
# up drops a by-hand IDP_KEYCLOAK_DB_PASSWORD unread, so no child at all gets it (dirname included,
# as IDP_LDAP_ADMIN_PASSWORD above).
! grep -q '^IDP_KEYCLOAK_DB_PASSWORD=' "$T/envdump" && ! grep -qF -- "$L1_DB" "$T/envdump" \
  && ok "up: IDP_KEYCLOAK_DB_PASSWORD given by hand reaches no child at all (#1891)" \
  || bad "up: IDP_KEYCLOAK_DB_PASSWORD by hand reaches a child" "$(grep -c '^IDP_KEYCLOAK_DB_PASSWORD=' "$T/envdump") dump(s) name it"
unset pre post L1_DB

# identity-platform.sh never traces and never exports the name (comments aside).
code="$(grep -vE '^[[:space:]]*#' "$SRC/identity-platform.sh")"
! grep -qE 'set -[a-z]*x|set -o xtrace|bash -x' <<< "$code" \
  && ok "identity-platform.sh: no set -x (xtrace) anywhere" || bad "identity-platform.sh traces" "$(grep -nE 'set -[a-z]*x|xtrace' "$SRC/identity-platform.sh")"
! grep -qE 'export[^#]*LDAP_PROVISIONER_PASSWORD|declare -[a-z]*x[^#]*LDAP_PROVISIONER_PASSWORD' <<< "$code" \
  && ok "identity-platform.sh: LDAP_PROVISIONER_PASSWORD is never exported" || bad "identity-platform.sh exports the name"
cp "$T/common.env.orig" "$T/home/scripts/docker/common.env"

# --- a function in common.env named like a command the value passes through ---
# common.env is sourced before leaf-issue runs, so a function it defines shadows a command of the
# same name. Each case defines one recording function: printf and [ (the value as an argument),
# read and openldap-leaf.sh's own path (the value on their stdin). leaf-issue uses bash's builtin
# read and printf, [[ ]], and runs openldap-leaf.sh with `builtin exec` (never a function), so
# the value reaches the stub alone. printf and [ also run elsewhere in the script: their record
# shows the function was in force.
LEAF_FN="$(cd "$T/app" && pwd)/openldap-leaf.sh"
for shadow in printf '[' read leaf; do
  case "$shadow" in
    printf) def='printf() { builtin printf "printf %s\n" "$*" >> "$STUB_SHADOW"; builtin printf "$@"; }' ;;
    '[') def='[() { builtin printf "[ %s\n" "$*" >> "$STUB_SHADOW"; builtin [ "$@"; }' ;;
    read) def='read() { { builtin printf "read stdin "; cat; } >> "$STUB_SHADOW"; }' ;;
    leaf) def="$LEAF_FN"'() { { builtin printf "leaf stdin "; cat; } >> "$STUB_SHADOW"; }' ;;
  esac
  { cat "$T/common.env.orig"; printf '%s\n' "$def"; } > "$T/home/scripts/docker/common.env"
  : > "$T/shadow"
  reset_host
  LEAF_EXTRA="STUB_LEAF_PW_FILE=$T/leafpw STUB_SHADOW=$T/shadow" leaf_run leaf-issue; rc=$?
  got="$(cat "$T/leafpw" 2>/dev/null)"; rm -f "$T/leafpw"
  inforce=true
  case "$shadow" in printf) grep -q '^printf ' "$T/shadow" || inforce=false ;; '[') grep -q '^\[ ' "$T/shadow" || inforce=false ;; esac
  [ "$rc" -eq 0 ] && [ "$got" = "$LEAF_VAL" ] && ! grep -qF -- "$LEAF_VAL" "$T/shadow" && $inforce && no_value \
    && ok "leaf-issue with a $shadow function in common.env: the function never sees the value; openldap-leaf.sh issue gets it" \
    || bad "leaf-issue $shadow function" "rc=$rc; same=$([ "$got" = "$LEAF_VAL" ] && echo yes || echo no); in-force=$inforce; seen=$(grep -cF -- "$LEAF_VAL" "$T/shadow")"
done
rm -f "$T/shadow"
cp "$T/common.env.orig" "$T/home/scripts/docker/common.env"

# host.toml: start is up alone; LDAP_PROVISIONER_PASSWORD is in no start_env.
python3 - "$REPO/d05/host.toml" <<'PY' && ok "host.toml: identity-platform starts with up alone; LDAP_PROVISIONER_PASSWORD in no start_env" || bad "host.toml leaf"
import sys, tomllib
spec = tomllib.load(open(sys.argv[1], "rb"))
a = [x for x in spec["app"] if x["name"] == "identity-platform"][0]
assert a["start"] == ["up"], a["start"]
for x in spec["app"]:
    assert "LDAP_PROVISIONER_PASSWORD" not in x.get("start_env", []) + x.get("start_env_optional", []), x["name"]
PY

# openldap-leaf.sh is theOrg's copy the README names (git blob sha).
blob="$(sed -nE 's/.*git blob `([0-9a-f]{40})`.*/\1/p' "$SRC/README.md")"
[ -n "$blob" ] && [ "$(git hash-object "$SRC/openldap-leaf.sh")" = "$blob" ] && [ -x "$SRC/openldap-leaf.sh" ] \
  && ok "openldap-leaf.sh is the README's provenance blob ($blob), executable" || bad "openldap-leaf.sh provenance" "[$blob]"

[ "$fail" -eq 0 ] && echo "all passed" || echo "FAILURES"
exit "$fail"
