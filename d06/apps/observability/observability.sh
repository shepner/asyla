#!/bin/bash
# theOrg's observability stack on d06 (Loki and its gateway, Prometheus, the trends Prometheus,
# Alertmanager, alert-relay, emporia-collector, scrape-proxy, Vector, cAdvisor and the probes). Usage:
# observability.sh [switch ...], e.g. up|down|restart|verify|update|pull|images|logs|status;
# switches can be combined. Loads ~/scripts/docker/common.env. From theOrg observability DEPLOY.md,
# last read at main f7579118fdac5d90101a5ec6698200ae2c9d836f (README.md here says what asyla changed).
# The images follow theOrg's `latest`; the deploy records the revision it runs (below). Pinned by
# digest instead are those of alert-relay, emporia-collector, scrape-proxy and the three gateways,
# which share one pin (compose.yml, at emporia-collector, says why).
#
# No secret is in any file or volume, here or on the host, on disk or in memory (asyla SEC-5 and
# SEC-7; the operator, 2026-11-03: secrets live only in OpenBao). Nothing here writes a value
# anywhere. Values reach this process only as named environment variables that the workstation
# sends at use over SSH stdin (build_host.py, d06/host.toml):
# - OBSERVABILITY_REGISTRY_PULL_TOKEN (pull_token_env), for the image pulls, answered by the
#   credential helper beside this script under a throwaway DOCKER_CONFIG;
# No service takes a wrapped token since asyla #1849 (VAULT_READERS is empty; a tokened service would
# get a single-use wrapping token from deploy_role.py as a start_env_optional name, start only with
# it, and `up` would never pull while one is here). alert-relay, emporia-collector, scrape-proxy,
# the three gateways and vector each sign in to OpenBao by their SPIFFE identity (asyla #1811,
# #1835, #1848, #1849, #1935), so every `up` on d06 starts each when its image is here, by itself after the rest. Nothing
# waits for it; when it does not work, `verify` fails, but not `up` and not a heal
# (SPIFFE_HOLDERS). The socket it gets the identity over is in the external volume
# workload-identity-agent-socket, which that `up` makes when it is absent (ensure_volume).
# `image-id SERVICE` prints the id of the image that service's container runs from here: d05 lists it,
# and SPIRE gives the identity to no other (deploy_role.py). No token, no pull.
# Every `up` (and restart's, before its down) first makes the external networks
# observability-loki-edge, observability-ingest, observability-push, observability-loki and docker-ro, each internal, with or without a wrapped token
# and on a replica too, and refuses one that is not internal (ensure_networks); `down` never
# removes them, so d06's proxy can always start.
# compose.yml's header says what is on and off, README.md what turns each on.
# Data under /mnt/docker/Observability (d06's local data disk; never NFS).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="$SCRIPT_DIR/compose.yml"
# shellcheck disable=SC2034 # read by backup_lib.sh run_detached_if_interactive
SCREEN_APP="observability"

if [ -f "$HOME/scripts/docker/common.env" ]; then
  # shellcheck source=/dev/null
  . "$HOME/scripts/docker/common.env"
fi
# run_detached_if_interactive (update in screen when a person runs it from a terminal).
if [ -f "$HOME/scripts/docker/backup_lib.sh" ]; then
  # shellcheck source=/dev/null
  . "$HOME/scripts/docker/backup_lib.sh"
fi

DOCKER_DL="${DOCKER_DL:-/mnt/docker}"
OBSERVABILITY_ROOT="$DOCKER_DL/Observability"

# The theOrg observability images run here: `latest` of each, which theOrg's publish-images moves
# on every push to main and on its weekly rebuild (operator 2026-11-03: "keep 'latest' no matter
# what. Anything running older images will need to update"). The deploy (deploy_role.py) pulls
# every image first (`images`), then reads the commit they were built from out of their provenance
# in the registry (`digests`): every image must name the same one, revision R, recorded in the
# deploy's output and given to verify as OBSERVABILITY_REVISION. A pin by hand on this host:
# OBSERVABILITY_TAG_OVERRIDE=<a published theOrg sha>, which d04 keeps for 7 days. A pin through the
# deploy: a commit that sets the default below to the 40-hex sha, merged within 7 days of its publish;
# d04 keeps every build that master pins (README.md, Upgrade). Neither moves an image
# of SPIFFE_HOLDERS: its pin is in compose.yml, and it has its own revision.
OBSERVABILITY_TAG="${OBSERVABILITY_TAG_OVERRIDE:-latest}"
REGISTRY="gitea.asyla.org"
# Already pulled for the stack, here and on a replica; also the throwaway container that sets the
# data directories' owners: theOrg's Dockerfile.loki ends USER root on grafana/loki (Alpine: sh,
# chown). Not the gateway's image: at f757911 it is FROM scratch, with no shell.
LOKI_IMAGE="$REGISTRY/theorg/observability-loki:$OBSERVABILITY_TAG"

# The host this folder belongs to. On any other host (test01 as a replica of d06) the stack runs
# the services below only: no alert-relay (it files tasks in Vikunja), no emporia-collector or
# scrape-proxy or the three gateways (they read production's OpenBao records) and no Vector (its chronicle
# episodes would reach production's memory-system). prometheus-ingest runs on a replica too: it
# reads nothing off this host, and the operations Prometheus's ingest-federate job reads it. So
# does cadvisor (asyla #1694): it reads this host's own daemon only, and the operations
# Prometheus's cadvisor job reads it. docker-ro-proxy runs wherever docker-state-exporter does: the
# exporter reads the Docker API through it (asyla #1844).
SERVING_HOST="d06"
REPLICA_SERVICES="loki prometheus prometheus-trends prometheus-ingest alertmanager pushgateway docker-ro-proxy docker-state-exporter blackbox-exporter cadvisor"
# docker-ro-proxy runs as nobody with the group that owns this host's Docker socket (compose.yml,
# docker-ro-proxy; theOrg DEPLOY.md at 08ae3c6: `stat -c %g /var/run/docker.sock`). Read at every
# run, so a socket whose group changes is followed at the next deploy; compose refuses to run
# without it, so a host with no socket stops there.
DOCKER_SOCKET_GID="$(stat -c %g /var/run/docker.sock 2>/dev/null || true)"

# The services that read OpenBao in-process through the single-use wrapped token in the variable
# token_var names: none since asyla #1849 (alert-relay was the last; the gateways left in #1848).
# Each would start only when its token is here: started without one, it serves nothing, so
# `up --wait` would fail or the service would sit idle. Without its token a service is left as it
# is, running or not. Empty: `up` starts every service, and `restart` needs no token. Not
# SPIFFE_HOLDERS (below): they read OpenBao too, but by their SPIFFE identity.
VAULT_READERS=""

# The services that read OpenBao by their SPIFFE identity, with an image pinned by digest (as
# deploy_role.py HOLDERS). Nothing else in the stack needs one, and `deploy_role.py --installed`,
# the hourly heal, must never wait for one or fail because of one (asyla #1811). So `up` starts each
# by itself after the rest (start_holders), and `verify` with OBSERVABILITY_HEAL=1 in the
# environment, which deploy_role.py sets with --installed, only warns about one; without it, verify
# fails as for any other service.
# alert-relay first, then loki-gateway: the others are started after them, and what they wait for
# does not delay them. The relay is how alerts leave the host (asyla #1849). vector last (asyla
# #1935): it pushes this stack's logs through loki-gateway, so after it.
SPIFFE_HOLDERS="alert-relay loki-gateway prometheus-write-gateway pushgateway-gateway emporia-collector scrape-proxy vector"

# loki-gateway's accounts (theOrg's LOKI_GATEWAY_ACCOUNTS format: name:push or name:query,
# comma-separated), in loki-clients.toml's order (name order, as theOrg's `loki_clients.py
# gateway-accounts` prints them); test_d06_loki_accounts.py checks the two agree. The gateway reads
# each one's record, secret/hubs/asyla/own/loki-clients/<name>, at start, signed in by its
# SPIFFE identity (deploy_role.py HOLDERS, asyla #1835), so every record exists first (loki_accounts.py).
LOKI_GATEWAY_ACCOUNTS="alert-relay:query,grafana-reporting:query,host-agent-ws02:push,hub-theorg:query,observability-check-push:push,observability-check-query:query,staff-alert-triage:query,vector-certificate-management:push,vector-communications:push,vector-identity-platform:push,vector-memory-system:push,vector-observability:push,vector-reporting:push,vector-secrets-vault:push,vector-staff:push,vector-workforce-management:push"
# The same for the two push-only gateways (asyla #1268 items 3 and 4), each from its own registry
# in the same order (test_d06_loki_accounts.py checks them too), its records under its own prefix:
# prometheus-write-gateway's (prometheus-write-clients.toml) and pushgateway-gateway's
# (pushgateway-clients.toml). compose.yml passes each to its gateway as LOKI_GATEWAY_ACCOUNTS.
PROMETHEUS_WRITE_GATEWAY_ACCOUNTS="host-agent-ws02:push"
PUSHGATEWAY_GATEWAY_ACCOUNTS="deploy-all:push,functionality-test:push,host-agent-ws02:push,identity-platform-dex-client-validity:push,memory-system-deploy-marker:push,staff-stack:push"

# asyla's settings (asyla hub, the observability-on-d06 item).
PROMETHEUS_EXTERNAL_URL="${PROMETHEUS_EXTERNAL_URL:-https://prometheus.asyla.org}"
# The host label the operations Prometheus gives the stack's own jobs (compose.yml, STACK_HOST;
# theOrg #1681, asyla #1686): this host's short name, d06 here, a replica's own name on a replica
# (is_replica reads the same name).
STACK_HOST="$(hostname -s)"
ALERTMANAGER_EXTERNAL_URL="${ALERTMANAGER_EXTERNAL_URL:-https://alertmanager.asyla.org}"
# The Vikunja projects alert-relay files alerts in, name=id (theOrg DEPLOY.md, "alert-relay on d06
# (asyla)"): 170 is asyla's child of theOrg's Alerts project, 169 is theOrg's. The first entry,
# asyla, is the default: an alert whose alert_repo label's owner part names a listed project
# (case-insensitive) files there, any other in the default, and one in a project Vikunja refuses
# falls back to the default with a Routing note (theOrg alert-relay). User svc-alert-relay-d06 gets
# write on 169 from theOrg ticketing 8c1cc236 (theorg #1277), live after d06's next ticketing
# redeploy; theOrg's rules (MONITOR_THEORG, compose.yml) carry alert_repo: theOrg at 04f31709
# (theorg #1278). alert-test with
# ALERT_TEST_PROJECT=theOrg proves the 169 path.
ALERT_PROJECTS="asyla=170 theOrg=169"
# memory-system's Vector on the Mini (theOrg lead, 2026-11-03).
CHRONICLE_VECTOR_ADDRESS="10.0.0.150:6000"
COMPOSE_PROJECT_NAME="observability"
# Where alert-relay, emporia-collector, scrape-proxy and the three gateways read their secrets (theOrg's
# default).
OPENBAO_ADDR="https://vault.asyla.org"
# Critical alerts by email: Alertmanager's email piece posts them to alert-relay, which sends them
# with the SMTP login it reads from OpenBao (theOrg deploy.yml's recipient).
ALERT_EMAIL_TO="shepner@asyla.org"
# Alertmanager's watchdog piece (theOrg alertmanager-pieces/watchdog/): on posts the always-firing
# Watchdog to alert-relay's /watchdog, which pings the healthchecks.io check with the URL it reads
# from secret/hubs/asyla/observability-watchdog-ping-url (compose.yml; stored 2026-11-03). "" turns
# the piece off: the Watchdog then stops at the base's watchdog-off receiver.
ALERT_WATCHDOG_PING="on"
# Scraped by the trends Prometheus through scrape-proxy (theOrg deploy.yml's address).
HOME_ASSISTANT_URL="https://homeassistant.asyla.org"

# The blackbox-selftest job's three probes of Prometheus (theOrg prometheus/scrape-optional/
# blackbox-exporter.yml), each of which must read 1 (DEPLOY.md: deploy.yml requires all three).
SELF_PROBES_WANT="http_2xx=1 icmp=1 tcp_connect=1"

# The operations Prometheus's own jobs at the running revision (OBSERVABILITY_REVISION; last read at
# theOrg f757911, unchanged at 7947763), as job:service: theOrg
# prometheus/scrape-stack/*.yml (always read), the three optional pieces compose.yml switches on
# (scrape-optional/blackbox-exporter.yml, docker-state-exporter.yml, cadvisor.yml) and
# base_config.py's own job.
# The service is the one a sample must follow the start of. theOrg's deploy.yml step "Verify this
# stack's own scrape targets are up" (#327) checks the scrape-stack jobs from its checkout's files;
# d06 has only the images, so they are listed here (check_stack_targets). With `latest` theOrg may
# add, drop or rename a job: a job that reads "no target" fails verify until this list follows.
# ingest-federate is the entrypoint's federate job of prometheus-ingest (FEDERATE_INGEST=true,
# compose.yml; theOrg compose.ingest.yml at 04f31709). cadvisor is the cAdvisor piece's job
# (SCRAPE_CADVISOR=true, compose.yml; theOrg scrape-optional/cadvisor.yml at 7c200a7, asyla #1694).
# workload-identity-endpoints is asyla's own file's job (prometheus/scrape/workload-identity.yml,
# asyla #1745) and is listed because its target is this stack's blackbox-exporter, which answers 200
# when the probe of d05 fails too: a stopped d05 does not fail it. Listed, verify fails when the job
# is not loaded and when blackbox-exporter lacks one of its modules (it answers 400). Not in
# OTHER_STACK_JOBS, which would hide both. A failed probe is theOrg's
# WorkloadIdentityEndpointFailing's.
STACK_JOBS="prometheus:prometheus alert-relay:alert-relay alertmanager:alertmanager loki:loki
  prometheus-trends:prometheus-trends pushgateway:pushgateway scrape-proxy:scrape-proxy vector:vector
  blackbox-exporter:blackbox-exporter blackbox-selftest:blackbox-exporter
  docker-state-exporter:docker-state-exporter ingest-federate:prometheus-ingest cadvisor:cadvisor
  workload-identity-endpoints:blackbox-exporter"
