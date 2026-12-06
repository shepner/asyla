#!/usr/bin/env python3
"""Put d05's Keycloak image id on d05's list for its SPIFFE identity (theOrg #1716).

Keycloak starts through SecretSpec: it signs in to OpenBao by its SPIFFE identity and reads its
database password there (compose.keycloak-spiffe.yml). d05's SPIRE gives that identity to the
container of compose project identity-platform, service keycloak, on d05, and only while it runs an
image whose id d05's hostid/image-digests.json lists for it. This script puts the id there. Run on
the workstation, from ~/local/asyla (the values come from the credentials capability).

For a new pin (compose.keycloak-spiffe.yml's keycloak image; README.md, Keycloak through
SecretSpec) or the first move, the one command is deploy: add, the deploy, only. Its names are
d05/host.toml [[app]] identity-platform pull_token_env and start_env (empty since theOrg #1891:
up takes no value, so the pull token is the only one). The command:

    cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- \\
        python3 projects/asyla-hosts/d05/apps/identity-platform/keycloak_holder.py deploy [--dry-run]

add and only stay for a step-by-step run (add needs only the pull token, only needs no value):

    cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- \\
        python3 projects/asyla-hosts/d05/apps/identity-platform/keycloak_holder.py add [--dry-run]
    cd ~/local/asyla && python3 projects/asyla-hosts/d05/apps/identity-platform/keycloak_holder.py only [--dry-run]

add:
1. images: `identity-platform.sh images` on d05, with the registry pull token over SSH stdin
   (build_host.py's own helpers): it pulls every image d05 lacks, the keycloak-spiffe one included.
   Its list names the default services' images only, so it is not checked for the pin; its exit 0 is.
2. image-id: `identity-platform.sh image-id keycloak` on d05 (no token, no pull): the id of the image
   the merged compose config names for keycloak, sha256:<64 hex>. It must equal the pin's digest
   (d05's image store is containerd's, whose image id is the index digest the pin names), else d05's
   scripts tree is not this change: merge it, install master on d05 (the bootstrap command it prints),
   then run this again.
3. holder-image add: `workload-identity.sh holder-image add SPIFFE_ID ID` on d05, its lines shown as
   they come: d05 accepts this image too, next to any it listed before. No token and no secret goes
   to workload-identity.

only:
1. verify: `identity-platform.sh verify` on d05 (no token), its lines shown when it ends (it waits up
   to VERIFY_TIMEOUT). It must exit 0 and print the line VERIFY_OK: keycloak is healthy, runs the
   compose keycloak image and holds no database password or token in its environment. Its exit 0
   alone is not enough: verify checks keycloak's SecretSpec start only once the cutover is done.
   Else nothing goes to workload-identity.
2. image-id: as in add.
3. holder-image only: `workload-identity.sh holder-image only SPIFFE_ID ID` on d05: from then on
   keycloak may have no other image.

deploy (the order, for a new pin):
1. start values: the pull token and every start_env name (none since theOrg #1891) must be set
   before anything runs (build_host.app_env).
2. add, as above. A holder's first image on d05's list shuts out every other image, the one that runs
   included, so the new image must be listed before d05 starts it. A failed add: nothing is built.
3. the deploy: `build_host.py d05 build --only apps --app identity-platform --apply`, run here with
   this process's environment (the pull token and the start values credentials.py exec put there),
   its lines shown as they come (deploy_role.py start_argv). d05 is not disposable, but build_host.py
   asks --confirm only for a VM recreate or a destroy, not for --only apps. Its post-cutover `up`
   (no --no-deps) recreates keycloak and openldap too: openldap's image is
   identity-platform-openldap:${IDENTITY_PLATFORM_TAG}, and a new pin moves that tag. So sign-in is
   down once, for keycloak's start plus openldap's restart; if openldap is not healthy in time,
   `up --wait` fails after keycloak was recreated. A failed deploy: Stop, only does not run. d05
   accepts both images, but keycloak may be down (restarting over and over) if SPIRE, OpenBao (role
   spiffe-identity-platform-keycloak, policy identity-platform-d05-keycloak) or the record fails; the
   way back is README.md's rollback (revert, bootstrap, deploy).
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

HOST, APP, SERVICE = "d05", "identity-platform", "keycloak"
# The same as the d05 identity-platform keycloak holder in d05's hostid/spiffe-roles.json (the test checks).
SPIFFE_ID = "spiffe://theorg.asyla.org/d05/identity-platform/keycloak"
HOLDER_HOST, HOLDER_APP = "d05", "workload-identity"
# d05's `holder-image` first waits for the app's lock (deploy_role.py HOLDER_LOCK_WAIT); `add` then
# waits up to 180 s for SPIRE's server. The limits leave room for SSH and the writing, so d05's own
# [ERROR] line comes first (deploy_role.py HOLDER_TIMEOUT).
HOLDER_LOCK_WAIT = 60
HOLDER_TIMEOUT = {"add": 285, "only": 90}   # s
IMAGES_TIMEOUT = 900      # s: `images` pulls what d05 lacks
IMAGE_ID_TIMEOUT = 60     # s: local only
VERIFY_TIMEOUT = 900      # s: verify waits for keycloak's health
# identity-platform.sh verify's line, exactly, for a keycloak that is healthy and started through
# SecretSpec. Without it keycloak is not proven: verify exits 0 before the cutover too.
VERIFY_OK = "[INFO] keycloak healthy, started through SecretSpec by its SPIFFE identity"

OVERRIDE = HERE / "compose.keycloak-spiffe.yml"
DIGEST = re.compile(r"sha256:[0-9a-f]{64}")
PIN_REF = re.compile(r"gitea\.asyla\.org/theorg/identity-platform-keycloak-spiffe:[0-9a-f]{40}@sha256:[0-9a-f]{64}")


class Stop(Exception):
    """A step failed: nothing after it runs."""

    def __init__(self, step: str, msg: str):
        super().__init__(f"{step}: {msg}")
        self.step = step


def keycloak_image(compose: Path = OVERRIDE) -> str:
    """The keycloak service's image as this repo's compose.keycloak-spiffe.yml writes it; it must be
    pinned by digest."""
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
        raise Stop(compose.name, f"{compose}: the {SERVICE} image {image[:200]!r} is not "
                                 "gitea.asyla.org/theorg/identity-platform-keycloak-spiffe:<40 hex>@sha256:<64 hex>")
    return image


def pin_digest(pin: str) -> str:
    """The pin's sha256:<64 hex>: on d05's containerd image store, the image id `image-id` reports."""
    return pin.split("@", 1)[1]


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


def pull_images(spec: dict) -> None:
    """add, step 1: `identity-platform.sh images` on d05 with the pull token over stdin; it must exit 0.
    Its list names the default services' images only (not keycloak-spiffe's): image-id checks the pin."""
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
        raise Stop(step, f"exit {r.returncode} (its lines are above); nothing went to {HOLDER_APP}")
    images = [ln.strip() for ln in (r.stdout or "").splitlines() if ln.strip()]
    print(f"  images on {HOST}: pulled what was missing; {len(images)} default image(s) listed")


def image_id(spec: dict, pin: str) -> str:
    """Step 2: `identity-platform.sh image-id keycloak` on d05: sha256:<64 hex>, the pin's digest, else Stop."""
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
    if image != pin_digest(pin):
        raise Stop(step, f"{image} is not the pin's digest {pin_digest(pin)}: {HOST}'s scripts tree is not "
                         f"this change, or its image store is not containerd's (whose image id is the index "
                         f"digest). Merge it, then install master on {HOST}: {bootstrap_hint(HOST)}; then "
                         f"run this again")
    print(f"  {SERVICE}'s image on {HOST}: {image}, the pin's digest")
    return image


