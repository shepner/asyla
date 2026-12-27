#!/usr/bin/env python3
"""Put the image ids of d03 breeding-research's intake-page and intake-backend on d05's list for their SPIFFE identities.

intake-page (the dog-info page) reads its backend key from OpenBao with the JWT-SVID d03's SPIRE agent
answers it (asyla #2272; the breeding-research repo's app/intake_spiffe.py); intake-backend reads its
secrets (its database password and the backend key) the same way (personal #2290, section 5a). d05's SPIRE
gives each its identity (spiffe://theorg.asyla.org/d03/breeding-research/intake-page and .../intake-backend)
as the container of compose project breeding-research, service intake-page or intake-backend, on d03, and
once d05's hostid/image-digests.json lists an image for it, only while it runs an image whose id is listed
there. This script puts both ids there. Run on the workstation, from ~/local/asyla.

intake-page's and intake-backend's image lines in compose.yml take a registry digest pin, apart from the
other services' (which follow `latest`; the operator's decision, #2272): d03's CI builds and tags `latest`
on d03 before its tests, so only a pin names the registry's image, and only a pin can be listed. Until both
lines hold one (the zero digest sha256:000... is the placeholder, not a pin), this script refuses.

For a new pin (compose.yml's intake-page or intake-backend image; README.md, "The dog-info page") or the
first move, the one command is deploy: add, the deploy, only. None of them needs a value:

    cd ~/local/asyla && python3 projects/asyla-hosts/d03/apps/breeding-research/breeding_research_holder.py deploy [--dry-run]

add and only stay for a step-by-step run:

    cd ~/local/asyla && python3 projects/asyla-hosts/d03/apps/breeding-research/breeding_research_holder.py add [--dry-run]
    cd ~/local/asyla && python3 projects/asyla-hosts/d03/apps/breeding-research/breeding_research_holder.py only [--dry-run]

add:
1. images: `breeding-research.sh images` on d03 (no value: d03 pulls with its own registry login): it
   pulls the images d03 lacks, and both intake pins every time (so each has its digest name there and the
   registry still has it), and lists compose.yml's. The list must hold this repo's compose.yml intake-page
   and intake-backend pins exactly, else d03's scripts tree is not this change: merge it, install master
   on d03 (the bootstrap command it prints), then run this again.
2. image-id, for intake-page and then intake-backend: `breeding-research.sh image-id SERVICE` on d03 (no
   pull): sha256:<64 hex>, and it must be that service's pin's own digest (Docker 29's containerd store;
   d03 ran 29.10.1 on 2026-12-15). Both before anything goes to d05.
3. holder-image add, for intake-page and then intake-backend: `workload-identity.sh holder-image add
   SPIFFE_ID ID` on d05, its lines shown as they come: d05 accepts this image too, next to any it listed
   before. Nothing secret goes to d05.

only:
1. verify: `breeding-research.sh intake-verify` on d03, its lines shown when it ends. It must exit 0 and
   print both OK lines (VERIFY_OKS): intake-page and intake-backend each run compose.yml's pinned image, are
   healthy, read their secrets by SPIFFE (compose gives the page INTAKE_SECRETS=spiffe, the backend
   INTAKE_BACKEND_SECRETS=spiffe), and their /healthz says the page's saving and the backend's secrets
   "ready". And when compose.yml turns on the bot check (Cloudflare Turnstile, asyla #2410: the backend's
   INTAKE_TURNSTILE_SECRET_KV, the page's INTAKE_TURNSTILE_SITEKEY), its OK line for each (TURNSTILE_OKS):
   the backend's /healthz, read from inside the page container, and the page's public
   https://dsf-intake.asyla.org/healthz say turnstile "on" (intake-verify waits while the backend says
   "waiting ..."; it prints that field and the HTTP status only). The backend fails closed: with any other
   word every "send code" is refused, so the deploy fails. Else nothing goes to d05.
2. image-id: as in add, for both.
3. holder-image only, for intake-page and then intake-backend: `workload-identity.sh holder-image only
   SPIFFE_ID ID` on d05: from then on that service may have no other image.

deploy (the order, for a new pin):
1. add, as above. A holder's first image on d05's list shuts out every other image, the one that runs
   included, so each new image must be listed before d03 starts it. A failed add: nothing starts.
2. the deploy: `breeding-research.sh intake-up` on d03, its lines shown when it ends: intake-backend and
   intake-page alone are recreated on their pins (`compose up -d --no-deps --pull never intake-backend
   intake-page`, up's compose file and project); no other service moves and nothing is pulled. Not
   build_host.py's `--only apps`: that runs `up`, whose whole-project `compose up -d` would move
   breeding-research and the jobs onto any untested :latest d03's CI left there. No value: neither intake
   service's compose entries hold one, so no start value (d03/host.toml start_env) is sent. A failed
   deploy: Stop, only does not run; d05 accepts the old images and the new ones, so either runs.
3. only, as above (its verify first).

sheet-deploy (the dog-info Sheets job, intake-sheet, asyla #2472: a third holder, .../intake-sheet, which no
other form touches; it touches no other holder). Its compose.yml image line takes a digest pin too:

    cd ~/local/asyla && python3 projects/asyla-hosts/d03/apps/breeding-research/breeding_research_holder.py sheet-deploy [--dry-run]

1. images, image-id and holder-image add, as add's steps, for intake-sheet alone.
2. sheet-up: `breeding-research.sh sheet-up` on d03, its lines shown when it ends (the job and its relay alone).
3. sheet-verify: `breeding-research.sh sheet-verify` on d03, its lines shown when it ends. It must exit 0 and
   print the line SHEET_VERIFY_OK.
4. holder-image only, for intake-sheet.
A failed step stops all after it; its [ERROR] line also says what is left as it was.

research-deploy (the "Dog research" Google Sheet's job, dog-research, asyla #2579: a fourth holder,
.../dog-research, with a digest pin of its own): sheet-deploy's steps for dog-research alone, with
`breeding-research.sh research-up` (the job alone: the relay it shares with intake-sheet is not started or
changed) and `research-verify` (the line RESEARCH_VERIFY_OK). It touches no other holder, and no other form
touches it:

    cd ~/local/asyla && python3 projects/asyla-hosts/d03/apps/breeding-research/breeding_research_holder.py research-deploy [--dry-run]

Every failure is one [ERROR] line naming the step, and exit 1. No value is ever printed or on a command
line. --dry-run prints the plan and contacts nothing. d06/apps/living-ops/living_ops_holder.py for one
holder.
"""
from __future__ import annotations

