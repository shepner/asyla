#!/usr/bin/env bash
# The checks of asyla #1844 ("Done when") for the read-only Docker proxy on d06: docker-ro-proxy-1
# in front of docker-state-exporter-1, vector-1 and communications-vector-1 (compose.yml here and
# in ../communications; README.md, "Docker socket behind a read-only proxy"). Runs on d06, from
# the installed scripts or from the workstation over SSH, with no secret and no argument but these:
#
#   docker_ro_check.sh status [SINCE]   read-only: who mounts the socket, each reader's settings,
#                                       the docker-ro network, the exporter's series, Loki lines of
#                                       both stacks and the proxy's refusals since SINCE (Unix time;
#                                       default: when docker-ro-proxy-1 started). Exit 1 on a failure.
#   docker_ro_check.sh probe            a throwaway container on docker-ro with Vector's label asks
#                                       the proxy GET /containers/json (200), POST /containers/create
#                                       (405) and GET /containers/<id>/export (403), then is removed.
#   docker_ro_check.sh restart          docker restart docker-ro-proxy-1, then waits for it to be
#                                       healthy and for new Loki lines from both stacks from then on.
#
# From the workstation (bash -s reads the script from stdin, so every docker exec or run below
# takes </dev/null and never eats the rest of it):
#   ssh -i ~/.ssh/docker_rsa docker@d06 bash -s -- status < d06/apps/observability/docker_ro_check.sh
set -uo pipefail

PROXY="docker-ro-proxy-1"
NET="docker-ro"
READERS="docker-state-exporter-1 vector-1 communications-vector-1"
# The only containers that may mount the socket: the proxy, the SPIRE agent (its docker attestor;
# d06/apps/workload-identity-agent) and cadvisor-1 (the operator's choice on theOrg #1824 is pending).
SOCKET_HOLDERS="$PROXY workload-identity-agent-spire-agent-1 cadvisor-1"
SOCKET="/var/run/docker.sock"
WANT_HOST="tcp://docker-ro-proxy-1:2375"
PROM="http://127.0.0.1:9090"
# The forwarder label each stack's Vector puts on its lines (theOrg vector-docker-logs.toml,
# communications vector-http.toml).
FORWARDERS="vector-observability vector-communications"
WAIT_S="${DOCKER_RO_CHECK_WAIT_S:-600}"

FAILED=0
ok() { echo "[OK]   $*"; }
bad() { echo "[FAIL] $*"; FAILED=1; }
note() { echo "[INFO] $*"; }

# Running container names that mount the socket, one per line, sorted.
socket_holders() {
  local c
  for c in $(docker ps -q); do
    docker inspect -f '{{.Name}}{{range .Mounts}} {{.Source}}{{end}}' "$c" </dev/null
  done | awk -v s="$SOCKET" '{ for (i = 2; i <= NF; i++) if ($i == s) { sub("^/", "", $1); print $1; break } }' | sort
}

# One environment key of a container, by name: never the whole environment (it may hold secrets).
env_key() {
  docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$1" </dev/null | grep "^$2=" | head -1
}

prom_value() {  # prom_value QUERY: the first result's value, or nothing
  curl -s -G --max-time 10 --data-urlencode "query=$1" "$PROM/api/v1/query" \
    | python3 -c 'import json,sys; r=json.load(sys.stdin)["data"]["result"]; print(r[0]["value"][1] if r else "")' 2>/dev/null
}

