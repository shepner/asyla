#!/bin/bash
# d06/apps/communications/communications.sh `up` against stubs (docker, stat): the refusal without
# the start values, the NATS users.conf (names and $NATS_PW_<i> references only), each password
# pre-quoted as a NATS string in nats's environment and named (not valued) in the generated
# override, the mq-user pairs and their refusals (a `#` or `/` in a name; a webhook-mq value that
# is not URL-safe, refused by `up` and by `restart` before its down; a worker users.conf names and
# this start's environment does not), nats recreated only when
# users.conf changed while it ran, the start order, vector left out when observability's
# network is missing, and webhook-to-mq-vikunja kept off ticketing's network (with a warning) when
# that is missing. Then `import PATH` (C4 P2) against a real rsync: a good backup, as a directory
# and as a tar, mirrored owner-only and never restored; a bad STATUS, a bad sha256, no
# public.messages and a symlink member refused; an existing mirror refused unless IMPORT_FORCE=1.
# Then import_from_host.sh's argument handling and its ssh calls, against an ssh stub. Last, the
# mail relay (asyla #657; by its SPIFFE identity since asyla #1861): started once, last, with
# --wait, its socket volume made only when absent (a failed create or a failed wait fails up), its
# compose service (no token, broker port or token role; the SPIFFE settings; its image pinned by
# date-time tag and digest; the root file and the agent's socket directory as its only mounts, the
# volume external; 2587 on 10.0.0.65 only, 9117 never published), no COMMS_RELAY_TAG left, the root
# pin agreeing three ways, relay-status's word for stubbed docker output and relay-arm's stdin
# reaching arm.py as uid 10002 (both kept for the back-out), `image-id`, verify's relay check
# (image, login gauge, probe), and a bad root stopping up and restart before compose. Last, verify's
# chat sign-in checks: /health's "oidc" and the issuer's discovery read from inside chat-api.
# Nothing here reaches a registry, the vault or a host; every value is a random stand-in made at run time.
# Run: bash scripts/tests/test_communications_sh.sh
# COMMUNICATIONS_SH=PATH tests another copy of communications.sh (a mutated one, to see cases fail).
# The $NATS_PW_<i> and $ in single quotes below are literal on purpose (what users.conf and nats hold).
# shellcheck disable=SC2016
set -uo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
fail=0
ok()  { echo "ok   $1"; }
bad() { echo "FAIL $1${2:+: $2}"; fail=1; }

mkdir -p "$T/home/scripts/docker" "$T/bin" "$T/app" "$T/dl" "$T/d1"
cp "$REPO/docker/backup_lib.sh" "$T/home/scripts/docker/"
printf 'DOCKER_DL=%s\nDOCKER_D1=%s\n' "$T/dl" "$T/d1" > "$T/home/scripts/docker/common.env"
cp "$REPO"/d06/apps/communications/{compose.yml,compose.no-ticketing.yml,docker-credential-communications-env,theorg-v2-root.crt} "$T/app/"
cp -R "$REPO/d06/apps/communications/theorg" "$T/app/"
cp "${COMMUNICATIONS_SH:-$REPO/d06/apps/communications/communications.sh}" "$T/app/communications.sh"
USERS="$T/dl/Communications/nats-runtime/users.conf"
# The mail relay's image as the real compose.yml pins it: what the docker stub's `compose config`
# names for mail-relay in every run below (STUB_COMPOSE_RELAY_IMAGE).
RELAY_IMG="$(awk '/^  mail-relay:$/{f=1;next} f && /^  [a-z]/{exit} f && /^    image: /{print $2; exit}' "$REPO/d06/apps/communications/compose.yml")"
# vector's the same way (theOrg #1892), for vector in compose config (STUB_COMPOSE_VECTOR_IMAGE).
VECTOR_IMG="$(awk '/^  vector:$/{f=1;next} f && /^  [a-z]/{exit} f && /^    image: /{print $2; exit}' "$REPO/d06/apps/communications/compose.yml")"

# The bash the cases run (env -i PATH below has none in $T/bin). backup_lib's _backup_lock needs
# bash 4.1 (exec {fd}>) and flock; macOS has bash 3.2 and no flock, so there it is a no-op.
TBASH="$(PATH=/usr/bin:/bin command -v bash)"
bv="$("$TBASH" -c 'echo $((BASH_VERSINFO[0] * 100 + BASH_VERSINFO[1]))')"
if [ "$bv" -lt 401 ] || ! PATH=/usr/bin:/bin:/usr/sbin:/sbin command -v flock >/dev/null; then
  printf '\n# test only: no flock or bash < 4.1 here\n_backup_lock() { :; }\n' >> "$T/home/scripts/docker/backup_lib.sh"
fi

# docker: logs each call (paths shortened). A compose call given a second -f logs that file's
# lines (the generated override) and the NATS_PW_<i> it would hand nats. `ps -q ... nats` prints
# an id when STUB_RUNNING; `network inspect` fails for ticketing_net when STUB_NO_TICKETING and
# for any other network when STUB_NO_OBS (docker-ro also when STUB_NO_DOCKER_RO); images are all
# present.
cat > "$T/bin/docker" <<'EOF'
#!/bin/bash
echo "docker $*" | sed -E "s#-f [^ ]*/compose.yml#-f compose.yml#; s#-f [^ ]*/nats-users.override.yml#-f OVERRIDE#; s#-f [^ ]*/compose.no-ticketing.yml#-f NO_TICKETING#; s# --project-directory [^ ]*##" >> "$STUB_LOG"
if [ "$1" = compose ]; then
  prev=""
  for a in "$@"; do
    case "$prev:$a" in -f:*override.yml) sed 's/^/OVR /' "$a" >> "$STUB_LOG"
      for n in $(compgen -e | grep '^NATS_PW_' | sort); do echo "ENV $n=${!n}" >> "$STUB_LOG"; done ;; esac
    prev="$a"
  done
fi
case "$*" in
  *"config --images"*) echo "img:1" ;;
  # The relay's image and start (asyla #1861): compose's resolved config names
  # STUB_COMPOSE_RELAY_IMAGE (the real compose.yml's pin) for mail-relay; that image's local id is
  # STUB_IMAGE_ID (exit STUB_IMAGE_RC); the container's Config.Image is STUB_RELAY_IMAGE; the
  # socket volume is absent when STUB_NO_VOLUME, and its create exits STUB_VOLUME_CREATE_RC; the
  # relay's waited start exits STUB_RELAY_UP_RC. vector's image there is STUB_COMPOSE_VECTOR_IMAGE.
  "compose "*" config --format json")
    printf '{"services":{"mail-relay":{"image":"%s"},"vector":{"image":"%s"}}}\n' "${STUB_COMPOSE_RELAY_IMAGE:-}" "${STUB_COMPOSE_VECTOR_IMAGE:-}" ;;
  # vector (theOrg #1892), by its container name, before the relay's cases (which match any name):
  # STUB_VECTOR_IDS (space-separated) are its containers; STUB_VECTOR_STATE (running when unset)
  # and STUB_VECTOR_HEALTH its State, in one inspect; STUB_VECTOR_IMAGE its Config.Image;
  # STUB_VECTOR_LOGS a file of its log (on stderr).
  "ps -aq --filter name=^communications-vector-1\$") for i in ${STUB_VECTOR_IDS:-}; do echo "$i"; done ;;
  "inspect -f {{.State.Status}} {{.State.StartedAt}} {{if .State.Health}}{{.State.Health.Status}}{{end}} communications-vector-1")
    echo "${STUB_VECTOR_STATE:-running} 2026-01-02T00:00:00.000000000Z ${STUB_VECTOR_HEALTH:-}" ;;
  "inspect -f {{.Config.Image}} communications-vector-1") echo "${STUB_VECTOR_IMAGE:-}" ;;
  "logs --since 2026-01-02T00:00:00.000000000Z communications-vector-1")
    if [ -n "${STUB_VECTOR_LOGS:-}" ]; then cat "$STUB_VECTOR_LOGS" >&2; fi ;;
  "image inspect -f {{.Id}} "*) echo "${STUB_IMAGE_ID:-}"; exit "${STUB_IMAGE_RC:-0}" ;;
  "inspect -f {{.Config.Image}} "*) echo "${STUB_RELAY_IMAGE:-}" ;;
  "volume inspect workload-identity-agent-socket") [ -z "${STUB_NO_VOLUME:-}" ] ;;
  "volume create workload-identity-agent-socket") exit "${STUB_VOLUME_CREATE_RC:-0}" ;;
  "compose "*" up -d --wait --wait-timeout "*" mail-relay") exit "${STUB_RELAY_UP_RC:-0}" ;;
  "image inspect"*) exit 0 ;;
  "network inspect ticketing_net"*) [ -z "${STUB_NO_TICKETING:-}" ] ;;
  "network inspect docker-ro"*) [ -z "${STUB_NO_OBS:-}" ] && [ -z "${STUB_NO_DOCKER_RO:-}" ] ;;
  "network inspect"*) [ -z "${STUB_NO_OBS:-}" ] ;;
  *"ps -q --status running nats"*) if [ -n "${STUB_RUNNING:-}" ]; then echo abc; fi ;;
  # The mail relay: STUB_RELAY_IDS (space-separated) are its containers, STUB_RELAY_STATE and
  # STUB_RELAY_HEALTH its State, STUB_RELAY_LOGS a file of its log (on stderr, as python logs).
  # arm.py keeps its stdin in STUB_ARM_STDIN, says STUB_ARM_SAYS and exits STUB_ARM_RC.
  "ps -aq --filter label=com.docker.compose.project=communications --filter label=com.docker.compose.service=mail-relay")
    for i in ${STUB_RELAY_IDS:-}; do echo "$i"; done ;;
  "inspect -f {{.State.Status}} {{.State.StartedAt}} "*) echo "${STUB_RELAY_STATE:-running} 2026-01-01T00:00:00.000000000Z" ;;
  "inspect -f {{if .State.Health}}{{.State.Health.Status}}{{end}} "*) echo "${STUB_RELAY_HEALTH:-}" ;;
  "logs --since 2026-01-01T00:00:00.000000000Z "*) if [ -n "${STUB_RELAY_LOGS:-}" ]; then cat "$STUB_RELAY_LOGS" >&2; fi ;;
  "exec -i -u 10002 "*" python3 /app/arm.py") cat > "$STUB_ARM_STDIN"; echo "${STUB_ARM_SAYS:-ok}"; exit "${STUB_ARM_RC:-0}" ;;
  "exec "*" python3 /app/smoke.py probe --tls-name mail-relay.asyla.org") exit "${STUB_PROBE_RC:-0}" ;;
  # verify's discovery probe: run for real with this python, on the issuer verify names (a
  # file:// stand-in in the tests, so nothing is fetched from the network).
  "compose "*" exec -T chat-api python -c "*)
    while [ $# -gt 0 ] && [ "$1" != -c ]; do shift; done
    shift; exec python3 -c "$@" ;;
  # verify's other in-container checks: webhook-to-mq-vikunja's /health code, and nats's network
  # for theOrg's anonymous-connect probe (whose docker run then exits 0).
  "compose "*" exec -T webhook-to-mq-vikunja python -c "*) echo "${STUB_HOOK_CODE:-000}" ;;
  "inspect communications-nats-1 "*) echo "${STUB_NATS_NET:-}" ;;
