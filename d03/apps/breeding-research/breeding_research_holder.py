#!/usr/bin/env python3
"""Put the image id of d03 breeding-research's intake-page on d05's list for its SPIFFE identity.

intake-page (the dog-info page) reads its backend key from OpenBao with the JWT-SVID d03's SPIRE agent
answers it (asyla #2272; the breeding-research repo's app/intake_spiffe.py). d05's SPIRE gives it its
identity (spiffe://theorg.asyla.org/d03/breeding-research/intake-page) as the container of compose project
breeding-research, service intake-page, on d03, and once d05's hostid/image-digests.json lists an image for
it, only while it runs an image whose id is listed there. This script puts the id there. Run on the
workstation, from ~/local/asyla.

intake-page's image line in compose.yml takes a registry digest pin, apart from the other services'
(which follow `latest`; the operator's decision, #2272): d03's CI builds and tags `latest` on d03 before
its tests, so only a pin names the registry's image, and only a pin can be listed. Until that line holds
one, this script refuses.

For a new pin (compose.yml's intake-page image; README.md, "The dog-info page") or the first move, the one
command is deploy: add, the deploy, only. None of them needs a value:

    cd ~/local/asyla && python3 projects/asyla-hosts/d03/apps/breeding-research/breeding_research_holder.py deploy [--dry-run]

add and only stay for a step-by-step run:

    cd ~/local/asyla && python3 projects/asyla-hosts/d03/apps/breeding-research/breeding_research_holder.py add [--dry-run]
    cd ~/local/asyla && python3 projects/asyla-hosts/d03/apps/breeding-research/breeding_research_holder.py only [--dry-run]

add:
1. images: `breeding-research.sh images` on d03 (no value: d03 pulls with its own registry login): it
   pulls the images d03 lacks, and the intake-page pin every time (so it has its digest name there and
   the registry still has it), and lists compose.yml's. The list must hold this repo's compose.yml
   intake-page pin exactly, else d03's scripts tree is not this change: merge it, install master on d03
   (the bootstrap command it prints), then run this again.
2. image-id: `breeding-research.sh image-id intake-page` on d03 (no pull): sha256:<64 hex>, and it must be
   the pin's own digest (Docker 29's containerd store; d03 ran 29.10.1 on 2026-12-15).
3. holder-image add: `workload-identity.sh holder-image add SPIFFE_ID ID` on d05, its lines shown as they
   come: d05 accepts this image too, next to any it listed before. Nothing secret goes to d05.

only:
1. verify: `breeding-research.sh intake-verify` on d03, its lines shown when it ends. It must exit 0 and
   print a line starting VERIFY_OK: intake-page runs compose.yml's pinned image, is healthy, compose gives
   it INTAKE_SECRETS=spiffe, and its /healthz says saving "ready" (it read the backend key from OpenBao by
   its SPIFFE identity). Else nothing goes to d05.
2. image-id: as in add.
3. holder-image only: `workload-identity.sh holder-image only SPIFFE_ID ID` on d05: from then on
   intake-page may have no other image.

deploy (the order, for a new pin):
1. add, as above. A holder's first image on d05's list shuts out every other image, the one that runs
   included, so the new image must be listed before d03 starts it. A failed add: nothing starts.
2. the deploy: `breeding-research.sh intake-up` on d03, its lines shown when it ends: intake-page alone is
   recreated on the pin (`compose up -d --no-deps --pull never intake-page`, up's compose file and project);
   no other service moves and nothing is pulled. Not build_host.py's `--only apps`: that runs `up`, whose
   whole-project `compose up -d` would move breeding-research, intake-backend and the jobs onto any
   untested :latest d03's CI left there. No value: intake-page's compose entries hold none, so no start
   value (d03/host.toml start_env) is sent. A failed deploy: Stop, only does not run; d05 accepts the old
   image and the new one, so either runs.
3. only, as above (its verify first).

Every failure is one [ERROR] line naming the step, and exit 1. No value is ever printed or on a command
line. --dry-run prints the plan and contacts nothing. d06/apps/living-ops/living_ops_holder.py for one
holder.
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

HOST, APP = "d03", "breeding-research"
SERVICE = "intake-page"
# The same as theOrg secrets-vault policies/spiffe.toml's holder d03/breeding-research/intake-page (and
# the repo's app/intake_spiffe.py SPIFFE_ID).
SPIFFE_ID = "spiffe://theorg.asyla.org/d03/breeding-research/intake-page"
# The start of breeding-research.sh intake-verify's line once intake-page is proven on its identity.
VERIFY_OK = "[INFO] intake-page read its backend key from OpenBao by its SPIFFE identity"
HOLDER_HOST, HOLDER_APP = "d05", "workload-identity"
# As living_ops_holder.py: d05's holder-image waits for its lock, then `add` up to 180 s for SPIRE's server.
HOLDER_LOCK_WAIT = 60
HOLDER_TIMEOUT = {"add": 285, "only": 90}   # s
IMAGES_TIMEOUT = 900      # s: `images` pulls what d03 lacks
IMAGE_ID_TIMEOUT = 60     # s: local only
INTAKE_UP_TIMEOUT = 300   # s: one service recreated, its image already there (no pull)
# s: intake-verify waits up to BREEDING_RESEARCH_INTAKE_WAIT_S (240 s) for intake-page healthy and its
# saving "ready" together.
VERIFY_TIMEOUT = 420

COMPOSE = HERE / "compose.yml"
DIGEST = re.compile(r"sha256:[0-9a-f]{64}")
# The registry's image, by digest; a commit tag before it is allowed (docker pulls by the digest).
PIN_REF = re.compile(r"gitea\.asyla\.org/personal/breeding-research(?::[0-9a-f]{40})?@(sha256:[0-9a-f]{64})")
PIN_FORM = "gitea.asyla.org/personal/breeding-research[:<40 hex>]@sha256:<64 hex>"


class Stop(Exception):
    """A step failed: nothing after it runs."""

    def __init__(self, step: str, msg: str):
        super().__init__(f"{step}: {msg}")
        self.step = step


def pin(compose: Path | None = None) -> str:
    """intake-page's image as this repo's compose.yml writes it; it must be pinned (PIN_REF)."""
    compose = compose or COMPOSE
    current, image = "", ""
    for line in compose.read_text().splitlines():
        m = re.match(r"^  ([a-z0-9-]+):$", line)
        if m:
            current = m.group(1)
        elif not line.startswith(" ") and line.strip():
            current = ""
        elif current == SERVICE and line.startswith("    image: "):
            image = line.split(":", 1)[1].strip()
            break
    if not PIN_REF.fullmatch(image):
        raise Stop("compose.yml", f"{compose}: the {SERVICE} image {image[:200]!r} is not pinned by registry "
                                  f"digest ({PIN_FORM}); pin it there first")
    return image


def pin_digest(image: str) -> str:
    return PIN_REF.fullmatch(image).group(1)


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


def old_tree(step: str, r: subprocess.CompletedProcess, left: str = f"nothing went to {HOLDER_HOST}") -> None:
    """Exit 127 (no breeding-research.sh), or its usage (a switch it does not have): d03's scripts tree is
    older than this change: Stop, naming the command that installs master there."""
    if r.returncode == 127 or "Usage" in (r.stdout or "") or "Usage" in (r.stderr or ""):
        raise Stop(step, f"exit {r.returncode}: {HOST}'s {APP}.sh is older than this change. Merge it, then "
                         f"install master on {HOST}: {bootstrap_hint(HOST)}; {left}")


def pull_images(spec: dict, want: str) -> None:
    """add, step 1: `breeding-research.sh images` on d03 (any pull token over stdin; today none); it must
    list WANT."""
    step = f"images ({APP}.sh images on {HOST})"
    try:
        pairs = build_host.app_env(spec, app_of(spec), start=False)
    except build_host.Fail as e:
        raise Stop(step, str(e))
    values = [v for _, v in pairs]
    cmd, stdin = build_host.env_command(pairs, f"{app_script(spec)} images")
    r = ssh(step, HOST, cmd, IMAGES_TIMEOUT, stdin=stdin)
    old_tree(step, r)
    if r.returncode != 0:
        tail = redact(r.stderr or "", values)[-2000:]   # redact, then cut: no half value
        sys.stderr.write(tail + ("\n" if tail and not tail.endswith("\n") else ""))
        raise Stop(step, f"exit {r.returncode} (its lines are above); nothing went to {HOLDER_HOST}")
    images = [ln.strip() for ln in (r.stdout or "").splitlines() if ln.strip()]
    if want not in images:
        raise Stop(step, f"{HOST} does not list this repo's {SERVICE} image ({want}): {HOST}'s scripts tree "
                         f"is not this change. Merge it, then install master on {HOST}: {bootstrap_hint(HOST)}; "
                         f"then run this again")
    print(f"  {len(images)} image(s) ready on {HOST}, the {SERVICE} pin among them")


def image_id(spec: dict, want: str) -> str:
    """Step 2: `breeding-research.sh image-id intake-page` on d03: sha256:<64 hex>, the digest of WANT
    (the pin), else Stop."""
    step = f"image-id ({APP}.sh image-id {SERVICE} on {HOST})"
    r = ssh(step, HOST, f"{app_script(spec)} image-id {SERVICE}", IMAGE_ID_TIMEOUT)
    old_tree(step, r)
    out, err = r.stdout or "", r.stderr or ""
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode}: {err.strip()[-500:]}; nothing went to {HOLDER_HOST}")
    image = out.strip()
    if not DIGEST.fullmatch(image):
        raise Stop(step, f"{image[:24]!r} is not sha256:<64 hex>: {HOST}'s scripts tree is not this change. "
                         f"Install master on {HOST}: {bootstrap_hint(HOST)}")
    if image != pin_digest(want):
        raise Stop(step, f"{image} is not the pin's digest {pin_digest(want)}: {HOST}'s compose.yml is not this "
                         f"repo's, or its image store is not containerd's; nothing went to {HOLDER_HOST}")
    print(f"  the {SERVICE}'s image on {HOST}: {image}")
    return image


def run_verify(spec: dict) -> None:
    """only, step 1: `breeding-research.sh intake-verify` on d03, captured, then its lines shown; it must
    exit 0 and print a line starting VERIFY_OK."""
    step = f"verify ({APP}.sh intake-verify on {HOST})"
    print(f"  its lines come when it ends (it waits up to {VERIFY_TIMEOUT} s)", flush=True)
    r = ssh(step, HOST, f"{app_script(spec)} intake-verify", VERIFY_TIMEOUT)
    out, err = r.stdout or "", r.stderr or ""
    for text, stream in ((out, sys.stdout), (err, sys.stderr)):
        stream.write(text + ("\n" if text and not text.endswith("\n") else ""))
        stream.flush()
    old_tree(step, r)
    left = f"nothing went to {HOLDER_HOST}, which still accepts every image it lists for the {SERVICE}"
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode} (its lines are above); {left}")
    if not any(ln.startswith(VERIFY_OK) for ln in out.splitlines()):
        raise Stop(step, f"exit 0 without the line {VERIFY_OK!r}: the {SERVICE} is not proven on its SPIFFE "
                         f"identity; {left}")


def holder_image(how: str, image: str) -> None:
    """Step 3: `workload-identity.sh holder-image add|only SPIFFE_ID IMAGE_ID` on d05, streamed."""
    step = f"holder-image {how} {SERVICE} ({HOLDER_APP}.sh on {HOLDER_HOST})"
    sys.stdout.flush()
    r = ssh(step, HOLDER_HOST, f"WORKLOAD_IDENTITY_LOCK_WAIT={HOLDER_LOCK_WAIT} {holder_script()} "
                               f"holder-image {how} {SPIFFE_ID} {image}",
            HOLDER_TIMEOUT[how], stream=True)
    if r.returncode == 2:   # its usage
        raise Stop(step, f"exit 2: {HOLDER_HOST}'s scripts tree is older than this repo's master. Install master "
                         f"on {HOLDER_HOST}: {bootstrap_hint(HOLDER_HOST)}")
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode} (its lines are above)")


def run_intake_up(spec: dict) -> None:
    """deploy, step 2: `breeding-research.sh intake-up` on d03 (intake-page alone, --no-deps, no pull; no
    value), captured, then its lines shown."""
    step = f"deploy ({APP}.sh intake-up on {HOST})"
    left = (f"only did not run: {HOLDER_HOST} accepts both images for the {SERVICE}, the old one and the new "
            f"one, so either runs. Fix it, then run deploy again, or `{APP}.sh intake-up` on {HOST} and then "
            f"`breeding_research_holder.py only`")
    r = ssh(step, HOST, f"{app_script(spec)} intake-up", INTAKE_UP_TIMEOUT)
    out, err = r.stdout or "", r.stderr or ""
    for text, stream in ((out, sys.stdout), (err, sys.stderr)):
        stream.write(text + ("\n" if text and not text.endswith("\n") else ""))
        stream.flush()
    old_tree(step, r, left)
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode} (its lines are above); {left}")


def plan(how: str, spec: dict, want: str) -> list[str]:
    """The steps HOW takes, one line each, as they run (no value of any secret)."""
    s = app_script(spec)

    def d05(h: str) -> str:
        return (f"{HOLDER_HOST}: WORKLOAD_IDENTITY_LOCK_WAIT={HOLDER_LOCK_WAIT} {holder_script()} holder-image "
                f"{h} {SPIFFE_ID} <{SERVICE} id>")

    ids = f"{HOST}: {s} image-id {SERVICE} -> <{SERVICE} id>, {pin_digest(want)}"
    add = [f"{HOST}: {s} images (no value: {HOST}'s own registry login); it must list {want}", ids, d05("add")]
    only = [f"{HOST}: {s} intake-verify; it must exit 0 and print {VERIFY_OK!r}..., else nothing goes to "
            f"{HOLDER_HOST}", ids, d05("only")]
    if how == "add":
        steps = add
    elif how == "only":
        steps = only
    else:
        steps = ([f"add: {x}" for x in add]
                 + [f"deploy: {HOST}: {s} intake-up (the {SERVICE} alone: compose up -d --no-deps --pull never "
                    f"{SERVICE}; no value); it fails: stop, {HOLDER_HOST} accepts both images"]
                 + [f"only: {x}" for x in only])
    return [f"{i}. {x}" for i, x in enumerate(steps, 1)]


def add(spec: dict, want: str) -> str:
    build_host.step("images")
    pull_images(spec, want)
    build_host.step("image-id")
    iid = image_id(spec, want)
    build_host.step(f"holder-image add {SERVICE}")
    holder_image("add", iid)
    print(f"[INFO] {HOLDER_HOST} accepts {iid} for the {SERVICE} too")
    return iid


def only(spec: dict, want: str) -> str:
    build_host.step("verify")
    run_verify(spec)
    build_host.step("image-id")
    iid = image_id(spec, want)
    build_host.step(f"holder-image only {SERVICE}")
    holder_image("only", iid)
    print(f"[INFO] {HOLDER_HOST} accepts only {iid} for the {SERVICE}")
    return iid


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("how", choices=["add", "only", "deploy"],
                   help="deploy: add, the deploy, only, for a new pin or the first move; add: before a "
                        "deploy of a new pin; only: after a verify that passed")
    p.add_argument("--dry-run", action="store_true", help="print the plan; contact nothing")
    args = p.parse_args(argv)
    try:
        spec = build_host.load_spec(HOST)
        want = pin()
        print(f"breeding_research_holder.py {args.how}: {SERVICE} on {HOST}")
        print(f"  {SERVICE}: {SPIFFE_ID}, image {want}")
        for line in plan(args.how, spec, want):
            print(f"  {line}")
        if args.dry_run:
            print("DRY RUN: nothing contacted")
            return 0
        if args.how == "add":
            add(spec, want)
            print(f"Next: `{app_script(spec)} intake-up` on {HOST}, then "
                  f"`breeding_research_holder.py only` once its verify passed")
        elif args.how == "only":
            only(spec, want)
        else:
            add(spec, want)
            build_host.step(f"deploy ({SERVICE} alone on {HOST})")
            run_intake_up(spec)
            only(spec, want)
    except (Stop, build_host.Fail) as e:
        print(f"[ERROR] {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
