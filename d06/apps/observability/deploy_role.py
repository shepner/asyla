#!/usr/bin/env python3
"""Deploy d06's observability stack with its components' vault identities (token-role mode).

Run on the workstation, from ~/local/asyla (asyla's hub token is the hub of the working directory):

    cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- \\
        python3 projects/asyla-hosts/d06/apps/observability/deploy_role.py [--dry-run|--revision-only] [--installed]

1. images: `observability.sh images` on d06, with the registry pull token over SSH stdin
   (build_host.py's own helpers), before any mint: a wrapping token lives 300 s. It pulls every
   theOrg image, so a newer `latest` replaces the one d06 has (a third-party image, pinned by
   version, only when missing). The installed script must list theOrg images of the tag this
   repo's observability.sh names (`latest`, or a theOrg sha a commit pins), each on its REGISTRY.
   Exempt is an image this repo's compose.yml pins (REPO:<theOrg commit>@sha256:<digest>: those of
   HOLDERS, asyla #1811, #1835, #1848, #1935): d06 must list exactly that reference, and `images` pulls it
   only when it is missing. Any other pin, or none, is another scripts tree: exit 1, nothing minted.
2. revision: the theOrg observability commit R the pulled images were built from. `observability.sh
   digests` on d06 (no token) gives the registry digest each theOrg image was pulled by (the same
   images as step 1); the provenance attestation the registry holds in that image index
   (buildkit's, from theOrg's publish-images) names its vcs.revision, with vcs.source theOrg's
   observability repo on the registry's host. Each digest must name exactly one commit, every
   theOrg image the same one (a pinned sha: that one), else exit 1, nothing minted. Every answer
   read by digest must hash to it. Not the OCI revision label: theOrg's images do not set it, and
   loki's carries its base image's.
   A pinned image has no part in R. Its pinned digest must be among those d06 has it by, and that
   digest's provenance must name one commit, the one in the pin's tag (Docker ignores the tag
   beside a digest, so only this ties the two). Its commit is printed beside R: a pin left behind
   shows in every deploy.
3. the minting tool: theOrg observability's scripts/vault_identity.py and openbao.py at TOOL_REV
   (pinned here, not R: this code mints with asyla's hub token, so it runs only at a commit asyla
   reviewed), `git show` from the local clone (THEORG_CLONE) into a private temp dir (0700, code
   only, removed after), so the clone's own checkout is never moved. The clone is fetched first;
   R, TOOL_REV and each pin's commit must be on its origin/main (`latest` is pushed from main
   only), and the two files must be the same at R as at TOOL_REV, else exit 1, nothing minted:
   review theOrg's change and bump TOOL_REV.
4. holder images, add: for each HOLDERS line (a service that signs in to OpenBao by its SPIFFE
   identity, so no token is minted for it) the id of the image d06 has for it (`observability.sh
   image-id`), and `workload-identity.sh holder-image add` on d05: the holder may have this image
   too, next to the one that runs. It waits until SPIRE's server has the entry. Before the mint,
   because a wrapping token lives 300 s. No token and no secret goes to d05. A failure: exit 1,
   nothing minted; an id that was added stays (step 8 of the next good run leaves only its own).
5. asyla's hub OpenBao token, in this process (secrets-vault's openbao_client.token(), the hub
   of the working directory), set only in the minting tool's environment as BAO_TOKEN;
   OPENBAO_TOKEN, VAULT_TOKEN and BAO_ROOT_TOKEN are removed from it. With
   OBSERVABILITY_DEPLOY_VAULT_TOKEN set (below), that token instead: no hub sign-in.
6. `vault_identity.py --token-role observability-d06` with one --identity per IDENTITIES line
   (one wrapped token per component; a component that the role does not have stops the mint here
   with nothing started), which then runs
   `build_host.py d06 build --only apps --app observability --apply`: build_host
   sends each wrapping token to `observability.sh up` over SSH stdin, as a start_env_optional
   name of d06/host.toml. A mint that fails (a missing record, a policy that does not take) exits
   1 before anything starts, and so does this script. A start that fails may leave the stack
   partly recreated: this script says which of the two it was.
   With IDENTITIES empty (since asyla #1849: every service is a HOLDER), steps 5 and 6 mint
   nothing: no hub sign-in, no vault token (OBSERVABILITY_DEPLOY_VAULT_TOKEN, when set, is taken
   out and not used), and no vault_identity.py, which refuses to run without an --identity. The
   start is that same build_host.py, run directly, in an environment without any vault token or
   any start_env_optional name, so observability.sh up gets no wrapped token.
7. verify: the app's own `verify` on d06 (host.toml [[app]] verify, as build_host's verify phase
   runs it; `--only apps` skips that phase), with OBSERVABILITY_REVISION=<the revision> on its
   command line (not a secret), which it prints. It needs no token and waits for the first
   scrapes. A verify that fails makes this script exit 1.
8. holder images, only: `workload-identity.sh holder-image only` on d05 with the same id: the
   holder may have no other image from here on. Not after a failed mint, start or verify: d05 then
   accepts both images, the old one and the new one, so either can run. Step 7 fails when the
   holder's container does not run the image compose.yml names, so the image that runs is never
   taken off the list here. All holders together have ONLY_BUDGET (180 s), each at most 90 s; one
   for which nothing is left is skipped with a WARNING. A failure or a skip here exits 1 and says
   that the stack runs and verifies, and that d05 may still accept the old image.

Never prints, logs or writes a token or a value; no file holds one. --dry-run prints the plan from
local files only: it mints nothing and contacts nothing (no SSH, no vault, no fetch, no registry).
--revision-only runs steps 1-3 without writing the tool (the pull, the digests, the provenance,
origin/main and the TOOL_REV check), prints R and exits 0 (1 on any stop): no hub token, nothing
minted, nothing started, d05 not contacted.

--installed (with a run or --revision-only) replaces step 1's pull with the images d06 already has:
`observability.sh digests` alone, each theOrg image of the tag this repo's script names and each with
a registry digest (one never pulled has none: stop, nothing minted). The order is 1, 2, 3, 5, 6, 7,
4 and there is no 8 (below). Steps 3, 5 and 6 are unchanged,
and `up` never pulls while a wrapped token is in its environment, so the stack starts again on
exactly the images it ran: new tokens, no update. host-maintenance's heal uses it after a reboot
leaves the tokened services on spent tokens (README, Restart behaviour); an update stays a run
without it. The heal brings the alerts back, which must not wait for a SPIFFE holder, its pinned
image or d05. It starts the holder if it can, and never waits for it or fails because of it:
- step 1: a pinned image that d06 does not hold is a WARNING that says why, and the run goes on without
  it: no part in steps 2 and 3, and step 4 is skipped for its holder. It needs a deploy without
  --installed. This is the time between the merge of a new pin and its deploy. d06 does not hold a pin
  that it does not list or has not pulled. Nor does it when it lists a reference of the same repository
  that this repo's compose.yml does not name: another pin, or `latest` when no service here uses that.
  Such a reference is left out too. Whole references are compared, because two services can share a
  repository, one pinned and one at the tag. The one at the tag always stays in. It is checked as any
  other image.
- step 2: a pinned image whose provenance cannot be read (gone from the registry, not reachable, an
  answer that is not understood) is a WARNING that names it, and the run goes on. Nothing new is
  trusted: its digest is in this repo's compose.yml, and d06 has the image by it. A provenance that
  is read and does not name the commit in the pin's tag stops here too, and so does step 3 when that
  commit is not on origin/main. The images that follow the tag are read as ever.
- step 7: `verify` gets OBSERVABILITY_HEAL=1: it warns about a holder and fails for everything else.
  With a scripts tree on d06 from before a service became a holder, a heal brings the other tokens
  back but may be reported as failed: the old `up` leaves that service alone without its token, and
  the old `verify` fails while it loops.
- step 4 comes last, after a verify that passed, so the alerts never wait for d05 (`image-id` and
  `add` can take minutes), and all holders together have 120 s (HEAL_BUDGET); one for which nothing is
  left is skipped. Every failure is a WARNING. The id is normally on d05's list already, from
  the deploy that brought the image; a holder that was refused for it tries again by itself.
- step 8 never runs: a heal has not shown that the holder works with this image, so d05 keeps every
  id it has.

Off the workstation (host-maintenance's redeploy job, in its runner container), from this
script's environment; unset, everything is as above:
  OBSERVABILITY_DEPLOY_VAULT_TOKEN=TOKEN  the vault token for step 5 (the job's own login), used
      as BAO_TOKEN instead of the hub sign-in. Taken out of this process's environment before
      anything runs, so no git, ssh or other child gets it under that name; set but empty, or
      more than one word: exit 1, nothing contacted. Every other step is unchanged: the same
      provenance, origin/main and TOOL_REV checks.
  OBSERVABILITY_DEPLOY_THEORG_CLONE=DIR   the theOrg observability clone (THEORG_CLONE), instead
      of ~/local/theOrg/projects/observability; it must have origin/main fetched, or fetchable
  OBSERVABILITY_DEPLOY_SECRETS_CLIENT=DIR secrets-vault's client/ (only for the hub sign-in),
      instead of ~/local/theOrg/projects/secrets-vault/client
  build_host.py's SSH override (BUILD_HOST_SSH_*, its docstring) reaches d06 for steps 1, 2, 4, 6
  and 7, and d05 for 4 and 8 (its key and host key must be good for d05 too): this script's SSH
  goes through build_host.ssh, and the start's build_host.py inherits it.

Turning a component off, or adding a record to one, is a one-line edit of IDENTITIES. Turning a
holder off: take its line out of HOLDERS (steps 4 and 8 then do nothing for it) and its service out
of compose.yml or back to another sign-in. Its image id may stay on d05: the list only narrows who
gets the identity. Its line stays while the service signs in by SPIFFE: without it a new image is
not on d05's list and gets no identity.
"""
from __future__ import annotations

