#!/bin/bash
# The part of ../../test_workload_identity_test01.sh that runs on test01, as the user docker, from ~/wi. Beside it:
# apps/ (our two app directories, set for test01) and repo/ (theOrg/workload-identity's lab/, test01/ and
# Caddyfile.example). ~/wi and its names are fixed: theOrg's test01/around.yml and agent.yml have them.
set -euo pipefail
W=/home/docker/wi ROOT=/mnt/docker/WorkloadIdentity
TOOLS=workload-identity-lab-tools:local
NET=workload-identity-rehearsal-bridge
PROJECTS="workload-identity workload-identity-agent"
OWN_PROXY=caddy-internal-test01   # internal-access's, on 80 and 443 since the build
RULE=/etc/udev/rules.d/60-asyla-tpmrm.rules

[ "$(hostname -s)" = test01 ] && [ "$(id -un)" = docker ] || { echo "REFUSED: not docker on test01" >&2; exit 97; }
cd "$W"

containers() {   # containers PROJECT: ids, without the timer's one-shot
  docker ps -aq --no-trunc --filter "label=com.docker.compose.project=$1" --filter label=com.docker.compose.oneoff=False
}

own_proxy_back() {   # the stand-ins give 443 back first
  docker ps -q --filter label=com.docker.compose.project=workload-identity-lab | xargs -r docker stop >/dev/null
  if docker inspect "$OWN_PROXY" >/dev/null 2>&1; then
    docker start "$OWN_PROXY" >/dev/null
    [ "$(docker inspect -f '{{.State.Running}}' "$OWN_PROXY")" = true ]
  fi
}

case "${1:-}" in
  images)   # the holder's image, built here, and the holder in the two tables that the controller reads
    rm -rf tools && mkdir tools
    cp repo/lab/Dockerfile.tools repo/lab/holder.py repo/lab/bao_setup.py tools/
    [ "$(grep -cF 'HOSTS = ("d05", "d06")' tools/bao_setup.py)" = 1 ] || { echo "lab/bao_setup.py has no HOSTS as expected" >&2; exit 1; }
    sed -i 's/^HOSTS = .*/HOSTS = ("test01",)/' tools/bao_setup.py
    docker build -q -t "$TOOLS" -f tools/Dockerfile.tools tools
    python3 - "$(docker image inspect -f '{{.Id}}' "$TOOLS")" <<'PY'
import json, os, pathlib, sys
who = "spiffe://theorg.asyla.org/test01/workload-identity-lab/holder-test01"
tables = {
    "spiffe-roles.json": {"trust_domain": "theorg.asyla.org", "holders": [
        {"spiffe_id": who, "host": "test01", "stack": "workload-identity-lab", "service": "holder-test01"}]},
    "image-digests.json": {who: [sys.argv[1]]}}
for name, table in tables.items():
    for place in ("/home/docker/wi/apps/workload-identity/hostid", "/mnt/docker/WorkloadIdentity/hostid"):
        # On the host only what is there already: `up` makes the rest, and a holder's deploy changes the digests.
        target = pathlib.Path(place, name)
        if target.exists():
            new = target.with_name(name + ".new")
            new.write_text(json.dumps(table, indent=2) + "\n")
            os.replace(new, target)