# Jobs whose service is another stack's, as job:instance, one entry for each instance (a job with
# several has several entries). Each listed instance must be a target, and a listed job must have no
# target at any other instance, but their health is not judged here; theOrg's rules alert on it.
# - chat-api, which MONITOR_THEORG adds (compose.yml: communications' remote set at theOrg 04f31709,
#   prometheus/scrape-communications/remote/chat-api.yml, d06's chat-api by theorg.asyla.org:443):
#   verify fails if the switch stops taking effect, or at local/'s host.docker.internal:9098 if
#   COMMUNICATIONS_REMOTE were lost, as theOrg's deploy.yml checks chat-api's scheme at 04f31709. It
#   needs communications and internal-access, which d06's build starts after this stack
#   (host.toml), and a replica has neither (ChatApiUnavailable).
# - the three workload-identity jobs of prometheus/scrape/workload-identity.yml (asyla #1745), the
#   same instances as there (test_d06_deploy_role.py checks): d05's services and the agents on d05,
#   d06 and d03 (asyla #2272), whose ports admit only d06, so a replica reads them down
#   (WorkloadIdentityIssuerDown, SpireServerDown, SpireAgentDown).
OTHER_STACK_JOBS="chat-api:theorg.asyla.org:443
  workload-identity-issuer:d05.asyla.org:9987 workload-identity-server:d05.asyla.org:9988
  workload-identity-agent:d05.asyla.org:9989 workload-identity-agent:d06.asyla.org:9989
  workload-identity-agent:d03.asyla.org:9989"
# A rule group from theOrg's alerts/theorg/ (MONITOR_THEORG), which theOrg's deploy.yml also
# requires at 04f31709: loaded from /etc/prometheus/alerts-enabled/ (check_theorg_rules).
THEORG_RULE_GROUP="chat-api"

VERIFY_WAIT_S="${OBSERVABILITY_VERIFY_WAIT_S:-300}"
# The least each service's check waits after the shared VERIFY_WAIT_S: one 60 s scrape and some
# (check_tokened).
SCRAPE_GRACE_S="${OBSERVABILITY_SCRAPE_GRACE_S:-75}"
# emporia_held's reading when the collector is signed in to OpenBao by its SPIFFE identity, read
# its login there, Emporia took it and the channels are read (an extended regex, matched whole).
EMPORIA_WANT='openbao_login=1 openbao_failure=0 channel_info=[1-9][0-9]*'
# How long after the later start of alertmanager-1 and alert-relay-1 the first Watchdog ping may
# come (check_watchdog): Alertmanager keeps its last send across a restart (the notification log
# in alertmanager-data) and sends again once repeat_interval (5m) has passed, at a group_interval
# (1m) tick, so up to about 6 minutes after a deploy; 7.5 with Prometheus's first evaluation (15 s)
# and some margin. theOrg alertmanager-pieces/watchdog/route.yml at the running revision.
WATCHDOG_WAIT_S="${OBSERVABILITY_WATCHDOG_WAIT_S:-450}"
# How long after alert-relay-1 started its Vikunja self-test and the delivery check's ping may take
# (check_delivery): the relay runs the self-test as it starts (a read of the default project with
# a 20 s timeout: one call, a second only after a 401 that a rotated token answers), then pings; a ping
# that errors is tried again after 5, 10, 20, 40 s ... (theOrg alert-relay/relay.py
# delivery_selftest, _request, PING_RETRY_FIRST_SECONDS).
DELIVERY_WAIT_S="${OBSERVABILITY_DELIVERY_WAIT_S:-180}"

export DOCKER_DL OBSERVABILITY_ROOT OBSERVABILITY_TAG PROMETHEUS_EXTERNAL_URL STACK_HOST ALERTMANAGER_EXTERNAL_URL \
  ALERT_PROJECTS CHRONICLE_VECTOR_ADDRESS COMPOSE_PROJECT_NAME \
  OPENBAO_ADDR ALERT_EMAIL_TO ALERT_WATCHDOG_PING HOME_ASSISTANT_URL LOKI_GATEWAY_ACCOUNTS \
  PROMETHEUS_WRITE_GATEWAY_ACCOUNTS PUSHGATEWAY_GATEWAY_ACCOUNTS DOCKER_SOCKET_GID

info() { echo "[INFO] $*"; }
warn() { echo "[WARN] $*" >&2; }
die() { echo "[ERROR] $*" >&2; exit 1; }

is_replica() {
  [ "$(hostname -s)" != "$SERVING_HOST" ]
}

# One sha256 over the sorted names and the contents of prometheus/rules and prometheus/scrape.
# compose compares a service's settings, not what is inside a mounted directory, so a deploy that
# changed only a file there left it unloaded (asyla #1745). compose.yml puts this in a label on
# prometheus alone, so `up` recreates that container when a file is changed, added, renamed or
# removed, and not otherwise (no file time or mode counts). The first `up` with the label recreates
# it once. Set here for every switch, and required by compose.yml: a compose run without it stops
# instead of recreating prometheus.
prometheus_files_sha() {
  ( cd "$SCRIPT_DIR/prometheus" \
    && find rules scrape -type f -print0 | LC_ALL=C sort -z | xargs -0 sha256sum | sha256sum | cut -d' ' -f1 )
}
PROMETHEUS_FILES_SHA256="$(prometheus_files_sha)" \
  || die "cannot read $SCRIPT_DIR/prometheus/rules and scrape"
export PROMETHEUS_FILES_SHA256

run_compose() {
  docker compose -f "$COMPOSE_FILE" --project-directory "$SCRIPT_DIR" "$@"
}

# True when service $1 signs in by its SPIFFE identity (SPIFFE_HOLDERS).
is_holder() {
  [[ " $SPIFFE_HOLDERS " == *" $1 "* ]]
}

# True in a heal (SPIFFE_HOLDERS).
is_heal() {
  [ "${OBSERVABILITY_HEAL:-}" = 1 ]
}

# The variable that carries a tokened service's wrapped token; fails for any other service.
token_var() {
  # None since asyla #1849 (VAULT_READERS is empty). A service put back on a token gets its line here:
  #   <service>) echo <SERVICE>_OPENBAO_WRAPPED_TOKEN ;;
  case "$1" in
    *) return 1 ;;
  esac
}

# True when the service is tokened and its token is here (set and not empty).
has_token() {
  local var
  var="$(token_var "$1")" || return 1
  [ -n "${!var:-}" ]
}

# The tokened services whose token is here (space-separated; empty when none is).
tokens_here() {
  local svc out=""
  for svc in $VAULT_READERS; do
    if has_token "$svc"; then out="$out $svc"; fi
  done
  echo "${out# }"
}

# The tokened services whose token is not here.
tokens_absent() {
  local svc out=""
  for svc in $VAULT_READERS; do
    if ! has_token "$svc"; then out="$out $svc"; fi
  done
  echo "${out# }"
}

# The pull's throwaway DOCKER_CONFIG, removed on exit.
PULL_CONFIG=""
cleanup() {
  if [ -n "$PULL_CONFIG" ]; then rm -rf "$PULL_CONFIG"; fi
}
trap cleanup EXIT

# --- images -------------------------------------------------------------------------------------

# Pulls never log in and never write a credential: they run under a throwaway DOCKER_CONFIG whose
# config.json names only the credential helper beside this script (docker-credential-observability-env),
# which hands Docker OBSERVABILITY_REGISTRY_PULL_TOKEN from this process's environment
# (build_host.py pull_token_env). Third-party images (pushgateway from Docker Hub, cadvisor from
# ghcr.io) pull anonymously. As ticketing.sh.
pull_config() {
  if [ -z "${OBSERVABILITY_REGISTRY_PULL_TOKEN:-}" ]; then
    echo "[ERROR] OBSERVABILITY_REGISTRY_PULL_TOKEN is not in this process's environment; the pull token comes from the workstation (build_host.py pull_token_env)" >&2
    return 1
  fi
  if [ -z "$PULL_CONFIG" ]; then
    PULL_CONFIG="$(mktemp -d)" || return
    printf '{"credHelpers":{"%s":"observability-env"}}\n' "$REGISTRY" > "$PULL_CONFIG/config.json" || return
  fi
}

pull_compose() {
  pull_config || return
  ( export DOCKER_CONFIG="$PULL_CONFIG" PATH="$SCRIPT_DIR:$PATH"; run_compose "$@" )
}

# One image by its reference, under the same throwaway DOCKER_CONFIG.
pull_image() {
  pull_config || return
  ( export DOCKER_CONFIG="$PULL_CONFIG" PATH="$SCRIPT_DIR:$PATH"; docker pull --quiet "$1" )
}

do_pull() {
  pull_compose pull
}

# The images the stack names that are not on this host, space-separated (empty when none is).
missing_images() {
  local img imgs out=""
  # Not a process substitution: its failure would read as "nothing missing" and skip the pull.
  imgs="$(run_compose config --images)" \
    || { echo "[ERROR] docker compose config failed" >&2; return 1; }
  while read -r img; do
    [ -n "$img" ] || continue
    docker image inspect "$img" >/dev/null 2>&1 || out="$out $img"
  done <<< "$imgs"
  echo "${out# }"
}

# The image reference compose.yml names for service $1, as `docker compose config` resolves it.
service_image() {
  local conf ref
  conf="$(run_compose config --format json)" \
    || { echo "[ERROR] docker compose config failed" >&2; return 1; }
  ref="$(printf '%s' "$conf" | python3 -c '
import json, sys
print(json.load(sys.stdin)["services"].get(sys.argv[1], {}).get("image", ""))' "$1")" \
    || { echo "[ERROR] cannot read docker compose config" >&2; return 1; }
  if [ -z "$ref" ]; then
    echo "[ERROR] compose.yml has no service $1" >&2
    return 1
  fi
  echo "$ref"
}

# The holders' images (SPIFFE_HOLDERS) that are not on this host, space-separated (empty when none
# is), each once: holders may share one (the gateways run loki-gateway's pin), and images_ready pulls
# each listed. Empty on a replica too: it starts no holder.
missing_holder_images() {
  local svc ref out=""
  is_replica && return 0
  for svc in $SPIFFE_HOLDERS; do
    ref="$(service_image "$svc")" || return
    if [[ " $out " == *" $ref "* ]]; then continue; fi
    docker image inspect "$ref" >/dev/null 2>&1 || out="$out $ref"
  done
  echo "${out# }"
}

# Before a start. With a wrapped token here nothing is pulled: a token lapses 300 s after it is
# minted and a pull could outlast it, so the deploy runs `images` before it mints them, and a
# missing image is an error. Without one, pull only when an image is missing, so `up` on a running
# host does not move to a new image by itself (that is `update`). A holder's image (SPIFFE_HOLDERS)
# is no reason to refuse: when no other is missing, it alone is pulled, with no wrapped token and
# the pull token here (do_pull would also move every `latest`), and start_holders says what it
# leaves.
images_ready() {
  local missing held img others=""
  missing="$(missing_images)" || { echo "[ERROR] the images are not known; not going on" >&2; return 1; }
  [ -n "$missing" ] || return 0
  held="$(missing_holder_images)" || return
  for img in $missing; do
    if [[ " $held " != *" $img "* ]]; then others="$others $img"; fi
  done
  if [ -n "$(tokens_here)" ]; then
    [ -n "$others" ] || return 0
    echo "[ERROR] not pulling with a wrapped token here (it lapses 300 s after it is minted); run \`images\` before minting. Missing:$others" >&2
    return 1
  fi
  if [ -z "${OBSERVABILITY_REGISTRY_PULL_TOKEN:-}" ]; then
    [ -n "$others" ] || return 0
    echo "[ERROR] images missing; the pull token comes from the workstation (build_host.py pull_token_env)" >&2
    return 1
  fi
  if [ -n "$others" ]; then
    do_pull
    return
  fi
  for img in $held; do
    pull_image "$img" >&2 || warn "pulling $img failed"
  done
}

# Before restart's `down`, after images_ready: `down` removes a running holder, and without its
# image `up` cannot start it again.
holder_images_ready() {
  local held
  held="$(missing_holder_images)" || return
  [ -n "$held" ] || return 0
  echo "[ERROR] not taking the stack down: $SPIFFE_HOLDERS could not start again. Missing: $held (\`images\` pulls it)" >&2
  return 1
}

# Pull every theOrg image the stack names ($REGISTRY/theorg/...), so a newer `latest` replaces the
# one here (never kept because it is present); one pinned by digest (SPIFFE_HOLDERS') only when
# it is missing: it cannot change, and a registry that no longer has it must not stop a deploy. A
# third-party image (pinned by version: pushgateway, cadvisor) also only when it is missing. Then
# list them all: deploy_role.py's pull before it mints the wrapped tokens, and build_host.py's
# restore and replica guard.
do_images() {
  local img imgs
  imgs="$(run_compose config --images)" \
    || { echo "[ERROR] docker compose config failed" >&2; return 1; }
  while read -r img; do
    [ -n "$img" ] || continue
    if [[ "$img" == "$REGISTRY/theorg/"* && "$img" != *@sha256:* ]] \
      || ! docker image inspect "$img" >/dev/null 2>&1; then
      pull_image "$img" >&2 || { echo "[ERROR] pulling $img failed" >&2; return 1; }
    fi
  done <<< "$imgs"
  printf '%s\n' "$imgs"
}