import argparse
import base64
import hashlib
import http.client
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
import tomllib
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]                      # asyla-hosts
sys.path.insert(0, str(REPO / "scripts"))
import build_host  # noqa: E402

HOST, APP = "d06", "observability"
VAULT_ROLE = "observability-d06"            # secrets-vault policies/hubs.toml [token_roles.observability-d06]
HUB = "asyla"
KV = "secret/hubs/asyla"

# For a caller that is not the workstation (host-maintenance's redeploy job): the two theOrg paths,
# and a vault token it already holds, from these variables. Unset, the workstation's (docstring).
THEORG_CLONE_ENV = "OBSERVABILITY_DEPLOY_THEORG_CLONE"       # a clone of theOrg observability
SECRETS_CLIENT_ENV = "OBSERVABILITY_DEPLOY_SECRETS_CLIENT"   # secrets-vault's client/ directory
VAULT_TOKEN_ENV = "OBSERVABILITY_DEPLOY_VAULT_TOKEN"         # instead of the hub sign-in (step 5)


def env_path(name: str, default: Path) -> Path:
    """The directory variable NAME names, else DEFAULT (NAME unset or empty)."""
    return Path(os.environ[name]).expanduser() if os.environ.get(name) else default


THEORG_CLONE = env_path(THEORG_CLONE_ENV, Path.home() / "local/theOrg/projects/observability")
SECRETS_CLIENT = env_path(   # data/components.toml openbao
    SECRETS_CLIENT_ENV, Path.home() / "local/theOrg/projects/secrets-vault/client")
TOOL_FILES = ("vault_identity.py", "openbao.py")
# The theOrg observability commit whose minting tool (TOOL_FILES) asyla reviewed. It runs with
# asyla's hub token, so it is pinned apart from the images (which follow `latest`): the deploy runs
# the tool from here, and stops when R's copy differs. Bump it only after reading theOrg's change
# to scripts/vault_identity.py and scripts/openbao.py (f757911: both read 2026-11-03, the same at
# 7947763; 001a2ac: read 2026-11-23, f857d40 and 2797bd4 only add openbao.revoke_self, which the
# minting path does not call).
TOOL_REV = "001a2ac8d124976ef929112a06644a942078564e"
CALLER_TOKENS = ("OPENBAO_TOKEN", "VAULT_TOKEN", "BAO_ROOT_TOKEN")
TAG_LINE = re.compile(r'^OBSERVABILITY_TAG="\$\{OBSERVABILITY_TAG_OVERRIDE:-([0-9a-f]{7,40}|latest)\}"', re.M)
REGISTRY_LINE = re.compile(r'^REGISTRY="([a-z0-9][a-z0-9.-]*(?::[0-9]{1,5})?)"$', re.M)
THEORG_REF = re.compile(r"(^|/)theorg/", re.I)   # an image reference of theOrg's
IMAGE_LINE = re.compile(r"^\s+image:\s*[\"']?([^\s\"'#]+)", re.M)   # a service's image in compose.yml
SERVICE_LINE = re.compile(r"^  ([a-z0-9][a-z0-9_.-]*):\s*(?:#.*)?$")      # a service's name in compose.yml
PIN_REF = re.compile(r"[^\s@]+:([0-9a-f]{40})@(sha256:[0-9a-f]{64})")   # a pin: the theOrg commit, the index digest
IMAGES_TIMEOUT = 1800   # s: `images` pulls every theOrg image
DIGESTS_TIMEOUT = 120   # s: `digests` reads the local images only
GIT_TIMEOUT = 120       # s: per git command on the theOrg clone (a fetch included)
REGISTRY_TIMEOUT = 30   # s: per registry request
MAX_BODY = 4 * 1024 * 1024   # bytes: the most a registry answer may be (an index, a manifest, a provenance)
REGISTRY_USER = "theorg-registry"   # the pull token's user, as docker-credential-observability-env answers
THEORG_SOURCE = "/theorg/observability"   # a provenance vcs.source's path (case-insensitive, no .git)
REVISION = re.compile(r"[0-9a-f]{40}")
DIGEST = re.compile(r"sha256:[0-9a-f]{64}")
INDEX_ACCEPT = ", ".join(("application/vnd.oci.image.index.v1+json",
                          "application/vnd.docker.distribution.manifest.list.v2+json",
                          "application/vnd.oci.image.manifest.v1+json"))
VERIFY_TIMEOUT = 1800   # s: verify waits up to VERIFY_WAIT_S (300 s) per wait, a few in a row

# The services that sign in to OpenBao by their SPIFFE identity (no wrapped token, so no IDENTITIES
# line), each with the SPIFFE id secrets-vault gives it: the same as in hostid/spiffe-roles.json on
# HOLDER_HOST, whose SPIRE gives the identity only to the images listed there (steps 4 and 8).
# alert-relay first, then loki-gateway: in a heal they share HEAL_BUDGET, and the relay is how alerts
# leave the host (asyla #1849). vector last (asyla #1935): nothing waits for its logs.
HOLDERS = [
    ("alert-relay", "spiffe://theorg.asyla.org/d06/observability/alert-relay"),
    ("loki-gateway", "spiffe://theorg.asyla.org/d06/observability/loki-gateway"),
    ("prometheus-write-gateway", "spiffe://theorg.asyla.org/d06/observability/prometheus-write-gateway"),
    ("pushgateway-gateway", "spiffe://theorg.asyla.org/d06/observability/pushgateway-gateway"),
    ("emporia-collector", "spiffe://theorg.asyla.org/d06/observability/emporia-collector"),
    ("scrape-proxy", "spiffe://theorg.asyla.org/d06/observability/scrape-proxy"),
    ("vector", "spiffe://theorg.asyla.org/d06/observability/vector"),
]
HOLDER_HOST, HOLDER_APP = "d05", "workload-identity"
# d05's `holder-image` first waits for the app's lock (a run of the host certificate's timer holds it
# for seconds, a deploy of that app for longer): HOLDER_LOCK_WAIT, on its command line. `add` then
# waits up to 180 s for SPIRE's server (workload-identity.sh CONTROLLER_WAIT; its last round may end
# 13 s later: a 3 s sleep and a 10 s docker exec). So `add` takes 60 + 193 = 253 s at most and `only`
# 60 s, each and some 30 s for SSH (its connect timeout is 10 s) and the writing: the script's own
# [ERROR] line always comes before this end. These are for each holder. A failed `add` ends the run, so
# at most one `add` reaches its limit; a failed `only` does not, so the `only` calls of a deploy share
# ONLY_BUDGET: more holders never make a deploy longer, and one `add` at its limit plus every `only`
# (285 + 180 s) stays under half of the 1500 s that host-maintenance gives a whole deploy. Each `only`
# has HOLDER_TIMEOUT["only"] or what is left; one for which nothing is left is skipped with a WARNING,
# as a failed one: d05 keeps its old image id beside the new one until the next deploy.
# A heal has `add` alone, last, and cuts it short (HEAL_TIMEOUT):
# the alerts are back by then, the id is normally listed already (then `add` takes seconds), and a heal
# killed by its caller's time limit would count as failed. What is cut on d05 goes on there. So that more
# holders do not make a heal longer, all of them share HEAL_BUDGET.
HOLDER_LOCK_WAIT = 60
HOLDER_TIMEOUT = {"add": 285, "only": 90}   # s
ONLY_BUDGET = 180   # s: all `only` calls of a deploy together; one for which nothing is left is skipped
HEAL_TIMEOUT = 60   # s: each of image-id and add in a heal, at most
HEAL_BUDGET = 120   # s: all of them together, for every holder; one for which nothing is left is skipped

