#!/usr/bin/env python3
"""Prove that d05 comes back from a reboot with Keycloak started through SecretSpec, by nobody (theOrg #1716, plan step 5).

Run on the workstation, from ~/local/asyla. It needs no value of any secret:

    cd ~/local/asyla && python3 projects/asyla-hosts/d05/apps/identity-platform/reboot_proof.py            # the plan; contacts nothing
    cd ~/local/asyla && python3 projects/asyla-hosts/d05/apps/identity-platform/reboot_proof.py --checks   # the read-only checks only
    cd ~/local/asyla && python3 projects/asyla-hosts/d05/apps/identity-platform/reboot_proof.py --apply    # the proof: d05 reboots

d05 is production: --apply needs the operator's approval of that exact run (d05/host.toml, ASY-HST-5).
Without --apply (or with --dry-run) it prints the plan and contacts nothing. d05 is reached as
build_host.py reaches it (docker@d05, ~/.ssh/docker_rsa).

--apply, in order:
1. report: d05's boot id, /run/reboot-required and the count of pending updates (report only: this
   reboot carries none of them).
2. the checks (below), read-only. Any FAIL: refused, nothing is rebooted, exit 3. So a run proves the
   reboot and not an earlier fault. If keycloak is down already, the way back is README.md, Keycloak
   through SecretSpec, Rollback.
3. record: d05's containers with their health, units, failed units and listening ports
   (add_vm_tpm.py guest_state).
4. busy: refused, exit 3, when d05 is busy (add_vm_tpm.py BUSY_SH: a host-maintenance lock or run, a
   scheduled shutdown, a unit being started, an app script, a CI job), or when that check does not
   finish. Then the boot id again: refused, exit 3, when it cannot be read or is not the report's (the
   checks can take about an hour).
5. reboot: `sudo systemctl reboot` on d05, a guest reboot, as scripts/tests/test_workload_identity_test01.sh
   step_reboot does for test01. It stays d05's own action: no Proxmox command, and the VM's hardware
   (its TPM included) stays as it is. SSH exit 0 or 255, a timeout or a dropped connection is not
   judged (the new boot id is); any other exit (sudo said no) is refused, exit 3, with no wait.
6. back: up to --boot-wait s, counted from just before the reboot was sent, for SSH to answer with a
   NEW boot id. The old boot id is never taken as back: it means d05 has not gone down yet.
7. healthy: up to --health-wait s, every POLL s, until keycloak-db, openldap and keycloak are running
   and healthy. It records each state that is not healthy on the way, the seconds from the kernel's
   start to keycloak's first healthy poll, and keycloak's RestartCount. Restarts are expected while
   OpenBao (through d03's Caddy) and d05's SPIRE come up; the end must be healthy.
8. the checks again, then the recorded state again (up to STATE_WAIT s for it to match).
9. the summary: PASS, exit 0; FAIL, exit 1.

The checks (read-only; names and counts only, never a value):
- keycloak-db, openldap and keycloak run and are healthy;
- keycloak's process tree is docker-init > secretspec > [kc.sh >] java (`docker top`, by parent pid);
- keycloak's Config.Env names have no KC_DB_PASSWORD and no name containing TOKEN (a docker template
  that prints names only);
- keycloak's .Image is the digest compose.keycloak-spiffe.yml pins;
- keycloak's `docker logs` hold 0 JWT-shaped strings (counted on d05; no log line comes here);
- https://id.asyla.org/realms/theorg/.well-known/openid-configuration answers 200, from here;
- `identity-platform.sh verify` exits 0 with keycloak_holder.VERIFY_OK;
- `workload-identity.sh verify` and `workload-identity-agent.sh verify` exit 0 on d05;
- `build_host.py d05 verify` exits 0.

Exit: 0 PASS (or the plan), 1 FAIL, 2 usage, 3 refused before the reboot (d05 was not rebooted).
A second run is another proof; a run after a failure starts with the checks again.
"""
from __future__ import annotations

import argparse
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]                      # asyla-hosts
sys.path.insert(0, str(REPO / "scripts"))
sys.path.insert(0, str(HERE))
import add_vm_tpm  # noqa: E402
import build_host  # noqa: E402
import keycloak_holder as kh  # noqa: E402

