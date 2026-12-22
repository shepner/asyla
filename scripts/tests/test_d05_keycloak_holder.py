#!/usr/bin/env python3
"""Offline test of d05/apps/identity-platform/keycloak_holder.py (theOrg #1716): the plan for add, only
and deploy, what each step sends where and in which order, each Stop, and that no value is ever
printed or on a command line. No SSH and no network: build_host.ssh is replaced by a stand-in that
answers per command and records each call; deploy's build_host.py run is a stand-in for subprocess.run
that records it; any other subprocess.run fails the test. The values are stand-ins made at run time.

    python3 -m unittest scripts/tests/test_d05_keycloak_holder.py
"""
from __future__ import annotations

import contextlib
import copy
import io
import json
import os
import re
import secrets
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "d05/apps/identity-platform"))
import keycloak_holder as kh  # noqa: E402

bh = kh.build_host
TOKEN_ENV = "THEORG_REGISTRY_PULL_TOKEN"
IDP = kh.app_of(bh.load_spec("d05"))
START = IDP["start_env"]
NAMES = [TOKEN_ENV] + START + IDP.get("start_env_optional", [])
SCRIPT = "~/scripts/d05/apps/identity-platform/identity-platform.sh"
HOLDER = "WORKLOAD_IDENTITY_LOCK_WAIT=60 ~/scripts/d05/apps/workload-identity/workload-identity.sh"
# A stand-in of the right form: Renovate moves the real pin (asyla #2466).
GOOD_PIN = "gitea.asyla.org/theorg/identity-platform-keycloak-spiffe:20261222212618@sha256:" + "b" * 64


def _no_contact(*a, **kw):
    raise AssertionError(f"the test reached out: {a[:1]}")


subprocess.run = _no_contact


class FakeSSH:
    """build_host.ssh's stand-in: ANSWERS maps a marker in the command to (rc, stdout, stderr); every
    call is kept as (host, command, stdin, stream, timeout)."""

    def __init__(self, answers: dict[str, tuple[int, str, str]]):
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