import argparse
import re
import subprocess
import sys
from dataclasses import dataclass
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]                      # asyla-hosts
sys.path.insert(0, str(REPO / "scripts"))
import build_host  # noqa: E402

HOST, APP = "d03", "breeding-research"
# The holders of add, only and deploy, in the order every step takes them.
SERVICES = ("intake-page", "intake-backend")
# The dog-info Sheets job (asyla #2472): sheet-deploy's holder, and no other form's.
SHEET = "intake-sheet"
# The "Dog research" Sheet's job (asyla #2579): research-deploy's holder, and no other form's.
RESEARCH = "dog-research"
# The same as theOrg secrets-vault policies/spiffe.toml's holders d03/breeding-research/<service> (d05's
# hostid/spiffe-roles.json; the repo's app/intake_spiffe.py SPIFFE_ID).
SPIFFE_IDS = {s: f"spiffe://theorg.asyla.org/d03/breeding-research/{s}" for s in (*SERVICES, SHEET, RESEARCH)}
# The starts of breeding-research.sh intake-verify's lines (VERIFY_INTAKE_OK, VERIFY_BACKEND_OK) once each
# service is proven on its identity. only needs both.
VERIFY_OKS = {
    "intake-page": "[INFO] intake-page read its backend key from OpenBao by its SPIFFE identity",
    "intake-backend": "[INFO] intake-backend read its secrets from OpenBao by its SPIFFE identity",
}
# The bot check (Cloudflare Turnstile, personal #2379; asyla #2410): the compose.yml environment entry that
# turns it on for each service, and intake-verify's line (VERIFY_BACKEND_TURNSTILE_OK,
# VERIFY_PAGE_TURNSTILE_OK) once that service's /healthz says turnstile "on": the backend's read from inside
# the page container, the page's at its public address. only needs the line of each service whose entry this
# repo's compose.yml sets (verify_oks()).
TURNSTILE_KEYS = {"intake-page": "INTAKE_TURNSTILE_SITEKEY", "intake-backend": "INTAKE_TURNSTILE_SECRET_KV"}
TURNSTILE_OKS = {
    "intake-page": "[INFO] intake-page's bot check (Cloudflare Turnstile) is on",
    "intake-backend": "[INFO] intake-backend's bot check (Cloudflare Turnstile) is on",
}
# breeding-research.sh sheet-verify's and research-verify's whole line (intake-sheet-check.sh) once the job's
# identity is proven.
SHEET_VERIFY_OK = "[INFO] intake-sheet logged in to OpenBao by its SPIFFE identity and its database password is there"
RESEARCH_VERIFY_OK = "[INFO] dog-research logged in to OpenBao by its SPIFFE identity and its database password is there"


