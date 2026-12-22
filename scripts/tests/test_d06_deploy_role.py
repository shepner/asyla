#!/usr/bin/env python3
"""Offline test of d06/apps/observability/deploy_role.py: the plan it builds, and what each step
sends where. No SSH, no vault, no git, no registry: subprocess.run, build_host.ssh and http_get
are replaced so that any contact fails the test (run_start's own cases run a local python child,
and alert_test_cases a local bash child with docker and the relay stubbed, as prometheus_files_cases
does with docker and curl, nothing else; the registry cases answer from a stand-in registry in this
file).

    python3 scripts/tests/test_d06_deploy_role.py

Exit 0 when every case passes.
"""
from __future__ import annotations

import base64
import contextlib
import functools
import io
import json
import os
import shlex
import subprocess
import sys
import tempfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "d06/apps/observability"))
import deploy_role as dr  # noqa: E402

bh = dr.build_host


def _no_contact(*a, **kw):
    raise AssertionError(f"the test reached out: {a[:1]}")


REAL_HTTP_GET = dr.http_get
REAL_RUN = subprocess.run   # alert_test_cases only: a local bash child with every contact stubbed
subprocess.run = _no_contact
bh.ssh = _no_contact
dr.http_get = _no_contact

# compose_pins refuses a placeholder pin (zeros), as compose.yml held for alert-relay until theOrg
# observability PR 403 merged (asyla #1849). So every case that reads this repo's compose.yml
# through compose_pins or compose_images reads a stand-in: the same file, any placeholder pin made
# a test-only one. placeholder_cases test the refusal on the real functions.
REAL_COMPOSE_PINS, REAL_COMPOSE_IMAGES = dr.compose_pins, dr.compose_images
REAL_COMPOSE = dr.HERE / "compose.yml"
ZERO_PIN = f":{'0' * 14}@sha256:{'0' * 64}"
FIXTURE_PIN = f":{'1' * 14}@sha256:{'d' * 64}"
_STAND_IN_DIR = tempfile.TemporaryDirectory()
STAND_IN_COMPOSE = Path(_STAND_IN_DIR.name) / "compose.yml"
STAND_IN_COMPOSE.write_text(REAL_COMPOSE.read_text().replace(ZERO_PIN, FIXTURE_PIN))


def _stand_in(compose: Path) -> Path:
    return STAND_IN_COMPOSE if Path(compose) == REAL_COMPOSE else compose


dr.compose_pins = lambda compose, registry: REAL_COMPOSE_PINS(_stand_in(compose), registry)
dr.compose_images = lambda compose: REAL_COMPOSE_IMAGES(_stand_in(compose))

TAG ="f7579118fdac5d90101a5ec6698200ae2c9d836f"
REV = "a" * 40   # a stand-in revision
# Since asyla #1849 dr.IDENTITIES is empty (every service that reads OpenBao is a holder). The token
# mode's cases run with TOKENED in its place, a made-up component; empty_identities_cases run the real one.
TOKENED = [("example-reader", "EXAMPLE_READER_OPENBAO_WRAPPED_TOKEN", ["own/example-reader"])]
OBS_TOKENS = [e for _, e, _ in TOKENED]
PULL = "stand-in-pull"
HUB_STAND_IN = "stand-in-hub"
OTHER_STAND_IN = "stand-in-other"
OTHER_VAULT_VARS = ("OPENBAO_TOKEN", "VAULT_TOKEN", "BAO_ROOT_TOKEN")


def check(name: str, good: bool, detail: str = "") -> bool:
    print(f"{'ok  ' if good else 'FAIL'}  {name}{': ' + detail if detail and not good else ''}")
    return good


def stops(name: str, needle: str, call) -> bool:
    try:
        call()
    except dr.Stop as e:
        return check(name, needle in str(e), str(e))
    return check(name, False, "no Stop")


class Done:
    def __init__(self, rc: int, out: str = "", err: str = ""):
        self.returncode, self.stdout, self.stderr = rc, out, err


SPEC = {"host": "d06", "apps_tree": "d06",
        "app": [{"name": "observability", "pull_token_env": "THEORG_REGISTRY_PULL_TOKEN", "verify": ["verify"],
                 "start_env_optional": list(OBS_TOKENS)}]}
SCRIPT = "~/scripts/d06/apps/observability/observability.sh"
HOLDERS = {s: f"spiffe://theorg.asyla.org/d06/observability/{s}"
           for s in ("alert-relay", "loki-gateway", "prometheus-write-gateway", "pushgateway-gateway",
                     "emporia-collector", "scrape-proxy", "vector")}   # HOLDERS' order
IMAGE_ID = "sha256:" + "5" * 64   # the stand-in d06's `image-id` answers with, for each holder


def holder_repo(svc: str) -> str:
    """The theOrg repository of a holder's image: the gateways all run loki-gateway's program, each in its
    own mode (GATEWAYS), vector its spiffe target (asyla #1935), and every other holder has an image named
    after it."""
    if svc == "vector":
        return "observability-vector-spiffe"
    return "observability-loki-gateway" if svc in {c for c, *_ in GATEWAYS} else f"observability-{svc}"


D05 = "WORKLOAD_IDENTITY_LOCK_WAIT=60 ~/scripts/d05/apps/workload-identity/workload-identity.sh holder-image"
GET_IDS = [f"d06 {SCRIPT} image-id {s}" for s in HOLDERS]
ADDS, ONLYS = ([f"d05 {D05} {how} {i} {IMAGE_ID}" for i in HOLDERS.values()] for how in ("add", "only"))
BEFORE = [c for pair in zip(GET_IDS, ADDS) for c in pair]   # the holders' part of a run before the mint
AFTER = ["verify", *ONLYS]                 # and after the start
HEAL_AFTER = ["verify", *BEFORE]           # a heal after the start: d05 last, no `only`


def quiet(call):
    with contextlib.redirect_stdout(io.StringIO()) as buf, contextlib.redirect_stderr(io.StringIO()) as err:
        rc = call()
    return rc, buf.getvalue() + err.getvalue()


def with_pull_env(call):
    saved = os.environ.get("THEORG_REGISTRY_PULL_TOKEN")
    os.environ["THEORG_REGISTRY_PULL_TOKEN"] = PULL
    try:
        return call()
    finally:
        if saved is None:
            os.environ.pop("THEORG_REGISTRY_PULL_TOKEN", None)
        else:
            os.environ["THEORG_REGISTRY_PULL_TOKEN"] = saved


def d06_spec_case() -> bool:
    try:
        dr.check_spec(bh.load_spec("d06"), dr.IDENTITIES)
    except dr.Stop as e:
        return check("spec: d06/host.toml sends every identity's variable", False, str(e))
    return check("spec: d06/host.toml sends every identity's variable", True)


def pull_cases() -> list[bool]:
    out, calls = [], []

    def fake(rc, stdout, stderr=""):
        def f(target, cmd, **kw):
            calls.append((target, cmd, kw.get("stdin")))
            return Done(rc, stdout, stderr)
        return f

    good = f"{REG}/theorg/observability-alert-relay:{TAG}\nprom/prometheus:v3\n"
    bh.ssh = fake(0, good)
    rc, printed = quiet(lambda: with_pull_env(lambda: dr.pull_images(SPEC, TAG, REG, [])))
    out.append(check("images: the pull token goes over stdin only, by name in the command",
                     len(calls) == 1 and calls[0][2] == PULL + "\n" and PULL not in calls[0][1]
                     and "OBSERVABILITY_REGISTRY_PULL_TOKEN" in calls[0][1] and "observability.sh images" in calls[0][1]
                     and PULL not in printed, repr(calls)))
    got = quiet(lambda: with_pull_env(lambda: dr.pull_images(SPEC, TAG, REG, [])))[0]
    out.append(check("images: returns the theOrg images it pulled (the list `digests` must match)",
                     got == [f"{REG}/theorg/observability-alert-relay:{TAG}"], repr(got)))
    for name, listed in (("on another registry host", f"other.example/theorg/observability-alert-relay:{TAG}\n"),
                         ("on the registry host with another port", f"{REG}:8443/theorg/observability-alert-relay:{TAG}\n"),
                         ("with no host (Docker Hub's theorg)", f"theorg/observability-alert-relay:{TAG}\n")):
        bh.ssh = fake(0, good + listed)
        out.append(stops(f"images: a theOrg image {name} stops, nothing minted", f"not on {REG}",
                         lambda: with_pull_env(lambda: quiet(lambda: dr.pull_images(SPEC, TAG, REG, [])))))
    bh.ssh = fake(0, f"{REG}/theorg/observability-alert-relay:2144f83c\n")
    out.append(stops("images: a theOrg image of another tag stops before any mint", "not of",
                     lambda: with_pull_env(lambda: dr.pull_images(SPEC, TAG, REG, []))))
    out.append(stops("images: a stale scripts tree names the fix (merge, then install master with --only bootstrap)",
                     "build_host.py d06 build --only bootstrap --apply",
                     lambda: with_pull_env(lambda: dr.pull_images(SPEC, TAG, REG, []))))
    bh.ssh = fake(0, "prom/prometheus:v3\n")
    out.append(stops("images: no theOrg image at all stops", "0 theOrg image(s)",
                     lambda: with_pull_env(lambda: dr.pull_images(SPEC, TAG, REG, []))))
    bh.ssh = fake(1, "", f"login failed for {PULL}\n")
    buf = io.StringIO()
    with contextlib.redirect_stderr(buf):
        got = stops("images: a failed pull stops, nothing minted", "nothing minted",
                    lambda: with_pull_env(lambda: dr.pull_images(SPEC, TAG, REG, [])))
    out.append(got)
    out.append(check("images: a failed pull's output is shown with the token redacted",
                     PULL not in buf.getvalue() and "login failed for ..." in buf.getvalue(), buf.getvalue()))
    # The value straddles the 2000-character cut: cut first, then redact, would leave its end.
    bh.ssh = fake(1, "", "a" * 100 + PULL + "b" * 1995)
    buf = io.StringIO()
    try:
        with contextlib.redirect_stderr(buf):
            with_pull_env(lambda: dr.pull_images(SPEC, TAG, REG, []))
    except dr.Stop:
        pass
    out.append(check("images: a failed pull's output is redacted before it is cut (no part of the token)",
                     PULL[-5:] not in buf.getvalue() and len(buf.getvalue().strip()) == 2000, repr(buf.getvalue()[:40])))

    def timeout(target, cmd, **kw):
        raise subprocess.TimeoutExpired(cmd, kw.get("timeout"))
    bh.ssh = timeout
    out.append(stops("images: no answer in time is one clear line, nothing minted", "nothing minted",
                     lambda: with_pull_env(lambda: dr.pull_images(SPEC, TAG, REG, []))))
    bh.ssh = _no_contact
    return out


def verify_cases() -> list[bool]:
    out, calls = [], []

    def fake(rc):
        def f(target, cmd, **kw):
            calls.append((target, cmd, kw))
            return Done(rc)
        return f

    bh.ssh = fake(0)
    dr.verify_app(SPEC)
    out.append(check("verify: the app's own verify on d06, streamed, no token on stdin",
                     calls == [("d06", f"{SCRIPT} verify", {"check": False, "stream": True,
                                                            "timeout": dr.VERIFY_TIMEOUT})], repr(calls)))
    calls.clear()
    dr.verify_app(SPEC, REV)
    out.append(check("verify: with the revision, OBSERVABILITY_REVISION=<sha> leads the command (not a secret)",
                     [c[1] for c in calls] == [f"OBSERVABILITY_REVISION={REV} {SCRIPT} verify"], repr(calls)))
    calls.clear()
    dr.verify_app(SPEC, REV, installed=True)
    out.append(check("verify: with --installed, OBSERVABILITY_HEAL=1 too",
                     [c[1] for c in calls] == [f"OBSERVABILITY_HEAL=1 OBSERVABILITY_REVISION={REV} {SCRIPT} verify"],
                     repr(calls)))
    calls.clear()
    out.append(stops("verify: a revision that is not 40 hex stops, nothing run", "not a 40-hex sha",
                     lambda: dr.verify_app(SPEC, "a; reboot")))
    out.append(check("verify: nothing ran for the bad revision", calls == [], repr(calls)))
    bh.ssh = fake(1)
    out.append(stops("verify: a failed verify stops", "does not verify", lambda: dr.verify_app(SPEC)))

    def timeout(target, cmd, **kw):
        raise subprocess.TimeoutExpired(cmd, kw.get("timeout"))
    bh.ssh = timeout
    out.append(stops("verify: no answer in time is one clear line", "no end in", lambda: dr.verify_app(SPEC)))
    bh.ssh = _no_contact
    out.append(stops("spec: an app without verify stops before anything runs", "has no verify",
                     lambda: dr.check_spec({**SPEC, "app": [{k: v for k, v in SPEC["app"][0].items() if k != "verify"}]},
                                           dr.IDENTITIES)))
    return out


def run_start_cases() -> list[bool]:
    """run_start with a local child (no contact): lines pass through; an ::error:: line means the
    start never ran."""
    out = []
    code = "import sys; print('minted'); print(sys.argv[1]); sys.exit(int(sys.argv[2]))"
    for said, rc, started, name in (
            ("::error::alert-relay: no vault identity minted", 1, False, "an ::error:: line: the mint failed"),
            ("[ERROR] up failed", 1, True, "a failure without ::error::: the start ran"),
            ("done", 0, True, "a clean run")):
        with contextlib.redirect_stdout(io.StringIO()) as buf:
            got = dr.run_start([sys.executable, "-c", code, said, str(rc)], dict(os.environ))
        out.append(check(f"run_start: {name}", got == (rc, started) and f"minted\n{said}\n" == buf.getvalue(),
                         repr((got, buf.getvalue()))))
    return out


GIVEN_STAND_IN = "stand-in-given"   # OBSERVABILITY_DEPLOY_VAULT_TOKEN's stand-in


def given_token_cases() -> list[bool]:
    """OBSERVABILITY_DEPLOY_VAULT_TOKEN and the two path variables, outside main: unset, the
    workstation's; set, taken out of the environment; malformed, a Stop."""
    out, name = [], dr.VAULT_TOKEN_ENV
    saved = os.environ.pop(name, None)
    try:
        out.append(check("given token: the variable names are the documented ones",
                         (dr.VAULT_TOKEN_ENV, dr.THEORG_CLONE_ENV, dr.SECRETS_CLIENT_ENV)
                         == ("OBSERVABILITY_DEPLOY_VAULT_TOKEN", "OBSERVABILITY_DEPLOY_THEORG_CLONE",
                             "OBSERVABILITY_DEPLOY_SECRETS_CLIENT")
                         and all(n in dr.__doc__ for n in (dr.VAULT_TOKEN_ENV, dr.THEORG_CLONE_ENV, dr.SECRETS_CLIENT_ENV))))
        out.append(check("given token: unset is None (the hub sign-in)", dr.take_given_token() is None))
        os.environ[name] = f" {GIVEN_STAND_IN}\n"
        got = dr.take_given_token()
        out.append(check("given token: set is its value, stripped, and no longer in the environment",
                         got == GIVEN_STAND_IN and name not in os.environ, repr(got)))
        for what, raw, needle in (("set but empty", "", "is set but empty"), ("blanks only", " \n", "is set but empty"),
                                  ("two words", "stand-in one", "is not one token"),
                                  ("a control character", "stand-in\x07x", "is not one token")):
            os.environ[name] = raw
            out.append(stops(f"given token: {what} stops", needle, dr.take_given_token))
            out.append(check(f"given token: {what}: taken out of the environment all the same", name not in os.environ))
        env = dr.child_env({name: OTHER_STAND_IN, "PATH": "/bin"}, GIVEN_STAND_IN, SPEC)
        out.append(check("given token: the minting tool's env has it as BAO_TOKEN only, never under its own name",
                         env == {"PATH": "/bin", "BAO_TOKEN": GIVEN_STAND_IN}, repr(sorted(env))))
    finally:
        os.environ.pop(name, None)
        if saved is not None:
            os.environ[name] = saved
    home = Path.home()
    out.append(check("paths: unset, the workstation's clones under ~/local/theOrg",
                     dr.env_path("OBSERVABILITY_TEST_UNSET_PATH", home / "x") == home / "x"
                     and (os.environ.get(dr.THEORG_CLONE_ENV) or dr.THEORG_CLONE == home / "local/theOrg/projects/observability")
                     and (os.environ.get(dr.SECRETS_CLIENT_ENV)
                          or dr.SECRETS_CLIENT == home / "local/theOrg/projects/secrets-vault/client")))
    import importlib.util
    saved = {n: os.environ.get(n) for n in (dr.THEORG_CLONE_ENV, dr.SECRETS_CLIENT_ENV)}
    os.environ.update({dr.THEORG_CLONE_ENV: "/builds/theorg/observability", dr.SECRETS_CLIENT_ENV: ""})
    try:
        spec = importlib.util.spec_from_file_location("deploy_role_paths", REPO / "d06/apps/observability/deploy_role.py")
        m = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(m)
    finally:
        for n, v in saved.items():
            os.environ.pop(n, None)
            if v is not None:
                os.environ[n] = v
    calls = []
    real_run = subprocess.run
    subprocess.run = lambda argv, **kw: calls.append(argv) or Done(0)
    try:
        m.git("cat-file", "-e", "x", check=False)
    finally:
        subprocess.run = real_run
    out.append(check("paths: OBSERVABILITY_DEPLOY_THEORG_CLONE names the clone every git call runs in; "
                     "an empty OBSERVABILITY_DEPLOY_SECRETS_CLIENT is the default",
                     m.THEORG_CLONE == Path("/builds/theorg/observability")
                     and m.SECRETS_CLIENT == home / "local/theOrg/projects/secrets-vault/client"
                     and calls == [["git", "-C", "/builds/theorg/observability", "cat-file", "-e", "x"]]
                     and m.TOOL_REV == dr.TOOL_REV, repr((m.THEORG_CLONE, m.SECRETS_CLIENT, calls))))
    return out


def given_token_main_cases(seen: dict) -> list[bool]:
    """main with OBSERVABILITY_DEPLOY_VAULT_TOKEN, under main_cases' stand-ins: the given token is
    BAO_TOKEN instead of the hub sign-in, out of the environment before the first step; every step
    and check as without it."""
    out, name = [], dr.VAULT_TOKEN_ENV
    real_pull = dr.pull_images

    def pull(spec, tag, registry, pins):
        seen["in env at the pull"] = name in os.environ
        seen.setdefault("order", []).append(f"images {registry}")
    dr.pull_images = pull
    try:
        seen.clear()
        os.environ[name] = GIVEN_STAND_IN
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main(["--dry-run"])))
        out.append(check("given token: dry run names it as set, never its value, and runs nothing",
                         rc == 0 and not seen and f"5. the vault token {name} gave (set) as BAO_TOKEN" in printed
                         and "hub token" not in printed and "stand-in" not in printed, printed))
        seen.clear()
        os.environ[name] = GIVEN_STAND_IN
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main([])))
        env, argv = seen.get("env", {}), seen.get("argv", [])
        out.append(check("given token: BAO_TOKEN is the given token, no hub sign-in, no other vault token",
                         rc == 0 and env.get("BAO_TOKEN") == GIVEN_STAND_IN and "hub" not in seen
                         and not any(n in env for n in (name, *OTHER_VAULT_VARS, *OBS_TOKENS)),
                         repr((rc, sorted(env), seen.get("hub")))))
        out.append(check("given token: out of the environment before the first step, and after",
                         seen.get("in env at the pull") is False and name not in os.environ, repr(seen)))
        out.append(check("given token: in no SSH child's environment and in none of their commands: d06's image-id, "
                         "d05's add and only, the verify",
                         len(seen.get("ssh env", [])) == 3 * len(HOLDERS) + 1 and not any(seen["ssh env"])
                         and "stand-in" not in " ".join(seen["order"]), repr(seen.get("ssh env"))))
        out.append(check("given token: the same steps (images, revision, the tool at R, d05), the same mint, the verify with R",
                         seen.get("order") == ["images gitea.asyla.org", "revision", f"tool {REV}", *BEFORE, "mint", *AFTER]
                         and argv[3:5] == ["--token-role", "observability-d06"]
                         and seen.get("verify") == ("d06", f"OBSERVABILITY_REVISION={REV} {SCRIPT} verify"),
                         repr((seen.get("order"), argv[3:5], seen.get("verify")))))
        out.append(check("given token: never printed, never in an argument", "stand-in" not in printed + " ".join(argv),
                         printed))
        seen.clear()
        seen.update(check_stop="theOrg's minting tool changed between TOOL_REV f7579118fdac and R aaaaaaaaaaaa")
        dr.unpack_tool = lambda rev, pins, into: dr.check_tool(rev, pins)
        os.environ[name] = GIVEN_STAND_IN
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main([])))
        out.append(check("given token: a changed minting tool still stops before the mint, exit 1",
                         rc == 1 and "minting tool changed" in printed and "argv" not in seen and "hub" not in seen,
                         repr((rc, seen, printed))))
        seen.clear()
        seen.update(revision_stop="the theOrg images were built from different commits; nothing minted")
        os.environ[name] = GIVEN_STAND_IN
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main([])))
        out.append(check("given token: an unread provenance still stops before the tool, exit 1",
                         rc == 1 and seen.get("order") == ["images gitea.asyla.org", "revision"] and "argv" not in seen,
                         repr((rc, seen))))
        seen.clear()
        os.environ[name] = ""
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main([])))
        out.append(check("given token: set but empty stops before anything runs (no hub sign-in in its place)",
                         rc == 1 and not seen and f"{name} is set but empty" in printed, repr((rc, seen, printed))))
    finally:
        dr.pull_images = real_pull
        dr.unpack_tool = lambda rev, pins, into: seen.setdefault("order", []).append(f"tool {rev}")
        os.environ.pop(name, None)
    return out


def empty_identities_cases(seen: dict, first: list[str], real: list) -> list[bool]:
    """main with the real IDENTITIES (REAL; empty since asyla #1849), under main_cases' stand-ins: no
    hub sign-in, no minting tool, no vault token in the start's environment (a given one is not used)."""
    out, name = [], dr.VAULT_TOKEN_ENV
    tokened, dr.IDENTITIES = dr.IDENTITIES, real
    try:
        out.append(check("empty identities: the real IDENTITIES is empty", real == [], repr(real)))
        seen.clear()
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main(["--dry-run"])))
        out.append(check("empty identities: the dry run says no vault token and nothing to mint, runs nothing",
                         rc == 0 and not seen and "5. no vault token: IDENTITIES is empty, so no hub sign-in" in printed
                         and "6. nothing to mint (no vault_identity.py)" in printed and "vault_identity.py --token-role" not in printed
                         and f"{name} is set" not in printed and "stand-in" not in printed, printed))
        seen.clear()
        os.environ[name] = GIVEN_STAND_IN
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main(["--dry-run"])))
        out.append(check("empty identities: a dry run with a given token says it is set and not used, never its value",
                         rc == 0 and not seen and f"({name} is set, and not used)" in printed and "stand-in" not in printed
                         and name not in os.environ, printed))
        for given in (False, True):
            what = "a given token" if given else "no given token"
            seen.clear()
            if given:
                os.environ[name] = GIVEN_STAND_IN
            rc, printed = quiet(lambda: with_pull_env(lambda: dr.main([])))
            env, argv = seen.get("env", {}), seen.get("argv", [])
            out.append(check(f"empty identities, {what}: no hub sign-in, the app start alone, no vault token in its env",
                             rc == 0 and "hub" not in seen and argv == dr.start_argv(SPEC)
                             and env.get("THEORG_REGISTRY_PULL_TOKEN") == PULL
                             and not any(n in env for n in ("BAO_TOKEN", name, *OTHER_VAULT_VARS, *OBS_TOKENS))
                             and name not in os.environ and "stand-in" not in printed + " ".join(argv),
                             repr((rc, sorted(env), argv, seen.get("hub")))))
            out.append(check(f"empty identities, {what}: the same steps (images, revision, tool, d05), the start, the verify",
                             seen.get("order") == [*first, *BEFORE, "mint", *AFTER]
                             and seen.get("verify") == ("d06", f"OBSERVABILITY_REVISION={REV} {SCRIPT} verify"),
                             repr(seen.get("order"))))
            out.append(check(f"empty identities, {what}: the last line counts 0 vault identities and the holders",
                             printed.strip().splitlines()[-1].startswith(
                                 f"observability started on d06 with 0 vault identities and {len(HOLDERS)} SPIFFE holder(s) "),
                             printed))
    finally:
        dr.IDENTITIES = tokened
        os.environ.pop(name, None)
    return out


def holder_main_cases(seen: dict, first: list[str]) -> list[bool]:
    """main's two d05 steps when something fails, under main_cases' stand-ins (FIRST: the order up to
    the tool). Without --installed a failed add mints nothing and a failed only exits 1. With it the add
    comes after the verify, a failed one is a WARNING, and there is no only. After a failed mint, start
    or verify d05 is not asked again."""
    out = []

    def run(*args: str, **answers) -> tuple[int, str, list[str]]:
        seen.clear()
        seen.update({k.replace("_id", "-id"): v for k, v in answers.items()})
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main(list(args))))
        return rc, printed, list(seen["order"])

    failures = {"exits 1": (Done(1), "exit 1 (its lines are above)"),
                "is not reached (ssh's 255)": (Done(255), "exit 255"),
                "does not end in time": (subprocess.TimeoutExpired("ssh", 1), "no end in"),
                "has no address (build_host.Fail)": (bh.Fail("d05 has no d05/host.toml [vm].ip"), "no d05/host.toml"),
                "cannot be asked (no ssh)": (FileNotFoundError(2, "No such file or directory"), "No such file"),
                "does not know the switch": (Done(2), "build_host.py d05 build --only bootstrap --apply")}
    ids = {"is not there": (Done(1, "", "[ERROR] image-id: no image X on this host"), "no image X on this host"),
           "is asked of an older script": (Done(2), "build_host.py d06 build --only bootstrap --apply"),
           "does not come in time": (subprocess.TimeoutExpired("ssh", 1), "on d06: no end in "),
           "cannot be asked (build_host.Fail)": (bh.Fail("no address"), "no address"),
           "is not an id": (Done(0, "latest\n"), "is not sha256:<64 hex>"),
           "is two ids": (Done(0, f"{IMAGE_ID}\n{IMAGE_ID}\n"), "is not sha256:<64 hex>"),
           "is nothing": (Done(0, ""), "is not sha256:<64 hex>")}
    for which, what, cases in (("image_id", "the image id", ids), ("add", "add: d05", failures)):
        reached = BEFORE[:1] if which == "image_id" else BEFORE[:2]   # a deploy stops at the first holder
        asked = GET_IDS if which == "image_id" else BEFORE            # a heal goes on to the next one
        for name, (answer, needle) in cases.items():
            rc, printed, order = run(**{which: answer})
            out.append(check(f"holder: {what} {name}: exit 1, nothing minted, no hub sign-in, no only",
                             rc == 1 and order == [*first, *reached] and "hub" not in seen and needle in printed
                             and "nothing minted, nothing started" in printed.strip().splitlines()[-1]
                             and "Traceback" not in printed, repr((rc, order, printed))))
            rc, printed, order = run("--installed", **{which: answer})
            out.append(check(f"holder: --installed: {what} {name}: only after the mint, start and verify; a WARNING, no only; "
                             "exit 0",
                             rc == 0 and order == ["installed gitea.asyla.org", *first[1:], "mint", "verify", *asked]
                             and all(f"  WARNING: {s}: " in printed for s in HOLDERS) and printed.count(needle) >= len(HOLDERS)
                             and printed.count("if d05 lists none, any image with its compose labels gets it") == len(HOLDERS)
                             and "and verifies" in printed.strip().splitlines()[-1], repr((rc, order, printed))))
    for name, (answer, needle) in failures.items():
        rc, printed, order = run(only=answer)
        last = printed.strip().splitlines()[-1]
        out.append(check(f"holder: only: d05 {name}: exit 1; says that the stack runs and verifies, that d05 may still accept "
                         "the old image, and the command",
                         rc == 1 and order == [*first, *BEFORE, "mint", *AFTER]
                         and f"observability runs on d06 and verifies, but {next(iter(HOLDERS))}: " in last
                         and last.count(needle) >= len(HOLDERS)
                         and last.count("d05 may still accept its old image id too") == len(HOLDERS)
                         and all(f"{s}: " in last and f"workload-identity.sh holder-image only {i} {IMAGE_ID}" in last
                                 for s, i in HOLDERS.items()), repr((rc, order, printed))))
    for name, answers, tail in (("mint", {"rc": 1, "started": False}, ["mint"]),
                                ("start", {"rc": 1, "started": True}, ["mint"]),
                                ("verify", {"verify_rc": 1}, ["mint", "verify"])):
        for args in ((), ("--installed",)):
            rc, _, order = run(*args, **answers)
            out.append(check(f"holder: {' '.join(args) or 'run'}: a failed {name} exits 1, and d05 is not asked after it: it "
                             "keeps both images",
                             rc == 1 and order[3:] == [*([] if args else BEFORE), *tail], repr((rc, order))))
    return out


