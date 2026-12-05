#!/usr/bin/env python3
"""Put d06's mail relay's image id on d05's list for its SPIFFE identity (asyla #1861).

The mail relay signs in to OpenBao by its SPIFFE identity. d05's SPIRE gives that identity to the
container of compose project communications, service mail-relay, on d06, and only while it runs an
image whose id d05's hostid/image-digests.json lists for it. This script puts the id there. Run on
the workstation, from ~/local/asyla (the pull token comes from the credentials capability):

    cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- \\
        python3 projects/asyla-hosts/d06/apps/communications/relay_holder.py add|only [--dry-run]

add:
1. images: `communications.sh images` on d06, with the registry pull token over SSH stdin (build_host.py's
   own helpers): it pulls the images d06 lacks and lists compose.yml's. The list must hold this repo's
   compose.yml mail-relay image exactly, else d06's scripts tree is not this change: merge it, install
   master on d06 (the bootstrap command it prints), then run this again.
2. image-id: `communications.sh image-id mail-relay` on d06 (no token, no pull): the id of that image,
   sha256:<64 hex>.
3. holder-image add: `workload-identity.sh holder-image add SPIFFE_ID ID` on d05, its lines shown as they
   come: d05 accepts this image too, next to any it listed before. No token and no secret goes to d05.

only:
1. verify: `communications.sh verify` on d06 (no token), its lines shown as they come. It must pass: the
   relay runs compose.yml's image, holds a current login by its SPIFFE identity and passes its probe.
   Else nothing goes to d05.
2. image-id: as in add.
3. holder-image only: `workload-identity.sh holder-image only SPIFFE_ID ID` on d05: from then on the
   relay may have no other image.

The order, for a new pin (compose.yml's mail-relay image; README.md, Mail relay):
- `add` before the deploy. A holder's first image on d05's list shuts out every other image, the one
  that runs included, so the new image must be listed before d06 starts it;
- the deploy: `cd ~/local/asyla && python3 core/tools/credentials.py exec ... -- python3
  projects/asyla-hosts/scripts/build_host.py d06 build --only apps --app communications --apply`;
- `only` after a verify that passed (`only` runs that verify first itself).
`add` leaves d05 accepting both images, the old one and the new one, so either can run until `only`.

Every failure is one [ERROR] line naming the step, and exit 1. The pull token is never printed and never
on a command line. --dry-run prints the plan and contacts nothing.
"""
from __future__ import annotations

import argparse
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]                      # asyla-hosts
sys.path.insert(0, str(REPO / "scripts"))
import build_host  # noqa: E402

HOST, APP, SERVICE = "d06", "communications", "mail-relay"
# The same as the d06 communications mail-relay holder in d05's hostid/spiffe-roles.json (the test checks).
SPIFFE_ID = "spiffe://theorg.asyla.org/d06/communications/mail-relay"
HOLDER_HOST, HOLDER_APP = "d05", "workload-identity"
# d05's `holder-image` first waits for the app's lock (deploy_role.py HOLDER_LOCK_WAIT); `add` then
# waits up to 180 s for SPIRE's server. The limits leave room for SSH and the writing, so d05's own
# [ERROR] line comes first (deploy_role.py HOLDER_TIMEOUT).
HOLDER_LOCK_WAIT = 60
HOLDER_TIMEOUT = {"add": 285, "only": 90}   # s
IMAGES_TIMEOUT = 900      # s: `images` pulls what d06 lacks
IMAGE_ID_TIMEOUT = 60     # s: local only
VERIFY_TIMEOUT = 900      # s: verify waits for chat-api (180 s) and the relay (60 s)

COMPOSE = HERE / "compose.yml"
DIGEST = re.compile(r"sha256:[0-9a-f]{64}")
PIN_REF = re.compile(r"gitea\.asyla\.org/theorg/communications-mail-relay:[0-9a-f]{40}@sha256:[0-9a-f]{64}")


class Stop(Exception):
    """A step failed: nothing after it runs."""

    def __init__(self, step: str, msg: str):
        super().__init__(f"{step}: {msg}")
        self.step = step


def relay_image(compose: Path = COMPOSE) -> str:
    """The mail-relay service's image as this repo's compose.yml writes it; it must be pinned by digest."""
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
        raise Stop("compose.yml", f"{compose}: the {SERVICE} image {image[:200]!r} is not "
                                  "gitea.asyla.org/theorg/communications-mail-relay:<40 hex>@sha256:<64 hex>")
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
    """Step 2: `communications.sh image-id mail-relay` on d06: sha256:<64 hex>, else Stop."""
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
    """only, step 1: `communications.sh verify` on d06, streamed; it must pass."""
    step = f"verify ({APP}.sh verify on {HOST})"
    sys.stdout.flush()
    r = ssh(step, HOST, f"{app_script(spec)} verify", VERIFY_TIMEOUT, stream=True)
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode} (its lines are above); nothing went to {HOLDER_HOST}, which "
                         f"still accepts every image it lists for {SERVICE}")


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


def plan(how: str, spec: dict, pin: str) -> list[str]:
    """The steps HOW takes, one line each, as they run (no value of the token)."""
    s = app_script(spec)
    d05 = f"WORKLOAD_IDENTITY_LOCK_WAIT={HOLDER_LOCK_WAIT} {holder_script()} holder-image {how} {SPIFFE_ID} <id>"
    first = (f"1. {HOST}: {s} images (the pull token over SSH stdin); it must list {pin}" if how == "add" else
             f"1. {HOST}: {s} verify; it must pass, else nothing goes to {HOLDER_HOST}")
    return [first, f"2. {HOST}: {s} image-id {SERVICE} -> <id>, sha256:<64 hex>", f"3. {HOLDER_HOST}: {d05}"]


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("how", choices=["add", "only"],
                   help="add: before a deploy of a new pin; only: after a verify that passed")
    p.add_argument("--dry-run", action="store_true", help="print the plan; contact nothing")
    args = p.parse_args(argv)
    try:
        spec = build_host.load_spec(HOST)
        pin = relay_image()
        print(f"relay_holder.py {args.how}: {SERVICE} on {HOST} ({SPIFFE_ID}), image {pin}")
        for line in plan(args.how, spec, pin):
            print(f"  {line}")
        if args.dry_run:
            print("DRY RUN: nothing contacted")
            return 0
        if args.how == "add":
            build_host.step("images")
            pull_images(spec, pin)
        else:
            build_host.step("verify")
            run_verify(spec)
        build_host.step("image-id")
        image = image_id(spec)
        build_host.step(f"holder-image {args.how}")
        holder_image(args.how, image)
    except Stop as e:
        print(f"[ERROR] {e}", file=sys.stderr)
        return 1
    except build_host.Fail as e:
        print(f"[ERROR] {e}", file=sys.stderr)
        return 1
    if args.how == "add":
        print(f"[INFO] {HOLDER_HOST} accepts {image} for {SERVICE} too. Next: deploy (build_host.py {HOST} build "
              f"--only apps --app {APP} --apply), then `relay_holder.py only` once its verify passed")
    else:
        print(f"[INFO] {HOLDER_HOST} accepts only {image} for {SERVICE}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