HOST = "d05"
KEYCLOAK = "identity-platform-keycloak-1"
CONTAINERS = ("identity-platform-keycloak-db-1", "identity-platform-openldap-1", KEYCLOAK)
DISCOVERY = "https://id.asyla.org/realms/theorg/.well-known/openid-configuration"
# The two correct trees (#1889). Keycloak's /opt/keycloak/bin/kc.sh (lines 166-179) starts java in the
# background and waits on it, so kc.sh stays between secretspec and java; only when java exits 10 (an
# implicit re-augmentation) does kc.sh exec java, which then replaces it.
TREES = (("docker-init", "secretspec", "java"), ("docker-init", "secretspec", "kc.sh", "java"))
TREE_LABEL = "docker-init > secretspec > [kc.sh >] java"
REBOOT = "sudo systemctl reboot"            # test_workload_identity_test01.sh step_reboot
BOOT_ID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")

BOOT_WAIT = 900       # s for SSH to answer with a new boot id
HEALTH_WAIT = 900     # s from then for the three containers to be healthy
STATE_WAIT = 300      # s from then for the recorded state to be back
POLL = 10             # s between two polls
SSH_LIMIT = 60        # s for one read-only command on d05
REBOOT_LIMIT = 30     # s for the reboot's SSH call, which may end without an answer
BUILD_VERIFY_LIMIT = 900

# Every command sent to d05 (the test names them). None prints a value.
BOOT_CMD = "cat /proc/sys/kernel/random/boot_id"
REPORT_CMD = ("cat /proc/sys/kernel/random/boot_id; "
              "if [ -e /run/reboot-required ]; then echo yes; else echo no; fi; "
              "apt list --upgradable 2>/dev/null | grep -c upgradable || true")
STATES_CMD = ("cut -d' ' -f1 /proc/uptime; for c in " + " ".join(CONTAINERS) + "; do "
              "docker inspect -f '{{.Name}} {{.State.Status}} "
              "{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}} {{.RestartCount}}' \"$c\" "
              "2>/dev/null || echo \"/$c missing - -\"; done")
TREE_CMD = f"docker top {KEYCLOAK} -o pid,ppid,comm"
ENV_NAMES_CMD = (f"docker inspect -f '{{{{range .Config.Env}}}}{{{{index (split . \"=\") 0}}}}{{{{println}}}}"
                 f"{{{{end}}}}' {KEYCLOAK}")
IMAGE_CMD = f"docker inspect -f '{{{{.Image}}}}' {KEYCLOAK}"
JWT_SHAPE = r"eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\."
JWT_COUNT_CMD = (f"docker inspect {KEYCLOAK} >/dev/null 2>&1 && "
                 f"{{ docker logs {KEYCLOAK} 2>&1 | grep -cE '{JWT_SHAPE}' || true; }}")
WI_VERIFY_CMD = build_host.app_script(HOST, "workload-identity") + " verify"
AGENT_VERIFY_CMD = build_host.app_script(HOST, "workload-identity-agent") + " verify"

ROLLBACK = ("README.md, Keycloak through SecretSpec, Rollback (revert the change's merge, bootstrap, "
            "build_host.py d05 build --only apps --app identity-platform --apply)")


class Refused(Exception):
    """Before the reboot: nothing was rebooted."""


def say_lines(text: str, stream=None) -> None:
    stream = stream or sys.stdout
    if text:
        stream.write(text + ("" if text.endswith("\n") else "\n"))
        stream.flush()


def http_status(url: str) -> tuple[int, str]:
    """GET URL from here: (its status, "") or (0, why). The body is not kept."""
    try:
        with urllib.request.urlopen(urllib.request.Request(url, method="GET"), timeout=20) as r:
            return r.status, ""
    except urllib.error.HTTPError as e:
        return e.code, ""
    except OSError as e:
        return 0, str(e)[:200]


def container_states() -> tuple[float, dict[str, tuple[str, str, int]]]:
    """d05's uptime (s) and, per container, (status, health, RestartCount); kh.Stop without an answer."""
    r = kh.ssh("states", HOST, STATES_CMD, SSH_LIMIT)
    lines = (r.stdout or "").splitlines()
    if r.returncode != 0 or not lines:
        raise kh.Stop("states", f"exit {r.returncode} on {HOST}")
    try:
        uptime = float(lines[0])
    except ValueError:
        raise kh.Stop("states", f"{lines[0][:40]!r} is not an uptime") from None
    states = {}
    for line in lines[1:]:
        f = line.split()
        if len(f) == 4:
            states[f[0].lstrip("/")] = (f[1], f[2], int(f[3]) if f[3].isdigit() else -1)
    return uptime, states


