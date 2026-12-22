#!/usr/bin/env python3
"""Offline test of d06/apps/living-ops/living_ops_holder.py (asyla #1948, theOrg #1635): two holders
(the collector and oauth2-proxy); the plan for add, only and deploy, what each step sends where and in
which order (both image ids before d05), each Stop, and that the pull token's value is never printed or
on a command line. No SSH and no network: build_host.ssh is replaced by a stand-in that answers per
command and records each call; deploy's build_host.py run is a stand-in for subprocess.run that
records it; any other subprocess.run fails the test. The value is a stand-in made at run time. The
harness is test_d06_relay_holder.py's.

    python3 -m unittest scripts/tests/test_d06_living_ops_holder.py
"""
from __future__ import annotations

import contextlib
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
sys.path.insert(0, str(REPO / "d06/apps/living-ops"))
import living_ops_holder as lh  # noqa: E402

bh = lh.build_host
TOKEN_ENV = "THEORG_REGISTRY_PULL_TOKEN"
CID = "sha256:" + "b" * 64          # the collector's image id
PID = "sha256:" + "e" * 64          # oauth2-proxy's
SCRIPT = "~/scripts/d06/apps/living-ops/living-ops.sh"
D05 = "WORKLOAD_IDENTITY_LOCK_WAIT=60 ~/scripts/d05/apps/workload-identity/workload-identity.sh"
CSID = "spiffe://theorg.asyla.org/d06/living-ops/collector"
PSID = "spiffe://theorg.asyla.org/d06/living-ops/oauth2-proxy"
C_OK = lh.HOLDERS["collector"]["verify_ok"]
P_OK = lh.HOLDERS["oauth2-proxy"]["verify_ok"]
OK_LINE = (C_OK + " (data.json since its start: prometheus real, no HTTP 401/403 or svid unavailable; image "
           + CID + ")")
PROXY_OK_LINE = P_OK + " (healthy since 2026-12-07T14:00:05Z; image " + PID + ")"
VERIFY_OUT = f"[INFO] collector healthy\n{OK_LINE}\n{PROXY_OK_LINE}\n[INFO] web healthy, publishing 443/tcp -> 10.0.0.65:3042 only\n"


def _no_contact(*a, **kw):
    raise AssertionError(f"the test reached out: {a[:1]}")


subprocess.run = _no_contact


class FakeSSH:
    """build_host.ssh's stand-in: ANSWERS maps a marker in the command to (rc, stdout, stderr); the
    first marker found wins (dict order); every call is kept as (host, command, stdin, stream, timeout)."""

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