@dataclass(frozen=True)
class Job:
    """A Google Sheet job that one form here moves alone."""
    service: str
    up: str          # breeding-research.sh's switch that starts it
    verify: str      # and the one that proves it
    ok: str          # verify's whole line
    starts: str      # what UP starts
    untouched: str   # who is left as they were


JOBS = {
    "sheet-deploy": Job(SHEET, "sheet-up", "sheet-verify", SHEET_VERIFY_OK, f"{SHEET} and its relay alone",
                        " and ".join(SERVICES)),
    "research-deploy": Job(RESEARCH, "research-up", "research-verify", RESEARCH_VERIFY_OK, f"{RESEARCH} alone",
                           f"{', '.join(SERVICES)}, {SHEET} and its relay"),
}
HOLDER_HOST, HOLDER_APP = "d05", "workload-identity"
# As living_ops_holder.py: d05's holder-image waits for its lock, then `add` up to 180 s for SPIRE's server.
HOLDER_LOCK_WAIT = 60
HOLDER_TIMEOUT = {"add": 285, "only": 90}   # s
IMAGES_TIMEOUT = 900      # s: `images` pulls what d03 lacks
IMAGE_ID_TIMEOUT = 60     # s: local only
INTAKE_UP_TIMEOUT = 300   # s: two services recreated, their images already there (no pull)
# s: intake-verify waits up to BREEDING_RESEARCH_INTAKE_WAIT_S (240 s) for both healthy and ready together,
# then at least BREEDING_RESEARCH_TURNSTILE_WAIT_S (60 s) for each bot check's "on" (the backend says "waiting
# ..." until OpenBao answers), each read taking up to 10 s.
VERIFY_TIMEOUT = 480
JOB_UP_TIMEOUT = 300      # s: as intake-up: at most two services, their images already there
JOB_VERIFY_TIMEOUT = 480  # s: it may wait for the job to be healthy

COMPOSE = HERE / "compose.yml"
DIGEST = re.compile(r"sha256:[0-9a-f]{64}")
# The registry's image, by digest; a commit tag before it is allowed (docker pulls by the digest).
PIN_REF = re.compile(r"gitea\.asyla\.org/personal/breeding-research(?::([0-9a-f]{40}))?@(sha256:[0-9a-f]{64})")
PIN_FORM = "gitea.asyla.org/personal/breeding-research[:<40 hex>]@sha256:<64 hex>"
# compose.yml's placeholder until the real pin is filled in (personal #2290): never pulled, listed or started.
ZERO_DIGEST = "sha256:" + "0" * 64
ZERO_TAG = "0" * 40


class Stop(Exception):
    """A step failed: nothing after it runs."""

    def __init__(self, step: str, msg: str):
        super().__init__(f"{step}: {msg}")
        self.step, self.msg = step, msg