def all_healthy(states: dict) -> bool:
    return all(states.get(c, ("", "", 0))[:2] == ("running", "healthy") for c in CONTAINERS)


# ---------------------------------------------------------------- the checks

def check_containers() -> tuple[bool, str]:
    _, states = container_states()
    shown = ", ".join(f"{c.removeprefix('identity-platform-').removesuffix('-1')} "
                      f"{'/'.join(states.get(c, ('missing', '-', 0))[:2])}" for c in CONTAINERS)
    return all_healthy(states), shown


def check_tree() -> tuple[bool, str]:
    r = kh.ssh("process tree", HOST, TREE_CMD, SSH_LIMIT)
    rows = [ln.split() for ln in (r.stdout or "").splitlines()[1:]]
    rows = [x for x in rows if len(x) == 3]
    if r.returncode != 0 or not rows:
        return False, f"docker top: exit {r.returncode}, {len(rows)} process(es)"
    root = next((x for x in rows if x[2] == TREES[0][0]), None)
    if not root:
        return False, "no docker-init"
    found = [root[2]]
    for tree in TREES:   # walk each correct tree by parent pid; the first walked to its end passes
        parent, chain = root, [root[2]]
        for name in tree[1:]:
            child = next((x for x in rows if x[1] == parent[0] and x[2] == name), None)
            if not child:
                break
            chain.append(name)
            parent = child
        if tuple(chain) == tree:
            return True, " > ".join(chain)
        if len(chain) > len(found):
            found = chain
    return False, " > ".join(found)


def check_env_names() -> tuple[bool, str]:
    r = kh.ssh("environment names", HOST, ENV_NAMES_CMD, SSH_LIMIT)
    names = [ln.strip() for ln in (r.stdout or "").splitlines() if ln.strip()]
    if r.returncode != 0 or not names:
        return False, f"docker inspect: exit {r.returncode}, {len(names)} name(s)"
    if any("=" in n for n in names):   # never shown: it may be a value
        return False, "an answer line holds '=': not names only; nothing of it is shown"
    bad = sorted(n for n in names if n == "KC_DB_PASSWORD" or "TOKEN" in n.upper())
    return not bad, f"{len(names)} names" + (f"; not allowed: {', '.join(bad)}" if bad else
                                             ", no KC_DB_PASSWORD, none containing TOKEN")


def check_image(pin: str) -> tuple[bool, str]:
    r = kh.ssh("image", HOST, IMAGE_CMD, SSH_LIMIT)
    image = (r.stdout or "").strip()
    if r.returncode != 0 or not kh.DIGEST.fullmatch(image):
        return False, f"docker inspect: exit {r.returncode}, not sha256:<64 hex>"
    return image == kh.pin_digest(pin), f"{image[:19]}..., the pin's is {kh.pin_digest(pin)[:19]}..."


def check_jwt_count() -> tuple[bool, str]:
    r = kh.ssh("JWT count", HOST, JWT_COUNT_CMD, SSH_LIMIT)
    out = (r.stdout or "").strip()
    if r.returncode != 0 or not out.isdigit():
        return False, f"exit {r.returncode}, no count"
    return out == "0", f"{out} JWT-shaped string(s) in keycloak's logs"


def check_discovery() -> tuple[bool, str]:
    status, why = http_status(DISCOVERY)
    return status == 200, f"HTTP {status}" + (f" ({why})" if why else "")


def check_idp_verify(spec: dict) -> tuple[bool, str]:
    kh.run_verify(spec)   # its lines; kh.Stop without exit 0 and VERIFY_OK
    return True, "exit 0 with the SecretSpec line"


def check_remote_verify(cmd: str) -> tuple[bool, str]:
    r = kh.ssh(cmd, HOST, cmd, kh.VERIFY_TIMEOUT)
    say_lines(r.stdout or "")
    say_lines(r.stderr or "", sys.stderr)
    return r.returncode == 0, f"exit {r.returncode}"