def budget_cases() -> list[bool]:
    """d05's time in a heal, with three stand-in holders and a clock that each call moves: together at
    most 120 s, whatever each takes, and a holder for which nothing is left is a WARNING and not asked. A
    deploy's image-id and add keep their own limits; its onlys (step 8) share 180 s (ONLY_BUDGET) the same
    way."""
    import types
    out = []
    three = [(s, f"spiffe://x/{s}") for s in ("one", "two", "three")]

    def run(installed: bool, takes) -> tuple[list[tuple[str, int]], dict, str]:
        """add_holder_images. TAKES(call, limit): the seconds a call takes; its limit or more is a timeout."""
        calls, clock = [], [1000.0]

        def ssh(target, cmd, **kw):
            call = next(f"{w} {s}" for w in ("image-id", "add") for s, _ in three if f" {w} " in cmd and s in cmd.split("/")[-1])
            calls.append((call, kw["timeout"]))
            used = takes(call, kw["timeout"])
            clock[0] += min(used, kw["timeout"])
            if used >= kw["timeout"]:
                raise subprocess.TimeoutExpired("ssh", kw["timeout"])
            return Done(0, f"{IMAGE_ID}\n" if call.startswith("image-id") else "")
        real, bh.ssh = (dr.HOLDERS, dr.time), ssh
        dr.HOLDERS, dr.time = three, types.SimpleNamespace(monotonic=lambda: clock[0])
        try:
            added, printed = quiet(lambda: dr.add_holder_images(SPEC, installed, set()))
        finally:
            (dr.HOLDERS, dr.time), bh.ssh = real, _no_contact
        return calls, added, printed

    skipped = "nothing is left of the 120 s that a heal has for all holders"
    calls, added, printed = run(True, lambda call, limit: limit)
    out.append(check("budget: a heal whose every call hangs: two holders' image-id, 60 s each, then nothing is left; the third "
                     "is a WARNING and not asked",
                     calls == [("image-id one", 60), ("image-id two", 60)] and added == {} and printed.count("WARNING: ") == 3
                     and printed.count(skipped) == 1 and f"WARNING: three: d05's list not asked: {skipped}" in printed,
                     repr((calls, added, printed))))
    calls, added, printed = run(True, lambda call, limit: 50)
    out.append(check("budget: a heal with slow calls: the third has only what is left, and the rest is a WARNING each",
                     calls == [("image-id one", 60), ("add one", 60), ("image-id two", 20)] and sum(t for _, t in calls[2:]) + 100 <= 120
                     and added == {"spiffe://x/one": IMAGE_ID} and printed.count("WARNING: ") == 2, repr((calls, added, printed))))
    calls, added, printed = run(True, lambda call, limit: 2)
    out.append(check("budget: a heal with quick calls adds every holder, no WARNING",
                     len(calls) == 6 and {t for _, t in calls} == {60} and list(added) == [i for _, i in three]
                     and "WARNING" not in printed, repr((calls, added, printed))))
    calls, added, printed = run(False, lambda call, limit: 100)
    out.append(check("budget: a deploy has no such budget: each holder has its own 120 and 285 s",
                     [t for _, t in calls] == [120, 285] * 3 and len(added) == 3 and skipped not in printed, repr((calls, added))))

    def run_only(takes) -> tuple[list[tuple[str, int]], str | None, str]:
        """only_holder_images (step 8) with the same clock: (calls, the Stop's text or None, printed)."""
        calls, clock = [], [1000.0]

        def ssh(target, cmd, **kw):
            call = next(f"only {s}" for s, _ in three if " only " in cmd and s in cmd.split("/")[-1])
            calls.append((call, kw["timeout"]))
            used = takes(call, kw["timeout"])
            clock[0] += min(used, kw["timeout"])
            if used >= kw["timeout"]:
                raise subprocess.TimeoutExpired("ssh", kw["timeout"])
            return Done(0, "")

        def call():
            try:
                dr.only_holder_images(SPEC, {i: IMAGE_ID for _, i in three})
            except dr.Stop as e:
                return str(e)
            return None
        real, bh.ssh = (dr.HOLDERS, dr.time), ssh
        dr.HOLDERS, dr.time = three, types.SimpleNamespace(monotonic=lambda: clock[0])
        try:
            stop, printed = quiet(call)
        finally:
            (dr.HOLDERS, dr.time), bh.ssh = real, _no_contact
        return calls, stop, printed

    left = "d05 not asked: nothing is left of the 180 s that a deploy has for all holders' only"
    calls, stop, printed = run_only(lambda call, limit: limit)
    out.append(check("budget: a deploy whose every only hangs: two holders, 90 s each, then nothing is left; the third is a "
                     "WARNING, not asked, and the run goes on to its Stop (exit 1), which names all three",
                     calls == [("only one", 90), ("only two", 90)] and printed.count("WARNING: ") == 1
                     and f"WARNING: three: {left}" in printed and stop is not None and f"three: {left}: " in stop
                     and stop.count("d05 may still accept its old image id too") == 3, repr((calls, stop, printed))))
    calls, stop, printed = run_only(lambda call, limit: 55)
    out.append(check("budget: a deploy with slow onlys: the third has only what is left of the 180 s, and works",
                     calls == [("only one", 90), ("only two", 90), ("only three", 70)] and stop is None
                     and "WARNING" not in printed, repr((calls, stop, printed))))
    calls, stop, printed = run_only(lambda call, limit: 2)
    out.append(check("budget: a deploy with quick onlys asks every holder at 90 s, no WARNING",
                     calls == [(f"only {s}", 90) for s, _ in three] and stop is None and "WARNING" not in printed,
                     repr((calls, stop, printed))))
    return out


def holder_cases() -> list[bool]:
    """HOLDERS against the files it repeats: the holder table d05 gets, compose.yml and IDENTITIES."""
    table, skipped = spiffe_table()
    here = [(h["service"], h["spiffe_id"]) for h in table["holders"] if (h["host"], h["stack"]) == ("d06", "observability")]
    compose = STAND_IN_COMPOSE.read_text()   # compose.yml, a placeholder pin made a test-only one
    images = dr.compose_images(dr.HERE / "compose.yml")
    return [
        check("holders: each with its SPIFFE id as d05's spiffe-roles.json has it"
              + (f" (but {', '.join(sorted(skipped))}, skipped)" if skipped else ""),
              dr.HOLDERS == list(HOLDERS.items())
              and {(s, i) for s, i in dr.HOLDERS if s not in skipped} <= set(here), repr((dr.HOLDERS, here))),
        check("holders: every service that signs in by spiffe in compose.yml, no other, and none has an IDENTITIES line",
              dr.HOLDERS == list(HOLDERS.items())
              and len(dr.HOLDERS) - len(SECRETSPEC_HOLDERS) == compose.count("\n      OPENBAO_IDENTITY: spiffe\n")
              and all(signs_in_by_spiffe(s, service_block(compose, s)) for s, _ in dr.HOLDERS)
              and not {s for s, _ in dr.HOLDERS} & {c for c, _, _ in dr.IDENTITIES}),
        check("holders: the services whose theOrg image compose.yml pins by digest are exactly these (a heal goes on "
              "without a pinned image, so nothing else may have one)",
              {s for s, i in dr.compose_images(dr.HERE / "compose.yml").items()
               if i in dr.compose_pins(dr.HERE / "compose.yml", "gitea.asyla.org")} == {s for s, _ in dr.HOLDERS}),
        check("holders: compose_images has every image: line of compose.yml, each under its own service",
              len(images) == compose.count("\n    image: ") > 10
              and all(f"image: {i}" in service_block(compose, s) for s, i in images.items()), repr(images)),
        check("holders: d05 and its app's script are in this repo",
              (REPO / dr.HOLDER_HOST / "host.toml").is_file()
              and (REPO / "d05/apps/workload-identity/workload-identity.sh").is_file()
              and dr.holder_script() == "~/scripts/d05/apps/workload-identity/workload-identity.sh"),
    ]


def main_cases() -> list[bool]:
    out = []
    seen = {}

    def fake_start(argv, env):
        seen.setdefault("order", []).append("mint")
        seen["argv"], seen["env"] = argv, env
        if seen.get("raise"):
            raise seen["raise"]
        return seen.get("rc", 0), seen.get("started", True)

    def fake_ssh(target, cmd, **kw):
        """The verify and the holder's calls. seen["image-id"|"add"|"only"]: that one's answer (a Done),
        or what it raises."""
        seen.setdefault("ssh env", []).append(
            [n for n in (dr.VAULT_TOKEN_ENV, "BAO_TOKEN") if n in os.environ])
        if cmd.endswith(" verify"):
            seen.setdefault("order", []).append("verify")
            seen["verify"] = (target, cmd)
            return Done(seen.get("verify_rc", 0))
        seen.setdefault("order", []).append(f"{target} {cmd}")
        which = next(w for w in ("image-id", "add", "only") if f" {w} " in cmd)
        seen.setdefault("kw", {})[which] = kw
        answer = seen.get(which, Done(0, f"{IMAGE_ID}\n" if which == "image-id" else ""))
        if isinstance(answer, Exception):
            raise answer
        return answer

    def fake_revision(spec, tag, registry, pulled, pins, installed, wanted):
        seen.setdefault("order", []).append("revision")
        seen["revision_installed"] = installed
        if seen.get("revision_stop"):
            raise dr.Stop(seen["revision_stop"])
        return REV, {p: PIN_REV for p in pins}

    def fake_check(rev, pins):
        seen.setdefault("order", []).append(f"check {rev}")
        seen["pins"] = pins
        if seen.get("check_stop"):
            raise dr.Stop(seen["check_stop"])

    def fake_hub():
        seen["hub"] = True
        return HUB_STAND_IN

    real = (dr.unpack_tool, dr.pull_images, dr.hub_sign_in, dr.stack_tag, dr.has_tool, dr.build_host.load_spec,
            dr.run_start, dr.stack_revision, dr.check_tool, dr.installed_images)
    dr.unpack_tool = lambda rev, pins, into: seen.setdefault("order", []).append(f"tool {rev}")
    dr.pull_images = lambda spec, tag, registry, pins: seen.setdefault("order", []).append(f"images {registry}")
    dr.installed_images = lambda spec, tag, registry, pins, wanted: seen.setdefault("order", []).append(f"installed {registry}")
    dr.stack_revision = fake_revision
    dr.check_tool = fake_check
    dr.hub_sign_in = fake_hub
    dr.stack_tag = lambda script: "latest"
    dr.has_tool = lambda tag: True
    dr.build_host.load_spec = lambda host: SPEC
    dr.run_start = fake_start
    bh.ssh = fake_ssh
    pin = dr.compose_pins(dr.HERE / "compose.yml", "gitea.asyla.org")
    saved = {n: os.environ.get(n) for n in ("OPENBAO_TOKEN", "VAULT_TOKEN", "BAO_ROOT_TOKEN", OBS_TOKENS[0],
                                            "THEORG_REGISTRY_PULL_TOKEN")}
    os.environ.update(dict.fromkeys((*OTHER_VAULT_VARS, OBS_TOKENS[0]), OTHER_STAND_IN))
    real_ids = dr.IDENTITIES
    try:
        dr.IDENTITIES = TOKENED   # the token mode's cases; empty_identities_cases run the real one
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main(["--dry-run"])))
        out.append(check("dry run: the plan has each pin, each holder and both of its d05 steps, with a failure's end",
                         len(pin) == len({holder_repo(s) for s in HOLDERS}) and all(p in printed for p in pin) and all(
                             f"4. d06: {SCRIPT} image-id {s}:" in printed
                             and f"   d05: {D05} add {i} I (no token; at most 285 s); a failure: exit 1, nothing minted" in printed
                             and f"8. d05: {D05} only {i} I (no token; at most 90 s, all holders together at most 180 s), "
                                 "after a verify that passed; a failure or no time left: exit 1" in printed
                             for s, i in HOLDERS.items()), printed))
        out.append(check("dry run: prints the plan (images, revision, tool, mint, verify with R), runs nothing, exit 0",
                         rc == 0 and not seen and "DRY RUN" in printed and all(n in printed for n in OBS_TOKENS)
                         and f"2. d06: {SCRIPT} digests" in printed and f"R and TOOL_REV {dr.TOOL_REV[:12]} on its origin/main" in printed
                         and "git show TOOL_REV:scripts/" in printed and "source on gitea.asyla.org" in printed
                         and f"7. d06: OBSERVABILITY_REVISION=R {SCRIPT} verify" in printed
                         and "stand-in" not in printed, printed))
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main([])))
        env, argv = seen.get("env", {}), seen.get("argv", [])
        out.append(check("run: BAO_TOKEN is the hub token in the minting tool's env only; no other vault token, no stale wrapped one",
                         rc == 0 and env.get("BAO_TOKEN") == HUB_STAND_IN and env.get("THEORG_REGISTRY_PULL_TOKEN") == PULL
                         and not any(n in env for n in ("OPENBAO_TOKEN", "VAULT_TOKEN", "BAO_ROOT_TOKEN", *OBS_TOKENS))
                         and "BAO_TOKEN" not in os.environ and "stand-in" not in printed + " ".join(argv),
                         repr((rc, sorted(env), printed))))
        out.append(check("run: vault_identity.py --token-role observability-d06, one --identity per component, then the app start",
                         argv[1:2] == ["-I"] and argv[2].endswith("vault_identity.py")
                         and argv[3:5] == ["--token-role", "observability-d06"] and argv.count("--identity") == len(OBS_TOKENS)
                         and argv[argv.index("--") + 1:][1:] == [str(REPO / "scripts/build_host.py"), "d06", "build", "--only",
                                                                 "apps", "--app", "observability", "--apply"],
                         repr(argv)))
        first = ["images gitea.asyla.org", "revision", f"tool {REV}"]
        out.append(check("run: images, the revision, the tool at that revision, the image id of d06 and d05's add, the mint, "
                         "the verify, d05's only with the same id",
                         seen.get("order") == [*first, *BEFORE, "mint", *AFTER], repr(seen.get("order"))))
        out.append(check("run: after a clean start, the app's verify runs on d06 with the revision; exit 0",
                         rc == 0 and seen.get("verify") == ("d06", f"OBSERVABILITY_REVISION={REV} {SCRIPT} verify")
                         and "verifies" in printed and REV in printed,
                         repr((rc, seen.get("verify"), printed))))
        # One per pin, not per holder: holders that share an image (the gateways) share its pin.
        pinned = "".join(f" ({r} pinned, built from {PIN_REV[:12]})"
                         for r, _ in zip(sorted({holder_repo(s) for s in HOLDERS}), pin, strict=True))
        out.append(check("run: the last line counts the identities and the holders and has each pin's commit",
                         f"observability started on d06 with {len(OBS_TOKENS)} vault identities and {len(HOLDERS)} SPIFFE "
                         f"holder(s) at theOrg observability {REV}{pinned}, and verifies"
                         == printed.strip().splitlines()[-1], printed))
        out.append(check("run: d05 gets no stdin, shows its lines, and has the time of its longest wait (the lock's 60 s; "
                         "for add 193 s more) and a rest",
                         seen["kw"] == {"image-id": {"check": False, "timeout": dr.DIGESTS_TIMEOUT},
                                        "add": {"check": False, "stream": True, "timeout": 285},
                                        "only": {"check": False, "stream": True, "timeout": 90}}
                         and dr.HOLDER_LOCK_WAIT == 60 and 285 >= 60 + 193 + 30
                         and dr.HOLDER_TIMEOUT["add"] + dr.ONLY_BUDGET < 1500 / 2, repr(seen["kw"])))   # one add at its limit, all onlys
        out += holder_main_cases(seen, first)
        seen.clear()
        seen.update(revision_stop="the theOrg images were built from different commits; nothing minted")
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main([])))
        out.append(check("run: a revision that cannot be read stops after the pull: no tool, no mint, no start, exit 1",
                         rc == 1 and seen.get("order") == ["images gitea.asyla.org", "revision"] and "argv" not in seen
                         and "verify" not in seen and "different commits" in printed, repr((rc, seen, printed))))
        seen.clear()
        seen.update(verify_rc=1)
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main([])))
        out.append(check("run: a verify that fails exits 1", rc == 1 and "does not verify" in printed, printed))
        seen.clear()
        seen.update(rc=1, started=False)
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main([])))
        out.append(check("run: a mint failure says the mint failed, nothing started; no verify",
                         rc == 1 and "the mint failed" in printed and "nothing started" in printed
                         and "verify" not in seen, printed))
        seen.clear()
        seen.update(rc=1, started=True)
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main([])))
        out.append(check("run: a start failure says the stack may be partly recreated, names status and verify; no verify run",
                         rc == 1 and "the start failed" in printed and "partly recreated" in printed
                         and f"`{SCRIPT} status`" in printed and f"`{SCRIPT} verify`" in printed
                         and "verify" not in seen, printed))
        seen.clear()
        seen.update(rc=0, started=True)
        seen["raise"] = FileNotFoundError(2, "No such file or directory")
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main([])))
        out.append(check("run: a start that cannot run is one clear line, exit 1, no traceback",
                         rc == 1 and "cannot run vault_identity.py: FileNotFoundError" in printed
                         and "Traceback" not in printed, printed))
        seen.clear()
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main(["--revision-only"])))
        out.append(check("revision only: images, revision, the tool check; prints R; no hub token, no tool written, "
                         "no mint, no start, no verify; exit 0",
                         rc == 0 and seen.get("order") == ["images gitea.asyla.org", "revision", f"check {REV}"]
                         and seen.get("revision_installed") is False
                         and seen.get("pins") == {p: PIN_REV for p in pin}   # so the pin's commit is checked too; d05 and image-id: not at all
                         and "hub" not in seen and "argv" not in seen and "verify" not in seen
                         and f"R = {REV}" in printed and "nothing minted, nothing started" in printed
                         and "stand-in" not in printed, repr((rc, seen, printed))))
        seen.clear()
        seen.update(check_stop="theOrg's minting tool changed between TOOL_REV f7579118fdac and R aaaaaaaaaaaa")
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main(["--revision-only"])))
        out.append(check("revision only: a changed minting tool stops, exit 1, no R line",
                         rc == 1 and "minting tool changed" in printed and "R = " not in printed and "hub" not in seen,
                         repr((rc, printed))))
        seen.clear()
        seen.update(revision_stop="the theOrg images were built from different commits; nothing minted")
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main(["--revision-only"])))
        out.append(check("revision only: an unread revision stops before the tool check, exit 1",
                         rc == 1 and seen.get("order") == ["images gitea.asyla.org", "revision"], repr((rc, seen))))
        seen.clear()
        try:
            rc = quiet(lambda: with_pull_env(lambda: dr.main(["--dry-run", "--revision-only"])))[0]
        except SystemExit as e:   # argparse: the two modes exclude each other
            rc = e.code
        out.append(check("revision only: not with --dry-run", rc == 2 and not seen, repr(rc)))
        seen.clear()
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main(["--installed"])))
        argv = seen.get("argv", [])
        out.append(check("installed: the installed images instead of the pull, then the revision, tool, mint, "
                         "start and verify as in a run, and only then d05's add, with no only; exit 0",
                         rc == 0 and seen.get("order") == ["installed gitea.asyla.org", "revision", f"tool {REV}",
                                                           "mint", *HEAL_AFTER]
                         and argv[3:5] == ["--token-role", "observability-d06"]
                         and seen.get("revision_installed") is True   # a pin that cannot be read: a WARNING
                         and seen.get("verify") == ("d06", f"OBSERVABILITY_HEAL=1 OBSERVABILITY_REVISION={REV} {SCRIPT} verify")
                         and printed.strip().splitlines()[-1].endswith(
                             f"and verifies (a heal: {', '.join(HOLDERS)} only warns, and d05 keeps every image id it has)"),
                         repr((rc, seen, printed))))
        seen.clear()
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main(["--installed", "--revision-only"])))
        out.append(check("installed with revision only: no pull, then the revision and the tool check; nothing minted",
                         rc == 0 and seen.get("order") == ["installed gitea.asyla.org", "revision", f"check {REV}"]
                         and seen.get("revision_installed") is True
                         and "argv" not in seen and "hub" not in seen and f"R = {REV}" in printed,
                         repr((rc, seen, printed))))
        seen.clear()
        rc, printed = quiet(lambda: with_pull_env(lambda: dr.main(["--dry-run", "--installed"])))
        out.append(check("installed with dry run: the plan says no pull and reads digests first; runs nothing",
                         rc == 0 and not seen and "as installed (no pull)" in printed
                         and f"1. d06: {SCRIPT} digests (no token, no pull)" in printed
                         and f"7. d06: OBSERVABILITY_HEAL=1 OBSERVABILITY_REVISION=R {SCRIPT} verify" in printed
                         and "else a WARNING, and the run goes on without it: no steps 3 and 4 for it" in printed
                         and f"{SCRIPT} images" not in printed, printed))
        out.append(check("installed with dry run: the plan has the add after the verify, a WARNING at most, and no only",
                         [ln[0] for ln in printed.splitlines() if ln[1:3] == ". "] == list("123567" + "4" * len(HOLDERS) + "8")
                         and all(f"   d05: {D05} add {i} I (no token; at most 60 s); a failure: a WARNING\n" in printed
                                 for i in HOLDERS.values())
                         and printed.count("after a verify that passed; all holders together at most 120 s)") == len(HOLDERS)
                         and "\n8. not in a heal: d05 keeps every image id it has\n" in printed
                         and "holder-image only" not in printed, printed))
        seen.clear()
        out += given_token_main_cases(seen)
        out += empty_identities_cases(seen, first, real_ids)
        seen.clear()
        os.environ.pop("THEORG_REGISTRY_PULL_TOKEN", None)
        rc, printed = quiet(lambda: dr.main([]))
        out.append(check("run: no pull token stops before anything runs", rc == 1 and not seen
                         and "THEORG_REGISTRY_PULL_TOKEN is not in the environment" in printed, printed))
    finally:
        dr.IDENTITIES = real_ids
        (dr.unpack_tool, dr.pull_images, dr.hub_sign_in, dr.stack_tag, dr.has_tool, dr.build_host.load_spec,
         dr.run_start, dr.stack_revision, dr.check_tool, dr.installed_images) = real
        bh.ssh = _no_contact
        for n, v in saved.items():
            os.environ.pop(n, None)
            if v is not None:
                os.environ[n] = v
    return out


def digests_cases() -> list[bool]:
    """image_digests: `observability.sh digests` on d06 (no token), theOrg lines only."""
    out, calls = [], []

    def fake(rc, stdout):
        def f(target, cmd, **kw):
            calls.append((target, cmd, kw.get("stdin")))
            return Done(rc, stdout)
        return f

    d1, d2 = "sha256:" + "1" * 64, "sha256:" + "2" * 64
    bh.ssh = fake(0, f"{REG}/theorg/observability-loki:latest {d1} {d2}\n"
                     f"{REG}/theorg/observability-vector:latest -\nprom/blackbox:v1 {d1}\n")
    got = dr.image_digests(SPEC, REG)
    out.append(check("digests: `observability.sh digests` on d06, no stdin (no token); theOrg images only, - is none",
                     calls == [("d06", f"{SCRIPT} digests", None)]
                     and got == {f"{REG}/theorg/observability-loki:latest": [d1, d2],
                                 f"{REG}/theorg/observability-vector:latest": []}, repr((calls, got))))
    bh.ssh = fake(1, "")
    out.append(stops("digests: a failed read stops, nothing minted", "exit 1", lambda: quiet(lambda: dr.image_digests(SPEC, REG))))
    bh.ssh = fake(0, f"prom/blackbox:v1 {d1}\n")
    out.append(stops("digests: no theOrg image stops", "listed no theOrg image", lambda: dr.image_digests(SPEC, REG)))
    for name, line in (("a digest that is not sha256:<64 hex>", f"{REG}/theorg/observability-loki:latest sha256:abc\n"),
                       ("an upper-case digest", f"{REG}/theorg/observability-loki:latest {d1.upper()}\n"),
                       ("a digest with - beside it", f"{REG}/theorg/observability-loki:latest {d1} -\n"),
                       ("a line with no digest field", f"{REG}/theorg/observability-loki:latest\n")):
        bh.ssh = fake(0, line)
        out.append(stops(f"digests: {name} stops", "is not sha256:<64 hex>", lambda: dr.image_digests(SPEC, REG)))
    bh.ssh = fake(0, f"{REG}/theorg/observability-loki:latest {d1}\nother.example/theorg/observability-vector:latest {d2}\n")
    out.append(stops("digests: a theOrg image on another registry host stops", f"not on {REG}",
                     lambda: dr.image_digests(SPEC, REG)))
    bh.ssh = _no_contact
    return out


def installed_cases() -> list[bool]:
    """installed_images (--installed): `observability.sh digests` alone, no token, no pull."""
    out, calls = [], []

    def fake(stdout):
        def f(target, cmd, **kw):
            calls.append((target, cmd, kw.get("stdin")))
            return Done(0, stdout)
        return f

    d1, d2 = "sha256:" + "1" * 64, "sha256:" + "2" * 64
    loki, vector = f"{REG}/theorg/observability-loki:{TAG}", f"{REG}/theorg/observability-vector:{TAG}"
    bh.ssh = fake(f"{vector} {d2}\n{loki} {d1}\nprom/blackbox:v1 -\n")
    rc, printed = quiet(lambda: dr.installed_images(SPEC, TAG, REG, [], {loki, vector}))
    out.append(check("installed: digests on d06 only (no images, no stdin); the theOrg images, sorted; says no pull",
                     calls == [("d06", f"{SCRIPT} digests", None)] and rc == [loki, vector] and "no pull" in printed,
                     repr((calls, rc, printed))))
    bh.ssh = fake(f"{loki} {d1}\n{vector} -\n")
    out.append(stops("installed: a theOrg image with no registry digest stops, naming it", "observability-vector:",
                     lambda: quiet(lambda: dr.installed_images(SPEC, TAG, REG, [], {loki, vector}))))
    bh.ssh = fake(f"{loki} {d1}\n{REG}/theorg/observability-vector:latest {d2}\n")
    out.append(stops("installed: an image of another tag stops (d06's scripts are not master)", "not this repo's master",
                     lambda: quiet(lambda: dr.installed_images(SPEC, TAG, REG, [], {loki, vector}))))
    bh.ssh = _no_contact
    return out


def tool_cases() -> list[bool]:
    """check_tool and unpack_tool against a stand-in git: the tool runs from TOOL_REV, never R;
    a change between them stops before anything is written; every git call has no prompt and a
    timeout."""
    out = []

    def fake_git(diff_rc=0, on_main=True, timeout_on="", off_main=""):
        calls = []

        def run(argv, **kw):
            calls.append((argv, kw))
            sub = argv[3:]   # git -C <clone> ...
            if sub[0] == timeout_on:
                raise subprocess.TimeoutExpired(argv, kw.get("timeout"))
            if sub[0] == "merge-base":
                return Done(0 if (on_main or sub[2] == dr.TOOL_REV) and sub[2] != off_main else 1)
            if sub[0] == "diff":
                return Done(diff_rc)
            if sub[0] == "show":
                return Done(0, f"# {sub[1]}\nparser.add_argument('--token-role')\n")
            return Done(0)   # fetch, cat-file
        return run, calls

    def unpack(**kw):
        run, calls = fake_git(**kw)
        subprocess.run = run
        d = tempfile.mkdtemp()
        try:
            with contextlib.redirect_stdout(io.StringIO()):
                dr.unpack_tool(REV, {PIN: PIN_REV}, Path(d))
            return calls, {p.name: p.read_text() for p in Path(d).iterdir()}
        finally:
            subprocess.run = _no_contact
            for p in Path(d).iterdir():
                p.unlink()
            os.rmdir(d)

    calls, files = unpack()
    subs = [c[0][3:] for c in calls]
    out.append(check("tool: TOOL_REV is 4c3a29b, the commit asyla reviewed",
                     dr.TOOL_REV == "4c3a29bf72bac0dd1cc0ed7458b44046ec56a176"))
    out.append(check("tool: unchanged between TOOL_REV and R: the files are git show TOOL_REV:..., never R",
                     sorted(files) == ["openbao.py", "vault_identity.py"]
                     and all(v.startswith(f"# {dr.TOOL_REV}:scripts/") for v in files.values())
                     and not any(s[0] == "show" and REV in s[1] for s in subs), repr((subs, files))))
    out.append(check("tool: the diff is TOOL_REV against R over the two files only",
                     ["diff", "--quiet", dr.TOOL_REV, REV, "--", "scripts/vault_identity.py", "scripts/openbao.py"] in subs,
                     repr(subs)))
    out.append(check("tool: R and TOOL_REV checked against refs/remotes/origin/main",
                     ["merge-base", "--is-ancestor", REV, "refs/remotes/origin/main"] in subs
                     and ["merge-base", "--is-ancestor", dr.TOOL_REV, "refs/remotes/origin/main"] in subs, repr(subs)))
    out.append(check("tool: the pin's commit is checked against it too, and is in no diff",
                     ["merge-base", "--is-ancestor", PIN_REV, "refs/remotes/origin/main"] in subs
                     and not any(s[0] == "diff" and PIN_REV in s for s in subs), repr(subs)))
    out.append(check("tool: every git call has GIT_TERMINAL_PROMPT=0 and a 120 s timeout",
                     calls and all(kw.get("env", {}).get("GIT_TERMINAL_PROMPT") == "0" and kw.get("timeout") == 120
                                   for _, kw in calls), repr([kw.get("timeout") for _, kw in calls])))
    for name, needle, kw in (
            ("a minting tool changed between TOOL_REV and R stops", "minting tool changed between TOOL_REV", {"diff_rc": 1}),
            ("a failed diff stops", "exit 128", {"diff_rc": 128}),
            ("R not on origin/main stops", f"R {REV[:12]} is not on origin/main", {"on_main": False}),
            ("a pin not on origin/main stops, naming the image",
             f"the pin of observability-emporia-collector, built from {PIN_REV[:12]} is not on origin/main", {"off_main": PIN_REV}),
            ("a git fetch with no end in time is one Stop line", "git fetch in", {"timeout_on": "fetch"}),
            ("a git diff with no end in time is one Stop line", "no end in 120 s", {"timeout_on": "diff"})):
        written = {}

        def go(kw=kw):
            c, f = unpack(**kw)
            written.update(f)
        out.append(stops(f"tool: {name}, nothing written, nothing minted", needle, go))
        out.append(check(f"tool: {name}: no file written", written == {}, repr(written)))
    run, calls = fake_git(diff_rc=1)
    subprocess.run = run
    try:
        with contextlib.redirect_stdout(io.StringIO()):
            dr.check_tool(REV, {})
    except dr.Stop:
        pass
    finally:
        subprocess.run = _no_contact
    out.append(check("tool: a changed tool stops before any git show", not any(c[0][3] == "show" for c in calls),
                     repr([c[0][3] for c in calls])))
    return out


