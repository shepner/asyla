#!/usr/bin/env python3
"""Put the image id of a d06 communications service on d05's list for its SPIFFE identity.

Two services of d06's communications sign in to OpenBao by their SPIFFE identities: the mail relay
(asyla #1861) and vector, for its Loki password (theOrg #1892). --service picks one: mail-relay (the
default) or vector. d05's SPIRE gives a service's identity to the container of compose project
communications, that service, on d06, and only while it runs an image whose id d05's
hostid/image-digests.json lists for it. This script puts the id there. Run on the workstation, from
~/local/asyla (the values come from the credentials capability).

When both services' pins in compose.yml move, as in Renovate's merge requests (README.md, Mail relay, A
new pin), run three steps once d06 has the new scripts:
1. --service vector add
2. deploy (the mail relay's add, the whole app, only)
3. --service vector only
deploy for one service recreates the other too, on an image d05 does not list, and that one gets no
identity: hence step 1.

When one service's pin moves alone, or for its first move, the one command is deploy: add, the deploy,
only. Its names are
d06/host.toml [[app]] communications pull_token_env and start_env, for either service (the deploy is
the whole app's). Add a start_env_optional pair (the Staff workers' NATS users) only once its OpenBao
record exists: credentials.py exec refuses a name whose record is missing, and none of the four
existed on 2026-12-05 (asyla #1861), when d06's NATS users.conf named webhook-mq alone. The command
(with `--service vector` before deploy for vector):

    cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN \\
        COMMS_POSTGRES_PASSWORD COMMS_NATS_WEBHOOK_MQ_USERNAME COMMS_NATS_WEBHOOK_MQ_PASSWORD \\
        COMMS_CHAT_API_TOKEN COMMS_VIKUNJA_WEBHOOK_SECRET COMMS_CHAT_OIDC_CLIENT_SECRET \\
        -- \\
        python3 projects/asyla-hosts/d06/apps/communications/relay_holder.py deploy [--dry-run]

add and only stay for a step-by-step run (add needs only the pull token, only needs no value):

    cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- \\
        python3 projects/asyla-hosts/d06/apps/communications/relay_holder.py add [--dry-run]
    cd ~/local/asyla && python3 projects/asyla-hosts/d06/apps/communications/relay_holder.py only [--dry-run]

SERVICE below is the service --service picks; SERVICES has its SPIFFE ID, the form its image in
compose.yml must take (pinned by digest) and its VERIFY_OK line.

add:
1. images: `communications.sh images` on d06, with the registry pull token over SSH stdin (build_host.py's
   own helpers): it pulls the images d06 lacks and lists compose.yml's. The list must hold this repo's
   compose.yml SERVICE image exactly, else d06's scripts tree is not this change: merge it, install
   master on d06 (the bootstrap command it prints), then run this again.
2. image-id: `communications.sh image-id SERVICE` on d06 (no token, no pull): the id of that image,
   sha256:<64 hex>.
3. holder-image add: `workload-identity.sh holder-image add SPIFFE_ID ID` on d05, its lines shown as they
   come: d05 accepts this image too, next to any it listed before. No token and no secret goes to d05.

only:
1. verify: `communications.sh verify` on d06 (no token), its lines shown when it ends (it waits up to
   VERIFY_TIMEOUT). It must exit 0 and print the line starting SERVICE's VERIFY_OK. For mail-relay:
   the relay runs compose.yml's image, holds a current login by its SPIFFE identity and passes its
   probe (check_relay). For vector: it runs compose.yml's image and is healthy, so SecretSpec got its
   password and started Vector, and its log since that start holds no refusal (check_vector). Its exit
   0 alone is not enough: verify only warns, and exits 0, when the service has no container. Else
   nothing goes to d05.
2. image-id: as in add.
3. holder-image only: `workload-identity.sh holder-image only SPIFFE_ID ID` on d05: from then on the
   service may have no other image.

deploy (the order, for a new pin):
1. start values: every start_env name must be set before anything runs (build_host.app_env).
2. add, as above. A holder's first image on d05's list shuts out every other image, the one that runs
   included, so the new image must be listed before d06 starts it. A failed add: nothing is built.
3. the deploy: `build_host.py d06 build --only apps --app communications --apply`, run here with this
   process's environment (the pull token and the start values credentials.py exec put there), its
   lines shown as they come (deploy_role.py start_argv). A failed deploy: Stop, only does not run; d05
   accepts both images, the old one and the new one, so either runs.
4. only, as above (its verify first).
`add` leaves d05 accepting both images, the old one and the new one, so either can run until `only`.

Every failure is one [ERROR] line naming the step, and exit 1. No value is ever printed or on a command
line. --dry-run prints the plan and contacts nothing.
"""
from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]                      # asyla-hosts
sys.path.insert(0, str(REPO / "scripts"))
import build_host  # noqa: E402