# (component, the variable observability.sh up receives its wrapping token in, KV records): a
# record is a name under KV, or a full mount-first path when it starts with "secret/" (kv_path).
# Plain paths: vault_identity.py kv= takes no #field. One line per component, each with its own wrapped token.
def loki_client_names(registry: Path) -> list[str]:
    """The account names of a gateway registry in loki-clients.toml's format (its [clients.<name>]
    tables), in the file's order. No IDENTITIES line uses it since the gateways became HOLDERS
    (asyla #1848); a gateway's line put back by a back-out does."""
    return list(tomllib.loads(registry.read_text()).get("clients", {}))


IDENTITIES = [
    # None: every service that reads OpenBao signs in by its SPIFFE identity (HOLDERS): the three
    # gateways since asyla #1835 and #1848, alert-relay since #1849, its records its SPIFFE role's
    # policy's. With none, steps 5 and 6 run no minting tool and sign in to nothing (main).
]


class Stop(Exception):
    """A step failed: nothing after it runs."""


def stack_tag(script: Path) -> str:
    """The tag this repo's observability.sh runs (its OBSERVABILITY_TAG default): latest, or a theOrg
    observability commit a commit here pins."""
    m = TAG_LINE.search(script.read_text())
    if not m:
        raise Stop(f"{script}: no OBSERVABILITY_TAG=\"${{OBSERVABILITY_TAG_OVERRIDE:-latest|<sha>}}\" line")
    return m.group(1)


def stack_registry(script: Path) -> str:
    """The registry host[:port] this repo's observability.sh pulls theOrg's images from (its
    REGISTRY=): the only host a theOrg image may name, and the only one the pull token goes to."""
    m = REGISTRY_LINE.search(script.read_text())
    if not m:
        raise Stop(f"{script}: no REGISTRY=\"<host>\" line")
    return m.group(1)


def compose_pins(compose: Path, registry: str) -> list[str]:
    """The theOrg images this repo's compose.yml pins by digest, as it writes them. Each must be
    REGISTRY/REPO:<40-hex theOrg commit>@sha256:<64 hex>, else Stop: the commit is what its
    provenance is compared with. A commit or digest of zeros alone is a placeholder written before
    theOrg published the image (asyla #1849): Stop, in a heal (--installed) too."""
    pins = sorted({r for r in IMAGE_LINE.findall(compose.read_text()) if THEORG_REF.search(r) and "@" in r})
    for r in pins:
        if not (m := PIN_REF.fullmatch(r)) or split_ref(r)[0] != registry:
            raise Stop(f"{compose}: {r[:300]} is not {registry}/REPO:<40-hex commit>@sha256:<64 hex>; nothing minted")
        if not m[1].strip("0") or not m[2].removeprefix("sha256:").strip("0"):
            raise Stop(f"{compose}: {r} is a placeholder pin (zeros), not a published theOrg image: write the"
                       " commit and digest theOrg published (README.md); nothing minted")
    return pins


def compose_images(compose: Path) -> dict[str, str]:
    """{service: its image as this repo's compose.yml writes it}, for each service that has one."""
    images, service = {}, ""
    for line in compose.read_text().splitlines():
        if m := SERVICE_LINE.match(line):
            service = m[1]
        elif service and (m := IMAGE_LINE.match(line)):
            images[service] = m[1]
    return images


def wanted_images(images: dict[str, str], tag: str) -> set[str]:
    """The theOrg references compose.yml names (IMAGES, compose_images), as the host lists them: TAG in
    the place of ${OBSERVABILITY_TAG:?}. A pinned one is in it too."""
    return {i.replace("${OBSERVABILITY_TAG:?}", tag) for i in images.values() if THEORG_REF.search(i)}


def pin_commit(pin: str) -> str:
    """The theOrg commit in a pinned reference's tag."""
    return PIN_REF.fullmatch(pin)[1]


def kv_path(record: str) -> str:
    """A record's mount-first KV path: as given when it starts with "secret/", else under KV."""
    return record if record.startswith("secret/") else f"{KV}/{record}"


def identity_args(identities: list) -> list[str]:
    """One --identity per component: component=, env=, and a plain-path kv= per record."""
    out = []
    for component, env, records in identities:
        if not records:
            raise Stop(f"{component}: no KV record; take its line out of IDENTITIES to turn it off")
        out += ["--identity", ",".join([f"component={component}", f"env={env}"]
                                       + [f"kv={kv_path(r)}" for r in records])]
    return out


def start_argv(spec: dict) -> list[str]:
    """build_host.py starting the app only (its phase: apps, or late when after_external)."""
    a = app_of(spec)
    phase = "late" if a.get("after_external") else "apps"
    return [sys.executable, str(REPO / "scripts/build_host.py"), HOST, "build", "--only", phase,
            "--app", APP, "--apply"]


def mint_argv(tool_dir: Path, identities: list, spec: dict) -> list[str]:
    """vault_identity.py in token-role mode, then (after --) the start."""
    return ([sys.executable, "-I", str(tool_dir / "vault_identity.py"), "--token-role", VAULT_ROLE]
            + identity_args(identities) + ["--"] + start_argv(spec))


def app_of(spec: dict) -> dict:
    for a in spec.get("app", []):
        if a["name"] == APP:
            return a
    raise Stop(f"{HOST}/host.toml has no [[app]] {APP}")


def check_spec(spec: dict, identities: list) -> None:
    """Each identity's env= is a start_env_optional name of the app (else build_host would not send
    it), no two identities share a component or an env=, and the app has a verify (run after the
    start)."""
    if not app_of(spec).get("verify"):
        raise Stop(f"{HOST}/host.toml [[app]] {APP} has no verify: nothing would check the start")
    optional = set(app_of(spec).get("start_env_optional", []))
    envs = [e for _, e, _ in identities]
    comps = [c for c, _, _ in identities]
    if len(set(envs)) != len(envs) or len(set(comps)) != len(comps):
        raise Stop("IDENTITIES: each component once, each with its own variable")
    unsent = [e for e in envs if e not in optional]
    if unsent:
        raise Stop(f"{HOST}/host.toml [[app]] {APP} start_env_optional lacks {', '.join(unsent)}: "
                   f"build_host would not send it")


def child_env(base: dict, signed_in: str | None, spec: dict) -> dict:
    """The minting tool's environment: the caller's, without any other vault token or a stale
    wrapping token, with the hub token as BAO_TOKEN. SIGNED_IN None (no IDENTITIES, so no mint):
    no BAO_TOKEN either, for the start run directly."""
    drop = set(CALLER_TOKENS) | set(app_of(spec).get("start_env_optional", [])) | {"BAO_TOKEN", VAULT_TOKEN_ENV}
    env = {k: v for k, v in base.items() if k not in drop}
    if signed_in is not None:
        env["BAO_TOKEN"] = signed_in
    return env


def start_run(tool_dir: Path, identities: list, spec: dict, given: str | None, sign_in) -> tuple[list[str], dict]:
    """Steps 5 and 6: the argv and environment of the mint and then the start. With no identities,
    no sign-in (SIGN_IN is not called, GIVEN not used) and no minting tool: the start alone, with no
    vault token in its environment."""
    if not identities:
        return start_argv(spec), child_env(os.environ, None, spec)
    return mint_argv(tool_dir, identities, spec), child_env(os.environ, given if given is not None else sign_in(), spec)


def git(*args: str, check: bool = True) -> subprocess.CompletedProcess:
    """git on the theOrg clone: never a prompt (a fetch that wants a login fails instead), at most
    GIT_TIMEOUT s, else one Stop line."""
    env = {**os.environ, "GIT_TERMINAL_PROMPT": "0"}
    try:
        return subprocess.run(["git", "-C", str(THEORG_CLONE), *args], capture_output=True, text=True,
                              check=check, env=env, timeout=GIT_TIMEOUT)
    except subprocess.TimeoutExpired:
        raise Stop(f"git {args[0]} in {THEORG_CLONE}: no end in {GIT_TIMEOUT} s; nothing minted")


MAIN = "refs/remotes/origin/main"


def has_tool(tag: str) -> bool:
    return all(git("cat-file", "-e", f"{tag}:scripts/{f}", check=False).returncode == 0 for f in TOOL_FILES)


