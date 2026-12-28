#!/usr/bin/env python3
"""Offline test of d03/apps/breeding-research/breeding_research_holder.py (asyla #2272, personal #2290):
two holders (intake-page, then intake-backend); it refuses an unpinned image, the zero placeholder pin and
an image id that is not its pin's digest; the plan for add, only and deploy, what each step sends where and
in which order, and each Stop; only's verify needs each bot check's OK line (asyla #2410) whenever compose.yml
sets that service's Turnstile key; sheet-deploy, intake-sheet's alone (asyla #2472); and research-deploy,
dog-research's alone (asyla #2579). No SSH and no network: build_host.ssh is replaced by a stand-in that answers
per command and records each call; deploy's start is `breeding-research.sh intake-up` over that same
stand-in (no build_host.py, no value); any subprocess.run fails the test. compose.yml is a temporary one
with fixture pins (COMPOSE patched). The harness is test_d06_living_ops_holder.py's.

    python3 scripts/tests/test_d03_breeding_research_holder.py
"""
from __future__ import annotations

import contextlib
import io
import json
import os
import re
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "d03/apps/breeding-research"))
import breeding_research_holder as bh_  # noqa: E402

bh = bh_.build_host
SCRIPT = "~/scripts/d03/apps/breeding-research/breeding-research.sh"
D05 = "WORKLOAD_IDENTITY_LOCK_WAIT=60 ~/scripts/d05/apps/workload-identity/workload-identity.sh"
SID = "spiffe://theorg.asyla.org/d03/breeding-research/intake-page"
BSID = "spiffe://theorg.asyla.org/d03/breeding-research/intake-backend"
IID = "sha256:" + "a" * 64                     # the page pin's digest, and so its image id on d03
BIID = "sha256:" + "d" * 64                    # the backend pin's digest
WANT = "gitea.asyla.org/personal/breeding-research:" + "c" * 40 + "@" + IID
BWANT = "gitea.asyla.org/personal/breeding-research@" + BIID   # no tag, as compose.yml's backend line
ZERO = "sha256:" + "0" * 64
# sheet-deploy's (asyla #2472): the Sheets job, in compose.yml only where a test adds it (SHEET_TEXT).
SSID = "spiffe://theorg.asyla.org/d03/breeding-research/intake-sheet"
SIID = "sha256:" + "e" * 64
SWANT = "gitea.asyla.org/personal/breeding-research:" + "f" * 40 + "@" + SIID
SHEET_TEXT = f"  intake-sheet:\n    # the dog-info Sheets job\n    image: {SWANT}\nvolumes:\n"
SHEET_OK = "[INFO] intake-sheet logged in to OpenBao by its SPIFFE identity and its database password is there"
SHEET_UP_OUT = "[INFO] intake-sheet and its relay started\n"
# research-deploy's (asyla #2579): the "Dog research" Sheet's job; RESEARCH_TEXT goes before SHEET_TEXT.
RSID = "spiffe://theorg.asyla.org/d03/breeding-research/dog-research"
RIID = "sha256:" + "b" * 64
RWANT = "gitea.asyla.org/personal/breeding-research:" + "9" * 40 + "@" + RIID
RESEARCH_TEXT = f"  dog-research:\n    # the Dog research Sheet's job\n    image: {RWANT}\n"
RESEARCH_OK = "[INFO] dog-research logged in to OpenBao by its SPIFFE identity and its database password is there"
RESEARCH_UP_OUT = "[INFO] dog-research started\n"
OK =bh_.VERIFY_OKS["intake-page"]
BOK = bh_.VERIFY_OKS["intake-backend"]
OK_LINE = f"{OK} (saving ready; started 2026-12-15T12:00:00Z; image {IID})"
BOK_LINE = f"{BOK} (secrets ready; started 2026-12-15T12:00:00Z; image {BIID})"
VERIFY_OUT = (f"[INFO] intake-page healthy on compose.yml's image {IID} (started 2026-12-15T12:00:00Z)\n{OK_LINE}\n"
              f"[INFO] intake-backend healthy on compose.yml's image {BIID} (started 2026-12-15T12:00:00Z)\n"
              f"{BOK_LINE}\n")
INTAKE_UP_OUT = "[INFO] Recreating intake-backend and intake-page alone on compose.yml's pins (--no-deps)\n"
# d03/host.toml's start values (start_env and start_env_optional): the test sets the first, and none may
# be sent or printed (deploy needs none).
START_NAMES = ("BREEDING_RESEARCH_PG_PASSWORD", "BREEDING_RESEARCH_OFA_PASSWORD", "BREEDING_RESEARCH_DOGS_GLOBAL_PASSWORD",
               "BREEDING_RESEARCH_INTAKE_PASSWORD", "BREEDING_RESEARCH_INTAKE_BACKEND_KEY")
PG_VALUE = "stub"


# The bot check (asyla #2410): intake-verify's line for each service whose key compose.yml sets.
TS_OK = bh_.TURNSTILE_OKS["intake-page"]
TS_BOK = bh_.TURNSTILE_OKS["intake-backend"]
TS_BOK_LINE = f"{TS_BOK} (http://intake-backend:8090/healthz from inside intake-page: turnstile 'on')"
TS_OK_LINE = f"{TS_OK} (https://dsf-intake.asyla.org/healthz: HTTP 200, turnstile 'on')"
TS_VERIFY_OUT = VERIFY_OUT + f"{TS_BOK_LINE}\n{TS_OK_LINE}\n"


def compose_text(image: str | None, backend: str | None = BWANT, turnstile: tuple[str, ...] = ()) -> str:
    """TURNSTILE: the services whose bot check key is set (the backend's as a list entry, the page's as a
    mapping one, so both forms are read)."""
    def line(i):
        return f"    image: {i}\n" if i is not None else "    container_name: x\n"
    bkey = ("      - INTAKE_TURNSTILE_SECRET_KV=secret/hubs/asyla/own/x#value\n"
            if "intake-backend" in turnstile else "")
    pkey = "      INTAKE_TURNSTILE_SITEKEY: 0x4AAAAAAAstub\n" if "intake-page" in turnstile else ""
    return ("services:\n  postgres:\n    image: postgres:17\n"
            "  breeding-research:\n    image: gitea.asyla.org/personal/breeding-research:latest\n"
            f"  intake-backend:\n    # the page's backend\n{line(backend)}    environment:\n"
            "      - INTAKE_BACKEND_SECRETS=spiffe\n" + bkey
            + f"  intake-page:\n    # the dog-info page\n{line(image)}    environment:\n      INTAKE_SECRETS: spiffe\n"
            f"{pkey}volumes:\n  x:\n")


def _no_contact(*a, **kw):
    raise AssertionError(f"the test reached out: {a[:1]}")


subprocess.run = _no_contact


class FakeSSH:
    """build_host.ssh's stand-in: ANSWERS maps a marker in the command to (rc, stdout, stderr); the
    first marker found wins (dict order); every call is kept as (host, command, stdin, stream, timeout)."""

    def __init__(self, answers):
        self.answers, self.calls = answers, []

    def __call__(self, host, command, stdin=None, timeout=1800, check=True, stream=False):
        self.calls.append((host, command, stdin, stream, timeout))
        for marker, (rc, out, err) in self.answers.items():
            if marker in command:
                if isinstance(rc, type) and issubclass(rc, BaseException):
                    raise rc(command, timeout)
                return subprocess.CompletedProcess([host, command], rc, out if not stream else None,
                                                   err if not stream else None)
        raise AssertionError(f"unexpected ssh {host}: {command}")


class BreedingResearchHolderTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.compose = Path(self.tmp.name) / "compose.yml"
        self.compose.write_text(compose_text(WANT))
        self.real_ssh, self.real_compose = bh.ssh, bh_.COMPOSE
        bh_.COMPOSE = self.compose

    def tearDown(self):
        bh.ssh, bh_.COMPOSE = self.real_ssh, self.real_compose
        self.tmp.cleanup()

    def run_main(self, argv, answers, env=None):
        """main(ARGV) with ssh answered by ANSWERS; the calls in order. Any subprocess.run fails."""
        fake = FakeSSH(answers)
        bh.ssh = fake
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.dict(os.environ):
            for n in START_NAMES:
                os.environ.pop(n, None)
            os.environ.update({START_NAMES[0]: PG_VALUE} if env is None else env)
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
                rc = bh_.main(argv)
        self.assertNotIn(PG_VALUE, out.getvalue() + err.getvalue(), "the start value was printed")
        for host, command, stdin, _, _ in fake.calls:
            self.assertNotIn(PG_VALUE, command, "the start value was on a command line")
            self.assertIsNone(stdin, "a value went over SSH")
        return rc, out.getvalue(), err.getvalue(), fake.calls

    def ok_answers(self, how):
        first = {"add": [(" images", (0, f"postgres:17\n{BWANT}\n{WANT}\n", "[INFO] Pulling x\n"))],
                 "only": [(" intake-verify", (0, VERIFY_OUT, ""))],
                 "deploy": [(" images", (0, f"{BWANT}\n{WANT}\n", "")), (" intake-up", (0, INTAKE_UP_OUT, "")),
                            (" intake-verify", (0, VERIFY_OUT, ""))]}[how]
        return {**dict(first), " image-id intake-page": (0, IID + "\n", ""),
                " image-id intake-backend": (0, BIID + "\n", ""), " holder-image ": (0, "", "")}

    def one_error(self, err, step):
        errors = [ln for ln in err.splitlines() if ln.startswith("[ERROR]")]
        self.assertEqual(len(errors), 1, err)
        self.assertTrue(errors[0].startswith(f"[ERROR] {step}"), errors[0])
        return errors[0]

    # ---- constants and the pins
    def test_constants(self):
        self.assertEqual((bh_.HOST, bh_.APP, bh_.SERVICES, bh_.HOLDER_HOST, bh_.HOLDER_APP),
                         ("d03", "breeding-research", ("intake-page", "intake-backend"), "d05",
                          "workload-identity"))
        self.assertEqual(bh_.SHEET, "intake-sheet")
        self.assertEqual(bh_.RESEARCH, "dog-research")
        self.assertEqual(bh_.SPIFFE_IDS, {"intake-page": SID, "intake-backend": BSID, "intake-sheet": SSID,
                                          "dog-research": RSID})
        self.assertEqual(bh_.HOLDER_LOCK_WAIT, 60)
        self.assertEqual(bh_.HOLDER_TIMEOUT, {"add": 285, "only": 90})
        self.assertEqual((bh_.IMAGES_TIMEOUT, bh_.IMAGE_ID_TIMEOUT, bh_.INTAKE_UP_TIMEOUT, bh_.VERIFY_TIMEOUT),
                         (900, 60, 300, 480))
        self.assertEqual(bh_.COMPOSE, self.compose)
        self.assertEqual(self.real_compose, REPO / "d03/apps/breeding-research/compose.yml")

    def test_spiffe_ids_are_d05s(self):
        roles = json.loads((REPO / "d05/apps/workload-identity/hostid/spiffe-roles.json").read_text())
        for svc, sid in (("intake-page", SID), ("intake-backend", BSID), ("intake-sheet", SSID),
                         ("dog-research", RSID)):
            with self.subTest(service=svc):
                mine = [h for h in roles["holders"]
                        if (h["host"], h["stack"], h["service"]) == ("d03", "breeding-research", svc)]
                if not mine:
                    self.skipTest(f"d05's holder table (theOrg secrets-vault render) does not list "
                                  f"d03/breeding-research/{svc} yet: holder-image would refuse it")
                self.assertEqual([h["spiffe_id"] for h in mine], [sid])

    def test_verify_ok_lines_and_wait_are_breeding_research_shs(self):
        text = (REPO / "d03/apps/breeding-research/breeding-research.sh").read_text()
        self.assertIn(f'VERIFY_INTAKE_OK="{OK}"', text)
        self.assertIn(f'VERIFY_BACKEND_OK="{BOK}"', text)
        self.assertIn('echo "$VERIFY_INTAKE_OK (', text)
        self.assertIn('echo "$VERIFY_BACKEND_OK (', text)
        wait = int(re.search(r'INTAKE_WAIT_S="\$\{BREEDING_RESEARCH_INTAKE_WAIT_S:-(\d+)\}"', text).group(1))
        self.assertGreater(bh_.VERIFY_TIMEOUT, wait + 60)

    def test_pins_read_each_services_image(self):
        self.assertEqual(bh_.pins(), {"intake-page": WANT, "intake-backend": BWANT})
        self.assertEqual(list(bh_.pins()), ["intake-page", "intake-backend"])
        self.assertEqual((bh_.pin_digest(WANT), bh_.pin_digest(BWANT)), (IID, BIID))
        bare = "gitea.asyla.org/personal/breeding-research@sha256:" + "b" * 64
        self.compose.write_text(compose_text(bare))
        self.assertEqual(bh_.pin("intake-page"), bare)

    def test_real_compose_has_both_services_pinned_or_zero(self):
        # The repo's compose.yml: each intake line is a digest pin (real or the zero placeholder).
        for svc in bh_.SERVICES:
            with self.subTest(service=svc):
                try:
                    bh_.pin(svc, self.real_compose)
                except bh_.Stop as e:
                    self.assertIn("zero placeholder", str(e))

    def test_zero_placeholder_is_refused(self):
        for page, backend, who in (
                ("gitea.asyla.org/personal/breeding-research:" + "0" * 40 + "@" + ZERO, BWANT, "intake-page"),
                ("gitea.asyla.org/personal/breeding-research:" + "0" * 40 + "@" + IID, BWANT, "intake-page"),
                ("gitea.asyla.org/personal/breeding-research:" + "c" * 40 + "@" + ZERO, BWANT, "intake-page"),
                (WANT, "gitea.asyla.org/personal/breeding-research@" + ZERO, "intake-backend")):
            with self.subTest(page=page, backend=backend):
                self.compose.write_text(compose_text(page, backend))
                with self.assertRaises(bh_.Stop) as cm:
                    bh_.pins()
                self.assertIn(f"the {who} image", str(cm.exception))
                self.assertIn("zero placeholder", str(cm.exception))
                for argv in (["deploy"], ["only", "--dry-run"]):
                    rc, out, err, calls = self.run_main(argv, self.ok_answers("deploy"))
                    self.assertEqual((rc, calls), (1, []))
                    self.assertIn("zero placeholder", self.one_error(err, "compose.yml"))

    def test_unpinned_or_other_image_stops(self):
        for image in ("gitea.asyla.org/personal/breeding-research:latest",
                      "gitea.asyla.org/personal/breeding-research:" + "c" * 40,
                      "gitea.asyla.org/personal/breeding-research@sha256:" + "a" * 63,
                      "gitea.asyla.org/personal/breeding-research@sha256:" + "A" * 64,
                      "gitea.asyla.org/personal/breeding-research:main@" + IID,
                      "gitea.asyla.org/personal/other:" + "c" * 40 + "@" + IID,
                      "docker.io/personal/breeding-research@" + IID,
                      "", None):
            for svc in bh_.SERVICES:
                with self.subTest(image=image, service=svc):
                    self.compose.write_text(compose_text(image) if svc == "intake-page"
                                            else compose_text(WANT, image))
                    with self.assertRaises(bh_.Stop) as cm:
                        bh_.pins()
                    self.assertIn(bh_.PIN_FORM, str(cm.exception))
                    self.assertIn(f"the {svc} image", str(cm.exception))

    def test_unpinned_contacts_nothing(self):
        self.compose.write_text(compose_text(WANT, "gitea.asyla.org/personal/breeding-research:latest"))
        for argv in (["add"], ["only"], ["deploy"], ["deploy", "--dry-run"]):
            with self.subTest(argv=argv):
                rc, out, err, calls = self.run_main(argv, self.ok_answers("deploy"))
                self.assertEqual((rc, calls), (1, []))
                self.assertIn("not pinned by registry digest", self.one_error(err, "compose.yml"))

    def test_another_services_image_is_not_read(self):
        other = "gitea.asyla.org/personal/breeding-research:" + "d" * 40 + "@sha256:" + "e" * 64
        self.compose.write_text(f"services:\n  breeding-research:\n    image: {other}\n  intake-page:\n"
                                "    image: gitea.asyla.org/personal/breeding-research:latest\n"
                                f"  intake-backend:\n    image: {BWANT}\n")
        with self.assertRaises(bh_.Stop):
            bh_.pin("intake-page")
        self.assertEqual(bh_.pin("intake-backend"), BWANT)

    # ---- dry run
    def steps(self, out):
        return [ln.strip() for ln in out.splitlines() if re.match(r"\s+\d+\. ", ln)]

    def test_dry_run_add(self):
        rc, out, err, calls = self.run_main(["add", "--dry-run"], {}, env={})
        self.assertEqual((rc, calls), (0, []))
        steps = self.steps(out)
        self.assertEqual(len(steps), 5, out)
        self.assertIn(f"d03: {SCRIPT} images (no value", steps[0])
        self.assertIn(f"it must list {WANT} and {BWANT}", steps[0])
        self.assertIn(f"d03: {SCRIPT} image-id intake-page -> <intake-page id>, {IID}", steps[1])
        self.assertIn(f"d03: {SCRIPT} image-id intake-backend -> <intake-backend id>, {BIID}", steps[2])
        self.assertIn(f"d05: {D05} holder-image add {SID} <intake-page id>", steps[3])
        self.assertIn(f"d05: {D05} holder-image add {BSID} <intake-backend id>", steps[4])
        self.assertNotIn("intake-verify", out)
        self.assertIn("DRY RUN: nothing contacted", out)

    def test_dry_run_only(self):
        rc, out, err, calls = self.run_main(["only", "--dry-run"], {}, env={})
        self.assertEqual((rc, calls), (0, []))
        steps = self.steps(out)
        self.assertEqual(len(steps), 5, out)
        self.assertIn(f"d03: {SCRIPT} intake-verify; it must exit 0 and print {OK!r} and {BOK!r}", steps[0])
        self.assertIn(f"{SCRIPT} image-id intake-page", steps[1])
        self.assertIn(f"{SCRIPT} image-id intake-backend", steps[2])
        self.assertIn(f"d05: {D05} holder-image only {SID} <intake-page id>", steps[3])
        self.assertIn(f"d05: {D05} holder-image only {BSID} <intake-backend id>", steps[4])
        self.assertNotIn(" images", out)

    def test_dry_run_only_names_the_bot_check_lines(self):
        self.compose.write_text(compose_text(WANT, turnstile=("intake-backend", "intake-page")))
        rc, out, err, calls = self.run_main(["only", "--dry-run"], {}, env={})
        self.assertEqual((rc, calls), (0, []))
        self.assertIn(f"print {OK!r} and {BOK!r} and {TS_BOK!r} and {TS_OK!r}", self.steps(out)[0])

    def test_dry_run_deploy(self):
        rc, out, err, calls = self.run_main(["deploy", "--dry-run"], {}, env={})
        self.assertEqual((rc, calls), (0, []))
        self.assertTrue(out.startswith("breeding_research_holder.py deploy: intake-page and intake-backend on d03\n"
                                       f"  intake-page: {SID}, image {WANT}\n"
                                       f"  intake-backend: {BSID}, image {BWANT}\n"), out)
        steps = self.steps(out)
        self.assertEqual(len(steps), 11, out)
        self.assertIn(f"add: d03: {SCRIPT} images", steps[0])
        self.assertIn(f"{SCRIPT} image-id intake-page", steps[1])
        self.assertIn(f"{SCRIPT} image-id intake-backend", steps[2])
        self.assertIn(f"holder-image add {SID} <intake-page id>", steps[3])
        self.assertIn(f"holder-image add {BSID} <intake-backend id>", steps[4])
        self.assertIn(f"deploy: d03: {SCRIPT} intake-up (intake-backend and intake-page alone: compose up -d "
                      "--no-deps --pull never intake-backend intake-page; no value)", steps[5])
        self.assertIn(f"only: d03: {SCRIPT} intake-verify", steps[6])
        self.assertIn(f"{SCRIPT} image-id intake-page", steps[7])
        self.assertIn(f"{SCRIPT} image-id intake-backend", steps[8])
        self.assertIn(f"holder-image only {SID} <intake-page id>", steps[9])
        self.assertIn(f"holder-image only {BSID} <intake-backend id>", steps[10])
        self.assertNotIn("build_host.py d03 build --only apps", out)
        self.assertNotIn("start values", out)
        self.assertIn("DRY RUN: nothing contacted", out)

    # ---- add
    def test_add(self):
        rc, out, err, calls = self.run_main(["add"], self.ok_answers("add"), env={})
        self.assertEqual(rc, 0, err)
        self.assertEqual(calls, [
            ("d03", f"{SCRIPT} images", None, False, 900),
            ("d03", f"{SCRIPT} image-id intake-page", None, False, 60),
            ("d03", f"{SCRIPT} image-id intake-backend", None, False, 60),
            ("d05", f"{D05} holder-image add {SID} {IID}", None, True, 285),
            ("d05", f"{D05} holder-image add {BSID} {BIID}", None, True, 285)])
        self.assertIn("3 image(s) ready on d03, the intake-page and intake-backend pins among them", out)
        self.assertIn(f"[INFO] d05 accepts {IID} for the intake-page too", out)
        self.assertIn(f"[INFO] d05 accepts {BIID} for the intake-backend too", out)
        self.assertIn("`breeding_research_holder.py only` once its verify passed", out)
        self.assertNotIn("[ERROR]", err)

    def test_add_images_without_a_pin(self):
        other = "gitea.asyla.org/personal/breeding-research:" + "c" * 40 + "@sha256:" + "b" * 64
        for listed, missing in (("postgres:17\n", "intake-page"), (f"{other}\n{BWANT}\n", "intake-page"),
                                (f"{WANT}-other\n{BWANT}\n", "intake-page"), (f"x {WANT}\n{BWANT}\n", "intake-page"),
                                (f"{WANT}\n", "intake-backend"), (f"{WANT}\n{BWANT}x\n", "intake-backend")):
            with self.subTest(listed=listed):
                answers = self.ok_answers("add")
                answers[" images"] = (0, listed, "")
                rc, out, err, calls = self.run_main(["add"], answers)
                self.assertEqual((rc, len(calls)), (1, 1))
                line = self.one_error(err, "images")
                self.assertIn(f"does not list this repo's {missing}", line)
                self.assertIn("build_host.py d03 build --only bootstrap --apply", line)

    def test_add_images_fails(self):
        answers = self.ok_answers("add")
        answers[" images"] = (1, "", "[ERROR] pulling x failed\n")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual((rc, len(calls)), (1, 1))
        self.assertIn("pulling x failed", err)
        self.assertIn("nothing went to d05", self.one_error(err.replace("[ERROR] pulling", "pulling"), "images"))

    def test_old_tree_on_d03_names_the_bootstrap(self):
        for marker, argv, rc_, text in ((" images", ["add"], 127, "No such file or directory\n"),
                                        (" images", ["add"], 2, "Usage: breeding-research.sh build|...\n"),
                                        (" intake-verify", ["only"], 127, "No such file or directory\n"),
                                        (" image-id intake-page", ["add"], 1, "Usage: breeding-research.sh\n"),
                                        (" image-id intake-backend", ["add"], 1, "Usage: breeding-research.sh\n")):
            with self.subTest(step=marker, rc=rc_):
                answers = self.ok_answers(argv[0])
                answers[marker] = (rc_, "", text)
                rc, out, err, calls = self.run_main(argv, answers)
                self.assertEqual(rc, 1)
                self.assertNotIn("d05", [c[0] for c in calls])
                line = self.one_error(err, {" images": "images", " intake-verify": "verify"}.get(marker, "image-id"))
                self.assertIn("older than this change", line)
                self.assertIn("build_host.py d03 build --only bootstrap --apply", line)

    def test_add_images_timeout(self):
        answers = self.ok_answers("add")
        answers[" images"] = (subprocess.TimeoutExpired, "", "")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual((rc, len(calls)), (1, 1))
        self.assertIn("no end on d03 in 900 s", self.one_error(err, "images"))

    def test_image_id_not_the_pins_digest_stops(self):
        # Each service's id must be its own pin's digest: the other service's digest is refused too.
        for svc, got, pin_d, n in (("intake-page", "sha256:" + "b" * 64, IID, 2), ("intake-page", BIID, IID, 2),
                                   ("intake-backend", "sha256:" + "f" * 64, BIID, 3),
                                   ("intake-backend", IID, BIID, 3)):
            with self.subTest(service=svc, got=got):
                answers = self.ok_answers("add")
                answers[f" image-id {svc}"] = (0, got + "\n", "")
                rc, out, err, calls = self.run_main(["add"], answers)
                self.assertEqual(rc, 1)
                self.assertEqual([c[0] for c in calls], ["d03"] * n)   # nothing to d05, not even the page's
                line = self.one_error(err, f"image-id (breeding-research.sh image-id {svc}")
                self.assertIn(f"{got} is not the {svc} pin's digest {pin_d}", line)
                self.assertIn("nothing went to d05", line)

    def test_image_id_bad_ids(self):
        for bad in ("sha256:abc", "sha256:" + "A" * 64, "", IID + " extra", "img:1"):
            with self.subTest(bad=bad):
                answers = self.ok_answers("add")
                answers[" image-id intake-page"] = (0, bad + "\n", "")
                rc, out, err, calls = self.run_main(["add"], answers)
                self.assertEqual(rc, 1)
                self.assertNotIn("d05", [c[0] for c in calls])
                self.assertIn("bootstrap", self.one_error(err, "image-id (breeding-research.sh image-id intake-page"))

    def test_image_id_fails(self):
        answers = self.ok_answers("add")
        answers[" image-id intake-backend"] = (1, "", "[ERROR] image-id: no image here\n")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual(rc, 1)
        self.assertNotIn("d05", [c[0] for c in calls])
        line = self.one_error(err, "image-id (breeding-research.sh image-id intake-backend")
        self.assertIn("no image here", line)
        self.assertIn("nothing went to d05", line)

    def test_d05_fails(self):
        for rc5, want in ((1, "exit 1"), (2, "build_host.py d05 build --only bootstrap --apply")):
            with self.subTest(rc=rc5):
                answers = {" holder-image add ": (rc5, "", ""), **self.ok_answers("add")}
                rc, out, err, calls = self.run_main(["add"], answers)
                self.assertEqual((rc, len(calls)), (1, 4))   # the page's add failed: not the backend's
                self.assertIn(want, self.one_error(err, "holder-image add intake-page"))
                self.assertNotIn("[INFO] d05 accepts", out)

    def test_d05_fails_on_the_backend(self):
        answers = {f" holder-image add {BSID}": (1, "", ""), **self.ok_answers("add")}
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual((rc, len(calls)), (1, 5))
        self.one_error(err, "holder-image add intake-backend")
        self.assertIn(f"[INFO] d05 accepts {IID} for the intake-page too", out)

    def test_d05_timeout(self):
        answers = self.ok_answers("add")
        answers[" holder-image "] = (subprocess.TimeoutExpired, "", "")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual((rc, len(calls)), (1, 4))
        self.assertIn("no end on d05 in 285 s", self.one_error(err, "holder-image add intake-page"))

    # ---- only
    def test_only(self):
        rc, out, err, calls = self.run_main(["only"], self.ok_answers("only"), env={})
        self.assertEqual(rc, 0, err)
        self.assertEqual(calls, [
            ("d03", f"{SCRIPT} intake-verify", None, False, 480),
            ("d03", f"{SCRIPT} image-id intake-page", None, False, 60),
            ("d03", f"{SCRIPT} image-id intake-backend", None, False, 60),
            ("d05", f"{D05} holder-image only {SID} {IID}", None, True, 90),
            ("d05", f"{D05} holder-image only {BSID} {BIID}", None, True, 90)])
        self.assertIn(VERIFY_OUT, out)   # intake-verify's lines are shown
        self.assertIn(f"[INFO] d05 accepts only {IID} for the intake-page", out)
        self.assertIn(f"[INFO] d05 accepts only {BIID} for the intake-backend", out)

    def test_only_verify_fails(self):
        answers = self.ok_answers("only")
        answers[" intake-verify"] = (1, "", "[ERROR] intake-page's /healthz says saving 'no key', not 'ready'\n")
        rc, out, err, calls = self.run_main(["only"], answers)
        self.assertEqual((rc, len(calls)), (1, 1))   # no image-id, nothing to d05
        line = self.one_error(err.replace("[ERROR] intake-page's", "intake-page's"), "verify")
        self.assertIn("exit 1", line)
        self.assertIn("nothing went to d05", line)
        self.assertIn("saving 'no key'", err)   # its lines are shown

    def test_only_verify_exit_0_without_the_page_ok_line(self):
        for out_text, err_text in (("[INFO] intake-page healthy\n" + BOK_LINE + "\n", ""),
                                   (f"  {OK_LINE}\n{BOK_LINE}\n", ""), (f"x {OK_LINE}\n{BOK_LINE}\n", ""),
                                   (f"{BOK_LINE}\n", f"{OK_LINE}\n")):
            with self.subTest(out=out_text, err=err_text):
                answers = self.ok_answers("only")
                answers[" intake-verify"] = (0, out_text, err_text)
                rc, out, err, calls = self.run_main(["only"], answers, env={})
                self.assertEqual(rc, 1)
                self.assertEqual([c[0] for c in calls], ["d03"])
                line = self.one_error(err, "verify")
                self.assertIn(repr(OK), line)
                self.assertNotIn(repr(BOK), line)
                self.assertIn("nothing went to d05", line)

    def test_only_verify_exit_0_without_the_backend_ok_line(self):
        for out_text, err_text in ((f"{OK_LINE}\n", ""), (f"{OK_LINE}\n  {BOK_LINE}\n", ""),
                                   (f"{OK_LINE}\n", f"{BOK_LINE}\n"),
                                   (f"{OK_LINE}\n[INFO] intake-backend healthy on compose.yml's image {BIID}\n", "")):
            with self.subTest(out=out_text, err=err_text):
                answers = self.ok_answers("only")
                answers[" intake-verify"] = (0, out_text, err_text)
                rc, out, err, calls = self.run_main(["only"], answers, env={})
                self.assertEqual(rc, 1)
                self.assertEqual([c[0] for c in calls], ["d03"])   # no image-id, nothing to d05
                line = self.one_error(err, "verify")
                self.assertIn(repr(BOK), line)
                self.assertNotIn(repr(OK), line)
                self.assertIn("intake-backend not proven on its SPIFFE identity", line)
                self.assertIn("nothing went to d05", line)

    def test_only_verify_exit_0_without_either_ok_line(self):
        answers = self.ok_answers("only")
        answers[" intake-verify"] = (0, "[INFO] nothing\n", "")
        rc, out, err, calls = self.run_main(["only"], answers, env={})
        self.assertEqual((rc, len(calls)), (1, 1))
        line = self.one_error(err, "verify")
        self.assertIn(f"{OK!r} or {BOK!r}", line)

    # ---- the bot check (asyla #2410)
    def test_bot_check_lines_are_breeding_research_shs(self):
        text = (REPO / "d03/apps/breeding-research/breeding-research.sh").read_text()
        self.assertIn(f'VERIFY_BACKEND_TURNSTILE_OK="{TS_BOK}"', text)
        self.assertIn(f'VERIFY_PAGE_TURNSTILE_OK="{TS_OK}"', text)
        self.assertIn('echo "$VERIFY_BACKEND_TURNSTILE_OK (', text)
        self.assertIn('echo "$VERIFY_PAGE_TURNSTILE_OK (', text)
        for key in bh_.TURNSTILE_KEYS.values():
            self.assertIn(f" {key})\" || return 1", text)   # intake-verify reads the same compose key
        ts = int(re.search(r'TURNSTILE_WAIT_S="\$\{BREEDING_RESEARCH_TURNSTILE_WAIT_S:-(\d+)\}"', text).group(1))
        wait = int(re.search(r'INTAKE_WAIT_S="\$\{BREEDING_RESEARCH_INTAKE_WAIT_S:-(\d+)\}"', text).group(1))
        self.assertGreater(bh_.VERIFY_TIMEOUT, wait + 2 * (ts + 15) + 60)

    def test_turnstile_set_reads_compose(self):
        self.assertEqual([bh_.turnstile_set(s, self.real_compose) for s in bh_.SERVICES], [True, True],
                         "the real compose.yml turns the bot check on for both")
        for turnstile in ((), ("intake-backend",), ("intake-page",), ("intake-backend", "intake-page")):
            with self.subTest(turnstile=turnstile):
                self.compose.write_text(compose_text(WANT, turnstile=turnstile))
                self.assertEqual({s: bh_.turnstile_set(s) for s in bh_.SERVICES},
                                 {s: s in turnstile for s in bh_.SERVICES})
                self.assertEqual([(s, w) for s, w, _ in bh_.verify_oks()],
                                 [("intake-page", "identity"), ("intake-backend", "identity")]
                                 + [(s, "bot check") for s in ("intake-backend", "intake-page") if s in turnstile])
        for text in ("      - INTAKE_TURNSTILE_SITEKEY=\n", "      INTAKE_TURNSTILE_SITEKEY: ''\n",
                     "      # - INTAKE_TURNSTILE_SITEKEY=x\n", "      - INTAKE_TURNSTILE_SITEKEYX=x\n"):
            with self.subTest(text=text):   # empty, commented out, another name: not set
                page_mode = "      INTAKE_SECRETS: spiffe\n"
                self.compose.write_text(compose_text(WANT).replace(page_mode, page_mode + text))
                self.assertFalse(bh_.turnstile_set("intake-page"))
        # Another service's key is not this one's.
        self.compose.write_text(compose_text(WANT).replace(
            "      - INTAKE_BACKEND_SECRETS=spiffe\n",
            "      - INTAKE_BACKEND_SECRETS=spiffe\n      - INTAKE_TURNSTILE_SITEKEY=x\n"))
        self.assertFalse(bh_.turnstile_set("intake-page"))

    def test_only_with_the_bot_check_on(self):
        self.compose.write_text(compose_text(WANT, turnstile=("intake-backend", "intake-page")))
        answers = self.ok_answers("only")
        answers[" intake-verify"] = (0, TS_VERIFY_OUT, "")
        rc, out, err, calls = self.run_main(["only"], answers, env={})
        self.assertEqual(rc, 0, err)
        self.assertEqual(len(calls), 5)
        self.assertIn(TS_VERIFY_OUT, out)   # its lines are shown: the field and the status, nothing else

    def test_only_bot_check_line_missing_stops(self):
        for turnstile, out_text, missing in (
                (("intake-backend", "intake-page"), VERIFY_OUT, (TS_BOK, TS_OK)),            # an older tree
                (("intake-backend", "intake-page"), VERIFY_OUT + f"{TS_BOK_LINE}\n", (TS_OK,)),
                (("intake-backend", "intake-page"), VERIFY_OUT + f"{TS_OK_LINE}\n", (TS_BOK,)),
                (("intake-backend", "intake-page"), VERIFY_OUT + f"  {TS_BOK_LINE}\n{TS_OK_LINE}\n", (TS_BOK,)),
                (("intake-page",), VERIFY_OUT + f"{TS_BOK_LINE}\n", (TS_OK,)),
                (("intake-backend",), VERIFY_OUT + f"{TS_OK_LINE}\n", (TS_BOK,))):
            with self.subTest(turnstile=turnstile, out=out_text[-80:]):
                self.compose.write_text(compose_text(WANT, turnstile=turnstile))
                answers = self.ok_answers("only")
                answers[" intake-verify"] = (0, out_text, "")
                rc, out, err, calls = self.run_main(["only"], answers, env={})
                self.assertEqual(rc, 1)
                self.assertEqual([c[0] for c in calls], ["d03"])   # no image-id, nothing to d05
                line = self.one_error(err, "verify")
                self.assertIn(" or ".join(repr(m) for m in missing), line)
                for ok in {TS_OK, TS_BOK} - set(missing):
                    self.assertNotIn(repr(ok), line)
                self.assertIn("not read as on", line)
                self.assertIn("older than this change", line)
                self.assertIn("build_host.py d03 build --only bootstrap --apply", line)
                self.assertNotIn("SPIFFE identity", line)
                self.assertIn("nothing went to d05", line)

    def test_only_bot_check_lines_not_needed_when_off(self):
        rc, out, err, calls = self.run_main(["only"], self.ok_answers("only"), env={})   # no key in compose.yml
        self.assertEqual((rc, len(calls)), (0, 5), err)

    def test_only_identity_and_bot_check_both_missing(self):
        self.compose.write_text(compose_text(WANT, turnstile=("intake-backend",)))
        answers = self.ok_answers("only")
        answers[" intake-verify"] = (0, f"{OK_LINE}\n", "")
        rc, out, err, calls = self.run_main(["only"], answers, env={})
        self.assertEqual((rc, len(calls)), (1, 1))
        line = self.one_error(err, "verify")
        self.assertIn(f"{BOK!r} or {TS_BOK!r}", line)
        self.assertIn("intake-backend not proven on its SPIFFE identity; the bot check of intake-backend", line)

    def test_only_bot_check_not_on_fails(self):
        self.compose.write_text(compose_text(WANT, turnstile=("intake-backend", "intake-page")))
        answers = self.ok_answers("only")
        answers[" intake-verify"] = (1, VERIFY_OUT, "[ERROR] intake-backend's /healthz (from inside intake-page) says "
                                                    "turnstile 'waiting for the Turnstile secret in OpenBao', not 'on'\n")
        rc, out, err, calls = self.run_main(["only"], answers, env={})
        self.assertEqual((rc, len(calls)), (1, 1))
        self.assertIn("turnstile 'waiting for the Turnstile secret in OpenBao'", err)   # its lines are shown
        line = self.one_error(err.replace("[ERROR] intake-backend's", "intake-backend's"), "verify")
        self.assertIn("exit 1", line)
        self.assertIn("nothing went to d05", line)

    def test_deploy_bot_check_not_on_stops_before_only(self):
        self.compose.write_text(compose_text(WANT, turnstile=("intake-backend", "intake-page")))
        for verify in ((1, VERIFY_OUT, "[ERROR] intake-page's https://dsf-intake.asyla.org/healthz answers HTTP 200, "
                                       "turnstile 'off', not 'on'\n"),
                       (0, VERIFY_OUT + f"{TS_BOK_LINE}\n", "")):
            with self.subTest(verify=verify):
                answers = self.ok_answers("deploy")
                answers[" intake-verify"] = verify
                rc, out, err, calls = self.run_main(["deploy"], answers)
                self.assertEqual((rc, len(calls)), (1, 7))
                self.assertEqual(calls[-1][1], f"{SCRIPT} intake-verify")
                self.assertNotIn(" holder-image only ", " ".join(c[1] for c in calls))
                self.assertIn("nothing went to d05", self.one_error(err.replace("[ERROR] intake-page's", ""), "verify"))
        answers = self.ok_answers("deploy")
        answers[" intake-verify"] = (0, TS_VERIFY_OUT, "")
        rc, out, err, calls = self.run_main(["deploy"], answers)
        self.assertEqual((rc, len(calls)), (0, 11), err)

    def test_only_verify_timeout(self):
        answers = self.ok_answers("only")
        answers[" intake-verify"] = (subprocess.TimeoutExpired, "", "")
        rc, out, err, calls = self.run_main(["only"], answers)
        self.assertEqual((rc, len(calls)), (1, 1))
        self.assertIn("no end on d03 in 480 s", self.one_error(err, "verify"))

    def test_only_id_not_the_pins_digest_stops(self):
        answers = self.ok_answers("only")
        answers[" image-id intake-backend"] = (0, "sha256:" + "b" * 64 + "\n", "")
        rc, out, err, calls = self.run_main(["only"], answers)
        self.assertEqual(rc, 1)
        self.assertEqual([c[0] for c in calls], ["d03", "d03", "d03"])   # neither holder closed
        self.assertIn("is not the intake-backend pin's digest", self.one_error(err, "image-id"))

    def test_only_d05_fails(self):
        answers = {" holder-image only ": (1, "", ""), **self.ok_answers("only")}
        rc, out, err, calls = self.run_main(["only"], answers)
        self.assertEqual((rc, len(calls)), (1, 4))
        self.one_error(err, "holder-image only intake-page")

    # ---- deploy
    def test_deploy(self):
        rc, out, err, calls = self.run_main(["deploy"], self.ok_answers("deploy"))
        self.assertEqual(rc, 0, err)
        self.assertEqual([c[1] for c in calls], [
            f"{SCRIPT} images",
            f"{SCRIPT} image-id intake-page",
            f"{SCRIPT} image-id intake-backend",
            f"{D05} holder-image add {SID} {IID}",                 # both adds before the start
            f"{D05} holder-image add {BSID} {BIID}",
            f"{SCRIPT} intake-up",
            f"{SCRIPT} intake-verify",                             # only's verify first
            f"{SCRIPT} image-id intake-page",
            f"{SCRIPT} image-id intake-backend",
            f"{D05} holder-image only {SID} {IID}",
            f"{D05} holder-image only {BSID} {BIID}"])
        self.assertEqual([c[0] for c in calls], ["d03"] * 3 + ["d05"] * 2 + ["d03"] * 4 + ["d05"] * 2)
        # The start: both intake services alone, captured, no value over stdin (run_main checks every stdin).
        self.assertEqual(calls[5], ("d03", f"{SCRIPT} intake-up", None, False, 300))
        self.assertIn(INTAKE_UP_OUT, out)                                          # its lines are shown
        self.assertIn(f"[INFO] d05 accepts {IID} for the intake-page too", out)
        self.assertIn(f"[INFO] d05 accepts {BIID} for the intake-backend too", out)
        self.assertIn(f"[INFO] d05 accepts only {IID} for the intake-page", out)
        self.assertIn(f"[INFO] d05 accepts only {BIID} for the intake-backend", out)
        self.assertNotIn("build_host.py", out)

    def test_deploy_needs_no_start_value(self):
        rc, out, err, calls = self.run_main(["deploy"], self.ok_answers("deploy"), env={})
        self.assertEqual(rc, 0, err)
        self.assertEqual(len(calls), 11)

    def test_host_toml_sends_images_no_value(self):
        a = bh_.app_of(bh.load_spec("d03"))
        self.assertEqual(a.get("pull_token_env"), None)   # images gets no value

    def test_deploy_add_fails_starts_nothing(self):
        for marker, step, n in ((f" holder-image add {SID}", "holder-image add intake-page", 4),
                                (f" holder-image add {BSID}", "holder-image add intake-backend", 5)):
            with self.subTest(step=step):
                answers = {marker: (1, "", ""), **self.ok_answers("deploy")}
                rc, out, err, calls = self.run_main(["deploy"], answers)
                self.assertEqual((rc, len(calls)), (1, n))
                self.assertNotIn("intake-up", " ".join(c[1] for c in calls))
                self.one_error(err, step)

    def test_deploy_intake_up_fails_no_only(self):
        answers = self.ok_answers("deploy")
        answers[" intake-up"] = (3, "", "[ERROR] intake-up: not starting intake-backend or intake-page\n")
        rc, out, err, calls = self.run_main(["deploy"], answers)
        self.assertEqual(rc, 1)
        self.assertEqual([c[0] for c in calls], ["d03", "d03", "d03", "d05", "d05", "d03"])
        self.assertIn("intake-up: not starting intake-backend or intake-page", err)   # its lines are shown
        line = self.one_error(err.replace("[ERROR] intake-up:", "intake-up:"), "deploy")
        self.assertIn("exit 3", line)
        self.assertIn("only did not run", line)
        self.assertIn("d05 accepts both images for intake-page and intake-backend", line)
        self.assertIn("`breeding_research_holder.py only`", line)

    def test_deploy_intake_up_old_tree(self):
        answers = self.ok_answers("deploy")
        answers[" intake-up"] = (2, "", "[ERROR] Unknown: intake-up\nUsage: breeding-research.sh build|...\n")
        rc, out, err, calls = self.run_main(["deploy"], answers)
        self.assertEqual(rc, 1)
        self.assertEqual(len(calls), 6)
        line = self.one_error(err.replace("[ERROR] Unknown", "Unknown"), "deploy")
        self.assertIn("older than this change", line)
        self.assertIn("build_host.py d03 build --only bootstrap --apply", line)
        self.assertIn("only did not run", line)
        self.assertNotIn("nothing went to d05", line)

    def test_deploy_intake_up_timeout(self):
        answers = self.ok_answers("deploy")
        answers[" intake-up"] = (subprocess.TimeoutExpired, "", "")
        rc, out, err, calls = self.run_main(["deploy"], answers)
        self.assertEqual((rc, len(calls)), (1, 6))
        self.assertIn("no end on d03 in 300 s", self.one_error(err, "deploy"))

    def test_deploy_verify_fails_stops_before_only(self):
        for verify in ((1, "", ""), (0, f"{OK_LINE}\n", "")):   # a failure, and the backend's line missing
            with self.subTest(verify=verify):
                answers = self.ok_answers("deploy")
                answers[" intake-verify"] = verify
                rc, out, err, calls = self.run_main(["deploy"], answers)
                self.assertEqual(rc, 1)
                self.assertEqual(len(calls), 7)
                self.assertEqual(calls[-1][1], f"{SCRIPT} intake-verify")
                self.assertNotIn(" holder-image only ", " ".join(c[1] for c in calls))
                self.assertIn("nothing went to d05", self.one_error(err, "verify"))

    # ---- sheet-deploy (asyla #2472)
    SHEET_CALLS = [
        ("d03", f"{SCRIPT} images", None, False, 900),
        ("d03", f"{SCRIPT} image-id intake-sheet", None, False, 60),
        ("d05", f"{D05} holder-image add {SSID} {SIID}", None, True, 285),
        ("d03", f"{SCRIPT} sheet-up", None, False, 300),
        ("d03", f"{SCRIPT} sheet-verify", None, False, 480),
        ("d05", f"{D05} holder-image only {SSID} {SIID}", None, True, 90)]

    def sheet_main(self, change=None, argv=("sheet-deploy",)):
        """main(ARGV) with intake-sheet in compose.yml; every step answers well but for CHANGE's."""
        self.compose.write_text(compose_text(WANT).replace("volumes:\n", SHEET_TEXT))
        answers = {" images": (0, f"postgres:17\n{BWANT}\n{WANT}\n{SWANT}\n", ""),
                   " image-id intake-sheet": (0, SIID + "\n", ""), " holder-image add ": (0, "", ""),
                   " sheet-up": (0, SHEET_UP_OUT, ""), " sheet-verify": (0, SHEET_OK + "\n", ""),
                   " holder-image only ": (0, "", "")}
        answers.update(change or {})
        return self.run_main(list(argv), answers, env={})

    def test_sheet_ok_line_and_switches_are_breeding_research_shs(self):
        self.assertEqual(bh_.SHEET_VERIFY_OK, SHEET_OK)
        app = REPO / "d03/apps/breeding-research"
        check = (app / "intake-sheet-check.sh").read_text()
        self.assertIn(f'VERIFY_SHEET_OK="{SHEET_OK}"', check)
        self.assertIn('echo "$VERIFY_SHEET_OK"\n', check)
        text = (app / "breeding-research.sh").read_text()
        for switch in ("sheet-up", "sheet-verify"):   # in the case that runs do_<switch>
            self.assertRegex(text, rf"(?m)^  [a-z |-]*\b{switch}\b[a-z |-]*\)$")
        wait = int(re.search(r'INTAKE_WAIT_S="\$\{BREEDING_RESEARCH_INTAKE_WAIT_S:-(\d+)\}"', text).group(1))
        alarm = int(re.search(r"signal\.alarm\(([1-9]\d*)\)", check).group(1))
        self.assertGreater(bh_.JOB_VERIFY_TIMEOUT, wait + alarm + 60)

    def test_real_compose_pins_intake_sheet(self):
        self.assertRegex(bh_.pin("intake-sheet", self.real_compose), bh_.PIN_REF)

    def test_sheet_deploy(self):
        rc, out, err, calls = self.sheet_main()
        self.assertEqual(rc, 0, err)
        self.assertEqual(calls, self.SHEET_CALLS)
        self.assertIn("4 image(s) ready on d03, the intake-sheet pin among them", out)
        self.assertIn(SHEET_UP_OUT, out)
        self.assertIn(SHEET_OK, out.splitlines())
        self.assertIn(f"[INFO] d05 accepts {SIID} for the intake-sheet too", out)
        self.assertIn(f"[INFO] d05 accepts only {SIID} for the intake-sheet", out)
        self.assertNotIn("[ERROR]", err)

    def test_sheet_deploy_dry_run(self):
        rc, out, err, calls = self.sheet_main(argv=("sheet-deploy", "--dry-run"))
        self.assertEqual((rc, calls), (0, []), err)
        self.assertTrue(out.startswith("breeding_research_holder.py sheet-deploy: intake-sheet on d03\n"
                                       f"  intake-sheet: {SSID}, image {SWANT}\n"), out)
        steps = self.steps(out)
        self.assertEqual(len(steps), len(self.SHEET_CALLS), out)
        for line, (host, command, *_) in zip(steps, self.SHEET_CALLS):
            self.assertIn(f"{host}: " + command.replace(f" {SIID}", " <intake-sheet id>"), line)
        self.assertIn(f"it must list {SWANT}", steps[0])
        self.assertIn(SIID, steps[1])
        self.assertIn(repr(SHEET_OK), steps[4])
        self.assertIn("DRY RUN: nothing contacted", out)

    def test_sheet_deploy_failed_step_stops_the_rest(self):
        # Per step: its marker, the calls made by then, the [ERROR] line's start, what it says is left.
        nothing = "intake-sheet on d03 and d05's list are as they were"
        still = "holder-image only did not run: d05 still accepts every image it lists for intake-sheet"
        for marker, n, step, left in (
                (" images", 1, "images", nothing),
                (" image-id intake-sheet", 2, "image-id", nothing),
                (" holder-image add ", 3, "holder-image add intake-sheet", "intake-sheet on d03 is as it was"),
                (" sheet-up", 4, "sheet-up", still),
                (" sheet-verify", 5, "sheet-verify", still),
                (" holder-image only ", 6, "holder-image only intake-sheet", "d05 may still accept its older images")):
            for answer, why in (((1, "", "its own line\n"), "exit 1"),
                                ((subprocess.TimeoutExpired, "", ""), "no end on d0")):
                with self.subTest(step=step, why=why):
                    rc, out, err, calls = self.sheet_main({marker: answer})
                    self.assertEqual((rc, calls), (1, self.SHEET_CALLS[:n]))
                    line = self.one_error(err, step)
                    self.assertIn(why, line)
                    self.assertIn(left, line)

    def test_sheet_deploy_old_tree_on_d03(self):
        for marker, n in ((" images", 1), (" image-id intake-sheet", 2), (" sheet-up", 4), (" sheet-verify", 5)):
            with self.subTest(step=marker):
                rc, out, err, calls = self.sheet_main({marker: (1, "", "Usage: breeding-research.sh build|...\n")})
                self.assertEqual((rc, len(calls)), (1, n))
                line = self.one_error(err, marker.split()[0])
                self.assertIn("build_host.py d03 build --only bootstrap --apply", line)
                self.assertEqual("nothing went to d05" in line, n < 3, line)

    def test_sheet_deploy_images_without_the_exact_pin(self):
        for listed in (f"{WANT}\n{BWANT}\n", f"{SWANT}x\n", f"x {SWANT}\n", SWANT.replace("f" * 40, "c" * 40) + "\n"):
            with self.subTest(listed=listed):
                rc, out, err, calls = self.sheet_main({" images": (0, listed, "")})
                self.assertEqual((rc, len(calls)), (1, 1))
                self.assertIn("does not list this repo's intake-sheet", self.one_error(err, "images"))

    def test_sheet_deploy_image_id_not_the_pins_digest(self):
        rc, out, err, calls = self.sheet_main({" image-id intake-sheet": (0, IID + "\n", "")})
        self.assertEqual((rc, len(calls)), (1, 2))
        self.assertIn(f"{IID} is not the intake-sheet pin's digest {SIID}", self.one_error(err, "image-id"))

    def test_sheet_deploy_verify_needs_the_ok_line_whole_on_stdout(self):
        for out_text, err_text in (("", ""), (f"  {SHEET_OK}\n", ""), (f"{SHEET_OK} not\n", ""), ("", f"{SHEET_OK}\n")):
            with self.subTest(out=out_text, err=err_text):
                rc, out, err, calls = self.sheet_main({" sheet-verify": (0, out_text, err_text)})
                self.assertEqual((rc, len(calls)), (1, 5))
                line = self.one_error(err, "sheet-verify")
                self.assertIn(repr(SHEET_OK), line)
                self.assertIn("holder-image only did not run", line)

    def test_sheet_deploy_needs_its_own_pin_only(self):
        for image in ("gitea.asyla.org/personal/breeding-research:latest",
                      "gitea.asyla.org/personal/breeding-research@" + ZERO):
            with self.subTest(image=image):
                self.compose.write_text(compose_text(WANT).replace(
                    "volumes:\n", SHEET_TEXT.replace(SWANT, image)))
                rc, out, err, calls = self.run_main(["sheet-deploy"], {})
                self.assertEqual((rc, calls), (1, []))
                self.assertIn("the intake-sheet image", self.one_error(err, "compose.yml"))
        self.compose.write_text(compose_text(None, None).replace("volumes:\n", SHEET_TEXT))
        self.assertEqual(self.run_main(["sheet-deploy", "--dry-run"], {})[0], 0)   # the others' pins are not read

    def test_the_other_forms_never_touch_intake_sheet(self):
        for how in ("add", "only", "deploy"):
            with self.subTest(how=how):
                self.compose.write_text(compose_text(WANT))
                plain = self.run_main([how], self.ok_answers(how), env={})
                self.compose.write_text(compose_text(WANT).replace("volumes:\n", SHEET_TEXT))
                self.assertEqual(self.run_main([how], self.ok_answers(how), env={}), plain)
                self.assertEqual(plain[0], 0, plain[2])
                self.assertNotIn("intake-sheet", plain[1] + str(plain[3]))

    # ---- research-deploy (asyla #2579): sheet-deploy's steps for dog-research alone
    RESEARCH_CALLS = [
        ("d03", f"{SCRIPT} images", None, False, 900),
        ("d03", f"{SCRIPT} image-id dog-research", None, False, 60),
        ("d05", f"{D05} holder-image add {RSID} {RIID}", None, True, 285),
        ("d03", f"{SCRIPT} research-up", None, False, 300),
        ("d03", f"{SCRIPT} research-verify", None, False, 480),
        ("d05", f"{D05} holder-image only {RSID} {RIID}", None, True, 90)]

    def research_main(self, change=None, argv=("research-deploy",)):
        """main(ARGV) with dog-research and intake-sheet in compose.yml; every step answers well but for
        CHANGE's."""
        self.compose.write_text(compose_text(WANT).replace("volumes:\n", RESEARCH_TEXT + SHEET_TEXT))
        answers = {" images": (0, f"postgres:17\n{BWANT}\n{WANT}\n{SWANT}\n{RWANT}\n", ""),
                   " image-id dog-research": (0, RIID + "\n", ""), " holder-image add ": (0, "", ""),
                   " research-up": (0, RESEARCH_UP_OUT, ""), " research-verify": (0, RESEARCH_OK + "\n", ""),
                   " holder-image only ": (0, "", "")}
        answers.update(change or {})
        return self.run_main(list(argv), answers, env={})

    def test_research_ok_line_and_switches_are_breeding_research_shs(self):
        self.assertEqual(bh_.RESEARCH_VERIFY_OK, RESEARCH_OK)
        app = REPO / "d03/apps/breeding-research"
        self.assertIn(RESEARCH_OK, (app / "intake-sheet-check.sh").read_text())
        text = (app / "breeding-research.sh").read_text()
        for switch in ("research-up", "research-verify"):   # in the case that runs do_<switch>
            self.assertRegex(text, rf"(?m)^  [a-z |-]*\b{switch}\b[a-z |-]*\)$")

    def test_real_compose_pins_dog_research_or_zero(self):
        lines = [ln for ln in bh_.service_lines("dog-research", self.real_compose) if ln.startswith("    image: ")]
        self.assertEqual(len(lines), 1)
        self.assertRegex(lines[0].split(":", 1)[1].strip(), rf"^{bh_.PIN_REF.pattern}$")

    def test_research_deploy(self):
        rc, out, err, calls = self.research_main()
        self.assertEqual(rc, 0, err)
        self.assertEqual(calls, self.RESEARCH_CALLS)   # and so no other holder's id, and no sheet-up
        self.assertIn("5 image(s) ready on d03, the dog-research pin among them", out)
        self.assertIn("research-up (dog-research alone on d03)", out)
        self.assertIn(RESEARCH_UP_OUT, out)
        self.assertIn(RESEARCH_OK, out.splitlines())
        self.assertIn(f"[INFO] d05 accepts {RIID} for the dog-research too", out)
        self.assertIn(f"[INFO] d05 accepts only {RIID} for the dog-research", out)
        self.assertNotIn("intake-", out)
        self.assertNotIn("[ERROR]", err)

    def test_research_deploy_dry_run(self):
        rc, out, err, calls = self.research_main(argv=("research-deploy", "--dry-run"))
        self.assertEqual((rc, calls), (0, []), err)
        self.assertTrue(out.startswith("breeding_research_holder.py research-deploy: dog-research on d03\n"
                                       f"  dog-research: {RSID}, image {RWANT}\n"), out)
        steps = self.steps(out)
        self.assertEqual(len(steps), len(self.RESEARCH_CALLS), out)
        for line, (host, command, *_) in zip(steps, self.RESEARCH_CALLS):
            self.assertIn(f"{host}: " + command.replace(f" {RIID}", " <dog-research id>"), line)
        self.assertIn(f"it must list {RWANT}", steps[0])
        self.assertIn(RIID, steps[1])
        self.assertIn("(dog-research alone; no value)", steps[3])
        self.assertIn(repr(RESEARCH_OK), steps[4])
        self.assertIn("DRY RUN: nothing contacted", out)

    def test_research_deploy_failed_step_stops_the_rest(self):
        nothing = "dog-research on d03 and d05's list are as they were"
        still = ("holder-image only did not run: d05 still accepts every image it lists for dog-research, the new one "
                 "too; intake-page, intake-backend, intake-sheet and its relay are as they were")
        for marker, n, step, left in (
                (" images", 1, "images", nothing),
                (" image-id dog-research", 2, "image-id", nothing),
                (" holder-image add ", 3, "holder-image add dog-research", "dog-research on d03 is as it was"),
                (" research-up", 4, "research-up", still),
                (" research-verify", 5, "research-verify", still),
                (" holder-image only ", 6, "holder-image only dog-research", "d05 may still accept its older images")):
            for answer, why in (((1, "", "its own line\n"), "exit 1"),
                                ((subprocess.TimeoutExpired, "", ""), "no end on d0")):
                with self.subTest(step=step, why=why):
                    rc, out, err, calls = self.research_main({marker: answer})
                    self.assertEqual((rc, calls), (1, self.RESEARCH_CALLS[:n]))
                    line = self.one_error(err, step)
                    self.assertIn(why, line)
                    self.assertIn(left, line)

    def test_research_deploy_old_tree_on_d03(self):
        for marker, n in ((" image-id dog-research", 2), (" research-up", 4), (" research-verify", 5)):
            with self.subTest(step=marker):
                rc, out, err, calls = self.research_main({marker: (1, "", "Usage: breeding-research.sh build|...\n")})
                self.assertEqual((rc, len(calls)), (1, n))
                self.assertIn("build_host.py d03 build --only bootstrap --apply",
                              self.one_error(err, marker.split()[0]))

    def test_research_deploy_verify_needs_its_own_ok_line_whole_on_stdout(self):
        for out_text, err_text in (("", ""), (f"{RESEARCH_OK} not\n", ""), (f"{SHEET_OK}\n", ""),
                                   ("", f"{RESEARCH_OK}\n")):
            with self.subTest(out=out_text, err=err_text):
                rc, out, err, calls = self.research_main({" research-verify": (0, out_text, err_text)})
                self.assertEqual((rc, len(calls)), (1, 5))
                self.assertIn(repr(RESEARCH_OK), self.one_error(err, "research-verify"))

    def test_research_deploy_needs_its_own_pin_only(self):
        for image in ("gitea.asyla.org/personal/breeding-research:latest",
                      f"gitea.asyla.org/personal/breeding-research:{'0' * 40}@{ZERO}"):
            with self.subTest(image=image):
                self.compose.write_text(compose_text(WANT).replace(
                    "volumes:\n", RESEARCH_TEXT.replace(RWANT, image) + SHEET_TEXT))
                rc, out, err, calls = self.run_main(["research-deploy"], {})
                self.assertEqual((rc, calls), (1, []))
                self.assertIn("the dog-research image", self.one_error(err, "compose.yml"))
        self.compose.write_text(compose_text(None, None).replace("volumes:\n", RESEARCH_TEXT + "volumes:\n"))
        self.assertEqual(self.run_main(["research-deploy", "--dry-run"], {})[0], 0)   # the others' pins are not read

    def test_the_other_forms_never_touch_dog_research(self):
        for how in ("add", "only", "deploy"):
            with self.subTest(how=how):
                self.compose.write_text(compose_text(WANT).replace("volumes:\n", RESEARCH_TEXT + SHEET_TEXT))
                rc, out, err, calls = self.run_main([how], self.ok_answers(how), env={})
                self.assertEqual(rc, 0, err)
                self.assertNotIn("dog-research", out + str(calls))
        plain = self.sheet_main()
        with mock.patch(f"{__name__}.SHEET_TEXT", RESEARCH_TEXT + SHEET_TEXT):
            self.assertEqual(self.sheet_main(), plain)
        self.assertEqual(plain[0], 0, plain[2])
        self.assertNotIn("dog-research", plain[1] + str(plain[3]))


if __name__ == "__main__":
    unittest.main()