def service_lines(service: str, compose: Path | None = None) -> list[str]:
    """The lines of SERVICE's entry in this repo's compose.yml (two-space service names under services:)."""
    compose = compose or COMPOSE
    current, lines = "", []
    for line in compose.read_text().splitlines():
        m = re.match(r"^  ([a-z0-9_-]+):$", line)
        if m:
            current = m.group(1)
        elif not line.startswith(" ") and line.strip():
            current = ""
        elif current == service:
            lines.append(line)
    return lines


def turnstile_set(service: str, compose: Path | None = None) -> bool:
    """This repo's compose.yml gives SERVICE its TURNSTILE_KEYS entry, not empty (`- NAME=value` or
    `NAME: value`); the value is never kept."""
    name = re.escape(TURNSTILE_KEYS[service])
    for line in service_lines(service, compose):
        m = re.fullmatch(rf"      (?:- {name}=|{name}:)(.*)", line)
        if m and m.group(1).strip().strip("'\""):
            return True
    return False


def verify_oks(compose: Path | None = None) -> list[tuple[str, str, str]]:
    """The lines only's verify needs, as (service, "identity" or "bot check", the line's start): each
    service's VERIFY_OKS, then the TURNSTILE_OKS of each service whose bot check compose.yml turns on."""
    return ([(s, "identity", VERIFY_OKS[s]) for s in SERVICES]
            + [(s, "bot check", TURNSTILE_OKS[s]) for s in ("intake-backend", "intake-page")
               if turnstile_set(s, compose)])


def pin(service: str, compose: Path | None = None) -> str:
    """SERVICE's image as this repo's compose.yml writes it; it must be pinned (PIN_REF), and not the zero
    placeholder."""
    compose = compose or COMPOSE
    image = ""
    for line in service_lines(service, compose):
        if line.startswith("    image: "):
            image = line.split(":", 1)[1].strip()
            break
    m = PIN_REF.fullmatch(image)
    if not m:
        raise Stop("compose.yml", f"{compose}: the {service} image {image[:200]!r} is not pinned by registry "
                                  f"digest ({PIN_FORM}); pin it there first")
    if m.group(2) == ZERO_DIGEST or m.group(1) == ZERO_TAG:
        raise Stop("compose.yml", f"{compose}: the {service} image {image} is the zero placeholder, not a real "
                                  f"pin; fill in its registry digest (and commit tag) there first")
    return image


def pins(compose: Path | None = None) -> dict[str, str]:
    """Each holder's pin (pin()), in SERVICES order."""
    return {s: pin(s, compose) for s in SERVICES}


def pin_digest(image: str) -> str:
    return PIN_REF.fullmatch(image).group(2)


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


def show(r: subprocess.CompletedProcess) -> None:
    """A captured run's lines, stdout and stderr, shown once it ended."""
    for text, stream in ((r.stdout or "", sys.stdout), (r.stderr or "", sys.stderr)):
        stream.write(text + ("\n" if text and not text.endswith("\n") else ""))
        stream.flush()


def pull_images(spec: dict, wants: dict[str, str]) -> None:
    """add, step 1: `breeding-research.sh images` on d03 (any pull token over stdin; today none); it must
    list every pin in WANTS."""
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
    missing = [f"{s} ({w})" for s, w in wants.items() if w not in images]
    if missing:
        raise Stop(step, f"{HOST} does not list this repo's {' or '.join(missing)} image: {HOST}'s scripts tree "
                         f"is not this change. Merge it, then install master on {HOST}: {bootstrap_hint(HOST)}; "
                         f"then run this again")
    print(f"  {len(images)} image(s) ready on {HOST}, the {' and '.join(wants)} pin{'s' if len(wants) > 1 else ''} "
          f"among them")