# Each image the stack names with the registry digest(s) this host pulled it by, "REF DIGEST ...",
# "REF -" for none (not pulled). deploy_role.py reads the theOrg commit an image was built from out
# of the provenance the registry holds for that digest. REF is compose.yml's, a pinned image's with
# its "@sha256:..."; only the digests of REF's own repository are listed, as one image can have been
# pulled from two. Local only: no pull, no token.
do_digests() {
  local img imgs repo last dg d all
  imgs="$(run_compose config --images)" \
    || { echo "[ERROR] docker compose config failed" >&2; return 1; }
  while read -r img; do
    [ -n "$img" ] || continue
    repo="${img%%@*}"
    last="${repo##*/}"
    if [[ "$last" == *:* ]]; then repo="${repo%:*}"; fi
    all="$(docker image inspect --format '{{range .RepoDigests}}{{println .}}{{end}}' "$img" 2>/dev/null)" || all=""
    dg=""
    while read -r d; do
      if [ "${d%@*}" = "$repo" ] && [[ " $dg " != *" ${d#*@} "* ]]; then dg="$dg ${d#*@}"; fi
    done <<< "$all"
    echo "$img ${dg# }"
  done <<< "$imgs" | sed 's/ $/ -/'
}

# The id of the image here that compose.yml names for service $1, "sha256:<64 hex>", on one line:
# what SPIRE's agent compares with d05's list before it gives that service's container its identity
# (deploy_role.py puts it there). Local only: no pull, no token. Every failure is 1, never 2: 2 is
# what an observability.sh without this switch answers, and deploy_role.py tells the two apart.
do_image_id() {
  local svc="${1:-}" ref id
  if [ "$#" -ne 1 ] || [ -z "$svc" ]; then
    echo "[ERROR] image-id takes one service name" >&2
    return 1
  fi
  ref="$(service_image "$svc")" || return 1
  if ! id="$(docker image inspect -f '{{.Id}}' "$ref" 2>/dev/null)" || [[ ! "$id" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    echo "[ERROR] image-id: no image $ref on this host (\`images\` pulls it)" >&2
    return 1
  fi
  echo "$id"
}

do_update() {
  info "Pulling images for tag $OBSERVABILITY_TAG (not starting; use up or restart)"
  do_pull
}

# --- data directories -----------------------------------------------------------------------------

ensure_dirs() {
  mkdir -p "$OBSERVABILITY_ROOT/loki-data" "$OBSERVABILITY_ROOT/prometheus-data" \
    "$OBSERVABILITY_ROOT/prometheus-trends-data" "$OBSERVABILITY_ROOT/prometheus-ingest-data" \
    "$OBSERVABILITY_ROOT/alertmanager-data"
}

# Owners the images run as: Prometheus, the trends and ingest Prometheus and Alertmanager are
# nobody (65534);
# Loki runs as root in theOrg's image (Dockerfile.loki ends USER root) and grafana/loki's own user
# is 10001, which suits both. Top directories only: what is inside is the service's own.
own_dirs() {
  docker run --rm --network none --pull never -v "$OBSERVABILITY_ROOT:/data" --entrypoint sh "$LOKI_IMAGE" -c \
    'chown 10001:10001 /data/loki-data && chown 65534:65534 /data/prometheus-data /data/prometheus-trends-data /data/prometheus-ingest-data /data/alertmanager-data' \
    < /dev/null
}

# --- up -------------------------------------------------------------------------------------------

# Every `up` and `down` passes --remove-orphans: a service taken out of compose.yml leaves its
# container behind otherwise (as loki-gateway-1 was when 64a2bf3 dropped the gateway; it is back
# since asyla #1268, option B). It
# removes only containers of this project whose service is not in compose.yml; a tokened service
# left out of the named list stays as it is. Measured with Compose v5.6.1 (d06's version) on a
# throwaway busybox project, 2026-11-03: a service dropped from the file was removed by
# `up -d --wait --remove-orphans <one service>` and another running service kept, while a service
# kept in the file under an inactive `profiles:` was not removed (so the gateway is dropped, not
# profiled out).
# The external networks of compose.yml (its networks: loki-edge, ingest, push, loki-net, docker-ro), so compose never
# makes or removes them: observability-loki-edge, where Caddy reaches the three gateways and
# forwards callers' passwords in plain text (the name is historical: it was loki-gateway's alone,
# and now carries all three gateways' hops); observability-ingest, where anything can write to prometheus-ingest's
# receiver; observability-push, where anything can push to or wipe the pushgateway; observability-loki
# (asyla #1937), where anything can push to Loki with no account, joined only by loki-gateway and Loki's
# readers (the operations Prometheus, alert-relay, Alertmanager for the ruler). Each is here
# whether or not a gateway starts (its image may be absent), so d06's proxy, which joins
# observability-loki-edge as external, can always start, and so is each on a replica (compose needs
# every external network a started service joins: prometheus joins ingest, push and loki-net, and
# loki joins loki-net alone). Each is made
# internal (no egress); one that exists but is not internal is refused, as compose would use it as
# it is. internal-access hosts/d06/networks.txt makes observability-loki-edge the same way.
# docker-ro (asyla #1844), where docker-ro-proxy serves the Docker API to the readers whose labels
# allow it: this stack's docker-state-exporter and Vector, and communications' Vector, which joins
# it as external, so it is made here before communications' deploy needs it.
NETWORKS="observability-loki-edge observability-ingest observability-push observability-loki docker-ro"
ensure_networks() {
  local net got
  for net in $NETWORKS; do
    if ! docker network inspect "$net" >/dev/null 2>&1; then
      info "network $net: creating (internal bridge)"
      docker network create --internal --driver bridge "$net" >/dev/null \
        || die "cannot create network $net"
    fi
    got="$(docker network inspect -f '{{.Internal}}' "$net")" \
      || die "cannot read network $net"
    [ "$got" = "true" ] || die "network $net exists but is not internal (Internal=$got); not using it. Stop its containers and remove it (docker network rm $net), then run up again"
    info "network $net: internal"
  done
}

# The external volume compose.yml gives each holder (SPIFFE_HOLDERS): the directory with the socket of
# the host's SPIRE agent, which the app workload-identity-agent owns and normally makes. Made here only
# when it is absent: a rebuilt d06 is not enrolled yet (a person approves that), so the agent's app
# has started nothing and made no volume, and compose then refuses to start a holder. An empty
# one is enough: a holder starts without a login and tries again, and the agent's app uses this
# volume later (its compose warns that it did not make it). Serving host only: no replica service
# mounts it. Never removed here. One that cannot be made stops only the holders.
SOCKET_VOLUME="workload-identity-agent-socket"
ensure_volume() {
  if docker volume inspect "$SOCKET_VOLUME" >/dev/null 2>&1; then return 0; fi
  info "volume $SOCKET_VOLUME: creating (the app workload-identity-agent has not made it; no login until that app's agent runs: $SPIFFE_HOLDERS)"
  docker volume create "$SOCKET_VOLUME" >/dev/null \
    || warn "cannot create volume $SOCKET_VOLUME; cannot start without it: $SPIFFE_HOLDERS"
}

# Each holder (SPIFFE_HOLDERS) by itself, after the rest of the stack: not waited for, and whatever
# fails is a warning (`verify` fails for it, except in a heal: check_holder_images finds a container
# that was not recreated). A start that hangs ends after HOLDER_START_LIMIT_S; `timeout` runs a program,
# not a shell function, so this is run_compose's command written out.
HOLDER_START_LIMIT_S=120
start_holders() {
  local svc ref
  for svc in $SPIFFE_HOLDERS; do
    if ! ref="$(service_image "$svc")"; then
      warn "$svc: not started, its image is not known; left as it is, running or not"
    elif ! docker image inspect "$ref" >/dev/null 2>&1; then
      warn "$svc: no image $ref on this host; left as it is, running or not. A deploy without --installed pulls it (README.md, Deploy)"
    else
      info "starting: $svc"
      timeout -k 10 "$HOLDER_START_LIMIT_S" \
        docker compose -f "$COMPOSE_FILE" --project-directory "$SCRIPT_DIR" up -d --no-deps "$svc" \
        || warn "$svc: docker compose up failed or took more than $HOLDER_START_LIMIT_S s; the rest of the stack does not need it"
    fi
  done
}

do_up() {
  local all svc services="" left="" rc=0
  ensure_networks
  ensure_dirs || return
  images_ready || return
  own_dirs || die "cannot set the data directories' owners under $OBSERVABILITY_ROOT"
  if is_replica; then
    info "Replica of $SERVING_HOST ($(hostname -s)): $REPLICA_SERVICES"
    # shellcheck disable=SC2086
    run_compose up -d --wait --wait-timeout "$VERIFY_WAIT_S" --remove-orphans $REPLICA_SERVICES
    return
  fi
  # Every service without a token, and each tokened service whose token is here (VAULT_READERS). Not a
  # process substitution: an empty list would start every service. The holders come after, also when
  # this start fails; its exit code is do_up's. They are in compose.yml, so no orphans: this start
  # leaves a running one alone, and needs neither its image nor its volume (measured with Compose
  # v5.8.1, asyla #1811).
  all="$(run_compose config --services)" || die "docker compose config failed; not starting"
  for svc in $all; do
    if is_holder "$svc"; then continue; fi
    if token_var "$svc" >/dev/null && ! has_token "$svc"; then
      left="$left $svc"
    else
      services="$services $svc"
    fi
  done
  [ -n "$services" ] || die "no service to start"
  if [ -n "$left" ]; then
    warn "no wrapped token for:$left; left as they are, running or not (README.md, Deploy)"
  fi
  ensure_volume
  info "starting:$services"
  # shellcheck disable=SC2086
  run_compose up -d --wait --wait-timeout "$VERIFY_WAIT_S" --remove-orphans $services || rc=$?
  start_holders
  return "$rc"
}

# --- verify, status -------------------------------------------------------------------------------

# On the serving host every service, except a tokened one with no container and no token here
# (never deployed, or taken down; not_deployed lists them). A tokened container that exists is
# expected to run: one looping on a spent token after a restart fails verify.
expected_services() {
  local all svc out=""
  if is_replica; then
    echo "$REPLICA_SERVICES"
    return
  fi
  all="$(run_compose config --services)" || return
  for svc in $all; do
    if token_var "$svc" >/dev/null && ! has_token "$svc" && [ "$(service_state "$svc")" = missing ]; then
      continue
    fi
    out="$out $svc"
  done
  echo "${out# }"
}

not_deployed() {
  local svc out=""
  is_replica && return 0
  for svc in $VAULT_READERS; do
    if ! has_token "$svc" && [ "$(service_state "$svc")" = missing ]; then out="$out $svc"; fi
  done
  echo "${out# }"
}

# "running healthy", "running none" (no healthcheck), ... or exactly "missing". For a container
# that does not exist, docker inspect prints an empty line to stdout and then exits 1 (measured on
# d06, Docker 29, asyla #1268), so its output is captured and dropped unless it exited 0 with text.
service_state() {
  local out
  if out="$(docker inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$1-1" 2>/dev/null)" \
    && [ -n "$out" ]; then
    echo "$out"
  else
    echo missing
  fi
}

# Up to VERIFY_WAIT_S for every expected service; a heal does not wait for a holder (SPIFFE_HOLDERS).
wait_ready() {
  local deadline svc state ready
  deadline=$(( $(date +%s) + VERIFY_WAIT_S ))
  while :; do
    ready=true
    for svc in $(expected_services); do
      if is_heal && is_holder "$svc"; then continue; fi
      state="$(service_state "$svc")"
      case "$state" in "running healthy"|"running none") ;; *) ready=false ;; esac
    done
    $ready && return 0
    [ "$(date +%s)" -lt "$deadline" ] || return 1
    sleep 5
  done
}

