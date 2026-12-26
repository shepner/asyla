#!/usr/bin/env python3
"""Put the image ids of d06 living-ops' collector and oauth2-proxy on d05's lists for their SPIFFE identities.

The collector reads Prometheus through Grafana and its Vikunja reader token from OpenBao (theOrg
#1638), and oauth2-proxy reads its two secrets from OpenBao, each with the JWT-SVID d06's SPIRE agent answers it (asyla #1948, theOrg #1635; theOrg living-ops
DEPLOY.md at aaf40a5d). d05's SPIRE gives each its identity (HOLDERS: spiffe://theorg.asyla.org/d06/
living-ops/collector and .../oauth2-proxy) to the container of compose project living-ops, that
service, on d06, and only while it runs an image whose id d05's hostid/image-digests.json lists for
it. This script puts both ids there. Run on the workstation, from ~/local/asyla (the value comes
from the credentials capability). The app needs no start value, only the pull token (d06/host.toml
[[app]] living-ops pull_token_env).

For a new pin (compose.yml's collector or oauth2-proxy image; README.md, A new theOrg build) or the
first move, the one command is deploy: add, the deploy, only:

    cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- \\
        python3 projects/asyla-hosts/d06/apps/living-ops/living_ops_holder.py deploy [--dry-run]

add and only stay for a step-by-step run (add needs the pull token, only needs no value):

    cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- \\
        python3 projects/asyla-hosts/d06/apps/living-ops/living_ops_holder.py add [--dry-run]
    cd ~/local/asyla && python3 projects/asyla-hosts/d06/apps/living-ops/living_ops_holder.py only [--dry-run]

add:
1. images: `living-ops.sh images` on d06, with the registry pull token over SSH stdin (build_host.py's
   own helpers): it pulls the images d06 lacks and lists compose.yml's. The list must hold this repo's
   compose.yml collector and oauth2-proxy images exactly, else d06's scripts tree is not this change:
   merge it, install master on d06 (the bootstrap command it prints), then run this again.
2. image-id: `living-ops.sh image-id SERVICE` on d06 for each holder (no token, no pull):
   sha256:<64 hex>. Both ids are read before d05 is contacted.
3. holder-image add: `workload-identity.sh holder-image add SPIFFE_ID ID` on d05 for each holder, its
   lines shown as they come: d05 accepts this image too, next to any it listed before. Nothing secret
   goes to d05.

only:
1. verify: `living-ops.sh verify` on d06 (no token), its lines shown when it ends. It must exit 0 and
   print both holders' lines (each starting its VERIFY_OK): the collector runs compose.yml's image, is
   healthy, and wrote data.json since its start with Prometheus read through Grafana by its SPIFFE
   identity (check_collector); oauth2-proxy runs compose.yml's image, is healthy, and its launcher
   read its secrets from OpenBao by its SPIFFE identity (check_proxy); and the web's sign-in gate is
   shut (check_web: verify exits 1 otherwise). Else nothing goes to d05.
2. image-id: as in add.
3. holder-image only: `workload-identity.sh holder-image only SPIFFE_ID ID` on d05 for each holder:
   from then on neither may have another image.

deploy (the order, for a new pin):
1. the pull token must be set before anything runs (build_host.app_env).
2. add, as above. A holder's first image on d05's list shuts out every other image, the one that runs
   included, so the new image must be listed before d06 starts it. A failed add: nothing is built.
3. the deploy: `build_host.py d06 build --only apps --app living-ops --apply`, run here with this
   process's environment, its lines shown as they come. A failed deploy: Stop, only does not run; d05
   accepts the old images and the new ones, so either runs.
4. only, as above (its verify first).

Every failure is one [ERROR] line naming the step, and exit 1. No value is ever printed or on a command
line. --dry-run prints the plan and contacts nothing. A compact copy of
d06/apps/communications/relay_holder.py, for two holders.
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

HOST, APP = "d06", "living-ops"
# Per compose.yml service: its SPIFFE ID (the same as d05's hostid/spiffe-roles.json holder: the test
# checks), its image as compose.yml must write it (theOrg's date-time tag and the registry digest), and
# the start of living-ops.sh verify's line once it is proven on that identity. In this order.
HOLDERS = {
    "collector": {
        "spiffe_id": "spiffe://theorg.asyla.org/d06/living-ops/collector",
        "image": "living-ops-collector",
        "verify_ok": "[INFO] collector reads Prometheus through Grafana by its SPIFFE identity",
    },
    "oauth2-proxy": {
        "spiffe_id": "spiffe://theorg.asyla.org/d06/living-ops/oauth2-proxy",
        "image": "living-ops-oauth2-proxy",
        "verify_ok": "[INFO] oauth2-proxy read its secrets from OpenBao by its SPIFFE identity",
    },
}
SERVICES = tuple(HOLDERS)
HOLDER_HOST, HOLDER_APP = "d05", "workload-identity"
# As relay_holder.py: d05's holder-image waits for its lock, then `add` up to 180 s for SPIRE's server.
HOLDER_LOCK_WAIT = 60
HOLDER_TIMEOUT = {"add": 285, "only": 90}   # s
IMAGES_TIMEOUT = 900      # s: `images` pulls what d06 lacks
IMAGE_ID_TIMEOUT = 60     # s: local only
# s: verify waits up to LIVING_OPS_WAIT_S (180 s) each for the collector, oauth2-proxy and the web,
# then four requests of up to 15 s to the edge.
VERIFY_TIMEOUT = 720

COMPOSE = HERE / "compose.yml"
DIGEST = re.compile(r"sha256:[0-9a-f]{64}")


def pin_ref(service: str) -> re.Pattern:
    return re.compile(rf"gitea\.asyla\.org/theorg/{re.escape(HOLDERS[service]['image'])}:[0-9]{{14}}"
                      rf"@sha256:[0-9a-f]{{64}}")


def pin_form(service: str) -> str:
    return f"gitea.asyla.org/theorg/{HOLDERS[service]['image']}:<14 digits>@sha256:<64 hex>"


class Stop(Exception):
    """A step failed: nothing after it runs."""

    def __init__(self, step: str, msg: str):
        super().__init__(f"{step}: {msg}")
        self.step = step


def service_image(service: str, compose: Path = COMPOSE) -> str:
    """SERVICE's image as this repo's compose.yml writes it; it must be pinned (pin_ref)."""
    current, image = "", ""
    for line in compose.read_text().splitlines():
        m = re.match(r"^  ([a-z0-9-]+):$", line)
        if m:
            current = m.group(1)
        elif not line.startswith(" ") and line.strip():
            current = ""
        elif current == service and line.startswith("    image: "):
            image = line.split(":", 1)[1].strip()
            break
    if not pin_ref(service).fullmatch(image):
        raise Stop("compose.yml", f"{compose}: the {service} image {image[:200]!r} is not {pin_form(service)}")
    return image


def pins(compose: Path = COMPOSE) -> dict[str, str]:
    """Each holder's image, as compose.yml pins it."""
    return {s: service_image(s, compose) for s in SERVICES}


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


