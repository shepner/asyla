#!/usr/bin/env python3
"""Offline test of d03/apps/breeding-research/breeding_research_holder.py (asyla #2272): one holder
(intake-page); it refuses an unpinned image and an image id that is not the pin's digest; the plan for
add, only and deploy, what each step sends where and in which order, and each Stop. No SSH and no
network: build_host.ssh is replaced by a stand-in that answers per command and records each call;
deploy's start is `breeding-research.sh intake-up` over that same stand-in (no build_host.py, no value);
any subprocess.run fails the test. compose.yml is a temporary one with a fixture pin (COMPOSE patched).
The harness is test_d06_living_ops_holder.py's.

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
IID = "sha256:" + "a" * 64                     # the pin's digest, and so the image id on d03
WANT = "gitea.asyla.org/personal/breeding-research:" + "c" * 40 + "@" + IID
OK = bh_.VERIFY_OK
OK_LINE = f"{OK} (saving ready; started 2026-12-15T12:00:00Z; image {IID})"
VERIFY_OUT = f"[INFO] intake-page healthy on compose.yml's image {IID} (started 2026-12-15T12:00:00Z)\n{OK_LINE}\n"
INTAKE_UP_OUT = "[INFO] Recreating intake-page alone on compose.yml's pin (--no-deps; no other service moves)\n"
# d03/host.toml's start values (start_env and start_env_optional): the test sets the first, and none may
# be sent or printed (deploy needs none).
START_NAMES = ("BREEDING_RESEARCH_PG_PASSWORD", "BREEDING_RESEARCH_OFA_PASSWORD",
               "BREEDING_RESEARCH_INTAKE_PASSWORD", "BREEDING_RESEARCH_INTAKE_BACKEND_KEY")
PG_VALUE = "stub"


def compose_text(image: str | None) -> str:
    line = f"    image: {image}\n" if image is not None else "    container_name: x\n"
    return ("services:\n  postgres:\n    image: postgres:17\n"
            "  breeding-research:\n    image: gitea.asyla.org/personal/breeding-research:latest\n"
            f"  intake-page:\n    # the dog-info page\n{line}    environment:\n      INTAKE_SECRETS: spiffe\n"
            "volumes:\n  x:\n")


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
        first = {"add": [(" images", (0, f"postgres:17\n{WANT}\n", "[INFO] Pulling x\n"))],
                 "only": [(" intake-verify", (0, VERIFY_OUT, ""))],
                 "deploy": [(" images", (0, f"{WANT}\n", "")), (" intake-up", (0, INTAKE_UP_OUT, "")),
                            (" intake-verify", (0, VERIFY_OUT, ""))]}[how]
        return {**dict(first), " image-id intake-page": (0, IID + "\n", ""), " holder-image ": (0, "", "")}

    def one_error(self, err, step):
        errors = [ln for ln in err.splitlines() if ln.startswith("[ERROR]")]
        self.assertEqual(len(errors), 1, err)
        self.assertTrue(errors[0].startswith(f"[ERROR] {step}"), errors[0])
        return errors[0]

    # ---- constants and the pin
    def test_constants(self):
        self.assertEqual((bh_.HOST, bh_.APP, bh_.SERVICE, bh_.HOLDER_HOST, bh_.HOLDER_APP, bh_.SPIFFE_ID),
                         ("d03", "breeding-research", "intake-page", "d05", "workload-identity", SID))
        self.assertEqual(bh_.HOLDER_LOCK_WAIT, 60)
        self.assertEqual(bh_.HOLDER_TIMEOUT, {"add": 285, "only": 90})
        self.assertEqual((bh_.IMAGES_TIMEOUT, bh_.IMAGE_ID_TIMEOUT, bh_.INTAKE_UP_TIMEOUT, bh_.VERIFY_TIMEOUT),
                         (900, 60, 300, 420))
        self.assertEqual(bh_.COMPOSE, self.compose)
        self.assertEqual(self.real_compose, REPO / "d03/apps/breeding-research/compose.yml")

    def test_spiffe_id_is_d05s(self):
        roles = json.loads((REPO / "d05/apps/workload-identity/hostid/spiffe-roles.json").read_text())
        mine = [h for h in roles["holders"]
                if (h["host"], h["stack"], h["service"]) == ("d03", "breeding-research", "intake-page")]
        if not mine:
            self.skipTest("d05's holder table (theOrg secrets-vault render) does not list "
                          "d03/breeding-research/intake-page yet: holder-image would refuse it")
        self.assertEqual([h["spiffe_id"] for h in mine], [SID])

    def test_verify_ok_line_and_wait_are_breeding_research_shs(self):
        text = (REPO / "d03/apps/breeding-research/breeding-research.sh").read_text()
        self.assertIn(f'VERIFY_INTAKE_OK="{OK}"', text)
        self.assertIn('echo "$VERIFY_INTAKE_OK (', text)
        wait = int(re.search(r'INTAKE_WAIT_S="\$\{BREEDING_RESEARCH_INTAKE_WAIT_S:-(\d+)\}"', text).group(1))
        self.assertGreater(bh_.VERIFY_TIMEOUT, wait + 60)

    def test_pin_reads_intake_pages_image(self):
        self.assertEqual(bh_.pin(), WANT)
        self.assertEqual(bh_.pin_digest(WANT), IID)
        bare = "gitea.asyla.org/personal/breeding-research@sha256:" + "b" * 64
        self.compose.write_text(compose_text(bare))
        self.assertEqual(bh_.pin(), bare)

    def test_unpinned_or_other_image_stops(self):
        for image in ("gitea.asyla.org/personal/breeding-research:latest",
                      "gitea.asyla.org/personal/breeding-research:" + "c" * 40,
                      "gitea.asyla.org/personal/breeding-research@sha256:" + "a" * 63,
                      "gitea.asyla.org/personal/breeding-research@sha256:" + "A" * 64,
                      "gitea.asyla.org/personal/breeding-research:main@" + IID,
                      "gitea.asyla.org/personal/other:" + "c" * 40 + "@" + IID,
                      "docker.io/personal/breeding-research@" + IID,
                      "", None):
            with self.subTest(image=image):
                self.compose.write_text(compose_text(image))
                with self.assertRaises(bh_.Stop) as cm:
                    bh_.pin()
                self.assertIn(bh_.PIN_FORM, str(cm.exception))
                self.assertIn("the intake-page image", str(cm.exception))

    def test_unpinned_contacts_nothing(self):
        self.compose.write_text(compose_text("gitea.asyla.org/personal/breeding-research:latest"))
        for argv in (["add"], ["only"], ["deploy"], ["deploy", "--dry-run"]):
            with self.subTest(argv=argv):
                rc, out, err, calls = self.run_main(argv, self.ok_answers("deploy"))
                self.assertEqual((rc, calls), (1, []))
                self.assertIn("not pinned by registry digest", self.one_error(err, "compose.yml"))

    def test_another_services_image_is_not_read(self):
        other = "gitea.asyla.org/personal/breeding-research:" + "d" * 40 + "@sha256:" + "e" * 64
        self.compose.write_text(f"services:\n  breeding-research:\n    image: {other}\n  intake-page:\n"
                                "    image: gitea.asyla.org/personal/breeding-research:latest\n")
        with self.assertRaises(bh_.Stop):
            bh_.pin()

    # ---- dry run
    def steps(self, out):
        return [ln.strip() for ln in out.splitlines() if re.match(r"\s+\d+\. ", ln)]

    def test_dry_run_add(self):
        rc, out, err, calls = self.run_main(["add", "--dry-run"], {}, env={})
        self.assertEqual((rc, calls), (0, []))
        steps = self.steps(out)
        self.assertEqual(len(steps), 3, out)
        self.assertIn(f"d03: {SCRIPT} images (no value", steps[0])
        self.assertIn(f"it must list {WANT}", steps[0])
        self.assertIn(f"d03: {SCRIPT} image-id intake-page -> <intake-page id>, {IID}", steps[1])
        self.assertIn(f"d05: {D05} holder-image add {SID} <intake-page id>", steps[2])
        self.assertNotIn("intake-verify", out)
        self.assertIn("DRY RUN: nothing contacted", out)

    def test_dry_run_only(self):
        rc, out, err, calls = self.run_main(["only", "--dry-run"], {}, env={})
        self.assertEqual((rc, calls), (0, []))
        steps = self.steps(out)
        self.assertEqual(len(steps), 3, out)
        self.assertIn(f"d03: {SCRIPT} intake-verify; it must exit 0 and print {OK!r}", steps[0])
        self.assertIn(f"{SCRIPT} image-id intake-page", steps[1])
        self.assertIn(f"d05: {D05} holder-image only {SID} <intake-page id>", steps[2])
        self.assertNotIn(" images", out)

    def test_dry_run_deploy(self):
        rc, out, err, calls = self.run_main(["deploy", "--dry-run"], {}, env={})
        self.assertEqual((rc, calls), (0, []))
        self.assertTrue(out.startswith("breeding_research_holder.py deploy: intake-page on d03\n"
                                       f"  intake-page: {SID}, image {WANT}\n"), out)
        steps = self.steps(out)
        self.assertEqual(len(steps), 7, out)
        self.assertIn(f"add: d03: {SCRIPT} images", steps[0])
        self.assertIn(f"{SCRIPT} image-id intake-page", steps[1])
        self.assertIn(f"holder-image add {SID} <intake-page id>", steps[2])
        self.assertIn(f"deploy: d03: {SCRIPT} intake-up (the intake-page alone: compose up -d --no-deps "
                      "--pull never intake-page; no value)", steps[3])
        self.assertIn(f"only: d03: {SCRIPT} intake-verify", steps[4])
        self.assertIn(f"{SCRIPT} image-id intake-page", steps[5])
        self.assertIn(f"holder-image only {SID} <intake-page id>", steps[6])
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
            ("d05", f"{D05} holder-image add {SID} {IID}", None, True, 285)])
        self.assertIn("2 image(s) ready on d03, the intake-page pin among them", out)
        self.assertIn(f"[INFO] d05 accepts {IID} for the intake-page too", out)
        self.assertIn("`breeding_research_holder.py only` once its verify passed", out)
        self.assertNotIn("[ERROR]", err)

    def test_add_images_without_the_pin(self):
        other = "gitea.asyla.org/personal/breeding-research:" + "c" * 40 + "@sha256:" + "b" * 64
        for listed in ("postgres:17\n", f"{other}\n", f"{WANT}-other\n", f"x {WANT}\n"):
            with self.subTest(listed=listed):
                answers = self.ok_answers("add")
                answers[" images"] = (0, listed, "")
                rc, out, err, calls = self.run_main(["add"], answers)
                self.assertEqual((rc, len(calls)), (1, 1))
                line = self.one_error(err, "images")
                self.assertIn("does not list this repo's intake-page image", line)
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
                                        (" image-id intake-page", ["add"], 1, "Usage: breeding-research.sh\n")):
            with self.subTest(step=marker, rc=rc_):
                answers = self.ok_answers(argv[0])
                answers[marker] = (rc_, "", text)
                rc, out, err, calls = self.run_main(argv, answers)
                self.assertEqual(rc, 1)
                self.assertNotIn("d05", [c[0] for c in calls])
                line = self.one_error(err, {" images": "images", " intake-verify": "verify",
                                            " image-id intake-page": "image-id"}[marker])
                self.assertIn("older than this change", line)
                self.assertIn("build_host.py d03 build --only bootstrap --apply", line)

    def test_add_images_timeout(self):
        answers = self.ok_answers("add")
        answers[" images"] = (subprocess.TimeoutExpired, "", "")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual((rc, len(calls)), (1, 1))
        self.assertIn("no end on d03 in 900 s", self.one_error(err, "images"))

    def test_image_id_not_the_pins_digest_stops(self):
        for got in ("sha256:" + "b" * 64, "sha256:" + "f" * 64):
            with self.subTest(got=got):
                answers = self.ok_answers("add")
                answers[" image-id intake-page"] = (0, got + "\n", "")
                rc, out, err, calls = self.run_main(["add"], answers)
                self.assertEqual(rc, 1)
                self.assertEqual([c[0] for c in calls], ["d03", "d03"])   # nothing to d05
                line = self.one_error(err, "image-id (breeding-research.sh image-id intake-page")
                self.assertIn(f"{got} is not the pin's digest {IID}", line)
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
        answers[" image-id intake-page"] = (1, "", "[ERROR] image-id: no image here\n")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual(rc, 1)
        self.assertNotIn("d05", [c[0] for c in calls])
        line = self.one_error(err, "image-id (breeding-research.sh image-id intake-page")
        self.assertIn("no image here", line)
        self.assertIn("nothing went to d05", line)

    def test_d05_fails(self):
        for rc5, want in ((1, "exit 1"), (2, "build_host.py d05 build --only bootstrap --apply")):
            with self.subTest(rc=rc5):
                answers = {" holder-image add ": (rc5, "", ""), **self.ok_answers("add")}
                rc, out, err, calls = self.run_main(["add"], answers)
                self.assertEqual((rc, len(calls)), (1, 3))
                self.assertIn(want, self.one_error(err, "holder-image add intake-page"))
                self.assertNotIn("[INFO] d05 accepts", out)

    def test_d05_timeout(self):
        answers = self.ok_answers("add")
        answers[" holder-image "] = (subprocess.TimeoutExpired, "", "")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual((rc, len(calls)), (1, 3))
        self.assertIn("no end on d05 in 285 s", self.one_error(err, "holder-image add intake-page"))

    # ---- only
    def test_only(self):
        rc, out, err, calls = self.run_main(["only"], self.ok_answers("only"), env={})
        self.assertEqual(rc, 0, err)
        self.assertEqual(calls, [
            ("d03", f"{SCRIPT} intake-verify", None, False, 420),
            ("d03", f"{SCRIPT} image-id intake-page", None, False, 60),
            ("d05", f"{D05} holder-image only {SID} {IID}", None, True, 90)])
        self.assertIn(VERIFY_OUT, out)   # intake-verify's lines are shown
        self.assertIn(f"[INFO] d05 accepts only {IID} for the intake-page", out)

    def test_only_verify_fails(self):
        answers = self.ok_answers("only")
        answers[" intake-verify"] = (1, "", "[ERROR] intake-page's /healthz says saving 'no key', not 'ready'\n")
        rc, out, err, calls = self.run_main(["only"], answers)
        self.assertEqual((rc, len(calls)), (1, 1))   # no image-id, nothing to d05
        line = self.one_error(err.replace("[ERROR] intake-page's", "intake-page's"), "verify")
        self.assertIn("exit 1", line)
        self.assertIn("nothing went to d05", line)
        self.assertIn("saving 'no key'", err)   # its lines are shown

    def test_only_verify_exit_0_without_the_ok_line(self):
        for out_text, err_text in (("[INFO] intake-page healthy\n", ""), (f"  {OK_LINE}\n", ""),
                                   (f"x {OK_LINE}\n", ""), ("", f"{OK_LINE}\n")):
            with self.subTest(out=out_text, err=err_text):
                answers = self.ok_answers("only")
                answers[" intake-verify"] = (0, out_text, err_text)
                rc, out, err, calls = self.run_main(["only"], answers, env={})
                self.assertEqual(rc, 1)
                self.assertEqual([c[0] for c in calls], ["d03"])
                line = self.one_error(err, "verify")
                self.assertIn(repr(OK), line)
                self.assertIn("nothing went to d05", line)

    def test_only_verify_timeout(self):
        answers = self.ok_answers("only")
        answers[" intake-verify"] = (subprocess.TimeoutExpired, "", "")
        rc, out, err, calls = self.run_main(["only"], answers)
        self.assertEqual((rc, len(calls)), (1, 1))
        self.assertIn("no end on d03 in 420 s", self.one_error(err, "verify"))

    def test_only_id_not_the_pins_digest_stops(self):
        answers = self.ok_answers("only")
        answers[" image-id intake-page"] = (0, "sha256:" + "b" * 64 + "\n", "")
        rc, out, err, calls = self.run_main(["only"], answers)
        self.assertEqual(rc, 1)
        self.assertEqual([c[0] for c in calls], ["d03", "d03"])
        self.assertIn("is not the pin's digest", self.one_error(err, "image-id"))

    def test_only_d05_fails(self):
        answers = {" holder-image only ": (1, "", ""), **self.ok_answers("only")}
        rc, out, err, calls = self.run_main(["only"], answers)
        self.assertEqual((rc, len(calls)), (1, 3))
        self.one_error(err, "holder-image only intake-page")

    # ---- deploy
    def test_deploy(self):
        rc, out, err, calls = self.run_main(["deploy"], self.ok_answers("deploy"))
        self.assertEqual(rc, 0, err)
        self.assertEqual([c[0] for c in calls], ["d03", "d03", "d05", "d03", "d03", "d03", "d05"])
        self.assertEqual(calls[0][1], f"{SCRIPT} images")
        self.assertEqual(calls[1][1], f"{SCRIPT} image-id intake-page")
        self.assertEqual(calls[2][1], f"{D05} holder-image add {SID} {IID}")      # add before the start
        # The start: intake-page alone, captured, no value over stdin (run_main checks every call's stdin).
        self.assertEqual(calls[3], ("d03", f"{SCRIPT} intake-up", None, False, 300))
        self.assertEqual(calls[4][1], f"{SCRIPT} intake-verify")                   # only's verify first
        self.assertEqual(calls[5][1], f"{SCRIPT} image-id intake-page")
        self.assertEqual(calls[6][1], f"{D05} holder-image only {SID} {IID}")
        self.assertIn(INTAKE_UP_OUT, out)                                          # its lines are shown
        self.assertIn(f"[INFO] d05 accepts {IID} for the intake-page too", out)
        self.assertIn(f"[INFO] d05 accepts only {IID} for the intake-page", out)
        self.assertNotIn("build_host.py", out)

    def test_deploy_needs_no_start_value(self):
        rc, out, err, calls = self.run_main(["deploy"], self.ok_answers("deploy"), env={})
        self.assertEqual(rc, 0, err)
        self.assertEqual(len(calls), 7)

    def test_host_toml_sends_images_no_value(self):
        a = bh_.app_of(bh.load_spec("d03"))
        self.assertEqual(a.get("pull_token_env"), None)   # images gets no value

    def test_deploy_add_fails_starts_nothing(self):
        answers = {" holder-image add ": (1, "", ""), **self.ok_answers("deploy")}
        rc, out, err, calls = self.run_main(["deploy"], answers)
        self.assertEqual(rc, 1)
        self.assertEqual([c[0] for c in calls], ["d03", "d03", "d05"])
        self.assertNotIn("intake-up", " ".join(c[1] for c in calls))
        self.one_error(err, "holder-image add intake-page")

    def test_deploy_intake_up_fails_no_only(self):
        answers = self.ok_answers("deploy")
        answers[" intake-up"] = (3, "", "[ERROR] intake-up: not starting intake-page\n")
        rc, out, err, calls = self.run_main(["deploy"], answers)
        self.assertEqual(rc, 1)
        self.assertEqual([c[0] for c in calls], ["d03", "d03", "d05", "d03"])
        self.assertIn("intake-up: not starting intake-page", err)                  # its lines are shown
        line = self.one_error(err.replace("[ERROR] intake-up:", "intake-up:"), "deploy")
        self.assertIn("exit 3", line)
        self.assertIn("only did not run", line)
        self.assertIn("d05 accepts both images for the intake-page", line)
        self.assertIn("`breeding_research_holder.py only`", line)

    def test_deploy_intake_up_old_tree(self):
        answers = self.ok_answers("deploy")
        answers[" intake-up"] = (2, "", "[ERROR] Unknown: intake-up\nUsage: breeding-research.sh build|...\n")
        rc, out, err, calls = self.run_main(["deploy"], answers)
        self.assertEqual(rc, 1)
        self.assertEqual([c[0] for c in calls], ["d03", "d03", "d05", "d03"])
        line = self.one_error(err.replace("[ERROR] Unknown", "Unknown"), "deploy")
        self.assertIn("older than this change", line)
        self.assertIn("build_host.py d03 build --only bootstrap --apply", line)
        self.assertIn("only did not run", line)
        self.assertNotIn("nothing went to d05", line)

    def test_deploy_intake_up_timeout(self):
        answers = self.ok_answers("deploy")
        answers[" intake-up"] = (subprocess.TimeoutExpired, "", "")
        rc, out, err, calls = self.run_main(["deploy"], answers)
        self.assertEqual((rc, len(calls)), (1, 4))
        self.assertIn("no end on d03 in 300 s", self.one_error(err, "deploy"))

    def test_deploy_verify_fails_stops_before_only(self):
        answers = self.ok_answers("deploy")
        answers[" intake-verify"] = (1, "", "")
        rc, out, err, calls = self.run_main(["deploy"], answers)
        self.assertEqual(rc, 1)
        self.assertEqual([c[0] for c in calls], ["d03", "d03", "d05", "d03", "d03"])
        self.assertIn("nothing went to d05", self.one_error(err, "verify"))


if __name__ == "__main__":
    unittest.main()