esac
EOF
# curl (verify only): chat-api's /health answers STUB_CHAT_HEALTH, nats's /healthz
# STUB_NATS_HEALTHZ, the relay's /metrics STUB_RELAY_METRICS; unset, or any other URL, is a
# refused connection (exit 7). -o drops the body.
cat > "$T/bin/curl" <<'EOF'
#!/bin/bash
out=""; url=""
while [ $# -gt 0 ]; do
  case "$1" in -o) out="$2"; shift ;; http*) url="$1" ;; esac
  shift
done
case "$url" in
  */health) [ -n "${STUB_CHAT_HEALTH+x}" ] || exit 7; body="$STUB_CHAT_HEALTH" ;;
  */healthz) [ -n "${STUB_NATS_HEALTHZ+x}" ] || exit 7; body="$STUB_NATS_HEALTHZ" ;;
  */metrics) [ -n "${STUB_RELAY_METRICS+x}" ] || exit 7; body="$STUB_RELAY_METRICS" ;;
  *) exit 7 ;;
esac
if [ -z "$out" ]; then printf '%s\n' "$body"; fi
EOF
# stat: backup/ already has the image's owner and mode, so ensure_dirs needs no sudo.
cat > "$T/bin/stat" <<'EOF'
#!/bin/bash
echo "999 999 700"
EOF
# sudo: logged, then run as this user (-n dropped). date: -Is (backup_lib's status lines) is
# GNU only, so a fixed stand-in; anything else goes to the real date.
cat > "$T/bin/sudo" <<'EOF'
#!/bin/bash
echo "sudo $*" >> "${STUB_LOG:-/dev/null}"
if [ "${1:-}" = -n ]; then shift; fi
exec "$@"
EOF
cat > "$T/bin/date" <<'EOF'
#!/bin/bash
if [ "${1:-}" = -Is ]; then echo "2026-01-01T00:00:00+00:00"; exit 0; fi
exec env PATH=/usr/bin:/bin date "$@"
EOF
# ssh (import_from_host.sh only): logs its arguments; the source host's tar prints stand-in bytes,
# d06's `cat >` keeps its stdin in $T/received, d06's import exits STUB_IMPORT_RC.
cat > "$T/bin/ssh" <<'EOF'
#!/bin/bash
echo "ssh $*" >> "$STUB_LOG"
case "$*" in
  *"tar --no-xattrs -cf -"*|*"tar -C /b -cf -"*) echo "$STUB_TAR_BYTES" ;;
  *"cat > "*) cat > "$STUB_RECEIVED" ;;
  *" import "*) exit "${STUB_IMPORT_RC:-0}" ;;
esac
EOF
chmod +x "$T/bin/docker" "$T/bin/stat" "$T/bin/sudo" "$T/bin/date" "$T/bin/ssh" "$T/bin/curl"

# Runs `communications.sh ${CS_CMD:-up}` in a clean environment plus the NAME=value words given;
# sets OUT and LOG, returns its exit code.
# Stand-in values, fresh each run: hex, so URL-safe as the vault's generated values are.
fresh() { python3 -c 'import secrets; print(secrets.token_hex(10))'; }
V_PG="$(fresh)"; V_MQ="$(fresh)"; V_CHAT="$(fresh)"; V_HOOK="$(fresh)"; V_QA="$(fresh)"; V_OIDC="$(fresh)"
V_PERCENT="$(fresh)%$(fresh)"; V_DOLLAR="$(fresh)\$$(fresh)"
START5=(COMMS_POSTGRES_PASSWORD="$V_PG" COMMS_NATS_WEBHOOK_MQ_USERNAME=webhook-mq
  COMMS_NATS_WEBHOOK_MQ_PASSWORD="$V_MQ" COMMS_CHAT_API_TOKEN="$V_CHAT" COMMS_VIKUNJA_WEBHOOK_SECRET="$V_HOOK")
START6=("${START5[@]}" COMMS_CHAT_OIDC_CLIENT_SECRET="$V_OIDC")
run_up() {
  local rc
  : > "$T/log"
  # shellcheck disable=SC2086  # CS_CMD: one switch or more, split on purpose
  OUT="$(env -i PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$T/home" STUB_LOG="$T/log" \
    STUB_COMPOSE_RELAY_IMAGE="$RELAY_IMG" STUB_COMPOSE_VECTOR_IMAGE="$VECTOR_IMG" "$@" \
    bash "$T/app/communications.sh" ${CS_CMD:-up} 2>&1)"
  rc=$?
  LOG="$(cat "$T/log")"
  return "$rc"
}
has() { grep -qF -- "$2" <<< "$1"; }
# A worker users.conf names, without its pair: each start is refused before any compose call (also
# `pull up`, before its pull), names the missing variable, prints no password and changes nothing.
# refuses_drop <variable prefix> <the worker's password> [NAME=value ...]
refuses_drop() {
  local var="$1" pw="$2" cmd was
  shift 2
  was="$(cat "$USERS")"
  for cmd in up restart "pull up"; do
    if CS_CMD="$cmd" run_up "${START6[@]}" STUB_RUNNING=1 "$@"; then bad "$cmd without $var's pair is refused"
    elif ! has "$OUT" "${var}_USERNAME" || ! has "$OUT" "${var}_PASSWORD"; then bad "$cmd names the missing $var" "$OUT"
    elif has "$LOG" "compose" || [ "$(cat "$USERS")" != "$was" ]; then bad "$cmd without $var's pair changes nothing" "$LOG"
    elif has "$OUT" "$pw" || has "$OUT" "$V_MQ" || has "$OUT" "NATS_PW_"; then bad "$cmd without $var's pair prints no password and no users.conf line"
    else ok "$cmd without $var's pair is refused before any compose call, naming it; users.conf unchanged"; fi
  done
}
# The documented way to drop workers: their lines deleted from users.conf, then up.
drop_workers() {
  grep -v 'NATS_PW_[1-9]' "$USERS" > "$T/users.new"
  mv "$T/users.new" "$USERS"
  if run_up "${START6[@]}" && ! grep -q 'NATS_PW_[1-9]' "$USERS" && grep -qF '"webhook-mq"' "$USERS"; then
    ok "with its line deleted from users.conf a worker is dropped: up starts with webhook-mq alone"
  else bad "with its line deleted from users.conf a worker is dropped" "$OUT"; fi
}

# 1. No start values: refused before any compose call.
if run_up; then bad "up without the start values is refused"; else
  if has "$OUT" "COMMS_POSTGRES_PASSWORD" && ! has "$LOG" "compose"; then ok "up without the start values is refused before compose"
  else bad "up without the start values is refused before compose" "$OUT"; fi
fi
# 1b. The five values before chat sign-in, without chat's Keycloak client secret: refused, named.
if run_up "${START5[@]}"; then bad "up without COMMS_CHAT_OIDC_CLIENT_SECRET is refused"; else
  if has "$OUT" "COMMS_CHAT_OIDC_CLIENT_SECRET" && ! has "$LOG" "compose"; then
    ok "up without COMMS_CHAT_OIDC_CLIENT_SECRET is refused before compose, naming it"
  else bad "up without COMMS_CHAT_OIDC_CLIENT_SECRET is refused before compose, naming it" "$OUT"; fi
fi
if grep -qF 'CHAT_OIDC_CLIENT_SECRET: ${COMMS_CHAT_OIDC_CLIENT_SECRET:-}' "$T/app/compose.yml" \
    && grep -qF 'CHAT_OIDC_ISSUER: https://id.asyla.org/realms/theorg' "$T/app/compose.yml" \
    && grep -qF 'CHAT_OIDC_REDIRECT_URI: https://theorg.asyla.org/auth/callback' "$T/app/compose.yml" \
    && grep -qF 'CHAT_OIDC_CLIENT_ID: theorg-chat' "$T/app/compose.yml" \
    && grep -qF 'CHAT_OIDC_REQUIRED_GROUP: front-door' "$T/app/compose.yml"; then
  ok "compose.yml: chat-api's sign-in settings; the client secret by reference only"
else bad "compose.yml: chat-api's sign-in settings; the client secret by reference only"; fi
# verify's issuer is compose.yml's, exactly.
c_iss="$(sed -n 's/^ *CHAT_OIDC_ISSUER: //p' "$T/app/compose.yml")"
s_iss="$(sed -n 's/^CHAT_OIDC_ISSUER_URL="\${COMMS_CHAT_OIDC_ISSUER:-\(.*\)}"$/\1/p' "$T/app/communications.sh")"
if [ -n "$c_iss" ] && [ "$c_iss" = "$s_iss" ]; then ok "verify's CHAT_OIDC_ISSUER_URL equals compose.yml's CHAT_OIDC_ISSUER"
else bad "verify's CHAT_OIDC_ISSUER_URL equals compose.yml's CHAT_OIDC_ISSUER" "$c_iss / $s_iss"; fi
# 1c. restart without chat's Keycloak client secret: refused before its down, naming it.
if CS_CMD=restart run_up "${START5[@]}"; then bad "restart without COMMS_CHAT_OIDC_CLIENT_SECRET is refused"
elif has "$OUT" "COMMS_CHAT_OIDC_CLIENT_SECRET" && ! has "$LOG" "compose"; then
  ok "restart without COMMS_CHAT_OIDC_CLIENT_SECRET is refused before its down, naming it"
else bad "restart without COMMS_CHAT_OIDC_CLIENT_SECRET is refused before its down, naming it" "$OUT"; fi