def image_id(spec: dict, service: str, want: str) -> str:
    """Step 2: `breeding-research.sh image-id SERVICE` on d03: sha256:<64 hex>, the digest of WANT (its
    pin), else Stop."""
    step = f"image-id ({APP}.sh image-id {service} on {HOST})"
    r = ssh(step, HOST, f"{app_script(spec)} image-id {service}", IMAGE_ID_TIMEOUT)
    old_tree(step, r)
    out, err = r.stdout or "", r.stderr or ""
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode}: {err.strip()[-500:]}; nothing went to {HOLDER_HOST}")
    image = out.strip()
    if not DIGEST.fullmatch(image):
        raise Stop(step, f"{image[:24]!r} is not sha256:<64 hex>: {HOST}'s scripts tree is not this change. "
                         f"Install master on {HOST}: {bootstrap_hint(HOST)}")
    if image != pin_digest(want):
        raise Stop(step, f"{image} is not the {service} pin's digest {pin_digest(want)}: {HOST}'s compose.yml is "
                         f"not this repo's, or its image store is not containerd's; nothing went to {HOLDER_HOST}")
    print(f"  the {service}'s image on {HOST}: {image}")
    return image


def image_ids(spec: dict, wants: dict[str, str]) -> dict[str, str]:
    """image_id for each holder, in order; all of them before anything goes to d05."""
    ids = {}
    for s, w in wants.items():
        build_host.step(f"image-id {s}")
        ids[s] = image_id(spec, s, w)
    return ids


def run_verify(spec: dict) -> None:
    """only, step 1: `breeding-research.sh intake-verify` on d03, captured, then its lines shown; it must
    exit 0 and print a line starting with each of verify_oks(): both identities, and each bot check this
    repo's compose.yml turns on."""
    step = f"verify ({APP}.sh intake-verify on {HOST})"
    oks = verify_oks()
    print(f"  its lines come when it ends (it waits up to {VERIFY_TIMEOUT} s)", flush=True)
    r = ssh(step, HOST, f"{app_script(spec)} intake-verify", VERIFY_TIMEOUT)
    show(r)
    old_tree(step, r)
    left = f"nothing went to {HOLDER_HOST}, which still accepts every image it lists for {' and '.join(SERVICES)}"
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode} (its lines are above); {left}")
    lines = (r.stdout or "").splitlines()
    missing = [(s, what, ok) for s, what, ok in oks if not any(ln.startswith(ok) for ln in lines)]
    if missing:
        ids = [s for s, what, _ in missing if what == "identity"]
        bots = [s for s, what, _ in missing if what == "bot check"]
        why = ([f"{' and '.join(ids)} not proven on its SPIFFE identity"] if ids else []) + (
            [f"the bot check of {' and '.join(bots)} not read as on, though this repo's compose.yml turns it on "
             f"({', '.join(TURNSTILE_KEYS[s] for s in bots)}): {HOST}'s {APP}.sh is older than this change (asyla "
             f"#2410). Install master on {HOST}: {bootstrap_hint(HOST)}"] if bots else [])
        raise Stop(step, f"exit 0 without the line {missing[0][2]!r}"
                         + "".join(f" or {ok!r}" for _, _, ok in missing[1:])
                         + f": {'; '.join(why)}; {left}")


def holder_image(how: str, service: str, image: str) -> None:
    """Step 3: `workload-identity.sh holder-image add|only SPIFFE_ID IMAGE_ID` on d05, streamed."""
    step = f"holder-image {how} {service} ({HOLDER_APP}.sh on {HOLDER_HOST})"
    sys.stdout.flush()
    r = ssh(step, HOLDER_HOST, f"WORKLOAD_IDENTITY_LOCK_WAIT={HOLDER_LOCK_WAIT} {holder_script()} "
                               f"holder-image {how} {SPIFFE_IDS[service]} {image}",
            HOLDER_TIMEOUT[how], stream=True)
    if r.returncode == 2:   # its usage
        raise Stop(step, f"exit 2: {HOLDER_HOST}'s scripts tree is older than this repo's master. Install master "
                         f"on {HOLDER_HOST}: {bootstrap_hint(HOLDER_HOST)}")
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode} (its lines are above)")