def check_build_verify() -> tuple[bool, str]:
    sys.stdout.flush()
    sys.stderr.flush()
    try:
        r = subprocess.run([sys.executable, str(REPO / "scripts/build_host.py"), HOST, "verify"], check=False,
                           timeout=BUILD_VERIFY_LIMIT)
    except subprocess.TimeoutExpired:
        return False, f"no end in {BUILD_VERIFY_LIMIT} s"
    except OSError as e:
        return False, str(e)
    return r.returncode == 0, f"exit {r.returncode}"


def checks_list(spec: dict, pin: str) -> list[tuple[str, object]]:
    return [
        ("keycloak-db, openldap, keycloak running and healthy", check_containers),
        (f"keycloak's process tree {TREE_LABEL}", check_tree),
        ("keycloak's environment names", check_env_names),
        ("keycloak's image is the pin's digest", lambda: check_image(pin)),
        ("0 JWT-shaped strings in keycloak's logs", check_jwt_count),
        (f"{DISCOVERY} answers 200, from here", check_discovery),
        ("identity-platform.sh verify", lambda: check_idp_verify(spec)),
        ("workload-identity.sh verify", lambda: check_remote_verify(WI_VERIFY_CMD)),
        ("workload-identity-agent.sh verify", lambda: check_remote_verify(AGENT_VERIFY_CMD)),
        (f"build_host.py {HOST} verify", check_build_verify),
    ]


def run_checks(spec: dict, pin: str, when: str) -> list[str]:
    """Every check, each one [OK] or [FAIL] line; the labels that failed."""
    build_host.step(f"checks {when}")
    failed = []
    for label, fn in checks_list(spec, pin):
        try:
            ok, detail = fn()
        except (kh.Stop, build_host.Fail) as e:
            ok, detail = False, str(e)
        print(f"  [{'OK' if ok else 'FAIL'}] {label}: {detail}", flush=True)
        if not ok:
            failed.append(label)
    return failed


# ---------------------------------------------------------------- the reboot

def report() -> dict:
    r = kh.ssh("report", HOST, REPORT_CMD, SSH_LIMIT)
    lines = (r.stdout or "").splitlines()
    if r.returncode != 0 or len(lines) < 3 or not BOOT_ID.fullmatch(lines[0].strip()):
        raise Refused(f"report: exit {r.returncode}, no boot id from {HOST}")
    rep = {"boot": lines[0].strip(), "reboot_required": lines[1].strip(), "updates": lines[2].strip()}
    print(f"  boot id {rep['boot']}; /run/reboot-required: {rep['reboot_required']}; "
          f"{rep['updates']} update(s) pending")
    if rep["reboot_required"] == "yes" or rep["updates"] not in ("0", ""):
        print("  report only: this reboot carries none of them. To take them in the same window, patch d05 "
              "first, then run this")
    return rep


def busy() -> list[str]:
    try:
        return [x[1] for x in add_vm_tpm.guest_lines(HOST, add_vm_tpm.BUSY_SH) if x[0] == "busy"]
    except (build_host.Fail, subprocess.TimeoutExpired, OSError) as e:
        return [f"the busy check did not finish: {e}"]


def boot_id() -> str | None:
    """d05's boot id, or None while it does not answer."""
    try:
        r = build_host.ssh(HOST, BOOT_CMD, check=False, timeout=20)
    except (subprocess.TimeoutExpired, build_host.Fail, OSError):
        return None
    out = (r.stdout or "").strip()
    return out if r.returncode == 0 and BOOT_ID.fullmatch(out) else None


def send_reboot() -> None:
    """The reboot. SSH may end without an answer when d05 goes down (exit 255, a timeout, a dropped
    connection), and exit 0 is the command accepted: none of these is judged; the new boot id is. Any
    other exit is d05 saying no (sudo refused, say): Refused, with no wait for a boot."""
    try:
        r = build_host.ssh(HOST, REBOOT, check=False, timeout=REBOOT_LIMIT)
    except (subprocess.TimeoutExpired, build_host.Fail, OSError) as e:
        print(f"  {REBOOT}: ssh ended without an answer ({type(e).__name__})")
        return
    print(f"  {REBOOT}: ssh exit {r.returncode}")
    if r.returncode not in (0, 255):
        raise Refused(f"reboot refused by {HOST} (exit {r.returncode}); {HOST} was not rebooted")