# The latest .State.StartedAt of the containers "$@", in epoch seconds; fails when one is missing
# or has never started. Reads only that field.
started_at() {
  local name stamps=""
  for name in "$@"; do
    stamps="$stamps $(docker inspect -f '{{.State.StartedAt}}' "$name" 2>/dev/null)" || return 1
  done
  # shellcheck disable=SC2086 # one word per container
  python3 -c '
import calendar, re, sys, time
out = []
for s in sys.argv[1:]:
    m = re.fullmatch(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(\.\d+)?Z", s)
    t = calendar.timegm(time.strptime(m[1], "%Y-%m-%dT%H:%M:%S")) + float(m[2] or 0) if m else 0
    if t <= 0:
        sys.exit(1)
    out.append(t)
if not out:
    sys.exit(1)
print("%.3f" % max(out))' $stamps
}

# The values of PromQL instant query $2 on 127.0.0.1:$1, sorted, space-separated (empty for none).
prom_values() {
  curl -sf --max-time 10 -G "http://127.0.0.1:$1/api/v1/query" --data-urlencode "query=$2" \
    | python3 -c 'import json,sys; print(" ".join(sorted(r["value"][1] for r in json.load(sys.stdin)["data"]["result"])))'
}

# PromQL: the series of selector $1 whose newest sample was scraped after epoch $2. An instant
# query returns a series' last sample for up to 5 minutes, and a Prometheus that stops writes no
# staleness markers, so until its first scrape after a restart (every 60 s here) it can return a
# sample taken before the restart: no evidence about the containers running now.
fresh() {
  printf '(%s and timestamp(%s) > %s)' "$1" "$1" "$2"
}

# The self-probes as "module=value ..." (sorted), from the operations Prometheus: only samples
# taken after prometheus-1 and blackbox-exporter-1 started.
self_probes() {
  local since
  since="$(started_at prometheus-1 blackbox-exporter-1)" || return 1
  curl -sf --max-time 10 -G http://127.0.0.1:9090/api/v1/query \
      --data-urlencode "query=$(fresh 'probe_success{job="blackbox-selftest",instance=~"http://prometheus:9090/-/healthy|prometheus:9090|prometheus"}' "$since")" \
    | python3 -c 'import json,sys; print(" ".join(sorted(r["metric"].get("module", "?") + "=" + r["value"][1] for r in json.load(sys.stdin)["data"]["result"])))'
}

# Waits for the first scrapes after the restart (the probe job runs every 60 s).
check_self_probes() {
  local deadline got=""
  deadline=$(( $(date +%s) + VERIFY_WAIT_S ))
  while :; do
    got="$(self_probes 2>/dev/null)" || got=""
    if [ "$got" = "$SELF_PROBES_WANT" ]; then
      info "blackbox self-probes: $got"
      return 0
    fi
    [ "$(date +%s)" -lt "$deadline" ] || break
    sleep 5
  done
  echo "[ERROR] blackbox self-probes read '${got:-nothing}', not '$SELF_PROBES_WANT'" >&2
  return 1
}

# The operations Prometheus's active targets (127.0.0.1:9090/api/v1/targets) in one line: "N
# targets up in M jobs, each scraped after it started; J has a target ..." when each judged target
# reads health up at a scrape (lastScrape) after S and each job of STACK_JOBS has a target; else
# "not up: ..." naming each other target with Prometheus's error, and
# exit 1. health is that scrape's outcome, which Prometheus also writes as up (1 when up). S: the
# later .State.StartedAt of prometheus-1 and the job's service (STACK_JOBS; prometheus-1 alone for
# a job not listed there). A listed job whose service is not expected here (a replica's, or a
# tokened service never deployed: expected_services) is left out: its target cannot be up. In a heal
# the job of a holder (SPIFFE_HOLDERS) is left out too, up or down: a heal never fails for one. The jobs
# of OTHER_STACK_JOBS must have a target at each instance listed for them and at no other, but
# their health is another stack's: not judged.
stack_targets() {
  local entry job svc since base expected
  local -a args=()
  expected=" $(expected_services) " || return 1
  base="$(started_at prometheus-1)" || return 1
  for entry in $STACK_JOBS; do
    job="${entry%%:*}"; svc="${entry#*:}"
    if [[ "$expected" != *" $svc "* ]] || { is_heal && is_holder "$svc"; }; then args+=("$job=-"); continue; fi
    since="$(started_at prometheus-1 "$svc-1")" || return 1
    args+=("$job=$since")
  done
  for entry in $OTHER_STACK_JOBS; do args+=("${entry%%:*}=~${entry#*:}"); done
  curl -sf --max-time 10 'http://127.0.0.1:9090/api/v1/targets?state=active' | python3 -c '
import calendar, json, re, sys, time
def epoch(s):
    m = re.fullmatch(r"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(\.\d+)?(Z|[+-]\d\d:\d\d)", s or "")
    if not m:
        return 0.0
    t = calendar.timegm(time.strptime(m[1], "%Y-%m-%dT%H:%M:%S")) + float(m[2] or 0)
    if m[3] != "Z":
        t -= (1 if m[3][0] == "+" else -1) * (int(m[3][1:3]) * 3600 + int(m[3][4:6]) * 60)
    return t
base, since, skip, other = float(sys.argv[1]), {}, set(), {}
for a in sys.argv[2:]:
    job, s = a.split("=", 1)
    if s == "-":
        skip.add(job)
    elif s.startswith("~"):
        other.setdefault(job, []).append(s[1:])
    else:
        since[job] = float(s)
targets = [t for t in json.load(sys.stdin)["data"]["activeTargets"] if t["labels"].get("job") not in skip]
jobs = {t["labels"].get("job") for t in targets}
bad = ["%s: no target" % j for j in sorted((set(since) | set(other)) - jobs)]
at = {(t["labels"].get("job"), t["labels"].get("instance")) for t in targets}
bad += ["%s: no target at %s" % (j, i) for j in sorted(set(other) & jobs) for i in other[j] if (j, i) not in at]
bad += ["%s %s: not at %s" % (j, i or "?", " or ".join(other[j]))
        for j, i in sorted(at, key=str) if j in other and i not in other[j]]
judged = [t for t in targets if t["labels"].get("job") not in other]
for t in judged:
    job = t["labels"].get("job")
    fresh = epoch(t.get("lastScrape")) > since.get(job, base)
    if t.get("health") != "up" or not fresh:
        bad.append("%s %s: %s%s%s" % (job, t["labels"].get("instance", "?"), t.get("health"),
                   "" if fresh else ", no scrape since it started",
                   " " + t["lastError"] if t.get("lastError") else ""))
if bad:
    print("not up: " + "; ".join(bad))
    sys.exit(1)
print("%d targets up in %d jobs, each scraped after it started%s" % (len(judged), len({t["labels"].get("job") for t in judged}),
      "".join("; %s has a target at %s (another stack, health not judged)" % (j, " and ".join(other[j])) for j in sorted(other))))' "$base" "${args[@]}"
}

# Every target of the operations Prometheus up after the restart (stack_targets). Not the trends
# Prometheus: from d06 its asyla-d03-node, asyla-d07-node and asyla-switch-snmp jobs read 0 by the
# allow lists of those ports (README.md, Known limits). It runs after the self-probes, which waited
# for the first scrapes after prometheus-1 started; every job here is scraped each 15 s
# (base_config.py) but blackbox-selftest, asyla-hw and workload-identity-endpoints (60 s; a probe of
# the last takes up to 10 s more), so it waits SCRAPE_GRACE_S of its own.
check_stack_targets() {
  local deadline got=""
  deadline=$(( $(date +%s) + SCRAPE_GRACE_S ))
  while :; do
    if got="$(stack_targets 2>/dev/null)"; then
      info "prometheus: $got"
      return 0
    fi
    [ "$(date +%s)" -lt "$deadline" ] || break
    sleep 5
  done
  echo "[ERROR] prometheus targets: ${got:-no reading (a start time, or 127.0.0.1:9090/api/v1/targets)}" >&2
  echo "[ERROR] a job that reads \"no target\": compare STACK_JOBS and OTHER_STACK_JOBS in $0 with theOrg observability prometheus/ (scrape-stack/, scrape-optional/, base_config.py, scrape-communications/) at revision ${OBSERVABILITY_REVISION:-R (not given: deploy_role.py prints it)}, and the workload-identity jobs with $SCRIPT_DIR/prometheus/scrape/" >&2
  return 1
}

# theOrg's rules are loaded (MONITOR_THEORG, compose.yml): the operations Prometheus's rule groups
# (127.0.0.1:9090/api/v1/rules) hold THEORG_RULE_GROUP from a file under
# /etc/prometheus/alerts-enabled/, where theOrg's entrypoint copies alerts-theorg/. Read once, after
# check_stack_targets: Prometheus loads the rule files with the configuration, before any scrape
# that check waited for. theOrg's deploy.yml at 04f31709 checks the same group.
check_theorg_rules() {
  local got
  if got="$(curl -sf --max-time 10 http://127.0.0.1:9090/api/v1/rules | python3 -c '
import json, sys
want = sys.argv[1]
groups = json.load(sys.stdin)["data"]["groups"]
theorg = [g["name"] for g in groups if g.get("file", "").startswith("/etc/prometheus/alerts-enabled/")]
if want not in theorg:
    print("no %s group from alerts-enabled/ (%d theOrg groups loaded)" % (want, len(theorg)))
    sys.exit(1)
print("%d theOrg rule groups loaded (%s among them)" % (len(theorg), want))' "$THEORG_RULE_GROUP" 2>/dev/null)"; then
    info "prometheus: $got"
    return 0
  fi
  echo "[ERROR] prometheus theOrg rules: ${got:-no reading (127.0.0.1:9090/api/v1/rules)}; MONITOR_THEORG in compose.yml" >&2
  return 1
}

# The trends Prometheus's up{job="$1"} values (space-separated), from its 127.0.0.1:9107: only
# samples taken after container $2 and prometheus-trends-1 started.
trends_up() {
  local since
  since="$(started_at "$2" prometheus-trends-1)" || return 1
  prom_values 9107 "$(fresh "up{job=\"$1\"}" "$since")"
}

# emporia-collector as the trends Prometheus scraped it (job emporia) after emporia-collector-1
# and prometheus-trends-1 started, as "openbao_login=N openbao_failure=SUM channel_info=COUNT"
# ("none" for no such sample). It serves /metrics before it reads OpenBao and retries the login
# forever (theOrg emporia-collector/collector.py and spiffe_identity.py at 1901222), so
# up{job="emporia"} 1 proves none of them. N is emporia_collector_openbao_login_current{mode="spiffe"}:
# 0 until the first login by the SPIFFE identity, then 1 while its lease runs; no series when the
# collector does not sign in that way. SUM is emporia_collector_openbao_failure over its
# categories: no series before the first login round ends, all 0 after a login, a read or a renewal
# that worked, the failed category 1 after one that did not. Once signed in, a failed renewal whose
# token is still good leaves it at 0. COUNT is the emporia_channel_info series, set only once
# Emporia took the login and the collector read the channels.
emporia_held() {
  local since login failure channels
  since="$(started_at emporia-collector-1 prometheus-trends-1)" || return 1
  login="$(prom_values 9107 "sum$(fresh 'emporia_collector_openbao_login_current{job="emporia",mode="spiffe"}' "$since")")" || return 1
  failure="$(prom_values 9107 "sum$(fresh 'emporia_collector_openbao_failure{job="emporia"}' "$since")")" || return 1
  channels="$(prom_values 9107 "count$(fresh 'emporia_channel_info{job="emporia"}' "$since")")" || return 1
  echo "openbao_login=${login:-none} openbao_failure=${failure:-none} channel_info=${channels:-none}"
}

# scrape-proxy as "openbao_login=N home_assistant_up=N" ("none" for no such sample), from samples
# taken after scrape-proxy-1 and the Prometheus that took them started. It serves /metrics before its
# login and retries that forever (theOrg scrape-proxy/proxy.py and spiffe_identity.py at 40afd21), so
# up{job="scrape-proxy"} 1 proves neither. The first is the operations Prometheus's
# scrape_proxy_openbao_login_current{mode="spiffe"}: 0 until the first login by the SPIFFE identity,
# then 1 while its lease runs; no series when the proxy does not sign in that way. The second is the
# trends job it serves (theOrg trends/scrape/asyla-home-assistant.yml): it answers 503 while it cannot
# read the Home Assistant token and 502 when Home Assistant refuses it, which Prometheus records as
# up 0. The login alone says nothing about the role's policy, this does.
scrape_proxy_held() {
  local since login up
  since="$(started_at scrape-proxy-1 prometheus-1)" || return 1
  login="$(prom_values 9090 "sum$(fresh 'scrape_proxy_openbao_login_current{job="scrape-proxy",mode="spiffe"}' "$since")")" || return 1
  up="$(trends_up asyla-home-assistant scrape-proxy-1)" || return 1
  echo "openbao_login=${login:-none} home_assistant_up=${up:-none}"
}

# alert-relay's alert_relay_secret_present for the secrets "$@", as "secret=value ..." (sorted),
# from its own metrics on 127.0.0.1:9111 (theOrg alert-relay/relay.py; compose.yml publishes it
# there). The running relay's own gauges: it reads each secret once at start, so the reading is of
# the container running now. 0 for a ping URL also when the value is not an http(s) URL.
relay_held() {
  curl -sf --max-time 10 http://127.0.0.1:9111/metrics \
    | python3 -c 'import re,sys; names=set(sys.argv[1:]); print(" ".join(sorted(m[0] + "=" + format(float(m[1]), "g") for m in re.findall(r"^alert_relay_secret_present\{secret=\"(\w+)\"\} (\S+)$", sys.stdin.read(), re.M) if m[0] in names)))' "$@"
}

# alert-relay's OpenBao login as "openbao_login=N mode=M" (alert_relay_openbao_login_current on
# 127.0.0.1:9111; theOrg alert-relay/relay.py LOGIN_CURRENT, observability PR 403): N is 1 while it
# holds a token whose lease has not ended, M how it got it (spiffe, or wrapped for a container from
# before asyla #1849). Read from the running relay itself, so no Prometheus scrape is waited for.
relay_login() {
  curl -sf --max-time 10 http://127.0.0.1:9111/metrics \
    | python3 -c 'import re,sys; print(" ".join("openbao_login=%s mode=%s" % (format(float(v), "g"), k) for k, v in re.findall(r"^alert_relay_openbao_login_current\{mode=\"(\w+)\"\} (\S+)$", sys.stdin.read(), re.M)))'
}

# alert-relay's Watchdog pings since it started, as "sent=N error=M"
# (alert_relay_watchdog_pings_total on 127.0.0.1:9111; theOrg alert-relay/relay.py watchdog_ping):
# sent counts the pings the check's endpoint answered 2xx, error those it did not or that never
# reached it. Counters of the running relay, so they start at 0 with the container.
relay_watchdog_pings() {
  curl -sf --max-time 10 http://127.0.0.1:9111/metrics \
    | python3 -c 'import re,sys; d=dict(re.findall(r"^alert_relay_watchdog_pings_total\{result=\"(sent|error)\"\} (\S+)$", sys.stdin.read(), re.M)); print("sent=%d error=%d" % (float(d["sent"]), float(d["error"])))'
}

# alert-relay's Vikunja self-tests, delivery check pings and failed Vikunja deliveries since it
# started, as "selftest_ok=N selftest_failed=N success_sent=N fail_sent=N fail_error=N
# vikunja_failures=N" (127.0.0.1:9111; theOrg alert-relay/relay.py SELFTESTS, PINGS, FAILED):
# alert_relay_delivery_selftests_total by result; alert_relay_delivery_pings_total by kind,
# success or fail (its /fail), with result "sent" (the check's endpoint took it) and, for fail,
# "error" (the endpoint did not: a failure the check has not heard of); and
# alert_relay_delivery_failures_total{sink="vikunja"} (an alert the relay did not get into
# Vikunja: no token, no project, a failed task search or a refused write).
# The relay makes a series only when it first counts one, so a missing series reads 0. Counters of
# the running relay, so they start at 0 with the container.
relay_delivery() {
  curl -sf --max-time 10 http://127.0.0.1:9111/metrics \
    | python3 -c 'import re,sys; t=sys.stdin.read(); s=dict(re.findall(r"^alert_relay_delivery_selftests_total\{result=\"(ok|failed)\"\} (\S+)$", t, re.M)); p={k + "_" + r: v for k, r, v in re.findall(r"^alert_relay_delivery_pings_total\{kind=\"(success|fail)\",result=\"(sent|error)\"\} (\S+)$", t, re.M)}; f=dict(re.findall(r"^alert_relay_delivery_failures_total\{sink=\"(vikunja)\"\} (\S+)$", t, re.M)); print("selftest_ok=%d selftest_failed=%d success_sent=%d fail_sent=%d fail_error=%d vikunja_failures=%d" % tuple(float(d.get(k, 0)) for d, k in ((s, "ok"), (s, "failed"), (p, "success_sent"), (p, "fail_sent"), (p, "fail_error"), (f, "vikunja"))))'
}

# The default project's id: the first ALERT_PROJECTS entry (name=id, comma or space separated),
# which alert-relay's self-test reads and where it files an alert whose alert_repo label names no
# listed project (theOrg alert-relay/relay.py alert_projects, default_project; compose.yml sets no
# ALERT_PROJECT). Fails when that entry is not name=<project id>.
default_project_id() {
  local first
  first="$(printf '%s\n' "$ALERT_PROJECTS" | tr ',' ' ' | awk '{print $1}')"
  [[ "$first" =~ ^[A-Za-z0-9_.-]+=[1-9][0-9]*$ ]] || return 1
  printf '%s\n' "${first#*=}"
}

# alert_test_project <name>: "<name> <project id>" for the ALERT_PROJECTS entry <name> names,
# matched case-insensitively as alert-relay matches an alert_repo label's owner part, printed with
# the entry's own spelling. Fails, naming the entries, when it names none.
alert_test_project() {
  local want entry entries
  want="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')"
  read -ra entries <<< "$(printf '%s\n' "$ALERT_PROJECTS" | tr ',' ' ')"
  for entry in ${entries[@]+"${entries[@]}"}; do
    [[ "$entry" =~ ^[A-Za-z0-9_.-]+=[1-9][0-9]*$ ]] || continue
    if [ "$(printf '%s' "${entry%%=*}" | tr '[:upper:]' '[:lower:]')" = "$want" ]; then
      printf '%s %s\n' "${entry%%=*}" "${entry#*=}"
      return 0
    fi
  done
  echo "[ERROR] alert-test: ALERT_TEST_PROJECT '$1' is not in ALERT_PROJECTS ($ALERT_PROJECTS); name one of its entries, or unset it for the default" >&2
  return 1
}

# "on" when the running Alertmanager loaded the watchdog piece, else "off": its loaded
# configuration (/api/v2/status config.original) has the piece's receiver "watchdog" and a route
# to it (theOrg alertmanager-pieces/watchdog/), not only the base's "watchdog-off". The receiver's
# name, not its URL: Alertmanager shows every webhook URL there as <secret> (v0.27.0, read
# first-hand; theOrg scripts/check_alertmanager_email.sh says the same). That the URL reaches
# alert-relay's /watchdog is shown by the relay's sent pings (check_watchdog). Only the word is
# printed.
am_watchdog() {
  curl -sf --max-time 10 http://127.0.0.1:9093/api/v2/status \
    | python3 -c 'import json,re,sys; c=json.load(sys.stdin)["config"]["original"]; print("on" if re.search(r"^- name: watchdog$", c, re.M) and re.search(r"^ *- receiver: watchdog$", c, re.M) else "off")'
}

# Waits until "$@" prints a reading that the extended regex WANT ($1) matches whole, or the shared
# deadline TOKENED_DEADLINE passes; each reading still gets SCRAPE_GRACE_S of its own when an
# earlier one used up the shared wait. The last reading is in GOT.
wait_reading() {
  local want="$1" deadline
  shift
  deadline=$(( $(date +%s) + SCRAPE_GRACE_S ))
  [ "$deadline" -ge "$TOKENED_DEADLINE" ] || deadline="$TOKENED_DEADLINE"
  while :; do
    GOT="$("$@" 2>/dev/null)" || GOT=""
    [[ "$GOT" =~ ^($want)$ ]] && return 0
    [ "$(date +%s)" -lt "$deadline" ] || return 1
    sleep 5
  done
}

# wait_reading for service $1's reading: WANT ($2) and the reader "${@:3}". In a heal a holder
# (SPIFFE_HOLDERS) gets one reading and no wait. The last reading is in GOT.
holder_reading() {
  local svc="$1" want="$2"
  shift 2
  if is_heal && is_holder "$svc"; then
    GOT="$("$@" 2>/dev/null)" || GOT=""
    [[ "$GOT" =~ ^($want)$ ]]
  else
    wait_reading "$want" "$@"
  fi
}

# That alert-relay, when its container exists (it may not be deployed, and a replica has none), read
# its secrets, not only that it is healthy. The gateways' are check_gateway's, emporia-collector's
# check_emporia's and scrape-proxy's check_scrape_proxy's. alert_relay_secret_present (its own metrics,
# live) is 1 for the delivery check's ping URL, the Vikunja token (vikunja_token:
# ALERT_RELAY_VIKUNJA_KV in compose.yml) and the Loki query password (loki_password:
# ALERT_RELAY_LOKI_KV; without it the relay fetches no log lines), for its SMTP login with
# ALERT_EMAIL_TO set and for the Watchdog's ping URL with ALERT_WATCHDOG_PING set. relay_held sorts
# the reading (Python's sorted), so want is sorted the same way (C collation): vikunja_token comes
# after smtp_username. That the token reads project 170 (the ALERT_PROJECTS default) and the check
# took a ping is check_delivery's; that a logql query returns lines is alert-test's.
# It starts the one wait of VERIFY_WAIT_S (TOKENED_DEADLINE) that it shares with check_relay_login,
# check_emporia and check_scrape_proxy, whose first scrapes come within a minute (scrape_interval
# 60s); each has at least SCRAPE_GRACE_S. alert-relay is a holder (SPIFFE_HOLDERS): in a heal one
# reading, and a warning.
check_tokened() {
  local rc=0 names="delivery_ping_url loki_password vikunja_token" want
  if [ -n "$ALERT_EMAIL_TO" ]; then names="$names smtp_password smtp_username"; fi
  if [ -n "$ALERT_WATCHDOG_PING" ]; then names="$names watchdog_ping_url"; fi
  # shellcheck disable=SC2086 # one word per secret
  want="$(printf '%s=1\n' $names | LC_ALL=C sort | tr '\n' ' ')"
  want="${want% }"
  TOKENED_DEADLINE=$(( $(date +%s) + VERIFY_WAIT_S ))
  if [ "$(service_state alert-relay)" != missing ]; then
    # shellcheck disable=SC2086 # one word per secret
    if holder_reading alert-relay "$want" relay_held $names; then
      info "alert-relay: alert_relay_secret_present $GOT"
    else
      service_failed alert-relay "alert_relay_secret_present reads '${GOT:-nothing}', not $want" || rc=1
    fi
  fi
  return "$rc"
}

# That alert-relay, when its container exists (a replica has none), holds an OpenBao login it got by
# its SPIFFE identity whose lease has not ended (relay_login). It keeps every secret it read, so
# check_tokened alone would pass after the login is gone; its /healthz (the healthcheck) turns 503
# only 15 minutes after that. A container from before asyla #1849 reads mode=wrapped. With the same
# wait as check_tokened, and in a heal one reading and a warning, as check_scrape_proxy.
check_relay_login() {
  local want="openbao_login=1 mode=spiffe"
  if [ "$(service_state alert-relay)" = missing ]; then return 0; fi
  if holder_reading alert-relay "$want" relay_login; then
    info "alert-relay: alert_relay_openbao_login_current $GOT (signed in by SPIFFE, its lease not ended)"
  else
    service_failed alert-relay "alert_relay_openbao_login_current reads '${GOT:-nothing}', not $want"
  fi
}

# That each holder's container (SPIFFE_HOLDERS) was made from the image compose.yml names. When
# start_holders could not recreate one, the old container still runs and passes every other check, and
# deploy_role.py would then take the running image off d05's list. The reference has the digest, so
# equal means the pin. Settings are not compared: a container from before the SPIFFE sign-in shows in
# check_relay_login, check_emporia and check_scrape_proxy (no SPIFFE login in that mode). In a heal a
# warning.
check_holder_images() {
  local svc want got rc=0
  if is_replica; then return 0; fi
  for svc in $SPIFFE_HOLDERS; do
    if [ "$(service_state "$svc")" = missing ]; then continue; fi   # do_verify says so
    want="$(service_image "$svc")" || want=""
    got="$(docker inspect -f '{{.Config.Image}}' "$svc-1" 2>/dev/null)" || got=""
    if [ -n "$want" ] && [ "$got" = "$want" ]; then
      info "$svc: runs the image compose.yml names, $want"
    elif is_heal; then
      warn "$svc: runs the image '${got:-unknown}', not compose.yml's '${want:-unknown}' (a heal does not fail for it)"
    else
      echo "[ERROR] $svc: runs the image '${got:-unknown}', not compose.yml's '${want:-unknown}': up did not recreate it (its [WARN] says why)" >&2
      rc=1
    fi
  done
  return "$rc"
}

# That emporia-collector, when its container exists (a replica has none), signed in to OpenBao by its
# SPIFFE identity, has no OpenBao failure and has the channel names (emporia_held). do_verify runs it
# last, so a collector that waits for its login keeps no other reading waiting; it has what is left
# of check_tokened's VERIFY_WAIT_S, and at least SCRAPE_GRACE_S. In a heal one reading, and a warning.
check_emporia() {
  local want="openbao_login=1, openbao_failure=0 and channel_info 1 or more"
  if [ "$(service_state emporia-collector)" = missing ]; then return 0; fi
  if is_heal; then
    GOT="$(emporia_held 2>/dev/null)" || GOT=""
    if [[ ! "$GOT" =~ ^($EMPORIA_WANT)$ ]]; then
      warn "emporia-collector: trends scraped after it started reads '${GOT:-nothing}', not (yet) $want (a heal does not fail for it)"
      return 0
    fi
  elif ! wait_reading "$EMPORIA_WANT" emporia_held; then
    echo "[ERROR] emporia-collector: trends scraped after it started reads '${GOT:-nothing}', not $want" >&2
    return 1
  fi
  info "emporia-collector: trends $GOT, scraped after it started (signed in by SPIFFE, OpenBao read, Emporia login, channels)"
}

# That scrape-proxy, when its container exists (a replica has none), signed in to OpenBao by its SPIFFE
# identity and that Home Assistant takes the token it read there (scrape_proxy_held). Last, with the
# same wait, and in a heal one reading and a warning, as check_emporia.
check_scrape_proxy() {
  local want="openbao_login=1 home_assistant_up=1"
  if [ "$(service_state scrape-proxy)" = missing ]; then return 0; fi
  if is_heal; then
    GOT="$(scrape_proxy_held 2>/dev/null)" || GOT=""
    if [ "$GOT" != "$want" ]; then
      warn "scrape-proxy: scraped after it started reads '${GOT:-nothing}', not (yet) $want (a heal does not fail for it)"
      return 0
    fi
  elif ! wait_reading "$want" scrape_proxy_held; then
    echo "[ERROR] scrape-proxy: scraped after it started reads '${GOT:-nothing}', not $want" >&2
    return 1
  fi
  info "scrape-proxy: $GOT, scraped after it started (signed in by SPIFFE, OpenBao read, Home Assistant took the token)"
}

# The Watchdog's dead-man ping (theOrg DEPLOY.md, "Watching the watcher"), where alert-relay runs
# and ALERT_WATCHDOG_PING is on: the running Alertmanager loaded the watchdog piece, and the
# running relay has sent at least one ping the check's endpoint took. A healthchecks.io check that
# never got a ping stays "new" and never alerts, so that first ping is what arms it. It may come up
# to WATCHDOG_WAIT_S after the later start of alertmanager-1 and alert-relay-1; a verify run later
# reads once, and so does a heal, for which no ping is only a warning (alert-relay is a holder,
# SPIFFE_HOLDERS; the watchdog piece is Alertmanager's and fails a heal too). check_tokened has
# already said whether the relay holds the URL.
check_watchdog() {
  local since deadline got
  [ "$(service_state alert-relay)" != missing ] || return 0
  if [ -z "$ALERT_WATCHDOG_PING" ]; then
    info "watchdog ping: off (ALERT_WATCHDOG_PING empty)"
    return 0
  fi
  got="$(am_watchdog 2>/dev/null)" || got=""
  if [ "$got" != on ]; then
    echo "[ERROR] alertmanager: watchdog piece reads '${got:-nothing}', not on (alertmanager-1's log line 'pieces on:' says why)" >&2
    return 1
  fi
  info "alertmanager: watchdog piece on (receiver watchdog loaded: the Watchdog goes to alert-relay's /watchdog)"
  since="$(started_at alertmanager-1 alert-relay-1)" || {
    service_failed alert-relay "no start time for alertmanager-1 and alert-relay-1"
    return
  }
  deadline=$(( ${since%.*} + WATCHDOG_WAIT_S ))
  while :; do
    got="$(relay_watchdog_pings 2>/dev/null)" || got=""
    if [[ "$got" =~ ^sent=[1-9][0-9]*\ error=[0-9]+$ ]]; then
      info "alert-relay: Watchdog pings since it started: $got (sent: the check's endpoint answered 2xx)"
      return 0
    fi
    if { is_heal && is_holder alert-relay; } || [ "$(date +%s)" -ge "$deadline" ]; then break; fi
    sleep 5
  done
  service_failed alert-relay "Watchdog pings since it started read '${got:-nothing}', not sent 1 or more within ${WATCHDOG_WAIT_S}s of the later start of alertmanager-1 and alert-relay-1"
}

# The delivery check's ping (theOrg DEPLOY.md, "Watching the watcher"), where alert-relay runs:
# since the running relay started, its Vikunja self-test passed (its Vikunja token read the
# default project, the first ALERT_PROJECTS entry (170), and Vikunja answered 200: a read, not a
# write; theOrg alert-relay/relay.py delivery_selftest) and the delivery check's endpoint took a
# success ping, with no failed self-test, no ping to the check's /fail (sent or errored) and no
# failed delivery to Vikunja (vikunja_failures: no token, no project, a failed task search or a
# refused write). That a delivery files a task is shown by alert-test (do_alert_test). The relay
# runs the self-test as it starts when it holds the check's URL (check_tokened has said whether it
# does), then daily, and a passing one pings success. A healthchecks.io check that never got a ping stays "new" and never
# alerts, so that first ping arms it. It may come up to DELIVERY_WAIT_S after alert-relay-1
# started; a verify run later reads once, and so does a heal, for which any of this is only a
# warning (alert-relay is a holder, SPIFFE_HOLDERS). A failure of any of those is counted for good,
# so it fails at once.
# The counters cover the relay's whole life: once one failure is counted, every later standalone
# verify fails until alert-relay is recreated. Since it signs in by its SPIFFE identity (asyla
# #1849) a deploy recreates it only when its pin or settings change: no new wrapped token does.
check_delivery() {
  local since deadline got
  [ "$(service_state alert-relay)" != missing ] || return 0
  since="$(started_at alert-relay-1)" || {
    service_failed alert-relay "no start time for alert-relay-1"
    return
  }
  deadline=$(( ${since%.*} + DELIVERY_WAIT_S ))
  while :; do
    got="$(relay_delivery 2>/dev/null)" || got=""
    if [[ "$got" =~ ^selftest_ok=[1-9][0-9]*\ selftest_failed=0\ success_sent=[1-9][0-9]*\ fail_sent=0\ fail_error=0\ vikunja_failures=0$ ]]; then
      info "alert-relay: delivery since it started: $got (the self-test read the default project, $(default_project_id || echo "the first in ALERT_PROJECTS"), with its Vikunja token: a read only; no delivery to Vikunja failed; the delivery check's endpoint took a success ping)"
      return 0
    fi
    if [[ "$got" =~ selftest_failed=[1-9]|fail_sent=[1-9]|fail_error=[1-9]|vikunja_failures=[1-9] ]]; then
      service_failed alert-relay "delivery since it started reads '$got': a failed Vikunja self-test or a ping to the delivery check's /fail (sent or errored), or a failed delivery to Vikunja (alert-relay-1's log says why: 'delivery self-test', 'delivery ping', 'vikunja alert delivery failed', 'vikunja task search failed', 'could not deliver'). The counters last as long as the container: a new alert-relay-1 clears them once the cause is fixed"
      return
    fi
    if { is_heal && is_holder alert-relay; } || [ "$(date +%s)" -ge "$deadline" ]; then break; fi
    sleep 5
  done
  service_failed alert-relay "delivery since it started reads '${got:-nothing}', not selftest_ok and success_sent 1 or more within ${DELIVERY_WAIT_S}s of alert-relay-1's start (alert-relay-1's log says why: 'delivery ping: off', 'delivery self-test', 'delivery ping')"
}

# The lines Vector's container-log pipeline put in Loki in the last $1 seconds (theOrg
# vector-docker-logs.toml labels every one forwarder="vector-observability"), asked from inside
# loki-1: its own wget (busybox) to 127.0.0.1:3100, the Loki the gateway Vector pushes through
# forwards to (a query needs no account there), as alert-test pushes its line. Not from vector-1:
# Loki is on observability-loki alone since asyla #1937, so loki:3100 cannot be reached from
# observability-net. Prints the count, 0 for none.
vector_lines() {
  local q
  [[ "${1:-}" =~ ^[1-9][0-9]*$ ]] || return 1
  q="$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote("sum(count_over_time({forwarder=\"vector-observability\"}[%ss]))" % sys.argv[1], safe=""))' "$1")" || return
  docker exec loki-1 wget -q -O- "http://127.0.0.1:3100/loki/api/v1/query?query=$q" < /dev/null \
    | python3 -c 'import json,sys; r=json.load(sys.stdin)["data"]["result"]; print(int(float(r[0]["value"][1])) if r else 0)'
}

# Waits up to VERIFY_WAIT_S for a line from Vector. Vector reads the stack's containers from the
# moment it starts, so a quiet stack could leave nothing; but Loki logs every query at info
# (caller=metrics.go; measured on grafana/loki:2.9.4, 2026-11-03, and theOrg's config sets no
# log_level), so this check's own first query gives Vector a line to ship.
# Only lines from after vector-1's start count (asyla #1844): right after vector-1 is recreated, the
# old Vector's lines would otherwise pass verify though the new one ships nothing (a 403 from
# docker-ro-proxy, say). The window starts at the first whole second after vector-1's
# .State.StartedAt (at least 1 s) and reaches back 10 minutes at most, so a Vector that has run
# for weeks is not asked for weeks of lines (Loki refuses a query longer than its
# max_query_length); with no start time it is the last 10 minutes, and the log says so.
check_vector_logs() {
  local deadline got="" since="" range window
  since="$(started_at vector-1 2>/dev/null)" || since=""
  deadline=$(( $(date +%s) + VERIFY_WAIT_S ))
  while :; do
    if [ -n "$since" ]; then
      range=$(( $(date +%s) - ${since%.*} - 1 ))
      [ "$range" -ge 1 ] || range=1
      if [ "$range" -gt 600 ]; then
        range=600
        window="in the last 10 minutes (vector-1 started before them)"
      else
        window="in the ${range} s since vector-1 started"
      fi
    else
      range=600
      window="in the last 10 minutes (no start time for vector-1, so lines from before its start count too)"
    fi
    got="$(vector_lines "$range" 2>/dev/null)" || got=""
    if [[ "$got" =~ ^[1-9][0-9]*$ ]]; then
      info "vector: $got lines in Loki from this stack's containers $window with forwarder=\"vector-observability\" (read inside loki-1 at 127.0.0.1:3100)"
      return 0
    fi
    if { is_heal && is_holder vector; } || [ "$(date +%s)" -ge "$deadline" ]; then break; fi
    sleep 5
  done
  service_failed vector "Loki holds '${got:-nothing}' lines with forwarder vector-observability $window, not 1 or more"
}

# vector-1's own lines that say it did not start Vector (theOrg vector-secretspec/spiffe-entrypoint.sh
# die, vector-entrypoint.sh refuse for LOKI_TLS and for a LOKI_PUSH_PASSWORD with `"`, `\` or a
# control character, at 5d0d4422): fixed text, with no value in it. Both are extended regular
# expressions (grep -E). vector-entrypoint.sh's lines about the Docker API are no refusal and must
# not match (asyla #2463).
VECTOR_SPIFFE_DIE="vector-spiffe: "
VECTOR_REFUSAL="vector-entrypoint: LOKI_(TLS|PUSH_PASSWORD)"
VECTOR_NEEDS="it needs d06's SPIRE agent (d06/apps/workload-identity-agent), d05's SPIRE server and OpenBao, its image id on d05's list (deploy_role.py), and the Loki account vector-observability on loki-gateway; its log has the reason"

# The last die or refusal line in vector-1's log since its start $1, cut to 300 characters; empty
# when there is none. Fails when the log cannot be read.
vector_bad_line() {
  local logs
  logs="$(docker logs --since "$1" vector-1 2>&1 < /dev/null)" || return 1
  grep -E "^(${VECTOR_SPIFFE_DIE}|${VECTOR_REFUSAL})" <<< "$logs" | tail -n 1 | cut -c 1-300 || true
}

# Fails unless vector-1 is running and healthy within VECTOR_SIGNIN_WAIT_S (one reading in a heal)
# and its log since its last start has no die or refusal line (asyla #1935, as communications.sh
# check_vector). Its health check reads Vector's own metrics, which serve only once SecretSpec has
# read the password and started Vector: so a SecretSpec that failed after the entrypoint ran it
# (OpenBao refused the login, the policy denies, no record), which prints neither line, fails here
# too, and not after check_vector_logs' wait. Of the log only the last die or refusal line is shown
# (fixed text, no value), cut to 300 characters; SecretSpec's own errors are not matched (its format
# is the upstream binary's, not theOrg's), so the message points at `docker logs vector-1`. A
# restart that then worked starts a new log window, so a healed vector-1 passes.
VECTOR_SIGNIN_WAIT_S="${OBSERVABILITY_VECTOR_SIGNIN_WAIT_S:-90}"
check_vector_signin() {
  local deadline state started bad
  deadline=$(( $(date +%s) + VECTOR_SIGNIN_WAIT_S ))
  while :; do
    state="$(service_state vector)"
    [ "$state" != "running healthy" ] || break
    if { is_heal && is_holder vector; } || [ "$(date +%s)" -ge "$deadline" ]; then
      started="$(docker inspect -f '{{.State.StartedAt}}' vector-1 < /dev/null 2>/dev/null)" || started=""
      bad=""
      if [ -n "$started" ]; then bad="$(vector_bad_line "$started" 2>/dev/null)" || bad=""; fi
      service_failed vector "vector-1 is '$state', not running and healthy${bad:+; its log since this start has: $bad}; $VECTOR_NEEDS (docker logs vector-1)"
      return
    fi
    sleep 5
  done
  started="$(docker inspect -f '{{.State.StartedAt}}' vector-1 < /dev/null 2>/dev/null)" || started=""
  if [ -z "$started" ]; then
    service_failed vector "no start time for vector-1, so its log could not be read"
    return
  fi
  bad="$(vector_bad_line "$started")" || {
    service_failed vector "docker logs of vector-1 failed"
    return
  }
  if [ -n "$bad" ]; then
    service_failed vector "its log since this start has: $bad; $VECTOR_NEEDS"
    return
  fi
  info "vector: running and healthy; no sign-in failure or refusal in vector-1's log since $started"
}

# The state of vector-1's loki sink, from Vector's own metrics on :9598 read with vector-1's wget:
# "ok N" (N answers 204, none 401 or 403, no error), "none" (no answer yet) or "bad WHAT". Vector
# 0.56's loki sink drops a batch the gateway answers 401 and does not retry it (theOrg DEPLOY.md,
# "Vector by SPIFFE"), so these counters are the only sign of lost lines. Fails when the metrics
# cannot be read.
vector_sink_state() {
  local m
  m="$(docker exec vector-1 wget -q -O- -T 10 -t 1 http://127.0.0.1:9598/metrics < /dev/null)" || return 1
  python3 -c '
import re, sys
ok = denied = errors = 0.0
for line in sys.stdin:
    m = re.match(r"(vector_component_errors_total|vector_http_client_responses_total)\{([^}]*)\} (\S+)", line)
    if not m:
        continue
    labels = dict(re.findall(r"(\w+)=\"([^\"]*)\"", m[2]))
    if labels.get("component_id") != "loki":
        continue
    v = float(m[3])
    if m[1] == "vector_component_errors_total":
        errors += v
    elif labels.get("status") in ("401", "403"):
        denied += v
    elif labels.get("status") == "204":
        ok += v
if errors or denied:
    print("bad %d errors (vector_component_errors_total) and %d answers 401 or 403" % (errors, denied))
elif ok:
    print("ok %d" % ok)
else:
    print("none")' <<< "$m"
}

# Fails when vector-1's loki sink has an error or a 401 or 403 since Vector started; passes on 204s.
# A Vector just started may have sent nothing yet: it waits up to VECTOR_SINK_WAIT_S for an answer
# (one reading in a heal), then only warns. Runs after check_vector_logs, by which time the lines
# Loki holds have had their 204.
VECTOR_SINK_WAIT_S="${OBSERVABILITY_VECTOR_SINK_WAIT_S:-30}"
check_vector_sink() {
  local deadline got
  deadline=$(( $(date +%s) + VECTOR_SINK_WAIT_S ))
  while :; do
    got="$(vector_sink_state 2>/dev/null)" || got=""
    case "$got" in
      "ok "*)
        info "vector: loki sink has ${got#ok } answers 204 from the gateway, none 401 or 403, no error (vector-1's metrics on :9598)"
        return 0 ;;
      "bad "*)
        service_failed vector "loki sink has ${got#bad } since Vector started: lines were dropped; $VECTOR_NEEDS"
        return ;;
    esac
    if { is_heal && is_holder vector; } || [ "$(date +%s)" -ge "$deadline" ]; then break; fi
    sleep 5
  done
  if [ -z "$got" ]; then
    service_failed vector "its metrics on 127.0.0.1:9598 could not be read from inside vector-1 (Vector serves them only once SecretSpec has started it); $VECTOR_NEEDS"
    return
  fi
  warn "vector: its loki sink has no answer yet (vector-1's metrics on :9598); verify again in a minute"
}