HOST, APP = "d06", "communications"
# Per service: its SPIFFE ID, the same as the d06 communications holder of that service in d05's
# hostid/spiffe-roles.json (the test checks); its image as compose.yml must write it (pinned by
# digest), with the same in words for an error; and the start of communications.sh verify's line for
# it running on its SPIFFE identity (check_relay, check_vector). Without that line it is not proven:
# verify warns and exits 0 when it is not deployed.
SERVICES = {
    "mail-relay": {
        "spiffe_id": "spiffe://theorg.asyla.org/d06/communications/mail-relay",
        "pin_ref": r"gitea\.asyla\.org/theorg/communications-mail-relay:[0-9]{14}@sha256:[0-9a-f]{64}",
        "pin_form": "gitea.asyla.org/theorg/communications-mail-relay:<14 digits>@sha256:<64 hex>",
        "verify_ok": "[INFO] mail-relay healthy, signed in by its SPIFFE identity",
    },
    "vector": {
        "spiffe_id": "spiffe://theorg.asyla.org/d06/communications/vector",
        "pin_ref": r"gitea\.asyla\.org/theorg/communications-vector-spiffe:[0-9]{14}@sha256:[0-9a-f]{64}",
        "pin_form": "gitea.asyla.org/theorg/communications-vector-spiffe:<14 digits>@sha256:<64 hex>",
        "verify_ok": "[INFO] vector started by SecretSpec",
    },
}
DEFAULT_SERVICE = "mail-relay"
HOLDER_HOST, HOLDER_APP = "d05", "workload-identity"
# d05's `holder-image` first waits for the app's lock (deploy_role.py HOLDER_LOCK_WAIT); `add` then
# waits up to 180 s for SPIRE's server. The limits leave room for SSH and the writing, so d05's own
# [ERROR] line comes first (deploy_role.py HOLDER_TIMEOUT).
HOLDER_LOCK_WAIT = 60
HOLDER_TIMEOUT = {"add": 285, "only": 90}   # s
IMAGES_TIMEOUT = 900      # s: `images` pulls what d06 lacks
IMAGE_ID_TIMEOUT = 60     # s: local only
VERIFY_TIMEOUT = 900      # s: verify waits for chat-api (180 s), vector (90 s) and the relay (60 s)

COMPOSE = HERE / "compose.yml"
DIGEST = re.compile(r"sha256:[0-9a-f]{64}")

# The service this run is for, and its values from SERVICES: set by use() (main, from --service).
SERVICE = SPIFFE_ID = PIN_FORM = VERIFY_OK = ""
PIN_REF = re.compile("")


def use(service: str) -> None:
    """Make SERVICE and its values from SERVICES the ones every step below uses."""
    global SERVICE, SPIFFE_ID, PIN_REF, PIN_FORM, VERIFY_OK
    s = SERVICES[service]
    SERVICE, SPIFFE_ID, PIN_FORM, VERIFY_OK = service, s["spiffe_id"], s["pin_form"], s["verify_ok"]
    PIN_REF = re.compile(s["pin_ref"])


use(DEFAULT_SERVICE)


