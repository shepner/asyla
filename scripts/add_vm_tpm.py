#!/usr/bin/env python3
"""Give a running VM the virtual TPM its host.toml names ([vm].tpm_storage), by virtual hardware alone.

    python3 scripts/add_vm_tpm.py HOST                            # dry: every check, the state, the plan
    python3 scripts/add_vm_tpm.py HOST --apply [--record FILE] [--wait SECONDS]
    python3 scripts/add_vm_tpm.py HOST --compare FILE             # read-only: HOST now against a record

For asyla #1723, #1724 and #1745 (asyla hub standards/hosts.md, "Virtual hardware and ASY-HST-7"): the
VM is stopped and started once, so --apply needs the operator's approval for that host. Nothing is
installed or edited in the guest. Run from the workstation; HOST and the node are reached as
build_host.py reaches them. A dry run and --compare only read; a dry run writes no file.

Refused, all reasons at once: no [vm].tpm_storage; the live VM's name, node or status is not the
spec's, running; it has a TPM; it is locked or has other changes pending (the start would apply them);
no swtpm on the node; the storage is inactive or lacks room; the guest is busy (a held
~/maint/locks file or an unfinished run, a scheduled shutdown, a unit being started, an app script,
a job of gitea-runner or gitlab-runner: a process in the runner's cgroup besides its daemon, or a
runner-* / GITEA-ACTIONS-* container). A job that starts after the check delays the guest's shutdown.

--apply: record the guest's containers with their health, units, failed units and listening ports;
`qm shutdown --timeout 180` (never a forced stop: a VM that does not go down is left to a person);
`qm set --tpmstate0` as build_host.py creates it; `qm start`. When `qm set` fails, the VM starts as it
was. When `qm start` fails with the TPM, the TPM is detached and the VM starts as it was, once. Then:
ssh, the TPM in the guest, and up to --wait seconds for the recorded state. Exit 1 when anything differs.
No container's environment or configuration is read.
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import tempfile
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_host as bh  # noqa: E402

SHUTDOWN_TIMEOUT = 180
SSH_WAIT = 600
MIN_ROOM = 1 << 30            # bytes free on the storage; the TPM state itself is 4 MiB
EPHEMERAL = 32768             # ports from here up change at every start (NFS, the runner's cache)
DISK = re.compile(r"(?:scsi|virtio|sata|ide|unused)\d+|efidisk0|tpmstate0")
ON_DEMAND = re.compile(r"(systemd-(hostnamed|localed|timedated)|polkit|packagekit)\.service")   # they stop when idle

# Both run as `bash -s` on the guest, as docker, and only read.
STATE_SH = r"""
set -euo pipefail
docker ps -a --format 'container\t{{.Names}}\t{{.State}}\t{{.Status}}'
systemctl list-units --type=service,timer --state=running,waiting --no-legend --plain | awk '{print "unit\t" $1}'
systemctl list-units --state=failed --no-legend --plain | awk '{print "failed\t" $1}'
ss -Htln | awk '{print "port\t" $4}'
echo end
"""
BUSY_SH = r"""
set -euo pipefail
shopt -s nullglob
for f in ~/maint/locks/*.lock; do
  if grep -q ":$(stat -c %i "$f") " /proc/locks; then echo "busy	host-maintenance holds $f"; fi
done
for f in ~/maint/runs/*/status.json; do
  if grep -Eq '^ "state": "(running|rebooting)"' "$f"; then echo "busy	host-maintenance run not finished: $f"; fi
done
if [ -e /run/systemd/shutdown/scheduled ]; then echo "busy	a shutdown or reboot is scheduled"; fi
systemctl list-units --type=service --state=activating --no-legend --plain \
  | awk '$1 !~ /^asyla-/ {print "busy\t" $1 " is being started"}'
{ pgrep -af '/scripts/[^ ]*/apps/[^ ]*[.]sh' || true; } | awk '{print "busy\tan app script runs: " $3 " " $4}'
docker ps --format '{{.Names}}' | awk '/^(runner-|GITEA-ACTIONS-)/ {print "busy\ta CI job container runs: " $1}'
for u in gitea-runner gitlab-runner; do
  if ! systemctl is-active -q "$u"; then continue; fi
  main=$(systemctl show -p MainPID --value "$u"); cg=/sys/fs/cgroup$(systemctl show -p ControlGroup --value "$u")
  [ -r "$cg/cgroup.procs" ]
  for _ in 1 2 3; do   # a job has no process for a moment between two steps
    n=$({ find "$cg" -name cgroup.procs -exec cat {} + | grep -vxc "$main"; } || true)
    if [ "$n" != 0 ]; then echo "busy	$u runs a job ($n processes besides its daemon)"; break; fi
    sleep 2
  done