def run_verify(spec: dict) -> None:
    """only, step 1: `identity-platform.sh verify` on d05, captured, then its lines shown; it must exit 0
    and print the line VERIFY_OK."""
    step = f"verify ({APP}.sh verify on {HOST})"
    print(f"  its lines come when it ends (it waits up to {VERIFY_TIMEOUT} s)", flush=True)
    r = ssh(step, HOST, f"{app_script(spec)} verify", VERIFY_TIMEOUT)
    out, err = r.stdout or "", r.stderr or ""
    for text, stream in ((out, sys.stdout), (err, sys.stderr)):
        stream.write(text + ("\n" if text and not text.endswith("\n") else ""))
        stream.flush()
    left = f"nothing went to {HOLDER_APP}, which still accepts every image it lists for {SERVICE}"
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode} (its lines are above); {left}")
    if not any(ln.rstrip() == VERIFY_OK for ln in out.splitlines()):
        raise Stop(step, f"exit 0 without the line {VERIFY_OK!r}: keycloak is not proven started through "
                         f"SecretSpec by its SPIFFE identity (cutover not done, or not deployed?); {left}")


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
    deploy_role.py start_argv. No --confirm: build_host.py asks it only for a VM recreate or a destroy."""
    phase = "late" if app_of(spec).get("after_external") else "apps"
    return [sys.executable, str(REPO / "scripts/build_host.py"), HOST, "build", "--only", phase,
            "--app", APP, "--apply"]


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
            f"but {SERVICE} may be down (restarting over and over) if SPIRE, OpenBao (role "
            f"spiffe-identity-platform-keycloak, policy identity-platform-d05-keycloak) or the record "
            f"failed. Fix it, then run deploy again, or the build and then `keycloak_holder.py only`; "
            f"or go back: README.md, Keycloak through SecretSpec, Rollback (revert, bootstrap, deploy)")
    sys.stdout.flush()
    sys.stderr.flush()
    try:
        r = subprocess.run(build_argv(spec), check=False, env=dict(os.environ))
    except OSError as e:
        raise Stop(step, f"{e}; {left}")
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode} (its lines are above); {left}")


def plan(how: str, spec: dict, pin: str) -> list[str]:
    """The steps HOW takes, one line each, as they run (no value of any secret)."""
    s = app_script(spec)

    def d05(h: str) -> str:
        return f"WORKLOAD_IDENTITY_LOCK_WAIT={HOLDER_LOCK_WAIT} {holder_script()} holder-image {h} {SPIFFE_ID} <id>"

    image_id_line = f"{HOST}: {s} image-id {SERVICE} -> <id>; it must be {pin_digest(pin)}"
    add = [f"{HOST}: {s} images (the pull token over SSH stdin); it must exit 0",
           image_id_line, f"{HOLDER_HOST}: {d05('add')}"]
    only = [(f"{HOST}: {s} verify; it must exit 0 and print {VERIFY_OK!r}, else nothing goes to "
             f"{HOLDER_APP}"), image_id_line, f"{HOLDER_HOST}: {d05('only')}"]
    if how == "add":
        steps = add
    elif how == "only":
        steps = only
    else:
        a = app_of(spec)
        build = " ".join(["build_host.py"] + build_argv(spec)[2:])
        start = a.get("start_env", [])
        values = f"the pull token and start_env {', '.join(start)}" if start else "the pull token (start_env is empty)"
        steps = ([f"here: {values} must be set"]
                 + [f"add: {x}" for x in add]
                 + [f"here: {build}, with this environment; it fails: stop, {HOLDER_HOST} accepts both images, "
                    f"but {SERVICE} may be down (README.md rollback)"]
                 + [f"only: {x}" for x in only])
    return [f"{i}. {x}" for i, x in enumerate(steps, 1)]


def add(spec: dict, pin: str) -> str:
    build_host.step("images")
    pull_images(spec)
    build_host.step("image-id")
    image = image_id(spec, pin)
    build_host.step("holder-image add")
    holder_image("add", image)
    print(f"[INFO] {HOLDER_HOST} accepts {image} for {SERVICE} too")
    return image


def only(spec: dict, pin: str) -> str:
    build_host.step("verify")
    run_verify(spec)
    build_host.step("image-id")
    image = image_id(spec, pin)
    build_host.step("holder-image only")
    holder_image("only", image)
    print(f"[INFO] {HOLDER_HOST} accepts only {image} for {SERVICE}")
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
        pin = keycloak_image()
        print(f"keycloak_holder.py {args.how}: {SERVICE} on {HOST} ({SPIFFE_ID}), image {pin}")
        for line in plan(args.how, spec, pin):
            print(f"  {line}")
        if args.dry_run:
            print("DRY RUN: nothing contacted")
            return 0
        if args.how == "add":
            add(spec, pin)
            print(f"Next: deploy (build_host.py {HOST} build --only apps --app {APP} --apply), then "
                  f"`keycloak_holder.py only` once its verify passed")
        elif args.how == "only":
            only(spec, pin)
        else:
            check_start_values(spec)
            add(spec, pin)
            build_host.step(f"deploy ({APP} on {HOST})")
            run_build(spec)
            only(spec, pin)
    except (Stop, build_host.Fail) as e:
        print(f"[ERROR] {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