class Stop(Exception):
    """A step failed: nothing after it runs."""

    def __init__(self, step: str, msg: str):
        super().__init__(f"{step}: {msg}")
        self.step = step


def relay_image(compose: Path = COMPOSE) -> str:
    """SERVICE's image as this repo's compose.yml writes it; it must be pinned by digest (PIN_REF)."""
    service, image = "", ""
    for line in compose.read_text().splitlines():
        m = re.match(r"^  ([a-z0-9-]+):$", line)
        if m:
            service = m.group(1)
        elif not line.startswith(" ") and line.strip():
            service = ""
        elif service == SERVICE and line.startswith("    image: "):
            image = line.split(":", 1)[1].strip()
            break
    if not PIN_REF.fullmatch(image):
        raise Stop("compose.yml", f"{compose}: the {SERVICE} image {image[:200]!r} is not {PIN_FORM}")
    return image


def app_of(spec: dict) -> dict:
    for a in spec.get("app", []):
        if a["name"] == APP:
            return a
    raise Stop("host.toml", f"{HOST}/host.toml has no [[app]] {APP}")


def app_script(spec: dict) -> str:
    return build_host.app_script(spec["apps_tree"], APP)


def holder_script() -> str:
    return build_host.app_script(HOLDER_HOST, HOLDER_APP)


def bootstrap_hint(host: str) -> str:
    """The command that installs master's scripts tree on HOST (build_host.py phase_bootstrap)."""
    return (f"cd ~/local/asyla && python3 core/tools/credentials.py exec ASYLA_HOSTS_DEPLOY_USER "
            f"ASYLA_HOSTS_DEPLOY_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py {host} build "
            f"--only bootstrap --apply")


def redact(text: str, values: list[str]) -> str:
    for v in values:
        if v:
            text = text.replace(v, "...")
    return text


def ssh(step: str, host: str, command: str, limit: int, **kw) -> subprocess.CompletedProcess:
    """build_host.ssh, unchecked; no end in LIMIT s or no SSH: Stop."""
    try:
        return build_host.ssh(host, command, check=False, timeout=limit, **kw)
    except subprocess.TimeoutExpired:
        raise Stop(step, f"no end on {host} in {limit} s")
    except (build_host.Fail, OSError) as e:
        raise Stop(step, f"{host}: {e}")


def pull_images(spec: dict, pin: str) -> None:
    """add, step 1: `communications.sh images` on d06 with the pull token over stdin; it must list PIN."""
    step = f"images ({APP}.sh images on {HOST})"
    try:
        pairs = build_host.app_env(spec, app_of(spec), start=False)
    except build_host.Fail as e:
        raise Stop(step, str(e))
    values = [v for _, v in pairs]
    cmd, stdin = build_host.env_command(pairs, f"{app_script(spec)} images")
    r = ssh(step, HOST, cmd, IMAGES_TIMEOUT, stdin=stdin)
    if r.returncode != 0:
        tail = redact(r.stderr or "", values)[-2000:]   # redact, then cut: no half value
        sys.stderr.write(tail + ("\n" if tail and not tail.endswith("\n") else ""))
        raise Stop(step, f"exit {r.returncode} (its lines are above); nothing went to {HOLDER_HOST}")
    images = [ln.strip() for ln in (r.stdout or "").splitlines() if ln.strip()]
    if pin not in images:
        raise Stop(step, f"{HOST} does not list this repo's {SERVICE} image ({pin.split('@')[0]}@...): {HOST}'s "
                         f"scripts tree is not this change. Merge it, then install master on {HOST}: "
                         f"{bootstrap_hint(HOST)}; then run this again")
    print(f"  {len(images)} image(s) ready on {HOST}, {SERVICE}'s pin among them")