def redirect_cases() -> list[bool]:
    """A redirect never carries the Authorization header off the registry's host, nor off https."""
    import urllib.request
    h = dr.AuthStaysRedirect()

    def follow(to):
        req = urllib.request.Request("https://reg.example/v2/r/blobs/x", headers={"Authorization": "Bearer stand-in-bearer"})
        return h.redirect_request(req, None, 307, "Temporary Redirect", {}, to)

    away, same = follow("https://storage.example/blob?sig=1"), follow("https://reg.example/v2/r/blobs/y")
    port, port443 = follow("https://reg.example:8443/v2/r/blobs/y"), follow("https://reg.example:443/v2/r/blobs/y")

    class Body:
        def __init__(self, n):
            self.status, self.headers, self.buf, self.asked = 200, {}, io.BytesIO(b"x" * n), []

        def read(self, n=-1):
            self.asked.append(n)
            return self.buf.read(n)

        def __enter__(self):
            return self

        def __exit__(self, *a):
            return False

    class Opener:
        def __init__(self, n):
            self.body = Body(n)

        def open(self, req, timeout=None):
            return self.body

    def capped(n):
        saved, dr.OPENER = dr.OPENER, Opener(n)
        try:
            return REAL_HTTP_GET("https://reg.example/v2/r/blobs/x", {}), dr.OPENER.body.asked
        finally:
            dr.OPENER = saved
    (st, _, body), asked = capped(dr.MAX_BODY)
    return [
        check("redirect: to the same host on another port, without the Authorization header",
              port.get_header("Authorization") is None and not port.has_header("Authorization")),
        check("redirect: to the same host with :443 named (the default port), the header stays",
              port443.get_header("Authorization") == "Bearer stand-in-bearer"),
        check("http_get: a body of 4 MiB is read whole, asking for one byte more at most",
              st == 200 and len(body) == dr.MAX_BODY == 4 * 1024 * 1024 and asked == [dr.MAX_BODY + 1]),
        stops("http_get: a body over 4 MiB stops, nothing minted", "an answer over 4 MiB",
              lambda: capped(dr.MAX_BODY + 1)),
        check("redirect: to another host, without the Authorization header",
              away.full_url.startswith("https://storage.example/") and away.get_header("Authorization") is None
              and not away.has_header("Authorization")),
        check("redirect: on the same host over https, the header stays",
              same.get_header("Authorization") == "Bearer stand-in-bearer"),
        stops("redirect: off https is refused", "off https", lambda: follow("http://reg.example/v2/r/blobs/y")),
        stops("http_get: a URL that is not https is refused before any contact", "not https",
              lambda: REAL_HTTP_GET("http://reg.example/v2/", {})),
        check("http_get: the opener's redirect handler is AuthStaysRedirect, not urllib's own",
              [type(x) for x in dr.OPENER.handlers if isinstance(x, urllib.request.HTTPRedirectHandler)]
              == [dr.AuthStaysRedirect]),
    ]


REG = "gitea.example"   # the registry, and theOrg's forge (a provenance source's host)
BASIC = "Basic " + base64.b64encode(f"{dr.REGISTRY_USER}:{PULL}".encode()).decode()
BEARER = "stand-in-bearer"
SOURCE = f"https://{REG}/theOrg/observability"
NAMES = ("alert-relay", "alertmanager", "blackbox-exporter", "loki", "prometheus",
         "prometheus-trends", "pushgateway", "docker-state-exporter")   # those that follow the tag
COLLECTOR = "emporia-collector"   # pinned in compose.yml, for each of HOLDERS here
PIN_REV = "c" * 40                # a stand-in: the commit the pinned image was built from, another than REV
PIN_TAG = "20260131235959"        # a stand-in: the pin's tag, the build's UTC time
OTHER_TAG = "20260130120000"      # another build's
PIN = f"{REG}/theorg/observability-{COLLECTOR}:{PIN_TAG}@sha256:{'6' * 64}"   # for what reads no registry


def digest(*parts: str) -> str:
    import hashlib
    return "sha256:" + hashlib.sha256("/".join(parts).encode()).hexdigest()


def sha(body: bytes) -> str:
    import hashlib
    return "sha256:" + hashlib.sha256(body).hexdigest()


class StandInRegistry:
    """A content-addressed registry that answers http_get from what each image's provenance says:
    {name: [(source, revision), ...]} (one per attestation; [] for an index without one). MORE
    gives an image a second index digest the same way. Every manifest and blob is stored under the
    sha256 of its body, as a registry does; TAMPER names an image whose index answers with other
    bytes than its digest."""

    def __init__(self, prov: dict, realm: str = f"https://{REG}/v2/token", scheme: str = "Bearer",
                 token_status: int = 200, predicate: str = "v1", index_body: bytes | None = None,
                 more: dict | None = None, tamper: str = ""):
        self.prov, self.realm, self.scheme, self.token_status = prov, realm, scheme, token_status
        self.predicate, self.calls, self.store, self.index = predicate, [], {}, {}
        for n, atts in prov.items():
            self.index[n] = [self._put(index_body) if index_body is not None else self._image(n, atts, "1")]
            if more and n in more:
                self.index[n].append(self._image(n, more[n], "2"))
        if tamper:
            d = self.index[tamper][0]
            self.store[d] = self.store[d] + b" "

    def _put(self, body: bytes) -> str:
        self.store[sha(body)] = body
        return sha(body)

    def _image(self, n: str, atts: list, key: str) -> str:
        image = self._put(f"image manifest {n} {key}".encode())
        ms = [{"digest": image, "platform": {"os": "linux", "architecture": "amd64"}}]
        for src, rev in atts:
            vcs = {"source": src, "revision": rev}
            pred = ({"runDetails": {"metadata": {"buildkit_metadata": {"vcs": vcs}}}} if self.predicate == "v1"
                    else {"metadata": {"https://mobyproject.org/buildkit@v1#metadata": {"vcs": vcs}}})
            blob = self._put(json.dumps({"predicate": pred, "image": f"{n} {key}"}).encode())
            att = self._put(json.dumps({"layers": [{"digest": blob, "annotations": {
                "in-toto.io/predicate-type": "https://slsa.dev/provenance/v1"}}]}).encode())
            ms.append({"digest": att, "annotations": {"vnd.docker.reference.type": "attestation-manifest",
                                                      "vnd.docker.reference.digest": image}})
        return self._put(json.dumps({"manifests": ms}).encode())

    def pulled(self) -> list[str]:
        return [f"{REG}/theorg/observability-{n}:latest" for n in self.prov]

    def digests_out(self, missing: str = "") -> str:
        return "".join(f"{REG}/theorg/observability-{n}:latest {'-' if n == missing else ' '.join(self.index[n])}\n"
                       for n in self.prov) + f"prom/blackbox:v1 {digest('x')}\n"

    def __call__(self, url: str, headers: dict):
        import urllib.parse
        self.calls.append((url, dict(headers)))
        u = urllib.parse.urlsplit(url)
        if url == f"https://{REG}/v2/":
            return 401, {"www-authenticate": f'{self.scheme} realm="{self.realm}",service="container_registry"'}, b""
        if url.split("?")[0] == self.realm.split("?")[0]:
            if headers.get("Authorization") != BASIC:
                return 401, {}, b""
            return self.token_status, {}, json.dumps({"token": BEARER}).encode()
        if (u.hostname, u.port) != (REG, None) or headers.get("Authorization") != f"Bearer {BEARER}":
            return 401, {}, b""
        _, _, repo_kind = u.path.partition("/v2/")
        repo, kind, ref = repo_kind.rsplit("/", 2)
        if repo.removeprefix("theorg/observability-") not in self.prov or ref not in self.store:
            return 404, {}, b""
        return 200, {}, self.store[ref]


def registry_cases() -> list[bool]:
    out = []
    good = {n: [(SOURCE, REV)] for n in NAMES}

    def read(reg, tag="latest", missing="", digests_out=None, pulled=None, pins=(), installed=False):
        dr.http_get = reg
        text = reg.digests_out(missing) if digests_out is None else digests_out
        bh.ssh = lambda target, cmd, **kw: Done(0, text)
        try:
            (rev, held), printed = quiet(lambda: with_pull_env(lambda: dr.stack_revision(
                SPEC, tag, REG, reg.pulled() if pulled is None else pulled, list(pins), installed,
                {f"{REG}/theorg/observability-{n}:{tag}" for n in NAMES} | set(pins))))
            assert list(held) == list(pins), held   # every pin here is in PULLED (heal_cases has the others)
            return rev, printed
        finally:
            dr.http_get, bh.ssh = _no_contact, _no_contact

    def stopped(name, needle, reg, **kw):
        return stops(name, needle, lambda: read(reg, **kw))

    reg = StandInRegistry(good)
    rev, printed = read(reg)
    basic_to = [u for u, h in reg.calls if h.get("Authorization", "").startswith("Basic ")]
    bearer_to = {u.split("/v2/")[0] for u, h in reg.calls if h.get("Authorization", "").startswith("Bearer ")}
    out.append(check("registry: 8 theOrg images, one provenance revision each, all R: R (no config label read)",
                     rev == REV and f"revision {REV}" in printed and "the 8 pulled theOrg images" in printed,
                     repr((rev, printed))))
    shared = reg.pulled() + reg.pulled()[:1] * 2
    rev2, _ = read(StandInRegistry(good), pulled=shared)
    out.append(check("registry: an image `images` lists once per service (the three gateways' one image) "
                     "still matches `digests`, which lists it once", rev2 == REV, repr(rev2)))
    out.append(check("registry: the pull token (Basic) goes only to the token realm on the registry's host, "
                     "over https; the bearer only to that host",
                     basic_to and all(u.startswith(f"https://{REG}/v2/token?") for u in basic_to)
                     and bearer_to == {f"https://{REG}"} and all(u.startswith("https://") for u, _ in reg.calls),
                     repr((basic_to, bearer_to))))
    out.append(check("registry: the pull token is in no URL and not printed",
                     not any(PULL in u for u, _ in reg.calls) and PULL not in printed and BASIC not in printed
                     and BEARER not in printed))
    out.append(check("registry: a pull-scoped token per repository",
                     sorted(u.split("scope=")[1] for u in basic_to)
                     == sorted(f"repository%3Atheorg%2Fobservability-{n}%3Apull" for n in NAMES), repr(basic_to)))
    out.append(check("registry: every manifest and blob is read by its sha256 digest",
                     all(dr.DIGEST.fullmatch(u.rsplit("/", 1)[1]) for u, _ in reg.calls if "/manifests/" in u or "/blobs/" in u)
                     and any("/blobs/" in u for u, _ in reg.calls)))
    out.append(check("registry: a pin that is the images' revision passes",
                     read(StandInRegistry(good), tag=REV[:7])[0] == REV))
    try:
        got = read(StandInRegistry(good), tag=f"deploy-{REV}")[0]
    except dr.Stop as e:
        got = f"stopped: {e}"
    out.append(check("registry: a deploy-<sha> pin of the images' revision passes", got == REV, got))
    out.append(stopped("registry: a deploy-<sha> pin the provenance does not name stops, nothing minted",
                       "as their build revision; nothing minted", StandInRegistry(good), tag=f"deploy-{'b' * 40}"))
    out.append(check("registry: buildkit's v0.2 provenance is read too",
                     read(StandInRegistry(good, predicate="v0.2"))[0] == REV))
    out.append(check("registry: the source as a .git URL, case aside, is theOrg's",
                     read(StandInRegistry({n: [(SOURCE.upper() + ".git", REV)] for n in NAMES}))[0] == REV))
    out.append(check("registry: an image with two digests, each naming exactly R, passes",
                     read(StandInRegistry(good, more={"loki": [(SOURCE, REV)]}))[0] == REV))
    two = "".join(f"{REG}/theorg/observability-{n}:latest {digest(n)}\n" for n in NAMES)
    for name, needle, r, kw in (
            ("a token realm on another host is refused: the pull token is not sent", "no Bearer realm",
             StandInRegistry(good, realm="https://elsewhere.example/v2/token"), {}),
            ("a token realm on the registry host's other port is refused: the pull token is not sent", "no Bearer realm",
             StandInRegistry(good, realm=f"https://{REG}:8443/v2/token"), {}),
            ("a token realm over http is refused", "no Bearer realm",
             StandInRegistry(good, realm=f"http://{REG}/v2/token"), {}),
            ("a Basic challenge (no Bearer realm) is refused", "no Bearer realm",
             StandInRegistry(good, scheme="Basic"), {}),
            ("a theOrg image on a foreign registry host is refused before any request", "not on gitea.example",
             StandInRegistry(good), {"digests_out": two.replace(f"{REG}/theorg/observability-loki", "elsewhere.example/theorg/observability-loki"),
                                     "pulled": [f"{REG}/theorg/observability-{n}:latest" for n in NAMES]}),
            ("`digests` listing other images than `images` pulled is refused before any request", "other theOrg images",
             StandInRegistry(good), {"pulled": [f"{REG}/theorg/observability-{n}:latest" for n in NAMES[1:]]}),
            ("a pulled image `digests` does not list is refused before any request", "other theOrg images",
             StandInRegistry(good), {"pulled": [f"{REG}/theorg/observability-{n}:latest" for n in (*NAMES, "extra")]}),
            ("a digest that is not sha256:<64 hex> is refused before any request", "is not sha256:<64 hex>",
             StandInRegistry(good), {"digests_out": two.replace(digest("loki"), "sha256:" + "1" * 63)}),
            ("a refused pull token stops", "HTTP 401", StandInRegistry(good, token_status=401), {}),
            ("an image with no attestation stops", "loki:latest: no theOrg revision",
             StandInRegistry({**good, "loki": []}), {}),
            ("an image whose second digest has no attestation (an empty set) stops", "loki:latest: no theOrg revision "
             "in its provenance (1 of 2 digest(s))", StandInRegistry(good, more={"loki": []}), {}),
            ("an image whose two digests name different commits stops", "loki:latest: revisions",
             StandInRegistry(good, more={"loki": [(SOURCE, "b" * 40)]}), {}),
            ("images built from different commits stop", "different commits",
             StandInRegistry({**good, "alertmanager": [(SOURCE, "b" * 40)]}), {}),
            ("one image whose attestations disagree stops", "alertmanager:latest: revisions",
             StandInRegistry({**good, "alertmanager": [(SOURCE, REV), (SOURCE, "b" * 40)]}), {}),
            ("a source that is not theOrg's observability stops", "loki:latest: no theOrg revision",
             StandInRegistry({**good, "loki": [(f"https://{REG}/grafana/loki", REV)]}), {}),
            ("a source with theOrg's path on another host stops", "loki:latest: no theOrg revision",
             StandInRegistry({**good, "loki": [("https://elsewhere.example/theOrg/observability", REV)]}), {}),
            ("a source whose path only ends in theorg/observability stops", "loki:latest: no theOrg revision",
             StandInRegistry({**good, "loki": [(f"https://{REG}/x/theorg/observability", REV)]}), {}),
            ("a revision that is not 40 hex stops", "loki:latest: no theOrg revision",
             StandInRegistry({**good, "loki": [(SOURCE, "f599ebc5")]}), {}),
            ("a pin the provenance does not name stops", "as their build revision", StandInRegistry(good),
             {"tag": "b" * 40}),
            ("an image with no registry digest on d06 stops", "alertmanager:latest: no registry digest", StandInRegistry(good),
             {"missing": "alertmanager"}),
            ("an index whose bytes do not hash to its digest stops", "does not hash to its digest",
             StandInRegistry(good, tamper="loki"), {}),
            ("an answer that is not understood stops", "not understood",
             StandInRegistry(good, index_body=b"<html>"), {})):
        r_calls = r.calls
        out.append(stopped(f"registry: {name}, nothing minted", needle, r, **kw))
        if "realm" in name or "Basic challenge" in name or "before any request" in name:
            out.append(check(f"registry: {name.split(':')[0]}: no request carried an Authorization header",
                             all("Authorization" not in h for _, h in r_calls)
                             and not any("elsewhere" in u for u, _ in r_calls), repr(r_calls)))
        if "before any request" in name:
            out.append(check(f"registry: {name}: no request at all", r_calls == [], repr(r_calls)))
    q = StandInRegistry(good, realm=f"https://{REG}/v2/token?x=1")
    read(q)
    out.append(check("registry: a realm with its own query string keeps it",
                     any(u.startswith(f"https://{REG}/v2/token?x=1&service=") for u, _ in q.calls)))

    # The pinned image beside the others: its own commit, and only its own digest.
    def with_pin(atts: list, names: dict = good, use: int = 0, listed: str = "", **kw):
        """A registry that has the collector too, built as ATTS say; its pin (the index digest number
        USE); and what d06 lists, the pin with LISTED (else every digest)."""
        r = StandInRegistry({**names, COLLECTOR: atts}, **kw)
        pin = f"{REG}/theorg/observability-{COLLECTOR}:{PIN_TAG}@{r.index[COLLECTOR][use]}"
        text = r.digests_out().replace(f"{REG}/theorg/observability-{COLLECTOR}:latest {' '.join(r.index[COLLECTOR])}",
                                       f"{pin} {listed or ' '.join(r.index[COLLECTOR])}")
        return r, {"digests_out": text, "pulled": [pin if COLLECTOR in p else p for p in r.pulled()], "pins": [pin]}

    built = [(SOURCE, PIN_REV)]
    r, kw = with_pin(built)
    rev, printed = read(r, **kw)
    out.append(check("pin: built from another commit than the others: R is the others', the pin's commit is printed beside it",
                     rev == REV and "the 8 pulled theOrg images" in printed
                     and f"  observability-{COLLECTOR}:{PIN_TAG} is pinned in compose.yml, built from theOrg observability "
                         f"{PIN_REV}: another commit than the others\n" in printed, repr((rev, printed))))
    out.append(check("pin: its provenance is read, by its own digest",
                     any(u.endswith(f"observability-{COLLECTOR}/manifests/{r.index[COLLECTOR][0]}") for u, _ in r.calls)))
    r, kw = with_pin([(SOURCE, REV)])
    out.append(check("pin: built from the others' commit: says so", f"{REV}: the same commit\n" in read(r, **kw)[1]))
    r, kw = with_pin(built, more={COLLECTOR: []})
    rev = read(r, **kw)[0]
    out.append(check("pin: another digest d06 has the image by (no provenance) has no say and is not read",
                     rev == REV and not any(r.index[COLLECTOR][1] in u for u, _ in r.calls), repr(rev)))
    unpinned = {"digests_out": kw["digests_out"], "pulled": kw["pulled"]}
    out.append(stopped("pin: the same reference with no pin in compose.yml gets no exemption, nothing minted",
                       f"observability-{COLLECTOR}:{PIN_TAG}: no theOrg revision", r, **unpinned))
    named = f"observability-{COLLECTOR}:{PIN_TAG}: "
    for name, needle, (r, kw) in (
            ("a pinned digest that is not among d06's", f"{named}d06 has it by {digest('other')[:19]}, not by the pinned",
             with_pin(built, listed=digest("other"))),
            ("no digest on d06", f"{named}no registry digest on d06", with_pin(built, listed="-")),
            ("a provenance with two commits", f"{named}revisions", with_pin([(SOURCE, PIN_REV), (SOURCE, REV)])),
            ("no provenance", f"{named}no theOrg revision in its provenance (1 of 1 digest(s))", with_pin([])),
            ("a provenance of another repository", f"{named}no theOrg revision",
             with_pin([(f"https://{REG}/grafana/loki", PIN_REV)])),
            ("the others from two commits, the pin not among them", "different commits",
             with_pin(built, names={**good, "alertmanager": [(SOURCE, "b" * 40)]}))):
        out.append(stopped(f"pin: {name} stops, nothing minted", needle, r, **kw))
        out.append(stopped(f"pin: {name}: and says so", "nothing minted", r, **kw))
        out.append(stopped(f"pin: {name}: stops with --installed too", needle, r, **kw, installed=True))

    # A pinned image whose provenance cannot be read: a Stop, with --installed a WARNING. Never for an
    # image that follows the tag.
    def failing(r, part: str, answer):
        """R, but a URL with PART in it gets ANSWER (an exception is raised)."""
        def get(url, headers):
            if part not in url:
                return r(url, headers)
            if isinstance(answer, Exception):
                raise answer
            return answer
        return get

    r, kw = with_pin(built)
    page = r._put(b"<html>")   # an index that hashes to its digest and is no index
    page_kw = {k: v.replace(r.index[COLLECTOR][0], page) if isinstance(v, str)
               else [x.replace(r.index[COLLECTOR][0], page) for x in v] for k, v in kw.items()}
    mine, loki = (f"observability-{n}/" for n in (COLLECTOR, "loki"))
    for name, part, answer, why, kw in (
            ("the registry no longer has it", "manifests/", (404, {}, b""), "HTTP 404", kw),
            ("the registry lost its provenance blob", "blobs/", (404, {}, b""), "HTTP 404", kw),
            ("the registry does not answer for it", "manifests/", dr.Stop(f"{REG}: timed out; nothing minted"), "timed out", kw),
            ("other bytes than its digest", "manifests/", (200, {}, b"<html>"), "does not hash to its digest", kw),
            ("an answer that is not understood", "manifests/", (200, {}, b"<html>"), "not understood", page_kw)):
        reg = failing(r, mine + part, answer)
        out.append(stopped(f"pin not read: {name}: stops without --installed, nothing minted", why, reg, **kw))
        rev, printed = read(reg, **kw, installed=True)
        warnings = [ln for ln in printed.splitlines() if "WARNING" in ln and "its provenance cannot be read" in ln]
        out.append(check(f"pin not read: {name}: with --installed one WARNING names the image and why, and R is the others'",
                         rev == REV and len(warnings) == 1 and f"observability-{COLLECTOR}:{PIN_TAG}: " in warnings[0]
                         and why in warnings[0] and "nothing minted" not in printed
                         and "is pinned in compose.yml" not in printed, repr((rev, printed))))
        if kw is not page_kw:   # (an index of the tag that is not understood: above)
            out.append(stopped(f"pin not read: {name}: an image of the tag stops with --installed too, nothing minted", why,
                               failing(r, loki + part, answer), **kw, installed=True))
    return out


def pin_cases() -> list[bool]:
    """The pin itself: compose_pins reads compose.yml's, and pull_images and installed_images take
    exactly that reference from d06 beside the images of the tag."""
    real = dr.compose_pins(dr.HERE / "compose.yml", "gitea.asyla.org")
    of = {dr.image_repo(r): (r, dr.PIN_REF.fullmatch(r)) for r in real}
    out = [
        check("pin: compose.yml has one for each holder's repository and no other, with its tag and digest "
              "(the gateways that are holders share one)",
              len(real) == len(of) and set(of) == {holder_repo(s) for s in HOLDERS}
              and all(m and dr.split_ref(r) == ("gitea.asyla.org", f"theorg/{n}")
                      and dr.image_name(r) == f"{n}:{m[1]}" for n, (r, m) in of.items()), repr(real)),
    ]
    with tempfile.TemporaryDirectory() as d:
        f = Path(d) / "compose.yml"

        def pins(*refs: str) -> list[str]:
            f.write_text("services:\n" + "".join(f"  s{i}:\n    image: {r}\n" for i, r in enumerate(refs)))
            return dr.compose_pins(f, REG)

        out.append(check("pin: an image of the tag, a third party's pin and a comment are no pins; one pin twice is one",
                         pins(f"{REG}/theorg/observability-loki:latest", f"prom/x:v1@sha256:{'7' * 64}", PIN, f'"{PIN}"',
                              f"prom/y:v1 # not {PIN}") == [PIN], repr(pins(PIN))))
        for name, ref in (("a tag that is no date-time", PIN.replace(PIN_TAG, "latest")),
                          ("a commit as its tag", PIN.replace(PIN_TAG, PIN_REV)),
                          ("no tag", PIN.replace(f":{PIN_TAG}", "")), ("a short digest", PIN[:-1]),
                          ("another registry", PIN.replace(REG, "elsewhere.example"))):
            out.append(stops(f"pin: with {name}: stops, nothing minted", "nothing minted", lambda ref=ref: pins(ref)))

    loki, d1 = f"{REG}/theorg/observability-loki:{TAG}", "sha256:" + "1" * 64
    other, old = PIN.replace("6" * 64, "8" * 64), f"{REG}/theorg/observability-{COLLECTOR}:{TAG}"
    for name, fn, line, hint in (("images", dr.pull_images, "{}\n", "Merge this change to master"),
                                 ("installed", lambda *a: dr.installed_images(*a, {loki, *a[3]}),
                                  f"{{}} {d1} {PIN.split('@')[1]}\n", "Install master on d06")):
        def ask(*refs: str, pins: tuple = (PIN,), fn=fn, line=line):
            bh.ssh = lambda target, cmd, **kw: Done(0, "".join(line.format(r) for r in refs))
            try:
                return quiet(lambda: with_pull_env(lambda: fn(SPEC, TAG, REG, list(pins))))
            finally:
                bh.ssh = _no_contact
        got, printed = ask(loki, PIN)
        out.append(check(f"pin: {name}: exactly this repo's pin is taken beside the images of the tag, and counted apart",
                         sorted(got) == sorted([loki, PIN]) and f"1 theOrg image(s) of {TAG[:12]}" in printed
                         and f"1 pinned in compose.yml (observability-{COLLECTOR}:{PIN_TAG})" in printed, repr((got, printed))))
        for what, refs, pins in (("an older tree, the collector still of the tag", (loki, old), (PIN,)),
                                 ("a tree with another pin", (loki, other), (PIN,)),
                                 ("a tree with both pins", (loki, PIN, other), (PIN,)),
                                 ("a tree without the collector", (loki,), (PIN,)),
                                 ("a tree with a pin when this repo has none", (loki, PIN), ()),
                                 ("a tree with only the pin", (PIN,), (PIN,))):
            if name == "installed" and pins and loki in refs:
                got, printed = ask(*refs, pins=pins)   # a heal goes on without the collector (heal_cases)
                out.append(check(f"pin: {name}: {what}: one WARNING, and only the images of the tag are taken",
                                 got == [loki] and printed.count("WARNING") == 1 and "pinned in" not in printed,
                                 repr((got, printed))))
                continue
            for needle in ("scripts tree is not this repo's master; nothing minted", hint,
                           "build_host.py d06 build --only bootstrap --apply"):
                out.append(stops(f"pin: {name}: {what} stops ({needle[:28]}...)", needle, lambda: ask(*refs, pins=pins)))
    return out