def check_tool(rev: str, pins: list[str]) -> None:
    """After a fetch of origin: REV (the images' revision), TOOL_REV and the commit of each of PINS
    are on the clone's origin/main (`latest` is pushed from main only), and the minting tool is the
    same at REV as at TOOL_REV, the commit asyla reviewed. Mints nothing, writes nothing."""
    if git("fetch", "--quiet", "origin", check=False).returncode != 0:
        print(f"  WARNING: git fetch origin in {THEORG_CLONE} failed; using the clone as it is")
    for what, c in (("R", rev), ("TOOL_REV", TOOL_REV),
                    *((f"the pin of {image_repo(p)},", pin_commit(p)) for p in pins)):
        if git("cat-file", "-e", f"{c}^{{commit}}", check=False).returncode != 0:
            raise Stop(f"{what} {c[:12]} is not in {THEORG_CLONE}; nothing minted")
        if git("merge-base", "--is-ancestor", c, MAIN, check=False).returncode != 0:
            raise Stop(f"{what} {c[:12]} is not on origin/main of {THEORG_CLONE}; nothing minted")
    if not has_tool(TOOL_REV):
        raise Stop(f"scripts/{' and '.join(TOOL_FILES)} at TOOL_REV {TOOL_REV[:12]} not in {THEORG_CLONE}; "
                   "nothing minted")
    d = git("diff", "--quiet", TOOL_REV, rev, "--", *(f"scripts/{f}" for f in TOOL_FILES), check=False)
    if d.returncode == 1:
        raise Stop(f"theOrg's minting tool changed between TOOL_REV {TOOL_REV[:12]} and R {rev[:12]}; review "
                   "it and bump TOOL_REV; nothing minted")
    if d.returncode != 0:
        raise Stop(f"git diff TOOL_REV R in {THEORG_CLONE}: exit {d.returncode}; nothing minted")


def unpack_tool(rev: str, pins: list[str], into: Path) -> None:
    """vault_identity.py and openbao.py at TOOL_REV into INTO (code only), once check_tool(REV, PINS)
    passed: the tool at R is the same, and only code asyla reviewed runs with its hub token."""
    check_tool(rev, pins)
    for f in TOOL_FILES:
        (into / f).write_text(git("show", f"{TOOL_REV}:scripts/{f}").stdout)
    if "--token-role" not in (into / "vault_identity.py").read_text():
        raise Stop(f"vault_identity.py at TOOL_REV {TOOL_REV[:12]} has no --token-role mode")


def redact(text: str, values: list[str]) -> str:
    for v in values:
        if v:
            text = text.replace(v, "...")
    return text


def theorg_images(refs: list[str], registry: str, what: str) -> list[str]:
    """The theOrg references of REFS, each on REGISTRY (else Stop: the pull token and the
    provenance reads go to that host only)."""
    theorg = [r for r in refs if THEORG_REF.search(r)]
    foreign = [r for r in theorg if split_ref(r)[0] != registry]
    if foreign:
        raise Stop(f"{what} names theOrg image(s) not on {registry}: {', '.join(sorted(foreign))[:300]}; "
                   "nothing minted")
    return theorg


def not_masters(host: str, theorg: list[str], tag: str, pins: list[str]) -> str:
    """Why THEORG, the theOrg images the host's installed script lists, are not this repo's: one that
    is neither of TAG nor exactly one of PINS, a pin it does not list, or none of TAG. "" when they
    are."""
    follow = [i for i in theorg if i not in pins]
    stale = [i for i in follow if not i.endswith(f":{tag}")]
    absent = [p for p in pins if p not in theorg]
    if follow and not stale and not absent:
        return ""
    return (f"{host}'s installed {APP}.sh lists {len(theorg)} theOrg image(s), {len(stale)} not of {tag[:12]}"
            + (f", and not the pinned {', '.join(image_name(p) for p in absent)}" if absent else "")
            + f": {host}'s scripts tree is not this repo's master; nothing minted")


def pinned_text(pins: list[str]) -> str:
    return f", {len(pins)} pinned in compose.yml ({', '.join(image_name(p) for p in pins)})" if pins else ""


def pull_images(spec: dict, tag: str, registry: str, pins: list[str]) -> list[str]:
    """`observability.sh images` on the host with the pull token over stdin (it pulls every theOrg
    image, a pinned one when missing); its theOrg images must be on REGISTRY and of TAG, or exactly
    PINS (the installed script is this repo's). Returns them."""
    a = app_of(spec)
    host = spec["host"]
    pairs = build_host.app_env(spec, a, start=False)
    cmd, stdin = build_host.env_command(pairs, f"{build_host.app_script(spec['apps_tree'], APP)} images")
    try:
        r = build_host.ssh(host, cmd, stdin=stdin, check=False, timeout=IMAGES_TIMEOUT)
    except subprocess.TimeoutExpired:
        raise Stop(f"`{APP}.sh images` on {host}: no end in {IMAGES_TIMEOUT} s; nothing minted, nothing started")
    if r.returncode != 0:
        tail = redact(r.stderr or "", [v for _, v in pairs])[-2000:]   # redact, then cut: no half value
        sys.stderr.write(tail + ("\n" if tail and not tail.endswith("\n") else ""))
        raise Stop(f"`{APP}.sh images` on {host}: exit {r.returncode}; nothing minted, nothing started")
    images = [ln.strip() for ln in r.stdout.splitlines() if ln.strip()]
    theorg = theorg_images(images, registry, f"{host}'s `{APP}.sh images`")
    why = not_masters(host, theorg, tag, pins)
    if why:
        raise Stop(f"{why}. Merge this change to master, then install master on {host}: {bootstrap_hint(host)}; "
                   "then run this again")
    print(f"  {len(images)} image(s) ready, {len([i for i in theorg if i not in pins])} theOrg image(s) of "
          f"{tag[:12]} pulled from {registry}{pinned_text(pins)}")
    return theorg


def installed_images(spec: dict, tag: str, registry: str, pins: list[str], wanted: set[str]) -> list[str]:
    """--installed: the theOrg images the host already has, with no pull (`observability.sh digests`,
    no token). Each must be of TAG (the installed script is this repo's) and carry a registry digest
    (one never pulled has none), else Stop before anything is minted. One of PINS that the host does not
    hold (pin_not_held) is a WARNING. It is left out, and so is each reference of its repository that is
    not in WANTED (wanted_images). One in WANTED stays and is checked as above (docstring, --installed).
    Returns the images that are not left out, as pull_images does."""
    host = spec["host"]
    digests = image_digests(spec, registry)
    held, out = [], set()
    for p in pins:
        why = pin_not_held(p, digests, wanted)
        if not why:
            held.append(p)
            continue
        print(f"  WARNING: {image_repo(p)}: {host} {why}, and compose.yml pins {image_name(p)}. The run goes on "
              f"without it: its service starts as {host} has it, if it can, and only the other images compose.yml "
              "names are checked here. It needs a deploy without --installed")
        out |= {r for r in digests if goes_with_pin(r, p, wanted)}
    digests = {r: ds for r, ds in digests.items() if r not in out}
    theorg = sorted(digests)
    why = not_masters(host, theorg, tag, held)
    if why:
        raise Stop(f"{why}. Install master on {host}: {bootstrap_hint(host)}; then run this again")
    absent = [image_name(i) for i in theorg if not digests[i]]
    if absent:
        raise Stop(f"--installed: {host} has no pulled copy of {', '.join(absent)}; nothing minted. "
                   "Run without --installed (it pulls first)")
    print(f"  {len(theorg) - len(held)} theOrg image(s) of {tag[:12]}{pinned_text(held)} already on {host}, "
          "each with a registry digest (no pull)")
    return theorg


def goes_with_pin(ref: str, pin: str, wanted: set[str]) -> bool:
    """REF is left out of a heal when the host does not hold PIN: it is PIN, or a reference of PIN's
    repository that is not in WANTED (wanted_images)."""
    return ref == pin or (split_ref(ref) == split_ref(pin) and ref not in wanted)


def pin_not_held(pin: str, digests: dict[str, list[str]], wanted: set[str]) -> str:
    """Why the host of DIGESTS (image_digests) does not hold PIN. "" when it lists PIN, has it by the
    pinned digest, and lists no reference of that repository that is not in WANTED (wanted_images)."""
    others = sorted(r for r in digests if r != pin and goes_with_pin(r, pin, wanted))
    if others:
        return "lists " + ", ".join(f"{'another pin, ' if '@' in r else ''}{image_name(r)}" for r in others)
    if pin not in digests:
        return "does not list it"
    if not digests[pin]:
        return "has no pulled copy of it"
    digest = PIN_REF.fullmatch(pin)[2]
    if digest not in digests[pin]:
        return f"has it by {', '.join(d[:19] for d in digests[pin])}, not by the pinned {digest[:19]}"
    return ""


def image_name(ref: str) -> str:
    """NAME:TAG of an image reference, without its digest."""
    return ref.split("@", 1)[0].rsplit("/", 1)[-1]