done
echo end
"""
TPM_SH = "test -c /dev/tpm0 && test -c /dev/tpmrm0 && cat /sys/class/tpm/tpm0/tpm_version_major"


def guest_lines(host: str, script: str) -> list[list[str]]:
    out = bh.ssh(host, "bash -s", stdin=script, timeout=90).stdout.splitlines()
    if not out or out[-1] != "end":
        raise bh.Fail(f"{host}: the read-only check did not finish")
    return [line.split("\t") for line in out[:-1]]


def guest_state(host: str) -> dict:
    st: dict = {"containers": {}, "units": [], "failed": [], "ports": []}
    for kind, *v in guest_lines(host, STATE_SH):
        if kind == "container":
            m = re.search(r"\((?:health: )?(healthy|unhealthy|starting)\)", v[2])
            st["containers"][v[0]] = [v[1], m.group(1) if m else ""]
        elif kind == "port":
            if int(v[0].rsplit(":", 1)[1]) < EPHEMERAL:
                st["ports"].append(v[0])
        elif kind == "failed" or not ON_DEMAND.fullmatch(v[0]):
            st["failed" if kind == "failed" else "units"].append(v[0])
    return {k: v if k == "containers" else sorted(set(v)) for k, v in st.items()}


def differences(before: dict, now: dict) -> list[str]:
    """What of BEFORE is not as it was: a container that ran and does not, or was healthy and is not,
    one that runs now and did not, a unit or port gone, a unit newly failed."""
    diffs, have = [], now["containers"]
    for name, (state, health) in sorted(before["containers"].items()):
        state2, health2 = have.get(name, ["gone", ""])
        if state == "running" and (state2 != "running" or (health == "healthy" and health2 != "healthy")):
            diffs.append(f"container {name}: was running {health}".rstrip() + f", is {state2} {health2}".rstrip())
    diffs += [f"container {n}: runs now, did not before" for n, (s, _) in sorted(have.items())
              if s == "running" and before["containers"].get(n, [""])[0] != "running"]
    diffs += [f"unit {u}: not active" for u in before["units"] if u not in now["units"]]
    diffs += [f"unit {u}: failed" for u in now["failed"] if u not in before["failed"]]
    return diffs + [f"port {p}: not listening" for p in before["ports"] if p not in now["ports"]]


def node_json(node: str, api: str):
    return json.loads(bh.ssh(bh.root(node), f"pvesh get {api} --output-format json").stdout)


def vm_config(vm: dict) -> list[dict]:
    """The VM's options, each with its current value and any pending one."""
    return node_json(vm["node"], f"/nodes/{vm['node']}/qemu/{vm['vmid']}/pending")


def disks(conf: list[dict]) -> dict[str, str]:
    return {o["key"]: str(o["value"]) for o in conf if DISK.fullmatch(o["key"]) and "value" in o}


def vm_status(vm: dict) -> str:
    r = bh.ssh(bh.root(vm["node"]), f"qm status {vm['vmid']}", check=False)
    return r.stdout.strip().removeprefix("status: ") if r.returncode == 0 else "unknown"


def vm_problems(spec: dict, live: dict | None) -> list[str]:
    """Why this VM is not the one to change. Nothing else is read when there is a reason."""
    vm, host = spec["vm"], spec["host"]
    if not vm.get("tpm_storage"):
        return [f"{host}/host.toml has no [vm].tpm_storage"]
    if not live:
        return [f"no VM {vm['vmid']} in the cluster"]
    want = {"name": host, "node": vm["node"], "status": "running"}
    return [f"VM {vm['vmid']}: {k} is {live.get(k)}, not {v}" for k, v in want.items() if live.get(k) != v]