def heal_cases() -> list[bool]:
    """main from d06's `digests` (and `images`) to the last line, only the contacts stood in for: in
    each state of the pinned collector a heal (--installed) mints, starts and verifies without it, and a
    deploy stops with nothing minted. A pin that is read and wrong, and any other image that is stale or
    absent, stops both."""
    out = []
    repo = f"{REG}/theorg/observability-{COLLECTOR}"

    def run(*args: str, listed=None, names: tuple = ("", ""), built: str = PIN_REV, off_main: str = "",
            sibling: str = "", sibling_pulled: bool = True, lost: bool = False) -> dict:
        """One run. LISTED: the collector's lines in d06's answer, from its pin and its digest (None: the
        pin by its digest). NAMES: a replacement in the other images' lines. BUILT: the commit the
        collector's provenance names. OFF_MAIN: a commit that is not on origin/main. SIBLING: compose.yml
        and d06 have another service too, on the collector's repository at latest, built from this commit;
        SIBLING_PULLED: d06 has that image. LOST: the registry no longer has the pinned image."""
        reg = StandInRegistry({**{n: [(SOURCE, REV)] for n in NAMES}, COLLECTOR: [(SOURCE, built)]},
                              more={COLLECTOR: [(SOURCE, sibling)]})
        own, beside = reg.index[COLLECTOR]
        pin = f"{repo}:{PIN_TAG}@{own}"
        others = [ln for ln in reg.digests_out().splitlines() if not ln.startswith(repo)]
        lines = [ln.replace(*names) if names[0] else ln for ln in others] \
            + ([f"{pin} {own}"] if listed is None else listed(pin, own)) \
            + ([f"{repo}:latest {beside if sibling_pulled else '-'}"] if sibling else [])
        services = {"loki": f"{REG}/theorg/observability-loki:${{OBSERVABILITY_TAG:?}}", COLLECTOR: pin,
                    **({"sibling": f"{repo}:${{OBSERVABILITY_TAG:?}}"} if sibling else {})}
        got = {"order": [], "git": [], "verify": "", "limits": {}}

        def ssh(target, cmd, **kw):
            step = next(w for w in ("digests", "images", "image-id", "holder-image add", "holder-image only", "verify")
                        if w in cmd.split("sh ", 1)[1])
            got["order"].append(step)
            got["limits"][step] = kw.get("timeout")
            if step == "verify":
                got["verify"] = cmd
            return Done(0, {"digests": "\n".join(lines), "images": "\n".join(ln.split()[0] for ln in lines),
                            "image-id": f"{IMAGE_ID}\n"}.get(step, ""))

        def git(*a, check=True):
            got["git"].append(a)
            if a[0] == "merge-base":
                return Done(1 if a[2] == off_main else 0)
            return Done(0, "--token-role" if a[0] == "show" else "")

        def start(argv, env):
            got["order"].append("mint")
            return 0, True

        def http_get(url, headers):
            return (404, {}, b"") if lost and url.endswith(f"/manifests/{own}") else reg(url, headers)

        stand_ins = {"git": git, "run_start": start, "hub_sign_in": lambda: HUB_STAND_IN, "http_get": http_get,
                     "stack_tag": lambda script: "latest", "stack_registry": lambda script: REG,
                     "compose_pins": lambda compose, registry: [pin],
                     "compose_images": lambda compose: services}
        real = {n: getattr(dr, n) for n in stand_ins}
        real_spec = bh.load_spec
        try:
            for n, f in stand_ins.items():
                setattr(dr, n, f)
            bh.load_spec, bh.ssh = lambda host: SPEC, ssh
            got["rc"], got["printed"] = quiet(lambda: with_pull_env(lambda: dr.main(list(args))))
        finally:
            for n, f in real.items():
                setattr(dr, n, f)
            bh.load_spec, bh.ssh = real_spec, _no_contact
        got["last"] = got["printed"].strip().splitlines()[-1]
        got["warnings"] = [ln for ln in got["printed"].splitlines() if "WARNING: " in ln]
        got["read"] = {n for n, d in (("pin", own), ("sibling", beside))   # whose provenance was asked for
                       if any(u.endswith(f"observability-{COLLECTOR}/manifests/{d}") for u, _ in reg.calls)}
        return got

    holder, n = ["image-id", "holder-image add"], len(HOLDERS)   # for each holder; only the collector is pinned here
    g = run()
    out.append(check("heal: a deploy with everything right: every step, the pin's commit checked, no OBSERVABILITY_HEAL",
                     g["rc"] == 0 and g["order"] == ["images", "digests", *holder * n, "mint", "verify", *["holder-image only"] * n]
                     and g["verify"] == f"OBSERVABILITY_REVISION={REV} {SCRIPT} verify" and not g["warnings"]
                     and ("merge-base", "--is-ancestor", PIN_REV, dr.MAIN) in g["git"] and "heal" not in g["last"], repr(g)))
    g = run("--installed")
    out.append(check("heal: image-id and add, after the alerts are back, have 60 s each, not a deploy's 120 and 285 s",
                     [g["limits"].get(s) for s in holder] == [60, 60], repr(g["limits"])))
    out.append(check("heal: with everything right: no pull, the add after the verify, no only",
                     g["rc"] == 0 and g["order"] == ["digests", "digests", "mint", "verify", *holder * n]
                     and g["verify"] == f"OBSERVABILITY_HEAL=1 OBSERVABILITY_REVISION={REV} {SCRIPT} verify"
                     and not g["warnings"] and ("merge-base", "--is-ancestor", PIN_REV, dr.MAIN) in g["git"], repr(g)))
    g = run("--installed", "--revision-only")
    out.append(check("heal: with everything right: --revision-only --installed checks the pin's commit against origin/main",
                     g["rc"] == 0 and g["order"] == ["digests", "digests"] and f"R = {REV}" in g["printed"]
                     and ("merge-base", "--is-ancestor", PIN_REV, dr.MAIN) in g["git"], repr(g)))
    g = run("--installed", lost=True)
    out.append(check("heal: the registry lost the pinned image: mints, starts and verifies, d05's add too; no commit of the pin "
                     "is asked for, and the last line says that it was not read",
                     g["rc"] == 0 and g["order"] == ["digests", "digests", "mint", "verify", *holder * n]
                     and len(g["warnings"]) == 1 and "its provenance cannot be read" in g["warnings"][0]
                     and {a[2] for a in g["git"] if a[0] == "merge-base"} == {REV, dr.TOOL_REV}
                     and f" (observability-{COLLECTOR} pinned, built from a commit not read: the WARNING above)" in g["last"],
                     repr(g)))

    old = f"{repo}:{OTHER_TAG}@{digest('old')}"   # another pin
    states = {
        "not listed by d06": (lambda pin, own: [], "d06 does not list it"),
        "at latest": (lambda pin, own: [f"{repo}:latest {own}"], f"d06 lists observability-{COLLECTOR}:latest"),
        "at another pin": (lambda pin, own: [f"{old} {digest('old')}"],
                           f"d06 lists another pin, observability-{COLLECTOR}:{OTHER_TAG}"),
        "at another pin that is not pulled": (lambda pin, own: [f"{old} -"], "d06 lists another pin, "),
        "at the pin and another one": (lambda pin, own: [f"{pin} {own}", f"{old} {digest('old')}"], "d06 lists another pin, "),
        "at the pin, with no digest": (lambda pin, own: [f"{pin} -"], "d06 has no pulled copy of it"),
        "at the pin, by another digest": (lambda pin, own: [f"{pin} {digest('old')}"],
                                          f"d06 has it by {digest('old')[:19]}, not by the pinned"),
    }
    for name, (listed, needle) in states.items():
        g = run("--installed", listed=listed)
        out.append(check(f"heal: the collector {name}: mints, starts and verifies (OBSERVABILITY_HEAL=1), then d05 for the "
                         "other holders; exit 0",
                         g["rc"] == 0 and g["order"] == ["digests", "digests", "mint", "verify", *holder * (n - 1)]
                         and g["verify"] == f"OBSERVABILITY_HEAL=1 OBSERVABILITY_REVISION={REV} {SCRIPT} verify", repr(g)))
        out.append(check(f"heal: the collector {name}: one WARNING names the case and what it needs",
                         len(g["warnings"]) == 1 and f"WARNING: observability-{COLLECTOR}: {needle}" in g["warnings"][0]
                         and f"pins observability-{COLLECTOR}:{PIN_TAG}" in g["warnings"][0]
                         and "needs a deploy without --installed" in g["warnings"][0], repr(g["warnings"])))
        out.append(check(f"heal: the collector {name}: the add is skipped and says so; the last line too",
                         g["printed"].count(f"  {COLLECTOR}: skipped, because ") == 1
                         and f"observability-{COLLECTOR} not at its pin: the WARNING above" in g["last"], g["printed"]))
        out.append(check(f"heal: the collector {name}: R is the others' (8 images), the pin's commit is not asked for",
                         f"theOrg observability revision {REV} (the provenance of the 8 pulled" in g["printed"]
                         and not any(PIN_REV in a for a in g["git"]), repr((g["git"], g["printed"]))))
        g = run("--installed", "--revision-only", listed=listed)
        out.append(check(f"heal: the collector {name}: --revision-only --installed prints R, exit 0; the pin's commit, which "
                         "d06 does not hold, is not asked for, R and TOOL_REV are",
                         g["rc"] == 0 and g["order"] == ["digests", "digests"] and f"R = {REV}" in g["printed"]
                         and {a[2] for a in g["git"] if a[0] == "merge-base"} == {REV, dr.TOOL_REV}, repr(g)))
        g = run(listed=listed)
        out.append(check(f"heal: the collector {name}: a deploy stops, nothing minted, d05 not asked",
                         g["rc"] == 1 and set(g["order"]) <= {"images", "digests"} and g["last"].startswith("stopped: ")
                         and "nothing minted" in g["last"], repr(g)))

    for args in ((), ("--installed",)):
        mode = " ".join(args) or "a deploy"
        for name, needle, kw in (
                ("a pin whose commit is not on origin/main", f"{PIN_REV[:12]} is not on origin/main", {"off_main": PIN_REV}),
                ("R not on origin/main", f"R {REV[:12]} is not on origin/main", {"off_main": REV}),
                ("another theOrg image of an old tag", "1 not of latest",
                 {"names": ("observability-loki:latest", f"observability-loki:{'d' * 40}")}),
                ("another theOrg image not pulled", "observability-loki:latest",
                 {"names": (StandInRegistry({"loki": [(SOURCE, REV)]}).index["loki"][0], "-")})):
            for state, listed in (("the collector right", None), ("the collector not listed", lambda pin, own: [])):
                if listed and "a pin" in name:
                    continue   # not read then
                g = run(*args, listed=listed, **kw)
                out.append(check(f"heal: {mode}: {name}, {state}: stops, nothing minted",
                                 g["rc"] == 1 and "mint" not in g["order"] and "image-id" not in g["order"]
                                 and (needle in g["last"] or (listed and not args)), repr(g)))

    # One repository, two services: one pinned, its sibling at latest (asyla #1835).
    g = run(sibling=REV)
    out.append(check("shared: a deploy: both references are taken and read",
                     g["rc"] == 0 and not g["warnings"] and g["read"] == {"pin", "sibling"} and "mint" in g["order"], repr(g)))
    g = run("--installed", sibling=REV)
    out.append(check("shared: a heal with the pin and its sibling: no WARNING, both are read, the pin's commit is checked, "
                     "and d05's add is not skipped",
                     g["rc"] == 0 and not g["warnings"] and g["read"] == {"pin", "sibling"}
                     and g["order"] == ["digests", "digests", "mint", "verify", *holder * n]
                     and "the provenance of the 9 pulled" in g["printed"]
                     and ("merge-base", "--is-ancestor", PIN_REV, dr.MAIN) in g["git"], repr(g)))
    cases = {
        "an older tree, which has only the sibling": (lambda pin, own: [], "d06 does not list it, and"),
        "a stale pin instead of the pin": (lambda pin, own: [f"{old} {digest('old')}"],
                                           f"d06 lists another pin, observability-{COLLECTOR}:{OTHER_TAG}, and"),
        "a stale pin beside the pin": (lambda pin, own: [f"{pin} {own}", f"{old} {digest('old')}"],
                                       f"d06 lists another pin, observability-{COLLECTOR}:{OTHER_TAG}, and"),
        "the pin not pulled": (lambda pin, own: [f"{pin} -"], "d06 has no pulled copy of it, and"),
    }
    for name, (listed, needle) in cases.items():
        g = run("--installed", sibling=REV, listed=listed)
        out.append(check(f"shared: a heal with {name}: one WARNING, which does not name the sibling; the sibling stays and is "
                         "read, the pin is not; mints, starts and verifies, the add is skipped for the collector alone",
                         g["rc"] == 0 and len(g["warnings"]) == 1 and needle in g["warnings"][0]
                         and ":latest" not in g["warnings"][0] and g["read"] == {"sibling"}
                         and g["order"] == ["digests", "digests", "mint", "verify", *holder * (n - 1)]
                         and f"  {COLLECTOR}: skipped, " in g["printed"]
                         and "the provenance of the 9 pulled" in g["printed"]
                         and not any(PIN_REV in a for a in g["git"]), repr(g)))
    for name, listed in (("the pin held", None), *((n, c[0]) for n, c in cases.items())):
        for what, needle, kw in (
                ("the sibling built from another commit", "built from different commits", {"sibling": "b" * 40}),
                ("the sibling's provenance naming no commit", "latest: no theOrg revision", {"sibling": "none"}),
                ("the sibling not pulled", f"d06 has no pulled copy of observability-{COLLECTOR}:latest",
                 {"sibling": REV, "sibling_pulled": False})):
            g = run("--installed", listed=listed, **kw)
            out.append(check(f"shared: a heal with {name}, {what}: stops, nothing minted",
                             g["rc"] == 1 and needle in g["last"] and "nothing minted" in g["last"]
                             and "mint" not in g["order"], repr(g)))
    return out


def wanted_cases() -> list[bool]:
    """wanted_images, and the functions that compare with it, on made-up references of one repository."""
    repo = f"{REG}/theorg/observability-{COLLECTOR}"
    latest, d6, d1 = f"{repo}:latest", PIN.split("@")[1], "sha256:" + "1" * 64
    tag2 = "20260201120000"
    pin2 = f"{repo}:{tag2}@{d1}"
    stale = f"{repo}:{OTHER_TAG}@{d1}"
    real = dr.wanted_images(dr.compose_images(dr.HERE / "compose.yml"), "latest")
    out = [
        check("wanted: theOrg's references only, with the tag this repo runs; a pin as written",
              dr.wanted_images({"a": f"{repo}:${{OBSERVABILITY_TAG:?}}", "b": PIN, "c": "prom/x:v1"}, TAG)
              == {f"{repo}:{TAG}", PIN}),
        check("wanted: every reference of this repo's compose.yml is the tag's or a pin, no variable is left",
              len(real) > 5 and not any("$" in r for r in real)
              and all(r.endswith(":latest") or dr.PIN_REF.fullmatch(r) for r in real), repr(real)),
        check("wanted: not held names only the reference compose.yml does not name",
              dr.pin_not_held(PIN, {PIN: [d6], latest: [d1], stale: [d1]}, {PIN, latest})
              == f"lists another pin, observability-{COLLECTOR}:{OTHER_TAG}"),
    ]
    try:
        bh.ssh = lambda target, cmd, **kw: Done(0, f"{PIN} {d6}\n{latest} {d1}\n{pin2} -\n")
        got, printed = quiet(lambda: dr.installed_images(SPEC, "latest", REG, [PIN, pin2], {PIN, pin2, latest}))
        out.append(check("wanted: two pins in one repository, one not pulled: only that one is left out",
                         got == sorted([PIN, latest]) and printed.count("WARNING") == 1
                         and f"pins observability-{COLLECTOR}:{tag2}" in printed, repr((got, printed))))
        bh.ssh = lambda target, cmd, **kw: Done(0, f"{PIN} {d6}\n{latest} {d1}\n{stale} {d1}\n{pin2} {d1}\n")
        got, printed = quiet(lambda: dr.installed_images(SPEC, "latest", REG, [PIN, pin2], {PIN, pin2, latest}))
        out.append(check("wanted: two pins in one repository and a stale one: neither is held, whatever their order",
                         got == [latest] and printed.count("WARNING") == 2
                         and printed.count(f"lists another pin, observability-{COLLECTOR}:{OTHER_TAG}, and") == 2,
                         repr((got, printed))))
        bh.ssh = lambda target, cmd, **kw: Done(0, f"{PIN} {d6}\n{latest} {d1}\n")
        out.append(stops("wanted: stack_revision with --installed never drops a sibling that installed_images did not give it",
                         "lists other theOrg images", lambda: with_pull_env(lambda: dr.stack_revision(
                             SPEC, "latest", REG, [PIN], [PIN], True, {PIN, latest}))))
    finally:
        bh.ssh = _no_contact
    return out


VIKUNJA_TOKEN = "secret/v2/vikunja/alert-tokens/svc-alert-relay-d06"   # outside KV (secrets-vault#46)
LOKI_ACCOUNT = "own/loki-clients/alert-relay"   # asyla's own Loki account (loki_accounts.py)


def service_block(compose: str, name: str) -> list[str]:
    """The stripped, uncommented lines of compose.yml's service NAME (indent 2), up to the next one."""
    lines, inside = [], False
    for ln in compose.splitlines():
        if ln.startswith("  ") and not ln.startswith("   ") and ln.rstrip().endswith(":") \
                and not ln.lstrip().startswith("#"):
            inside = ln.strip() == f"{name}:"
            continue
        if ln and not ln.startswith(" "):
            inside = False
        if inside and ln.strip() and not ln.lstrip().startswith("#"):
            lines.append(ln.strip())
    return lines


def shell_words(sh: str, var: str) -> list[str]:
    """The words of observability.sh's top-level VAR="..." assignment."""
    import re
    m = re.search(rf'^{var}="([^"]*)"$', sh, re.M)
    return m.group(1).split() if m else []


def token_vars(sh: str) -> dict[str, str]:
    """observability.sh token_var's case arms: service -> variable."""
    import re
    body = sh.split("\ntoken_var() {", 1)[1].split("\n}", 1)[0] if "\ntoken_var() {" in sh else ""
    return dict(re.findall(r"^\s*([a-z][a-z-]*)\) echo ([A-Z_]+) ;;$", body, re.M))


def compose_networks(compose: str) -> dict[str, dict]:
    """Every service's networks, as {network: aliases} (lines of indent 6 and 10 under networks:),
    and the top-level networks block as {name: its stripped lines} under the key ''."""
    services: dict[str, dict] = {}
    top: dict[str, list[str]] = {}
    section, svc, inside, net = "", "", False, ""
    for ln in compose.splitlines():
        if not ln.strip() or ln.lstrip().startswith("#"):
            continue
        indent = len(ln) - len(ln.lstrip())
        text = ln.strip()
        if indent == 0:
            section = text.rstrip(":")
            continue
        if section == "services":
            if indent == 2:
                svc, inside = text.rstrip(":"), False
                services[svc] = {}
            elif indent == 4:
                inside = text == "networks:"
            elif inside and indent == 6:
                net = text.lstrip("- ").split(":")[0]
                services[svc][net] = []
            elif inside and indent == 10 and text.startswith("- "):
                services[svc][net].append(text[2:])
        elif section == "networks":
            if indent == 2:
                net = text.rstrip(":")
                top[net] = []
            else:
                top[net].append(text)
    return {**services, "": top}


# The three gateways (asyla #1268: option B, items 3 and 4): component, its registry, its
# observability.sh accounts variable, LOKI_GATEWAY_MODE and LOKI_UPSTREAM. Each signs in by its SPIFFE
# identity (loki-gateway since asyla #1835, the other two since #1848): no wrapped token for any.
GATEWAYS = [
    ("loki-gateway", "loki-clients.toml", "LOKI_GATEWAY_ACCOUNTS", None, "http://loki:3100"),
    ("prometheus-write-gateway", "prometheus-write-clients.toml", "PROMETHEUS_WRITE_GATEWAY_ACCOUNTS",
     "remote-write", "http://prometheus-ingest:9090"),
    ("pushgateway-gateway", "pushgateway-clients.toml", "PUSHGATEWAY_GATEWAY_ACCOUNTS", "pushgateway",
     "http://pushgateway:9091"),
]
# Every service that joins more than observability-net, or not it, with its aliases; every other
# service is on observability-net alone.
WANT_NETS = {
    # Loki on loki-net alone; its gateway and its readers join it (asyla #1937).
    "loki": {"loki-net": []},
    "alert-relay": {"observability-net": [], "loki-net": []},
    "alertmanager": {"observability-net": [], "loki-net": []},
    "loki-gateway": {"observability-net": [], "loki-net": [], "loki-edge": ["loki-gateway-edge"]},
    "prometheus-write-gateway": {"observability-net": [], "ingest": [], "loki-edge": ["prometheus-write-gateway-edge"]},
    "pushgateway-gateway": {"observability-net": [], "push": [], "loki-edge": ["pushgateway-gateway-edge"]},
    "prometheus": {"observability-net": [], "ingest": [], "push": [], "loki-net": []},
    "prometheus-ingest": {"ingest": []},
    "pushgateway": {"push": []},
    # The read-only Docker proxy and its two readers here (asyla #1844).
    "docker-ro-proxy": {"docker-ro": []},
    "vector": {"observability-net": [], "docker-ro": []},
    "docker-state-exporter": {"observability-net": [], "docker-ro": []},
}
# The external networks: compose key, Docker name, who joins it.
WANT_EXTERNAL = {
    # Historical name (loki-gateway's alone in items 1-2): it carries all three gateways' hops.
    "loki-edge": ("observability-loki-edge", ["loki-gateway", "prometheus-write-gateway", "pushgateway-gateway"]),
    "ingest": ("observability-ingest", ["prometheus", "prometheus-ingest", "prometheus-write-gateway"]),
    "push": ("observability-push", ["prometheus", "pushgateway", "pushgateway-gateway"]),
    # Loki takes a push with no account from anything here (asyla #1937).
    "loki-net": ("observability-loki", ["alert-relay", "alertmanager", "loki", "loki-gateway", "prometheus"]),
    # communications' Vector joins it too, from its own compose.yml (asyla #1844).
    "docker-ro": ("docker-ro", ["docker-ro-proxy", "docker-state-exporter", "vector"]),
}


def gateways_cases() -> list[bool]:
    """The three gateways: each registry matches its accounts literal, its compose block and, for one that is not
    a holder (none since asyla #1848), its IDENTITIES line; the networks, who joins each, internal and external; the ingest Prometheus, its
    federation and the remote-write gateway's healthcheck; the pushgateway with no port; no gateway
    on a replica; restart's network check."""
    import re
    import tomllib
    compose = (dr.HERE / "compose.yml").read_text()
    sh = (dr.HERE / "observability.sh").read_text()
    ids = {c: (e, rs) for c, e, rs in dr.IDENTITIES}
    nets = compose_networks(compose)
    top = nets[""]
    services = {s: n for s, n in nets.items() if s}
    readers, replica, tvars = shell_words(sh, "VAULT_READERS"), shell_words(sh, "REPLICA_SERVICES"), token_vars(sh)
    app = [a for a in bh.load_spec("d06").get("app", []) if a.get("name") == "observability"]
    out = []
    for comp, toml, var, mode, upstream in GATEWAYS:
        clients = tomllib.loads((dr.HERE / toml).read_text())["clients"]
        names = list(clients)
        stem = toml.removesuffix(".toml")
        env, records = ids.get(comp, ("", []))
        spiffe = comp in HOLDERS
        sign_in = "OPENBAO_IDENTITY: spiffe" if spiffe else f"OPENBAO_WRAPPED_TOKEN: ${{{env}:-}}"
        m = re.search(rf'^{var}="([^"]*)"$', sh, re.M)
        block = service_block(compose, comp)
        out += [
            check(f"gateways {comp}: a holder, so no IDENTITIES line and no token variable", comp not in ids and comp not in tvars,
                  repr((ids.get(comp), tvars))) if spiffe else
            check(f"gateways {comp}: IDENTITIES records are every account of {toml}, under own/{stem}/, in its order",
                  env == tvars.get(comp) and env.endswith("_OPENBAO_WRAPPED_TOKEN")
                  and records == [f"own/{stem}/{n}" for n in names] and names == sorted(names) and bool(names),
                  repr((env, records))),
            check(f"gateways {comp}: observability.sh {var} = {toml}'s name:scope, in name order",
                  bool(m) and m.group(1) == ",".join(f"{n}:{clients[n]['scope'][0]}" for n in names),
                  repr(m.group(1) if m else None)),
            check(f"gateways {comp}: compose passes {var} as its LOKI_GATEWAY_ACCOUNTS, its own sign-in and prefix, "
                  "TLS off, its mode and upstream, read_only, cap_drop ALL, no ports",
                  f"LOKI_GATEWAY_ACCOUNTS: ${{{var}:?}}" in block
                  and [ln for ln in block if ln.startswith(("OPENBAO_IDENTITY:", "OPENBAO_WRAPPED_TOKEN:"))] == [sign_in]
                  and f'LOKI_CLIENTS_KV_PREFIX: "secret/hubs/asyla/own/{stem}"' in block
                  and 'LOKI_GATEWAY_TLS: "off"' in block and f'LOKI_UPSTREAM: "{upstream}"' in block
                  and (f'LOKI_GATEWAY_MODE: "{mode}"' in block if mode else not any("LOKI_GATEWAY_MODE" in ln for ln in block))
                  and "read_only: true" in block and "- ALL" in block
                  and not any(ln.startswith(("ports:", "extra_hosts:")) for ln in block), repr(block)),
            check(f"gateways {comp}: {'a holder' if spiffe else 'a vault reader'}, not a replica service (it reads "
                  "production's OpenBao)", (comp in readers) != spiffe and (comp in shell_words(sh, "SPIFFE_HOLDERS")) == spiffe
                  and comp not in replica, repr((readers, replica))),
        ]
    prefixes = [f"own/{t.removesuffix('.toml')}/" for _, t, *_ in GATEWAYS]
    out.append(check("gateways: no two gateways share a record prefix, and none is minted a token for another's",
                     len(set(prefixes)) == len(GATEWAYS)
                     and all(sum(r.startswith(p) for p in prefixes) == 1 and r.startswith(prefixes[i])
                             for i, (c, *_) in enumerate(GATEWAYS) if c not in HOLDERS for r in ids[c][1]), repr(prefixes)))

    # Networks: who joins each, internal and external, the aliases.
    out.append(check("networks: each service's networks and aliases are as named; every other is on "
                     "observability-net alone",
                     all(services.get(s) == n for s, n in WANT_NETS.items())
                     and all(n == {"observability-net": []} for s, n in services.items() if s not in WANT_NETS),
                     repr({s: n for s, n in services.items() if n != {"observability-net": []}})))
    out.append(check("networks: observability-net is the stack's own bridge; the others are external",
                     sorted(top) == sorted(["observability-net", *WANT_EXTERNAL])
                     and top["observability-net"] == ["driver: bridge"], repr(top)))
    for key, (name, joiners) in WANT_EXTERNAL.items():
        out.append(check(f"networks: {key} is the external {name} (no driver or internal in compose), "
                         f"joined by {', '.join(joiners)} only",
                         sorted(top.get(key, [])) == sorted([f"name: {name}", "external: true"])
                         and sorted(s for s, n in services.items() if key in n) == joiners,
                         repr((top.get(key), sorted(s for s, n in services.items() if key in n)))))
    live = [ln for ln in compose.splitlines() if not ln.lstrip().startswith("#")]
    aliases = [a for n in services.values() for al in n.values() for a in al]
    out.append(check("networks: three aliases, each on edge alone and in one place",
                     sorted(aliases) == sorted(f"{c}-edge" for c, *_ in GATEWAYS)
                     and all(sum(f"{c}-edge" in ln for ln in live) == 1 for c, *_ in GATEWAYS)
                     and all(not al for s, n in services.items() for k, al in n.items() if k != "loki-edge"),
                     repr(aliases)))
    nw = shell_words(sh, "NETWORKS")
    fn = shell_function(sh, "ensure_networks")
    up_fn = shell_function(sh, "do_up")
    up_body = [ln.strip() for ln in up_fn.splitlines()[1:] if ln.strip() and not ln.strip().startswith(("local ", "#"))]
    restart_arm = sh.split("\n    restart)", 1)[1].split(";;", 1)[0] if "\n    restart)" in sh else ""
    out += [
        check("networks: observability.sh NETWORKS are compose.yml's external names",
              sorted(nw) == sorted(n for n, _ in WANT_EXTERNAL.values()), repr(nw)),
        check("networks: ensure_networks makes each missing one --internal and refuses one that is not internal",
              'for net in $NETWORKS; do' in fn and 'docker network inspect "$net" >/dev/null' in fn
              and 'docker network create --internal --driver bridge "$net"' in fn
              and "docker network inspect -f '{{.Internal}}' \"$net\"" in fn
              and '[ "$got" = "true" ] || die "network $net exists but is not internal' in fn, fn),
        check("networks: do_up calls ensure_networks before anything else, so before every up "
              "(restart's too), replica or not, token or not",
              bool(up_body) and up_body[0] == "ensure_networks"
              and up_fn.count("run_compose up ") == 2 and sh.count("run_compose up ") == 2
              and [f.count('docker compose -f "$COMPOSE_FILE" --project-directory "$SCRIPT_DIR" ')
                   for f in (sh, shell_function(sh, "run_compose"), shell_function(sh, "start_holders"))] == [2, 1, 1]
              and up_fn.count("\n  start_holders\n") == 1 and sh.count("\n  start_holders\n") == 1
              and "&& do_up" in restart_arm, repr(up_body[:3])),
        check("networks: restart calls ensure_networks before it takes the stack down",
              "images_ready && holder_images_ready && ensure_networks && run_compose down --remove-orphans && do_up" in restart_arm,
              repr(restart_arm[-200:])),
        check("networks: no ensure_edge_network is left, and the edge network is not renamed",
              "ensure_edge_network" not in sh + compose and "observability-edge" not in sh + compose),
        check("networks: nothing in observability.sh removes a network (down leaves them)",
              "network rm" not in "\n".join(ln for ln in sh.splitlines() if "die " not in ln)
              and "down --remove-orphans -v" not in sh),
    ]
    # asyla #1937: Loki takes a push with no account, so only what must reach it is on loki-net. Every
    # service whose settings name loki:3100 joins it, and so do Prometheus (its loki job scrapes
    # loki:3100/metrics) and Alertmanager (Loki's ruler posts to alertmanager:9093); no script asks
    # Loki by name (3100, 9096 or http://loki) from a container, since vector-1 and the rest of
    # observability-net no longer reach it.
    ro = (dr.HERE / "docker_ro_check.sh").read_text()
    callers = sorted(svc for svc in services if any("loki:3100" in ln for ln in service_block(compose, svc)))
    script_code = "\n".join(ln for ln in "\n".join([sh, ro]).splitlines() if not ln.lstrip().startswith("#"))
    inside_loki = 'docker exec loki-1 wget -q -O- "http://127.0.0.1:3100/loki/api/v1/query?query=$q"'
    out += [
        check("networks: loki is on loki-net alone, not on observability-net",
              services.get("loki") == {"loki-net": []}, repr(services.get("loki"))),
        check("networks: every service whose settings name loki:3100 is on loki-net, with Prometheus and Alertmanager",
              callers == ["alert-relay", "loki-gateway"]
              and all("loki-net" in services[c] for c in [*callers, "prometheus", "alertmanager"]), repr(callers)),
        check("networks: no script asks Loki by name (loki:3100, loki:9096, http://loki) from a container; "
              "vector_lines and loki_lines query inside loki-1 at 127.0.0.1:3100",
              not re.search(r"\bloki:(3100|9096)\b", script_code)
              and "http://loki/" not in script_code and 'http://loki"' not in script_code
              and inside_loki in shell_function(sh, "vector_lines")
              and inside_loki in shell_function(ro, "loki_lines")),
    ]

    # The ingest Prometheus (theOrg compose.ingest.yml at 04f31709), its federation and the gateway in
    # front of it; the pushgateway with no port.
    receivers = sorted(s for s in services if any("--web.enable-remote-write-receiver" in ln
                                                   for ln in service_block(compose, s)))
    profiled = {s: [ln for ln in service_block(compose, s) if ln.startswith("profiles:")] for s in services}
    pwg = service_block(compose, "prometheus-write-gateway")
    ing = service_block(compose, "prometheus-ingest")
    prom = service_block(compose, "prometheus")
    gw_fn = shell_function(sh, "check_gateway")
    stack_jobs = sh.split('STACK_JOBS="', 1)[1].split('"', 1)[0].split()
    verify_fn = shell_function(sh, "do_verify")
    out += [
        check("ingest: only prometheus-ingest (and prometheus-trends, emporia-collector's, on "
              "observability-net) has the remote-write receiver flag; prometheus has none",
              receivers == ["prometheus-ingest", "prometheus-trends"]
              and not any("remote-write-receiver" in ln for ln in prom),
              repr(receivers)),
        check("ingest: no service has a profile (prometheus-ingest starts with the stack)",
              not any(profiled.values()), repr(profiled)),
        check("ingest: observability.sh never enables a profile (no --profile, no COMPOSE_PROFILES)",
              "--profile" not in sh and "COMPOSE_PROFILES" not in sh),
        check("ingest: prometheus-ingest is the operations image in ingest mode (PROMETHEUS_MODE=ingest, "
              "ingest.yml, the receiver, 1d/2GB), on observability-ingest only, data under OBSERVABILITY_ROOT",
              "image: gitea.asyla.org/theorg/observability-prometheus:${OBSERVABILITY_TAG:?}" in ing
              and "PROMETHEUS_MODE: ingest" in ing
              and "- --config.file=/etc/prometheus/ingest.yml" in ing
              and "- --web.enable-remote-write-receiver" in ing
              and "- --storage.tsdb.retention.time=${INGEST_RETENTION_TIME:-1d}" in ing
              and "- --storage.tsdb.retention.size=${INGEST_RETENTION_SIZE:-2GB}" in ing
              and services.get("prometheus-ingest") == {"ingest": []}
              and any(ln.startswith("test:") and "/-/healthy" in ln for ln in ing)
              and not any(ln.startswith("ports:") for ln in ing), repr(ing)),
        check("ingest: prometheus federates prometheus-ingest (FEDERATE_INGEST=true, THEORG_SCRAPE=false, "
              "FEDERATE_INGEST_HOST/_PORT)",
              'FEDERATE_INGEST: "true"' in prom and 'THEORG_SCRAPE: "false"' in prom
              and 'FEDERATE_INGEST_HOST: "prometheus-ingest"' in prom
              and 'FEDERATE_INGEST_PORT: "9090"' in prom, repr(prom)),
        # theOrg's entrypoint at 04f31709 exits 2 with MONITOR_THEORG and FEDERATE_INGEST on unless
        # THEORG_SCRAPE is false; COMMUNICATIONS_REMOTE=true is communications-placement d06.
        check("ingest: prometheus runs theOrg's rules (MONITOR_THEORG=true, once, beside "
              "THEORG_SCRAPE=false) with communications' remote set (COMMUNICATIONS_REMOTE=true)",
              [ln for ln in prom if ln.startswith("MONITOR_THEORG:")] == ['MONITOR_THEORG: "true"']
              and [ln for ln in prom if ln.startswith("THEORG_SCRAPE:")] == ['THEORG_SCRAPE: "false"']
              and [ln for ln in prom if ln.startswith("COMMUNICATIONS_REMOTE:")]
              == ['COMMUNICATIONS_REMOTE: "true"'], repr(prom)),
        check("ingest: prometheus-write-gateway has loki-gateway's healthcheck and depends_on "
              "prometheus-ingest healthy",
              'test: ["CMD", "/loki-gateway", "healthcheck"]' in pwg and "disable: true" not in pwg
              and pwg[pwg.index("depends_on:") + 1:pwg.index("depends_on:") + 3]
              == ["prometheus-ingest:", "condition: service_healthy"] if "depends_on:" in pwg else False,
              repr(pwg)),
        check("ingest: check_gateway wants prometheus-write-gateway's /ready 200 (no 502 left)",
              "check_one_gateway prometheus-write-gateway 200 POST /api/v1/write" in gw_fn
              and "502" not in gw_fn and "ready=" not in gw_fn, gw_fn),
        check("ingest: STACK_JOBS has ingest-federate, whose target is prometheus-ingest",
              "ingest-federate:prometheus-ingest" in stack_jobs, repr(stack_jobs)),
        check("ingest: verify proves prometheus-1 reaches prometheus-ingest by the federate target, "
              "not a busybox wget (its lookup fails on the internal network)",
              "prometheus-ingest:9090/-/healthy" not in verify_fn, verify_fn[:200]),
        check("push: the pushgateway has no ports",
              bool(service_block(compose, "pushgateway"))
              and not any(ln.startswith("ports:") for ln in service_block(compose, "pushgateway")),
              repr(service_block(compose, "pushgateway"))),
        check("push: STACK_JOBS keeps the pushgateway job (prometheus scrapes it on push)",
              "pushgateway:pushgateway" in sh.split('STACK_JOBS="', 1)[1].split('"', 1)[0]),
        check("verify: each gateway's anonymous route: loki a query, remote-write a POST, the pushgateway a PUT",
              "check_one_gateway loki-gateway 200 GET /loki/api/v1/labels" in sh
              and "check_one_gateway prometheus-write-gateway 200 POST /api/v1/write" in sh
              and "check_one_gateway pushgateway-gateway 200 PUT /metrics/job/verify" in sh),
        check("replica: no gateway on a replica; prometheus, prometheus-ingest (ingest-federate reads it) "
              "and the pushgateway are",
              not {c for c, *_ in GATEWAYS} & set(replica)
              and {"prometheus", "prometheus-ingest", "pushgateway"} <= set(replica), repr(replica)),
        check("tokens: token_var, IDENTITIES and d06/host.toml start_env_optional name the same variables",
              tvars == {c: e for c, e, _ in dr.IDENTITIES}
              and len(app) == 1 and sorted(tvars.values()) == sorted(app[0].get("start_env_optional", []))
              and sorted(tvars) == sorted(readers), repr((tvars, app[:1]))),
    ]
    return out