# 2. The six values: users.conf holds a reference only; nats gets the quoted value by name.
if run_up "${START6[@]}"; then
  if grep -qF '{ user: "webhook-mq", password: $NATS_PW_0 }' "$USERS" && ! grep -qF "$V_MQ" "$USERS"; then
    ok "users.conf names webhook-mq with \$NATS_PW_0 and holds no password"
  else bad "users.conf names webhook-mq with \$NATS_PW_0 and holds no password" "$(cat "$USERS")"; fi
  if has "$LOG" "ENV NATS_PW_0=\"$V_MQ\"" && has "$LOG" "OVR       - NATS_PW_0" && ! grep -q "^OVR .*$V_MQ" <<< "$LOG"; then
    ok "the override names NATS_PW_0 only; nats gets the value pre-quoted"
  else bad "the override names NATS_PW_0 only; nats gets the value pre-quoted" "$LOG"; fi
  order="$(grep -oE 'up -d (--wait --wait-timeout [0-9]+ )?(--force-recreate )?[a-z-]+$' <<< "$LOG" | awk '{print $NF}' | tr '\n' ' ')"
  if [ "$order" = "nats nats-exporter comms-postgres chat-api webhook-to-mq-vikunja vector mail-relay " ]; then
    ok "start order: nats, exporter, postgres, chat-api, webhook-to-mq, vector, mail-relay"
  else bad "start order" "$order"; fi
  if has "$OUT" "users.conf changed"; then ok "first up writes users.conf"; else bad "first up writes users.conf" "$OUT"; fi
else bad "up with the six values starts" "$OUT"; fi

# 3. Same values again while nats runs: users.conf unchanged, nats not recreated.
if run_up "${START6[@]}" STUB_RUNNING=1 && has "$OUT" "users.conf unchanged" && ! has "$LOG" "--force-recreate"; then
  ok "unchanged users.conf: nats is not recreated"
else bad "unchanged users.conf: nats is not recreated" "$OUT"; fi

# 4. An mq-user password with \ " $ in it: quoted as a NATS string (\ doubled, " escaped), $ kept.
if run_up "${START6[@]}" COMMS_MQ_USER_QA_USERNAME=staff-qa 'COMMS_MQ_USER_QA_PASSWORD=a$b\c"d' \
    && has "$LOG" 'ENV NATS_PW_1="a$b\\c\"d"'; then
  ok "a value with \\, \" and \$ is pre-quoted for nats"
else bad "a value with \\, \" and \$ is pre-quoted for nats" "$(grep '^ENV' <<< "$LOG")"; fi
# 4b. The same start without staff-qa's pair would drop its login.
refuses_drop COMMS_MQ_USER_STAFF_QA 'a$b\c"d'
drop_workers

# 5. An mq-user pair added while nats runs: two users, sorted after webhook-mq; nats recreated.
if run_up "${START6[@]}" STUB_RUNNING=1 COMMS_MQ_USER_QA_USERNAME=staff-qa COMMS_MQ_USER_QA_PASSWORD="$V_QA"; then
  if grep -qF '{ user: "staff-qa", password: $NATS_PW_1 }' "$USERS" && has "$LOG" "ENV NATS_PW_1=\"$V_QA\"" \
      && has "$LOG" "--force-recreate nats"; then
    ok "an mq-user pair becomes NATS_PW_1; nats is recreated because users.conf changed while it ran"
  else bad "an mq-user pair becomes NATS_PW_1; nats is recreated" "$OUT"; fi
else bad "up with an mq-user pair starts" "$OUT"; fi
# 5b. The pair of another worker does not stand in for staff-qa's; beside staff-qa's it is added.
refuses_drop COMMS_MQ_USER_STAFF_QA "$V_QA" COMMS_MQ_USER_W_USERNAME='staff "w"' COMMS_MQ_USER_W_PASSWORD="$V_QA"
BOTH=(COMMS_MQ_USER_QA_USERNAME=staff-qa COMMS_MQ_USER_QA_PASSWORD="$V_QA" COMMS_MQ_USER_W_USERNAME='staff "w"' COMMS_MQ_USER_W_PASSWORD="$V_QA")
# Twice: the second start compares a name that is escaped in users.conf.
if run_up "${START6[@]}" "${BOTH[@]}" && run_up "${START6[@]}" "${BOTH[@]}" && has "$OUT" "users.conf unchanged"; then
  ok "up with every worker's pair starts, again too (a name with a quote in it)"
else bad "up with every worker's pair starts, again too (a name with a quote in it)" "$OUT"; fi
drop_workers

# 6. Refusals: a half pair, a repeated name, an empty mq password. users.conf is left as it was.
before="$(cat "$USERS")"
for c in "COMMS_MQ_USER_QA_USERNAME=staff-qa|a half pair" \
         "COMMS_MQ_USER_QA_USERNAME=webhook-mq COMMS_MQ_USER_QA_PASSWORD=$V_QA|a repeated user name" \
         "COMMS_MQ_USER_QA_USERNAME=staff-qa COMMS_MQ_USER_QA_PASSWORD=|an empty password" \
         "COMMS_MQ_USER_QA_USERNAME=staff#qa COMMS_MQ_USER_QA_PASSWORD=$V_QA|a # in a user name" \
         "COMMS_MQ_USER_QA_USERNAME=staff/qa COMMS_MQ_USER_QA_PASSWORD=$V_QA|a / in a user name" \
         "COMMS_NATS_WEBHOOK_MQ_PASSWORD=$V_PERCENT|a webhook-mq password that is not URL-safe" \
         "COMMS_NATS_WEBHOOK_MQ_USERNAME=webhook.mq|a webhook-mq user name that is not URL-safe"; do
  # shellcheck disable=SC2086  # the case's NAME=value words, split on purpose
  if run_up "${START6[@]}" ${c%%|*}; then bad "${c##*|} is refused"
  elif has "$LOG" "up -d"; then bad "${c##*|} is refused before any start" "$LOG"
  elif [ "$(cat "$USERS")" != "$before" ]; then bad "${c##*|} leaves users.conf as it was"
  else ok "${c##*|} is refused before any start; users.conf unchanged"; fi
done

# 6b. restart with a webhook-mq password that is not URL-safe: refused before its down.
if CS_CMD=restart run_up "${START6[@]}" "COMMS_NATS_WEBHOOK_MQ_PASSWORD=$V_DOLLAR"; then bad "restart with a non-URL-safe webhook-mq password is refused"
elif has "$LOG" "compose" || ! has "$OUT" "outside A-Z a-z 0-9 _ -"; then
  bad "restart with a non-URL-safe webhook-mq password is refused before any compose call" "$LOG"
else ok "restart with a non-URL-safe webhook-mq password is refused before its down"; fi

# 7. No observability network: vector is not started, the rest is, and up says so.
if run_up "${START6[@]}" STUB_NO_OBS=1 && ! has "$LOG" "up -d vector" && has "$LOG" "webhook-to-mq-vikunja" \
    && has "$OUT" "vector not started"; then
  ok "no observability network: vector is left out with a warning"
else bad "no observability network: vector is left out with a warning" "$OUT"; fi

# 7b. observability's network present, docker-ro missing: vector is not started, the rest is, and
# up names docker-ro.
if run_up "${START6[@]}" STUB_NO_DOCKER_RO=1 && ! has "$LOG" "up -d vector" && has "$LOG" "webhook-to-mq-vikunja" \
    && has "$OUT" "vector not started: network docker-ro does not exist"; then
  ok "no docker-ro network: vector is left out with a warning"
else bad "no docker-ro network: vector is left out with a warning" "$OUT"; fi

# 8. ticketing's network present: webhook-to-mq-vikunja starts from compose.yml alone (both networks).
if run_up "${START6[@]}" && ! has "$OUT" "does not exist" && ! has "$LOG" "NO_TICKETING" \
    && grep -qE 'up -d --wait --wait-timeout [0-9]+ webhook-to-mq-vikunja$' <<< "$LOG"; then
  ok "ticketing network present: webhook-to-mq-vikunja starts with no override and no warning"
else bad "ticketing network present: webhook-to-mq-vikunja starts with no override and no warning" "$OUT"; fi

# 9. No ticketing network: a warning, the override on webhook-to-mq-vikunja's start (not before),
# vector still started; the override puts it on communications_net alone.
if run_up "${START6[@]}" STUB_NO_TICKETING=1; then
  hook="$(grep -E 'webhook-to-mq-vikunja$' <<< "$LOG")"
  chat="$(grep -E ' chat-api$' <<< "$LOG")"
  if has "$OUT" "[WARN] network ticketing_net does not exist" && has "$hook" "-f NO_TICKETING" \
      && ! has "$chat" "NO_TICKETING" && has "$LOG" "up -d vector" \
      && grep -qF 'networks: !override [communications_net]' "$T/app/compose.no-ticketing.yml"; then
    ok "no ticketing network: webhook-to-mq-vikunja starts on communications_net only, with a warning"
  else bad "no ticketing network: webhook-to-mq-vikunja starts on communications_net only, with a warning" "$OUT
$LOG"; fi
else bad "up without the ticketing network still starts" "$OUT"; fi

# --- import (C4 P2) ---------------------------------------------------------------------------
# communications.sh with NAME=value words up to --, then its arguments; sets OUT and LOG.
run_cs() {
  local envs=() rc
  while [ $# -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  : > "$T/log"
  OUT="$(env -i PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$T/home" STUB_LOG="$T/log" \
    STUB_COMPOSE_RELAY_IMAGE="$RELAY_IMG" STUB_COMPOSE_VECTOR_IMAGE="$VECTOR_IMG" ${envs[@]+"${envs[@]}"} \
    bash "$T/app/communications.sh" "$@" 2>&1)"
  rc=$?
  LOG="$(cat "$T/log")"
  return "$rc"
}
sha() { if command -v sha256sum >/dev/null; then sha256sum < "$1"; else shasum -a 256 < "$1"; fi | cut -d' ' -f1; }
write_manifest() { printf '%s  comms.dump\n%s  tables.tsv\n' "$(sha "$1/comms.dump")" "$(sha "$1/tables.tsv")" > "$1/manifest.sha256"; }
# A backup as theOrg's writes it: STATUS "OK <time>", tables.tsv, manifest.sha256 (sha256sum -c).
make_backup() {
  rm -rf "$1"; mkdir -p "$1"
  printf 'OK %s\n' "$2" > "$1/STATUS"
  fresh > "$1/comms.dump"
  printf 'public\tmessages\t%s\n' "$3" > "$1/tables.tsv"
  write_manifest "$1"
}
to_tar() { (cd "$1" && COPYFILE_DISABLE=1 tar -cf "$2" STATUS comms.dump tables.tsv manifest.sha256); }
mode() { ls -ld "$1" | cut -c1-10; }
SRC="$T/src"
MIRROR="$T/d1/Communications/mirror"
IMPDIR="$T/dl/Communications/import"
rows=$((RANDOM % 900 + 1))