# The HTTP status gateway $1 answers for method $2 on path $3 with no account, asked from inside
# observability-net, which every gateway joins: vector-1's own wget (GNU wget: Dockerfile.vector
# installs Debian's into timberio/vector:0.56.0-debian, which has no busybox; GNU Wget 1.25.0
# there lists --method and --body-data, checked 2026-11-22) to <gateway>:3100 (Caddy proxies to
# the same port by the gateway's edge alias). A method other than GET (POST, PUT) is sent with
# --method and an empty body. -S prints each
# response's status line; the last one is the answer. Empty when nothing answered. wget exits
# non-zero on a 401, so its status is not the pipeline's.
gateway_status() {
  local gw="$1" method="$2" p="$3" how=()
  [ "$method" = GET ] || how=(--method="$method" --body-data=)
  { docker exec vector-1 wget -S -O /dev/null -T 10 -t 1 ${how[@]+"${how[@]}"} "http://$gw:3100$p" < /dev/null 2>&1 || true; } \
    | awk '$1 ~ /^HTTP\// {code = $2} END {print code}'
}

# Says that service $1 failed a check ($2: how): an [ERROR] and exit 1, but for a holder in a heal a
# [WARN] and exit 0 (SPIFFE_HOLDERS).
service_failed() {
  if is_heal && is_holder "$1"; then warn "$1: $2 (a heal does not fail for it)"; return 0; fi
  echo "[ERROR] $1: $2" >&2
  return 1
}