def holder_images(how: str, ids: dict[str, str]) -> None:
    """holder_image for each holder, in order."""
    for s, iid in ids.items():
        build_host.step(f"holder-image {how} {s}")
        holder_image(how, s, iid)
        print(f"[INFO] {HOLDER_HOST} accepts {'only ' if how == 'only' else ''}{iid} for the {s}"
              f"{' too' if how == 'add' else ''}")


def run_intake_up(spec: dict) -> None:
    """deploy, step 2: `breeding-research.sh intake-up` on d03 (intake-backend and intake-page alone,
    --no-deps, no pull; no value), captured, then its lines shown."""
    step = f"deploy ({APP}.sh intake-up on {HOST})"
    left = (f"only did not run: {HOLDER_HOST} accepts both images for {' and '.join(SERVICES)}, the old ones and "
            f"the new ones, so either runs. Fix it, then run deploy again, or `{APP}.sh intake-up` on {HOST} and "
            f"then `breeding_research_holder.py only`")
    r = ssh(step, HOST, f"{app_script(spec)} intake-up", INTAKE_UP_TIMEOUT)
    show(r)
    old_tree(step, r, left)
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode} (its lines are above); {left}")


def plan(how: str, spec: dict, wants: dict[str, str]) -> list[str]:
    """The steps HOW takes, one line each, as they run (no value of any secret)."""
    s = app_script(spec)

    def d05(h: str, svc: str) -> str:
        return (f"{HOLDER_HOST}: WORKLOAD_IDENTITY_LOCK_WAIT={HOLDER_LOCK_WAIT} {holder_script()} holder-image "
                f"{h} {SPIFFE_IDS[svc]} <{svc} id>")

    ids = [f"{HOST}: {s} image-id {svc} -> <{svc} id>, {pin_digest(w)}" for svc, w in wants.items()]
    add = ([f"{HOST}: {s} images (no value: {HOST}'s own registry login); it must list "
            f"{' and '.join(wants.values())}"] + ids + [d05("add", svc) for svc in wants])
    oks = " and ".join(repr(ok) for _, _, ok in verify_oks())
    only = ([f"{HOST}: {s} intake-verify; it must exit 0 and print {oks}..., else nothing goes to {HOLDER_HOST}"]
            + ids + [d05("only", svc) for svc in wants])
    if how == "add":
        steps = add
    elif how == "only":
        steps = only
    else:
        steps = ([f"add: {x}" for x in add]
                 + [f"deploy: {HOST}: {s} intake-up (intake-backend and intake-page alone: compose up -d --no-deps "
                    f"--pull never intake-backend intake-page; no value); it fails: stop, {HOLDER_HOST} accepts "
                    f"both images"]
                 + [f"only: {x}" for x in only])
    return [f"{i}. {x}" for i, x in enumerate(steps, 1)]


def add(spec: dict, wants: dict[str, str]) -> dict[str, str]:
    build_host.step("images")
    pull_images(spec, wants)
    ids = image_ids(spec, wants)
    holder_images("add", ids)
    return ids


def only(spec: dict, wants: dict[str, str]) -> dict[str, str]:
    build_host.step("verify")
    run_verify(spec)
    ids = image_ids(spec, wants)
    holder_images("only", ids)
    return ids


def run_job(spec: dict, switch: str, limit: int) -> list[str]:
    """`breeding-research.sh SWITCH` (a Job's up or verify) on d03, no value, captured, then its lines
    shown; its stdout's lines."""
    step = f"{switch} ({APP}.sh {switch} on {HOST})"
    print(f"  its lines come when it ends (up to {limit} s)", flush=True)
    r = ssh(step, HOST, f"{app_script(spec)} {switch}", limit)
    show(r)
    old_tree(step, r, "nothing after it ran")
    if r.returncode != 0:
        raise Stop(step, f"exit {r.returncode} (its lines are above)")
    return (r.stdout or "").splitlines()


def job_verify(spec: dict, job: Job) -> None:
    if job.ok not in run_job(spec, job.verify, JOB_VERIFY_TIMEOUT):
        raise Stop(f"{job.verify} ({APP}.sh {job.verify} on {HOST})",
                   f"exit 0 without the line {job.ok!r}: {job.service} not proven on its SPIFFE identity")


