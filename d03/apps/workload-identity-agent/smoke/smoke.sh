#!/bin/bash
# The smoke test after a deploy: does this host have its identity, and does it give identities to the right
# containers only? Run it on d05 and on every host with an agent, as a user who may use Docker:
#
#   smoke.sh [--server] [HOLDER...]
#
#   --server   also the server's half. On d05, and only there
#   HOLDER     the name of a running container that should have an identity, for example
#              observability-alert-relay-1. A container with its labels and its image asks in its place
#
# 0: every check passed. 1: at least one did not, and each says so. 2: wrong use.
# It changes nothing: it makes containers of its own, without a network, and removes them. It prints no
# secret, and asks for none: for X.509 identities, whose names it prints and whose keys stay in the container.
# It needs docker, curl and openssl. Right after a deploy, give the containers a minute first.
# shellcheck disable=SC2319  # `verdict $?` after a condition is what is meant
set -u -o pipefail

URL=https://spiffe.asyla.org
CA_URL="https://spiffe.asyla.org/host-certificates/v1/ca"
TD=spiffe://theorg.asyla.org
SOCKETS=/run/spire/agent/public
# The lab has other names.
SERVER=${SMOKE_SERVER:-workload-identity-spire-server-1}
ISSUER=${SMOKE_ISSUER:-workload-identity-hostid-issuer-1}
CONTROLLER=${SMOKE_CONTROLLER:-workload-identity-hostid-controller-1}
AGENT=${SMOKE_AGENT:-workload-identity-agent-spire-agent-1}
METRICS=${SMOKE_METRICS:-}   # otherwise where docker says that the issuer's are

server=no
[ "${1:-}" = --server ] && { server=yes; shift; }
case "${1:-}" in -*) sed -n '2,14s/^# \{0,1\}//p' "$0"; exit 2 ;; esac

failures=0
ok() { echo "ok      $*"; }
bad() { echo "FAILED  $*"; failures=$((failures + 1)); }
verdict() { if [ "$1" = 0 ]; then ok "$2"; else bad "$2${3:+: $3}"; fi; }
get() { curl --silent --show-error --max-time 15 "$@" 2>&1; }
inspect() { docker inspect -f "$1" "$2" 2>/dev/null; }

healthy() {   # healthy CONTAINER
  local state
  state=$(inspect '{{.State.Status}}, {{if .State.Health}}{{.State.Health.Status}}{{else}}no healthcheck{{end}}' "$1") || state="no such container"
  [ "$state" = "running, healthy" ]
  verdict $? "$1 is healthy" "$state"
}

# --- what everybody sees ------------------------------------------------------------------------
doc=$(get "$URL/.well-known/openid-configuration" | tr -d ' \n\t')
[[ $doc == *"\"issuer\":\"$URL\""* && $doc == *"\"jwks_uri\":\"$URL/keys\""* ]]
verdict $? "the discovery document names $URL" "${doc:0:200}"

keys=$(get "$URL/keys" | tr -d ' \n\t')
[[ $keys == '{"keys":[{'*'"kid":"'* ]]
verdict $? "the keys that OpenBao checks a login with" "${keys:0:200}"

bundle=$(get "$URL/bundle" | tr -d ' \n\t')
[[ $bundle == *'"use":"x509-svid"'* && $bundle == *'"use":"jwt-svid"'* ]]
verdict $? "the trust bundle that agents start from" "${bundle:0:200}"

ca=$(get "$CA_URL")
openssl x509 -noout -checkend 86400 <<<"$ca" >/dev/null 2>&1
verdict $? "the issuer of host certificates answers, and its CA is valid for another day" "${ca:0:200}"

wrong=""
for path in / /metrics /keys/ /bundle/x /live /.well-known/jwks.json /host-certificates /host-certificates/../metrics /host-certificates/metrics; do
  code=$(curl --silent --max-time 15 --path-as-is -o /dev/null -w '%{http_code}' "$URL$path")
  [ "$code" = 404 ] || wrong="$wrong $path:$code"
done
code=$(curl --silent --max-time 15 -X POST -o /dev/null -w '%{http_code}' "$URL/bundle")
[ "$code" = 404 ] || wrong="$wrong POST/bundle:$code"
[ -z "$wrong" ]
verdict $? "everything else is 404" "$wrong"