# One gateway's anonymous answers: $1 the gateway, $2 what /ready must answer (and a holder's
# /healthz, see check_gateway), $3 the method and $4 the path a caller with no account must get 401 on.
check_one_gateway() {
  local gw="$1" ready="$2" method="$3" p="$4" rc=0 got path paths=(/ready)
  if is_holder "$gw"; then paths+=(/healthz); fi
  for path in "${paths[@]}"; do
    got="$(gateway_status "$gw" GET "$path")"
    if [ "$got" = "$ready" ]; then
      info "$gw: $path $got with no account (from vector-1 at $gw:3100)"
    else
      service_failed "$gw" "$path answers '${got:-nothing}', not $ready (from vector-1 at $gw:3100)" || rc=1
    fi
  done
  got="$(gateway_status "$gw" "$method" "$p")"
  if [ "$got" = 401 ]; then
    info "$gw: $method $p with no account 401"
  else
    service_failed "$gw" "$method $p with no account answers '${got:-nothing}', not 401 (from vector-1)" || rc=1
  fi
  return "$rc"
}

# The three gateways, each where its container exists: /ready answers 200 with no account (it is
# forwarded to the upstream's readiness), and an anonymous request on its one admitted route 401,
# so the gateway is up and refuses a caller with no account (theOrg loki-gateway/gateway.go: the
# account check comes before the upstream). loki-gateway: a query (GET /loki/api/v1/labels);
# prometheus-write-gateway: a write (POST /api/v1/write); pushgateway-gateway: a push
# (PUT /metrics/job/verify). prometheus-write-gateway's /ready is prometheus-ingest's /-/ready.
# Each gateway is a holder (SPIFFE_HOLDERS; asyla #1835, #1848), so its /healthz must answer 200 too.
# Only a gateway that signs in by its SPIFFE identity has that path (theOrg loki-gateway/main.go at
# 40afd21; with a wrapped token it is 404), and it is 503 from 15 minutes after the lease of its last
# login ended (spiffe.go). So 200 proves how it signs in, and that its login is not older than that.
# In a heal whatever fails for a holder is a warning; what fails for a gateway that is not one (after
# a back-out) fails the heal.
# That each Loki account gets in with its own password, for its own scope only,
# and a pushed line reads back is theOrg's `loki_clients.py verify`, which loki_accounts.py verify
# runs through https://loki.asyla.org from the workstation (README.md); for remote writes,
# loki_accounts.py verify --registry prometheus-write (a 204 for an empty and a one-sample write).
check_gateway() {
  local rc=0
  if [ "$(service_state loki-gateway)" != missing ]; then
    check_one_gateway loki-gateway 200 GET /loki/api/v1/labels || rc=1
  fi
  if [ "$(service_state prometheus-write-gateway)" != missing ]; then
    check_one_gateway prometheus-write-gateway 200 POST /api/v1/write || rc=1
  fi
  if [ "$(service_state pushgateway-gateway)" != missing ]; then
    check_one_gateway pushgateway-gateway 200 PUT /metrics/job/verify || rc=1
  fi
  return "$rc"
}