def image_id(spec: dict) -> str:
    """Step 2: `communications.sh image-id SERVICE` on d06: sha256:<64 hex>, else Stop."""
    step = f"image-id ({APP}.sh image-id {SERVICE} on {HOST})"
    r = ssh(step, HOST, f"{app_script(spec)} image-id {SERVICE}", IMAGE_ID_TIMEOUT)
    out, err = r.stdout or "", r.stderr or ""
    if "Usage" in out or "Usage" in err:
        raise Stop(step, f"exit {r.returncode}, its usage: {HOST}'s scripts tree is older than this change. "
                         f"Install master on {HOST}: {bootstrap_hint(HOST)}")
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode}: {err.strip()[-500:]}")
    image = out.strip()
    if not DIGEST.fullmatch(image):
        raise Stop(step, f"{image[:24]!r} is not sha256:<64 hex>: {HOST}'s scripts tree is not this change. "
                         f"Install master on {HOST}: {bootstrap_hint(HOST)}")
    print(f"  {SERVICE}'s image on {HOST}: {image}")
    return image


def run_verify(spec: dict) -> None:
    """only, step 1: `communications.sh verify` on d06, captured, then its lines shown; it must exit 0
    and print a line starting VERIFY_OK."""
    step = f"verify ({APP}.sh verify on {HOST})"
    print(f"  its lines come when it ends (it waits up to {VERIFY_TIMEOUT} s)", flush=True)
    r = ssh(step, HOST, f"{app_script(spec)} verify", VERIFY_TIMEOUT)
    out, err = r.stdout or "", r.stderr or ""
    for text, stream in ((out, sys.stdout), (err, sys.stderr)):
        stream.write(text + ("\n" if text and not text.endswith("\n") else ""))
        stream.flush()
    left = f"nothing went to {HOLDER_HOST}, which still accepts every image it lists for {SERVICE}"
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode} (its lines are above); {left}")
    if not any(ln.startswith(VERIFY_OK) for ln in out.splitlines()):
        raise Stop(step, f"exit 0 without the line {VERIFY_OK!r}: {SERVICE} is not proven healthy on its "
                         f"SPIFFE identity (not deployed?); {left}")


def holder_image(how: str, image: str) -> None:
    """Step 3: `workload-identity.sh holder-image add|only SPIFFE_ID IMAGE_ID` on d05, streamed."""
    step = f"holder-image {how} ({HOLDER_APP}.sh on {HOLDER_HOST})"
    sys.stdout.flush()
    r = ssh(step, HOLDER_HOST, f"WORKLOAD_IDENTITY_LOCK_WAIT={HOLDER_LOCK_WAIT} {holder_script()} "
                               f"holder-image {how} {SPIFFE_ID} {image}", HOLDER_TIMEOUT[how], stream=True)
    if r.returncode == 2:   # its usage
        raise Stop(step, f"exit 2: {HOLDER_HOST}'s scripts tree is older than this repo's master. Install master "
                         f"on {HOLDER_HOST}: {bootstrap_hint(HOLDER_HOST)}")
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode} (its lines are above)")


def build_argv(spec: dict) -> list[str]:
    """build_host.py starting the app only (its phase: apps, or late when after_external), as
    deploy_role.py start_argv."""
    phase = "late" if app_of(spec).get("after_external") else "apps"
    return [sys.executable, str(REPO / "scripts/build_host.py"), HOST, "build", "--only", phase,
            "--app", APP, "--apply"]


def self_command(how: str) -> str:
    """This script's command line for HOW and SERVICE, as a next step names it."""
    svc = "" if SERVICE == DEFAULT_SERVICE else f"--service {SERVICE} "
    return f"relay_holder.py {svc}{how}"


def check_start_values(spec: dict) -> None:
    """deploy, step 1: the pull token and every start_env name set here, before anything runs."""
    try:
        build_host.app_env(spec, app_of(spec), start=True)
    except build_host.Fail as e:
        raise Stop("start values", f"{e}; nothing was contacted")