# --- this host ----------------------------------------------------------------------------------
healthy "$AGENT"   # which is: the host has attested, and the agent's socket answers
devid=$(inspect '{{range .Mounts}}{{if eq .Destination "/etc/spire/devid"}}{{.Source}}{{end}}{{end}}' "$AGENT")
cert=$(openssl x509 -noout -subject -enddate -in "$devid/devid.crt" 2>&1)
openssl x509 -noout -checkend 0 -in "$devid/devid.crt" >/dev/null 2>&1
verdict $? "this host's certificate is in date (${cert//$'\n'/, })"
host=$(sed -n 's/^subject=.*CN *= *\([a-z0-9-]*\)\.g[0-9]*$/\1/p' <<<"$cert")

image=$(inspect '{{.Config.Image}}' "$AGENT")
volume=$(inspect "{{range .Mounts}}{{if eq .Destination \"$SOCKETS\"}}{{.Name}}{{end}}{{end}}" "$AGENT")

ask() (   # ask IMAGE [DOCKER OPTION...]: what the agent tells a container like this
  of=$1; shift
  [ -n "$volume" ] || { echo "the agent has no socket volume"; return; }
  made=$(docker create --pull never --network none --cap-drop ALL --security-opt no-new-privileges:true --memory 64m --cpus 0.5 \
    --user 65534:65534 -v "$volume:$SOCKETS:ro" "$@" --entrypoint /spire-agent "$of" \
    api fetch x509 -socketPath "$SOCKETS/api.sock" -timeout 10s 2>&1) || { echo "docker: $made"; return; }
  trap 'docker rm -f "$made" >/dev/null 2>&1' EXIT
  trap 'exit 1' INT TERM
  # The client is one static program from the agent's image. The holder's image need not have it.
  docker cp "$AGENT:/opt/spire/bin/spire-agent" - | docker cp - "$made:/" >/dev/null 2>&1
  docker start -a "$made" 2>&1
)

# Both answers have to be the agent's own words: an agent that does not answer gives no identity either.
said=$(ask "$image")
[[ $said == *"no identity issued"* && $said != *"SPIFFE ID"* ]]
verdict $? "a container that nobody declared gets no identity" "${said:0:300}"

for holder in "$@"; do
  label() { inspect "{{index .Config.Labels \"com.docker.compose.$1\"}}" "$holder"; }
  if [ "$(inspect '{{.State.Running}}' "$holder")" != true ]; then
    bad "$holder is not a running container"
    continue
  fi
  want="$TD/$host/$(label project)/$(label service)"
  [ "$(inspect "{{range .Mounts}}{{if eq .Destination \"$SOCKETS\"}}{{.Name}}{{end}}{{end}}" "$holder")" = "$volume" ]
  verdict $? "$holder has the agent's socket"
  said=$(ask "$(inspect '{{.Config.Image}}' "$holder")" --label "com.docker.compose.project=$(label project)" \
    --label "com.docker.compose.service=$(label service)" --label "com.docker.compose.oneoff=$(label oneoff)")
  grep -Eq "^SPIFFE ID:[[:space:]]+$want\$" <<<"$said"
  verdict $? "a container like $holder gets $want" "${said:0:300}"
done

# --- d05 ----------------------------------------------------------------------------------------
if [ $server = yes ]; then
  healthy "$SERVER"
  healthy "$ISSUER"
  [ -n "$METRICS" ] || METRICS="http://$(docker port "$ISSUER" 9100/tcp 2>/dev/null | head -1 | sed 's/^0\.0\.0\.0:/127.0.0.1:/')/metrics"
  metrics=$(get "$METRICS")
  last=$(sed -n 's/^hostid_controller_last_success_seconds \([0-9]*\)$/\1/p' <<<"$metrics")
  age=$(($(date +%s) - ${last:-0}))
  [ "$(inspect '{{.State.Running}}' "$CONTROLLER")" = true ] && [ $age -lt 180 ]
  verdict $? "the controller had a good run in the last 3 minutes" "${last:+its last was $age s ago}"
  grep -qx 'hostid_controller_foreign_entries 0' <<<"$metrics"
  verdict $? "SPIRE has no entry that the controller did not make"
  grep -qx "hostid_controller_agent_attested{host=\"$host\"} 1" <<<"$metrics"
  verdict $? "the SPIRE server knows this host's agent as ${host:-?}"
elif inspect '{{.Id}}' "$SERVER" >/dev/null; then
  bad "the SPIRE server is on this host: use --server"
fi

[ $failures = 0 ] && echo "every check passed" && exit 0
echo "$failures FAILED" >&2
exit 1