# What runs: the services, Prometheus and its Alertmanager, prometheus-ingest on ingest,
# docker-state-exporter, the trends retention, the blackbox self-probes, every operations
# Prometheus target up (ingest-federate too; OTHER_STACK_JOBS only present), theOrg's rules
# loaded (check_theorg_rules), Vector's sign-in (check_vector_signin), its container logs in Loki
# and its loki sink's answers (check_vector_logs, check_vector_sink; not on a replica: no
# Vector), the secrets read from OpenBao (check_tokened) and alert-relay's SPIFFE login
# (check_relay_login), each gateway's open /ready and its
# refusal of a request with no account, and each holder gateway's /healthz (check_gateway), the
# Watchdog's ping (check_watchdog), alert-relay's Vikunja self-test and delivery ping
# (check_delivery), each holder's image (check_holder_images) and what it read with its login
# (check_emporia, check_scrape_proxy). In a heal (OBSERVABILITY_HEAL=1) a holder that does not work is
# only a warning (SPIFFE_HOLDERS). The pieces that are off (compose.yml's header) have nothing to check.
do_verify() {
  local rc=0 svc state n body off good=""
  if [[ "${OBSERVABILITY_REVISION:-}" =~ ^[0-9a-f]{40}$ ]]; then
    info "theOrg observability revision $OBSERVABILITY_REVISION (images :$OBSERVABILITY_TAG; recorded at deploy from their provenance)"
  else
    info "theOrg observability images :$OBSERVABILITY_TAG (revision not given: deploy_role.py reads it from their provenance and passes OBSERVABILITY_REVISION)"
  fi
  off="$(not_deployed)"
  if [ -n "$off" ]; then warn "not deployed (no container, no wrapped token): $off"; fi
  wait_ready || true
  for svc in $(expected_services); do
    state="$(service_state "$svc")"
    case "$state" in
      "running healthy"|"running none") good="$good $svc" ;;
      *)
        if is_heal && is_holder "$svc"; then
          warn "$svc: $state (a heal does not fail for it)"
        else
          echo "[ERROR] $svc: $state" >&2; rc=1
        fi
        ;;
    esac
  done
  if [ "$rc" -eq 0 ]; then info "services running and healthy:$good"; fi

  if curl -sf -o /dev/null --max-time 10 http://127.0.0.1:9090/-/healthy; then
    info "prometheus /-/healthy OK"
  else
    echo "[ERROR] prometheus 127.0.0.1:9090/-/healthy failed" >&2; rc=1
  fi
  # prometheus-ingest has no port and answers on ingest alone. That prometheus-1 reaches it is the
  # ingest-federate target's health (STACK_JOBS, check_stack_targets), read by Prometheus's own
  # resolver. Not a busybox wget from prometheus-1: on d06's internal ingest network its lookup
  # answered "bad address" while the federate target was up (2026-11-23).
  n="$(curl -sf --max-time 10 http://127.0.0.1:9090/api/v1/alertmanagers \
    | python3 -c 'import json,sys; print(len(json.load(sys.stdin)["data"]["activeAlertmanagers"]))' 2>/dev/null)" || n=""
  if [ "$n" = "1" ]; then
    info "prometheus has 1 active Alertmanager"
  else
    echo "[ERROR] prometheus active Alertmanagers: ${n:-unknown}, not 1" >&2; rc=1
  fi
  if curl -sf --max-time 10 http://127.0.0.1:9099/metrics | grep -q '^docker_container_running'; then
    info "docker-state-exporter: docker_container_running present on 127.0.0.1:9099"
  else
    echo "[ERROR] docker_container_running absent on 127.0.0.1:9099/metrics" >&2; rc=1
  fi
  body="$(curl -sf --max-time 10 http://127.0.0.1:9107/api/v1/status/runtimeinfo \
    | python3 -c 'import json,sys; print(json.load(sys.stdin)["data"]["storageRetention"])' 2>/dev/null)" || body=""
  if [[ "$body" =~ ^[0-9.]+[KMGTPE]?i?B$ ]]; then
    info "prometheus-trends storageRetention $body (a size alone)"
  else
    echo "[ERROR] prometheus-trends storageRetention is '${body:-unknown}', not a size alone" >&2; rc=1
  fi

  check_self_probes || rc=1
  check_stack_targets || rc=1
  check_theorg_rules || rc=1
  # A vector-1 whose sign-in failed ships nothing: no wait for its lines then.
  if ! is_replica; then
    if check_vector_signin; then
      check_vector_logs || rc=1
      check_vector_sink || rc=1
    else
      rc=1
    fi
  fi
  check_tokened || rc=1
  check_relay_login || rc=1
  check_gateway || rc=1
  check_watchdog || rc=1
  check_delivery || rc=1
  check_holder_images || rc=1
  check_emporia || rc=1
  check_scrape_proxy || rc=1

  if [ "$rc" -eq 0 ]; then info "verify OK"; else echo "[ERROR] verify failed" >&2; fi
  return "$rc"
}

do_status() {
  run_compose ps -a --format 'table {{.Name}}\t{{.Status}}'
}

# Alertmanager's fingerprint for alert-test run $1's alert (127.0.0.1:9093/api/v2/alerts, filtered
# on its alertname and test_run label); alert-relay's opened and closed lines carry it. Empty when
# Alertmanager does not list it.
alert_test_fingerprint() {
  curl -sf --max-time 10 -G \
    --data-urlencode 'filter=alertname="AsylaAlertRelayTest"' \
    --data-urlencode "filter=test_run=\"$1\"" \
    http://127.0.0.1:9093/api/v2/alerts \
    | python3 -c 'import json,sys; a=json.load(sys.stdin); print(a[0]["fingerprint"] if a else "")'
}

# alert-relay's logql queries since it started, as "lines=N empty=N error=N unconfigured=N"
# (alert_relay_logql_queries_total by result on 127.0.0.1:9111; theOrg alert-relay/relay.py
# log_section): lines, the query returned lines and the task carries them; empty, none matched;
# error, Loki refused or did not answer; unconfigured, no LOKI_QUERY_URL or no password. A series
# the relay has not counted yet reads 0.
relay_logql() {
  curl -sf --max-time 10 http://127.0.0.1:9111/metrics \
    | python3 -c 'import re,sys; d=dict(re.findall(r"^alert_relay_logql_queries_total\{result=\"(\w+)\"\} (\S+)$", sys.stdin.read(), re.M)); print(" ".join("%s=%d" % (k, float(d.get(k, 0))) for k in ("lines", "empty", "error", "unconfigured")))'
}

# relay_task <since> <opened|closed> <fingerprint> [task id]: "<task id> <project id>" from the
# first `alert-relay <opened|closed> task <id> in project <pid> (<fingerprint>)` line alert-relay-1
# logged (stdout or stderr) since <since> (theOrg alert-relay/relay.py _to_vikunja), for that task
# id when one is given; nothing when there is none yet. The lost-resolve reconcile's
# `alert-relay reconcile: closed task` line does not match. grep without -q: -q would SIGPIPE
# docker logs.
relay_task() {
  docker logs --since "$1" alert-relay-1 2>&1 \
    | grep -E "alert-relay $2 task ${4:-[0-9]+} in project [0-9]+ " | grep -F "($3)" \
    | sed -n '1s/.*alert-relay [a-z]* task \([0-9][0-9]*\) in project \([0-9][0-9]*\) .*/\1 \2/p'
}

# wait_relay_task <seconds> <relay_task arguments ...>: waits up to <seconds> for relay_task to
# print, and prints that.
wait_relay_task() {
  local deadline got
  deadline=$(( $(date +%s) + $1 ))
  shift
  while :; do
    got="$(relay_task "$@" 2>/dev/null)" || got=""
    if [ -n "$got" ]; then
      printf '%s\n' "$got"
      return 0
    fi
    [ "$(date +%s)" -lt "$deadline" ] || return 1
    sleep 10
  done
}