def run_build(spec: dict) -> None:
    """deploy, step 3: build_host.py with this process's environment, its lines as they come."""
    step = f"deploy (build_host.py {HOST} --app {APP})"
    left = (f"only did not run: {HOLDER_HOST} accepts both images for {SERVICE}, the old one and the new one, "
            f"so either runs. Fix it, then run deploy again, or the build and then `{self_command('only')}`")
    sys.stdout.flush()
    sys.stderr.flush()
    try:
        r = subprocess.run(build_argv(spec), env=dict(os.environ))
    except OSError as e:
        raise Stop(step, f"{e}; {left}")
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode} (its lines are above); {left}")


def plan(how: str, spec: dict, pin: str) -> list[str]:
    """The steps HOW takes, one line each, as they run (no value of any secret)."""
    s = app_script(spec)

    def d05(h: str) -> str:
        return f"WORKLOAD_IDENTITY_LOCK_WAIT={HOLDER_LOCK_WAIT} {holder_script()} holder-image {h} {SPIFFE_ID} <id>"

    image_id_line = f"{HOST}: {s} image-id {SERVICE} -> <id>, sha256:<64 hex>"
    add = [f"{HOST}: {s} images (the pull token over SSH stdin); it must list {pin}",
           image_id_line, f"{HOLDER_HOST}: {d05('add')}"]
    only = [f"{HOST}: {s} verify; it must exit 0 and print {VERIFY_OK!r}..., else nothing goes to "
            f"{HOLDER_HOST}", image_id_line, f"{HOLDER_HOST}: {d05('only')}"]
    if how == "add":
        steps = add
    elif how == "only":
        steps = only
    else:
        a = app_of(spec)
        build = " ".join(["build_host.py"] + build_argv(spec)[2:])
        steps = ([f"here: the pull token and start_env {', '.join(a.get('start_env', []))} must be set "
                  f"(start_env_optional: each that is set is passed)"]
                 + [f"add: {x}" for x in add]
                 + [f"here: {build}, with this environment; it fails: stop, {HOLDER_HOST} accepts both images"]
                 + [f"only: {x}" for x in only])
    return [f"{i}. {x}" for i, x in enumerate(steps, 1)]


def add(spec: dict, pin: str) -> str:
    build_host.step("images")
    pull_images(spec, pin)
    build_host.step("image-id")
    image = image_id(spec)
    build_host.step("holder-image add")
    holder_image("add", image)
    print(f"[INFO] {HOLDER_HOST} accepts {image} for {SERVICE} too")
    return image


def only(spec: dict) -> str:
    build_host.step("verify")
    run_verify(spec)
    build_host.step("image-id")
    image = image_id(spec)
    build_host.step("holder-image only")
    holder_image("only", image)
    print(f"[INFO] {HOLDER_HOST} accepts only {image} for {SERVICE}")
    return image


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("how", choices=["add", "only", "deploy"],
                   help="deploy: add, the deploy, only, for a new pin or the first move; add: before a "
                        "deploy of a new pin; only: after a verify that passed")
    p.add_argument("--service", choices=list(SERVICES), default=DEFAULT_SERVICE,
                   help=f"the communications service whose image id d05 lists (default {DEFAULT_SERVICE})")
    p.add_argument("--dry-run", action="store_true", help="print the plan; contact nothing")
    args = p.parse_args(argv)
    use(args.service)
    try:
        spec = build_host.load_spec(HOST)
        pin = relay_image()
        print(f"{self_command(args.how)}: {SERVICE} on {HOST} ({SPIFFE_ID}), image {pin}")
        for line in plan(args.how, spec, pin):
            print(f"  {line}")
        if args.dry_run:
            print("DRY RUN: nothing contacted")
            return 0
        if args.how == "add":
            add(spec, pin)
            print(f"Next: deploy (build_host.py {HOST} build --only apps --app {APP} --apply), then "
                  f"`{self_command('only')}` once its verify passed")
        elif args.how == "only":
            only(spec)
        else:
            check_start_values(spec)
            add(spec, pin)
            build_host.step(f"deploy ({APP} on {HOST})")
            run_build(spec)
            only(spec)
    except (Stop, build_host.Fail) as e:
        print(f"[ERROR] {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
