#!/usr/bin/env python3
"""Offline test of d06/apps/communications/relay_holder.py (asyla #1861): the plan for add, only and
deploy, what each step sends where and in which order, each Stop, and that no value is ever printed or
on a command line. No SSH and no network: build_host.ssh is replaced by a stand-in that answers per
command and records each call; deploy's build_host.py run is a stand-in for subprocess.run that records
it; any other subprocess.run fails the test. The values are stand-ins made at run time.

    python3 -m unittest scripts/tests/test_d06_relay_holder.py
"""
from __future__ import annotations

import contextlib
import io
import json
import os
import secrets
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "d06/apps/communications"))
import relay_holder as rh  # noqa: E402

bh = rh.build_host
TOKEN_ENV = "THEORG_REGISTRY_PULL_TOKEN"
ID = "sha256:" + "b" * 64
COMMS = rh.app_of(bh.load_spec("d06"))
START = COMMS["start_env"]
OPTIONAL = COMMS["start_env_optional"]
NAMES = [TOKEN_ENV] + START + OPTIONAL
OK_LINE = rh.VERIFY_OK + " (gauge 1), on compose.yml's image; probe OK"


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


class RelayHolderTest(unittest.TestCase):
    def setUp(self):
        self.pull_value = "fixture" + secrets.token_hex(8)
        self.env = {TOKEN_ENV: self.pull_value}
        self.start_env = {n: "fixture" + secrets.token_hex(6) for n in START}
        self.pin = rh.relay_image()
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
                    mock.patch.object(rh.subprocess, "run", build):
                rc = rh.main(argv)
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
        first = {"add": [(" images", (0, f"img:1\n{self.pin}\nimg:2\n", "[INFO] pulled\n"))],
                 "only": [(" verify", (0, f"[INFO] chat-api up\n{OK_LINE}\n", ""))],
                 "deploy": [(" images", (0, f"img:1\n{self.pin}\nimg:2\n", "")),
                            (" verify", (0, f"{OK_LINE}\n", ""))]}[how]
        return {**dict(first), " image-id mail-relay": (0, ID + "\n", ""), " holder-image ": (0, "", "")}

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
        mine = [h for h in roles["holders"]
                if (h["host"], h["stack"], h["service"]) == ("d06", "communications", "mail-relay")]
        self.assertEqual(len(mine), 1)
        self.assertEqual(rh.SPIFFE_ID, mine[0]["spiffe_id"])
        self.assertEqual((rh.HOST, rh.APP, rh.SERVICE, rh.HOLDER_HOST, rh.HOLDER_APP),
                         ("d06", "communications", "mail-relay", "d05", "workload-identity"))

    def test_constants(self):
        self.assertEqual(rh.HOLDER_LOCK_WAIT, 60)
        self.assertEqual(rh.HOLDER_TIMEOUT, {"add": 285, "only": 90})
        self.assertEqual((rh.IMAGES_TIMEOUT, rh.IMAGE_ID_TIMEOUT, rh.VERIFY_TIMEOUT), (900, 60, 900))

    def test_pin_is_compose_yml_at_6ff1842a(self):
        self.assertTrue(self.pin.startswith(
            "gitea.asyla.org/theorg/communications-mail-relay:6ff1842a27931ec34c30abda10803643d984a18c@sha256:"))
        self.assertRegex(self.pin, r"@sha256:[0-9a-f]{64}$")

    def test_unpinned_compose_stops(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "compose.yml"
            p.write_text("services:\n  mail-relay:\n    image: gitea.asyla.org/theorg/communications-mail-relay:latest\n")
            with self.assertRaises(rh.Stop):
                rh.relay_image(p)

    # ---- dry run
    def test_dry_run_add(self):
        rc, out, err, calls = self.run_main(["add", "--dry-run"], {}, env={})
        self.assertEqual((rc, calls), (0, []))
        self.assertIn("communications.sh images (the pull token over SSH stdin); it must list " + self.pin, out)
        self.assertIn("communications.sh image-id mail-relay", out)
        self.assertIn("WORKLOAD_IDENTITY_LOCK_WAIT=60 ~/scripts/d05/apps/workload-identity/workload-identity.sh "
                      f"holder-image add {rh.SPIFFE_ID} <id>", out)
        self.assertIn("DRY RUN: nothing contacted", out)

    def test_dry_run_only(self):
        rc, out, err, calls = self.run_main(["only", "--dry-run"], {}, env={})
        self.assertEqual((rc, calls), (0, []))
        self.assertIn(f"communications.sh verify; it must exit 0 and print {rh.VERIFY_OK!r}", out)
        self.assertIn(f"holder-image only {rh.SPIFFE_ID} <id>", out)
        self.assertNotIn(" images", out)

    # ---- add
    def test_add(self):
        rc, out, err, calls = self.run_main(["add"], self.ok_answers("add"))
        self.assertEqual(rc, 0, err)
        self.assertEqual([c[0] for c in calls], ["d06", "d06", "d05"])
        host, cmd, stdin, stream, timeout = calls[0]
        self.assertIn("~/scripts/d06/apps/communications/communications.sh images", cmd)
        self.assertIn("COMMUNICATIONS_REGISTRY_PULL_TOKEN", cmd)
        self.assertEqual(stdin, self.pull_value + "\n")
        self.assertEqual((stream, timeout), (False, 900))
        self.assertEqual(calls[1][1:], ("~/scripts/d06/apps/communications/communications.sh image-id mail-relay",
                                        None, False, 60))
        self.assertEqual(calls[2][1:], ("WORKLOAD_IDENTITY_LOCK_WAIT=60 ~/scripts/d05/apps/workload-identity/"
                                        f"workload-identity.sh holder-image add {rh.SPIFFE_ID} {ID}",
                                        None, True, 285))
        self.assertIn(f"[INFO] d05 accepts {ID} for mail-relay too", out)
        self.assertNotIn("[ERROR]", err)

    def test_add_without_token_contacts_nothing(self):
        rc, out, err, calls = self.run_main(["add"], self.ok_answers("add"), env={})
        self.assertEqual((rc, calls), (1, []))
        self.assertIn(TOKEN_ENV, self.one_error(err, "images"))

    def test_add_images_without_the_pin(self):
        answers = self.ok_answers("add")
        old = "gitea.asyla.org/theorg/communications-mail-relay:aa1af97aba037256eb10b0de16bd5b91bcab870e"
        answers[" images"] = (0, f"img:1\n{old}\n", "")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual(rc, 1)
        self.assertEqual(len(calls), 1)
        line = self.one_error(err, "images")
        self.assertIn("not this change", line)
        self.assertIn("build_host.py d06 build --only bootstrap --apply", line)

    def test_add_images_with_the_pin_as_part_of_a_line(self):
        answers = self.ok_answers("add")
        answers[" images"] = (0, f"{self.pin}-other\n", "")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual((rc, len(calls)), (1, 1))

    def test_add_images_fails_redacted(self):
        answers = self.ok_answers("add")
        answers[" images"] = (1, "", f"[ERROR] login with {self.pull_value} refused\n")
        rc, out, err, calls = self.run_main(["add"], answers)   # run_main checks the token is not printed
        self.assertEqual((rc, len(calls)), (1, 1))
        self.assertIn("[ERROR] login with ... refused", err)
        self.one_error(err.replace("[ERROR] login with", "login with"), "images")

    def test_add_images_timeout(self):
        answers = self.ok_answers("add")
        answers[" images"] = (subprocess.TimeoutExpired, "", "")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual((rc, len(calls)), (1, 1))
        self.assertIn("no end on d06 in 900 s", self.one_error(err, "images"))

    def test_image_id_usage_answer(self):
        answers = self.ok_answers("add")
        answers[" image-id mail-relay"] = (1, "", "Usage: communications.sh [switch ...]\n  up ...\n")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual(rc, 1)
        self.assertEqual([c[0] for c in calls], ["d06", "d06"])
        line = self.one_error(err, "image-id")
        self.assertIn("older than this change", line)
        self.assertIn("build_host.py d06 build --only bootstrap --apply", line)

    def test_image_id_bad_ids(self):
        for bad in ("sha256:abc", "sha256:" + "B" * 64, "", ID + " extra", "img:1"):
            with self.subTest(bad=bad):
                answers = self.ok_answers("add")
                answers[" image-id mail-relay"] = (0, bad + "\n", "")
                rc, out, err, calls = self.run_main(["add"], answers)
                self.assertEqual(rc, 1)
                self.assertNotIn("d05", [c[0] for c in calls])
                self.assertIn("bootstrap", self.one_error(err, "image-id"))

    def test_image_id_fails(self):
        answers = self.ok_answers("add")
        answers[" image-id mail-relay"] = (1, "", "[ERROR] image-id: no image here\n")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual(rc, 1)
        self.assertNotIn("d05", [c[0] for c in calls])
        self.assertIn("no image here", self.one_error(err, "image-id"))

    def test_d05_fails(self):
        for rc5, want in ((1, "exit 1"), (2, "build_host.py d05 build --only bootstrap --apply")):
            with self.subTest(rc=rc5):
                answers = self.ok_answers("add")
                answers[" holder-image "] = (rc5, "", "")
                rc, out, err, calls = self.run_main(["add"], answers)
                self.assertEqual(rc, 1)
                self.assertEqual(len(calls), 3)
                self.assertIn(want, self.one_error(err, "holder-image add"))
                self.assertNotIn("[INFO] d05 accepts", out)

    # ---- only
    def test_only(self):
        rc, out, err, calls = self.run_main(["only"], self.ok_answers("only"), env={})
        self.assertEqual(rc, 0, err)
        self.assertEqual(calls[0], ("d06", "~/scripts/d06/apps/communications/communications.sh verify", None, False, 900))
        self.assertIn(f"[INFO] chat-api up\n{OK_LINE}\n", out)   # verify's lines are shown
        self.assertEqual(calls[1][1], "~/scripts/d06/apps/communications/communications.sh image-id mail-relay")
        self.assertEqual(calls[2][1:], ("WORKLOAD_IDENTITY_LOCK_WAIT=60 ~/scripts/d05/apps/workload-identity/"
                                        f"workload-identity.sh holder-image only {rh.SPIFFE_ID} {ID}",
                                        None, True, 90))
        self.assertEqual(len(calls), 3)
        self.assertIn(f"[INFO] d05 accepts only {ID} for mail-relay", out)

    def test_only_sends_no_token(self):
        rc, out, err, calls = self.run_main(["only"], self.ok_answers("only"))
        self.assertEqual(rc, 0, err)
        self.assertTrue(all(c[2] is None for c in calls))
        self.assertFalse(any("images" in c[1] for c in calls))

    def test_only_verify_fails(self):
        answers = self.ok_answers("only")
        answers[" verify"] = (1, "", "")
        rc, out, err, calls = self.run_main(["only"], answers)
        self.assertEqual(rc, 1)
        self.assertEqual(len(calls), 1)
        self.assertIn("nothing went to d05", self.one_error(err, "verify"))

    def test_only_d05_fails(self):
        answers = self.ok_answers("only")
        answers[" holder-image "] = (1, "", "")
        rc, out, err, calls = self.run_main(["only"], answers)
        self.assertEqual((rc, len(calls)), (1, 3))
        self.one_error(err, "holder-image only")

    def test_only_verify_exit_0_without_the_healthy_line(self):
        warn = "[WARN] mail-relay is not deployed (no container in project communications)\n"
        for out_text, err_text in (("[INFO] chat-api up\n", warn), ("", ""),
                                   ("  " + OK_LINE + "\n", ""), (f"x {OK_LINE}\n", "")):
            with self.subTest(out=out_text):
                answers = self.ok_answers("only")
                answers[" verify"] = (0, out_text, err_text)
                rc, out, err, calls = self.run_main(["only"], answers, env={})
                self.assertEqual(rc, 1)
                self.assertEqual([c[0] for c in calls], ["d06"])   # no image-id, nothing to d05
                line = self.one_error(err, "verify")
                self.assertIn("nothing went to d05", line)
                self.assertIn(rh.VERIFY_OK, line)
                self.assertIn(out_text, out)
                self.assertIn(err_text, err)   # verify's lines are shown

    def test_verify_ok_is_communications_sh_line(self):
        text = (REPO / "d06/apps/communications/communications.sh").read_text()
        self.assertIn(f'echo "{rh.VERIFY_OK} (', text)

    # ---- deploy
    def test_dry_run_deploy(self):
        rc, out, err, calls = self.run_main(["deploy", "--dry-run"], {}, env={})
        self.assertEqual((rc, calls), (0, []))
        lines = [ln.strip() for ln in out.splitlines()]
        steps = [ln for ln in lines if ln[:2] in {f"{i}." for i in range(1, 10)}]
        self.assertEqual(len(steps), 8, out)
        self.assertIn("start_env " + ", ".join(START), steps[0])
        self.assertIn("communications.sh images", steps[1])
        self.assertIn(f"holder-image add {rh.SPIFFE_ID} <id>", steps[3])
        self.assertIn("build_host.py d06 build --only apps --app communications --apply", steps[4])
        self.assertIn("communications.sh verify", steps[5])
        self.assertIn(f"holder-image only {rh.SPIFFE_ID} <id>", steps[7])
        self.assertIn("DRY RUN: nothing contacted", out)

    def test_deploy(self):
        rc, out, err, calls = self.run_main(["deploy"], self.ok_answers("deploy"), env=self.deploy_env())
        self.assertEqual(rc, 0, err)
        self.assertEqual([c[0] for c in calls], ["d06", "d06", "d05", "here", "d06", "d06", "d05"])
        self.assertIn(" images", calls[0][1])
        self.assertIn("holder-image add", calls[2][1])
        self.assertEqual(calls[3][1], f"{sys.executable} {REPO / 'scripts/build_host.py'} d06 build --only apps "
                                      "--app communications --apply")
        build_env = calls[3][4]
        self.assertEqual(build_env[TOKEN_ENV], self.pull_value)
        for n, v in self.start_env.items():
            self.assertEqual(build_env[n], v)
        self.assertIn(" verify", calls[4][1])
        self.assertIn("holder-image only", calls[6][1])
        self.assertIn(f"[INFO] d05 accepts only {ID} for mail-relay", out)

    def test_deploy_without_start_values_contacts_nothing(self):
        env = self.deploy_env()
        env.pop(START[0])
        rc, out, err, calls = self.run_main(["deploy"], self.ok_answers("deploy"), env=env)
        self.assertEqual((rc, calls), (1, []))
        self.assertIn(START[0], self.one_error(err, "start values"))

    def test_deploy_add_fails_builds_nothing(self):
        answers = self.ok_answers("deploy")
        answers[" holder-image "] = (1, "", "")
        rc, out, err, calls = self.run_main(["deploy"], answers, env=self.deploy_env())
        self.assertEqual(rc, 1)
        self.assertEqual([c[0] for c in calls], ["d06", "d06", "d05"])
        self.one_error(err, "holder-image add")

    def test_deploy_build_fails_no_only(self):
        rc, out, err, calls = self.run_main(["deploy"], self.ok_answers("deploy"), env=self.deploy_env(),
                                            build_rc=3)
        self.assertEqual(rc, 1)
        self.assertEqual([c[0] for c in calls], ["d06", "d06", "d05", "here"])
        line = self.one_error(err, "deploy")
        self.assertIn("exit 3", line)
        self.assertIn("only did not run", line)
        self.assertIn("d05 accepts both images", line)


if __name__ == "__main__":
    unittest.main()