def image_repo(ref: str) -> str:
    """NAME of an image reference, without its tag."""
    return split_ref(ref)[1].rsplit("/", 1)[-1]


def split_ref(ref: str) -> tuple[str, str]:
    """(registry host, repository) of an image reference HOST/REPO[:TAG][@DIGEST]; ("", REF) without
    a host."""
    if "/" not in ref:
        return "", ref
    host, rest = ref.split("@", 1)[0].split("/", 1)
    return host, (rest.rsplit(":", 1)[0] if ":" in rest.rsplit("/", 1)[-1] else rest)


def image_digests(spec: dict, registry: str) -> dict[str, list[str]]:
    """Each theOrg image of the stack with the registry digest(s) the host pulled it by
    (`observability.sh digests`, no token): {reference: [sha256:<64 hex>, ...]}, [] for none ("-").
    Every theOrg image on REGISTRY; any other digest form stops."""
    host, script = spec["host"], build_host.app_script(spec["apps_tree"], APP)
    try:
        r = build_host.ssh(host, f"{script} digests", check=False, timeout=DIGESTS_TIMEOUT)
    except subprocess.TimeoutExpired:
        raise Stop(f"`{APP}.sh digests` on {host}: no end in {DIGESTS_TIMEOUT} s; nothing minted, nothing started")
    if r.returncode != 0:
        tail = (r.stderr or "")[-2000:]
        sys.stderr.write(tail + ("\n" if tail and not tail.endswith("\n") else ""))
        raise Stop(f"`{APP}.sh digests` on {host}: exit {r.returncode}; nothing minted, nothing started")
    out = {}
    lines = [ln.split() for ln in r.stdout.splitlines() if ln.strip()]
    for f in lines:
        if f[0] not in theorg_images([f[0]], registry, f"`{APP}.sh digests` on {host}"):
            continue
        ds = [] if f[1:] == ["-"] else f[1:]
        odd = [d for d in ds if not DIGEST.fullmatch(d)]
        if not f[1:] or odd:
            raise Stop(f"`{APP}.sh digests` on {host}: {image_name(f[0])}: "
                       f"{(odd[0][:24] if odd else 'nothing')!r} is not sha256:<64 hex>; nothing minted")
        out[f[0]] = ds
    if not out:
        raise Stop(f"`{APP}.sh digests` on {host} listed no theOrg image; nothing minted")
    return out


def origin(url: str) -> tuple[str, int]:
    """(host name, port) of an https URL, port 443 when it names none: what "the same host" means
    for the Authorization header."""
    u = urllib.parse.urlsplit(url)
    try:
        port = u.port
    except ValueError:
        raise Stop(f"{u.hostname}: a URL with a port that is not a number; nothing minted")
    return (u.hostname or "", port or 443)


class AuthStaysRedirect(urllib.request.HTTPRedirectHandler):
    """A redirect keeps the Authorization header only to https on the same host and port; to any
    other it goes without it, and a redirect off https is refused. urllib's own handler copies
    every header to wherever the redirect points."""

    def redirect_request(self, req, fp, code, msg, headers, newurl):
        new = super().redirect_request(req, fp, code, msg, headers, newurl)
        if new is None:
            return None
        to, was = urllib.parse.urlsplit(new.full_url), urllib.parse.urlsplit(req.full_url)
        if to.scheme != "https":
            raise Stop(f"{was.hostname}: a redirect off https ({to.scheme or 'no scheme'}); nothing minted")
        if origin(new.full_url) != origin(req.full_url):
            new.remove_header("Authorization")
        return new


OPENER = urllib.request.build_opener(AuthStaysRedirect)


def read_capped(r, url: str) -> bytes:
    """A response body of at most MAX_BODY bytes, else Stop (nothing larger is read)."""
    body = r.read(MAX_BODY + 1)
    if len(body) > MAX_BODY:
        raise Stop(f"{urllib.parse.urlsplit(url).hostname}: an answer over {MAX_BODY // (1024 * 1024)} MiB; "
                   "nothing minted")
    return body


def http_get(url: str, headers: dict) -> tuple[int, dict, bytes]:
    """(status, lower-cased headers, body) of a GET; an HTTP error status is returned, not raised.
    Only https (a redirect too: AuthStaysRedirect); a body over MAX_BODY stops."""
    if urllib.parse.urlsplit(url).scheme != "https":
        raise Stop(f"{urllib.parse.urlsplit(url).hostname}: not https; nothing minted")
    try:
        with OPENER.open(urllib.request.Request(url, headers=headers), timeout=REGISTRY_TIMEOUT) as r:
            return r.status, {k.lower(): v for k, v in r.headers.items()}, read_capped(r, url)
    except urllib.error.HTTPError as e:
        return e.code, {k.lower(): v for k, v in (e.headers or {}).items()}, b""
    except (urllib.error.URLError, http.client.HTTPException, OSError) as e:
        raise Stop(f"{urllib.parse.urlsplit(url).hostname}: {getattr(e, 'reason', None) or type(e).__name__}; "
                   "nothing minted")


class Registry:
    """Read-only access to one registry: the pull token (Basic) only to its own token realm, https on
    the same host, for a pull-scoped bearer token per repository; the bearer only to that host."""

    def __init__(self, host: str, secret: str):
        self.host, self.tokens, self.realm, self.service = host, {}, "", ""
        self.basic = base64.b64encode(f"{REGISTRY_USER}:{secret}".encode()).decode()

    def bearer(self, repo: str) -> str:
        if repo not in self.tokens:
            if not self.realm:
                st, h, _ = http_get(f"https://{self.host}/v2/", {})
                auth = h.get("www-authenticate", "")
                ch = dict(re.findall(r'(\w+)="([^"]*)"', auth))
                realm = urllib.parse.urlsplit(ch.get("realm", ""))
                if (st != 401 or not auth.lower().startswith("bearer ") or realm.scheme != "https"
                        or origin(realm.geturl()) != origin(f"https://{self.host}")):
                    raise Stop(f"{self.host}/v2/: HTTP {st}, no Bearer realm on {self.host} over https; "
                               "the pull token is not sent; nothing minted")
                self.realm, self.service = ch["realm"], ch.get("service", "")
            q = urllib.parse.urlencode({"service": self.service, "scope": f"repository:{repo}:pull"})
            st, _, body = http_get(f"{self.realm}{'&' if '?' in self.realm else '?'}{q}",
                                   {"Authorization": f"Basic {self.basic}"})
            if st != 200:
                raise Stop(f"{self.host}: a pull token for {repo}: HTTP {st}; nothing minted")
            answer = json.loads(body)
            self.tokens[repo] = answer.get("token") or answer["access_token"]
        return self.tokens[repo]

    def get(self, repo: str, kind: str, ref: str) -> dict:
        """A manifest or blob by its digest REF, whose body must hash to REF (content-addressed:
        what any host on the way answers cannot stand in for it)."""
        if not isinstance(ref, str) or not DIGEST.fullmatch(ref):
            raise Stop(f"{self.host}/{repo} {kind}: {str(ref)[:24]!r} is not sha256:<64 hex>; nothing minted")
        h = {"Authorization": f"Bearer {self.bearer(repo)}", "Accept": INDEX_ACCEPT}
        st, _, body = http_get(f"https://{self.host}/v2/{repo}/{kind}/{ref}", h)
        if st != 200:
            raise Stop(f"{self.host}/{repo} {kind} {ref[:19]}: HTTP {st}; nothing minted")
        if "sha256:" + hashlib.sha256(body).hexdigest() != ref:
            raise Stop(f"{self.host}/{repo} {kind} {ref[:19]}: the answer does not hash to its digest; nothing minted")
        return json.loads(body)


def provenance_vcs(predicate: dict) -> dict:
    """buildkit's vcs record in a SLSA provenance predicate (v1, or v0.2), or {}."""
    v1 = ((predicate.get("runDetails") or {}).get("metadata") or {}).get("buildkit_metadata") or {}
    v02 = (predicate.get("metadata") or {}).get("https://mobyproject.org/buildkit@v1#metadata") or {}
    vcs = v1.get("vcs") or v02.get("vcs") or {}
    return vcs if isinstance(vcs, dict) else {}