def pull_images(spec: dict, want: dict[str, str]) -> None:
    """add, step 1: `living-ops.sh images` on d06 with the pull token over stdin; it must list every
    pin in WANT."""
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
    for service, pin in want.items():
        if pin not in images:
            raise Stop(step, f"{HOST} does not list this repo's {service} image ({pin.split('@')[0]}@...): "
                             f"{HOST}'s scripts tree is not this change. Merge it, then install master on "
                             f"{HOST}: {bootstrap_hint(HOST)}; then run this again")
    print(f"  {len(images)} image(s) ready on {HOST}, the pins of {' and '.join(want)} among them")


def image_id(spec: dict, service: str) -> str:
    """Step 2: `living-ops.sh image-id SERVICE` on d06: sha256:<64 hex>, else Stop."""
    step = f"image-id ({APP}.sh image-id {service} on {HOST})"
    r = ssh(step, HOST, f"{app_script(spec)} image-id {service}", IMAGE_ID_TIMEOUT)
    no_script(step, r)
    out, err = r.stdout or "", r.stderr or ""
    if "Usage" in out or "Usage" in err:
        raise Stop(step, f"exit {r.returncode}, its usage: {HOST}'s scripts tree is older than this change. "
                         f"Install master on {HOST}: {bootstrap_hint(HOST)}")
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode}: {err.strip()[-500:]}; nothing went to {HOLDER_HOST}")
    image = out.strip()
    if not DIGEST.fullmatch(image):
        raise Stop(step, f"{image[:24]!r} is not sha256:<64 hex>: {HOST}'s scripts tree is not this change. "
                         f"Install master on {HOST}: {bootstrap_hint(HOST)}")
    print(f"  the {service}'s image on {HOST}: {image}")
    return image


def image_ids(spec: dict) -> dict[str, str]:
    """Step 2 for every holder, in order, before d05 is contacted."""
    return {s: image_id(spec, s) for s in SERVICES}


def run_verify(spec: dict) -> None:
    """only, step 1: `living-ops.sh verify` on d06, captured, then its lines shown; it must exit 0 and
    print a line starting each holder's VERIFY_OK."""
    step = f"verify ({APP}.sh verify on {HOST})"
    print(f"  its lines come when it ends (it waits up to {VERIFY_TIMEOUT} s)", flush=True)
    r = ssh(step, HOST, f"{app_script(spec)} verify", VERIFY_TIMEOUT)
    no_script(step, r)
    out, err = r.stdout or "", r.stderr or ""
    for text, stream in ((out, sys.stdout), (err, sys.stderr)):
        stream.write(text + ("\n" if text and not text.endswith("\n") else ""))
        stream.flush()
    left = f"nothing went to {HOLDER_HOST}, which still accepts every image it lists for {' and '.join(SERVICES)}"
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode} (its lines are above); {left}")
    lines = out.splitlines()
    missing = [s for s in SERVICES if not any(ln.startswith(HOLDERS[s]["verify_ok"]) for ln in lines)]
    if missing:
        raise Stop(step, "exit 0 without the line(s) "
                         + ", ".join(repr(HOLDERS[s]["verify_ok"]) for s in missing)
                         + f": {' and '.join(missing)} not proven on the SPIFFE identity; {left}")