def hardware_problems(vm: dict, conf: list[dict]) -> list[str]:
    out, node, st = [], vm["node"], vm["tpm_storage"]
    if any(o["key"] == "tpmstate0" for o in conf):
        out.append(f"VM {vm['vmid']} already has tpmstate0")
    out += [f"VM {vm['vmid']} is locked ({o.get('value')})" for o in conf if o["key"] == "lock"]
    pending = [o["key"] for o in conf if "pending" in o or "delete" in o]
    if pending:
        out.append(f"VM {vm['vmid']} has other pending changes, which the start would apply: {', '.join(pending)}")
    if bh.ssh(bh.root(node), "command -v swtpm && command -v swtpm_setup", check=False).returncode != 0:
        out.append(f"{node} has no swtpm")
    s = node_json(node, f"/nodes/{node}/storage/{st}/status")
    if not s.get("active") or "images" not in s.get("content", ""):
        out.append(f"storage {st} on {node} is not active for VM disks")
    elif s.get("avail", 0) < MIN_ROOM:
        out.append(f"storage {st} on {node} has no room ({s.get('avail', 0) >> 20} MiB free)")
    return out


def way_back(vm: dict, used: dict[str, str]) -> str:
    n = next(i for i in range(256) if f"unused{i}" not in used)   # Proxmox takes the lowest free one
    q = vm["vmid"]
    return (f"the way back, on {vm['node']} (the operator's approval again; a second stop and start):\n"
            f"  qm shutdown {q} --timeout {SHUTDOWN_TIMEOUT}\n"
            f"  qm set {q} --delete tpmstate0\n"
            f"  qm config {q} | grep unused        # the TPM's volume must be unused{n}\n"
            f"  qm set {q} --delete unused{n}        # deletes the TPM's state for good\n"
            f"  qm start {q}")


def change(vm: dict) -> str | None:
    """Stop the VM, add the TPM, start it. None, or why it runs without the TPM. Fail: it may be down."""
    node, q = bh.root(vm["node"]), vm["vmid"]

    def qm(command: str) -> subprocess.CompletedProcess:
        print(f"  {vm['node']}: {command}", flush=True)
        r = bh.ssh(node, command, timeout=SHUTDOWN_TIMEOUT + 120, check=False)
        if r.returncode != 0:
            print(f"    exit {r.returncode}: {(r.stderr or r.stdout).strip()[-600:]}")
        return r

    qm(f"qm shutdown {q} --timeout {SHUTDOWN_TIMEOUT}")
    status = vm_status(vm)
    if status != "stopped":
        raise bh.Fail(f"VM {q} did not go down (status: {status}); nothing was changed and nothing is forced. "
                      f"It may still stop by itself: watch `qm status {q}` on {vm['node']}, then `qm start {q}`")
    problem = None
    if qm(f"qm set {q} --tpmstate0 {vm['tpm_storage']}:1,version=v2.0").returncode != 0:
        problem = "qm set failed: the VM was started as it was"
    if qm(f"qm start {q}").returncode != 0 and vm_status(vm) != "running":
        if problem is None:
            problem = "qm start failed with the TPM: it was detached (an unusedN disk) and the VM started as it was"
            qm(f"qm set {q} --delete tpmstate0")
            qm(f"qm start {q}")
        if vm_status(vm) != "running":
            raise bh.Fail(f"VM {q} IS DOWN: qm start failed. On {vm['node']}: qm config {q}; qm start {q}")
    return problem


def wait_guest(host: str) -> None:
    deadline = time.monotonic() + SSH_WAIT
    while True:
        try:
            if bh.ssh(host, "true", check=False, timeout=60).returncode == 0:
                return
        except subprocess.TimeoutExpired:   # sshd accepts before it serves
            pass
        if time.monotonic() > deadline:
            raise bh.Fail(f"ssh {host} not reachable after {SSH_WAIT} s")
        time.sleep(3)


def wait_same(host: str, before: dict, wait: int, since: float) -> list[str]:
    """Wait for the recorded state; the differences left. Prints when it last changed."""
    deadline, last, changed = time.monotonic() + wait, None, 0.0
    while True:
        try:
            diffs = differences(before, guest_state(host))
        except (bh.Fail, subprocess.TimeoutExpired) as e:   # Docker may not answer yet
            diffs = [f"{host} could not be read: {e}"]
        if diffs != last:
            last, changed = diffs, time.monotonic() - since
        if not diffs:
            print(f"seconds from shutdown to all as recorded: {changed:.0f}")
            return []
        if time.monotonic() > deadline:
            print(f"not all as recorded {time.monotonic() - since:.0f} s after the shutdown; "
                  f"the last change was at {changed:.0f} s")
            return diffs
        time.sleep(5)


def tpm_problem(host: str) -> list[str]:
    r = bh.ssh(host, TPM_SH, check=False)
    if r.returncode == 0 and r.stdout.strip() == "2":
        print(f"{host}: /dev/tpm0 and /dev/tpmrm0 are there, TPM version 2")
        return []
    return [f"TPM: /dev/tpm0, /dev/tpmrm0 or version 2 is missing (version read: {r.stdout.strip() or 'none'})"]