def revisions_of(reg: Registry, repo: str, digest: str) -> set[str]:
    """The theOrg commits the provenance attestations of image index DIGEST name: one per
    attestation, "" for one that names none of theOrg observability's (on the registry's host).
    Empty: no attestation."""
    revs, forge = set(), origin(f"https://{reg.host}")[0]
    for m in reg.get(repo, "manifests", digest).get("manifests", []):
        if (m.get("annotations") or {}).get("vnd.docker.reference.type") != "attestation-manifest":
            continue
        layers = [la for la in reg.get(repo, "manifests", m["digest"]).get("layers", [])
                  if "slsa.dev/provenance" in (la.get("annotations") or {}).get("in-toto.io/predicate-type", "")]
        if not layers:
            revs.add("")
        for la in layers:
            vcs = provenance_vcs(reg.get(repo, "blobs", la["digest"]).get("predicate") or {})
            src = urllib.parse.urlsplit(str(vcs.get("source", "")).lower())
            rev = str(vcs.get("revision", ""))
            ok = (src.scheme == "https" and src.hostname == forge
                  and src.path.rstrip("/").removesuffix(".git") == THEORG_SOURCE)
            revs.add(rev if ok and REVISION.fullmatch(rev) else "")
    return revs


def pin_revisions(reg: Registry, ref: str, digest: str, installed: bool) -> tuple[set[str] | None, str]:
    """(revisions_of the pinned image REF by DIGEST, ""). With INSTALLED, when the registry does not
    give them or they are not understood: (None, why). Without it that is a Stop, as for any image."""
    try:
        return revisions_of(reg, split_ref(ref)[1], digest), ""
    except Stop as e:
        if not installed:
            raise
        return None, str(e).removesuffix("; nothing minted")
    except (ValueError, KeyError, TypeError, AttributeError) as e:
        if not installed:
            raise
        return None, f"the registry's answer was not understood ({type(e).__name__})"


def stack_revision(spec: dict, tag: str, registry: str, pulled: list[str], pins: list[str],
                   installed: bool, wanted: set[str]) -> tuple[str, list[str]]:
    """(R, the pins that hold). R is the one theOrg observability commit every pulled theOrg image that
    follows TAG was built from (docstring, step 2): `digests` must list the theOrg images `images`
    pulled (PULLED), all on REGISTRY, and each digest's provenance must name exactly one commit, the
    same for all. A pinned TAG must be that commit. An image of PINS is read by its pinned digest only,
    which the host must have it by, and must be built from the commit in its own tag, whatever the
    others say. With INSTALLED one whose provenance cannot be read is a WARNING, and a pin that
    installed_images left out of PULLED has no part here and is not in the answer (docstring,
    --installed). Nor has a reference of a pin's repository that is in neither PULLED nor WANTED
    (wanted_images). One in WANTED that is not a pin is never left out."""
    digests = image_digests(spec, registry)
    if installed:
        digests = {r: ds for r, ds in digests.items()
                   if r in pulled or not any(goes_with_pin(r, p, wanted) for p in pins)}
        pins = [p for p in pins if p in pulled]
    # As sets: `images` names an image once per service (the three gateways share one image),
    # `digests` once per image.
    if sorted(digests) != sorted(set(pulled)):
        raise Stop(f"`{APP}.sh digests` on {spec['host']} lists other theOrg images than `images` pulled "
                   f"({len(digests)} vs {len(pulled)}); nothing minted")
    secret = build_host.from_env(app_of(spec)["pull_token_env"], f"[[app]] {APP} pull_token_env")
    reg, found, bad, not_read = Registry(registry, secret), {}, [], {}
    try:
        for ref, ds in sorted(digests.items()):
            if not ds:
                bad.append(f"{image_name(ref)}: no registry digest on {spec['host']}")
                continue
            pin = PIN_REF.fullmatch(ref) if ref in pins else None
            if pin and pin[2] not in ds:
                bad.append(f"{image_name(ref)}: {spec['host']} has it by {', '.join(d[:19] for d in ds)}, not by "
                           f"the pinned {pin[2][:19]}")
                continue
            if pin:
                ds = [pin[2]]
                revs, why = pin_revisions(reg, ref, pin[2], installed)
                if revs is None:
                    not_read[ref] = why
                    continue
                per = [revs]
            else:
                per = [revisions_of(reg, split_ref(ref)[1], d) for d in ds]
            named = set().union(*per) - {""}
            unread = sum(1 for r in per if not r or "" in r)   # no attestation, or one naming no theOrg commit
            if unread:
                bad.append(f"{image_name(ref)}: no theOrg revision in its provenance ({unread} of {len(ds)} digest(s))")
            elif len(named) != 1:
                bad.append(f"{image_name(ref)}: revisions {', '.join(sorted(r[:12] for r in named))}")
            elif pin:
                if named != {pin[1]}:
                    bad.append(f"{image_name(ref)}: the pinned digest was built from {named.pop()[:12]}, not from "
                               "the commit in its tag")
            else:
                found[ref] = named.pop()
    except (ValueError, KeyError, TypeError, AttributeError) as e:
        raise Stop(f"the registry's answer was not understood ({type(e).__name__}); nothing minted")
    if bad:
        raise Stop(f"the theOrg images' build revision cannot be read: {'; '.join(bad)}; nothing minted")
    commits = sorted(set(found.values()))
    if len(commits) != 1:
        raise Stop("the theOrg images were built from different commits: "
                   + "; ".join(f"{image_name(r)} {c[:12]}" for r, c in sorted(found.items()))
                   + "; nothing minted (a publish may have been running: run this again after it ends)")
    rev = commits[0]
    if tag != "latest" and not rev.startswith(tag):
        raise Stop(f"the images of {tag[:12]} name {rev[:12]} as their build revision; nothing minted")
    print(f"  theOrg observability revision {rev} (the provenance of the {len(found)} pulled theOrg "
          f"images, each read by its registry digest)")
    for p in pins:
        c = pin_commit(p)
        if p in not_read:
            print(f"  WARNING: {image_name(p)}: its provenance cannot be read: {not_read[p]}. The run goes on: "
                  f"compose.yml pins its digest, and {spec['host']} already has the image by it. If the registry lost "
                  f"it, {spec['host']}'s copy is the only one")
        print(f"  {image_repo(p)} is pinned in compose.yml at theOrg observability {c} "
              f"({'not confirmed: the WARNING above' if p in not_read else 'its provenance says so too'}): "
              f"{'the same commit' if c == rev else 'another commit than the others'}")
    return rev, pins


def holder_script() -> str:
    return build_host.app_script(HOLDER_HOST, HOLDER_APP)


def holder_image_id(spec: dict, service: str, limit: int) -> str:
    """The id of the image the host has for SERVICE, as its compose.yml names it (`observability.sh
    image-id`, no token, no pull), within LIMIT s. Any other answer: Stop."""
    host = spec["host"]
    what = f"`{APP}.sh image-id {service}` on {host}"
    try:
        r = build_host.ssh(host, f"{build_host.app_script(spec['apps_tree'], APP)} image-id {service}",
                           check=False, timeout=limit)
    except subprocess.TimeoutExpired:
        raise Stop(f"{what}: no end in {limit} s")
    except (build_host.Fail, OSError) as e:
        raise Stop(f"{what}: {e}")
    if r.returncode == 2:   # its usage: an unknown switch (image-id's own failures are 1)
        raise Stop(f"{what}: exit 2: {host}'s scripts tree is older than this repo's master. Install master on "
                   f"{host}: {bootstrap_hint(host)}")
    if r.returncode != 0:
        raise Stop(f"{what}: exit {r.returncode}: {(r.stderr or '').strip()[-500:]}")
    image = r.stdout.removesuffix("\n")
    if not DIGEST.fullmatch(image):
        raise Stop(f"{what}: {image[:24]!r} is not sha256:<64 hex>")
    return image


def holder_image(how: str, spiffe_id: str, image: str, limit: int) -> None:
    """`workload-identity.sh holder-image add|only SPIFFE_ID IMAGE_ID` on d05, its lines shown as they
    come, within LIMIT s. No token and no stdin. Any failure: Stop."""
    what = f"`{HOLDER_APP}.sh holder-image {how}` on {HOLDER_HOST}"
    sys.stdout.flush()
    try:
        r = build_host.ssh(HOLDER_HOST, f"WORKLOAD_IDENTITY_LOCK_WAIT={HOLDER_LOCK_WAIT} {holder_script()} "
                                        f"holder-image {how} {spiffe_id} {image}",
                           check=False, stream=True, timeout=limit)
    except subprocess.TimeoutExpired:
        raise Stop(f"{what}: no end in {limit} s")
    except (build_host.Fail, OSError) as e:
        raise Stop(f"{what}: {e}")
    if r.returncode == 2:   # its usage
        raise Stop(f"{what}: exit 2: {HOLDER_HOST}'s scripts tree is older than this repo's master. Install master "
                   f"on {HOLDER_HOST}: {bootstrap_hint(HOLDER_HOST)}")
    if r.returncode != 0:
        raise Stop(f"{what}: exit {r.returncode} (its lines are above)")