PY
    ;;

  standins)   # the proxy with a lab certificate, an OpenBao in memory, and a holder. As theOrg's test01/on-vm.sh
    if docker inspect "$OWN_PROXY" >/dev/null 2>&1; then
      # `unless-stopped` leaves it stopped over the reboot. `always` would bring it back, onto our port.
      policy="$(docker inspect -f '{{.HostConfig.RestartPolicy.Name}}' "$OWN_PROXY")"
      [ "$policy" != always ] || { echo "$OWN_PROXY has restart: always, and would take 443 again at the reboot" >&2; exit 1; }
      docker stop "$OWN_PROXY" >/dev/null
    fi
    mkdir -p web/site log
    chmod 777 log
    if [ ! -e web/lab-ca.crt ]; then
      key="$(mktemp -p /dev/shm)"   # the lab CA's key, in memory until the site has its certificate
      trap 'rm -f "$key"' EXIT
      openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 5 -subj "/CN=test01 rehearsal CA" \
        -addext keyUsage=critical,keyCertSign -keyout "$key" -out web/lab-ca.new 2>/dev/null
      openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 5 -subj /CN=spiffe.asyla.org \
        -CA web/lab-ca.new -CAkey "$key" -addext subjectAltName=DNS:spiffe.asyla.org \
        -addext basicConstraints=critical,CA:FALSE -keyout web/site/site.key -out web/site/site.crt 2>/dev/null
      mv web/lab-ca.new web/lab-ca.crt
    fi
    sudo install -m 0644 web/lab-ca.crt /usr/local/share/ca-certificates/workload-identity-test01.crt
    sudo update-ca-certificates >/dev/null 2>&1
    # cloud-init may write /etc/hosts again at a boot, from its template.
    for f in /etc/hosts /etc/cloud/templates/hosts.debian.tmpl; do
      if [ -e "$f" ] && ! grep -q spiffe.asyla.org "$f"; then sudo tee -a "$f" >/dev/null <<<"127.0.0.1 spiffe.asyla.org"; fi
    done
    # The holder mounts the agent's volume, and the agent comes later. With compose's labels it takes this one.
    docker volume create workload-identity-agent-socket \
      --label com.docker.compose.project=workload-identity-agent --label com.docker.compose.volume=agent-socket >/dev/null
    docker compose -f repo/test01/around.yml up -d caddy openbao bao-setup holder-test01 2>&1 | tail -5
    for ((n = 0; n < 60; n++)); do
      ! curl -q -fsS -m 10 -o /dev/null https://spiffe.asyla.org/host-certificates/v1/ca 2>/dev/null || exit 0
      sleep 2
    done
    echo "the issuer does not answer at https://spiffe.asyla.org" >&2
    exit 1
    ;;

  logins)   # logins SINCE LIMIT: waits until the holder has logged in and got a new identity, both after SINCE
    end=$(($(date +%s) + $3))
    until python3 - "$2" <<'PY'
import json, sys
since, seen = float(sys.argv[1]), set()
with open("/home/docker/wi/log/holder.jsonl", "rb") as f:
    f.seek(0, 2)
    f.seek(max(0, f.tell() - 200_000))
    for line in f:
        try:
            row = json.loads(line)
        except ValueError:   # the first may be cut, and the last after a reboot
            continue
        seen |= {k for k in ("login", "mint") if row.get(k) == "ok" and row.get(k + "_t", 0) > since}
sys.exit(seen != {"login", "mint"})
PY
    do
      if [ "$(date +%s)" -ge "$end" ]; then
        echo "no login and new identity in $3 s; the last line: $(tail -n 1 log/holder.jsonl | cut -c1-400)"
        exit 1
      fi
      sleep 2
    done
    echo "$(($(date +%s) - $2)) s after"
    ;;

  containers)   # each container of the two projects, with its start: equal lists mean that nothing was restarted
    for p in $PROJECTS; do
      for id in $(containers "$p"); do docker inspect -f '{{.Name}} {{.State.Status}} {{.State.StartedAt}} {{.Id}}' "$id"; done
    done | sort
    ;;

  running)   # the names of all that run, the stand-ins too
    for p in $PROJECTS workload-identity-lab; do
      docker ps --filter "label=com.docker.compose.project=$p" --filter label=com.docker.compose.oneoff=False --format '{{.Names}}'
    done | sort
    ;;

  from-bridge)   # from-bridge PORT...: which ports a container on another bridge, and one on docker0, can read
    docker network inspect "$NET" >/dev/null 2>&1 || docker network create "$NET" >/dev/null
    shift
    for net in "$NET" bridge; do
      for port in "$@"; do
        if docker run --rm --network "$net" --entrypoint wget "$TOOLS" -q -T 5 -O /dev/null "http://10.0.0.69:$port/metrics" </dev/null 2>/dev/null; then
          echo "$net:$port answers"
        else
          echo "$net:$port silent"
        fi
      done
    done
    docker network rm "$NET" >/dev/null
    ;;

  hold-lock)   # hold-lock SECONDS: as a deploy would; returns when the lock is held
    rm -f lock-held
    nohup bash -c "exec 9>>'$ROOT/host-certificate/lock'; flock 9; touch '$W/lock-held'; exec sleep $(($2))" >/dev/null 2>&1 </dev/null &
    for ((n = 0; n < 60; n++)); do
      [ ! -e lock-held ] || exit 0
      sleep 1
    done
    echo "the lock is not free" >&2
    exit 1
    ;;

  status-json)   # what host-maintenance's monitor and a person read
    python3 - <<'PY'