def leaving(left: str, step, *args):
    """STEP(*ARGS); its Stop also says what is left as it was (LEFT)."""
    try:
        return step(*args)
    except Stop as e:
        raise Stop(e.step, f"{e.msg}; {left}") from e


def job_deploy(spec: dict, job: Job, wants: dict[str, str]) -> None:
    """sheet-deploy's and research-deploy's steps, for WANTS (JOB's service alone)."""
    svc = job.service
    before = f"{svc} on {HOST} and {HOLDER_HOST}'s list are as they were"
    build_host.step("images")
    leaving(before, pull_images, spec, wants)
    ids = leaving(before, image_ids, spec, wants)
    leaving(f"{svc} on {HOST} is as it was; {HOLDER_HOST} may accept the new image already",
            holder_images, "add", ids)
    open_list = (f"holder-image only did not run: {HOLDER_HOST} still accepts every image it lists for {svc}, the "
                 f"new one too; {job.untouched} are as they were")
    build_host.step(f"{job.up} ({job.starts} on {HOST})")
    leaving(open_list, run_job, spec, job.up, JOB_UP_TIMEOUT)
    build_host.step(job.verify)
    leaving(open_list, job_verify, spec, job)
    leaving(f"{svc} runs on its pin and passed its verify; {HOLDER_HOST} may still accept its older images",
            holder_images, "only", ids)


def job_plan(spec: dict, job: Job, wants: dict[str, str]) -> list[str]:
    """job_deploy's steps, one line each, as they run (no value of any secret)."""
    s, svc = app_script(spec), job.service
    holder = f"{HOLDER_HOST}: WORKLOAD_IDENTITY_LOCK_WAIT={HOLDER_LOCK_WAIT} {holder_script()} holder-image"
    steps = [f"{HOST}: {s} images (no value: {HOST}'s own registry login); it must list {wants[svc]}",
             f"{HOST}: {s} image-id {svc} -> <{svc} id>, {pin_digest(wants[svc])}",
             f"{holder} add {SPIFFE_IDS[svc]} <{svc} id>",
             f"{HOST}: {s} {job.up} ({job.starts}; no value)",
             f"{HOST}: {s} {job.verify}; it must exit 0 and print {job.ok!r}, else only does not run",
             f"{holder} only {SPIFFE_IDS[svc]} <{svc} id>"]
    return [f"{i}. {x}" for i, x in enumerate(steps, 1)]


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    p.add_argument("how", choices=["add", "only", "deploy", *JOBS],
                   help="deploy: add, the deploy, only, for a new pin or the first move; add: before a "
                        "deploy of a new pin; only: after a verify that passed; sheet-deploy: all of it for "
                        "intake-sheet alone; research-deploy: all of it for dog-research alone")
    p.add_argument("--dry-run", action="store_true", help="print the plan; contact nothing")
    args = p.parse_args(argv)
    try:
        spec = build_host.load_spec(HOST)
        job = JOBS.get(args.how)
        wants = {job.service: pin(job.service)} if job else pins()
        print(f"breeding_research_holder.py {args.how}: {' and '.join(wants)} on {HOST}")
        for svc, w in wants.items():
            print(f"  {svc}: {SPIFFE_IDS[svc]}, image {w}")
        for line in job_plan(spec, job, wants) if job else plan(args.how, spec, wants):
            print(f"  {line}")
        if args.dry_run:
            print("DRY RUN: nothing contacted")
            return 0
        if args.how == "add":
            add(spec, wants)
            print(f"Next: `{app_script(spec)} intake-up` on {HOST}, then "
                  f"`breeding_research_holder.py only` once its verify passed")
        elif args.how == "only":
            only(spec, wants)
        elif job:
            job_deploy(spec, job, wants)
        else:
            add(spec, wants)
            build_host.step(f"deploy ({' and '.join(SERVICES)} alone on {HOST})")
            run_intake_up(spec)
            only(spec, wants)
    except (Stop, build_host.Fail) as e:
        print(f"[ERROR] {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