def holders_not_held(images: dict[str, str], pins: list[str], held: list[str]) -> set[str]:
    """The HOLDERS services whose image in compose.yml (IMAGES, compose_images) is one of PINS that is
    not in HELD: the host does not have the image this repo pins."""
    return {service for service, _ in HOLDERS if images.get(service) in set(pins) - set(held)}


def add_holder_images(spec: dict, installed: bool, not_held: set[str]) -> dict[str, str]:
    """Step 4: {SPIFFE id: image id} of each holder whose image on the host is on d05's list and known
    to SPIRE. Before the mint a failure is a Stop, nothing minted; with INSTALLED this runs after the
    verify, a failure is a WARNING, and the holder is not in the answer; all holders together then have
    HEAL_BUDGET, and one for which nothing is left is a WARNING too. A service in NOT_HELD is
    skipped: its image is not the pinned one, so no id of it goes to d05."""
    added = {}
    end = time.monotonic() + HEAL_BUDGET

    def limit(deploy: int) -> int:
        """The time limit of one call: DEPLOY, or in a heal HEAL_TIMEOUT or what is left of the budget."""
        if not installed:
            return deploy
        left = int(end - time.monotonic())
        if left < 1:
            raise Stop(f"d05's list not asked: nothing is left of the {HEAL_BUDGET} s that a heal has for all holders")
        return min(HEAL_TIMEOUT, left)

    for service, spiffe_id in HOLDERS:
        if service in not_held:
            print(f"  {service}: skipped, because {spec['host']} does not have its pinned image (the WARNING above)")
            continue
        try:
            image = holder_image_id(spec, service, limit(DIGESTS_TIMEOUT))
            print(f"  {service}: image {image} on {spec['host']}; {HOLDER_HOST} may give it {spiffe_id}")
            holder_image("add", spiffe_id, image, limit(HOLDER_TIMEOUT["add"]))
        except Stop as e:
            if not installed:
                raise Stop(f"{e}; nothing minted, nothing started")
            print(f"  WARNING: {service}: {e}. The heal does not fail for it: the rest runs and verifies. If "
                  f"{HOLDER_HOST} lists images for {service}, it gets its identity only when this one is among them; "
                  f"if {HOLDER_HOST} lists none, any image with its compose labels gets it")
            continue
        added[spiffe_id] = image
    return added


def only_holder_images(spec: dict, added: dict[str, str]) -> None:
    """Step 8, after a verify that passed (so each holder runs the image of its id in ADDED and works),
    never in a heal: each holder may have no other image. All holders together have ONLY_BUDGET, each
    HOLDER_TIMEOUT["only"] or what is left; one for which nothing is left is a WARNING and not asked,
    and the rest go on. A failure or a skip is a Stop at the end that says what runs and what d05
    still accepts."""
    failed = []
    end = time.monotonic() + ONLY_BUDGET
    for service, spiffe_id in HOLDERS:
        again = (f"{HOLDER_HOST} may still accept its old image id too. Run this again, or on "
                 f"{HOLDER_HOST}: {holder_script()} holder-image only {spiffe_id} {added[spiffe_id]}")
        left = int(end - time.monotonic())
        if left < 1:
            skipped = f"{HOLDER_HOST} not asked: nothing is left of the {ONLY_BUDGET} s that a deploy has for all holders' only"
            print(f"  WARNING: {service}: {skipped}")
            failed.append(f"{service}: {skipped}: {again}")
            continue
        try:
            holder_image("only", spiffe_id, added[spiffe_id], min(HOLDER_TIMEOUT["only"], left))
        except Stop as e:
            failed.append(f"{service}: {e}: {again}")
    if failed:
        raise Stop(f"{APP} runs on {spec['host']} and verifies, but {'; '.join(failed)}")


def bootstrap_hint(host: str) -> str:
    """The command that installs master's scripts tree on HOST (its update_scripts.sh from GitLab
    master, the deploy token over SSH stdin: build_host.py phase_bootstrap)."""
    return (f"cd ~/local/asyla && python3 core/tools/credentials.py exec ASYLA_HOSTS_DEPLOY_USER "
            f"ASYLA_HOSTS_DEPLOY_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py {host} build "
            f"--only bootstrap --apply")


def run_start(argv: list[str], env: dict) -> tuple[int, bool]:
    """The mint and then the start (ARGV), their stdout passed through line by line. Returns
    (exit, started). started is False when vault_identity.py printed an `::error::` line: it does
    so for every failure, before it runs the start ("Any failure exits 1 before the command runs",
    its header at the tag). build_host.py and observability.sh print no `::error::` line."""
    said_error = False
    env = {**env, "PYTHONUNBUFFERED": "1"}   # build_host's lines as they come (vault_identity.py flushes)
    with subprocess.Popen(argv, env=env, stdout=subprocess.PIPE, text=True) as p:
        for line in p.stdout:
            sys.stdout.write(line)
            sys.stdout.flush()
            said_error = said_error or line.startswith("::error::")
    return p.returncode, not said_error


def verify_app(spec: dict, rev: str = "", installed: bool = False) -> None:
    """The app's own verify on the host, as build_host.py's verify phase runs it (no token, its
    output shown as it comes), with OBSERVABILITY_REVISION=REV (a sha, not a secret) when given.
    With INSTALLED also OBSERVABILITY_HEAL=1: it warns about a SPIFFE holder and fails for everything
    else. observability.sh verify waits for the services and the first scrapes, up to its
    VERIFY_WAIT_S per wait."""
    a, host = app_of(spec), spec["host"]
    if rev and not REVISION.fullmatch(rev):
        raise Stop(f"revision {rev[:12]!r} is not a 40-hex sha")
    what = ("OBSERVABILITY_HEAL=1 " if installed else "") + (f"OBSERVABILITY_REVISION={rev} " if rev else "") \
        + f"{build_host.app_script(spec['apps_tree'], APP)} {' '.join(a['verify'])}"
    try:
        r = build_host.ssh(host, what, check=False, stream=True, timeout=VERIFY_TIMEOUT)
    except subprocess.TimeoutExpired:
        raise Stop(f"`{what}` on {host}: no end in {VERIFY_TIMEOUT} s; the stack started, its state is "
                   f"not known: run it again on {host}")
    if r.returncode != 0:
        raise Stop(f"`{what}` on {host}: exit {r.returncode} (its lines are above): the stack started "
                   f"but does not verify")


def hub_sign_in() -> str:
    """asyla's hub token from secrets-vault's client, in this process only (never printed)."""
    sys.path.insert(0, str(SECRETS_CLIENT))
    import openbao_client as oc  # noqa: E402
    hub = oc.hub_name()
    if hub != HUB:
        raise Stop(f"the working directory is in hub {hub!r}, not {HUB!r}: run from ~/local/asyla")
    for n in ("OPENBAO_TOKEN", "OPENBAO_TOKEN_FILE"):   # the hub's own sign-in, never another token
        os.environ.pop(n, None)
    try:
        tok = oc.token()
    except oc.OpenBaoError as e:
        raise Stop(f"asyla's hub token: {e}")
    if not tok:
        raise Stop("asyla's hub token: empty")
    return tok


def take_given_token() -> str | None:
    """VAULT_TOKEN_ENV's value, taken out of this process's environment (so no child gets it under
    that name), or None when it is unset. Set but empty, or with a blank inside: Stop. Never
    printed."""
    raw = os.environ.pop(VAULT_TOKEN_ENV, None)
    if raw is None:
        return None
    tok = raw.strip()
    if not tok:
        raise Stop(f"{VAULT_TOKEN_ENV} is set but empty; nothing contacted")
    if any(c.isspace() or not c.isprintable() for c in tok):
        raise Stop(f"{VAULT_TOKEN_ENV} is not one token (a blank or a control character inside); nothing contacted")
    return tok