# Lines in Loki with forwarder $1 since Unix time $2, asked from inside loki-1 (127.0.0.1:3100, with
# busybox wget; Loki is on observability-loki alone since asyla #1937), as observability.sh vector_lines does.
loki_lines() {
  local fwd="$1" since="$2" now range q
  now="$(date +%s)"; range=$(( now - since )); [ "$range" -ge 1 ] || range=1
  q="$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' \
        "sum(count_over_time({forwarder=\"$fwd\"}[${range}s]))")" || return 1
  docker exec loki-1 wget -q -O- "http://127.0.0.1:3100/loki/api/v1/query?query=$q" </dev/null \
    | python3 -c 'import json,sys; r=json.load(sys.stdin)["data"]["result"]; print(int(float(r[0]["value"][1])) if r else 0)'
}

proxy_started() {
  local t
  t="$(docker inspect -f '{{.State.StartedAt}}' "$PROXY" </dev/null 2>/dev/null)" || return 1
  date -d "$t" +%s
}

do_status() {
  local since="${1:-}" holders want c h net got n blocked
  # 1. Who mounts the socket.
  holders="$(socket_holders | tr '\n' ' ' | sed 's/ $//')"
  want="$(tr ' ' '\n' <<<"$SOCKET_HOLDERS" | sort | tr '\n' ' ' | sed 's/ $//')"
  if [ "$holders" = "$want" ]; then ok "socket mounted by exactly: $holders"
  else bad "socket mounted by: '$holders'; expected: '$want'"; fi

  # 2. The proxy, and no other container whose name contains its name (its filter is not anchored).
  h="$(docker inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "$PROXY" </dev/null 2>/dev/null)"
  [ "$h" = "running healthy" ] && ok "$PROXY: $h" || bad "$PROXY: '${h:-absent}', not running healthy"
  n="$(docker ps -a --format '{{.Names}}' | grep -cF "$PROXY")"
  [ "$n" = "1" ] && ok "one container name contains $PROXY" || bad "$n container names contain $PROXY (its name filter is not anchored)"

  # 3. Each reader: no socket, DOCKER_HOST at the proxy, on docker-ro, its label, healthy.
  for c in $READERS; do
    if ! docker inspect "$c" >/dev/null 2>&1 </dev/null; then bad "$c: absent"; continue; fi
    grep -qx "$c" <<<"$(socket_holders)" && bad "$c: still mounts $SOCKET" || ok "$c: no socket"
    got="$(env_key "$c" DOCKER_HOST)"
    [ "$got" = "DOCKER_HOST=$WANT_HOST" ] && ok "$c: $got" || bad "$c: '${got:-no DOCKER_HOST}', not DOCKER_HOST=$WANT_HOST"
    net="$(docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' "$c" </dev/null)"
    grep -qw -- "$NET" <<<"$net" && ok "$c: on $NET" || bad "$c: not on $NET ($net)"
    got="$(docker inspect -f '{{index .Config.Labels "socket-proxy.allow.get"}}' "$c" </dev/null)"
    [ -n "$got" ] && ok "$c: socket-proxy.allow.get '$got'" || bad "$c: no socket-proxy.allow.get label"
    h="$(docker inspect -f '{{.State.Status}} {{if .State.Health}}{{.State.Health.Status}}{{end}}' "$c" </dev/null)"
    [ "$h" = "running healthy" ] && ok "$c: $h" || bad "$c: '$h', not running healthy"
  done

  # 4. The network: internal, and only the proxy and the readers on it.
  got="$(docker network inspect -f '{{.Internal}}' "$NET" </dev/null 2>/dev/null)"
  [ "$got" = "true" ] && ok "$NET: internal" || bad "$NET: Internal='${got:-absent}'"
  got="$(docker network inspect -f '{{range .Containers}}{{.Name}} {{end}}' "$NET" </dev/null 2>/dev/null | tr ' ' '\n' | sed '/^$/d' | sort | tr '\n' ' ' | sed 's/ $//')"
  want="$(tr ' ' '\n' <<<"$PROXY $READERS" | sort | tr '\n' ' ' | sed 's/ $//')"
  [ "$got" = "$want" ] && ok "$NET members: $got" || bad "$NET members: '$got'; expected: '$want'"

  # 5. docker-state-exporter: scraped, and its series there (none means it reads nothing through the proxy).
  got="$(prom_value 'up{job="docker-state-exporter"}')"
  [ "$got" = "1" ] && ok "up{job=\"docker-state-exporter\"} = 1" || bad "up{job=\"docker-state-exporter\"} = '${got:-none}'"
  got="$(prom_value 'count(docker_container_running{job="docker-state-exporter"})')"
  [ -n "$got" ] && [ "$got" != "0" ] && ok "docker_container_running: $got series" || bad "docker_container_running: '${got:-none}' series"
  got="$(prom_value 'count(docker_container_running{job="docker-state-exporter",name="docker-ro-proxy-1"} == 1)')"
  [ "$got" = "1" ] && ok "docker_container_running{name=\"docker-ro-proxy-1\"} = 1" || bad "the exporter does not see $PROXY running ('${got:-none}')"
  got="$(prom_value 'count(ALERTS{alertname=~"DockerStateExporterBlind|DockerStateExporterDown",alertstate="firing"})')"
  [ -z "$got" ] && ok "DockerStateExporterBlind and DockerStateExporterDown not firing" || bad "$got of DockerStateExporterBlind/Down firing"

  # 6. Loki lines from both stacks, and the proxy's refusals, since SINCE.
  [ -n "$since" ] || since="$(proxy_started)" || { bad "cannot read when $PROXY started"; since="$(( $(date +%s) - 600 ))"; }
  note "since $since ($(date -u -d "@$since" +%FT%TZ))"
  for f in $FORWARDERS; do
    got="$(loki_lines "$f" "$since" 2>/dev/null)"
    [[ "$got" =~ ^[1-9][0-9]*$ ]] && ok "Loki: $got lines with forwarder $f since then" || bad "Loki: '${got:-nothing}' lines with forwarder $f since then"
  done
  blocked="$(docker logs --since "$since" "$PROXY" </dev/null 2>&1 | grep -F 'blocked request')"
  n="$(grep -c . <<<"$blocked")"
  if [ "$n" = "0" ]; then ok "$PROXY: no blocked request since then"
  else bad "$PROXY: $n blocked request lines since then; the first:"; head -5 <<<"$blocked"; fi
}

# The probe's calls, run inside the throwaway container (docker-state-exporter's image has Python).
PROBE_PY='
import sys, time, urllib.request, urllib.error
base, cid = "http://docker-ro-proxy-1:2375", sys.argv[1]
def code(method, path, body=None):
    req = urllib.request.Request(base + path, method=method, data=body,
                                 headers={"Content-Type": "application/json"} if body else {})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            return r.status
    except urllib.error.HTTPError as e:
        return e.code
# The proxy learns a new container from its events stream: give it a moment.
for _ in range(15):
    first = code("GET", "/containers/json")
    if first == 200:
        break
    time.sleep(1)
print("GET /containers/json", first)
print("POST /containers/create", code("POST", "/containers/create", b"{\"Image\": \"busybox\"}"))
print("GET /containers/<id>/export", code("GET", "/containers/%s/export" % cid))
'

do_probe() {
  local img label cid out name="docker-ro-probe-1844"
  img="$(docker inspect -f '{{.Config.Image}}' docker-state-exporter-1 </dev/null)" || { bad "no docker-state-exporter-1 image"; return; }
  label="$(docker inspect -f '{{index .Config.Labels "socket-proxy.allow.get"}}' vector-1 </dev/null)"
  [ -n "$label" ] || { bad "vector-1 has no socket-proxy.allow.get label"; return; }
  cid="$(docker inspect -f '{{.Id}}' "$PROXY" </dev/null)" || { bad "no $PROXY"; return; }
  docker rm -f "$name" >/dev/null 2>&1 </dev/null
  # observability.throwaway: the exporter labels its series, so its brief life pages nobody.
  out="$(docker run --rm --name "$name" --network "$NET" \
           --label "socket-proxy.allow.get=$label" --label observability.throwaway=true \
           --read-only --cap-drop ALL --security-opt no-new-privileges:true \
           --entrypoint python "$img" -c "$PROBE_PY" "$cid" </dev/null 2>&1)"
  docker rm -f "$name" >/dev/null 2>&1 </dev/null
  echo "$out"
  grep -qx 'GET /containers/json 200' <<<"$out" && ok "probe: Vector's label may list containers (200)" || bad "probe: GET /containers/json not 200"
  grep -qx 'POST /containers/create 405' <<<"$out" && ok "probe: create refused (405)" || bad "probe: POST /containers/create not 405"
  grep -qx 'GET /containers/<id>/export 403' <<<"$out" && ok "probe: export refused (403)" || bad "probe: GET /containers/<id>/export not 403"
  docker inspect "$name" >/dev/null 2>&1 </dev/null && bad "probe: $name still exists" || ok "probe: $name removed"
}

do_restart() {
  # t_issue: when the restart was issued. t0: when the proxy is healthy again; only Loki lines
  # from then on count, so lines the old log streams wrote before the proxy stopped prove nothing.
  local t_issue t0 deadline h f got done_all
  t_issue="$(date +%s)"
  note "docker restart $PROXY at $(date -u -d "@$t_issue" +%FT%TZ)"
  docker restart "$PROXY" </dev/null >/dev/null || { bad "docker restart $PROXY failed"; return; }
  deadline=$(( t_issue + 120 ))
  while :; do
    h="$(docker inspect -f '{{.State.Health.Status}}' "$PROXY" </dev/null 2>/dev/null)"
    [ "$h" = "healthy" ] && break
    [ "$(date +%s)" -lt "$deadline" ] || { bad "$PROXY not healthy 120 s after its restart ($h)"; return; }
    sleep 3
  done
  t0="$(date +%s)"
  ok "$PROXY healthy again at $(date -u -d "@$t0" +%FT%TZ); counting Loki lines from then"
  deadline=$(( t0 + WAIT_S ))
  while :; do
    done_all=1
    for f in $FORWARDERS; do
      got="$(loki_lines "$f" "$t0" 2>/dev/null)"
      [[ "$got" =~ ^[1-9][0-9]*$ ]] || done_all=0
    done
    [ "$done_all" = 1 ] && break
    [ "$(date +%s)" -lt "$deadline" ] || break
    sleep 15
  done
  for f in $FORWARDERS; do
    got="$(loki_lines "$f" "$t0" 2>/dev/null)"
    [[ "$got" =~ ^[1-9][0-9]*$ ]] && ok "Loki: $got lines with forwarder $f since $PROXY was healthy again" \
      || bad "Loki: '${got:-nothing}' lines with forwarder $f in the ${WAIT_S} s since $PROXY was healthy again"
  done
}

case "${1:-}" in
  status) do_status "${2:-}" ;;
  probe) do_probe ;;
  restart) do_restart ;;
  *) echo "usage: $0 status [SINCE] | probe | restart" >&2; exit 2 ;;
esac
[ "$FAILED" = 0 ] && echo "docker_ro_check $1: OK" || { echo "docker_ro_check $1: FAILED"; exit 1; }