def wait_new_boot(old: str, limit: int, start: float | None = None) -> tuple[str | None, int]:
    """Up to LIMIT s from START (time.monotonic(); default now) for a boot id other than OLD:
    (it, seconds since START), or (None, seconds since START)."""
    start = time.monotonic() if start is None else start
    while True:
        now = boot_id()
        waited = int(time.monotonic() - start)
        if now and now != old:
            return now, waited
        if waited >= limit:
            return None, waited
        time.sleep(POLL)


def wait_healthy(limit: int) -> dict:
    """Poll the three containers up to LIMIT s. Keys: healthy (bool), at (uptime s at keycloak's first
    healthy poll, or None), restarts (keycloak's last RestartCount), seen (states not healthy, in order),
    polls."""
    start, res = time.monotonic(), {"healthy": False, "at": None, "restarts": None, "seen": [], "polls": 0}
    while True:
        res["polls"] += 1
        try:
            uptime, states = container_states()
        except kh.Stop:
            uptime, states = None, None
            if "ssh: no answer" not in res["seen"]:
                res["seen"].append("ssh: no answer")
        if states is not None:
            for c in CONTAINERS:
                status, health, restarts = states.get(c, ("missing", "-", -1))
                if (status, health) != ("running", "healthy"):
                    s = f"{c.removeprefix('identity-platform-').removesuffix('-1')} {status}/{health}"
                    if s not in res["seen"]:
                        res["seen"].append(s)
                if c == KEYCLOAK:
                    res["restarts"] = restarts
                    if (status, health) == ("running", "healthy") and res["at"] is None:
                        res["at"] = int(uptime)
            if all_healthy(states):
                res["healthy"] = True
                return res
        if time.monotonic() - start >= limit:
            return res
        time.sleep(POLL)


def wait_state(before: dict, limit: int) -> list[str]:
    """Up to LIMIT s for d05's state to be BEFORE's again: what still differs."""
    start = time.monotonic()
    while True:
        try:
            diffs = add_vm_tpm.differences(before, add_vm_tpm.guest_state(HOST))
        except (build_host.Fail, subprocess.TimeoutExpired, OSError) as e:
            diffs = [f"the state read did not finish: {e}"]
        if not diffs or time.monotonic() - start >= limit:
            return diffs
        time.sleep(POLL)


# ---------------------------------------------------------------- plan and main

def plan(spec: dict, pin: str, boot_wait: int, health_wait: int) -> list[str]:
    labels = [label for label, _ in checks_list(spec, pin)]
    steps = [
        f"{HOST}: report the boot id, /run/reboot-required and the pending updates (report only)",
        f"the checks, read-only; any FAIL: refused, nothing rebooted, exit 3: " + "; ".join(labels),
        f"{HOST}: record its containers, units, failed units and ports (add_vm_tpm.py guest_state)",
        f"{HOST}: busy? (add_vm_tpm.py BUSY_SH) yes, or the check did not finish: refused, exit 3",
        f"{HOST}: the boot id again; not read, or not the report's: refused, exit 3",
        f"{HOST}: {REBOOT}; an ssh exit other than 0 or 255 (sudo said no): refused, exit 3, no wait",
        f"up to {boot_wait} s for ssh to answer with a NEW boot id (the old one is not back)",
        f"up to {health_wait} s, every {POLL} s, for keycloak-db, openldap and keycloak to be healthy; "
        f"record the states seen, keycloak's RestartCount and its seconds from the kernel's start",
        "the checks again",
        f"up to {STATE_WAIT} s for the recorded state to be back",
        "PASS: exit 0; FAIL: exit 1",
    ]
    return [f"{i}. {x}" for i, x in enumerate(steps, 1)]