import datetime, json, sys
s = json.load(open("/mnt/docker/WorkloadIdentity/host-certificate/status.json"))
now = datetime.datetime.now(datetime.timezone.utc)
age = lambda k: (now - datetime.datetime.strptime(s[k], "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=datetime.timezone.utc)).total_seconds()
wrong = [k for k in ("time", "result", "since", "exit", "certificate_not_after", "certificate_written", "problems") if k not in s]
if not wrong:
    if not -5 <= age("time") < 600: wrong.append(f"time is {age('time'):.0f} s old")
    if s["result"] not in ("nothing due", "renewed"): wrong.append("result")
    if s["exit"] != 0: wrong.append("exit")
    if s["problems"]: wrong.append("problems")
    if not 0 < -age("certificate_not_after") <= 86400: wrong.append("certificate_not_after")
print(json.dumps(s))
if wrong: print("wrong: " + ", ".join(wrong))
sys.exit(bool(wrong))
PY
    ;;

  login-gap)   # login-gap TIME: how long the holder had no login around that time, a boot
    python3 - "$2" <<'PY'
import json, sys
boot, times = float(sys.argv[1]), set()
for line in open("/home/docker/wi/log/holder.jsonl", errors="replace"):
    try:
        row = json.loads(line)
    except ValueError:
        continue
    if row.get("login") == "ok":
        times.add(row["login_t"])
before, after = max((t for t in times if t < boot), default=0), min((t for t in times if t > boot), default=0)
print(f"no login for {after - before:.0f} s: the last {boot - before:.0f} s before the kernel started, the next {after - boot:.0f} s after it")
PY
    ;;

  boot)   # after a reboot: were the rules there before Docker, and was the device then as the udev rule says
    # The device file is new at each boot, so its ctime is when udev gave it the group and mode that it has now.
    rules="$(systemctl show -p ExecMainExitTimestampMonotonic --value workload-identity-metrics-firewall.service)"
    docker="$(systemctl show -p ExecMainStartTimestampMonotonic --value docker.service)"
    result="$(systemctl show -p Result --value workload-identity-metrics-firewall.service)"
    device="$(stat -c %.6Z /dev/tpmrm0)"
    started="$(date -d "$(systemctl show -p ExecMainStartTimestamp --value docker.service)" +%s)"
    echo "rules $result at $rules us, Docker started at $docker us ($started), /dev/tpmrm0 $(stat -c '%G %a' /dev/tpmrm0) since $device"
    [ "${device%.*}" -le "$started" ]
    [ "$result" = success ] && [ "$rules" -gt 0 ] && [ "$rules" -lt "$docker" ] && [ "$(stat -c '%G %a' /dev/tpmrm0)" = "tss 660" ]
    ;;

  own-proxy-back) own_proxy_back ;;

  clean)   # all that the rehearsal made, but the stand-ins' images. The firewall and the timer are `remove`'s
    for f in host-certificate.timer workload-identity-metrics-firewall.service; do
      [ ! -e "/etc/systemd/system/$f" ] || { echo "$f is there: run the step remove first" >&2; exit 1; }
    done
    own_proxy_back
    for p in workload-identity-lab $PROJECTS; do
      docker ps -aq --filter "label=com.docker.compose.project=$p" | xargs -r docker rm -f -v >/dev/null   # -v: OpenBao's unnamed volumes
      docker volume ls -q --filter "label=com.docker.compose.project=$p" | xargs -r docker volume rm >/dev/null
      docker network ls -q --filter "label=com.docker.compose.project=$p" | xargs -r docker network rm >/dev/null
    done
    # With their images, so that the next `up` fetches them with the token again.
    docker images --format '{{.Repository}} {{.ID}}' |
      { grep -E '^(ghcr\.io/spiffe/|gitea\.asyla\.org/theorg/|workload-identity-hostid )' || true; } |
      cut -d' ' -f2 | sort -u | xargs -r docker rmi -f >/dev/null
    if [ -e "$RULE" ]; then   # the device and the group as they were, so that the next `up` has to do it all
      sudo rm -f "$RULE"
      sudo udevadm control --reload-rules
      sudo chown root:root /dev/tpmrm0
      sudo chmod 600 /dev/tpmrm0
      dpkg -s tpm-udev >/dev/null 2>&1 || ! getent group tss >/dev/null || sudo groupdel tss
    fi
    sudo rm -f /usr/local/share/ca-certificates/workload-identity-test01.crt
    sudo update-ca-certificates --fresh >/dev/null 2>&1
    sudo sed -i '/spiffe\.asyla\.org/d' /etc/hosts
    [ ! -e /etc/cloud/templates/hosts.debian.tmpl ] || sudo sed -i '/spiffe\.asyla\.org/d' /etc/cloud/templates/hosts.debian.tmpl
    sudo rm -rf "$ROOT" "$W"   # ~/.docker stays: docker build makes it, and it has no login
    ;;

  *) echo "usage: on-host.sh images | standins | logins SINCE LIMIT | containers | running | from-bridge PORT... | hold-lock SECONDS | status-json | boot | own-proxy-back | login-gap TIME | clean" >&2; exit 2 ;;
esac