# 10. A good backup, as a directory: mirrored as is, owner-only, OK; no container; work dir gone.
make_backup "$SRC" "2026-01-02T00:00:00Z" "$rows"
if run_cs -- import "$SRC"; then
  if cmp -s "$SRC/comms.dump" "$MIRROR/comms.dump" && cmp -s "$SRC/STATUS" "$MIRROR/STATUS" \
      && cmp -s "$SRC/manifest.sha256" "$MIRROR/manifest.sha256" && grep -q '^OK ' "$MIRROR/.backup-status" \
      && [ "$(mode "$MIRROR/comms.dump")" = "-rw-------" ] && [ "$(mode "$IMPDIR")" = "drwx------" ] \
      && has "$OUT" "public.messages $rows rows" && ! has "$LOG" "docker" && [ -z "$(ls -A "$IMPDIR")" ]; then
    ok "import: a good backup directory is mirrored owner-only, OK, with no container and no work dir left"
  else bad "import: a good backup directory is mirrored owner-only, OK" "$OUT
$LOG"; fi
else bad "import: a good backup directory is accepted" "$OUT"; fi

# 11. A mirror already there: refused without IMPORT_FORCE=1, mirror untouched (a tar this time).
make_backup "$SRC" "2026-01-03T00:00:00Z" "$rows"
# Same sizes as case 10's, made in the same second: another mtime, or rsync's quick check skips them.
touch -t 202601030000 "$SRC"/*
to_tar "$SRC" "$T/b.tar"
before="$(cat "$MIRROR/STATUS")"
if run_cs -- import "$T/b.tar"; then bad "import over an existing mirror is refused without IMPORT_FORCE=1"
elif has "$OUT" "already holds a backup" && [ "$(cat "$MIRROR/STATUS")" = "$before" ]; then
  ok "import over an existing mirror is refused without IMPORT_FORCE=1; the mirror is untouched"
else bad "import over an existing mirror is refused; the mirror is untouched" "$OUT"; fi

# 12. IMPORT_FORCE=1: the tar replaces it, with a warning; still no restore (no docker call at all).
if run_cs IMPORT_FORCE=1 -- import "$T/b.tar" && cmp -s "$SRC/STATUS" "$MIRROR/STATUS" \
    && cmp -s "$SRC/comms.dump" "$MIRROR/comms.dump" && has "$OUT" "IMPORT_FORCE=1: replacing" \
    && has "$OUT" "not restored" && ! has "$LOG" "docker" && [ -z "$(ls -A "$IMPDIR")" ]; then
  ok "import IMPORT_FORCE=1: a good tar replaces the mirror; nothing is restored"
else bad "import IMPORT_FORCE=1: a good tar replaces the mirror; nothing is restored" "$OUT
$LOG"; fi

# 13. Refused copies, into no mirror: the mirror is never created and no work dir is left.
rm -rf "$MIRROR"
for c in status sha tables symlink; do
  make_backup "$SRC" "2026-01-04T00:00:00Z" "$rows"
  arg="$SRC"
  case "$c" in
    status) printf 'FAILED %s\n' "2026-01-04T00:00:00Z" > "$SRC/STATUS"; want="STATUS does not start"; what="a STATUS that is not OK" ;;
    sha) fresh >> "$SRC/comms.dump"; want="sha256 mismatch: comms.dump"; what="a sha256 mismatch" ;;
    tables) printf 'public\tother\t%s\n' "$rows" > "$SRC/tables.tsv"; write_manifest "$SRC"
      want="does not name public.messages"; what="a tables.tsv without public.messages" ;;
    symlink) cp "$SRC/STATUS" "$T/outside"; chmod 0644 "$T/outside"; rm "$SRC/STATUS"; ln -s "$T/outside" "$SRC/STATUS"
      to_tar "$SRC" "$T/sym.tar"; arg="$T/sym.tar"; want="STATUS in $T/sym.tar is not a regular file"; what="a tar whose STATUS is a symlink" ;;
  esac
  if run_cs -- import "$arg"; then bad "import refuses $what"
  elif has "$OUT" "$want" && [ ! -e "$MIRROR" ] && [ -z "$(ls -A "$IMPDIR")" ] && ! has "$LOG" "docker"; then
    ok "import refuses $what; no mirror written"
  else bad "import refuses $what; no mirror written" "$OUT"; fi
done
if [ "$(mode "$T/outside")" = "-rw-r--r--" ]; then ok "import's chmod never follows a symlink member"
else bad "import's chmod never follows a symlink member" "$(mode "$T/outside")"; fi

# 14. import stands alone: no path, or another switch after it, is usage.
if run_cs -- import; then bad "import without a path is refused"
elif run_cs -- import "$SRC" up; then bad "import with another switch is refused"
elif ! has "$OUT" "import PATH" || has "$LOG" "docker"; then bad "import with a wrong argument count prints usage only" "$OUT"
else ok "import without a path, or with another switch, prints usage and does nothing"; fi

# --- import_from_host.sh ----------------------------------------------------------------------
HELPER="$REPO/d06/apps/communications/import_from_host.sh"
TAR_BYTES="$(fresh)"
run_helper() {
  local envs=() rc
  while [ $# -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  : > "$T/log"; rm -f "$T/received"
  OUT="$(env -i PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$T/home" STUB_LOG="$T/log" \
    STUB_RECEIVED="$T/received" STUB_TAR_BYTES="$TAR_BYTES" ${envs[@]+"${envs[@]}"} bash "$HELPER" "$@" 2>&1)"
  rc=$?
  LOG="$(cat "$T/log")"
  return "$rc"
}

# 15. Arguments: none, two, relative, '..', a space, a quote, a ;, and IMPORT_FORCE not 0 or 1:
# each refused before any ssh.
refused=0
run_helper -- && refused=1; has "$LOG" "ssh" && refused=1
run_helper -- /a /b && refused=1; has "$LOG" "ssh" && refused=1
for a in "rel/path" "/x/../y" "/x y" "/x'y" "/x;y"; do
  run_helper -- "$a" && refused=1; has "$LOG" "ssh" && refused=1
done
run_helper IMPORT_FORCE=2 -- /x/backup && refused=1; has "$LOG" "ssh" && refused=1
if [ "$refused" = 0 ]; then ok "import_from_host.sh refuses a wrong argument count, an unsafe MINI_PATH and a bad IMPORT_FORCE before any ssh"
else bad "import_from_host.sh refuses bad arguments before any ssh" "$OUT"; fi

# 16. A good path: the Mini's tar, streamed into d06's import dir, imported, then removed.
if run_helper -- /Users/x/comms-backup; then
  # The pipe's two ssh calls start together, so lines 1 and 2 come in either order.
  l12="$(sed -n 1,2p <<< "$LOG")"; l3="$(sed -n 3p <<< "$LOG")"; l4="$(sed -n 4p <<< "$LOG")"
  l1="$(grep -F 10.0.0.150 <<< "$l12")"; l2="$(grep -F docker@d06 <<< "$l12")"
  if has "$l1" "ssh -o BatchMode=yes 10.0.0.150 cd '/Users/x/comms-backup' && COPYFILE_DISABLE=1 tar --no-xattrs -cf - STATUS comms.dump tables.tsv manifest.sha256" \
      && has "$l2" "ssh -o BatchMode=yes docker@d06 umask 077 && mkdir -p '/mnt/docker/Communications/import' && cat > '/mnt/docker/Communications/import/mini-" \
      && has "$l3" "IMPORT_FORCE=0 ~/scripts/d06/apps/communications/communications.sh import '/mnt/docker/Communications/import/mini-" \
      && has "$l4" "docker@d06 rm -f '/mnt/docker/Communications/import/mini-" \
      && [ "$(cat "$T/received")" = "$TAR_BYTES" ]; then
    ok "import_from_host.sh streams the tar to d06, imports it and removes it"
  else bad "import_from_host.sh streams the tar to d06, imports it and removes it" "$LOG"; fi
else bad "import_from_host.sh with a good path succeeds" "$OUT"; fi

# 17. IMPORT_FORCE=1 is passed on; a failed import keeps the tar (no rm) and exits 1.
if run_helper IMPORT_FORCE=1 STUB_IMPORT_RC=1 --  /Users/x/comms-backup; then bad "import_from_host.sh fails when import fails"
elif has "$LOG" "IMPORT_FORCE=1 ~/scripts/" && ! has "$LOG" "rm -f" && has "$OUT" "kept for a retry"; then
  ok "import_from_host.sh passes IMPORT_FORCE=1 on and keeps the tar when import fails"
else bad "import_from_host.sh passes IMPORT_FORCE=1 on and keeps the tar when import fails" "$LOG
$OUT"; fi

# 18. --volume NAME: the Mini reads the volume through a throwaway read-only container; the rest
# (d06's import dir, import, removal) is as for a path.
if run_helper -- --volume communications-final-backup; then
  l12="$(sed -n 1,2p <<< "$LOG")"; l1="$(grep -F 10.0.0.150 <<< "$l12")"
  if has "$l1" "ssh -o BatchMode=yes 10.0.0.150 PATH=/usr/local/bin:\$PATH docker run --rm -v communications-final-backup:/b:ro alpine:3.20 tar -C /b -cf - STATUS comms.dump tables.tsv manifest.sha256" \
      && has "$LOG" "communications.sh import '/mnt/docker/Communications/import/mini-" \
      && has "$LOG" "docker@d06 rm -f '/mnt/docker/Communications/import/mini-" \
      && [ "$(cat "$T/received")" = "$TAR_BYTES" ]; then
    ok "import_from_host.sh --volume reads the volume read-only through docker run, then imports as for a path"
  else bad "import_from_host.sh --volume reads the volume read-only through docker run" "$LOG"; fi
else bad "import_from_host.sh --volume with a good name succeeds" "$OUT"; fi
if run_helper IMPORT_TAR_IMAGE=busybox:1.36 -- --volume v1 && has "$LOG" "-v v1:/b:ro busybox:1.36 tar -C /b"; then
  ok "import_from_host.sh --volume takes IMPORT_TAR_IMAGE"
else bad "import_from_host.sh --volume takes IMPORT_TAR_IMAGE" "$LOG"; fi

# 19. --volume refusals, each before any ssh: a bad name (leading dot or dash, a space, a quote, a
# ;, a /, a $), a bad IMPORT_TAR_IMAGE, both modes, --volume without a name, and neither mode.
refused=0
for n in ".v" "-v" "a b" "a'b" "a;b" "a/b" 'a$b' ""; do
  run_helper -- --volume "$n" && refused=1; has "$LOG" "ssh" && refused=1
done
run_helper "IMPORT_TAR_IMAGE=alpine;id" -- --volume v1 && refused=1; has "$LOG" "ssh" && refused=1
run_helper -- --volume v1 /Users/x/comms-backup && refused=1; has "$LOG" "ssh" && refused=1
run_helper -- /Users/x/comms-backup --volume v1 && refused=1; has "$LOG" "ssh" && refused=1
run_helper -- --volume && refused=1; has "$LOG" "ssh" && refused=1
run_helper -- && refused=1; has "$LOG" "ssh" && refused=1
if [ "$refused" = 0 ] && has "$OUT" "exactly one"; then
  ok "import_from_host.sh refuses a bad volume name or image, both modes, and neither, before any ssh"
else bad "import_from_host.sh refuses a bad volume name or image, both modes, and neither" "$OUT"; fi

# --- the mail relay (asyla #657; by its SPIFFE identity, asyla #1861) -------------------------
CS_SRC="$REPO/d06/apps/communications/communications.sh"
[ -n "${COMMUNICATIONS_SH:-}" ] && CS_SRC="$COMMUNICATIONS_SH"
APP_SRC="$REPO/d06/apps/communications"
# The mail-relay service's block of compose.yml, comments dropped.
RELAY_BLOCK="$(awk '/^  mail-relay:$/{f=1;print;next} f && /^  [a-z]|^[a-z]/{f=0} f' "$APP_SRC/compose.yml" | grep -vE '^ *#')"
SOCK_VOL="workload-identity-agent-socket"
# The line number in LOG of the first line holding $1 (empty when none).
log_line() { grep -nF -- "$1" <<< "$LOG" | head -n 1 | cut -d: -f1; }

# R1. up starts the relay once, last, with --wait (it signs in by its SPIFFE identity, so it is
# waited for as the rest); the socket volume is checked before, and made only when absent.
if run_up "${START6[@]}"; then
  relay_up="$(grep -E ' mail-relay$' <<< "$LOG")"
  if [ "$(grep -c . <<< "$relay_up")" = 1 ] \
      && grep -qE '^docker compose (-f [^ ]+ )+up -d --wait --wait-timeout [0-9]+ mail-relay$' <<< "$relay_up" \
      && [ "$(tail -n 1 <<< "$(grep -E '^docker compose ' <<< "$LOG")")" = "$relay_up" ]; then
    ok "up starts mail-relay once, last, with --wait"
  else bad "up starts mail-relay once, last, with --wait" "$relay_up"; fi
  vi="$(log_line "docker volume inspect $SOCK_VOL")"; ru="$(log_line "$relay_up")"
  if [ -n "$vi" ] && [ -n "$ru" ] && [ "$vi" -lt "$ru" ] && ! has "$LOG" "docker volume create"; then
    ok "up checks the socket volume before the relay and leaves an existing one as it is"
  else bad "up checks the socket volume before the relay and leaves an existing one as it is" "$LOG"; fi
  placed="$T/dl/Communications/mail-relay-ca/root_ca.crt"
  if cmp -s "$placed" "$APP_SRC/theorg-v2-root.crt" && [ "$(mode "$placed")" = "-rw-r--r--" ]; then
    ok "up places the committed root at mail-relay-ca/root_ca.crt, 0644"
  else bad "up places the committed root at mail-relay-ca/root_ca.crt, 0644" "$(mode "$placed" 2>&1)"; fi
else bad "up with the six values starts the relay" "$OUT"; fi
if run_up "${START6[@]}" STUB_NO_VOLUME=1; then
  vc="$(log_line "docker volume create $SOCK_VOL")"; ru="$(grep -nE ' mail-relay$' <<< "$LOG" | head -n 1 | cut -d: -f1)"
  if [ -n "$vc" ] && [ -n "$ru" ] && [ "$vc" -lt "$ru" ] && has "$OUT" "[INFO] volume $SOCK_VOL: creating"; then
    ok "up makes an absent socket volume, then starts the relay"
  else bad "up makes an absent socket volume, then starts the relay" "$OUT / $LOG"; fi
else bad "up with no socket volume makes it and starts the relay" "$OUT"; fi
if run_up "${START6[@]}" STUB_NO_VOLUME=1 STUB_VOLUME_CREATE_RC=1; then
  bad "up fails when the socket volume cannot be made" "$OUT"
elif has "$OUT" "[ERROR] cannot create volume $SOCK_VOL" && ! grep -qE ' mail-relay$' <<< "$LOG"; then
  ok "up fails with an [ERROR] when the socket volume cannot be made, before the relay's start"
else bad "up fails with an [ERROR] when the socket volume cannot be made, before the relay's start" "$OUT / $LOG"; fi
if run_up "${START6[@]}" STUB_RELAY_UP_RC=1; then
  bad "up fails when the relay does not turn healthy" "$OUT"
elif has "$OUT" "[ERROR] mail-relay did not turn healthy" && has "$OUT" "SPIRE agent"; then
  ok "up fails with an [ERROR] naming the SPIRE agent when the relay does not turn healthy"
else bad "up fails with an [ERROR] naming the SPIRE agent when the relay does not turn healthy" "$OUT"; fi

# U1. vector mounts the socket volume too (theOrg #1892): up checks it before vector's start, starts
# vector once and does not wait for it; a volume that cannot be made starts no vector.
if run_up "${START6[@]}"; then
  vec_up="$(grep -E '^docker compose .* vector$' <<< "$LOG")"
  vi="$(log_line "docker volume inspect $SOCK_VOL")"; vu="$(log_line "$vec_up")"
  if [ "$(grep -c . <<< "$vec_up")" = 1 ] && grep -qE '^docker compose (-f [^ ]+ )+up -d vector$' <<< "$vec_up" \
      && [ -n "$vi" ] && [ -n "$vu" ] && [ "$vi" -lt "$vu" ]; then
    ok "up checks the socket volume before vector's start, and starts vector once, unwaited"
  else bad "up checks the socket volume before vector's start, and starts vector once, unwaited" "$LOG"; fi
else bad "up with the six values starts vector" "$OUT"; fi
if run_up "${START6[@]}" STUB_NO_VOLUME=1; then
  vc="$(log_line "docker volume create $SOCK_VOL")"; vu="$(grep -nE ' up -d vector$' <<< "$LOG" | head -n 1 | cut -d: -f1)"
  if [ -n "$vc" ] && [ -n "$vu" ] && [ "$vc" -lt "$vu" ] && has "$OUT" "vector and the mail relay have no login"; then
    ok "up makes an absent socket volume before vector's start"
  else bad "up makes an absent socket volume before vector's start" "$OUT / $LOG"; fi
else bad "up with no socket volume makes it and starts vector" "$OUT"; fi
if run_up "${START6[@]}" STUB_NO_VOLUME=1 STUB_VOLUME_CREATE_RC=1; then
  bad "up fails when the socket volume cannot be made (vector)" "$OUT"
elif has "$OUT" "[ERROR] cannot create volume $SOCK_VOL; vector and the mail relay cannot start without it" \
    && ! grep -qE ' vector$' <<< "$LOG"; then
  ok "a socket volume that cannot be made starts no vector"
else bad "a socket volume that cannot be made starts no vector" "$OUT / $LOG"; fi

# R2. The compose service: no token variable or value, broker port or token role; the SPIFFE
# settings; the image pinned by date-time tag and digest, the form and not the values, since
# Renovate moves them (asyla #2466; d04 keeps a pinned image on gitea: since asyla
# #2395 its nightly prune-images keeps every build that master pins);
# COMMS_ROOT its only variable; the root file and the agent's socket directory, read-only, its only
# mounts (no TLS or key); the volume external; the project named communications (SPIRE's selector);
# restart unless-stopped, 2587 on 10.0.0.65 only, 9116 on loopback only, 9117 never published.
tok="$(grep -iE 'token|broker' <<< "$RELAY_BLOCK")"
vars="$(grep -oE '\$\{[A-Z_]+' <<< "$RELAY_BLOCK" | sort -u | tr '\n' ' ')"
vols="$(awk '/^    volumes:/{f=1;next} f && /^    [a-z]/{f=0} f' <<< "$RELAY_BLOCK")"
ports="$(awk '/^    ports:/{f=1;next} f && /^    [a-z]/{f=0} f' <<< "$RELAY_BLOCK" | tr -d ' ')"
img="$(sed -n 's/^    image: //p' <<< "$RELAY_BLOCK")"
top_vols="$(awk '/^volumes:$/{f=1;next} f && /^[a-z]/{f=0} f' "$APP_SRC/compose.yml" | grep -vE '^ *#')"
if [ -z "$tok" ] && [ "$vars" = '${COMMS_ROOT ' ]; then
  ok "mail-relay: no token, broker port or token role; COMMS_ROOT its only variable"
else bad "mail-relay: no token, broker port or token role; COMMS_ROOT its only variable" "$tok / $vars"; fi
if grep -qx '      - OPENBAO_IDENTITY=spiffe' <<< "$RELAY_BLOCK" \
    && grep -qx '      - OPENBAO_SPIFFE_ROLE=spiffe-communications-mail-relay' <<< "$RELAY_BLOCK" \
    && [ "$(grep -c 'OPENBAO_' <<< "$RELAY_BLOCK")" = 3 ]; then
  ok "mail-relay: OPENBAO_IDENTITY=spiffe, OPENBAO_SPIFFE_ROLE=spiffe-communications-mail-relay"
else bad "mail-relay: OPENBAO_IDENTITY=spiffe, OPENBAO_SPIFFE_ROLE=spiffe-communications-mail-relay" "$(grep OPENBAO_ <<< "$RELAY_BLOCK")"; fi
if [[ "$img" =~ ^gitea\.asyla\.org/theorg/communications-mail-relay:[0-9]{14}@sha256:[0-9a-f]{64}$ ]] \
    && [ "$img" = "$RELAY_IMG" ]; then
  ok "mail-relay: image pinned by date-time tag and digest"
else bad "mail-relay: image pinned by date-time tag and digest" "$img"; fi
# The other four images' tag. Renovate matches this line, so its form is fixed (asyla #2466).
if [ "$(grep -cE '^COMMS_TAG="\$\{COMMS_TAG_OVERRIDE:-[0-9]{14}\}"$' "$CS_SRC")" = 1 ]; then
  ok "COMMS_TAG is a date-time tag, in the form Renovate matches"
else bad "COMMS_TAG is a date-time tag, in the form Renovate matches" "$(grep '^COMMS_TAG=' "$CS_SRC")"; fi
if [ "$vols" = "      - \${COMMS_ROOT:?}/mail-relay-ca/root_ca.crt:/etc/mail-relay/ca/root_ca.crt:ro
      - $SOCK_VOL:/run/spire/agent/public:ro" ] \
    && ! grep -qE 'tls|key' <<< "$vols" && grep -qx '    restart: unless-stopped' <<< "$RELAY_BLOCK"; then
  ok "mail-relay: the root file and the agent's socket directory, read-only, its only mounts (no TLS or key); restart unless-stopped"
else bad "mail-relay: the root file and the socket directory its only mounts; restart unless-stopped" "$vols"; fi
if [ "$top_vols" = "  $SOCK_VOL:
    external: true" ] && grep -qx 'name: communications' "$APP_SRC/compose.yml"; then
  ok "compose.yml: the socket volume external, the project named communications"
else bad "compose.yml: the socket volume external, the project named communications" "$top_vols"; fi
if grep -qF COMMS_RELAY_TAG "$CS_SRC" "$APP_SRC/compose.yml"; then
  bad "COMMS_RELAY_TAG appears nowhere in communications.sh or compose.yml" "$(grep -nF COMMS_RELAY_TAG "$CS_SRC" "$APP_SRC/compose.yml")"
else ok "COMMS_RELAY_TAG appears nowhere in communications.sh or compose.yml"; fi
if [ "$ports" = $'-"10.0.0.65:2587:2587"\n-"127.0.0.1:9116:9116"' ] \
    && ! grep -vE '^ *#' "$APP_SRC/compose.yml" | grep -qE '9117:|:9117"' \
    && [ "$(grep -vE '^ *#' "$APP_SRC/compose.yml" | grep -cE '2587')" = 1 ]; then
  ok "mail-relay: 2587 on 10.0.0.65 only, 9116 on 127.0.0.1 only, 9117 never published"
else bad "mail-relay: 2587 on 10.0.0.65 only, 9116 on 127.0.0.1 only, 9117 never published" "$ports"; fi

# R3. The pin: the script's colon form, compose's lower-case hex, the committed root's SHA-256, and
# the committed root is d05's copy.
colon="$(sed -n 's/^CA_FINGERPRINT="\([0-9A-F:]*\)"$/\1/p' "$CS_SRC")"
hex="$(sed -n 's/^ *- MAIL_RELAY_STEPCA_ROOT_SHA256=\([0-9a-f]*\)$/\1/p' "$APP_SRC/compose.yml")"
real="$(openssl x509 -in "$APP_SRC/theorg-v2-root.crt" -noout -fingerprint -sha256 | sed 's/^.*=//')"
if [ -n "$colon" ] && [ "${#hex}" = 64 ] && [ "$colon" = "$real" ] \
    && [ "$(tr -d ':' <<< "$colon" | tr '[:upper:]' '[:lower:]')" = "$hex" ] \
    && cmp -s "$APP_SRC/theorg-v2-root.crt" "$REPO/d05/apps/identity-platform/theorg-v2-root.crt"; then
  ok "the root pin: CA_FINGERPRINT = compose's MAIL_RELAY_STEPCA_ROOT_SHA256 = the committed root (= d05's)"
else bad "the root pin agrees across the script, compose and the committed root" "$colon / $hex / $real"; fi

# R4. relay-status: one word from the State and the log since this start; never Config.
LOGF="$T/relay.log"
W='2026-01-01 00:00:01 WARNING wrapped token spent: waiting for the token broker'
L='2026-01-01 00:00:09 WARNING listening on 2587 (STARTTLS and AUTH required)'
D='2026-01-01 00:00:05 WARNING token broker: wrapping token delivered and unwrapped'
status_case() {  # expected-word label logs-lines... (env words in SC_ENV; exit code SC_RC, 0)
  local want="$1" label="$2" rc=0; shift 2
  printf '%s\n' "$@" > "$LOGF"
  # shellcheck disable=SC2086  # the case's NAME=value words
  run_cs ${SC_ENV:-} STUB_RELAY_LOGS="$LOGF" -- relay-status || rc=$?
  if [ "$rc" = "${SC_RC:-0}" ] && [ "$OUT" = "$want" ] && ! has "$LOG" "Config"; then
    ok "relay-status: $label -> $want, exit $rc"
  else bad "relay-status: $label -> $want, exit ${SC_RC:-0}" "$OUT (exit $rc)"; fi
}
SC_ENV="" status_case absent "no container"
SC_ENV="STUB_RELAY_IDS=r1" status_case waiting "running, the wait logged" "$W"
SC_ENV="STUB_RELAY_IDS=r1 STUB_RELAY_HEALTH=starting" SC_RC=3 status_case armed "the wait, then delivered, no leaf yet" "$W" "$D"
SC_ENV="STUB_RELAY_IDS=r1 STUB_RELAY_HEALTH=unhealthy" SC_RC=3 status_case armed "delivered, unhealthy, not listening" "$W" "$D"
SC_ENV="STUB_RELAY_IDS=r1 STUB_RELAY_HEALTH=healthy" status_case running "delivered and healthy" "$W" "$D"
SC_ENV="STUB_RELAY_IDS=r1 STUB_RELAY_HEALTH=unhealthy" status_case waiting "a wait after the delivered line (a restart's)" "$W" "$D" "$W"
SC_ENV="STUB_RELAY_IDS=r1 STUB_RELAY_HEALTH=unhealthy" status_case waiting "a delivered line before the wait" "$D" "$W"
SC_ENV="STUB_RELAY_IDS=r1" status_case running "running, listening after the wait" "$W" "$L"
SC_ENV="STUB_RELAY_IDS=r1" status_case running "running, no wait logged" "$L"
SC_ENV="STUB_RELAY_IDS=r1 STUB_RELAY_STATE=restarting" status_case restarting "restarting" "$W"
SC_ENV="STUB_RELAY_IDS=r1 STUB_RELAY_STATE=exited" status_case stopped "exited" "$W"
if run_cs STUB_RELAY_IDS="r1 r2" -- relay-status; then bad "relay-status refuses two relay containers" "$OUT"
elif has "$OUT" "expected one"; then ok "relay-status refuses two relay containers"
else bad "relay-status refuses two relay containers" "$OUT"; fi

# R5. relay-arm: alone, with no start values; its stdin reaches arm.py as uid 10002 unchanged and
# is in no argv; arm.py's word and exit code are passed back. The line is a plain stand-in.
ARM_IN="$T/arm.stdin"
ARM_LINE="stand-in-wrapping-line"
run_arm() {
  local rc
  : > "$T/log"; : > "$ARM_IN"
  OUT="$(printf '%s\n' "$ARM_LINE" | env -i PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$T/home" \
    STUB_LOG="$T/log" STUB_ARM_STDIN="$ARM_IN" "$@" bash "$T/app/communications.sh" relay-arm 2>&1)"
  rc=$?
  LOG="$(cat "$T/log")"
  return "$rc"
}
if run_arm STUB_RELAY_IDS=r1 && [ "$OUT" = ok ] && [ "$(cat "$ARM_IN")" = "$ARM_LINE" ] \
    && has "$LOG" "docker exec -i -u 10002 r1 python3 /app/arm.py" && ! has "$LOG" "$ARM_LINE"; then
  ok "relay-arm without start values: stdin to arm.py as uid 10002, in no argv; ok passed back"
else bad "relay-arm: stdin to arm.py as uid 10002" "$OUT / $LOG"; fi
run_arm STUB_RELAY_IDS=r1 STUB_ARM_SAYS=fail STUB_ARM_RC=1; rc=$?
if [ "$rc" = 1 ] && [ "$OUT" = fail ]; then ok "relay-arm passes arm.py's fail and exit 1 back"
else bad "relay-arm passes arm.py's fail and exit 1 back" "$rc $OUT"; fi
if run_arm || has "$LOG" "exec"; then bad "relay-arm with no relay container fails before any exec" "$OUT"
else ok "relay-arm with no relay container fails before any exec"; fi
: > "$T/log"
if printf '%s\n' "$ARM_LINE" | env -i PATH="$T/bin:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$T/home" STUB_LOG="$T/log" \
    STUB_RELAY_IDS=r1 STUB_ARM_STDIN="$ARM_IN" bash "$T/app/communications.sh" relay-arm verify >/dev/null 2>&1 \
    || grep -qF "exec" "$T/log"; then
  bad "relay-arm combined with another switch is refused before any exec"
else ok "relay-arm combined with another switch is refused before any exec"; fi
if grep -qE '^[^#]*set -[a-z]*x' "$CS_SRC"; then bad "communications.sh never traces (set -x)"
else ok "communications.sh never traces (set -x)"; fi

# R6. verify's relay check, by its SPIFFE identity (asyla #1861). The other checks fail here, with
# nothing listening; only the relay's lines are read. VC_METRICS, when set, is what the relay's
# /metrics answers (unset: unreachable). Fatal before the probe means no probe ran.
verify_case() {  # label want-in-OUT log-file-lines... (env words in VC_ENV)
  local label="$1" want="$2"; shift 2
  printf '%s\n' "$@" > "$LOGF"
  # shellcheck disable=SC2086
  run_cs COMMS_WAIT_S=0 COMMS_RELAY_WAIT_S=0 ${VC_ENV:-} ${VC_METRICS+"STUB_RELAY_METRICS=$VC_METRICS"} \
    STUB_RELAY_LOGS="$LOGF" -- verify
  VC_RC=$?
  if has "$OUT" "$want"; then ok "verify: $label"; else bad "verify: $label" "$(grep -i relay <<< "$OUT")"; fi
}
no_probe() {  # label: the last verify_case ran no probe and failed verify
  if has "$LOG" "/app/smoke.py" || [ "$VC_RC" = 0 ]; then bad "verify: $1: fatal, no probe" "exit $VC_RC: $LOG"
  else ok "verify: $1: fatal, no probe"; fi
}
GAUGE='mail_relay_openbao_login_current{mode="spiffe"}'
M_OK="# TYPE mail_relay_openbao_login_current gauge
$GAUGE 1
mail_relay_openbao_login_rounds_total{result=\"ok\"} 1.0"
SL='2026-01-01 00:00:02 INFO OpenBao login as role spiffe-communications-mail-relay'
HEALTHY="STUB_RELAY_IDS=r1 STUB_RELAY_HEALTH=healthy STUB_RELAY_IMAGE=$RELAY_IMG"
VC_ENV="" verify_case "no relay warns" "[WARN] mail-relay is not deployed"
if has "$OUT" "[ERROR] mail-relay"; then bad "verify: no relay is only a warning" "$OUT"; else ok "verify: no relay is only a warning"; fi
VC_ENV="STUB_RELAY_IDS=r1 STUB_RELAY_HEALTH=unhealthy" VC_METRICS="$M_OK" \
  verify_case "a waiting relay (the wrapped mode's) is fatal, naming asyla #1861" "[ERROR] mail-relay is waiting, the wrapped mode's state" "$W"
has "$OUT" "asyla #1861" || bad "verify: the waiting error names asyla #1861" "$OUT"
no_probe "waiting"
VC_ENV="STUB_RELAY_IDS=r1 STUB_RELAY_HEALTH=starting" VC_METRICS="$M_OK" \
  verify_case "an armed relay (the wrapped mode's) is fatal, naming asyla #1861" "[ERROR] mail-relay is armed, the wrapped mode's state" "$W" "$D"
has "$OUT" "asyla #1861" || bad "verify: the armed error names asyla #1861" "$OUT"
no_probe "armed"
VC_ENV="STUB_RELAY_IDS=r1 STUB_RELAY_HEALTH=unhealthy STUB_RELAY_IMAGE=$RELAY_IMG" VC_METRICS="$M_OK" \
  verify_case "running and unhealthy is fatal, naming the SPIRE agent" "[ERROR] mail-relay is running (unhealthy), not healthy" "$SL"
has "$OUT" "SPIRE agent" || bad "verify: the unhealthy error names the SPIRE agent" "$OUT"
no_probe "running, unhealthy"
VC_ENV="$HEALTHY" VC_METRICS="$M_OK" verify_case "healthy, compose's image, gauge 1, probe ok" \
  "[INFO] mail-relay healthy, signed in by its SPIFFE identity ($GAUGE 1), on compose.yml's image; smoke.py probe (STARTTLS, verified for mail-relay.asyla.org) OK" "$SL" "$L"
if has "$LOG" "docker exec r1 python3 /app/smoke.py probe --tls-name mail-relay.asyla.org" && has "$LOG" "config --format json" \
    && ! has "$OUT" "[ERROR] mail-relay"; then
  ok "verify: the healthy relay's image read from compose's config, its probe names mail-relay.asyla.org"
else bad "verify: the healthy relay's image read from compose's config, its probe names mail-relay.asyla.org" "$LOG"; fi
VC_ENV="$HEALTHY" VC_METRICS="$GAUGE 1.0" verify_case "the gauge as 1.0 passes" "[INFO] mail-relay healthy, signed in by its SPIFFE identity"
VC_ENV="STUB_RELAY_IDS=r1 STUB_RELAY_HEALTH=healthy STUB_RELAY_IMAGE=gitea.asyla.org/theorg/communications-mail-relay:aa1af97aba037256eb10b0de16bd5b91bcab870e" \
  VC_METRICS="$M_OK" verify_case "another image than compose.yml's is fatal" "[ERROR] mail-relay runs the image 'gitea.asyla.org/theorg/communications-mail-relay:aa1af97a" "$SL" "$L"
no_probe "another image"
VC_ENV="STUB_RELAY_IDS=r1 STUB_RELAY_HEALTH=healthy" VC_METRICS="$M_OK" \
  verify_case "no Config.Image is fatal" "[ERROR] mail-relay runs the image 'unknown'" "$SL" "$L"
no_probe "no Config.Image"
VC_ENV="$HEALTHY" VC_METRICS="$GAUGE 0" verify_case "gauge 0 is fatal" "[ERROR] mail-relay: $GAUGE is not 1" "$SL" "$L"
no_probe "gauge 0"
VC_ENV="$HEALTHY" VC_METRICS="$GAUGE 10" verify_case "gauge 10 is fatal" "[ERROR] mail-relay: $GAUGE is not 1" "$SL" "$L"
no_probe "gauge 10"
VC_ENV="$HEALTHY" VC_METRICS='mail_relay_openbao_login_current{mode="wrapped"} 1' \
  verify_case "the wrapped mode's gauge is fatal" "[ERROR] mail-relay: $GAUGE is not 1" "$SL" "$L"
no_probe "the wrapped mode's gauge"
VC_ENV="$HEALTHY" VC_METRICS='mail_relay_openbao_login_rounds_total{result="ok"} 1.0' \
  verify_case "no gauge is fatal" "[ERROR] mail-relay: $GAUGE is not 1" "$SL" "$L"
no_probe "no gauge"
VC_ENV="$HEALTHY" verify_case "unreachable metrics are fatal" "[ERROR] mail-relay: $GAUGE is not 1 on http://127.0.0.1:9116/metrics" "$SL" "$L"
no_probe "unreachable metrics"
VC_ENV="$HEALTHY STUB_PROBE_RC=1" VC_METRICS="$M_OK" verify_case "a failed probe is fatal" "[ERROR] mail-relay smoke.py probe --tls-name mail-relay.asyla.org failed" "$SL" "$L"
if has "$OUT" "[INFO] mail-relay healthy"; then bad "verify: a failed probe prints no [INFO] for the relay" "$OUT"
else ok "verify: a failed probe prints no [INFO] for the relay"; fi

# U2. vector's compose service by its SPIFFE identity (theOrg #1892): pinned by date-time tag
# and digest, the form only (d04's nightly prune-images keeps every build that master pins, asyla #2395),
# init, the gateway and OpenBao settings and no
# password variable, COMMS_ROOT its only variable, the socket directory read-only; its name, label,
# networks and health check as before. COMMS_VECTOR_TAG is gone.
VECTOR_BLOCK="$(awk '/^  vector:$/{f=1;print;next} f && /^  [a-z]|^[a-z]/{f=0} f' "$APP_SRC/compose.yml" | grep -vE '^ *#')"
vimg="$(sed -n 's/^    image: //p' <<< "$VECTOR_BLOCK")"
venv="$(awk '/^    environment:/{f=1;next} f && /^    [a-z]/{f=0} f' <<< "$VECTOR_BLOCK" | sed 's/^ *//' | sort)"
vvols="$(awk '/^    volumes:/{f=1;next} f && /^    [a-z]/{f=0} f' <<< "$VECTOR_BLOCK")"
vvars="$(grep -oE '\$\{[A-Z_]+' <<< "$VECTOR_BLOCK" | sort -u | tr '\n' ' ')"
if [[ "$vimg" =~ ^gitea\.asyla\.org/theorg/communications-vector-spiffe:[0-9]{14}@sha256:[0-9a-f]{64}$ ]] \
    && [ "$vimg" = "$VECTOR_IMG" ]; then
  ok "vector: image pinned by date-time tag and digest"