class KeycloakHolderTest(unittest.TestCase):
    def setUp(self):
        self.pull_value = "fixture" + secrets.token_hex(8)
        self.env = {TOKEN_ENV: self.pull_value}
        self.start_env = {n: "fixture" + secrets.token_hex(6) for n in START}
        self.pin = kh.keycloak_image()
        self.id = kh.pin_digest(self.pin)
        self.real_ssh = bh.ssh

    def tearDown(self):
        bh.ssh = self.real_ssh

    def run_main(self, argv, answers, env=None, build_rc=0):
        """main(ARGV) with ssh answered by ANSWERS and deploy's build_host.py run answered by BUILD_RC;
        the calls in order, the build as ("here", its argv joined, None, None, the env it got)."""
        fake = FakeSSH(answers)
        bh.ssh = fake

        def build(cmd, env=None, **kw):
            fake.calls.append(("here", " ".join(cmd), None, None, env))
            return subprocess.CompletedProcess(cmd, build_rc)

        out, err = io.StringIO(), io.StringIO()
        saved = {k: os.environ.get(k) for k in NAMES}
        for k in NAMES:
            os.environ.pop(k, None)
        os.environ.update(self.env if env is None else env)
        try:
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err), \
                    mock.patch.object(kh.subprocess, "run", build):
                rc = kh.main(argv)
        finally:
            for k, v in saved.items():
                if v is None:
                    os.environ.pop(k, None)
                else:
                    os.environ[k] = v
        values = [self.pull_value] + list(self.start_env.values())
        for v in values:
            self.assertNotIn(v, out.getvalue() + err.getvalue(), "a value was printed")
            for host, command, _, _, _ in fake.calls:
                self.assertNotIn(v, command, "a value was on a command line")
        return rc, out.getvalue(), err.getvalue(), fake.calls

    def ok_answers(self, how):
        # images lists the default services' images only: never the keycloak-spiffe pin.
        imgs = (0, "quay.io/keycloak/keycloak:26.8.2@sha256:" + "a" * 64 + "\npostgres:16.14\n", "[INFO] pulled\n")
        first = {"add": [(" images", imgs)],
                 "only": [(" verify", (0, f"[INFO] keycloak-db healthy\n{kh.VERIFY_OK}\n", ""))],
                 "deploy": [(" images", imgs), (" verify", (0, f"{kh.VERIFY_OK}\n", ""))]}[how]
        return {**dict(first), " image-id keycloak": (0, self.id + "\n", ""), " holder-image ": (0, "", "")}

    def deploy_env(self):
        return {**self.env, **self.start_env}

    def one_error(self, err, step):
        errors = [ln for ln in err.splitlines() if ln.startswith("[ERROR]")]
        self.assertEqual(len(errors), 1, err)
        self.assertTrue(errors[0].startswith(f"[ERROR] {step}"), errors[0])
        return errors[0]

    # ---- constants and the pin
    def test_spiffe_id_is_d05s(self):
        roles = json.loads((REPO / "d05/apps/workload-identity/hostid/spiffe-roles.json").read_text())
        self.assertEqual((kh.HOST, kh.APP, kh.SERVICE, kh.HOLDER_HOST, kh.HOLDER_APP),
                         ("d05", "identity-platform", "keycloak", "d05", "workload-identity"))
        self.assertEqual(kh.SPIFFE_ID, "spiffe://theorg.asyla.org/d05/identity-platform/keycloak")
        mine = [h for h in roles["holders"]
                if (h.get("host"), h.get("stack"), h.get("service")) == ("d05", "identity-platform", "keycloak")
                or h.get("spiffe_id") == kh.SPIFFE_ID]
        if not mine:
            self.skipTest("d05's spiffe-roles.json has no d05 identity-platform keycloak holder yet (it comes "
                          "with secrets-vault b814a6e7, PR 1 of theOrg #1716); this check runs once it is merged")
        self.assertEqual(len(mine), 1, mine)
        self.assertEqual((mine[0]["host"], mine[0]["stack"], mine[0]["service"], mine[0]["spiffe_id"]),
                         ("d05", "identity-platform", "keycloak", kh.SPIFFE_ID))

    def test_constants(self):
        self.assertEqual(kh.HOLDER_LOCK_WAIT, 60)
        self.assertEqual(kh.HOLDER_TIMEOUT, {"add": 285, "only": 90})
        self.assertEqual((kh.IMAGES_TIMEOUT, kh.IMAGE_ID_TIMEOUT, kh.VERIFY_TIMEOUT), (900, 60, 900))
        self.assertEqual(kh.VERIFY_OK, "[INFO] keycloak healthy, started through SecretSpec by its SPIFFE identity")

    def test_pin_is_the_overrides_image(self):
        # The form, not the value: Renovate moves the pin (asyla #2466).
        self.assertRegex(self.pin, r"^gitea\.asyla\.org/theorg/identity-platform-keycloak-spiffe:[0-9]{14}"
                                   r"@sha256:[0-9a-f]{64}$")
        images = re.findall(r"^    image: (\S+)$", kh.OVERRIDE.read_text(), re.MULTILINE)
        self.assertEqual(images, [self.pin])
        self.assertEqual(self.id, self.pin[-71:])

    def test_unpinned_override_stops(self):
        for image in ("gitea.asyla.org/theorg/identity-platform-keycloak-spiffe:${IDENTITY_PLATFORM_TAG:?}",
                      "gitea.asyla.org/theorg/identity-platform-keycloak-spiffe:latest",
                      "gitea.asyla.org/theorg/identity-platform-keycloak-spiffe:" + "a" * 40 + "@sha256:" + "b" * 64,
                      GOOD_PIN.split("@")[0],
                      "quay.io/keycloak/keycloak:26.8.2@sha256:" + "a" * 64):
            with self.subTest(image=image), tempfile.TemporaryDirectory() as d:
                p = Path(d) / "compose.keycloak-spiffe.yml"
                p.write_text(f"services:\n  keycloak:\n    init: true\n    image: {image}\n")
                with self.assertRaises(kh.Stop):
                    kh.keycloak_image(p)

    def test_other_services_image_is_not_the_pin(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "compose.keycloak-spiffe.yml"
            p.write_text(f"services:\n  openldap:\n    image: {GOOD_PIN}\n  keycloak:\n    init: true\n"
                         f"volumes:\n  x:\n    image: {GOOD_PIN}\n")
            with self.assertRaises(kh.Stop):
                kh.keycloak_image(p)

    def test_verify_ok_is_identity_platform_sh_line(self):
        text = (REPO / "d05/apps/identity-platform/identity-platform.sh").read_text()
        if "image-id" not in text:
            self.skipTest("identity-platform.sh is not yet this change (no image-id switch)")
        self.assertTrue(kh.VERIFY_OK in text, f"identity-platform.sh does not print {kh.VERIFY_OK!r}")

    # ---- dry run
    def test_dry_run_add(self):
        rc, out, err, calls = self.run_main(["add", "--dry-run"], {}, env={})
        self.assertEqual((rc, calls), (0, []))
        self.assertIn("identity-platform.sh images (the pull token over SSH stdin); it must exit 0", out)
        self.assertIn(f"identity-platform.sh image-id keycloak -> <id>; it must be {self.id}", out)
        self.assertIn(f"{HOLDER} holder-image add {kh.SPIFFE_ID} <id>", out)
        self.assertIn(self.pin, out)
        self.assertIn("DRY RUN: nothing contacted", out)

    def test_dry_run_only(self):
        rc, out, err, calls = self.run_main(["only", "--dry-run"], {}, env={})
        self.assertEqual((rc, calls), (0, []))
        self.assertIn(f"identity-platform.sh verify; it must exit 0 and print {kh.VERIFY_OK!r}", out)
        self.assertIn(f"holder-image only {kh.SPIFFE_ID} <id>", out)
        self.assertNotIn(" images", out)

    def test_dry_run_deploy(self):
        rc, out, err, calls = self.run_main(["deploy", "--dry-run"], {}, env={})
        self.assertEqual((rc, calls), (0, []))
        lines = [ln.strip() for ln in out.splitlines()]
        steps = [ln for ln in lines if ln[:2] in {f"{i}." for i in range(1, 10)}]
        self.assertEqual(len(steps), 8, out)
        # theOrg #1891: up takes no value, so start_env is empty and the pull token is the only one.
        self.assertEqual(START, [])
        self.assertIn("here: the pull token (start_env is empty) must be set", steps[0])
        self.assertNotIn("  ", steps[0])
        self.assertIn("identity-platform.sh images", steps[1])
        self.assertIn("image-id keycloak", steps[2])
        self.assertIn(f"holder-image add {kh.SPIFFE_ID} <id>", steps[3])
        self.assertIn("build_host.py d05 build --only apps --app identity-platform --apply", steps[4])
        self.assertNotIn("--confirm", steps[4])
        self.assertIn("identity-platform.sh verify", steps[5])
        self.assertIn(f"holder-image only {kh.SPIFFE_ID} <id>", steps[7])
        self.assertIn("DRY RUN: nothing contacted", out)

    def test_plan_names_a_nonempty_start_env(self):
        spec = copy.deepcopy(bh.load_spec("d05"))
        kh.app_of(spec)["start_env"] = ["IDP_FIXTURE_ONE", "IDP_FIXTURE_TWO"]
        steps = kh.plan("deploy", spec, self.pin)
        self.assertIn("here: the pull token and start_env IDP_FIXTURE_ONE, IDP_FIXTURE_TWO must be set", steps[0])

    # ---- add
    def test_add(self):
        rc, out, err, calls = self.run_main(["add"], self.ok_answers("add"))
        self.assertEqual(rc, 0, err)
        self.assertEqual([c[0] for c in calls], ["d05", "d05", "d05"])
        host, cmd, stdin, stream, timeout = calls[0]
        self.assertIn(f"{SCRIPT} images", cmd)
        self.assertIn("IDENTITY_PLATFORM_REGISTRY_PULL_TOKEN", cmd)
        self.assertEqual(stdin, self.pull_value + "\n")
        self.assertEqual((stream, timeout), (False, 900))
        self.assertEqual(calls[1][1:], (f"{SCRIPT} image-id keycloak", None, False, 60))
        self.assertEqual(calls[2][1:], (f"{HOLDER} holder-image add {kh.SPIFFE_ID} {self.id}", None, True, 285))
        self.assertIn(f"[INFO] d05 accepts {self.id} for keycloak too", out)
        self.assertNotIn("[ERROR]", err)

    def test_add_sends_no_start_value(self):
        rc, out, err, calls = self.run_main(["add"], self.ok_answers("add"), env=self.deploy_env())
        self.assertEqual(rc, 0, err)
        self.assertEqual(calls[0][2], self.pull_value + "\n")
        self.assertTrue(all(c[2] is None for c in calls[1:]))
        for n in START:
            self.assertNotIn(n, calls[0][1])

    def test_add_without_token_contacts_nothing(self):
        rc, out, err, calls = self.run_main(["add"], self.ok_answers("add"), env={})
        self.assertEqual((rc, calls), (1, []))
        self.assertIn(TOKEN_ENV, self.one_error(err, "images"))

    def test_add_images_fails_redacted(self):
        answers = self.ok_answers("add")
        answers[" images"] = (1, "", f"[ERROR] login with {self.pull_value} refused\n")
        rc, out, err, calls = self.run_main(["add"], answers)   # run_main checks the token is not printed
        self.assertEqual((rc, len(calls)), (1, 1))
        self.assertIn("[ERROR] login with ... refused", err)
        self.assertIn("nothing went to workload-identity",
                      self.one_error(err.replace("[ERROR] login with", "login with"), "images"))

    def test_add_images_timeout(self):
        answers = self.ok_answers("add")
        answers[" images"] = (subprocess.TimeoutExpired, "", "")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual((rc, len(calls)), (1, 1))
        self.assertIn("no end on d05 in 900 s", self.one_error(err, "images"))

    def test_image_id_usage_answer(self):
        answers = self.ok_answers("add")
        answers[" image-id keycloak"] = (2, "", "Usage: identity-platform.sh [switch ...]\n  up ...\n")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual(rc, 1)
        self.assertEqual(len(calls), 2)
        line = self.one_error(err, "image-id")
        self.assertIn("older than this change", line)
        self.assertIn("build_host.py d05 build --only bootstrap --apply", line)

    def test_image_id_bad_ids(self):
        for bad in ("sha256:abc", "sha256:" + "B" * 64, "", self.id + " extra", "img:1"):
            with self.subTest(bad=bad):
                answers = self.ok_answers("add")
                answers[" image-id keycloak"] = (0, bad + "\n", "")
                rc, out, err, calls = self.run_main(["add"], answers)
                self.assertEqual(rc, 1)
                self.assertEqual(len(calls), 2)   # nothing to workload-identity
                self.assertIn("bootstrap", self.one_error(err, "image-id"))

    def test_image_id_not_the_pins_digest(self):
        other = "sha256:" + "e" * 64   # e.g. the plain keycloak's, or a per-platform manifest's
        answers = self.ok_answers("add")
        answers[" image-id keycloak"] = (0, other + "\n", "")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual((rc, len(calls)), (1, 2))
        line = self.one_error(err, "image-id")
        self.assertIn("not this change", line)
        self.assertIn("containerd", line)
        self.assertIn(self.id, line)
        self.assertIn("build_host.py d05 build --only bootstrap --apply", line)

    def test_image_id_fails(self):
        answers = self.ok_answers("add")
        answers[" image-id keycloak"] = (1, "", "[ERROR] image-id: no image here; run images\n")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual((rc, len(calls)), (1, 2))
        self.assertIn("no image here", self.one_error(err, "image-id"))

    def test_holder_image_fails(self):
        for rc5, want in ((1, "exit 1"), (2, "build_host.py d05 build --only bootstrap --apply")):
            with self.subTest(rc=rc5):
                answers = self.ok_answers("add")
                answers[" holder-image "] = (rc5, "", "")
                rc, out, err, calls = self.run_main(["add"], answers)
                self.assertEqual((rc, len(calls)), (1, 3))
                self.assertIn(want, self.one_error(err, "holder-image add"))
                self.assertNotIn("[INFO] d05 accepts", out)

    # ---- only
    def test_only(self):
        rc, out, err, calls = self.run_main(["only"], self.ok_answers("only"), env={})
        self.assertEqual(rc, 0, err)
        self.assertEqual(calls[0], ("d05", f"{SCRIPT} verify", None, False, 900))
        self.assertIn(f"[INFO] keycloak-db healthy\n{kh.VERIFY_OK}\n", out)   # verify's lines are shown
        self.assertEqual(calls[1][1], f"{SCRIPT} image-id keycloak")
        self.assertEqual(calls[2][1:], (f"{HOLDER} holder-image only {kh.SPIFFE_ID} {self.id}", None, True, 90))
        self.assertEqual(len(calls), 3)
        self.assertIn(f"[INFO] d05 accepts only {self.id} for keycloak", out)

    def test_only_sends_no_token(self):
        rc, out, err, calls = self.run_main(["only"], self.ok_answers("only"))
        self.assertEqual(rc, 0, err)
        self.assertTrue(all(c[2] is None for c in calls))
        self.assertFalse(any("images" in c[1] for c in calls))

    def test_only_verify_fails(self):
        answers = self.ok_answers("only")
        answers[" verify"] = (1, f"{kh.VERIFY_OK}\n", "[ERROR] keycloak's environment names KC_DB_PASSWORD\n")
        rc, out, err, calls = self.run_main(["only"], answers)
        self.assertEqual((rc, len(calls)), (1, 1))
        self.assertIn("nothing went to workload-identity", self.one_error(
            err.replace("[ERROR] keycloak's", "keycloak's"), "verify"))

    def test_only_verify_exit_0_without_the_line(self):
        for out_text in ("[INFO] keycloak-db, openldap and keycloak are healthy\n", "",
                         "  " + kh.VERIFY_OK + "\n", f"x {kh.VERIFY_OK}\n", kh.VERIFY_OK[:-1] + "\n"):
            with self.subTest(out=out_text):
                answers = self.ok_answers("only")
                answers[" verify"] = (0, out_text, "")
                rc, out, err, calls = self.run_main(["only"], answers, env={})
                self.assertEqual(rc, 1)
                self.assertEqual([c[0] for c in calls], ["d05"])   # no image-id, nothing to workload-identity
                line = self.one_error(err, "verify")
                self.assertIn("nothing went to workload-identity", line)
                self.assertIn(kh.VERIFY_OK, line)
                self.assertIn(out_text, out)

    def test_only_holder_image_fails(self):
        answers = self.ok_answers("only")
        answers[" holder-image "] = (1, "", "")
        rc, out, err, calls = self.run_main(["only"], answers)
        self.assertEqual((rc, len(calls)), (1, 3))
        self.one_error(err, "holder-image only")

    # ---- deploy
    def test_deploy(self):
        rc, out, err, calls = self.run_main(["deploy"], self.ok_answers("deploy"), env=self.deploy_env())
        self.assertEqual(rc, 0, err)
        self.assertEqual([c[0] for c in calls], ["d05", "d05", "d05", "here", "d05", "d05", "d05"])
        self.assertIn(" images", calls[0][1])
        self.assertIn("holder-image add", calls[2][1])
        self.assertEqual(calls[3][1], f"{sys.executable} {REPO / 'scripts/build_host.py'} d05 build --only apps "
                                      "--app identity-platform --apply")
        build_env = calls[3][4]
        self.assertEqual(build_env[TOKEN_ENV], self.pull_value)
        for n, v in self.start_env.items():
            self.assertEqual(build_env[n], v)
        self.assertIn(" verify", calls[4][1])
        self.assertIn("holder-image only", calls[6][1])
        self.assertIn(f"[INFO] d05 accepts only {self.id} for keycloak", out)

    def test_deploy_without_start_values_contacts_nothing(self):
        for missing in [TOKEN_ENV] + START:
            with self.subTest(missing=missing):
                env = self.deploy_env()
                env.pop(missing)
                rc, out, err, calls = self.run_main(["deploy"], self.ok_answers("deploy"), env=env)
                self.assertEqual((rc, calls), (1, []))
                self.assertIn(missing, self.one_error(err, "start values"))

    def test_deploy_add_fails_builds_nothing(self):
        answers = self.ok_answers("deploy")
        answers[" holder-image "] = (1, "", "")
        rc, out, err, calls = self.run_main(["deploy"], answers, env=self.deploy_env())
        self.assertEqual(rc, 1)
        self.assertEqual([c[0] for c in calls], ["d05", "d05", "d05"])
        self.one_error(err, "holder-image add")

    def test_deploy_build_fails_no_only(self):
        rc, out, err, calls = self.run_main(["deploy"], self.ok_answers("deploy"), env=self.deploy_env(),
                                            build_rc=3)
        self.assertEqual(rc, 1)
        self.assertEqual([c[0] for c in calls], ["d05", "d05", "d05", "here"])
        line = self.one_error(err, "deploy")
        self.assertIn("exit 3", line)
        self.assertIn("only did not run", line)
        self.assertIn("d05 accepts both images", line)


if __name__ == "__main__":
    unittest.main()