def holder_image(how: str, service: str, image: str, done: list[str]) -> None:
    """Step 3: `workload-identity.sh holder-image add|only SPIFFE_ID IMAGE_ID` on d05, streamed. DONE:
    what d05 already took in this run (named in a Stop)."""
    step = f"holder-image {how} {service} ({HOLDER_APP}.sh on {HOLDER_HOST})"
    before = f"; done before it: {'; '.join(done)}" if done else ""
    sys.stdout.flush()
    r = ssh(step, HOLDER_HOST, f"WORKLOAD_IDENTITY_LOCK_WAIT={HOLDER_LOCK_WAIT} {holder_script()} "
                               f"holder-image {how} {HOLDERS[service]['spiffe_id']} {image}",
            HOLDER_TIMEOUT[how], stream=True)
    if r.returncode == 2:   # its usage
        raise Stop(step, f"exit 2: {HOLDER_HOST}'s scripts tree is older than this repo's master. Install master "
                         f"on {HOLDER_HOST}: {bootstrap_hint(HOLDER_HOST)}{before}")
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode} (its lines are above){before}")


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
    left = (f"only did not run: {HOLDER_HOST} accepts both images for {' and '.join(SERVICES)}, the old ones "
            f"and the new ones, so either runs. Fix it, then run deploy again, or the build and then "
            f"`living_ops_holder.py only`")
    sys.stdout.flush()
    sys.stderr.flush()
    try:
        r = subprocess.run(build_argv(spec), env=dict(os.environ))
    except OSError as e:
        raise Stop(step, f"{e}; {left}")
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode} (its lines are above); {left}")


def plan(how: str, spec: dict, want: dict[str, str]) -> list[str]:
    """The steps HOW takes, one line each, as they run (no value of any secret)."""
    s = app_script(spec)

    def d05(h: str, service: str) -> str:
        return (f"{HOLDER_HOST}: WORKLOAD_IDENTITY_LOCK_WAIT={HOLDER_LOCK_WAIT} {holder_script()} holder-image "
                f"{h} {HOLDERS[service]['spiffe_id']} <{service} id>")

    ids = [f"{HOST}: {s} image-id {x} -> <{x} id>, sha256:<64 hex>" for x in SERVICES]
    add = ([f"{HOST}: {s} images (the pull token over SSH stdin); it must list {' and '.join(want.values())}"]
           + ids + [d05("add", x) for x in SERVICES])
    oks = " and ".join(repr(HOLDERS[x]["verify_ok"]) for x in SERVICES)
    only = ([f"{HOST}: {s} verify; it must exit 0 and print {oks}..., else nothing goes to {HOLDER_HOST}"]
            + ids + [d05("only", x) for x in SERVICES])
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


def add(spec: dict, want: dict[str, str]) -> dict[str, str]:
    build_host.step("images")
    pull_images(spec, want)
    build_host.step("image-id")
    ids = image_ids(spec)
    done: list[str] = []
    for service in SERVICES:
        build_host.step(f"holder-image add {service}")
        holder_image("add", service, ids[service], done)
        print(f"[INFO] {HOLDER_HOST} accepts {ids[service]} for the {service} too")
        done.append(f"{HOLDER_HOST} accepts {ids[service]} for the {service} too")
    return ids


def only(spec: dict) -> dict[str, str]:
    build_host.step("verify")
    run_verify(spec)
    build_host.step("image-id")
    ids = image_ids(spec)
    done: list[str] = []
    for service in SERVICES:
        build_host.step(f"holder-image only {service}")
        holder_image("only", service, ids[service], done)
        print(f"[INFO] {HOLDER_HOST} accepts only {ids[service]} for the {service}")
        done.append(f"{HOLDER_HOST} accepts only {ids[service]} for the {service}")
    return ids


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("how", choices=["add", "only", "deploy"],
                   help="deploy: add, the deploy, only, for a new pin or the first move; add: before a "
                        "deploy of a new pin; only: after a verify that passed")
    p.add_argument("--dry-run", action="store_true", help="print the plan; contact nothing")
    args = p.parse_args(argv)
    try:
        spec = build_host.load_spec(HOST)
        want = pins()
        print(f"living_ops_holder.py {args.how}: {' and '.join(SERVICES)} on {HOST}")
        for service, pin in want.items():
            print(f"  {service}: {HOLDERS[service]['spiffe_id']}, image {pin}")
        for line in plan(args.how, spec, want):
            print(f"  {line}")
        if args.dry_run:
            print("DRY RUN: nothing contacted")
            return 0
        if args.how == "add":
            add(spec, want)
            print(f"Next: deploy (build_host.py {HOST} build --only apps --app {APP} --apply), then "
                  f"`living_ops_holder.py only` once its verify passed")
        elif args.how == "only":
            only(spec)
        else:
            check_start_values(spec)
            add(spec, want)
            build_host.step(f"deploy ({APP} on {HOST})")
            run_build(spec)
            only(spec)
    except (Stop, build_host.Fail) as e:
        print(f"[ERROR] {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