def gateway_cases() -> list[bool]:
    """loki-gateway (option B, asyla #1268): LOKI_GATEWAY_ACCOUNTS, which compose.yml gives it, is every
    account of loki-clients.toml; it signs in by its SPIFFE identity, so no token variable of its own is
    left anywhere (asyla #1835); compose.yml runs it plain HTTP with no port and asyla's
    prefix, reached by Caddy only on edge; the operations prometheus has no remote-write receiver."""
    import re
    import tomllib
    clients = tomllib.loads((dr.HERE / "loki-clients.toml").read_text())["clients"]
    names = list(clients)
    app = [a for a in bh.load_spec("d06").get("app", []) if a.get("name") == "observability"]
    compose = (dr.HERE / "compose.yml").read_text()
    gw = service_block(compose, "loki-gateway")
    prom = service_block(compose, "prometheus")
    sh = (dr.HERE / "observability.sh").read_text()
    readers, replica, tvars = shell_words(sh, "VAULT_READERS"), shell_words(sh, "REPLICA_SERVICES"), token_vars(sh)
    accounts = re.findall(r'^LOKI_GATEWAY_ACCOUNTS="([^"]*)"$', sh, re.M)
    own_token = "LOKI_GATEWAY_OPENBAO_WRAPPED_TOKEN"
    return [
        check("gateway: loki-gateway is a holder, no vault reader, and not a replica service (it reads production's OpenBao)",
              "loki-gateway" in shell_words(sh, "SPIFFE_HOLDERS") and "loki-gateway" not in readers
              and "loki-gateway" not in replica and bool(replica), repr((readers, replica))),
        check("gateway: token_var maps exactly the VAULT_READERS services (none since asyla #1849)",
              sorted(tvars) == sorted(readers), repr((tvars, readers))),
        check("gateway: token_var's variables are IDENTITIES' env names, service by service",
              tvars == {c: e for c, e, _ in dr.IDENTITIES}, repr((tvars, dr.IDENTITIES))),
        check("gateway: token_var's variables are d06/host.toml observability start_env_optional",
              len(app) == 1 and sorted(tvars.values()) == sorted(app[0].get("start_env_optional", [])),
              repr((tvars, app[:1]))),
        check("gateway: compose.yml prometheus has no remote-write receiver flag",
              bool(prom) and not any("remote-write" in ln for ln in prom), repr(prom)),
        check("gateway: loki-clients.toml has the 16 accounts, in name order",
              len(names) == 16 and names == sorted(names), repr(names)),
        check("gateway: LOKI_GATEWAY_ACCOUNTS is written once, every account of loki-clients.toml with its one scope "
              "(one it lacks is refused; one whose record the vault lacks stops the gateway)",
              accounts == [",".join(f"{n}:{clients[n]['scope'][0]}" for n in names)]
              and all(len(c["scope"]) == 1 for c in clients.values()), repr(accounts)),
        check("gateway: deploy_role.loki_client_names reads the same names",
              dr.loki_client_names(dr.HERE / "loki-clients.toml") == names),
        check("gateway: no wrapped token of its own in compose.yml, observability.sh, IDENTITIES or d06/host.toml",
              own_token not in compose and own_token not in sh and own_token not in repr(dr.IDENTITIES)
              and len(app) == 1 and own_token not in app[0].get("start_env_optional", []), repr(app[:1])),
        check("gateway: compose.yml runs it with TLS off, asyla's prefix, its SPIFFE role and accounts, no ports",
              bool(gw) and 'LOKI_GATEWAY_TLS: "off"' in gw
              and 'LOKI_CLIENTS_KV_PREFIX: "secret/hubs/asyla/own/loki-clients"' in gw
              and "OPENBAO_SPIFFE_ROLE: spiffe-observability-loki-gateway" in gw
              and "LOKI_GATEWAY_ACCOUNTS: ${LOKI_GATEWAY_ACCOUNTS:?}" in gw
              and 'LOKI_UPSTREAM: "http://loki:3100"' in gw
              and not any(ln.startswith(("ports:", "extra_hosts:")) or "loki-ca" in ln or "STEP" in ln
                          for ln in gw), repr(gw)),
    ]


def relay_records_cases() -> list[bool]:
    """alert-relay reads, with its SPIFFE login (asyla #1849; no IDENTITIES line), its SMTP login, the
    Watchdog's ping URL, the Vikunja token (by its full path, outside the hub's KV), the delivery
    check's ping URL and its Loki query account (a path under the hub's own/), each named in
    compose.yml (the Vikunja token, the delivery ping URL and the Loki account by their own settings;
    the Loki account by its field password, the rest by value); the relay queries Loki at loki:3100;
    no Gitea setting is left; alerts go to Vikunja project 170 (ALERT_PROJECTS); and the watchdog
    piece is on."""
    records = ["smtp-relay-username", "smtp-relay-password", "observability-watchdog-ping-url",
               VIKUNJA_TOKEN, "observability-delivery-ping-url", LOKI_ACCOUNT]
    compose = (dr.HERE / "compose.yml").read_text()
    live = [ln.strip() for ln in compose.splitlines() if not ln.lstrip().startswith("#")]
    sh = (dr.HERE / "observability.sh").read_text()
    field = {LOKI_ACCOUNT: "password"}
    return [
        check("relay: no wrapped token is minted for it (a holder, not in IDENTITIES)",
              "alert-relay" not in {c for c, _, _ in dr.IDENTITIES} and "alert-relay" in dict(dr.HOLDERS)),
        check("relay: compose.yml names each of its records (a secret/ one by its own path) with its field",
              all(any(ln.startswith("ALERT_RELAY_") and f'"{dr.kv_path(r)}#{field.get(r, "value")}"' in ln
                      for ln in live)
                  for r in records)
              and all(dr.kv_path(r) == (r if r.startswith("secret/") else f"secret/hubs/asyla/{r}")
                      for r in records)),
        check("relay: compose.yml gives the Vikunja token and the delivery ping URL their settings",
              f'ALERT_RELAY_VIKUNJA_KV: "{VIKUNJA_TOKEN}#value"' in live
              and 'ALERT_RELAY_DELIVERY_PING_KV: "secret/hubs/asyla/observability-delivery-ping-url#value"'
              in live),
        check("relay: compose.yml gives the Loki account its setting (field password) and queries loki:3100",
              'ALERT_RELAY_LOKI_KV: "secret/hubs/asyla/own/loki-clients/alert-relay#password"' in live
              and 'LOKI_QUERY_URL: "http://loki:3100"' in live
              and sum(ln.startswith("LOKI_QUERY_URL:") for ln in live) == 1
              and not any(ln.startswith("LOKI_QUERY_USER:") for ln in live)),
        check("relay: verify wants loki_password held (check_tokened)",
              'names="delivery_ping_url loki_password vikunja_token"' in sh),
        check("relay: compose.yml has no Gitea setting left (forge token, URL, alert repo, repos)",
              not any(ln.startswith(k) for ln in live
                      for k in ("ALERT_RELAY_FORGE_KV", "GITEA_ALERT_REPO", "GITEA_URL", "ALERT_REPOS"))),
        check("relay: alerts go to Vikunja project 170 by default, theOrg's to 169 (compose.yml takes "
              "ALERT_PROJECTS from observability.sh; asyla first, so the default)",
              "ALERT_PROJECTS: ${ALERT_PROJECTS:?}" in live and '\nALERT_PROJECTS="asyla=170 theOrg=169"\n' in sh),
        check("relay: the watchdog piece is on in observability.sh",
              '\nALERT_WATCHDOG_PING="on"\n' in sh),
    ]


def shell_function(sh: str, name: str) -> str:
    """observability.sh's top-level function NAME, from `NAME() {` to its closing `}` line."""
    import re
    m = re.search(rf"^{name}\(\) \{{\n.*?^\}}$", sh, re.M | re.S)
    if not m:
        raise AssertionError(f"observability.sh has no function {name}")
    return m.group(0)


# do_alert_test's contacts, stubbed: docker records its arguments one per line (amtool's labels
# among them) and answers nothing; the relay's log names task 42 in project $STUB_PID; relay_logql
# reads 0 lines, then 1. date -d is GNU only, so it answers a fixed time.
ALERT_TEST_STUBS = r'''
SERVING_HOST=d06
is_replica() { return 1; }
service_state() { echo "running (healthy)"; }
info() { echo "[INFO] $*"; }
sleep() { :; }
date() { case "$*" in *-d*) echo 2026-11-22T00:00:00Z ;; *) command date "$@" ;; esac; }
docker() { printf '%s\n' "$@" >> "$STUB/docker"; }
alert_test_fingerprint() { echo abc123; }
relay_logql() {
  if [ -e "$STUB/logql" ]; then echo "lines=1 empty=0 error=0 unconfigured=0"
  else echo seen > "$STUB/logql"; echo "lines=0 empty=0 error=0 unconfigured=0"; fi
}
wait_relay_task() { if [ "$3" = opened ]; then echo "42 $STUB_PID"; fi; return 0; }
'''


def alert_test_cases() -> list[bool]:
    """alert-test, run offline: observability.sh's own default_project_id, alert_test_project and
    do_alert_test in a local bash with every contact stubbed. Unset ALERT_TEST_PROJECT is the
    default (170) with no alert_repo label; theOrg sets alert_repo="theOrg/observability" and
    wants 169; a name not in ALERT_PROJECTS is refused before any contact."""
    import re
    sh = (dr.HERE / "observability.sh").read_text()
    projects = re.search(r'^ALERT_PROJECTS="[^"]*"$', sh, re.M).group(0)
    funcs = "\n".join(shell_function(sh, n) for n in ("default_project_id", "alert_test_project", "do_alert_test"))

    def run(call: str, project: str | None, pid: str = "") -> tuple[int, str, str, list[str]]:
        with tempfile.TemporaryDirectory() as stub:
            env = {"PATH": os.environ["PATH"], "STUB": stub, "STUB_PID": pid}
            if project is not None:
                env["ALERT_TEST_PROJECT"] = project
            p = REAL_RUN(["bash", "-c", f"set -euo pipefail\n{projects}\n{funcs}\n{ALERT_TEST_STUBS}\n{call}"],
                         env=env, capture_output=True, text=True, timeout=60)
            calls = Path(stub, "docker").read_text().splitlines() if Path(stub, "docker").exists() else []
        return p.returncode, p.stdout, p.stderr, calls

    out = []
    rc, so, se, _ = run("default_project_id", None)
    out.append(check("alert-test: default_project_id is 170 (asyla, the first ALERT_PROJECTS entry)",
                     rc == 0 and so == "170\n", f"rc={rc} out={so!r} err={se!r}"))
    rc, so, se, calls = run("do_alert_test", None, "170")
    out.append(check("alert-test: unset ALERT_TEST_PROJECT wants the default 170, no alert_repo label",
                     rc == 0 and "alertname=AsylaAlertRelayTest" in calls
                     and not any(c.startswith("alert_repo=") for c in calls)
                     and "alert-test OK: task 42 in Vikunja project 170" in so, f"rc={rc} err={se!r}"))
    rc, so, se, calls = run("do_alert_test", "theOrg", "169")
    out.append(check('alert-test: ALERT_TEST_PROJECT=theOrg sets alert_repo="theOrg/observability" and wants 169',
                     rc == 0 and 'alert_repo="theOrg/observability"' in calls
                     and "alert-test OK: task 42 in Vikunja project 169" in so, f"rc={rc} err={se!r}"))
    rc, so, se, calls = run("do_alert_test", "theorg", "169")
    out.append(check("alert-test: the name matches case-insensitively; the label takes ALERT_PROJECTS' spelling",
                     rc == 0 and 'alert_repo="theOrg/observability"' in calls, f"rc={rc} err={se!r}"))
    rc, so, se, calls = run("do_alert_test", "theOrg", "170")
    out.append(check("alert-test: theOrg's task in the default 170 fails (it wants 169)",
                     rc == 1 and "task 42 is in project 170, not project 169 (theOrg, ALERT_TEST_PROJECT)" in se,
                     f"rc={rc} err={se!r}"))
    rc, so, se, calls = run("do_alert_test", "nope", "170")
    out.append(check("alert-test: a name not in ALERT_PROJECTS is refused, naming the entries, before any contact",
                     rc == 1 and "ALERT_TEST_PROJECT 'nope' is not in ALERT_PROJECTS (asyla=170 theOrg=169)" in se
                     and calls == [], f"rc={rc} err={se!r} calls={calls}"))
    return out