class LivingOpsHolderTest(unittest.TestCase):
    def setUp(self):
        self.pull_value = "fixture" + secrets.token_hex(8)
        self.env = {TOKEN_ENV: self.pull_value}
        self.pins = lh.pins()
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
        saved = os.environ.get(TOKEN_ENV)
        os.environ.pop(TOKEN_ENV, None)
        os.environ.update(self.env if env is None else env)
        try:
            with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err), \
                    mock.patch.object(lh.subprocess, "run", build):
                rc = lh.main(argv)
        finally:
            if saved is None:
                os.environ.pop(TOKEN_ENV, None)
            else:
                os.environ[TOKEN_ENV] = saved
        self.assertNotIn(self.pull_value, out.getvalue() + err.getvalue(), "the token was printed")
        for host, command, _, _, _ in fake.calls:
            self.assertNotIn(self.pull_value, command, "the token was on a command line")
        return rc, out.getvalue(), err.getvalue(), fake.calls

    def images_out(self):
        return f"img:1\n{self.pins['collector']}\n{self.pins['oauth2-proxy']}\nimg:2\n"

    def ok_answers(self, how):
        first = {"add": [(" images", (0, self.images_out(), "[INFO] pulled\n"))],
                 "only": [(" verify", (0, VERIFY_OUT, ""))],
                 "deploy": [(" images", (0, self.images_out(), "")),
                            (" verify", (0, VERIFY_OUT, ""))]}[how]
        return {**dict(first), " image-id collector": (0, CID + "\n", ""),
                " image-id oauth2-proxy": (0, PID + "\n", ""), " holder-image ": (0, "", "")}

    def one_error(self, err, step):
        errors = [ln for ln in err.splitlines() if ln.startswith("[ERROR]")]
        self.assertEqual(len(errors), 1, err)
        self.assertTrue(errors[0].startswith(f"[ERROR] {step}"), errors[0])
        return errors[0]

    # ---- constants and the pins
    def test_spiffe_ids_are_d05s(self):
        roles = json.loads((REPO / "d05/apps/workload-identity/hostid/spiffe-roles.json").read_text())
        for service in ("collector", "oauth2-proxy"):
            with self.subTest(service=service):
                mine = [h for h in roles["holders"]
                        if (h["host"], h["stack"], h["service"]) == ("d06", "living-ops", service)]
                self.assertEqual(len(mine), 1)
                self.assertEqual(lh.HOLDERS[service]["spiffe_id"], mine[0]["spiffe_id"])
        self.assertEqual((lh.HOST, lh.APP, lh.SERVICES, lh.HOLDER_HOST, lh.HOLDER_APP),
                         ("d06", "living-ops", ("collector", "oauth2-proxy"), "d05", "workload-identity"))
        self.assertEqual((lh.HOLDERS["collector"]["spiffe_id"], lh.HOLDERS["oauth2-proxy"]["spiffe_id"]),
                         (CSID, PSID))

    def test_constants(self):
        self.assertEqual(lh.HOLDER_LOCK_WAIT, 60)
        self.assertEqual(lh.HOLDER_TIMEOUT, {"add": 285, "only": 90})
        self.assertEqual((lh.IMAGES_TIMEOUT, lh.IMAGE_ID_TIMEOUT, lh.VERIFY_TIMEOUT), (900, 60, 720))

    def test_verify_timeout_covers_every_wait(self):
        # living-ops.sh verify: the collector's, oauth2-proxy's and the web's waits, each
        # LIVING_OPS_WAIT_S (180 s), then four edge requests of up to --max-time each.
        text = (REPO / "d06/apps/living-ops/living-ops.sh").read_text()
        wait = int(re.search(r'LIVING_OPS_WAIT_S="\$\{LIVING_OPS_WAIT_S:-(\d+)\}"', text).group(1))
        req = int(re.search(r"--max-time (\d+)", text).group(1))
        self.assertEqual(len(re.findall(r'^  wait_healthy ', text, re.M)), 2)
        self.assertGreater(lh.VERIFY_TIMEOUT, 3 * wait + 4 * req + 60)

    def test_pins_are_compose_ymls_by_date_time_tag(self):
        # The form, not the values: Renovate moves the pins (asyla #2466).
        self.assertEqual(list(self.pins), ["collector", "oauth2-proxy"])
        for service, name in (("collector", "living-ops-collector"), ("oauth2-proxy", "living-ops-oauth2-proxy")):
            self.assertRegex(self.pins[service],
                             rf"^gitea\.asyla\.org/theorg/{name}:[0-9]{{14}}@sha256:[0-9a-f]{{64}}$")

    def test_unpinned_or_other_image_stops(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "compose.yml"
            good_c = "gitea.asyla.org/theorg/living-ops-collector:" + "20261222212356" + "@sha256:" + "b" * 64
            good_p = "gitea.asyla.org/theorg/living-ops-oauth2-proxy:" + "20261222212356" + "@sha256:" + "b" * 64
            for service, c_img, p_img in (
                    ("collector", "gitea.asyla.org/theorg/living-ops-collector:latest", good_p),
                    ("collector", "gitea.asyla.org/theorg/living-ops-collector:" + "a" * 40 + "@sha256:" + "b" * 64, good_p),
                    ("collector", "gitea.asyla.org/theorg/living-ops-collector:" + "20261222212356", good_p),
                    ("collector", "gitea.asyla.org/theorg/living-ops-nginx-tls:" + "20261222212356" + "@sha256:" + "b" * 64, good_p),
                    ("oauth2-proxy", good_c, "gitea.asyla.org/theorg/living-ops-oauth2-proxy:latest"),
                    ("oauth2-proxy", good_c, good_c),
                    ("oauth2-proxy", good_c, "")):
                with self.subTest(service=service, c=c_img, p=p_img):
                    p_line = f"    image: {p_img}\n" if p_img else "    container_name: x\n"
                    p.write_text(f"services:\n  collector:\n    image: {c_img}\n  oauth2-proxy:\n{p_line}")
                    with self.assertRaises(lh.Stop) as cm:
                        lh.pins(p)
                    self.assertIn(lh.pin_form(service), str(cm.exception))
                    self.assertIn(f"the {service} image", str(cm.exception))

    def test_reads_each_services_image_not_another_services(self):
        with tempfile.TemporaryDirectory() as d:
            p = Path(d) / "compose.yml"
            c = "gitea.asyla.org/theorg/living-ops-collector:" + "20261222212356" + "@sha256:" + "d" * 64
            o = "gitea.asyla.org/theorg/living-ops-oauth2-proxy:" + "20261222212356" + "@sha256:" + "f" * 64
            p.write_text("services:\n  hub-data:\n    image: gitea.asyla.org/theorg/hub-docs-seed:latest\n"
                         f"  collector:\n    image: {c}\n  oauth2-proxy:\n    # a comment\n    image: {o}\n"
                         "  web:\n    image: x\n")
            self.assertEqual(lh.pins(p), {"collector": c, "oauth2-proxy": o})

    def test_verify_ok_lines_are_living_ops_shs(self):
        text = (REPO / "d06/apps/living-ops/living-ops.sh").read_text()
        self.assertIn(f'VERIFY_OK="{C_OK}"', text)
        self.assertIn('echo "$VERIFY_OK (', text)
        self.assertIn(f'VERIFY_PROXY_OK="{P_OK}"', text)
        self.assertIn('echo "$VERIFY_PROXY_OK (', text)

    # ---- dry run
    def steps(self, out):
        return [ln.strip() for ln in out.splitlines() if re.match(r"\s+\d+\. ", ln)]

    def test_dry_run_add(self):
        rc, out, err, calls = self.run_main(["add", "--dry-run"], {}, env={})
        self.assertEqual((rc, calls), (0, []))
        steps = self.steps(out)
        self.assertEqual(len(steps), 5, out)
        self.assertIn(f"{SCRIPT} images (the pull token over SSH stdin); it must list "
                      f"{self.pins['collector']} and {self.pins['oauth2-proxy']}", steps[0])
        self.assertIn(f"{SCRIPT} image-id collector", steps[1])
        self.assertIn(f"{SCRIPT} image-id oauth2-proxy", steps[2])
        self.assertIn(f"{D05} holder-image add {CSID} <collector id>", steps[3])
        self.assertIn(f"{D05} holder-image add {PSID} <oauth2-proxy id>", steps[4])
        self.assertNotIn(" verify", out)
        self.assertIn("DRY RUN: nothing contacted", out)

    def test_dry_run_only(self):
        rc, out, err, calls = self.run_main(["only", "--dry-run"], {}, env={})
        self.assertEqual((rc, calls), (0, []))
        steps = self.steps(out)
        self.assertEqual(len(steps), 5, out)
        self.assertIn(f"{SCRIPT} verify; it must exit 0 and print {C_OK!r} and {P_OK!r}", steps[0])
        self.assertIn(f"{SCRIPT} image-id collector", steps[1])
        self.assertIn(f"{SCRIPT} image-id oauth2-proxy", steps[2])
        self.assertIn(f"holder-image only {CSID} <collector id>", steps[3])
        self.assertIn(f"holder-image only {PSID} <oauth2-proxy id>", steps[4])
        self.assertNotIn(" images", out)

    def test_dry_run_deploy(self):
        rc, out, err, calls = self.run_main(["deploy", "--dry-run"], {}, env={})
        self.assertEqual((rc, calls), (0, []))
        self.assertTrue(out.startswith("living_ops_holder.py deploy: collector and oauth2-proxy on d06\n"
                                       f"  collector: {CSID}, image {self.pins['collector']}\n"
                                       f"  oauth2-proxy: {PSID}, image {self.pins['oauth2-proxy']}\n"), out)
        steps = self.steps(out)
        self.assertEqual(len(steps), 12, out)
        self.assertIn(f"the pull token ({TOKEN_ENV}) must be set", steps[0])
        self.assertIn(f"add: d06: {SCRIPT} images", steps[1])
        self.assertIn(f"{SCRIPT} image-id collector", steps[2])
        self.assertIn(f"{SCRIPT} image-id oauth2-proxy", steps[3])
        self.assertIn(f"holder-image add {CSID} <collector id>", steps[4])
        self.assertIn(f"holder-image add {PSID} <oauth2-proxy id>", steps[5])
        self.assertIn("build_host.py d06 build --only apps --app living-ops --apply", steps[6])
        self.assertIn(f"only: d06: {SCRIPT} verify", steps[7])
        self.assertIn(f"{SCRIPT} image-id collector", steps[8])
        self.assertIn(f"{SCRIPT} image-id oauth2-proxy", steps[9])
        self.assertIn(f"holder-image only {CSID} <collector id>", steps[10])
        self.assertIn(f"holder-image only {PSID} <oauth2-proxy id>", steps[11])
        self.assertIn("DRY RUN: nothing contacted", out)

    # ---- add
    def test_add(self):
        rc, out, err, calls = self.run_main(["add"], self.ok_answers("add"))
        self.assertEqual(rc, 0, err)
        self.assertEqual([c[0] for c in calls], ["d06", "d06", "d06", "d05", "d05"])
        host, cmd, stdin, stream, timeout = calls[0]
        self.assertIn(f"{SCRIPT} images", cmd)
        self.assertIn("LIVING_OPS_REGISTRY_PULL_TOKEN", cmd)
        self.assertEqual(stdin, self.pull_value + "\n")
        self.assertEqual((stream, timeout), (False, 900))
        self.assertEqual(calls[1][1:], (f"{SCRIPT} image-id collector", None, False, 60))
        self.assertEqual(calls[2][1:], (f"{SCRIPT} image-id oauth2-proxy", None, False, 60))
        self.assertEqual(calls[3][1:], (f"{D05} holder-image add {CSID} {CID}", None, True, 285))
        self.assertEqual(calls[4][1:], (f"{D05} holder-image add {PSID} {PID}", None, True, 285))
        self.assertIn(f"[INFO] d05 accepts {CID} for the collector too", out)
        self.assertIn(f"[INFO] d05 accepts {PID} for the oauth2-proxy too", out)
        self.assertIn("`living_ops_holder.py only` once its verify passed", out)
        self.assertNotIn("[ERROR]", err)

    def test_add_without_token_contacts_nothing(self):
        rc, out, err, calls = self.run_main(["add"], self.ok_answers("add"), env={})
        self.assertEqual((rc, calls), (1, []))
        self.assertIn(TOKEN_ENV, self.one_error(err, "images"))

    def test_add_images_without_a_pin(self):
        old = "gitea.asyla.org/theorg/living-ops-collector:" + "20261222212356" + "@sha256:" + "c" * 64
        for listed, missing in (([old, "proxy"], "collector"), (["collector"], "oauth2-proxy")):
            with self.subTest(missing=missing):
                answers = self.ok_answers("add")
                lines = [{"proxy": self.pins["oauth2-proxy"], "collector": self.pins["collector"]}.get(x, x)
                         for x in listed]
                answers[" images"] = (0, "img:1\n" + "\n".join(lines) + "\n", "")
                rc, out, err, calls = self.run_main(["add"], answers)
                self.assertEqual((rc, len(calls)), (1, 1))
                line = self.one_error(err, "images")
                self.assertIn(f"does not list this repo's {missing} image", line)
                self.assertIn("not this change", line)
                self.assertIn("build_host.py d06 build --only bootstrap --apply", line)

    def test_add_images_with_the_pin_as_part_of_a_line(self):
        answers = self.ok_answers("add")
        answers[" images"] = (0, f"{self.pins['collector']}-other\n{self.pins['oauth2-proxy']}\n", "")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual((rc, len(calls)), (1, 1))

    def test_add_images_fails_redacted(self):
        answers = self.ok_answers("add")
        answers[" images"] = (1, "", f"[ERROR] login with {self.pull_value} refused\n")
        rc, out, err, calls = self.run_main(["add"], answers)   # run_main checks the token is not printed
        self.assertEqual((rc, len(calls)), (1, 1))
        self.assertIn("[ERROR] login with ... refused", err)
        self.assertIn("nothing went to d05",
                      self.one_error(err.replace("[ERROR] login with", "login with"), "images"))

    def test_no_script_on_d06_names_the_bootstrap(self):
        for marker, argv in ((" images", ["add"]), (" verify", ["only"])):
            with self.subTest(step=marker):
                answers = self.ok_answers(argv[0])
                answers[marker] = (127, "", f"bash: {SCRIPT}: No such file or directory\n")
                rc, out, err, calls = self.run_main(argv, answers)
                self.assertEqual((rc, len(calls)), (1, 1))
                line = self.one_error(err, marker.strip())
                self.assertIn("exit 127", line)
                self.assertIn("build_host.py d06 build --only bootstrap --apply", line)
                self.assertIn("nothing went to d05", line)

    def test_add_images_timeout(self):
        answers = self.ok_answers("add")
        answers[" images"] = (subprocess.TimeoutExpired, "", "")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual((rc, len(calls)), (1, 1))
        self.assertIn("no end on d06 in 900 s", self.one_error(err, "images"))

    def test_image_id_usage_answer(self):
        for service, n in (("collector", 2), ("oauth2-proxy", 3)):
            with self.subTest(service=service):
                answers = self.ok_answers("add")
                answers[f" image-id {service}"] = (1, "", "Usage: living-ops.sh [switch ...]\n  up ...\n")
                rc, out, err, calls = self.run_main(["add"], answers)
                self.assertEqual(rc, 1)
                self.assertEqual([c[0] for c in calls], ["d06"] * n)
                line = self.one_error(err, f"image-id ({lh.APP}.sh image-id {service}")
                self.assertIn("older than this change", line)
                self.assertIn("build_host.py d06 build --only bootstrap --apply", line)

    def test_image_id_bad_ids(self):
        for service in ("collector", "oauth2-proxy"):
            for bad in ("sha256:abc", "sha256:" + "B" * 64, "", CID + " extra", "img:1"):
                with self.subTest(service=service, bad=bad):
                    answers = self.ok_answers("add")
                    answers[f" image-id {service}"] = (0, bad + "\n", "")
                    rc, out, err, calls = self.run_main(["add"], answers)
                    self.assertEqual(rc, 1)
                    self.assertNotIn("d05", [c[0] for c in calls])   # both ids before d05
                    self.assertIn("bootstrap", self.one_error(err, f"image-id ({lh.APP}.sh image-id {service}"))

    def test_image_id_fails(self):
        answers = self.ok_answers("add")
        answers[" image-id oauth2-proxy"] = (1, "", "[ERROR] image-id: no image here\n")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual(rc, 1)
        self.assertNotIn("d05", [c[0] for c in calls])
        line = self.one_error(err, "image-id (living-ops.sh image-id oauth2-proxy")
        self.assertIn("no image here", line)
        self.assertIn("nothing went to d05", line)

    def test_d05_fails_on_the_first_holder(self):
        for rc5, want in ((1, "exit 1"), (2, "build_host.py d05 build --only bootstrap --apply")):
            with self.subTest(rc=rc5):
                answers = {" holder-image add " + CSID: (rc5, "", ""), **self.ok_answers("add")}
                rc, out, err, calls = self.run_main(["add"], answers)
                self.assertEqual((rc, len(calls)), (1, 4))   # oauth2-proxy's add does not run
                line = self.one_error(err, "holder-image add collector")
                self.assertIn(want, line)
                self.assertNotIn("done before it", line)
                self.assertNotIn("[INFO] d05 accepts", out)

    def test_d05_fails_on_the_second_holder_names_the_first(self):
        answers = {" holder-image add " + PSID: (1, "", ""), **self.ok_answers("add")}
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual((rc, len(calls)), (1, 5))
        line = self.one_error(err, "holder-image add oauth2-proxy")
        self.assertIn(f"done before it: d05 accepts {CID} for the collector too", line)
        self.assertIn(f"[INFO] d05 accepts {CID} for the collector too", out)
        self.assertNotIn(f"[INFO] d05 accepts {PID}", out)

    def test_d05_timeout(self):
        answers = self.ok_answers("add")
        answers[" holder-image "] = (subprocess.TimeoutExpired, "", "")
        rc, out, err, calls = self.run_main(["add"], answers)
        self.assertEqual((rc, len(calls)), (1, 4))
        self.assertIn("no end on d05 in 285 s", self.one_error(err, "holder-image add collector"))

    # ---- only
    def test_only(self):
        rc, out, err, calls = self.run_main(["only"], self.ok_answers("only"), env={})
        self.assertEqual(rc, 0, err)
        self.assertEqual(calls[0], ("d06", f"{SCRIPT} verify", None, False, 720))
        self.assertIn(VERIFY_OUT, out)   # verify's lines are shown
        self.assertEqual(calls[1][1], f"{SCRIPT} image-id collector")
        self.assertEqual(calls[2][1], f"{SCRIPT} image-id oauth2-proxy")
        self.assertEqual(calls[3][1:], (f"{D05} holder-image only {CSID} {CID}", None, True, 90))
        self.assertEqual(calls[4][1:], (f"{D05} holder-image only {PSID} {PID}", None, True, 90))
        self.assertEqual(len(calls), 5)
        self.assertIn(f"[INFO] d05 accepts only {CID} for the collector", out)
        self.assertIn(f"[INFO] d05 accepts only {PID} for the oauth2-proxy", out)

    def test_only_sends_no_token(self):
        rc, out, err, calls = self.run_main(["only"], self.ok_answers("only"))
        self.assertEqual(rc, 0, err)
        self.assertTrue(all(c[2] is None for c in calls))
        self.assertFalse(any("images" in c[1] for c in calls))

    def test_only_verify_fails(self):
        answers = self.ok_answers("only")
        answers[" verify"] = (1, VERIFY_OUT, "[ERROR] https://living-ops.asyla.org/data.json without a session "
                                             "answered status '200' (want 401)\n")
        rc, out, err, calls = self.run_main(["only"], answers)
        self.assertEqual((rc, len(calls)), (1, 1))   # both OK lines, but exit 1: nothing to d05
        line = self.one_error(err.replace("[ERROR] https", "https"), "verify")
        self.assertIn("nothing went to d05", line)
        self.assertIn("'200' (want 401)", err)

    def test_only_verify_timeout(self):
        answers = self.ok_answers("only")
        answers[" verify"] = (subprocess.TimeoutExpired, "", "")
        rc, out, err, calls = self.run_main(["only"], answers)
        self.assertEqual((rc, len(calls)), (1, 1))
        self.assertIn("no end on d06 in 720 s", self.one_error(err, "verify"))

    def test_only_d05_fails(self):
        for sid, service, n in ((CSID, "collector", 4), (PSID, "oauth2-proxy", 5)):
            with self.subTest(service=service):
                answers = {" holder-image only " + sid: (1, "", ""), **self.ok_answers("only")}
                rc, out, err, calls = self.run_main(["only"], answers)
                self.assertEqual((rc, len(calls)), (1, n))
                line = self.one_error(err, f"holder-image only {service}")
                if service == "oauth2-proxy":
                    self.assertIn(f"done before it: d05 accepts only {CID} for the collector", line)

    def test_only_verify_exit_0_without_both_ok_lines(self):
        for out_text, err_text, missing in (
                ("[INFO] web healthy, publishing 443/tcp -> 10.0.0.65:3042 only\n", "", (C_OK, P_OK)),
                (f"{OK_LINE}\n", "", (P_OK,)),
                (f"{PROXY_OK_LINE}\n", "", (C_OK,)),
                (f"  {OK_LINE}\n{PROXY_OK_LINE}\n", "", (C_OK,)),
                (f"x {PROXY_OK_LINE}\n{OK_LINE}\n", "", (P_OK,)),
                ("", f"{OK_LINE}\n{PROXY_OK_LINE}\n", (C_OK, P_OK))):
            with self.subTest(out=out_text, err=err_text):
                answers = self.ok_answers("only")
                answers[" verify"] = (0, out_text, err_text)
                rc, out, err, calls = self.run_main(["only"], answers, env={})
                self.assertEqual(rc, 1)
                self.assertEqual([c[0] for c in calls], ["d06"])   # no image-id, nothing to d05
                line = self.one_error(err, "verify")
                self.assertIn("nothing went to d05", line)
                for ok_line in (C_OK, P_OK):
                    (self.assertIn if ok_line in missing else self.assertNotIn)(repr(ok_line), line)
                self.assertIn(out_text, out)
                self.assertIn(err_text, err)   # verify's lines are shown

    # ---- deploy
    def test_deploy(self):
        rc, out, err, calls = self.run_main(["deploy"], self.ok_answers("deploy"))
        self.assertEqual(rc, 0, err)
        self.assertEqual([c[0] for c in calls],
                         ["d06", "d06", "d06", "d05", "d05", "here", "d06", "d06", "d06", "d05", "d05"])
        self.assertIn(" images", calls[0][1])
        self.assertIn(" image-id collector", calls[1][1])
        self.assertIn(" image-id oauth2-proxy", calls[2][1])
        self.assertIn(f"holder-image add {CSID} {CID}", calls[3][1])   # both adds before the build
        self.assertIn(f"holder-image add {PSID} {PID}", calls[4][1])
        self.assertEqual(calls[5][1], f"{sys.executable} {REPO / 'scripts/build_host.py'} d06 build --only apps "
                                      "--app living-ops --apply")
        self.assertEqual(calls[5][4][TOKEN_ENV], self.pull_value)
        self.assertIn(" verify", calls[6][1])            # only's verify first
        self.assertIn(" image-id collector", calls[7][1])
        self.assertIn(" image-id oauth2-proxy", calls[8][1])
        self.assertIn(f"holder-image only {CSID} {CID}", calls[9][1])
        self.assertIn(f"holder-image only {PSID} {PID}", calls[10][1])
        self.assertIn(f"[INFO] d05 accepts {CID} for the collector too", out)
        self.assertIn(f"[INFO] d05 accepts only {PID} for the oauth2-proxy", out)

    def test_deploy_needs_only_the_token(self):
        spec = bh.load_spec("d06")
        a = lh.app_of(spec)
        self.assertEqual((a.get("start_env"), a.get("start_env_optional")), (None, None))
        with mock.patch.dict(os.environ, self.env):
            names = [n for n, _ in bh.app_env(spec, a, start=True)]
        self.assertEqual(names, ["LIVING_OPS_REGISTRY_PULL_TOKEN"])

    def test_deploy_without_token_contacts_nothing(self):
        rc, out, err, calls = self.run_main(["deploy"], self.ok_answers("deploy"), env={})
        self.assertEqual((rc, calls), (1, []))
        self.assertIn(TOKEN_ENV, self.one_error(err, "start values"))

    def test_deploy_add_fails_builds_nothing(self):
        answers = {" holder-image add " + PSID: (1, "", ""), **self.ok_answers("deploy")}
        rc, out, err, calls = self.run_main(["deploy"], answers)
        self.assertEqual(rc, 1)
        self.assertEqual([c[0] for c in calls], ["d06", "d06", "d06", "d05", "d05"])
        self.one_error(err, "holder-image add oauth2-proxy")

    def test_deploy_build_fails_no_only(self):
        rc, out, err, calls = self.run_main(["deploy"], self.ok_answers("deploy"), build_rc=3)
        self.assertEqual(rc, 1)
        self.assertEqual([c[0] for c in calls], ["d06", "d06", "d06", "d05", "d05", "here"])
        line = self.one_error(err, "deploy")
        self.assertIn("exit 3", line)
        self.assertIn("only did not run", line)
        self.assertIn("d05 accepts both images for collector and oauth2-proxy", line)
        self.assertIn("`living_ops_holder.py only`", line)

    def test_deploy_verify_without_an_ok_line_stops_before_only(self):
        answers = self.ok_answers("deploy")
        answers[" verify"] = (0, f"{OK_LINE}\n", "")
        rc, out, err, calls = self.run_main(["deploy"], answers)
        self.assertEqual(rc, 1)
        self.assertEqual([c[0] for c in calls], ["d06", "d06", "d06", "d05", "d05", "here", "d06"])
        self.assertIn("nothing went to d05", self.one_error(err, "verify"))


if __name__ == "__main__":
    unittest.main()