def show_plan(spec: dict, tag: str, registry: str, pins: list[str], identities: list, given_token: bool = False,
              installed: bool = False) -> None:
    a = app_of(spec)
    pull = a.get("pull_token_env")
    script = build_host.app_script(spec['apps_tree'], APP)
    print(f"deploy {APP} on {spec['host']} (token role {VAULT_ROLE}), theOrg observability images "
          f"{registry}/theorg/*:{tag[:12]}" + (" as installed (no pull)" if installed else ""))
    print(f"  pull token {pull}: {'set' if pull and os.environ.get(pull) else 'MISSING'} (names only)")
    if installed:
        print(f"1. {spec['host']}: {script} digests (no token, no pull): the images it already has; theOrg "
              f"images must be {registry}/...:{tag[:12]}, each with a registry digest")
    else:
        print(f"1. {spec['host']}: {script} images (over SSH stdin: {build_host.pull_env_name(APP)}): pulls "
              f"every theOrg image (others when missing); theOrg images must be {registry}/...:{tag[:12]}")
    print(f"2. {spec['host']}: {script} digests (the same theOrg images); the registry's provenance of each "
          f"digest (by digest, hash-checked) must name exactly one theOrg commit R"
          f"{' (= ' + tag[:12] + ')' if tag != 'latest' else ''}, source on {origin('https://' + registry)[0]}")
    for p in pins:
        print(f"   pinned in compose.yml, so not of that tag and not part of R: {p}: d06 must list exactly this, have "
              f"it by this digest"
              + (" (else a WARNING, and the run goes on without it: no steps 3 and 4 for it)" if installed else "")
              + ", and its provenance must name the commit in the tag"
              + (" (one that cannot be read: a WARNING, the run goes on)" if installed else ""))
    print(f"3. git fetch origin in {THEORG_CLONE}; R and TOOL_REV {TOOL_REV[:12]} on its origin/main"
          f"{' (each pin too)' if pins else ''}; "
          f"scripts/{{{','.join(TOOL_FILES)}}} the same at R as at TOOL_REV; git show "
          f"TOOL_REV:scripts/{{{','.join(TOOL_FILES)}}} into a private temp dir (removed after)")
    lock = f"WORKLOAD_IDENTITY_LOCK_WAIT={HOLDER_LOCK_WAIT} {holder_script()} holder-image"

    def show_add() -> None:
        for service, spiffe_id in HOLDERS:
            print(f"4. {spec['host']}: {script} image-id {service}: the image id I of the SPIFFE holder {service}"
                  + (f" (a heal: only now, after a verify that passed; all holders together at most {HEAL_BUDGET} s)"
                     if installed else ""))
            limit = HEAL_TIMEOUT if installed else HOLDER_TIMEOUT["add"]
            print(f"   {HOLDER_HOST}: {lock} add {spiffe_id} I (no token; at most {limit} s); a failure: "
                  + ("a WARNING" if installed else "exit 1, nothing minted"))

    if not installed:
        show_add()
    start = start_argv(spec)
    start_text = ' '.join(['python3', str(Path(start[1]).relative_to(REPO))] + start[2:])
    if not identities:
        print(f"5. no vault token: IDENTITIES is empty, so no hub sign-in"
              + (f" ({VAULT_TOKEN_ENV} is set, and not used)" if given_token else "")
              + f"; {', '.join(CALLER_TOKENS)} removed from the start's environment")
        print(f"6. nothing to mint (no vault_identity.py); the start: {start_text}")
        print("   (observability.sh up gets no wrapped token)")
    else:
        who = (f"the vault token {VAULT_TOKEN_ENV} gave (set)" if given_token
               else "asyla's hub token (openbao_client.token(), cwd hub)")
        print(f"5. {who} as BAO_TOKEN in the minting tool's environment only; {', '.join(CALLER_TOKENS)} removed")
        print(f"6. vault_identity.py --token-role {VAULT_ROLE}:")
        for component, env, records in identities:
            print(f"     {component:18} -> {env}  kv: {', '.join(kv_path(r) for r in records)}")
        print(f"   then: {start_text}")
        print(f"   (observability.sh up gets {', '.join(e for _, e, _ in identities)} over SSH stdin)")
    print(f"7. {spec['host']}: {'OBSERVABILITY_HEAL=1 ' if installed else ''}OBSERVABILITY_REVISION=R {script} "
          f"{' '.join(app_of(spec).get('verify', []))} (no token); a failure exits 1"
          + (f" ({', '.join(s for s, _ in HOLDERS)}: a WARNING)" if installed and HOLDERS else ""))
    if installed:
        show_add()
        print(f"8. not in a heal: {HOLDER_HOST} keeps every image id it has")
        return
    for _, spiffe_id in HOLDERS:
        print(f"8. {HOLDER_HOST}: {lock} only {spiffe_id} I (no token; at most {HOLDER_TIMEOUT['only']} s, all holders "
              f"together at most {ONLY_BUDGET} s), after a verify that passed; a failure or no time left: exit 1")


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    mode = p.add_mutually_exclusive_group()
    mode.add_argument("--dry-run", action="store_true", help="print the plan; mint nothing, contact nothing")
    mode.add_argument("--revision-only", action="store_true",
                      help="steps 1-3 (pull, digests, provenance, origin/main, TOOL_REV check), print R; "
                           "no hub token, mint nothing, start nothing")
    p.add_argument("--installed", action="store_true",
                   help="no pull: mint and start on the images the host already has (new tokens, no update)")
    args = p.parse_args(argv)
    try:
        given = take_given_token()   # first: out of os.environ before any child (git, ssh) runs
        spec = build_host.load_spec(HOST)
        check_spec(spec, IDENTITIES)
        tag = stack_tag(HERE / f"{APP}.sh")
        registry = stack_registry(HERE / f"{APP}.sh")
        pins = compose_pins(HERE / "compose.yml", registry)
        images_of = compose_images(HERE / "compose.yml")
        wanted = wanted_images(images_of, tag)
        show_plan(spec, tag, registry, pins, IDENTITIES, given is not None, args.installed)

        def images() -> list[str]:
            if args.installed:
                return installed_images(spec, tag, registry, pins, wanted)
            return pull_images(spec, tag, registry, pins)

        if args.dry_run:
            print("DRY RUN: nothing minted, nothing contacted")
            return 0
        a = app_of(spec)
        build_host.from_env(a["pull_token_env"], f"[[app]] {APP} pull_token_env")   # unset: stop here
        if args.revision_only:
            print("REVISION ONLY: steps 1-3, then stop")
            build_host.step("images")
            pulled = images()
            build_host.step("revision")
            rev, held = stack_revision(spec, tag, registry, pulled, pins, args.installed, wanted)
            build_host.step("tool check")
            check_tool(rev, held)
            print(f"R = {rev} (theOrg observability, on origin/main; the minting tool there is the same as "
                  f"at TOOL_REV {TOOL_REV[:12]})")
            print("REVISION ONLY: nothing minted, nothing started")
            return 0
        tool_dir = Path(tempfile.mkdtemp(prefix="obs-mint-"))                     # 0700
        try:
            build_host.step("images")
            pulled = images()
            build_host.step("revision")
            rev, held = stack_revision(spec, tag, registry, pulled, pins, args.installed, wanted)
            build_host.step("tool")
            unpack_tool(rev, held, tool_dir)
            not_held = holders_not_held(images_of, pins, held)   # none without --installed
            if not args.installed:
                build_host.step("holder images: add")
                added = add_holder_images(spec, False, not_held)
            build_host.step("mint and start" if IDENTITIES else "start (no identity to mint)")
            run_argv, env = start_run(tool_dir, IDENTITIES, spec, given, hub_sign_in)
            try:
                rc, started = run_start(run_argv, env)
            except OSError as e:
                raise Stop(f"cannot run vault_identity.py: {type(e).__name__}; nothing minted, nothing started")
        finally:
            shutil.rmtree(tool_dir, ignore_errors=True)
        host, script = spec["host"], build_host.app_script(spec["apps_tree"], APP)
        if rc != 0 and not started:
            print(f"stopped: the mint failed (exit {rc}; vault_identity.py's ::error:: line is above): "
                  f"nothing started")
            return rc
        if rc != 0:
            print(f"stopped: the start failed (exit {rc}; its lines are above): the stack may be partly "
                  f"recreated. On {host}, run `{script} status` and `{script} verify`")
            return rc
        build_host.step("verify")
        verify_app(spec, rev, args.installed)
        if args.installed:   # the alerts are back: now d05, and no `only` (the docstring, --installed)
            build_host.step("holder images: add")
            add_holder_images(spec, True, not_held)
        else:
            build_host.step("holder images: only")
            only_holder_images(spec, added)
        print(f"{APP} started on {host} with {len(IDENTITIES)} vault identities and {len(HOLDERS)} SPIFFE "
              f"holder(s) at theOrg observability {rev}"
              + "".join(f" ({image_repo(p)} pinned at {pin_commit(p)[:12]})" if p in held else
                        f" ({image_repo(p)} not at its pin: the WARNING above)" for p in pins) + ", and verifies"
              + (f" (a heal: {', '.join(s for s, _ in HOLDERS)} only warns, and {HOLDER_HOST} keeps every image id it has)"
                 if args.installed and HOLDERS else ""))
        return 0
    except (Stop, build_host.Fail) as e:
        print(f"stopped: {e}")
        return 1
    except subprocess.CalledProcessError as e:   # git show (names only in its command)
        print(f"stopped: {' '.join(e.cmd)}: exit {e.returncode}")
        return 1


if __name__ == "__main__":
    sys.exit(main())