def vector_logs_cases() -> list[bool]:
    """verify's Vector check, run offline: observability.sh's own vector_lines and check_vector_logs
    in a local bash, docker a stand-in that keeps the URL loki-1's wget asks and answers 3 lines (inside
    loki-1 since asyla #1937: vector-1 is not on loki-net).
    The query's window starts at vector-1's start (asyla #1844): a vector-1 started 42.5 s ago is
    asked for about 41 s, not the old fixed 10 minutes; with no start time it is 10 minutes, said so."""
    import re
    import time
    import urllib.parse
    sh = (dr.HERE / "observability.sh").read_text()
    funcs = "\n".join([*re.findall(r"^SPIFFE_HOLDERS=.*$", sh, re.M), *(shell_function(sh, n) for n in (
        "vector_lines", "check_vector_logs", "is_heal", "is_holder", "service_failed"))])
    stubs = r'''
VERIFY_WAIT_S="${WAIT:-0}"
info() { echo "[INFO] $*"; }
warn() { echo "[WARN] $*" >&2; }
sleep() { echo sleep >> "$STUB/sleeps"; command sleep 0.2; }
started_at() { [ "$1" = vector-1 ] && [ -n "${SINCE:-}" ] && echo "$SINCE"; }
docker() { printf '%s\n' "$*" >> "$STUB/docker"; echo "{\"data\":{\"result\":[{\"value\":[0,\"${STUB_LINES:-3}\"]}]}}"; }
'''

    def run(since: str, **env: str) -> tuple[int, str, list[str]]:
        with tempfile.TemporaryDirectory() as stub:
            p = REAL_RUN(["bash", "-c", f"set -euo pipefail\n{funcs}\n{stubs}\ncheck_vector_logs"],
                         env={"PATH": os.environ["PATH"], "STUB": stub, "SINCE": since, **env},
                         capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
            calls = Path(stub, "docker").read_text().splitlines() if Path(stub, "docker").exists() else []
        return p.returncode, p.stdout + p.stderr, [urllib.parse.unquote(c) for c in calls]

    out = []
    rc, so, calls = run("%.3f" % (time.time() - 42.5))
    got = [int(m) for c in calls for m in re.findall(r'\{forwarder="vector-observability"\}\[(\d+)s\]', c)]
    out.append(check("vector check: the query window follows vector-1's start (about 41 s, not 10 minutes), asked inside loki-1",
                     rc == 0 and len(got) == 1 and 39 <= got[0] <= 43
                     and calls[0].startswith("exec loki-1 wget -q -O- http://127.0.0.1:3100/loki/api/v1/query?query=")
                     and f"3 lines in Loki from this stack's containers in the {got[0]} s since vector-1 started" in so,
                     repr((rc, so, calls))))
    rc, so, calls = run("%.3f" % (time.time() - 30 * 86400))
    out.append(check("vector check: a vector-1 that started 30 days ago is asked for 10 minutes, not 30 days",
                     rc == 0 and len(calls) == 1 and "[600s]" in calls[0]
                     and "in the last 10 minutes (vector-1 started before them)" in so, repr((rc, so, calls))))
    rc, so, calls = run("")
    out.append(check("vector check: with no start time for vector-1 the window is the last 10 minutes, and it says so",
                     rc == 0 and any("[600s]" in c for c in calls)
                     and "in the last 10 minutes (no start time for vector-1" in so, repr((rc, so, calls))))
    # No line: verify waits VERIFY_WAIT_S and fails; a heal reads once and only warns (vector is a holder, asyla #1935).
    since = "%.3f" % (time.time() - 42.5)
    # WAIT=2 (whole seconds): a second reading always comes before the deadline, whatever the start's fraction.
    rc, so, calls = run(since, STUB_LINES="0", WAIT="2")
    out.append(check("vector check: no line from vector-1 fails after waiting, an [ERROR] for vector",
                     rc == 1 and len(calls) > 1 and "[ERROR] vector: Loki holds '0' lines" in so, repr((rc, so, calls))))
    rc, so, calls = run(since, STUB_LINES="0", WAIT="1", OBSERVABILITY_HEAL="1")
    out.append(check("vector check: no line in a heal is one reading and a [WARN], exit 0",
                     rc == 0 and len(calls) == 1 and "[WARN] vector: Loki holds '0' lines" in so
                     and "(a heal does not fail for it)" in so, repr((rc, so, calls))))
    return out


def vector_sink_cases() -> list[bool]:
    """verify's checks of vector-1's sign-in and loki sink (asyla #1935), run offline: observability.sh's own
    check_vector_signin, vector_sink_state and check_vector_sink in a local bash, docker a stand-in that
    answers vector-1's start time, its log and its metrics on :9598 (a sample as Vector 0.56 prints it)."""
    import re
    sh = (dr.HERE / "observability.sh").read_text()
    funcs = "\n".join([*re.findall(r"^(?:SPIFFE_HOLDERS|VECTOR_SPIFFE_DIE|VECTOR_REFUSAL|VECTOR_NEEDS)=.*$", sh, re.M),
                       *(shell_function(sh, n) for n in ("check_vector_signin", "vector_bad_line", "vector_sink_state",
                                                         "check_vector_sink", "service_state", "is_heal", "is_holder",
                                                         "service_failed"))])
    stubs = r'''
VECTOR_SINK_WAIT_S="${WAIT:-0}"
VECTOR_SIGNIN_WAIT_S="${SIGNIN_WAIT:-0}"
info() { echo "[INFO] $*"; }
warn() { echo "[WARN] $*" >&2; }
sleep() { echo sleep >> "$STUB/sleeps"; command sleep 0.2; }
docker() {
  printf '%s\n' "$*" >> "$STUB/docker"
  case "$1" in
    inspect)
      case "$*" in
        *State.Status*) [ "${STATE-running healthy}" != missing ] || return 1; echo "${STATE-running healthy}" ;;
        *) [ -n "${STARTED:-}" ] || return 1; echo "$STARTED" ;;
      esac ;;
    logs) printf '%s\n' "${LOGS:-}" ;;
    exec) [ -n "${METRICS+x}" ] || return 1; printf '%s\n' "$METRICS" ;;
    *) return 1 ;;
  esac
}
'''
    started = "2026-12-06T10:00:00.123456789Z"

    def run(fn: str, **env: str) -> tuple[int, str, list[str], int]:
        with tempfile.TemporaryDirectory() as stub:
            p = REAL_RUN(["bash", "-c", f"set -euo pipefail\n{funcs}\n{stubs}\n{fn}"],
                         env={"PATH": os.environ["PATH"], "STUB": stub, **env},
                         capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
            calls = Path(stub, "docker").read_text().splitlines() if Path(stub, "docker").exists() else []
            sleeps = len(Path(stub, "sleeps").read_text().splitlines()) if Path(stub, "sleeps").exists() else 0
        return p.returncode, p.stdout + p.stderr, calls, sleeps

    out = []
    # The sign-in: the die and refusal lines of the log since vector-1's start.
    ok_log = "vector-entrypoint: the Docker API at tcp://docker-ro-proxy-1:2375/v1.43/containers/json answers, starting Vector"
    die = "vector-spiffe: no JWT-SVID from the SPIRE agent at /run/spire/agent/public/api.sock (agent down, or no entry)"
    refusal = "vector-entrypoint: LOKI_TLS=system needs LOKI_ADDRESS (the gateway's host:port)"
    # theOrg observability 5d0d4422, vector-entrypoint.sh (asyla #2463).
    pw_refusal = ("vector-entrypoint: LOKI_PUSH_PASSWORD holds a \", a \\ or a control character, which Vector's TOML config "
                  "cannot hold; give the account a URL-safe password (secrets.token_urlsafe)")
    waiting = "vector-entrypoint: waiting for the Docker API at http://docker-ro-proxy-1:2375/v1.43/containers/json to answer"
    rc, so, calls, _ = run("check_vector_signin", STARTED=started, LOGS=f"{waiting}\n{ok_log}")
    out.append(check("vector sign-in: running and healthy with no die or refusal line since the start passes; only its "
                     "state, the start time and the log since it are read",
                     rc == 0 and "[INFO] vector: running and healthy; no sign-in failure" in so
                     and len(calls) == 3 and calls[0].startswith("inspect -f {{.State.Status}} ") and calls[0].endswith(" vector-1")
                     and calls[1:] == ["inspect -f {{.State.StartedAt}} vector-1", f"logs --since {started} vector-1"],
                     repr((rc, so, calls))))
    # SecretSpec failing after the entrypoint ran it prints neither line: vector-1 restarts and is never healthy.
    for state in ("restarting none", "running starting", "running unhealthy", "exited none"):
        rc, so, calls, sleeps = run("check_vector_signin", STARTED=started, LOGS=ok_log, STATE=state, SIGNIN_WAIT="1")
        out.append(check(f"vector sign-in: '{state}' with no die line fails within VECTOR_SIGNIN_WAIT_S (not after "
                         "check_vector_logs' wait), the state named and docker logs vector-1 pointed at",
                         rc == 1 and f"[ERROR] vector: vector-1 is '{state}', not running and healthy; it needs" in so
                         and "(docker logs vector-1)" in so and ok_log not in so and 1 <= sleeps <= 15, repr((rc, so, sleeps))))
    rc, so, calls, sleeps = run("check_vector_signin", STARTED=started, LOGS=f"{ok_log}\n{die}", STATE="restarting none")
    out.append(check("vector sign-in: not healthy with a die line shows that line, and only it",
                     rc == 1 and f"[ERROR] vector: vector-1 is 'restarting none', not running and healthy; its log since "
                     f"this start has: {die}; it needs" in so and ok_log not in so and sleeps == 0, repr((rc, so))))
    rc, so, calls, sleeps = run("check_vector_signin", STATE="missing")
    out.append(check("vector sign-in: no vector-1 fails as 'missing', and no log is read",
                     rc == 1 and "[ERROR] vector: vector-1 is 'missing', not running and healthy; it needs" in so
                     and not any(c.startswith("logs ") for c in calls), repr((rc, so, calls))))
    rc, so, calls, sleeps = run("check_vector_signin", STARTED=started, LOGS=ok_log, STATE="restarting none",
                                SIGNIN_WAIT="30", OBSERVABILITY_HEAL="1")
    out.append(check("vector sign-in: not healthy in a heal is one reading, a [WARN], exit 0",
                     rc == 0 and sleeps == 0 and "[WARN] vector: vector-1 is 'restarting none'" in so
                     and "(a heal does not fail for it)" in so, repr((rc, so, sleeps))))
    for name, line in (("SecretSpec's die line (vector-spiffe: )", die), ("vector-entrypoint's LOKI_TLS refusal", refusal),
                       ("vector-entrypoint's LOKI_PUSH_PASSWORD refusal", pw_refusal)):
        rc, so, calls, _ = run("check_vector_signin", STARTED=started, LOGS=f"{ok_log}\n{line}")
        out.append(check(f"vector sign-in: {name} fails, the line shown", rc == 1
                         and f"[ERROR] vector: its log since this start has: {line}" in so, repr((rc, so))))
        rc, so, calls, _ = run("check_vector_signin", STARTED=started, LOGS=line, OBSERVABILITY_HEAL="1")
        out.append(check(f"vector sign-in: {name} in a heal is a [WARN], exit 0",
                         rc == 0 and "[WARN] vector: its log since this start has" in so
                         and "(a heal does not fail for it)" in so, repr((rc, so))))
    rc, so, calls, _ = run("check_vector_signin", LOGS=die)
    out.append(check("vector sign-in: no start time for vector-1 fails, and its log is not read",
                     rc == 1 and "[ERROR] vector: no start time for vector-1" in so and not any(c.startswith("logs ") for c in calls),
                     repr((rc, so, calls))))

    # The loki sink: Vector's own counters, read from inside vector-1.
    def sample(name: str, cid: str, value: int, status: str = "") -> str:
        labels = f'component_id="{cid}",component_kind="sink",component_type="loki",host="d06"'
        if status:
            labels += f',status="{status}"'
        return f"{name}{{{labels}}} {value} 1765015200000"
    resp, errs = "vector_http_client_responses_total", "vector_component_errors_total"
    ok = sample(resp, "loki", 12, "204")
    other = "vector_buffer_events{component_id=\"loki\"} 0\n" + sample(errs, "chronicle", 3)
    for name, metrics, want in (
            ("204s alone pass", f"{other}\n{ok}", (0, "[INFO] vector: loki sink has 12 answers 204")),
            ("an errors series of 0 for loki passes", f"{ok}\n{sample(errs, 'loki', 0)}", (0, "has 12 answers 204")),
            ("a 401 fails, 204s or not", f"{ok}\n{sample(resp, 'loki', 1, '401')}",
             (1, "[ERROR] vector: loki sink has 0 errors (vector_component_errors_total) and 1 answers 401 or 403")),
            ("a 403 fails", sample(resp, "loki", 2, "403"), (1, "and 2 answers 401 or 403 since Vector started")),
            ("an error of the loki sink fails", f"{ok}\n{sample(errs, 'loki', 4)}",
             (1, "[ERROR] vector: loki sink has 4 errors (vector_component_errors_total)"))):
        rc, so, calls, sleeps = run("check_vector_sink", METRICS=metrics)
        out.append(check(f"vector sink: {name}", (rc, want[1] in so) == (want[0], True) and sleeps == 0
                         and calls == ["exec vector-1 wget -q -O- -T 10 -t 1 http://127.0.0.1:9598/metrics"],
                         repr((rc, so, calls))))
    rc, so, calls, _ = run("check_vector_sink", METRICS=f"{ok}\n{sample(resp, 'loki', 1, '401')}", OBSERVABILITY_HEAL="1")
    out.append(check("vector sink: a 401 in a heal is a [WARN], exit 0",
                     rc == 0 and "[WARN] vector: loki sink has" in so and "(a heal does not fail for it)" in so, repr((rc, so))))
    # 3 s: the deadline is in whole seconds, so 1 s may be almost none, too little for two sleeps on a busy machine.
    rc, so, calls, sleeps = run("check_vector_sink", METRICS=other, WAIT="3")
    out.append(check("vector sink: no answer yet waits VECTOR_SINK_WAIT_S, then only warns",
                     rc == 0 and sleeps >= 2 and "[WARN] vector: its loki sink has no answer yet" in so, repr((rc, so, sleeps))))
    rc, so, calls, sleeps = run("check_vector_sink", METRICS=other, WAIT="1", OBSERVABILITY_HEAL="1")
    out.append(check("vector sink: no answer yet in a heal is one reading, a [WARN]",
                     rc == 0 and sleeps == 0 and len(calls) == 1 and "[WARN]" in so, repr((rc, so, sleeps))))
    rc, so, calls, _ = run("check_vector_sink")
    out.append(check("vector sink: metrics that cannot be read fail",
                     rc == 1 and "[ERROR] vector: its metrics on 127.0.0.1:9598 could not be read" in so, repr((rc, so))))
    rc, so, calls, _ = run("check_vector_sink", OBSERVABILITY_HEAL="1")
    out.append(check("vector sink: metrics that cannot be read in a heal are a [WARN], exit 0",
                     rc == 0 and "[WARN] vector: its metrics" in so, repr((rc, so))))
    return out


def data_dirs_cases() -> list[bool]:
    """Every bind volume compose.yml puts under OBSERVABILITY_ROOT is made by ensure_dirs and owned
    by own_dirs, prometheus-ingest-data among them as nobody (65534) like the other Prometheus data
    directories (asyla #1268)."""
    import re
    compose = (dr.HERE / "compose.yml").read_text()
    sh = (dr.HERE / "observability.sh").read_text()
    binds = re.findall(r'device: "\$\{OBSERVABILITY_ROOT:\?\}/([a-z-]+)"', compose)
    made, owned = shell_function(sh, "ensure_dirs"), shell_function(sh, "own_dirs")
    nobody = re.search(r"chown 65534:65534 ([^']*)'", owned)
    nobody_dirs = nobody.group(1).split() if nobody else []
    return [
        check("dirs: compose.yml binds prometheus-ingest-data under OBSERVABILITY_ROOT",
              "prometheus-ingest-data" in binds, repr(binds)),
        check("dirs: ensure_dirs makes every bind volume compose.yml names",
              bool(binds) and all(f'"$OBSERVABILITY_ROOT/{b}"' in made for b in binds), repr((binds, made))),
        check("dirs: own_dirs owns every bind volume compose.yml names",
              bool(binds) and all(f"/data/{b}" in owned for b in binds), repr((binds, owned))),
        check("dirs: own_dirs gives prometheus-ingest-data to 65534 with the other Prometheus data directories",
              all(f"/data/{b}" in nobody_dirs for b in
                  ("prometheus-data", "prometheus-trends-data", "prometheus-ingest-data")), repr(nobody_dirs)),
    ]


# check_one_gateway's one contact, docker, as a fake on PATH: it records each call's arguments on
# one line and answers as GNU wget -S would, the status line on stderr ($STUB_READY for /ready,
# $STUB_HEALTHZ for /healthz, $STUB_WRITE for anything else), exiting 8 (wget's server error) when the
# status is not 2xx, and 4 (its network failure) with no status line when it is empty.
FAKE_DOCKER = r'''#!/bin/sh
printf '%s\n' "$*" >> "$STUB/docker"
case "$*" in
  */ready) code="$STUB_READY" ;;
  */healthz) code="${STUB_HEALTHZ:-}" ;;
  *) code="$STUB_WRITE" ;;
esac
[ -n "$code" ] || exit 4
echo "  HTTP/1.1 $code Stub" >&2
case "$code" in 2*) exit 0 ;; *) exit 8 ;; esac
'''

# check_gateway's other names: service_state is missing for a service not in $STUB_SERVICES.
GATEWAY_STUBS = r'''
info() { echo "[INFO] $*"; }
warn() { echo "[WARN] $*" >&2; }
service_state() { case " $STUB_SERVICES " in *" $1 "*) echo "running (healthy)" ;; *) echo missing ;; esac; }
'''


def gateway_functions(sh: str) -> str:
    """observability.sh's own SPIFFE_HOLDERS and the functions of its gateway check."""
    import re
    return "\n".join([*re.findall(r"^SPIFFE_HOLDERS=.*$", sh, re.M), *(shell_function(sh, n) for n in (
        "is_holder", "is_heal", "gateway_status", "service_failed", "check_one_gateway", "check_gateway"))])


def gateway_check_cases() -> list[bool]:
    """verify's gateway check, run offline: observability.sh's own gateway_status, check_one_gateway
    and check_gateway in a local bash with docker a fake on PATH. /ready 200 and an anonymous write
    401 pass; an anonymous write 200 fails; check_gateway wants prometheus-write-gateway's /ready
    200, with prometheus-ingest's container or without, and fails on 502. The fake gets wget's
    --method and --body-data for the write, and neither for /ready. A holder (SPIFFE_HOLDERS; loki-gateway
    since asyla #1835, the other two since #1848) must answer 200 on /healthz too, which a gateway with a wrapped
    token (none now; after a back-out) is not asked; whatever fails for a holder fails a normal verify and only
    warns in a heal, where a tokened one still fails."""
    sh = (dr.HERE / "observability.sh").read_text()
    funcs = gateway_functions(sh)

    def run(call: str, ready: str, write: str, services: str = "", **more: str) -> tuple[int, str, str, list[str]]:
        with tempfile.TemporaryDirectory() as stub:
            fake = Path(stub, "bin", "docker")
            fake.parent.mkdir()
            fake.write_text(FAKE_DOCKER)
            fake.chmod(0o755)
            env = {"PATH": f"{fake.parent}:{os.environ['PATH']}", "STUB": stub, "STUB_READY": ready,
                   "STUB_WRITE": write, "STUB_SERVICES": services, **more}
            p = REAL_RUN(["bash", "-c", f"set -euo pipefail\n{funcs}\n{GATEWAY_STUBS}\n{call}"],
                         env=env, capture_output=True, text=True, timeout=60)
            calls = Path(stub, "docker").read_text().splitlines() if Path(stub, "docker").exists() else []
        return p.returncode, p.stdout, p.stderr, calls

    wget = "exec vector-1 wget -S -O /dev/null -T 10 -t 1"
    # Each gateway's anonymous request (check_gateway), and what the fake is asked for it: a holder's /healthz too.
    probe = {"loki-gateway": ("GET", "/loki/api/v1/labels"), "prometheus-write-gateway": ("POST", "/api/v1/write"),
             "pushgateway-gateway": ("PUT", "/metrics/job/verify")}

    def asked(g: str) -> list[str]:
        method, path = probe[g]
        how = "" if method == "GET" else f"--method={method} --body-data= "
        return [f"{wget} http://{g}:3100/ready", *([f"{wget} http://{g}:3100/healthz"] if g in HOLDERS else []),
                f"{wget} {how}http://{g}:3100{path}"]

    gw = "prometheus-write-gateway"
    want = asked(gw)
    out = [check("gateway check: probe names every gateway", set(probe) == {c for c, *_ in GATEWAYS}, repr(probe))]
    rc, so, se, calls = run(f"check_one_gateway {gw} 200 POST /api/v1/write", "200", "401", STUB_HEALTHZ="200")
    out.append(check("gateway check: /ready 200 and an anonymous write 401 pass",
                     rc == 0 and f"{gw}: /ready 200 with no account" in so
                     and f"{gw}: POST /api/v1/write with no account 401" in so, f"rc={rc} out={so!r} err={se!r}"))
    out.append(check("gateway check: the fake gets no --method for /ready (nor a holder's /healthz), --method=POST "
                     "--body-data= for the write", calls == want, repr(calls)))
    rc, so, se, calls = run(f"check_one_gateway {gw} 200 POST /api/v1/write", "200", "200", STUB_HEALTHZ="200")
    out.append(check("gateway check: an anonymous write 200 fails",
                     rc == 1 and f"{gw}: POST /api/v1/write with no account answers '200', not 401" in se,
                     f"rc={rc} out={so!r} err={se!r}"))
    rc, so, se, calls = run("check_gateway", "200", "401", f"{gw} prometheus-ingest", STUB_HEALTHZ="200")
    out.append(check("gateway check: check_gateway passes prometheus-write-gateway's /ready 200 and anonymous write 401",
                     rc == 0 and f"{gw}: /ready 200 with no account" in so and calls == want,
                     f"rc={rc} out={so!r} err={se!r} calls={calls}"))
    for services in (f"{gw} prometheus-ingest", gw):
        rc, so, se, calls = run("check_gateway", "502", "401", services, STUB_HEALTHZ="200")
        out.append(check(f"gateway check: check_gateway fails prometheus-write-gateway's /ready 502 "
                         f"({'with' if 'ingest' in services else 'without'} a prometheus-ingest container)",
                         rc == 1 and f"{gw}: /ready answers '502', not 200" in se and "not started" not in so,
                         f"rc={rc} out={so!r} err={se!r}"))

    # The gateways together, in a normal verify and in a heal. A holder (SPIFFE_HOLDERS) is asked its /healthz too, and
    # whatever fails for it only warns in a heal; a gateway with a wrapped token still fails a heal.
    every = " ".join(c for c, *_ in GATEWAYS)
    holders = [c for c, *_ in GATEWAYS if c in HOLDERS]
    tokened = [c for c, *_ in GATEWAYS if c not in HOLDERS]
    out.append(check("gateway check: loki-gateway is a holder", "loki-gateway" in holders, repr(holders)))
    for how, heal in (("a normal verify", {}), ("a heal", {"OBSERVABILITY_HEAL": "1"})):
        rc, so, se, calls = run("check_gateway", "200", "401", every, STUB_HEALTHZ="200", **heal)
        out.append(check(f"gateway check: all three good pass {how}; the holders alone ({', '.join(holders)}) are asked "
                         "for /healthz",
                         rc == 0 and se == "" and all(f"{g}: /healthz 200 with no account" in so for g in holders)
                         and calls == [c for g, *_ in GATEWAYS for c in asked(g)],
                         f"rc={rc} out={so!r} err={se!r} calls={calls}"))
        for g in holders:
            query = "{} {} with no account".format(*probe[g])
            # (what, /ready, the anonymous request, /healthz, what is said of each failure)
            for what, ready, write, healthz, says in (
                    ("/healthz 404 (it signs in with a wrapped token)", "200", "401", "404", ["/healthz answers '404', not 200"]),
                    ("/healthz 503 (no login for too long)", "200", "401", "503", ["/healthz answers '503', not 200"]),
                    ("/healthz with no answer", "200", "401", "", ["/healthz answers 'nothing', not 200"]),
                    ("/ready 502", "502", "401", "200", ["/ready answers '502', not 200"]),
                    ("an anonymous request 200", "200", "200", "200", [f"{query} answers '200', not 401"]),
                    ("no answer at all (it waits for its login or an account)", "", "", "",
                     ["/ready answers 'nothing', not 200", "/healthz answers 'nothing', not 200",
                      f"{query} answers 'nothing', not 401"])):
                rc, so, se, calls = run("check_gateway", ready, write, g, STUB_HEALTHZ=healthz, **heal)
                lines = se.splitlines()
                out.append(check(f"gateway check: {g}'s {what} {'only warns in' if heal else 'fails'} {how}",
                                 rc == (0 if heal else 1) and len(lines) == len(says) and calls == asked(g)
                                 and all(ln.startswith(f"[{'WARN' if heal else 'ERROR'}] {g}: {s}") for ln, s in zip(lines, says))
                                 and all(ln.endswith("(a heal does not fail for it)") == bool(heal) for ln in lines),
                                 f"rc={rc} out={so!r} err={se!r}"))
            # No gateway has a wrapped token since asyla #1848, so this runs no case; it serves a back-out.
            for other in tokened:
                rc, so, se, calls = run("check_gateway", "502", "401", f"{g} {other}", STUB_HEALTHZ="200", **heal)
                out.append(check(f"gateway check: {other}'s /ready 502 fails {how}, also when {g}'s does",
                                 rc == 1 and f"[ERROR] {other}: /ready answers '502', not 200" in se
                                 and f"[{'WARN' if heal else 'ERROR'}] {g}: /ready answers '502'" in se,
                                 f"rc={rc} out={so!r} err={se!r}"))
        # All three at once: each is named, and only a tokened one (if any) fails a heal.
        rc, so, se, calls = run("check_gateway", "502", "401", every, STUB_HEALTHZ="200", **heal)
        out.append(check(f"gateway check: every gateway's /ready 502 at once names each in {how}, and "
                         f"{'fails only for a tokened one' if heal else 'fails'}",
                         rc == (1 if tokened or not heal else 0) and calls == [c for g, *_ in GATEWAYS for c in asked(g)]
                         and all(f"[{'WARN' if heal else 'ERROR'}] {g}: /ready answers '502', not 200" in se for g in holders)
                         and all(f"[ERROR] {g}: /ready answers '502', not 200" in se for g in tokened),
                         f"rc={rc} out={so!r} err={se!r}"))
    return out


# FAKE_DOCKER with docker inspect answered as Docker 29 does on d06 (asyla #1268): a container
# named in $STUB_RUNNING (without its -1) is "running healthy"; any other prints an empty line to
# stdout, an error to stderr, and exits 1. Inspect calls are not recorded.
FAKE_DOCKER_INSPECT = r'''#!/bin/sh
if [ "$1" = inspect ]; then
  for a; do name="$a"; done
  case " $STUB_RUNNING " in *" ${name%-1} "*) echo "running healthy"; exit 0 ;; esac
  echo
  echo "Error: No such object: $name" >&2
  exit 1
fi
''' + FAKE_DOCKER.split("\n", 1)[1]


def service_state_cases() -> list[bool]:
    """observability.sh's own service_state, run offline with docker a fake on PATH: a missing
    container (an empty line on stdout, then exit 1) is exactly "missing", a running one is its
    state (verify failed on d06 when "missing" came out as "\\nmissing"); and check_gateway with the
    real service_state checks a running prometheus-write-gateway (/ready 200, and /healthz 200 as it is a SPIFFE holder)
    and skips a missing one."""
    sh = (dr.HERE / "observability.sh").read_text()
    funcs = shell_function(sh, "service_state") + "\n" + gateway_functions(sh)

    def run(call: str, running: str, ready: str = "200", write: str = "401",
            healthz: str = "200") -> tuple[int, str, str, list[str]]:
        with tempfile.TemporaryDirectory() as stub:
            fake = Path(stub, "bin", "docker")
            fake.parent.mkdir()
            fake.write_text(FAKE_DOCKER_INSPECT)
            fake.chmod(0o755)
            env = {"PATH": f"{fake.parent}:{os.environ['PATH']}", "STUB": stub, "STUB_RUNNING": running,
                   "STUB_READY": ready, "STUB_WRITE": write, "STUB_HEALTHZ": healthz}
            p = REAL_RUN(["bash", "-c", f"set -euo pipefail\n{funcs}\ninfo() {{ echo \"[INFO] $*\"; }}\n{call}"],
                         env=env, capture_output=True, text=True, timeout=60)
            calls = Path(stub, "docker").read_text().splitlines() if Path(stub, "docker").exists() else []
        return p.returncode, p.stdout, p.stderr, calls

    gw = "prometheus-write-gateway"
    wget = "exec vector-1 wget -S -O /dev/null -T 10 -t 1"
    want = [f"{wget} http://{gw}:3100/ready", *([f"{wget} http://{gw}:3100/healthz"] if gw in HOLDERS else []),
            f"{wget} --method=POST --body-data= http://{gw}:3100/api/v1/write"]
    out = []
    rc, so, se, _ = run("service_state prometheus-ingest", gw)
    out.append(check("service_state: a missing container (empty line, then exit 1) is exactly missing",
                     rc == 0 and so == "missing\n", f"rc={rc} out={so!r} err={se!r}"))
    rc, so, se, _ = run(f"service_state {gw}", gw)
    out.append(check("service_state: a running container is its state, running healthy",
                     rc == 0 and so == "running healthy\n", f"rc={rc} out={so!r} err={se!r}"))
    rc, so, se, calls = run("check_gateway", f"{gw} prometheus-ingest")
    out.append(check("service_state: check_gateway with prometheus-write-gateway running wants /ready 200 (and a "
                     "holder's /healthz 200) and passes",
                     rc == 0 and f"{gw}: /ready 200 with no account" in so
                     and (gw not in HOLDERS or f"{gw}: /healthz 200 with no account" in so)
                     and calls == want, f"rc={rc} out={so!r} err={se!r} calls={calls}"))
    rc, so, se, calls = run("check_gateway", "")
    out.append(check("service_state: check_gateway with no gateway container checks nothing and passes",
                     rc == 0 and calls == [], f"rc={rc} out={so!r} err={se!r} calls={calls}"))
    return out


# stack_targets' contacts, stubbed: every container started at epoch 1000, but $GONE, which has none;
# curl answers $TARGETS.
TARGETS_STUBS = r'''
expected_services() { echo "$EXPECTED"; }
started_at() { if [[ " $* " == *" ${GONE:-none} "* ]]; then return 1; fi; echo 1000.000; }
curl() { printf '%s' "$TARGETS"; }
'''


def stack_targets_cases() -> list[bool]:
    """verify's target check, run offline: observability.sh's own stack_targets, STACK_JOBS and
    OTHER_STACK_JOBS in a local bash, Prometheus's answer a stand-in (asyla #1745). A job of
    OTHER_STACK_JOBS may have several instances: each must be a target, no other may, and their
    health is not judged; workload-identity-endpoints is judged. The instances are those of
    prometheus/scrape/workload-identity.yml."""
    import re
    sh = (dr.HERE / "observability.sh").read_text()
    lists = "\n".join(re.search(rf'^{v}="[^"]*"$', sh, re.M).group(0) for v in ("STACK_JOBS", "OTHER_STACK_JOBS"))
    other = [tuple(e.split(":", 1)) for e in shell_words(sh, "OTHER_STACK_JOBS")]
    own = [tuple(e.split(":", 1)) for e in shell_words(sh, "STACK_JOBS")]
    replica = " ".join(shell_words(sh, "REPLICA_SERVICES"))
    everything = " ".join(sorted({s for _, s in own}))

    def target(job: str, instance: str, health: str = "up", error: str = "") -> dict:
        return {"labels": {"job": job, "instance": instance}, "health": health, "lastError": error,
                "lastScrape": "2026-12-03T00:00:00.5Z"}

    funcs = "\n".join(shell_function(sh, n) for n in ("is_holder", "is_heal", "stack_targets"))

    def run(targets: list[dict], expected: str = everything, holders: str = " ".join(shell_words(sh, "SPIFFE_HOLDERS")),
            **env: str) -> tuple[int, str]:
        p = REAL_RUN(["bash", "-c", f"set -euo pipefail\n{lists}\nSPIFFE_HOLDERS='{holders}'\n{funcs}\n"
                                    f"{TARGETS_STUBS}\nstack_targets"],
                     env={"PATH": os.environ["PATH"], "EXPECTED": expected,
                          "TARGETS": json.dumps({"data": {"activeTargets": targets}}), **env},
                     capture_output=True, text=True, timeout=60)
        return p.returncode, p.stdout + p.stderr

    agent, ends = "workload-identity-agent", "workload-identity-endpoints"
    d05, d06 = "d05.asyla.org:9989", "d06.asyla.org:9989"
    mine = [target(j, "x") for j, _ in own]
    others = [target(j, i, "down", "refused") for j, i in other]   # d05 stopped, chat-api too
    without = [t for t in others if t["labels"] != {"job": agent, "instance": d06}]
    out = []

    def case(name: str, got: tuple[int, str], code: int, *needles: str) -> None:
        out.append(check(f"targets: {name}", got[0] == code and all(n in got[1] for n in needles), repr(got)))

    case("every listed target there passes, the other stacks' down", run(mine + others), 0,
         f"{agent} has a target at {d05} and {d06} and d03.asyla.org:9989 (another stack, health not judged)",
         "chat-api has a target at theorg.asyla.org:443 (")
    case("one of the agent's two instances missing fails, naming it", run(mine + without), 1,
         f"{agent}: no target at {d06}")
    case("an agent instance that is not listed fails", run(mine + others + [target(agent, "d09.asyla.org:9989")]), 1,
         f"{agent} d09.asyla.org:9989: not at {d05} or {d06}")
    case("the agent's job gone fails", run(mine + [t for t in others if t["labels"]["job"] != agent]), 1,
         f"{agent}: no target")
    case("chat-api at local/'s address fails",
         run(mine + [target("chat-api", "host.docker.internal:9098") if t["labels"]["job"] == "chat-api" else t
                     for t in others]), 1, "chat-api host.docker.internal:9098: not at theorg.asyla.org:443")
    case(f"{ends} gone fails (its file is not loaded)",
         run([t for t in mine if t["labels"]["job"] != ends] + others), 1, f"{ends}: no target")
    case(f"{ends} down fails (blackbox-exporter without its module answers 400)",
         run([t for t in mine if t["labels"]["job"] != ends] + others + [target(ends, "u", "down", "HTTP 400")]), 1,
         f"{ends} u: down HTTP 400")
    off = {j for j, s in own if s not in replica.split()}
    case("a replica passes with its own services up and the other stacks' down",
         run([t for t in mine if t["labels"]["job"] not in off] + others, replica), 0, agent)
    case(f"a replica without {ends} fails (it runs blackbox-exporter)",
         run([t for t in mine if t["labels"]["job"] not in off | {ends}] + others, replica), 1, f"{ends}: no target")

    # A holder that has a job here, scrape-proxy: only a heal leaves its job out, and every other holder's
    # (alert-relay's too, asyla #1849), so those are not counted.
    svc, heal = "scrape-proxy", {"OBSERVABILITY_HEAL": "1"}
    held = sum(s in shell_words(sh, "SPIFFE_HOLDERS") for _, s in own)
    rest = [t for t in mine if t["labels"]["job"] != svc] + others
    for what, targets, env, needle in (
            ("down", [*rest, target(svc, "p", "down", "refused")], {}, f"{svc} p: down refused"),
            ("without a target", rest, {}, f"{svc}: no target"),
            ("without a container", [*rest, target(svc, "p")], {"GONE": f"{svc}-1"}, "")):
        case(f"a holder {what} fails", run(targets, **env), 1, needle)
        case(f"a holder {what} passes in a heal, the other jobs judged", run(targets, **env, **heal), 0,
             f"{len(mine) - held} targets up in {len(own) - held} jobs")
        case(f"{svc} {what} fails in a heal when it is no holder", run(targets, holders="emporia-collector", **env, **heal), 1, needle)
    case("another job down fails in a heal too",
         run([t for t in mine if t["labels"]["job"] != "loki"] + others + [target("loki", "l", "down", "refused")], **heal),
         1, "loki l: down refused")

    # The scrape file's host:port targets by job (its one-line lists), against the script's entries.
    found, job = [], ""
    for ln in (dr.HERE / "prometheus/scrape/workload-identity.yml").read_text().splitlines():
        if m := re.match(r"  - job_name: (\S+)$", ln):
            job = m[1]
        elif m := re.match(r"      - targets: \[(.+)\]$", ln):
            found += [(job, t.strip(' "')) for t in m[1].split(",")]
    out += [
        check("targets: OTHER_STACK_JOBS has the issuer's, server's and agents' instances of workload-identity.yml",
              [e for e in other if e[0] != "chat-api"] == [f for f in found if f[0] != ends], repr((other, found))),
        check(f"targets: {ends} is the four https addresses, judged as blackbox-exporter's",
              [i for j, i in found if j == ends] == [f"https://spiffe.asyla.org/{p}" for p in (
                  ".well-known/openid-configuration", "keys", "bundle", "host-certificates/v1/ca")]
              and (ends, "blackbox-exporter") in own and ends not in dict(other), repr(found)),
    ]
    return out


# prometheus_files_cases' docker: each compose call's label value and arguments on one line; every
# other call succeeds, and a network is internal.
FILES_DOCKER = r'''#!/bin/sh
case "$*" in
  compose*) echo "${PROMETHEUS_FILES_SHA256-unset} $*" >> "$STUB/compose" ;;
  "network inspect -f"*) echo true ;;
esac
case "$*" in
  *"config --images") echo "gitea.asyla.org/theorg/observability-prometheus:latest" ;;
  *"config --services") echo prometheus ;;
esac
'''


def prometheus_files_cases() -> list[bool]:
    """The label that makes `up` recreate prometheus when a file it mounts changes (asyla #1745):
    prometheus_files_sha over a copy of the two directories, compose.yml's label on prometheus alone,
    and every switch that runs compose, on d06 and on a replica, run whole with docker, hostname,
    curl and sleep fakes on PATH."""
    import re
    import shutil
    compose = (dr.HERE / "compose.yml").read_text()
    script = dr.HERE / "observability.sh"
    sh = script.read_text()
    label = 'org.asyla.prometheus-files-sha256: "${PROMETHEUS_FILES_SHA256:?}"'
    services = re.findall(r"^  ([a-z-]+):$", compose.split("\nvolumes:\n")[0], re.M)
    mounts = [s for s in services if any(ln.startswith("- ./prometheus/") for ln in service_block(compose, s))]
    out = [
        check("files: the label is on the one service that mounts prometheus/rules and scrape",
              mounts == ["prometheus"] == [s for s in services if label in service_block(compose, s)]
              and compose.count("${PROMETHEUS_FILES_SHA256") == 1, repr(mounts)),
    ]
    if "prometheus_files_sha() {" not in sh:
        return [*out, check("files: observability.sh has prometheus_files_sha", False)]
    func = shell_function(sh, "prometheus_files_sha")

    def value(home: Path) -> tuple[int, str]:
        p = REAL_RUN(["bash", "-c", f"set -euo pipefail\n{func}\nprometheus_files_sha"],
                     env={"PATH": os.environ["PATH"], "SCRIPT_DIR": str(home)}, capture_output=True, text=True, timeout=60)
        return p.returncode, p.stdout.strip()

    with tempfile.TemporaryDirectory() as d:
        def changed(name: str, change) -> tuple[int, str]:
            home = Path(d) / name
            for sub in ("rules", "scrape"):
                shutil.copytree(dr.HERE / "prometheus" / sub, home / "prometheus" / sub, copy_function=shutil.copyfile)
            change(home / "prometheus")
            return value(home)

        def rewritten(p: Path) -> None:   # the same files written again, the last one first, other times and mode
            for f in sorted((f for f in p.rglob("*.yml")), reverse=True):
                body = f.read_bytes()
                f.unlink()
                f.write_bytes(body)
                f.chmod(0o600)
                os.utime(f, (1, 1))

        real = value(dr.HERE)
        job = "scrape/workload-identity.yml"
        out += [
            check("files: the value is one sha256", real[0] == 0 and bool(re.fullmatch(r"[0-9a-f]{64}", real[1])), repr(real)),
            check("files: the same files in another directory, rewritten, give the same value",
                  changed("same", rewritten) == real),
        ]
        for name, change in {
            "a changed scrape file": lambda p: (p / job).write_text((p / job).read_text() + "#\n"),
            "a changed rule file": lambda p: (p / "rules/asyla-hw.yml").write_text("groups: []\n"),
            "an added file": lambda p: (p / "scrape/new.yml").write_text(""),
            "a renamed file": lambda p: (p / job).rename(p / "scrape/workload.yml"),
            "a file moved to the other directory": lambda p: (p / job).rename(p / "rules/workload-identity.yml"),
            "a removed file": lambda p: (p / job).unlink(),
        }.items():
            got = changed(name.replace(" ", "-"), change)
            out.append(check(f"files: {name} changes the value", got[0] == 0 and len(got[1]) == 64 and got[1] != real[1],
                             repr(got)))
        got = changed("gone", lambda p: shutil.rmtree(p / "scrape"))
        out.append(check("files: a directory that is not there fails, never a value", got[0] != 0, repr(got)))

        fakes = Path(d) / "bin"
        fakes.mkdir()
        for name, body in {"docker": FILES_DOCKER, "hostname": '#!/bin/sh\necho "$STUB_HOST"\n',
                           "curl": "#!/bin/sh\nexit 7\n", "sleep": "#!/bin/sh\n", "timeout": TIMEOUT}.items():
            (fakes / name).write_text(body)
            (fakes / name).chmod(0o755)
        for host in ("d06", "test01"):
            for switch in ("images", "digests", "pull", "update", "up", "verify", "status", "logs", "down",
                           *(["restart"] if host != "d06" else [])):   # on d06 it needs every wrapped token
                stub = Path(d) / f"{host}-{switch}"
                stub.mkdir()
                p = REAL_RUN(["bash", str(script), switch], capture_output=True, text=True, timeout=120,
                             stdin=subprocess.DEVNULL,
                             env={"PATH": f"{fakes}:{os.environ['PATH']}", "HOME": str(stub), "STUB": str(stub),
                                  "STUB_HOST": host, "DOCKER_DL": str(stub / "dl"),
                                  "OBSERVABILITY_REGISTRY_PULL_TOKEN": PULL,
                                  **{f"OBSERVABILITY_{w}_S": "0" for w in (
                                      "VERIFY_WAIT", "SCRAPE_GRACE", "WATCHDOG_WAIT", "DELIVERY_WAIT")}})
                calls = (stub / "compose").read_text().splitlines() if (stub / "compose").exists() else []
                # verify fails here (nothing answers); a replica's takes its services from a list, no compose.
                out.append(check(f"files: {host} {switch}: every compose call has the value",
                                 all(c.startswith(f"{real[1]} compose ") for c in calls)
                                 and (bool(calls) or (host, switch) == ("test01", "verify"))
                                 and (p.returncode == 0 or switch == "verify"), repr((p.returncode, calls, p.stderr[-400:]))))
    return out


# `timeout -k KILL LIMIT COMMAND...` (macOS has none): runs the command, which sees its limit in $LIMIT.
TIMEOUT = '#!/bin/sh\nexport LIMIT="$1 $2 $3"\nshift 3\nexec "$@"\n'

# spiffe_cases' docker: every call on one line of $STUB/calls, in order, after "timeout ...: " when it
# runs under one. $STUB/config is the resolved
# compose file as JSON; $STUB/images is {reference: {"id": ..., "repo_digests": [...]}}, the images
# on the host (`docker pull` adds one with PULL_ADDS set, else none); $STUB/volume is there when the
# socket volume is. What is absent answers as Docker does: an empty line, then exit 1. FAIL_CALLS is
# {part of a call: the exit code it fails with}.
SPIFFE_DOCKER = r'''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
stub, a = Path(os.environ["STUB"]), sys.argv[1:]
with open(stub / "calls", "a") as f:
    f.write((f"timeout {os.environ['LIMIT']}: " if "LIMIT" in os.environ else "") + " ".join(a) + "\n")
for part, code in json.loads(os.environ.get("FAIL_CALLS", "{}")).items():
    if part in " ".join(a):
        sys.exit(code)
conf, images = json.loads((stub / "config").read_text()), json.loads((stub / "images").read_text())
volume = stub / "volume"
if a[0] == "pull" and os.environ.get("PULL_ADDS"):
    (stub / "images").write_text(json.dumps({**images, a[-1]: {"id": "sha256:" + "0" * 64, "repo_digests": []}}))
elif a[0] == "compose":
    if a[-2:] == ["config", "--images"]:
        print("\n".join(sorted({s["image"] for s in conf["services"].values()})))
    elif a[-2:] == ["config", "--services"]:
        print("\n".join(conf["services"]))
    elif a[-3:] == ["config", "--format", "json"]:
        print(json.dumps(conf))
elif a[:2] == ["image", "inspect"]:
    if a[-1] not in images:
        print()
        sys.exit("Error: No such image: " + a[-1])
    if "{{.Id}}" in a:
        print(images[a[-1]]["id"])
    elif any("RepoDigests" in x for x in a):
        print("\n".join(images[a[-1]]["repo_digests"]) + "\n")
elif a[:2] == ["network", "inspect"] and "-f" in a:
    print("true")
elif a[:2] == ["volume", "inspect"]:
    if not volume.exists():
        sys.exit("Error: no such volume")
elif a[:2] == ["volume", "create"]:
    volume.write_text(a[-1])
'''

# What a normal verify reads of each holder after every other check, in this order: the reading's label, the
# value that passes, those that do not ("": no series), the port of the Prometheus that has it, the PromQL
# function around the fresh() series, and their selector. Empty for a holder that has no such reading.
HOLDER_READS = {
    "emporia-collector": (
        ("openbao_login", "1", ("0", ""), 9107, "sum", 'emporia_collector_openbao_login_current{job="emporia",mode="spiffe"}'),
        ("openbao_failure", "0", ("1", ""), 9107, "sum", 'emporia_collector_openbao_failure{job="emporia"}'),
        ("channel_info", "17", ("0", ""), 9107, "count", 'emporia_channel_info{job="emporia"}')),
    "scrape-proxy": (
        ("openbao_login", "1", ("0", ""), 9090, "sum", 'scrape_proxy_openbao_login_current{job="scrape-proxy",mode="spiffe"}'),
        ("home_assistant_up", "1", ("0", ""), 9107, "", 'up{job="asyla-home-assistant"}')),
    "loki-gateway": (),   # no Prometheus scrapes it; check_gateway asks it itself (gateway_check_cases)
    "alert-relay": (),    # read from its own 127.0.0.1:9111, not Prometheus (check_relay_login, relay_login_cases)
    "prometheus-write-gateway": (),   # as loki-gateway
    "pushgateway-gateway": (),   # as loki-gateway
    "vector": (),   # read from its own log and :9598 (check_vector_signin, check_vector_sink; vector_sink_cases)
}
# Each holder's health check, which asks its /healthz. loki-gateway's is the program's own, which asks it when it
# signs in by SPIFFE (theOrg loki-gateway/main.go at 40afd21, healthcheck). vector has no /healthz: its check is
# Vector's own metrics, which serve only once SecretSpec has signed in and started Vector (asyla #1935).
HOLDER_HEALTH = {"emporia-collector": "http://127.0.0.1:9108/healthz'", "scrape-proxy": "http://127.0.0.1:9119/healthz'",
                 "loki-gateway": '["CMD", "/loki-gateway", "healthcheck"]',
                 "alert-relay": "http://127.0.0.1:9101/healthz >/dev/null",
                 "prometheus-write-gateway": '["CMD", "/loki-gateway", "healthcheck"]',
                 "pushgateway-gateway": '["CMD", "/loki-gateway", "healthcheck"]',
                 "vector": "wget -q -O- http://127.0.0.1:9598/metrics >/dev/null"}
# The holders that sign in through theOrg's SecretSpec entrypoint (vector-secretspec/spiffe-entrypoint.sh at
# 14476a2c), not by the program's own OPENBAO_IDENTITY: an init reaps for SecretSpec, the profile names the
# record, and the push password is never in the container's environment (the entrypoint refuses to start then).
SECRETSPEC_HOLDERS = {"vector": ("init: true", "VECTOR_SECRETSPEC_PROFILE: d06", "LOKI_TLS: system")}


def signs_in_by_spiffe(svc: str, block: list[str]) -> bool:
    """Whether compose service SVC's block signs in by its SPIFFE identity the way that holder does."""
    if svc in SECRETSPEC_HOLDERS:
        return (all(ln in block for ln in SECRETSPEC_HOLDERS[svc]) and "OPENBAO_IDENTITY: spiffe" not in block
                and not any("LOKI_PUSH_PASSWORD" in ln or "TOKEN" in ln for ln in block))
    return "OPENBAO_IDENTITY: spiffe" in block


# The holders whose row d05's table may still lack, each with the merge request that adds it: d05's table and this
# app change in separate merge requests (asyla #1935). Only their own table checks are skipped; any other holder
# missing from the table fails. Remove an entry once that merge request is on master.
PENDING_ROWS = {"vector": "asyla-hosts !29"}


@functools.lru_cache(maxsize=None)
def spiffe_table() -> tuple[dict, frozenset]:
    """d05's holder table (hostid/spiffe-roles.json), or the file D05_SPIFFE_ROLES names (secrets-vault's
    policies/hubs/spiffe-roles.json, say, before d05's copy has a new holder), and the holders of PENDING_ROWS
    that it lacks, whose table checks the callers skip (one skip line each)."""
    import json
    table = json.loads(Path(os.environ.get("D05_SPIFFE_ROLES")
                            or REPO / "d05/apps/workload-identity/hostid/spiffe-roles.json").read_text())
    have = {(h["host"], h["stack"], h["service"]) for h in table["holders"]}
    skipped = frozenset(s for s in HOLDERS if s in PENDING_ROWS and ("d06", "observability", s) not in have)
    for s in sorted(skipped):
        print(f"skip  d05's spiffe-roles.json has no holder d06/observability/{s} yet ({PENDING_ROWS[s]} adds it): "
              f"{s}'s cases that read it are skipped (merge {PENDING_ROWS[s]} first, or set D05_SPIFFE_ROLES to a "
              "table that has it)")
    return table, skipped
PROMETHEUS_AT = {9090: "prometheus-1", 9107: "prometheus-trends-1"}   # the container whose start counts too

# do_verify's contacts, stubbed: $EXPECTED are the services, all healthy but those in $BAD, which are in
# $STATE. The checks of other services pass and, like each query, are recorded in $STUB/queries; alert-relay
# reads $RELAY. The query $LATE has no series until a sleep (recorded too).
# What else is asked is in files of "KEY<tab>ANSWER" lines, and a key without a line cannot be read:
# $STUB/pins (the image compose.yml names for a service), $STUB/runs (the image a container was made from),
# $STUB/started (the start, for exactly those containers) and $STUB/answers (a Prometheus's value, for exactly
# "PORT query=...": another port or query has no series).
VERIFY_STUBS = r'''
look() {
  local k v
  while IFS=$'\t' read -r k v; do
    if [ "$k" = "$2" ]; then echo "$v"; return 0; fi
  done < "$STUB/$1"
  return 1
}
service_image() { look pins "$1"; }
docker() {
  if [ "$#" -eq 4 ] && [ "$1 $2 $3" = "inspect -f {{.Config.Image}}" ] && look runs "$4"; then return 0; fi
  echo; return 1
}
VERIFY_WAIT_S="${WAIT:-0}" SCRAPE_GRACE_S="${GRACE:-0}" ALERT_EMAIL_TO="" ALERT_WATCHDOG_PING="" OBSERVABILITY_TAG=latest
info() { echo "[INFO] $*"; }
warn() { echo "[WARN] $*" >&2; }
is_replica() { [ -n "${REPLICA:-}" ]; }
not_deployed() { :; }
expected_services() { echo "$EXPECTED"; }
service_state() {
  if [[ " ${BAD:-} " == *" $1 "* ]]; then echo "$STATE"
  elif [[ " $EXPECTED " == *" $1 "* ]]; then echo "running healthy"; else echo missing; fi
}
sleep() { echo sleep >> "$STUB/queries"; command sleep 0.2; }
for f in check_self_probes check_stack_targets check_theorg_rules check_vector_signin check_vector_logs check_vector_sink \
    check_gateway check_watchdog check_delivery; do
  eval "$f() { echo $f >> \"\$STUB/queries\"; }"
done
relay_held() { echo "$RELAY"; }
relay_login() {
  if [ -n "${RELAY_LATE:-}" ] && ! grep -q '^sleep$' "$STUB/queries"; then echo; return; fi
  echo "${RELAY_LOGIN-openbao_login=1 mode=spiffe}"
}
started_at() { look started "$*"; }
curl() {
  local v="" a q=""
  case "${*: -1}" in
    */-/healthy) return 0 ;;
    */alertmanagers) echo '{"data":{"activeAlertmanagers":[1]}}'; return 0 ;;
    */metrics) echo 'docker_container_running{name="x"} 1'; return 0 ;;
    */runtimeinfo) echo '{"data":{"storageRetention":"10GiB"}}'; return 0 ;;
  esac
  for a in "$@"; do
    if [[ "$a" =~ ^http://127\.0\.0\.1:([0-9]+)/api/v1/query$ ]]; then q="${BASH_REMATCH[1]} ${*: -1}"; fi
  done
  printf '%s\n' "$q" >> "$STUB/queries"
  if [ "$q" != "${LATE:-}" ] || grep -q '^sleep$' "$STUB/queries"; then v="$(look answers "$q")" || v=""; fi
  if [ -z "$v" ]; then echo '{"data":{"result":[]}}'; else echo "{\"data\":{\"result\":[{\"value\":[0,\"$v\"]}]}}"; fi
}
'''


def hex_count(text: str, value: str) -> int:
    """How often the hex VALUE is in TEXT whole, not as a part of a longer hex run: a placeholder commit of
    zeros is not counted again inside its digest of zeros."""
    import re
    return len(re.findall(rf"(?<![0-9a-f]){re.escape(value)}(?![0-9a-f])", text))


def spiffe_cases() -> list[bool]:
    """The holders, the services that sign in by their SPIFFE identity (asyla #1811, #1835): each one's
    compose block and pin; `images`, `digests`, `image-id` and `up`, each run whole with docker and
    hostname fakes on PATH; and verify, in a heal and not, do_verify run offline. Nothing but verify
    without OBSERVABILITY_HEAL waits for a holder or fails because of one."""
    import json
    import re
    compose = (dr.HERE / "compose.yml").read_text()
    script = dr.HERE / "observability.sh"
    sh = script.read_text()
    vol, registry = "workload-identity-agent-socket", "gitea.asyla.org"
    holders = shell_words(sh, "SPIFFE_HOLDERS")   # in the order of their starts; compose.yml's may be another
    names = re.findall(r"^  ([a-z-]+):$", compose.split("\nvolumes:\n")[0], re.M)
    blocks = {s: service_block(compose, s) for s in names}
    ref = {s: next(ln.removeprefix("image: ") for ln in b if ln.startswith("image: ")) for s, b in blocks.items()}
    pin = {s: ref[s] for s in holders}
    spiffe, skipped = spiffe_table()
    readers, replica = shell_words(sh, "VAULT_READERS"), shell_words(sh, "REPLICA_SERVICES")
    out = [
        check("spiffe: SPIFFE_HOLDERS are deploy_role.py's HOLDERS, the services that sign in by spiffe, and each has "
              "its readings here",
              holders == list(HOLDERS) and len(set(holders)) == len(holders)
              and set(holders) == {s for s, b in blocks.items() if signs_in_by_spiffe(s, b)} == set(HOLDER_READS)
              == {s for s, b in blocks.items() if any(ln.startswith("OPENBAO_SPIFFE_ROLE: ") for ln in b)},
              repr(holders)),
        check("spiffe: no service depends on a holder",
              [(s, h) for s, b in blocks.items() for h in holders if s != h and any(ln in (f"{h}:", f"- {h}") for ln in b)] == []),
        check("spiffe: no holder is a vault reader or a replica service",
              bool(replica) and not set(holders) & set(readers + replica), repr((readers, replica))),
        check("spiffe: every theOrg image but the holders' follows OBSERVABILITY_TAG, also a gateway's that is no holder",
              {s for s, r in ref.items() if r == f"{registry}/theorg/observability-loki-gateway:${{OBSERVABILITY_TAG:?}}"}
              == {c for c, *_ in GATEWAYS if c not in holders} and len(GATEWAYS) == 3 and all(r.endswith(":${OBSERVABILITY_TAG:?}") and "@" not in r for s, r in ref.items()
                  if s not in holders and r.startswith(f"{registry}/"))
              and sum(r.startswith(f"{registry}/theorg/") for s, r in ref.items() if s not in holders) > 2, repr(ref)),
        check("spiffe: the holders alone mount the agent's socket directory, from the external volume",
              {s for s, b in blocks.items() if any(vol in ln for ln in b)} == set(holders)
              and f"\n  {vol}:\n    external: true\n" in compose.split("\nvolumes:\n")[1].split("\nnetworks:\n")[0]
              and shell_words(sh, "SOCKET_VOLUME") == [vol]),
    ]
    files = {p.name: p.read_text() for p in dr.HERE.iterdir() if p.is_file()}
    for svc, block in ((s, blocks[s]) for s in holders):
        m = re.fullmatch(re.escape(f"{registry}/theorg/{holder_repo(svc)}") + r":([0-9]{14})@(sha256:[0-9a-f]{64})", pin[svc])
        rows = [h for h in spiffe["holders"] if (h["host"], h["stack"], h["service"]) == ("d06", "observability", svc)]
        role = [ln.removeprefix("OPENBAO_SPIFFE_ROLE: ") for ln in block if ln.startswith("OPENBAO_SPIFFE_ROLE: ")]
        health = [ln for ln in block if ln.startswith("test: ")]
        out += [
            check(f"spiffe: {svc}'s image is pinned, repo:<14 digits>@sha256:<64 hex>", bool(m), pin[svc]),
            # Holders may be pinned at one tag, each with a digest of its own; holders of one repository (the
            # gateways) share one pin, so its digest is in each of their image: lines and nowhere else.
            check(f"spiffe: {svc}'s pin is written in one place in the app's folder, its image: line in compose.yml",
                  bool(m) and {n: t.count(m[2]) for n, t in files.items() if m[2] in t}
                  == {"compose.yml": sum(r == pin[svc] for r in pin.values())}
                  and {n: c for n, t in files.items() if (c := hex_count(t, m[1]))}
                  == {"compose.yml": sum(f":{m[1]}@" in r for r in pin.values())}),
            check(f"spiffe: {svc} signs in by spiffe with one role, and has no wrapped token",
                  signs_in_by_spiffe(svc, block) and len(role) == 1
                  and not any("WRAPPED_TOKEN" in ln for ln in block), repr(block)),
            check(f"spiffe: {svc} mounts the socket directory read-only", f"- {vol}:/run/spire/agent/public:ro" in block,
                  repr(block)),
            # vector's /metrics is its health check (HOLDER_HEALTH); every other holder's asks its /healthz.
            check(f"spiffe: {svc}'s health check is its own ({'Vector metrics' if svc in SECRETSPEC_HOLDERS else '/healthz'})",
                  [HOLDER_HEALTH[svc] in ln for ln in health] == [True]
                  and (svc in SECRETSPEC_HOLDERS or not any("/metrics" in ln for ln in block)), repr(block)),
        ]
        if svc not in skipped:
            out.append(check(f"spiffe: {svc}'s role is its own in spiffe-roles.json",
                             len(rows) == 1 and role == [rows[0]["role"]] and rows[0]["role"] in spiffe["roles"]["spiffe"],
                             repr((role, rows))))
    apps = [a["name"] for a in bh.load_spec("d06")["app"]]
    out.append(check("spiffe: d06/host.toml has workload-identity-agent before observability",
                     apps.index("workload-identity-agent") < apps.index("observability"), repr(apps)))

    real = {s: r.replace("${OBSERVABILITY_TAG:?}", "latest") for s, r in ref.items()}
    conf = {"services": {s: {"image": r} for s, r in real.items()}}
    here = {r: {"id": digest("id", r), "repo_digests": []} for r in real.values()}
    up_vol, up_env = ["volume inspect " + vol], {v: "" for v in token_vars(sh).values()}

    def run(*args: str, host: str = "d06", images: dict = here, volume: bool = True,
            pull: str = PULL, **env: str) -> tuple[int, str, str, list[str], bool]:
        with tempfile.TemporaryDirectory() as d:
            stub = Path(d)
            (stub / "bin").mkdir()
            for name, body in {"docker": SPIFFE_DOCKER, "hostname": f"#!/bin/sh\necho {host}\n", "timeout": TIMEOUT}.items():
                (stub / "bin" / name).write_text(body)
                (stub / "bin" / name).chmod(0o755)
            (stub / "config").write_text(json.dumps(conf))
            (stub / "images").write_text(json.dumps(images))
            if volume:
                (stub / "volume").write_text("")
            p = REAL_RUN(["bash", str(script), *args], capture_output=True, text=True, timeout=120, stdin=subprocess.DEVNULL,
                         env={"PATH": f"{stub / 'bin'}:{os.environ['PATH']}", "HOME": d, "STUB": d,
                              "DOCKER_DL": str(stub / "dl"), "OBSERVABILITY_REGISTRY_PULL_TOKEN": pull, **env})
            calls = (stub / "calls").read_text().splitlines() if (stub / "calls").exists() else []
            return p.returncode, p.stdout, p.stderr, calls, (stub / "volume").exists()

    def starts(calls: list[str]) -> list[str]:
        return [c[c.index(" up -d ") + 1:] for c in calls if " up -d " in c]

    def pulls(calls: list[str]) -> list[str]:
        return [c for c in calls if c.startswith("pull ") or c.endswith(" pull")]

    def first_up(*tokened: str) -> str:
        """do_up's first start on d06: every service but the holders and the vault readers not in TOKENED."""
        return " ".join(["up -d --wait --wait-timeout 300 --remove-orphans",
                         *(s for s in names if s not in holders and (s not in readers or s in tokened))])

    def holder_ups(but: list[str] = ()) -> list[str]:
        """Then each holder by itself, in SPIFFE_HOLDERS' order, not those in BUT."""
        return [f"up -d --no-deps {s}" for s in holders if s not in but]

    def without(*svcs: str) -> dict:
        """The images on the host without those of the services SVCS."""
        return {r: i for r, i in here.items() if r not in {real[s] for s in svcs}}

    # The holders of each image alone (the gateways share loki-gateway's pin, so its image goes missing for all of
    # them), then all together.
    shared = {}
    for s in holders:
        shared.setdefault(pin[s], []).append(s)
    some = [(" and ".join(svcs), svcs) for svcs in shared.values()] + [("every holder", holders)]

    def images_of(svcs: list[str]) -> list[str]:
        """The images of the holders SVCS, each once, in SPIFFE_HOLDERS' order."""
        return list(dict.fromkeys(pin[s] for s in svcs))

    # images: a pinned one only when it is absent; every `latest` one each time.
    latest = sorted({r for s, r in real.items() if r.startswith(f"{registry}/theorg/") and s not in holders})
    for who, absent in [("none", []), *some]:
        rc, so, se, calls, _ = run("images", images=without(*absent))
        pulled = sorted(c.removeprefix("pull --quiet ") for c in calls if c.startswith("pull "))
        out.append(check(f"spiffe images: of the pinned images only an absent one is pulled ({who}); each latest one is; "
                         "all are listed", rc == 0 and pulled == sorted([*latest, *images_of(absent)])
                         and so.split() == sorted(set(real.values())), repr((rc, pulled, so, se))))

    # digests: REF as compose.yml has it, with the digests of its own repository only.
    loki = real["loki"]
    other, lokis = digest("other"), digest("loki")
    repo = {s: r.split("@")[0].rsplit(":", 1)[0] for s, r in pin.items()}
    rc, so, se, calls, _ = run("digests", pull="", images={
        **{r: {"id": digest("id", s), "repo_digests": [f"elsewhere.example/theorg/x@{other}", f"{repo[s]}@{r.split('@')[1]}",
                                                       f"{repo[s]}-two@{other}"]} for s, r in pin.items()},
        loki: {"id": digest("id2"), "repo_digests": [f"{loki.rsplit(':', 1)[0]}@{lokis}"]}})
    lines = so.splitlines()
    out.append(check("spiffe digests: each repo:tag@sha256 gives its repository's digest, not another repository's; a "
                     "latest one its own; an absent one -; no pull",
                     rc == 0 and all(f"{r} {r.split('@')[1]}" in lines for r in pin.values())
                     and f"{loki} {lokis}" in lines and f"{real['alertmanager']} -" in lines
                     and len(lines) == len(set(real.values())) and not any("pull" in c for c in calls), repr((rc, so, se))))

    # image-id: one line, or exit 1 (never 2, an older script's answer) with a line on stderr.
    for svc in holders:
        rc, so, se, calls, _ = run("image-id", svc, pull="")
        out.append(check(f"spiffe image-id: {svc}: the id of exactly compose's reference, one line, no pull, no token",
                         rc == 0 and so == here[pin[svc]]["id"] + "\n" and se == ""
                         and [c for c in calls if not c.startswith("compose ")] == [f"image inspect -f {{{{.Id}}}} {pin[svc]}"]
                         and not any(c.endswith(("pull", "up")) for c in calls), repr((rc, so, se, calls))))
    for name, args, images, needle in (
            ("an unknown service", ["no-such"], here, "compose.yml has no service no-such"),
            *((f"{s}'s absent image", [s], without(s), f"no image {pin[s]} on this host") for s in holders),
            *((f"{s}'s id of another form", [s], {**here, pin[s]: {"id": "sha256:12", "repo_digests": []}},
               f"no image {pin[s]} on this host") for s in holders),
            ("no service", [], here, "takes one service name"),
            ("two services", [holders[0], "loki"], here, "takes one service name")):
        rc, so, se, calls, _ = run("image-id", *args, images=images, pull="")
        out.append(check(f"spiffe image-id: {name} is exit 1 with one line, nothing on stdout",
                         rc == 1 and so == "" and needle in se and se.count("\n") == 1
                         and not any(c.startswith("pull") for c in calls), repr((rc, so, se, calls))))
    rc, so, se, _, _ = run("no-such-switch")
    out.append(check("spiffe image-id: an unknown switch is still exit 2 with the usage, which names image-id",
                     rc == 2 and "image-id <service>" in se, repr((rc, se[:200]))))

    # up: no token at all still starts every holder; the volume first, and only when it is absent.
    for name, volume, want in (("absent: made before the start", False, [*up_vol, "volume create " + vol]),
                               ("here: left as it is", True, up_vol)):
        rc, so, se, calls, there = run("up", volume=volume, **up_env)
        ups = [i for i, c in enumerate(calls) if " up -d " in c]
        vols = [i for i, c in enumerate(calls) if c.startswith("volume ")]
        out.append(check(f"spiffe up: the volume {name}", rc == 0 and [calls[i] for i in vols] == want and there
                         and len(ups) == 1 + len(holders) and max(vols) < ups[0], repr((rc, calls, se))))
        out.append(check("spiffe up: with no wrapped token it starts every service but the vault readers and the "
                         f"holders, then each holder by itself (volume {name.split(':')[0]})",
                         starts(calls) == [first_up(), *holder_ups()], repr(starts(calls))))

    # up: nothing about a holder stops the rest, another holder included. Since asyla #1849 no service has a token
    # (token_var maps none, so TOKEN and EVERY are UP_ENV, empty): a heal and a build start the same.
    token, every = dict(up_env), {v: "stand-in" for v in up_env}
    full = [first_up(*token_vars(sh)), *holder_ups()]
    rc, so, se, calls, _ = run("up", **token)
    out.append(check("spiffe up: the rest starts first, the holders after it; nothing is pulled",
                     rc == 0 and starts(calls) == full and pulls(calls) == [] and not any(s in se for s in holders),
                     repr((rc, starts(calls), se))))
    out.append(check("spiffe up: the holders' starts alone have a time limit, 120 s each, and are run_compose's command",
                     [c for c in calls if c.startswith("timeout ")]
                     == [f"timeout -k 10 120: compose -f {dr.HERE}/compose.yml --project-directory {dr.HERE} {u}"
                         for u in holder_ups()], repr(calls)))
    for who, svcs in some:
        if token:   # a token in the environment, so no pull: none is left to set since asyla #1849
            rc, so, se, calls, _ = run("up", images=without(*svcs), **token)
            out.append(check(f"spiffe up: with a token and no image of {who} the rest starts, that is left as it is, "
                             "with a warning that names the deploy, exit 0",
                             rc == 0 and starts(calls) == [full[0], *holder_ups(svcs)] and pulls(calls) == []
                             and [s for s in holders if f"[WARN] {s}: no image {pin[s]} on this host" in se] == svcs
                             and se.count("deploy without --installed") == len(svcs)
                             and "[ERROR]" not in se, repr((rc, starts(calls), pulls(calls), se))))
        for name, code in (("failing", 17), ("ended by the time limit", 124)):
            for heal in ({}, {"OBSERVABILITY_HEAL": "1"}):
                rc, so, se, calls, _ = run("up", FAIL_CALLS=json.dumps({f" {u}": code for u in holder_ups()
                                                                        if u.split()[-1] in svcs}), **token, **heal)
                out.append(check(f"spiffe up: the start of {who} {name} is a warning, the others start, exit 0"
                                 f"{' (heal)' if heal else ''}",
                                 rc == 0 and starts(calls) == full and [s for s in holders if (
                                     f"[WARN] {s}: docker compose up failed or took more than 120 s") in se] == svcs,
                                 repr((rc, starts(calls), se))))
        for name, env, pull, want_pulls, want_ups in (
                ("the pull token pulls that alone, then starts it", {"PULL_ADDS": "1"}, PULL, svcs, holder_ups()),
                ("a pull that fails is a warning", {"FAIL_CALLS": json.dumps({"pull --quiet": 1})}, PULL, svcs, holder_ups(svcs)),
                ("no pull token: nothing is pulled", {}, "", [], holder_ups(svcs))):
            rc, so, se, calls, _ = run("up", images=without(*svcs), pull=pull, **up_env, **env)
            out.append(check(f"spiffe up: no wrapped token and only the image of {who} missing: {name}",
                             rc == 0 and pulls(calls) == [f"pull --quiet {r}" for r in images_of(want_pulls)]
                             and starts(calls) == [first_up(), *want_ups]
                             and [s for s in holders if f"[WARN] pulling {pin[s]} failed" in se]
                             == (svcs if "FAIL_CALLS" in env else [])
                             and se.count("[WARN] pulling ") == (len(images_of(svcs)) if "FAIL_CALLS" in env else 0),
                             repr((rc, pulls(calls), starts(calls), se))))
        rc, so, se, calls, _ = run("restart", images=without(*svcs), **every)   # `down` would remove a running holder
        out.append(check(f"spiffe restart: the image of {who} missing: refused before down, and named",
                         rc == 1 and [s for s in holders if pin[s] in se] == svcs and "not taking the stack down" in se
                         and starts(calls) == [] and not any(" down" in c for c in calls), repr((rc, calls[-3:], se))))
    if token:   # as above: no token is left to set since asyla #1849
        rc, so, se, calls, _ = run("up", images=without("loki", *holders), **token)
        out.append(check("spiffe up: with a token and another image missing too it refuses, and names only that one",
                         rc == 1 and starts(calls) == [] and pulls(calls) == []
                         and se.rstrip().endswith(f"Missing: {real['loki']}"), repr((rc, starts(calls), se))))
    rc, so, se, calls, _ = run("up", FAIL_CALLS=json.dumps({" up -d --wait ": 17}), **token)
    out.append(check("spiffe up: the first start failing keeps its exit code, and the holders are started all the same",
                     rc == 17 and starts(calls) == full, repr((rc, starts(calls), se))))
    rc, so, se, calls, there = run("up", volume=False, FAIL_CALLS=json.dumps({"volume create": 1, " up -d --no-deps ": 1}), **token)
    out.append(check("spiffe up: a volume that cannot be made is a warning, the rest starts, exit 0",
                     rc == 0 and not there and starts(calls) == full and f"[WARN] cannot create volume {vol}" in se,
                     repr((rc, starts(calls), se))))
    rc, so, se, calls, _ = run("up", images=without("loki", *holders), **up_env)
    out.append(check("spiffe up: no wrapped token and another image missing: the whole pull, as before",
                     rc == 0 and [c.split()[-1] for c in pulls(calls)] == ["pull"], repr((rc, pulls(calls), se))))
    rc, so, se, calls, _ = run("up", images=without(*holders), FAIL_CALLS=json.dumps({"config --format json": 1}), **up_env)
    out.append(check("spiffe up: images missing, and which are the holders' cannot be read: stops, pulls and starts "
                     "nothing (not the whole pull, which moves every latest)",
                     rc == 1 and pulls(calls) == [] and starts(calls) == [] and "[ERROR] docker compose config failed" in se,
                     repr((rc, pulls(calls), starts(calls), se))))
    rc, so, se, calls, _ = run("restart", **every)
    steps = [c.split("--project-directory ")[1].split(" ", 1)[1] for c in calls if " down" in c or " up -d " in c]
    out.append(check("spiffe restart: with every image: down, the rest, each holder",
                     rc == 0 and steps == ["down --remove-orphans", first_up(*readers), *holder_ups()], repr((rc, steps, se))))

    for name, pull, want_rc, want_pulls in (("pulls all, as before", PULL, 0, ["pull"]),
                                            ("without the pull token refuses, as before", "", 1, [])):
        rc, so, se, calls, _ = run("up", host="test01", images=without(*holders), pull=pull, **up_env)
        out.append(check(f"spiffe up: a replica with the holders' images missing {name}",
                         rc == want_rc and [c.split()[-1] for c in pulls(calls)] == want_pulls
                         and len(starts(calls)) == 1 - want_rc, repr((rc, pulls(calls), starts(calls), se))))
    rc, so, se, calls, there = run("up", host="test01", volume=False, **up_env)
    out.append(check("spiffe up: a replica makes no volume and starts no holder",
                     rc == 0 and not there and not any(c.startswith("volume ") for c in calls)
                     and [c.split("--remove-orphans ")[1].split() for c in calls if " up -d " in c] == [replica],
                     repr((rc, calls, se))))

    # verify: each holder's HOLDER_READS, all from samples after the start of the containers involved.
    funcs = "\n".join(shell_function(sh, n) for n in (
        "is_holder", "is_heal", "prom_values", "fresh", "trends_up", "emporia_held", "scrape_proxy_held", "wait_ready",
        "wait_reading", "holder_reading", "service_failed", "check_tokened", "check_relay_login", "check_holder_images", "check_emporia", "check_scrape_proxy", "do_verify"))
    consts = "\n".join(re.findall(r"^(?:EMPORIA_WANT|SPIFFE_HOLDERS)=.*$", sh, re.M))
    good_relay = "delivery_ping_url=1 loki_password=1 vikunja_token=1"
    started, queried = {}, {}   # containers -> a start of their own; (holder, label) -> its query
    for svc in holders:
        for label, _, _, port, fn, sel in HOLDER_READS[svc]:
            since = started.setdefault(f"{svc}-1 {PROMETHEUS_AT[port]}", f"{1000 + len(started)}.000")
            queried[svc, label] = f"{port} query={fn}({sel} and timestamp({sel}) > {since})"

    def reading(svc: str, **change: str) -> str:
        """The holder SVC's readings as verify prints them, with CHANGE (label: value, "" for no series)."""
        return " ".join(f"{label}={change.get(label, good) or 'none'}" for label, good, *_ in HOLDER_READS[svc])

    def table(rows: dict) -> str:
        return "".join(f"{k}\t{v}\n" for k, v in rows.items() if v)

    def verify(change: dict = {}, heal: bool = False, expected: str = " ".join([*holders, "loki"]),
               pins: dict = {}, runs: dict = {}, **env: str) -> tuple[int, str, str, list[str]]:
        """do_verify with everything good but CHANGE ((holder, label): value), PINS and RUNS (holder: the image
        compose.yml names, and its container's; "": cannot be read) and the stubs' variables ENV."""
        good = {(s, label): value for s in holders for label, value, *_ in HOLDER_READS[s]}
        with tempfile.TemporaryDirectory() as stub:
            for name, rows in (("answers", {queried[k]: v for k, v in {**good, **change}.items()}), ("started", started),
                               ("pins", {**pin, **pins}), ("runs", {f"{s}-1": r for s, r in {**pin, **runs}.items()})):
                Path(stub, name).write_text(table(rows))
            p = REAL_RUN(["bash", "-c", f"set -euo pipefail\n{consts}\n{VERIFY_STUBS}\n{funcs}\ndo_verify"],
                         env={"PATH": os.environ["PATH"], "STUB": stub, "EXPECTED": expected, "RELAY": good_relay,
                              **({"OBSERVABILITY_HEAL": "1"} if heal else {}), **env},
                         capture_output=True, text=True, timeout=60)
            return p.returncode, p.stdout, p.stderr, Path(stub, "queries").read_text().splitlines()

    for heal in (False, True):
        rc, so, se, queries = verify(heal=heal)
        out.append(check("spiffe verify: every holder's readings good pass; each is from after the start, and after every "
                         f"other check{' (heal)' if heal else ''}",
                         rc == 0 and se == "" and all(reading(s) in so for s in holders)
                         and all(f"[INFO] {s}: runs the image compose.yml names, {pin[s]}\n" in so for s in holders)
                         and f"services running and healthy: {' '.join(holders)} loki\n" in so
                         and queries == ["check_self_probes", "check_stack_targets", "check_theorg_rules",
                                         "check_vector_signin", "check_vector_logs", "check_vector_sink",
                                         "check_gateway", "check_watchdog", "check_delivery",
                                         *queried.values()], repr((rc, so, se, queries))))
    for svc, label, bad in ((s, label, b) for s in holders for label, _, bads, *_ in HOLDER_READS[s] for b in bads):
        name, got = f"{svc}'s {label} {bad or '(no series)'}", reading(svc, **{label: bad})
        rc, so, se, _ = verify({(svc, label): bad})
        out.append(check(f"spiffe verify: {name} fails, and it alone",
                         rc == 1 and re.findall(r"^\[ERROR\] .*", se, re.M)[1:] == ["[ERROR] verify failed"]
                         and se.startswith(f"[ERROR] {svc}: ") and f"'{got}'" in se
                         and all(reading(s) in so for s in holders if s != svc), repr((rc, so, se))))
        rc, so, se, _ = verify({(svc, label): bad}, heal=True)
        out.append(check(f"spiffe verify: {name} is a warning in a heal",
                         rc == 0 and se.startswith(f"[WARN] {svc}: ") and se.count("\n") == 1 and f"'{got}'" in se
                         and "verify OK" in so, repr((rc, so, se))))

    # A holder that `up` could not recreate: the old container runs, signed in, with every reading good.
    for svc in holders:
        mine, tagged, now = repo[svc], pin[svc].split("@")[0], f"compose.yml's '{pin[svc]}'"
        for name, pinned, runs, got in (
                ("latest", pin[svc], f"{mine}:latest", f"'{mine}:latest', not {now}"),
                ("another pin", pin[svc], f"{mine}:{'d' * 40}@{digest('old')}", f"'{mine}:{'d' * 40}@{digest('old')}', not {now}"),
                ("the pin's tag at another digest", pin[svc], f"{tagged}@{digest('old')}", f"'{tagged}@{digest('old')}', not {now}"),
                ("the pin's tag with no digest", pin[svc], tagged, f"'{tagged}', not {now}"),
                ("an image that cannot be read", pin[svc], "", f"'unknown', not {now}"),
                ("the pin, but compose.yml cannot be read", "", pin[svc], f"'{pin[svc]}', not compose.yml's 'unknown'"),
                ("an image that cannot be read, nor compose.yml", "", "", "'unknown', not compose.yml's 'unknown'")):
            rc, so, se, _ = verify(pins={svc: pinned}, runs={svc: runs})
            out.append(check(f"spiffe verify: {svc} running {name} fails, with every reading good",
                             rc == 1 and f"[ERROR] {svc}: runs the image {got}" in se and all(reading(s) in so for s in holders)
                             and "verify failed" in se, repr((rc, so, se))))
            rc, so, se, _ = verify(pins={svc: pinned}, runs={svc: runs}, heal=True)
            out.append(check(f"spiffe verify: {svc} running {name} is a warning in a heal",
                             rc == 0 and f"[WARN] {svc}: runs the image {got}" in se and "[ERROR]" not in se
                             and "verify OK" in so, repr((rc, so, se))))

    # A holder's state: a heal neither waits for it nor fails; without the variable both, as any service.
    for who, svcs in some:
        left = " ".join([*(s for s in holders if s not in svcs), "loki"])
        for state in ("missing", "running unhealthy", "running starting", "restarting unhealthy"):
            # Nothing is asked of a holder that is missing; the others are read all the same.
            asked = [q for (s, _), q in queried.items() if state != "missing" or s not in svcs]
            rc, so, se, queries = verify(BAD=" ".join(svcs), STATE=state, WAIT="3")
            out.append(check(f"spiffe verify: {who} {state} is waited for and fails",
                             rc == 1 and [s for s in holders if f"[ERROR] {s}: {state}\n" in se] == svcs and "sleep" in queries
                             and "running and healthy" not in so and [q for q in queries if " query=" in q] == asked,
                             repr((rc, so, se, queries))))
            rc, so, se, queries = verify(BAD=" ".join(svcs), STATE=state, WAIT="1", heal=True)
            out.append(check(f"spiffe verify: {who} {state} is a warning in a heal, not waited for, and not in the "
                             "list of the healthy ones",
                             rc == 0 and [s for s in holders if f"[WARN] {s}: {state} " in se] == svcs and "[ERROR]" not in se
                             and "sleep" not in queries and f"services running and healthy: {left}\n" in so
                             and [q for q in queries if " query=" in q] == asked, repr((rc, so, se, queries))))
        rc, so, se, queries = verify(BAD=" ".join(svcs), STATE="missing", OBSERVABILITY_HEAL="0")
        out.append(check(f"spiffe verify: only OBSERVABILITY_HEAL=1 is a heal ({who} missing)",
                         rc == 1 and [s for s in holders if f"[ERROR] {s}: missing\n" in se] == svcs, repr((rc, se))))

    # A reading that comes late: without the variable it has SCRAPE_GRACE_S of its own, in a heal one reading.
    for (svc, label), query in queried.items():
        rc, so, se, queries = verify(LATE=query, GRACE="5")
        out.append(check(f"spiffe verify: {svc}'s {label} that comes late passes, also with the shared wait used up",
                         rc == 0 and "sleep" in queries and all(reading(s) in so for s in holders), repr((rc, so, se, queries))))
        rc, so, se, queries = verify(LATE=query, GRACE="5", WAIT="5", heal=True)
        out.append(check(f"spiffe verify: {svc}'s {label} that comes late is one reading and a warning in a heal",
                         rc == 0 and "sleep" not in queries and f"'{reading(svc, **{label: ''})}'" in se
                         and se.startswith(f"[WARN] {svc}: ") and [q for q in queries if " query=" in q] == list(queried.values()),
                         repr((rc, so, se, queries))))

    # Any other service is waited for and fails verify, in a heal too.
    for heal in (False, True):
        for name, env, needle in (("loki unhealthy", {"BAD": "loki", "STATE": "running unhealthy"}, "[ERROR] loki: running unhealthy"),):
            rc, so, se, queries = verify(heal=heal, WAIT="3", **env)
            out.append(check(f"spiffe verify: {name} {'is waited for and ' if 'BAD' in env else ''}fails{' in a heal' if heal else ''}",
                             rc == 1 and needle in se and "verify failed" in se
                             and (queries[0] == "sleep") == ("BAD" in env), repr((rc, so, se, queries))))
        # alert-relay, a holder since asyla #1849: its secrets and its SPIFFE login (127.0.0.1:9111) fail verify,
        # and in a heal are one reading and a warning.
        for name, env, needle in (
                ("without a secret", {"RELAY": good_relay.replace("token=1", "token=0")}, "alert_relay_secret_present reads"),
                ("with no login", {"RELAY_LOGIN": "openbao_login=0 mode=spiffe"},
                 "alert_relay_openbao_login_current reads 'openbao_login=0 mode=spiffe'"),
                ("signed in by a wrapped token", {"RELAY_LOGIN": "openbao_login=1 mode=wrapped"},
                 "alert_relay_openbao_login_current reads 'openbao_login=1 mode=wrapped'"),
                ("with no login gauge", {"RELAY_LOGIN": ""}, "alert_relay_openbao_login_current reads 'nothing'")):
            rc, so, se, queries = verify(heal=heal, WAIT="1", **env)
            out.append(check(f"spiffe verify: alert-relay {name} "
                             + ("is one reading and a warning in a heal" if heal else "fails"),
                             (rc == 0 and f"[WARN] alert-relay: {needle}" in se and "[ERROR]" not in se and "sleep" not in queries
                              and "verify OK" in so) if heal else
                             (rc == 1 and f"[ERROR] alert-relay: {needle}" in se and "verify failed" in se),
                             repr((rc, so, se, queries))))
        rc, so, se, queries = verify(heal=heal, RELAY_LATE="1", GRACE="5", WAIT="5")
        out.append(check("spiffe verify: alert-relay's login that comes late "
                         + ("is one reading and a warning in a heal" if heal else "passes"),
                         (rc == 0 and "sleep" not in queries and "[WARN] alert-relay: alert_relay_openbao_login_current" in se)
                         if heal else (rc == 0 and "sleep" in queries and se == ""), repr((rc, so, se, queries))))
        rc, so, se, queries = verify(heal=heal, expected="loki", REPLICA="1")
        out.append(check(f"spiffe verify: a replica has no holder and reads nothing of one{' (heal)' if heal else ''}",
                         rc == 0 and se == "" and not any("query=" in q for q in queries), repr((rc, so, se, queries))))
    return out


def placeholder_cases() -> list[bool]:
    """A pin of zeros is a placeholder written before theOrg published the image (asyla #1849):
    compose_pins stops on a zero tag or a zero digest, and main stops before any contact, in a
    deploy and in a heal (--installed) alike. The real functions, not the stand-in compose."""
    out, real_reg = [], "gitea.asyla.org"
    zero_tag = f"{real_reg}/theorg/observability-alert-relay:{'0' * 14}@sha256:{'6' * 64}"
    zero_digest = f"{real_reg}/theorg/observability-alert-relay:{PIN_TAG}@sha256:{'0' * 64}"
    with tempfile.TemporaryDirectory() as d:
        f = Path(d) / "compose.yml"
        for name, ref in (("a zero tag", zero_tag), ("a zero digest", zero_digest)):
            f.write_text(f"services:\n  alert-relay:\n    image: {ref}\n")
            out.append(stops(f"placeholder: compose_pins on a pin with {name} stops, nothing minted",
                             "placeholder pin", lambda: REAL_COMPOSE_PINS(f, real_reg)))
            for argv in ([], ["--installed"]):
                saved = (dr.compose_pins, dr.compose_images, bh.load_spec)
                dr.compose_pins = lambda compose, registry: REAL_COMPOSE_PINS(f, registry)
                dr.compose_images = lambda compose: REAL_COMPOSE_IMAGES(f)
                bh.load_spec = lambda host: SPEC
                try:
                    rc, printed = quiet(lambda argv=argv: with_pull_env(lambda: dr.main(argv)))
                except AssertionError as e:   # _no_contact: main went on past the pin
                    rc, printed = None, str(e)
                finally:
                    dr.compose_pins, dr.compose_images, bh.load_spec = saved
                out.append(check(f"placeholder: main {' '.join(argv) or '(deploy)'} with {name} stops before any "
                                 "contact, exit 1",
                                 rc == 1 and "placeholder pin" in printed and "nothing minted" in printed,
                                 repr((rc, printed))))
    if ZERO_PIN in REAL_COMPOSE.read_text():
        out.append(stops("placeholder: this repo's compose.yml, while it holds the placeholder, stops",
                         "placeholder pin", lambda: REAL_COMPOSE_PINS(REAL_COMPOSE, real_reg)))
    return out


PRECHECK_PW = "stand-in-loki-push"   # the password SecretSpec would give the precheck's script


def precheck_docker_run(cmd: str) -> list[str]:
    """The `docker run` words of precheck_run_command's remote script (`bash -c BODY`)."""
    words = shlex.split(cmd)
    assert words[:2] == ["bash", "-c"], words[:2]
    line = next(ln for ln in words[2].splitlines() if " docker run " in ln)
    return shlex.split(line)


def precheck_local(status: str, with_pw: bool = True, log: str | None = None) -> tuple[int, str, dict]:
    """PRECHECK_SCRIPT run here under dash (as Debian's /bin/sh), with wget, base64 and date stubbed on
    PATH: wget records its argv, the body it posts and its config, and answers STATUS in its log (as
    Debian's wget -S writes it: the answer's status line indented), or writes LOG as its whole log."""
    if log is None:
        log = f"--  https://x/\nHTTP request sent, awaiting response... \n  HTTP/1.1 {status} X\n  Content-Length: 0\n"
    with tempfile.TemporaryDirectory() as d:
        dd = Path(d)
        tmpfs, stubs, rec = dd / "tmpfs", dd / "bin", dd / "rec"
        for p in (tmpfs, stubs, rec):
            p.mkdir()
        py = sys.executable
        (stubs / "wget").write_text(f"""#!{py}
import shutil, sys
from pathlib import Path
rec = Path({str(rec)!r})
args = sys.argv[1:]
(rec / "argv").write_text("\\n".join(args))
opt = lambda name: next(a.split("=", 1)[1] for a in args if a.startswith(name + "="))
shutil.copy(opt("--config"), rec / "wgetrc")
shutil.copy(opt("--post-file"), rec / "body")
log = args[args.index("-o") + 1]
status = {status!r}
Path(log).write_text({log!r})
sys.exit(0 if status.startswith("2") else 8)
""")
        (stubs / "base64").write_text(f"#!{py}\nimport base64, sys\nassert sys.argv[1:] == ['-w0']\n"
                                      "sys.stdout.write(base64.b64encode(sys.stdin.buffer.read()).decode())\n")
        (stubs / "date").write_text("#!/bin/sh\necho 1700000000000000000\n")
        for s in ("wget", "base64", "date"):
            (stubs / s).chmod(0o755)
        env = {"PATH": f"{stubs}:/usr/bin:/bin", "LOKI_ADDRESS": "loki.example:443"}
        if with_pw:
            env["LOKI_PUSH_PASSWORD"] = PRECHECK_PW
        r = REAL_RUN(["/bin/dash", "-c", dr.precheck_script(str(tmpfs))], env=env, capture_output=True, text=True,
                     stdin=subprocess.DEVNULL, timeout=60)
        got = {n: (rec / n).read_text() for n in ("argv", "wgetrc", "body") if (rec / n).exists()}
        got["left"] = sorted(p.name for p in tmpfs.iterdir())
        return r.returncode, r.stdout + r.stderr, got


def vector_precheck_cases() -> list[bool]:
    """--vector-precheck (asyla #1935): what it sends to d06, the container's script run here, and its
    verdicts. Every SSH call is a stand-in."""
    out, real_reg = [], "gitea.asyla.org"
    compose, script = dr.HERE / "compose.yml", dr.HERE / "observability.sh"
    env = dr.precheck_env(compose, script)
    out.append(check("precheck: compose.yml's vector environment for the sign-in and the push, resolved",
                     env == {"LOKI_TLS": "system", "LOKI_ADDRESS": "loki.asyla.org:443",
                             "OPENBAO_ADDR": "https://vault.asyla.org",
                             "OPENBAO_SPIFFE_ROLE": "spiffe-observability-vector", "VECTOR_SECRETSPEC_PROFILE": "d06"},
                     repr(env)))
    image = dr.precheck_image(compose, real_reg)
    out.append(check("precheck: the image is compose.yml's vector pin (observability-vector-spiffe)",
                     "/theorg/observability-vector-spiffe:" in image and "@sha256:" in image, image))
    cmd = dr.precheck_run_command(image, env)
    run = precheck_docker_run(cmd)
    labels = [run[i + 1] for i, w in enumerate(run) if w == "--label"]
    out.append(check("precheck: exactly vector's three compose labels (SPIRE's selectors)",
                     labels == ["com.docker.compose.project=observability", "com.docker.compose.service=vector",
                                "com.docker.compose.oneoff=False"], repr(labels)))
    out.append(check("precheck: --rm, --pull never, its own name (never vector-1), the socket read-only, observability-net",
                     "--rm" in run and run[run.index("--pull") + 1] == "never"
                     and run[run.index("--name") + 1] == "observability-vector-precheck"
                     and run[run.index("-v") + 1] == "workload-identity-agent-socket:/run/spire/agent/public:ro"
                     and run[run.index("--network") + 1] == "observability_observability-net"
                     and run.count("-v") == 1 and "vector-1" not in run, repr(run)))
    out.append(check("precheck: the image's own entrypoint runs, vector-entrypoint.sh replaced from stdin",
                     run[run.index("--entrypoint") + 1] == "/bin/sh" and run[-3] == image and run[-2] == "-c"
                     and run[-1] == "cat > /usr/local/bin/vector-entrypoint.sh && chmod 0755 "
                                   "/usr/local/bin/vector-entrypoint.sh && exec /usr/local/bin/vector-spiffe-entrypoint.sh"
                     and '["/usr/local/bin/vector-spiffe-entrypoint.sh"]' in cmd, repr(run[-4:])))
    out.append(check("precheck: no secret on the command line: no password, no token, no LOKI_PUSH_PASSWORD",
                     "LOKI_PUSH_PASSWORD" not in cmd and PULL not in cmd and PRECHECK_PW not in cmd
                     and sorted(run[i + 1].split("=")[0] for i, w in enumerate(run) if w == "-e") == sorted(env)))
    out.append(check("precheck: a stale container of its name goes first, and on any exit",
                     cmd.count('docker rm -f "$name"') == 2 and "trap " in cmd))
    for what, body in (("run", cmd), ("pull", dr.precheck_pull_command(SPEC, image, real_reg)),
                       ("rollback", dr.ROLLBACK_COMMAND + "ref")):
        r = REAL_RUN(["bash", "-n", "-c", shlex.split(body)[2]], capture_output=True, text=True,
                     stdin=subprocess.DEVNULL, timeout=30)
        out.append(check(f"precheck: the {what} command is bash", r.returncode == 0, r.stderr))
    sc = dr.precheck_script()
    out.append(check("precheck: the test line's forwarder is the precheck's, never vector-1's own",
                     '"vector-observability-precheck"' in sc and 'forwarder="vector-observability"' not in sc
                     and '"forwarder":"vector-observability"' not in sc and "/run/precheck" in sc))

    rc, said, got = precheck_local("204")
    body = json.loads(got.get("body", "{}"))
    header = got.get("wgetrc", "").removeprefix("header = Authorization: Basic ").strip()
    out.append(check("precheck script: 204 passes, one line with the precheck's labels",
                     rc == 0 and said == "precheck-login: ok\nprecheck-push: 204\n"
                     and body["streams"][0]["stream"] == {"forwarder": "vector-observability-precheck", "job": "precheck"}
                     and len(body["streams"][0]["values"]) == 1, f"{rc} {said!r} {body!r}"))
    out.append(check("precheck script: basic auth as vector-observability from a config file, never on argv; "
                     "that file is gone after",
                     base64.b64decode(header).decode() == f"vector-observability:{PRECHECK_PW}"
                     and PRECHECK_PW not in got.get("argv", "") and header not in got.get("argv", "")
                     and "https://loki.example:443/loki/api/v1/push" in got.get("argv", "")
                     and "--max-redirect=0" in got.get("argv", "") and PRECHECK_PW not in said
                     and "wgetrc" not in got["left"], repr(got.get("argv"))))
    rc, said, _ = precheck_local("401")
    out.append(check("precheck script: 401 fails with the status", rc != 0 and said.endswith(
        "precheck-push: FAIL 401 (wget exit 8)\n"), f"{rc} {said!r}"))
    rc, said, _ = precheck_local("204", log="  HTTP/2 204 \n  date: x\n")
    out.append(check("precheck script: an indented HTTP/2 204 passes", rc == 0 and said.endswith(
        "precheck-push: 204\n"), f"{rc} {said!r}"))
    rc, said, _ = precheck_local("204", log="HTTP/1.1 100 Continue\n  HTTP/1.1 204 No Content\n")
    out.append(check("precheck script: the last status line counts (100, then 204: passes)",
                     rc == 0 and said.endswith("precheck-push: 204\n"), f"{rc} {said!r}"))
    rc, said, _ = precheck_local("204", log="  HTTP/1.1 204 No Content\n  HTTP/1.1 401 Unauthorized\n")
    out.append(check("precheck script: the last status line counts (204, then 401: fails)",
                     rc != 0 and said.endswith("precheck-push: FAIL 401 (wget exit 0)\n"), f"{rc} {said!r}"))
    for what, log in (("an empty log", ""), ("no status line", "HTTP request sent, awaiting response... Read error\n"),
                      ("a status not at a line's start", "x HTTP/1.1 204 No Content\n"),
                      ("a status of two digits", "  HTTP/1.1 20 X\n")):
        rc, said, _ = precheck_local("204", log=log)
        out.append(check(f"precheck script: {what} fails closed, even with wget's exit 0",
                         rc != 0 and said.endswith("precheck-push: FAIL none (wget exit 0)\n"), f"{rc} {said!r}"))
    rc, said, got = precheck_local("204", with_pw=False)
    out.append(check("precheck script: no password from SecretSpec fails before any push",
                     rc != 0 and said.startswith("precheck-login: FAIL") and "argv" not in got, f"{rc} {said!r}"))

    ref = f"{real_reg}/theorg/observability-vector:latest"
    old_id = "sha256:" + "4" * 64
    seen = {}

    def fake(target, cmd, **kw):
        seen.setdefault("calls", []).append((target, cmd, kw.get("stdin")))
        if "docker pull" in cmd:
            return Done(0, "present\n")
        if "docker inspect" in cmd and "vector-1" in cmd:
            return seen.get("rollback", Done(0, f"running: {old_id} {ref}\nref: {old_id}\n"))
        if "docker run" in cmd:
            return seen.get("run", Done(0, "precheck-login: ok\nprecheck-push: 204\n"))
        raise AssertionError(cmd[:80])

    def go(**answers) -> tuple[int, str]:
        seen.clear()
        seen.update(answers)
        bh.ssh = fake
        try:
            return quiet(lambda: with_pull_env(lambda: dr.main(["--vector-precheck"])))
        finally:
            bh.ssh = _no_contact

    rc, printed = go()
    calls = seen["calls"]
    out.append(check("precheck: all pass: exit 0, one line per check",
                     rc == 0 and "precheck (1) login+read: ok (OpenBao login as spiffe-observability-vector: ok; record "
                                 "hubs/asyla/own/loki-clients/vector-observability: read, password set)" in printed
                     and "precheck (2) push: 204 " in printed
                     and f"precheck (3) rollback image: present {old_id} ({ref}" in printed, printed))
    out.append(check("precheck: d06 only, three calls; the pull token over the pull's stdin alone; the script over the run's",
                     [c[0] for c in calls] == ["d06"] * 3 and calls[0][2] == PULL + "\n"
                     and "OBSERVABILITY_REGISTRY_PULL_TOKEN" in calls[0][1]
                     and all(PULL not in c[1] for c in calls) and calls[1][2] is None
                     and calls[2][2] == dr.precheck_script() and PULL not in printed, repr([c[1][:60] for c in calls])))
    rc, printed = go(run=Done(5, "precheck-login: ok\nprecheck-push: FAIL 401 (wget exit 8)\n"))
    out.append(check("precheck: a 401 fails (2), exit 1",
                     rc == 1 and "precheck (1) login+read: ok" in printed
                     and "precheck (2) push: FAIL 401 (wget exit 8)" in printed, printed))
    rc, printed = go(run=Done(1, "", "vector-spiffe: no JWT-SVID from the SPIRE agent\nBAO_JWT=eyJx.y.z\n"))
    out.append(check("precheck: a failed sign-in fails (1), and (2) is not run; no JWT shown",
                     rc == 1 and "precheck (1) login+read: FAIL OpenBao login as spiffe-observability-vector" in printed
                     and "vector-spiffe: no JWT-SVID" in printed and "eyJ" not in printed
                     and "precheck (2) push: FAIL not run" in printed, printed))
    rc, printed = go(rollback=Done(0, f"running: {old_id} {ref}\nref: missing\n"))
    out.append(check("precheck: the rollback image missing fails (3)",
                     rc == 1 and f"precheck (3) rollback image: FAIL {ref} is not on d06" in printed, printed))
    rc, printed = go(rollback=Done(0, f"running: {old_id} {image}\nref: {old_id}\n"))
    out.append(check("precheck: vector-1 already on another image fails (3)",
                     rc == 1 and "precheck (3) rollback image: FAIL vector-1 runs" in printed, printed))
    try:
        with contextlib.redirect_stderr(io.StringIO()):
            dr.main(["--vector-precheck", "--installed"])
        out.append(check("precheck: --installed is refused", False, "no exit"))
    except SystemExit as e:
        out.append(check("precheck: --installed is refused", e.code == 2))
    return out


with tempfile.TemporaryDirectory() as d:
    sh = Path(d) / "observability.sh"
    sh.write_text(f'x=1\nOBSERVABILITY_TAG="${{OBSERVABILITY_TAG_OVERRIDE:-{TAG}}}"\n')
    tag_ok = dr.stack_tag(sh) == TAG
    sh.write_text('x=1\nOBSERVABILITY_TAG="${OBSERVABILITY_TAG_OVERRIDE:-latest}"\n')
    tag_latest = dr.stack_tag(sh) == "latest"
    sh.write_text('OBSERVABILITY_TAG="latest"\n')
    tag_bad = stops("tag: a line without the override form stops", "no OBSERVABILITY_TAG", lambda: dr.stack_tag(sh))
    sh.write_text('OBSERVABILITY_TAG="${OBSERVABILITY_TAG_OVERRIDE:-v1.2}"\n')
    tag_other = stops("tag: a tag that is neither latest nor a sha stops", "no OBSERVABILITY_TAG",
                      lambda: dr.stack_tag(sh))
    # deploy-<40 hex>: the older pin form, still accepted (asyla #2224, #2395).
    sh.write_text(f'x=1\nOBSERVABILITY_TAG="${{OBSERVABILITY_TAG_OVERRIDE:-deploy-{TAG}}}"\n')
    try:
        tag_deploy = dr.stack_tag(sh)
    except dr.Stop as e:
        tag_deploy = f"stopped: {e}"
    tag_deploy_bad = []
    for bad_tag in (f"deploy-{TAG[:12]}", f"deploy-{TAG}0", "deploy-latest", f"deploy-{TAG}.{'1' * 12}", "deploy-"):
        sh.write_text(f'OBSERVABILITY_TAG="${{OBSERVABILITY_TAG_OVERRIDE:-{bad_tag}}}"\n')
        tag_deploy_bad.append(stops(f"tag: {bad_tag} stops, and the message names the form", "|deploy-<40-hex sha>}",
                                    lambda: dr.stack_tag(sh)))

results = [
    check("tag: a sha default (a pin) is read", tag_ok),
    check("tag: a deploy-<40-hex sha> default (a pin) is read, as the whole tag", tag_deploy == f"deploy-{TAG}", tag_deploy),
    *tag_deploy_bad,
    check("tag: latest is read", tag_latest),
    tag_bad,
    tag_other,
    check("tag: this repo's observability.sh follows latest", dr.stack_tag(dr.HERE / "observability.sh") == "latest"),
    check("identities: plain kv= paths, one --identity each",
          dr.identity_args([("a", "A_T", ["r1", "r2"]), ("b", "B_T", ["r3"])])
          == ["--identity", "component=a,env=A_T,kv=secret/hubs/asyla/r1,kv=secret/hubs/asyla/r2",
              "--identity", "component=b,env=B_T,kv=secret/hubs/asyla/r3"]),
    check("identities: a secret/ record is a full path, passed through unchanged",
          dr.identity_args([("a", "A_T", ["r1", "secret/v2/x/y"])])
          == ["--identity", "component=a,env=A_T,kv=secret/hubs/asyla/r1,kv=secret/v2/x/y"]),
    stops("identities: one with no record stops (take its line out instead)", "no KV record",
          lambda: dr.identity_args([("a", "A_T", [])])),
    check("identities: the list is empty: every service that reads OpenBao is a holder (asyla #1849)",
          dr.IDENTITIES == [], repr(dr.IDENTITIES)),
    *gateway_cases(),
    *gateways_cases(),
    check("identities: every record is a plain name or an own/ path under the hub's KV, or a full secret/ "
          "path, none with #",
          all(r and "#" not in r and ("/" not in r or r.startswith(("secret/", "own/")))
              and all(s and s not in (".", "..") for s in r.split("/"))
              for _, _, rs in dr.IDENTITIES for r in rs)),
    stops("spec: an identity whose variable build_host would not send stops", "start_env_optional lacks",
          lambda: dr.check_spec({**SPEC, "app": [{**SPEC["app"][0], "start_env_optional": OBS_TOKENS[:-1]}]},
                                TOKENED)),
    stops("spec: two identities with one variable stop", "each component once",
          lambda: dr.check_spec(SPEC, [("a", OBS_TOKENS[0], ["r"]), ("b", OBS_TOKENS[0], ["r"])])),
    d06_spec_case(),
    *relay_records_cases(),
    *alert_test_cases(),
    *vector_logs_cases(),
    *vector_sink_cases(),
    *data_dirs_cases(),
    *gateway_check_cases(),
    *service_state_cases(),
    *stack_targets_cases(),
    *prometheus_files_cases(),
    *spiffe_cases(),
    check("start: --only apps, or late for an after_external app",
          dr.start_argv(SPEC)[4:6] == ["--only", "apps"]
          and dr.start_argv({**SPEC, "app": [{**SPEC["app"][0], "after_external": True}]})[4:6] == ["--only", "late"]),
    *pull_cases(),
    *verify_cases(),
    *run_start_cases(),
    *main_cases(),
    *holder_cases(),
    *budget_cases(),
    *pin_cases(),
    *placeholder_cases(),
    *heal_cases(),
    *wanted_cases(),
    *given_token_cases(),
    *digests_cases(),
    *installed_cases(),
    *tool_cases(),
    *redirect_cases(),
    *registry_cases(),
    *vector_precheck_cases(),
]
print("all cases passed" if all(results) else f"{results.count(False)} case(s) failed")
sys.exit(0 if all(results) else 1)