# alert-test (theOrg piece 6, alert-relay on d06): proves that an alert from this host's
# Alertmanager lands as a Vikunja task in the default project (default_project_id: 170) with its
# log lines, and that its resolve closes the task again, read from alert-relay-1's own log lines
# and metrics, so no token leaves the relay. With ALERT_TEST_PROJECT=<name> in the environment
# (switches take no arguments), the alert carries alert_repo="<name>/observability" and the task
# must land in that ALERT_PROJECTS entry's project instead (alert_test_project; a name not listed
# is refused): theOrg=169 proves the relay's routing and its write there. Unset, the alert has no
# alert_repo label. Modelled on theOrg scripts/alert_routing_selftest.sh, one project per run: it
# pushes one line under
# {job="asyla-alert-test"} into Loki through loki-1's own wget to 127.0.0.1:3100, and the alert's
# logql annotation selects it; the relay's logql query must return lines
# (alert_relay_logql_queries_total{result="lines"} rises: relay_logql), so the task carries them.
# One alert, severity info, so it takes the base route to alert-relay and not the email piece's
# route (critical only): no email. Its own test_run label keeps it off an earlier run's open task, and its own name label
# makes it a group of its own (group_by [alertname, name]) instead of waiting out an earlier
# group's group_interval. Alertmanager sends it after group_wait (30 s); it ends 3 minutes after
# it starts and the resolve goes at the group's next group_interval (5 m), so a run takes about
# 6 minutes (theOrg alertmanager.yml). Only the relay's own close counts: a close by its
# lost-resolve reconcile means the resolve's delivery failed. Any `::error::` or `task search
# failed` the relay logs during the run, an unrelated alert's included, fails it.
do_alert_test() {
  local pid run now started ends deadline fp="" opened="" task got_pid errors rc=0 body logql_before logql_after
  local target where label_args=()
  if is_replica; then
    echo "[ERROR] alert-test runs on $SERVING_HOST only (this is $(hostname -s))" >&2
    return 1
  fi
  case "$(service_state alert-relay)" in
    running\ *) ;;
    *)
      echo "[ERROR] alert-test: alert-relay-1 is not running ($(service_state alert-relay)); deploy it first (README.md, Deploy)" >&2
      return 1
      ;;
  esac
  if [ -n "${ALERT_TEST_PROJECT:-}" ]; then
    target="$(alert_test_project "$ALERT_TEST_PROJECT")" || return 1
    pid="${target#* }"
    label_args=("alert_repo=\"${target%% *}/observability\"")
    where="project $pid (${target%% *}, ALERT_TEST_PROJECT)"
  else
    pid="$(default_project_id)" || {
      echo "[ERROR] alert-test: ALERT_PROJECTS ('$ALERT_PROJECTS') does not start with name=<project id>" >&2
      return 1
    }
    where="the default project $pid (the first in ALERT_PROJECTS)"
  fi
  run="$(date -u +%Y%m%dT%H%M%SZ)-$RANDOM"
  now=$(date +%s)
  started="$(date -u -d "@$now" +%Y-%m-%dT%H:%M:%SZ)"
  ends="$(date -u -d "@$((now + 180))" +%Y-%m-%dT%H:%M:%SZ)"
  logql_before="$(relay_logql 2>/dev/null)" || logql_before=""
  if [[ ! "$logql_before" =~ ^lines=[0-9]+\  ]]; then
    echo "[ERROR] alert-test: alert-relay's metrics on 127.0.0.1:9111 did not answer (read '${logql_before:-nothing}')" >&2
    return 1
  fi
  # The run id is [0-9A-Z-] only, so it needs no JSON or LogQL escaping.
  body="{\"streams\":[{\"stream\":{\"job\":\"asyla-alert-test\"},\"values\":[[\"${now}000000000\",\"alert relay test $run from $SERVING_HOST\"]]}]}"
  if ! docker exec loki-1 wget -q -O- --header 'Content-Type: application/json' --post-data "$body" \
      http://127.0.0.1:3100/loki/api/v1/push >/dev/null 2>&1; then
    echo "[ERROR] alert-test: loki-1 did not take the test line (a push to 127.0.0.1:3100 from inside it)" >&2
    return 1
  fi
  info "alert-test $run: pushed a line under {job=\"asyla-alert-test\"} into Loki; relay logql queries before: $logql_before"
  # amtool takes a value holding '"' quoted, with its inner quotes escaped; every value is quoted.
  if ! docker exec alertmanager-1 amtool alert add --alertmanager.url=http://127.0.0.1:9093 \
      --start="$started" --end="$ends" \
      alertname=AsylaAlertRelayTest severity=info "test_run=\"$run\"" "name=\"alert-test-$run\"" \
      ${label_args[@]+"${label_args[@]}"} \
      "--annotation=summary=\"Alert relay test $run from $SERVING_HOST: a task in Vikunja project $pid with its log line, closed on the resolve\"" \
      "--annotation=logql=\"{job=\\\"asyla-alert-test\\\"} |= \\\"$run\\\"\""; then
    echo "[ERROR] alert-test: amtool did not add the alert to alertmanager-1" >&2
    return 1
  fi
  info "alert-test $run: added AsylaAlertRelayTest (severity info, a logql annotation${label_args[0]+, ${label_args[0]}}) to alertmanager-1 for $where, ending $ends"

  deadline=$(( $(date +%s) + 30 ))
  while :; do
    fp="$(alert_test_fingerprint "$run" 2>/dev/null)" || fp=""
    if [[ "$fp" =~ ^[0-9a-f]+$ ]]; then break; fi
    if [ "$(date +%s)" -ge "$deadline" ]; then
      echo "[ERROR] alert-test $run: Alertmanager does not list the alert (read '${fp:-nothing}' from 127.0.0.1:9093/api/v2/alerts)" >&2
      return 1
    fi
    sleep 2
  done
  info "alert-test $run: fingerprint $fp; waiting up to 240s for alert-relay to open a task"

  if opened="$(wait_relay_task 240 "$started" opened "$fp")"; then
    task="${opened% *}"
    got_pid="${opened#* }"
    info "alert-test $run: alert-relay opened task $task in project $got_pid ($fp)"
    # The relay runs the logql query while it writes the task's description, before the task is
    # opened, so the counter has risen by the time the open is logged.
    logql_after="$(relay_logql 2>/dev/null)" || logql_after=""
    if python3 -c 'import sys; a, b = (dict(p.split("=") for p in s.split()) for s in sys.argv[1:3]); sys.exit(0 if int(b["lines"]) >= int(a["lines"]) + 1 else 1)' "$logql_before" "$logql_after" 2>/dev/null; then
      info "alert-test $run: task $task carries its log lines (relay logql queries: $logql_after)"
    else
      echo "[ERROR] alert-test $run: the relay's logql query returned no lines (relay logql queries before: $logql_before; after: ${logql_after:-nothing}; empty: Loki held no matching line; error: Loki refused or did not answer; unconfigured: no LOKI_QUERY_URL or no loki_password)" >&2
      rc=1
    fi
    if [ "$got_pid" != "$pid" ]; then
      echo "[ERROR] alert-test $run: task $task is in project $got_pid, not $where" >&2
      rc=1
    elif wait_relay_task 600 "$started" closed "$fp" "$task" >/dev/null; then
      info "alert-test $run: alert-relay closed task $task in project $pid on the resolve"
    else
      echo "[ERROR] alert-test $run: alert-relay logged no 'alert-relay closed task $task in project $pid ($fp)' within 600s of the open (its log says why: 'vikunja alert delivery failed', 'vikunja task search failed', 'could not deliver'; 'alert-relay reconcile: closed task' is a resolve that did not get through)" >&2
      rc=1
    fi
  else
    echo "[ERROR] alert-test $run: alert-relay logged no 'alert-relay opened task <id> in project <pid> ($fp)' within 240s (its log says why: 'vikunja alert delivery failed', 'vikunja task search failed', 'could not deliver')" >&2
    rc=1
  fi

  errors="$(docker logs --since "$started" alert-relay-1 2>&1 | grep -E '::error::|task search failed' || true)"
  if [ -n "$errors" ]; then
    echo "[ERROR] alert-test $run: alert-relay-1 logged an error during the run:" >&2
    printf '%s\n' "$errors" | sed -n '1,20p' >&2
    rc=1
  fi
  if [ "$rc" -eq 0 ]; then info "alert-test OK: task $task in Vikunja project $pid opened with its log lines and closed"; else echo "[ERROR] alert-test failed" >&2; fi
  return "$rc"
}

# --- switches -------------------------------------------------------------------------------------

run_cmd() {
  local cmd="$1"
  case "$cmd" in
    update)
      if declare -F run_detached_if_interactive >/dev/null; then
        run_detached_if_interactive update do_update
      else
        do_update
      fi
      ;;
    _update)
      do_update
      ;;
    pull)
      do_pull
      ;;
    images)
      do_images
      ;;
    digests)
      do_digests
      ;;
    up)
      do_up
      ;;
    down)
      run_compose down --remove-orphans
      ;;
    restart)
      # down removes the tokened containers too, and only their tokens bring them back: on the
      # serving host a restart needs every one (a deploy; README.md). Images are made ready before
      # the stack goes down, so a missing token or image never leaves it down.
      if ! is_replica && [ -n "$(tokens_absent)" ]; then
        echo "[ERROR] restart takes down $VAULT_READERS, and no wrapped token is here for: $(tokens_absent). Deploy instead (README.md, Deploy)" >&2
        return 1
      fi
      # The networks first: a refused one stops restart while the old stack still runs.
      images_ready && holder_images_ready && ensure_networks && run_compose down --remove-orphans && do_up
      ;;
    verify)
      do_verify
      ;;
    alert-test)
      do_alert_test
      ;;
    status)
      do_status
      ;;
    *)
      return 2
      ;;
  esac
}

usage() {
  echo "Usage: $0 [switch ...]" >&2
  echo "  Switches can be combined, e.g. update restart verify" >&2
  echo "" >&2
  echo "  update   - Pull the images for OBSERVABILITY_TAG (screen if interactive); use up/restart to start" >&2
  echo "  pull     - Pull the images now (inline)" >&2
  echo "  images   - Pull every image (a newer latest too; a pinned one only when missing), then list" >&2
  echo "             them (build_host.py's replica guard; deploy_role.py's pull before it mints the" >&2
  echo "             wrapped tokens)" >&2
  echo "  digests  - Each image with the registry digest it was pulled by (no pull; deploy_role.py" >&2
  echo "             reads the theOrg revision from its provenance)" >&2
  echo "  image-id - image-id <service>, alone: the id of the image here that compose.yml names for it" >&2
  echo "             (no pull, no token; deploy_role.py lists it on d05 for the service's SPIFFE" >&2
  echo "             identity). Exit 1 for an unknown service or an absent image" >&2
  echo "  up       - Data directories, missing images (none pulled with a wrapped token here), then" >&2
  echo "             the stack; a tokened service (${VAULT_READERS:-none}) only with its token," >&2
  echo "             and last, not waited for, $SPIFFE_HOLDERS (a failure there is a warning)" >&2
  echo "             (replica: $REPLICA_SERVICES)" >&2
  echo "  down     - Stop and remove every container (the data stays; the tokened ones need a deploy)" >&2
  echo "  restart  - images ready, then down, then up; on $SERVING_HOST only with every wrapped token" >&2
  echo "  verify   - Services running and healthy, Prometheus and its one Alertmanager, the ingest" >&2
  echo "             Prometheus on ingest, docker-state-exporter, trends retention, the blackbox" >&2
  echo "             self-probes, every operations Prometheus target up (ingest-federate too; chat-api" >&2
  echo "             only present), theOrg's chat-api rule group loaded," >&2
  echo "             Vector's sign-in, its container logs in Loki and no 401 at its sink, the secrets read from OpenBao (with its SPIFFE" >&2
  echo "             identity, on the image compose.yml names, by each of $SPIFFE_HOLDERS), each" >&2
  echo "             gateway's /ready 200 and its 401 with no account, each holder gateway's /healthz" >&2
  echo "             200 (its login), alert-relay's current SPIFFE login, the Watchdog's healthchecks.io ping, and" >&2
  echo "             alert-relay's Vikunja self-test and delivery check ping. With OBSERVABILITY_HEAL=1" >&2
  echo "             in the environment, $SPIFFE_HOLDERS not working is a warning" >&2
  echo "  alert-test - On $SERVING_HOST: one test line into Loki and one info alert (no email) whose" >&2
  echo "             logql annotation selects it; passes when alert-relay opens a Vikunja task for" >&2
  echo "             it in the default project (the first in ALERT_PROJECTS: $ALERT_PROJECTS) with" >&2
  echo "             the line, and closes it on the resolve (about 6 minutes). With" >&2
  echo "             ALERT_TEST_PROJECT=<name> in the environment (an ALERT_PROJECTS name, e.g. theOrg)," >&2
  echo "             the alert carries alert_repo=\"<name>/observability\" and the task must land in" >&2
  echo "             that project instead; a name not listed is refused" >&2
  echo "  status   - Containers" >&2
  echo "  logs     - Follow logs (optionally for one service)" >&2
}

if [ $# -eq 0 ]; then
  usage
  exit 1
fi

if [ "$1" = "logs" ]; then
  run_compose logs -f "${@:2}"
  exit 0
fi

# Takes a service name, so it is not one of the switches that can be combined.
if [ "$1" = "image-id" ]; then
  do_image_id "${@:2}" || exit 1
  exit 0
fi

# A switch that fails exits with its status; an unknown one (2) shows the usage too.
for cmd in "$@"; do
  rc=0
  run_cmd "$cmd" || rc=$?
  if [ "$rc" -ne 0 ]; then
    if [ "$rc" -eq 2 ]; then usage; fi
    exit "$rc"
  fi
done