else bad "vector: image pinned by date-time tag and digest" "$vimg"; fi
want_env="$(printf '%s\n' 'VECTOR_LOG: info' 'LOKI_ADDRESS: loki.asyla.org:443' 'LOKI_TLS: system' \
  'CHRONICLE_VECTOR_ADDRESS: 10.0.0.150:6000' 'DOCKER_HOST: tcp://docker-ro-proxy-1:2375' \
  'OPENBAO_ADDR: https://vault.asyla.org' 'OPENBAO_SPIFFE_ROLE: spiffe-communications-vector' \
  'VECTOR_SECRETSPEC_PROFILE: d06' | sort)"
if [ "$venv" = "$want_env" ] && ! grep -vE '^ *#' "$APP_SRC/compose.yml" | grep -qiE 'LOKI_PUSH_PASSWORD|PASSWORD.*vector'; then
  ok "vector: the gateway, OpenBao and SecretSpec settings, and no LOKI_PUSH_PASSWORD"
else bad "vector: the gateway, OpenBao and SecretSpec settings, and no LOKI_PUSH_PASSWORD" "$venv"; fi
if grep -qx '    init: true' <<< "$VECTOR_BLOCK" && [ "$vvars" = '${COMMS_ROOT ' ] \
    && [ "$vvols" = "      - \${COMMS_ROOT:?}/vector:/var/lib/vector
      - $SOCK_VOL:/run/spire/agent/public:ro" ]; then
  ok "vector: init, COMMS_ROOT its only variable, its data and the socket directory (read-only) its mounts"
else bad "vector: init, COMMS_ROOT its only variable, its data and the socket directory (read-only) its mounts" "$vvars / $vvols"; fi
if grep -qx '    container_name: communications-vector-1' <<< "$VECTOR_BLOCK" \
    && grep -qF "    networks: [communications_net, observability, docker-ro]" <<< "$VECTOR_BLOCK" \
    && grep -qF "socket-proxy.allow.get: " <<< "$VECTOR_BLOCK" && grep -qF "http://127.0.0.1:9598/metrics" <<< "$VECTOR_BLOCK" \
    && grep -qx '    restart: unless-stopped' <<< "$VECTOR_BLOCK" \
    && grep -qx 'VECTOR_CONTAINER="communications-vector-1"' "$CS_SRC"; then
  ok "vector: its container name (= communications.sh's), proxy label, networks, health check and restart"
else bad "vector: its container name, proxy label, networks, health check and restart" "$VECTOR_BLOCK"; fi
if grep -qF COMMS_VECTOR_TAG "$CS_SRC" "$APP_SRC/compose.yml"; then
  bad "COMMS_VECTOR_TAG appears nowhere in communications.sh or compose.yml" "$(grep -nF COMMS_VECTOR_TAG "$CS_SRC" "$APP_SRC/compose.yml")"
else ok "COMMS_VECTOR_TAG appears nowhere in communications.sh or compose.yml"; fi

# U3. verify's vector check (theOrg #1892). No relay here, so only vector's lines are read. Its
# State and its Config.Image are read, each by its own -f; never the rest of its Config.
VLOGF="$T/vector.log"
vector_case() {  # label want-in-OUT log-file-lines... (env words in VV_ENV)
  local label="$1" want="$2"; shift 2
  printf '%s\n' "$@" > "$VLOGF"
  # shellcheck disable=SC2086
  run_cs COMMS_WAIT_S=0 COMMS_RELAY_WAIT_S=0 COMMS_VECTOR_WAIT_S=0 ${VV_ENV:-} STUB_VECTOR_LOGS="$VLOGF" -- verify
  VC_RC=$?
  if has "$OUT" "$want"; then ok "verify: vector: $label"; else bad "verify: vector: $label" "$(grep -i vector <<< "$OUT")"; fi
  if grep -E 'inspect .*communications-vector-1' <<< "$LOG" | grep -vqE ' -f (\{\{\.State\.Status\}\} |\{\{\.Config\.Image\}\} )'; then
    bad "verify: vector: $label: reads only its State and Config.Image" "$LOG"
  fi
}
VW='vector-entrypoint: waiting for the Docker API at http://docker-ro-proxy-1:2375 to answer'
VS='vector-entrypoint: the Docker API at http://docker-ro-proxy-1:2375 answers, starting Vector'
VHEALTHY="STUB_VECTOR_IDS=v1 STUB_VECTOR_HEALTH=healthy STUB_VECTOR_IMAGE=$VECTOR_IMG"
VV_ENV="" vector_case "no vector warns" "[WARN] vector is not deployed (no container communications-vector-1)"
if has "$OUT" "[ERROR] vector"; then bad "verify: no vector is only a warning" "$OUT"; else ok "verify: no vector is only a warning"; fi
VV_ENV="$VHEALTHY" vector_case "healthy, compose's image, no refusal" \
  "[INFO] vector started by SecretSpec (running and healthy, on compose.yml's image; no refusal in its log since 2026-01-02T00:00:00.000000000Z)" "$VW" "$VS"
if has "$OUT" "[ERROR] vector" || ! has "$LOG" "docker logs --since 2026-01-02T00:00:00.000000000Z communications-vector-1"; then
  bad "verify: a healthy vector: no [ERROR], its log read since this start" "$OUT / $LOG"
else ok "verify: a healthy vector: no [ERROR], its log read since this start"; fi
VV_ENV="STUB_VECTOR_IDS=v1 STUB_VECTOR_HEALTH=healthy STUB_VECTOR_IMAGE=gitea.asyla.org/theorg/communications-vector:696e15527e0dedc6d58f405b920f9382d351e170" \
  vector_case "another image than compose.yml's is fatal" "[ERROR] vector runs the image 'gitea.asyla.org/theorg/communications-vector:696e155"
VV_ENV="STUB_VECTOR_IDS=v1 STUB_VECTOR_HEALTH=healthy" vector_case "no Config.Image is fatal" "[ERROR] vector runs the image 'unknown'"
VV_ENV="$VHEALTHY" vector_case "spiffe-entrypoint.sh's die is fatal" \
  "[ERROR] vector's log since this start has: vector-spiffe: no JWT-SVID from the SPIRE agent" \
  "vector-spiffe: no JWT-SVID from the SPIRE agent at unix:///run/spire/agent/public/api.sock (agent down, or no entry for this container)"
has "$OUT" "SPIRE agent (d06/apps/workload-identity-agent)" || bad "verify: vector's die names what it needs" "$OUT"
VV_ENV="$VHEALTHY" vector_case "vector-entrypoint.sh's refusal is fatal" \
  "[ERROR] vector's log since this start has: vector-entrypoint: LOKI_TLS=system needs LOKI_PUSH_PASSWORD" \
  "$VW" "vector-entrypoint: LOKI_TLS=system needs LOKI_PUSH_PASSWORD (compose.vector-spiffe.yml reads it from OpenBao)"
# The line of theOrg communications 76fcb224's vector-entrypoint.sh:34 (asyla #2463).
VV_ENV="$VHEALTHY" vector_case "vector-entrypoint.sh's refusal of the password's characters is fatal" \
  "[ERROR] vector's log since this start has: vector-entrypoint: LOKI_PUSH_PASSWORD holds a \", a \\ or a control character" \
  "$VW" "vector-entrypoint: LOKI_PUSH_PASSWORD holds a \", a \\ or a control character, which Vector's TOML config cannot hold; give the account a URL-safe password (secrets.token_urlsafe)" "$VS"
VV_ENV="STUB_VECTOR_IDS=v1 STUB_VECTOR_HEALTH=unhealthy STUB_VECTOR_IMAGE=$VECTOR_IMG" \
  vector_case "running and unhealthy is fatal, naming the Loki account" "[ERROR] vector is running (unhealthy), not running and healthy after 0 s"
has "$OUT" "the Loki account vector-communications" || bad "verify: vector's unhealthy error names the Loki account" "$OUT"
VV_ENV="STUB_VECTOR_IDS=v1 STUB_VECTOR_STATE=restarting STUB_VECTOR_IMAGE=$VECTOR_IMG" \
  vector_case "restarting is fatal" "[ERROR] vector is restarting, not running and healthy after 0 s"
if has "$OUT" "[INFO] vector started"; then bad "verify: a restarting vector prints no [INFO] for vector" "$OUT"
else ok "verify: a restarting vector prints no [INFO] for vector"; fi
ID64V="sha256:$(printf 'c%.0s' {1..64})"
if run_cs STUB_IMAGE_ID="$ID64V" -- image-id vector && [ "$OUT" = "$ID64V" ] \
    && has "$LOG" "docker image inspect -f {{.Id}} $VECTOR_IMG" && ! grep -qE 'pull|up -d|exec' <<< "$LOG"; then
  ok "image-id vector prints the id of compose.yml's vector image, and only that"
else bad "image-id vector prints the id of compose.yml's vector image" "$OUT / $LOG"; fi

# R8. image-id SERVICE: alone; the id of the image compose's config names for it, local only.
ID64="sha256:$(printf 'a%.0s' {1..64})"
if run_cs STUB_IMAGE_ID="$ID64" -- image-id mail-relay && [ "$OUT" = "$ID64" ] \
    && has "$LOG" "docker image inspect -f {{.Id}} $RELAY_IMG" && ! grep -qE 'pull|up -d|exec' <<< "$LOG"; then
  ok "image-id mail-relay prints the id of compose.yml's image, and only that (no pull, start or exec)"
else bad "image-id mail-relay prints the id of compose.yml's image" "$OUT / $LOG"; fi
id_refused() {  # label NAME=value words... -- args...
  local label="$1" rc; shift
  run_cs "$@"; rc=$?
  if [ "$rc" = 1 ] && has "$OUT" "[ERROR]" && ! grep -qE '^sha256:' <<< "$OUT"; then ok "image-id: $label: exit 1, an [ERROR], no id"
  else bad "image-id: $label: exit 1, an [ERROR], no id" "exit $rc: $OUT"; fi
}
id_refused "no image here" STUB_IMAGE_ID= STUB_IMAGE_RC=1 -- image-id mail-relay
id_refused "an id that is not sha256:<64 hex>" STUB_IMAGE_ID="sha256:abc" -- image-id mail-relay
id_refused "an id in upper case" STUB_IMAGE_ID="sha256:$(printf 'A%.0s' {1..64})" -- image-id mail-relay
id_refused "no service" STUB_IMAGE_ID="$ID64" -- image-id
id_refused "two services" STUB_IMAGE_ID="$ID64" -- image-id mail-relay chat-api
id_refused "a service compose.yml lacks" STUB_IMAGE_ID="$ID64" -- image-id no-such
if run_cs STUB_IMAGE_ID="$ID64" -- relay-status image-id mail-relay || has "$LOG" "image inspect -f" || has "$OUT" "$ID64"; then
  bad "image-id after another switch is refused, printing no id" "$OUT"
else ok "image-id after another switch is refused, printing no id"; fi

# V1. verify's sign-in checks. Every other check passes here (stubs), so the exit code is theirs.
# The issuer is a file:// stand-in: its discovery document is read by the real probe, in this python.
ISS="file://$T/oidc"
mkdir -p "$T/oidc/.well-known"
printf '{"issuer": "%s", "authorization_endpoint": "%s/auth"}\n' "$ISS" "$ISS" > "$T/oidc/.well-known/openid-configuration"
V_OK="STUB_NATS_HEALTHZ={\"status\":\"ok\"} STUB_NATS_NET=communications_net STUB_HOOK_CODE=200"
VC_ENV="$V_OK STUB_CHAT_HEALTH={\"status\":\"ok\",\"oidc\":\"on\"} COMMS_CHAT_OIDC_ISSUER=$ISS" \
  verify_case "oidc on and a matching discovery" "[INFO] chat-api sign-in through Keycloak is on"
if [ "$VC_RC" = 0 ] && has "$OUT" "[INFO] chat-api reaches $ISS; its discovery names that issuer" \
    && ! has "$OUT" "[ERROR]" && has "$LOG" "exec -T chat-api python -c"; then
  ok "verify: oidc on and the issuer confirmed from inside chat-api: both INFO lines, exit 0"
else bad "verify: oidc on and the issuer confirmed from inside chat-api: both INFO lines, exit 0" "exit $VC_RC: $OUT"; fi
VC_ENV="$V_OK STUB_CHAT_HEALTH={\"status\":\"ok\",\"oidc\":\"off\"} COMMS_CHAT_OIDC_ISSUER=$ISS" \
  verify_case "oidc off is an error" "[ERROR] chat-api /health does not report \"oidc\": \"on\""
if [ "$VC_RC" != 0 ] && [ "$(grep -c '^\[ERROR\]' <<< "$OUT")" = 1 ]; then ok "verify: oidc off alone fails verify"
else bad "verify: oidc off alone fails verify" "exit $VC_RC: $OUT"; fi
VC_ENV="$V_OK STUB_CHAT_HEALTH={\"status\":\"ok\",\"oidc\":\"on\"} COMMS_CHAT_OIDC_ISSUER=$ISS/" \
  verify_case "a discovery naming another issuer is an error" "[ERROR] chat-api's check of $ISS/ discovery: issuer mismatch"
if [ "$VC_RC" != 0 ] && [ "$(grep -c '^\[ERROR\]' <<< "$OUT")" = 1 ]; then ok "verify: an issuer mismatch alone fails verify"
else bad "verify: an issuer mismatch alone fails verify" "exit $VC_RC: $OUT"; fi
VC_ENV="$V_OK STUB_CHAT_HEALTH={\"status\":\"ok\",\"oidc\":\"on\"} COMMS_CHAT_OIDC_ISSUER=file://$T/no-such-issuer" \
  verify_case "an unreachable issuer is an error" "[ERROR] chat-api's check of file://$T/no-such-issuer discovery: unreachable:"
if [ "$VC_RC" != 0 ] && [ "$(grep -c '^\[ERROR\]' <<< "$OUT")" = 1 ]; then ok "verify: an unreachable issuer alone fails verify"
else bad "verify: an unreachable issuer alone fails verify" "exit $VC_RC: $OUT"; fi
if grep -qF 'authorization_endpoint' <<< "$OUT"; then bad "verify prints no discovery body" "$OUT"
else ok "verify prints no discovery body"; fi

# R7. A bad root: up and restart stop before any compose call.
cp "$T/app/theorg-v2-root.crt" "$T/root.good"
printf 'not a certificate\n' > "$T/app/theorg-v2-root.crt"
if run_up "${START6[@]}"; then bad "up with a bad root is refused"
elif has "$LOG" "compose" || ! has "$OUT" "not placing it"; then bad "up with a bad root stops before compose" "$OUT"
else ok "up with a bad root stops before compose"; fi
if CS_CMD=restart run_up "${START6[@]}"; then bad "restart with a bad root is refused"
elif has "$LOG" "compose"; then bad "restart with a bad root stops before its down" "$LOG"
else ok "restart with a bad root stops before its down"; fi
cp "$T/root.good" "$T/app/theorg-v2-root.crt"

exit "$fail"
