#!/usr/bin/env python3
"""Put the image id of d06 living-ops' collector on d05's list for its SPIFFE identity.

The collector reads Prometheus through Grafana with the JWT-SVID d06's SPIRE agent answers it
(asyla #1948; theOrg living-ops DEPLOY.md at 044cc56). d05's SPIRE gives its identity,
spiffe://theorg.asyla.org/d06/living-ops/collector, to the container of compose project living-ops,
service collector, on d06, and only while it runs an image whose id d05's hostid/image-digests.json
lists for it. This script puts the id there. Run on the workstation, from ~/local/asyla (the value
comes from the credentials capability). The app needs no start value, only the pull token
(d06/host.toml [[app]] living-ops pull_token_env).

For a new pin (compose.yml's collector image; README.md, A new theOrg commit) or the first move, the
one command is deploy: add, the deploy, only:

    cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- \\
        python3 projects/asyla-hosts/d06/apps/living-ops/living_ops_holder.py deploy [--dry-run]

add and only stay for a step-by-step run (add needs the pull token, only needs no value):

    cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- \\
        python3 projects/asyla-hosts/d06/apps/living-ops/living_ops_holder.py add [--dry-run]
    cd ~/local/asyla && python3 projects/asyla-hosts/d06/apps/living-ops/living_ops_holder.py only [--dry-run]

add:
1. images: `living-ops.sh images` on d06, with the registry pull token over SSH stdin (build_host.py's
   own helpers): it pulls the images d06 lacks and lists compose.yml's. The list must hold this repo's
   compose.yml collector image exactly, else d06's scripts tree is not this change: merge it, install
   master on d06 (the bootstrap command it prints), then run this again.
2. image-id: `living-ops.sh image-id collector` on d06 (no token, no pull): sha256:<64 hex>.
3. holder-image add: `workload-identity.sh holder-image add SPIFFE_ID ID` on d05, its lines shown as
   they come: d05 accepts this image too, next to any it listed before. Nothing secret goes to d05.

only:
1. verify: `living-ops.sh verify` on d06 (no token), its lines shown when it ends. It must exit 0 and
   print the line starting VERIFY_OK: the collector runs compose.yml's image, is healthy, and wrote
   data.json since its start with Prometheus read through Grafana by its SPIFFE identity
   (check_collector). Else nothing goes to d05.
2. image-id: as in add.
3. holder-image only: `workload-identity.sh holder-image only SPIFFE_ID ID` on d05: from then on the
   collector may have no other image.

deploy (the order, for a new pin):
1. the pull token must be set before anything runs (build_host.app_env).
2. add, as above. A holder's first image on d05's list shuts out every other image, the one that runs
   included, so the new image must be listed before d06 starts it. A failed add: nothing is built.
3. the deploy: `build_host.py d06 build --only apps --app living-ops --apply`, run here with this
   process's environment, its lines shown as they come. A failed deploy: Stop, only does not run; d05
   accepts both images, the old one and the new one, so either runs.
4. only, as above (its verify first).

Every failure is one [ERROR] line naming the step, and exit 1. No value is ever printed or on a command
line. --dry-run prints the plan and contacts nothing. A compact copy of
d06/apps/communications/relay_holder.py for one service.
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

HOST, APP, SERVICE = "d06", "living-ops", "collector"
# The same as the d06 living-ops collector holder in d05's hostid/spiffe-roles.json (the test checks).
SPIFFE_ID = "spiffe://theorg.asyla.org/d06/living-ops/collector"
# The collector's image as compose.yml must write it: theOrg's commit tag and the registry digest.
PIN_REF = re.compile(r"gitea\.asyla\.org/theorg/living-ops-collector:[0-9a-f]{40}@sha256:[0-9a-f]{64}")
PIN_FORM = "gitea.asyla.org/theorg/living-ops-collector:<40 hex>@sha256:<64 hex>"
# The start of living-ops.sh verify's line once the collector is proven on its SPIFFE identity.
VERIFY_OK = "[INFO] collector reads Prometheus through Grafana by its SPIFFE identity"
HOLDER_HOST, HOLDER_APP = "d05", "workload-identity"
# As relay_holder.py: d05's holder-image waits for its lock, then `add` up to 180 s for SPIRE's server.
HOLDER_LOCK_WAIT = 60
HOLDER_TIMEOUT = {"add": 285, "only": 90}   # s
IMAGES_TIMEOUT = 900      # s: `images` pulls what d06 lacks
IMAGE_ID_TIMEOUT = 60     # s: local only
VERIFY_TIMEOUT = 600      # s: verify waits up to 180 s for the collector and 180 s for the web

COMPOSE = HERE / "compose.yml"
DIGEST = re.compile(r"sha256:[0-9a-f]{64}")


class Stop(Exception):
    """A step failed: nothing after it runs."""

    def __init__(self, step: str, msg: str):
        super().__init__(f"{step}: {msg}")
        self.step = step


def collector_image(compose: Path = COMPOSE) -> str:
    """The collector's image as this repo's compose.yml writes it; it must be pinned (PIN_REF)."""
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


def no_script(step: str, r: subprocess.CompletedProcess) -> None:
    """Exit 127 on d06: no living-ops.sh there (the first move before d06's bootstrap): Stop, naming
    the command that installs it."""
    if r.returncode == 127:
        raise Stop(step, f"exit 127: {HOST} has no {APP}.sh, its scripts tree is older than this change. "
                         f"Merge it, then install master on {HOST}: {bootstrap_hint(HOST)}; nothing went to "
                         f"{HOLDER_HOST}")


def pull_images(spec: dict, pin: str) -> None:
    """add, step 1: `living-ops.sh images` on d06 with the pull token over stdin; it must list PIN."""
    step = f"images ({APP}.sh images on {HOST})"
    try:
        pairs = build_host.app_env(spec, app_of(spec), start=False)
    except build_host.Fail as e:
        raise Stop(step, str(e))
    values = [v for _, v in pairs]
    cmd, stdin = build_host.env_command(pairs, f"{app_script(spec)} images")
    r = ssh(step, HOST, cmd, IMAGES_TIMEOUT, stdin=stdin)
    no_script(step, r)
    if r.returncode != 0:
        tail = redact(r.stderr or "", values)[-2000:]   # redact, then cut: no half value
        sys.stderr.write(tail + ("\n" if tail and not tail.endswith("\n") else ""))
        raise Stop(step, f"exit {r.returncode} (its lines are above); nothing went to {HOLDER_HOST}")
    images = [ln.strip() for ln in (r.stdout or "").splitlines() if ln.strip()]
    if pin not in images:
        raise Stop(step, f"{HOST} does not list this repo's {SERVICE} image ({pin.split('@')[0]}@...): {HOST}'s "
                         f"scripts tree is not this change. Merge it, then install master on {HOST}: "
                         f"{bootstrap_hint(HOST)}; then run this again")
    print(f"  {len(images)} image(s) ready on {HOST}, the {SERVICE}'s pin among them")


def image_id(spec: dict) -> str:
    """Step 2: `living-ops.sh image-id collector` on d06: sha256:<64 hex>, else Stop."""
    step = f"image-id ({APP}.sh image-id {SERVICE} on {HOST})"
    r = ssh(step, HOST, f"{app_script(spec)} image-id {SERVICE}", IMAGE_ID_TIMEOUT)
    no_script(step, r)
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
    print(f"  the {SERVICE}'s image on {HOST}: {image}")
    return image


def run_verify(spec: dict) -> None:
    """only, step 1: `living-ops.sh verify` on d06, captured, then its lines shown; it must exit 0 and
    print a line starting VERIFY_OK."""
    step = f"verify ({APP}.sh verify on {HOST})"
    print(f"  its lines come when it ends (it waits up to {VERIFY_TIMEOUT} s)", flush=True)
    r = ssh(step, HOST, f"{app_script(spec)} verify", VERIFY_TIMEOUT)
    no_script(step, r)
    out, err = r.stdout or "", r.stderr or ""
    for text, stream in ((out, sys.stdout), (err, sys.stderr)):
        stream.write(text + ("\n" if text and not text.endswith("\n") else ""))
        stream.flush()
    left = f"nothing went to {HOLDER_HOST}, which still accepts every image it lists for the {SERVICE}"
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode} (its lines are above); {left}")
    if not any(ln.startswith(VERIFY_OK) for ln in out.splitlines()):
        raise Stop(step, f"exit 0 without the line {VERIFY_OK!r}: the {SERVICE} is not proven on its "
                         f"SPIFFE identity; {left}")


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
    """build_host.py starting the app only (its phase: apps, or late when after_external)."""
    phase = "late" if app_of(spec).get("after_external") else "apps"
    return [sys.executable, str(REPO / "scripts/build_host.py"), HOST, "build", "--only", phase,
            "--app", APP, "--apply"]


def check_start_values(spec: dict) -> None:
    """deploy, step 1: the pull token (and any start_env) set here, before anything runs."""
    try:
        build_host.app_env(spec, app_of(spec), start=True)
    except build_host.Fail as e:
        raise Stop("start values", f"{e}; nothing was contacted")


def run_build(spec: dict) -> None:
    """deploy, step 3: build_host.py with this process's environment, its lines as they come."""
    step = f"deploy (build_host.py {HOST} --app {APP})"
    left = (f"only did not run: {HOLDER_HOST} accepts both images for the {SERVICE}, the old one and the new "
            f"one, so either runs. Fix it, then run deploy again, or the build and then "
            f"`living_ops_holder.py only`")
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
        build = " ".join(["build_host.py"] + build_argv(spec)[2:])
        steps = ([f"here: the pull token ({app_of(spec).get('pull_token_env')}) must be set"]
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
    print(f"[INFO] {HOLDER_HOST} accepts {image} for the {SERVICE} too")
    return image


def only(spec: dict) -> str:
    build_host.step("verify")
    run_verify(spec)
    build_host.step("image-id")
    image = image_id(spec)
    build_host.step("holder-image only")
    holder_image("only", image)
    print(f"[INFO] {HOLDER_HOST} accepts only {image} for the {SERVICE}")
    return image


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("how", choices=["add", "only", "deploy"],
                   help="deploy: add, the deploy, only, for a new pin or the first move; add: before a "
                        "deploy of a new pin; only: after a verify that passed")
    p.add_argument("--dry-run", action="store_true", help="print the plan; contact nothing")
    args = p.parse_args(argv)
    try:
        spec = build_host.load_spec(HOST)
        pin = collector_image()
        print(f"living_ops_holder.py {args.how}: {SERVICE} on {HOST} ({SPIFFE_ID}), image {pin}")
        for line in plan(args.how, spec, pin):
            print(f"  {line}")
        if args.dry_run:
            print("DRY RUN: nothing contacted")
            return 0
        if args.how == "add":
            add(spec, pin)
            print(f"Next: deploy (build_host.py {HOST} build --only apps --app {APP} --apply), then "
                  f"`living_ops_holder.py only` once its verify passed")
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