def show(title: str, lines: list[str]) -> None:
    print(title)
    for line in lines:
        print(f"  {line}")


def show_state(st: dict) -> None:
    show(f"containers ({len(st['containers'])}):",
         [f"{n}: {s} {h}".rstrip() for n, (s, h) in sorted(st["containers"].items())])
    show("failed units:", st["failed"] or ["none"])
    print(f"{len(st['units'])} active units, {len(st['ports'])} listening ports recorded")


def compare(host: str, file: str) -> int:
    rec = json.loads(Path(file).read_text())
    if rec["host"] != host:
        raise bh.Fail(f"{file} is a record of {rec['host']}, not {host}")
    diffs = tpm_problem(host) + differences(rec["state"], guest_state(host))
    show(f"{host} against the record of {rec['time']}:", diffs or ["nothing differs"])
    return 1 if diffs else 0


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description="Give a running VM the virtual TPM its host.toml names (dry by default).")
    p.add_argument("host")
    p.add_argument("--apply", action="store_true", help="stop the VM, add the TPM, start it (operator approval)")
    p.add_argument("--record", metavar="FILE", help="with --apply: a new file for the state before (default: a temp file)")
    p.add_argument("--wait", type=int, default=300, help="seconds to wait for the recorded state (default 300)")
    p.add_argument("--compare", metavar="FILE", help="compare HOST now with a record; changes nothing")
    a = p.parse_args(argv)
    if a.compare and (a.apply or a.record):
        p.error("--compare is read-only and goes alone")
    spec = bh.load_spec(a.host)
    vm, host = spec["vm"], a.host
    if a.compare:
        return compare(host, a.compare)

    problems = vm_problems(spec, bh.find_vm(vm["vmid"]) if vm.get("tpm_storage") else None)
    if problems:
        show("REFUSED:", problems)
        return 1
    conf = vm_config(vm)
    before = guest_state(host)
    print(f"VM {vm['vmid']} {host} on {vm['node']}, TPM storage {vm['tpm_storage']}")
    show("disks:", [f"{k}: {v}" for k, v in disks(conf).items()])
    show_state(before)
    problems = hardware_problems(vm, conf) + [v[0] for _, *v in guest_lines(host, BUSY_SH)]
    if problems:
        show("REFUSED:", problems)
        return 1
    if not a.apply:
        show("no reason to refuse. DRY RUN, nothing was changed; --apply would run on "
             f"{vm['node']}:", [f"qm shutdown {vm['vmid']} --timeout {SHUTDOWN_TIMEOUT}",
                                f"qm set {vm['vmid']} --tpmstate0 {vm['tpm_storage']}:1,version=v2.0",
                                f"qm start {vm['vmid']}"])
        print(way_back(vm, disks(conf)))
        return 0

    record = a.record or tempfile.mkstemp(prefix=f"add-vm-tpm-{host}-", suffix=".json")[1]
    with open(record, "x" if a.record else "w") as f:    # a named record is never overwritten
        json.dump({"host": host, "vmid": vm["vmid"], "time": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
                   "disks": disks(conf), "state": before}, f, indent=1)
    print(f"record: {record}")
    bh.step(f"stop, add the TPM, start VM {vm['vmid']}")
    since = time.monotonic()
    try:
        problem = change(vm)
        wait_guest(host)
    except (Exception, KeyboardInterrupt):
        print(f"\nSTOPPED PART WAY: the VM may be down. On {vm['node']}: qm status {vm['vmid']}; "
              f"then: {sys.argv[0]} {host} --compare {record}\n{way_back(vm, disks(conf))}", file=sys.stderr)
        raise
    print(f"seconds from shutdown to ssh: {time.monotonic() - since:.0f}")
    diffs = [problem] if problem else tpm_problem(host)
    diffs += wait_same(host, before, a.wait, since)
    show("new disks:", [f"{k}: {v}" for k, v in disks(vm_config(vm)).items() if k not in disks(conf)] or ["none"])
    show("differs:", diffs or ["nothing"])
    print(f"again later: {sys.argv[0]} {host} --compare {record}")
    print(way_back(vm, disks(conf)))
    return 1 if diffs else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (bh.Fail, OSError, subprocess.TimeoutExpired) as e:
        print(f"FAILED: {e}", file=sys.stderr)
        sys.exit(1)