def prove(spec: dict, pin: str, boot_wait: int, health_wait: int) -> int:
    build_host.step(f"report ({HOST})")
    rep = report()
    failed = run_checks(spec, pin, "before the reboot")
    if failed:
        raise Refused(f"{len(failed)} check(s) failed before the reboot ({'; '.join(failed)}): nothing was "
                      f"rebooted. Fix that first; if keycloak is down, the way back is {ROLLBACK}")
    build_host.step(f"record ({HOST})")
    try:
        before = add_vm_tpm.guest_state(HOST)
    except (build_host.Fail, subprocess.TimeoutExpired, OSError) as e:
        raise Refused(f"record: {e}") from None
    print(f"  {len(before['containers'])} containers, {len(before['units'])} units, {len(before['ports'])} ports")
    build_host.step(f"busy ({HOST})")
    why = busy()
    if why:
        raise Refused(f"{HOST} is busy: {'; '.join(why)}. Nothing was rebooted; run this again later")
    print("  not busy")
    build_host.step(f"boot id again ({HOST})")
    now = boot_id()
    if now != rep["boot"]:
        raise Refused(f"boot id now {now or 'not read'}, at the report {rep['boot']}: {HOST} may have "
                      f"rebooted during the checks. Nothing was rebooted; run this again")
    print(f"  boot id {now}, as at the report")

    build_host.step(f"reboot ({HOST})")
    sent = time.monotonic()
    send_reboot()
    build_host.step(f"back ({HOST}, up to {boot_wait} s, a new boot id)")
    new, down = wait_new_boot(rep["boot"], boot_wait, sent)
    result = [f"boot id before: {rep['boot']}"]
    fails = []
    if not new:
        fails.append(f"no new boot id in {down} s: {HOST} did not come back by ssh, or did not reboot")
        return summary(result, fails)
    print(f"  back after {down} s, boot id {new}")
    result.append(f"boot id after: {new}; ssh answered {down} s after the reboot was sent")

    build_host.step(f"healthy (up to {health_wait} s)")
    h = wait_healthy(health_wait)
    if h["at"] is not None:
        result.append(f"keycloak first seen healthy {h['at']} s after the kernel started (polled every {POLL} s)")
    result.append(f"keycloak RestartCount: {h['restarts']}")
    result.append("not healthy on the way: " + ("; ".join(h["seen"]) or "none seen"))
    if not h["healthy"]:
        fails.append(f"keycloak-db, openldap and keycloak not all healthy in {health_wait} s. If keycloak "
                     f"does not come back (OpenBao, d03's Caddy and d05's SPIRE up?), the way back is {ROLLBACK}")
        return summary(result, fails)
    fails += [f"after the reboot: {x}" for x in run_checks(spec, pin, "after the reboot")]
    build_host.step(f"state (up to {STATE_WAIT} s)")
    fails += [f"state: {d}" for d in wait_state(before, STATE_WAIT)]
    return summary(result, fails)


def summary(result: list[str], fails: list[str]) -> int:
    build_host.step("summary")
    for x in result:
        print(f"  {x}")
    for x in fails:
        print(f"  [FAIL] {x}")
    print("FAIL" if fails else f"PASS: {HOST} came back from a reboot with keycloak started through SecretSpec, "
                               f"by nobody")
    return 1 if fails else 0


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    how = p.add_mutually_exclusive_group()
    how.add_argument("--apply", action="store_true", help="reboot d05 and prove it (the operator's approval)")
    how.add_argument("--checks", action="store_true", help="the read-only checks only; no reboot")
    how.add_argument("--dry-run", action="store_true", help="print the plan; contact nothing (the default)")
    p.add_argument("--boot-wait", type=int, default=BOOT_WAIT, help=f"s for a new boot id (default {BOOT_WAIT})")
    p.add_argument("--health-wait", type=int, default=HEALTH_WAIT,
                   help=f"s for the three containers to be healthy (default {HEALTH_WAIT})")
    args = p.parse_args(argv)
    if args.boot_wait < POLL or args.health_wait < POLL:
        p.error(f"--boot-wait and --health-wait are at least {POLL}")
    try:
        spec = build_host.load_spec(HOST)
        pin = kh.keycloak_image()
        print(f"reboot_proof.py: {HOST} (VM {spec['vm']['vmid']} on {spec['vm']['node']}), keycloak {pin}")
        if args.checks:
            build_host.step(f"report ({HOST})")
            try:
                report()
            except Refused as e:
                raise kh.Stop("report", str(e).removeprefix("report: ")) from None
            failed = run_checks(spec, pin, "(read-only)")
            print("FAIL" if failed else "PASS: every check")
            return 1 if failed else 0
        for line in plan(spec, pin, args.boot_wait, args.health_wait):
            print(f"  {line}")
        if not args.apply:
            print("DRY RUN: nothing contacted")
            return 0
        if spec.get("hold"):
            raise Refused(f"{HOST} is on hold: {spec['hold']}")
        return prove(spec, pin, args.boot_wait, args.health_wait)
    except Refused as e:
        print(f"[ERROR] refused: {e}", file=sys.stderr)
        return 3
    except (kh.Stop, build_host.Fail) as e:
        print(f"[ERROR] {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
