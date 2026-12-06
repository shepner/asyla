#!/usr/bin/env python3
"""Offline test of d05/apps/identity-platform/reboot_proof.py (theOrg #1716, plan step 5): the plan, the
refusals before the reboot (a changed boot id, a reboot d05 refuses), the wait for a NEW boot id, the health poll with its restarts, the
timeouts, the exit codes, and that nothing of a value comes out. No SSH and no network: build_host.ssh
is a stand-in d05 (FakeD05) that answers each of the script's commands and records each call; the
build_host.py verify run and the HTTP read are stand-ins; the clock is a stand-in that sleep moves.

    python3 -m unittest scripts/tests/test_d05_reboot_proof.py
"""
from __future__ import annotations

import contextlib
import io
import secrets
import subprocess
import sys
import unittest
from pathlib import Path
from unittest import mock

REPO = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(REPO / "d05/apps/identity-platform"))
import reboot_proof as rp  # noqa: E402

bh, kh, tpm = rp.build_host, rp.kh, rp.add_vm_tpm
OLD = "11111111-2222-3333-4444-555555555555"
NEW = "66666666-7777-8888-9999-aaaaaaaaaaaa"
IDP_VERIFY = "~/scripts/d05/apps/identity-platform/identity-platform.sh verify"
STATE = ("container\tidentity-platform-keycloak-1\trunning\tUp 3 minutes (healthy)\n"
         "unit\tdocker.service\nport\t0.0.0.0:443\nend\n")


def _no_contact(*a, **kw):
    raise AssertionError(f"the test reached out: {a[:1]}")


class FakeD05:
    """build_host.ssh's stand-in for d05. Before the reboot every check passes; after it, BOOTS answers
    the boot id polls in turn (None: no answer) and HEALTH gives keycloak's (status, health,
    RestartCount) per poll in turn, its last one repeated. ANSWERS overrides a command's answer."""

    def __init__(self, boots=(None, NEW), health=(("running", "healthy", 0),), answers=None,
                 busy="", env_names="KC_DB_USERNAME\nOPENBAO_ADDR\nKEYCLOAK_SECRETSPEC_PROFILE\n"):
        self.rebooted, self.boots, self.health = False, list(boots), list(health)
        self.answers, self.busy, self.env_names = dict(answers or {}), busy, env_names
        self.calls, self.uptime = [], 20.0

    def answer(self, command, stdin):
        if command == rp.REBOOT:
            self.rebooted = True
        if command in self.answers:
            return self.answers[command]
        if command == rp.REBOOT:
            return 255, "", ""
        if command == rp.BOOT_CMD:
            if not self.rebooted:
                return 0, OLD + "\n", ""
            b = self.boots.pop(0) if len(self.boots) > 1 else self.boots[0]
            return (255, "", "") if b is None else (0, b + "\n", "")
        if command == rp.REPORT_CMD:
            return 0, f"{OLD}\nno\n4\n", ""
        if command == rp.STATES_CMD:
            k = self.health.pop(0) if self.rebooted and len(self.health) > 1 else self.health[0]
            if not self.rebooted:
                k = ("running", "healthy", 0)
            self.uptime += rp.POLL
            rows = [f"/identity-platform-keycloak-db-1 running healthy 0",
                    f"/identity-platform-openldap-1 running healthy 0",
                    f"/{rp.KEYCLOAK} {k[0]} {k[1]} {k[2]}"]
            return 0, f"{self.uptime}\n" + "\n".join(rows) + "\n", ""
        if command == rp.TREE_CMD:
            return 0, ("PID PPID COMMAND\n100 90 docker-init\n101 100 secretspec\n102 101 java\n"), ""
        if command == rp.ENV_NAMES_CMD:
            return 0, self.env_names, ""
        if command == rp.IMAGE_CMD:
            return 0, kh.pin_digest(kh.keycloak_image()) + "\n", ""
        if command == rp.JWT_COUNT_CMD:
            return 0, "0\n", ""
        if command == IDP_VERIFY:
            return 0, kh.VERIFY_OK + "\n", ""
        if command in (rp.WI_VERIFY_CMD, rp.AGENT_VERIFY_CMD):
            return 0, "[INFO] fine\n", ""
        if command == "bash -s" and stdin == tpm.BUSY_SH:
            return 0, self.busy + "end\n", ""
        if command == "bash -s" and stdin == tpm.STATE_SH:
            return 0, STATE, ""
        raise AssertionError(f"unexpected ssh: {command[:80]}")

    def __call__(self, host, command, stdin=None, timeout=1800, check=True, stream=False):
        assert host == "d05", host
        self.calls.append(command)
        a = self.answer(command, stdin)
        if isinstance(a, type) and issubclass(a, BaseException):
            raise a(command, timeout)
        rc, out, err = a
        if check and rc != 0:
            raise bh.Fail(f"exit {rc} on {host}")
        return subprocess.CompletedProcess([host, command], rc, out, err)


class RebootProofTest(unittest.TestCase):
    def setUp(self):
        self.real_ssh = bh.ssh
        self.marker = "marker" + secrets.token_hex(8)   # an answer's value part: never printed
        # no process and no HTTP from the script (and build_host, keycloak_holder, add_vm_tpm, which share
        # its subprocess module), for this test only: undone after it
        self.patch(rp.subprocess, "run", _no_contact)
        self.patch(rp.urllib.request, "urlopen", _no_contact)

    def patch(self, target, name, value):
        p = mock.patch.object(target, name, value)
        p.start()
        self.addCleanup(p.stop)

    def tearDown(self):
        bh.ssh = self.real_ssh

    def run_main(self, argv, d05=None, build_rc=0, http=(200, "")):
        d05 = d05 or FakeD05()
        bh.ssh = d05
        clock = [0.0]
        builds = []

        def build(cmd, **kw):
            builds.append(cmd)
            return subprocess.CompletedProcess(cmd, build_rc)

        out, err = io.StringIO(), io.StringIO()
        with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err), \
                mock.patch.object(rp.subprocess, "run", build), \
                mock.patch.object(rp, "http_status", lambda url: http), \
                mock.patch.object(rp.time, "monotonic", lambda: clock[0]), \
                mock.patch.object(rp.time, "sleep", lambda s: clock.__setitem__(0, clock[0] + s)):
            rc = rp.main(argv)
        text = out.getvalue() + err.getvalue()
        self.assertNotIn(self.marker, text, "an answer's value part was printed")
        return rc, out.getvalue(), err.getvalue(), d05.calls, builds, clock[0]

    # ---- the plan and the commands
    def test_dry_run_contacts_nothing(self):
        for argv in ([], ["--dry-run"]):
            with self.subTest(argv=argv):
                rc, out, err, calls, builds, _ = self.run_main(argv)
                self.assertEqual((rc, calls, builds), (0, [], []))
                self.assertIn("DRY RUN: nothing contacted", out)
                self.assertIn(rp.REBOOT, out)
                self.assertIn("NEW boot id", out)

    def test_apply_and_dry_run_exclude_each_other(self):
        with contextlib.redirect_stderr(io.StringIO()), self.assertRaises(SystemExit) as e:
            rp.main(["--apply", "--dry-run"])
        self.assertEqual(e.exception.code, 2)

    def test_reboot_is_a_guest_reboot(self):
        self.assertEqual(rp.REBOOT, "sudo systemctl reboot")
        self.assertNotIn("qm ", rp.REBOOT)

    def test_commands_print_no_value(self):
        self.assertIn('index (split . "=") 0', rp.ENV_NAMES_CMD)
        self.assertIn("grep -cE", rp.JWT_COUNT_CMD)   # a count, never a log line
        self.assertIn("{{.Image}}", rp.IMAGE_CMD)
        self.assertEqual(rp.DISCOVERY, "https://id.asyla.org/realms/theorg/.well-known/openid-configuration")

    # ---- the whole proof
    def test_apply_pass(self):
        d05 = FakeD05(boots=(None, OLD, None, NEW),
                      health=(("missing", "-", -1), ("restarting", "starting", 1), ("running", "unhealthy", 2),
                              ("running", "healthy", 2)))
        rc, out, err, calls, builds, _ = self.run_main(["--apply"], d05)
        self.assertEqual(rc, 0, out + err)
        self.assertIn("PASS: d05 came back", out)
        self.assertEqual(calls.count(rp.REBOOT), 1)
        r = calls.index(rp.REBOOT)
        self.assertIn(IDP_VERIFY, calls[:r])
        self.assertIn(IDP_VERIFY, calls[r:])
        self.assertEqual(len(builds), 2)                # build_host.py d05 verify, before and after
        self.assertEqual(builds[0][-2:], ["d05", "verify"])
        self.assertIn(f"boot id after: {NEW}", out)
        self.assertIn("keycloak RestartCount: 2", out)
        self.assertIn("keycloak missing/-", out)
        self.assertIn("keycloak restarting/starting", out)
        self.assertIn("keycloak running/unhealthy", out)
        self.assertIn("4 update(s) pending", out)
        self.assertIn("report only", out)
        self.assertRegex(out, r"keycloak first seen healthy \d+ s after the kernel started")

    def test_old_boot_id_is_not_back(self):
        d05 = FakeD05(boots=(OLD,))
        rc, out, err, calls, builds, clock = self.run_main(["--apply", "--boot-wait", "60"], d05)
        self.assertEqual(rc, 1)
        self.assertIn("no new boot id", out)
        self.assertGreaterEqual(clock, 60)
        r = calls.index(rp.REBOOT)
        self.assertEqual(set(calls[r + 1:]), {rp.BOOT_CMD}, "nothing after the reboot but boot id polls")
        self.assertEqual(len(builds), 1)

    def test_no_answer_is_a_bounded_wait(self):
        d05 = FakeD05(boots=(None,))
        rc, out, err, calls, _, clock = self.run_main(["--apply", "--boot-wait", "120"], d05)
        self.assertEqual(rc, 1)
        self.assertIn("no new boot id in 120 s", out)
        self.assertLess(clock, 120 + 2 * rp.POLL)

    def test_ssh_timeout_while_down_is_waited_out(self):
        d05 = FakeD05(boots=(None, NEW))
        d05.answers[rp.REBOOT] = subprocess.TimeoutExpired
        rc, out, err, *_ = self.run_main(["--apply"], d05)
        self.assertEqual(rc, 0, out + err)
        self.assertIn("ended without an answer", out)

    def test_reboot_refused_by_d05_fails_at_once(self):
        for rc_ssh in (1, 126):
            with self.subTest(rc_ssh=rc_ssh):
                d05 = FakeD05(answers={rp.REBOOT: (rc_ssh, "", "sudo: not allowed\n")})
                rc, out, err, calls, builds, clock = self.run_main(["--apply"], d05)
                self.assertEqual(rc, 3, out + err)
                self.assertIn(f"reboot refused by d05 (exit {rc_ssh}); d05 was not rebooted", err)
                self.assertEqual(calls[-1], rp.REBOOT, "no boot id poll after a refused reboot")
                self.assertEqual(clock, 0, "no wait for a boot")
                self.assertEqual(len(builds), 1)

    def test_reboot_ssh_exit_0_is_not_judged(self):
        d05 = FakeD05(answers={rp.REBOOT: (0, "", "")})
        rc, out, err, *_ = self.run_main(["--apply"], d05)
        self.assertEqual(rc, 0, out + err)
        self.assertIn("ssh exit 0", out)

    def test_boot_id_changed_before_the_reboot_refuses(self):
        for now in (NEW, None):
            with self.subTest(now=now):
                d05 = FakeD05()
                real = d05.answer

                def changed(command, stdin, now=now):
                    if command == rp.BOOT_CMD and not d05.rebooted:
                        return (255, "", "") if now is None else (0, now + "\n", "")
                    return real(command, stdin)

                d05.answer = changed
                rc, out, err, calls, _, _ = self.run_main(["--apply"], d05)
                self.assertEqual(rc, 3, out + err)
                self.assertNotIn(rp.REBOOT, calls)
                self.assertIn(f"boot id now {now or 'not read'}, at the report {OLD}", err)
                self.assertIn("Nothing was rebooted", err)

    def test_boot_id_read_again_just_before_the_reboot(self):
        rc, out, err, calls, *_ = self.run_main(["--apply"])
        self.assertEqual(rc, 0, out + err)
        r = calls.index(rp.REBOOT)
        self.assertEqual(calls[r - 1], rp.BOOT_CMD)

    def test_busy_check_that_does_not_finish_refuses(self):
        for name, answer in (("timeout", subprocess.TimeoutExpired), ("no end", (0, "", ""))):
            with self.subTest(name=name):
                d05 = FakeD05()
                real = d05.answer

                def stuck(command, stdin, answer=answer):
                    if command == "bash -s" and stdin == tpm.BUSY_SH:
                        return answer
                    return real(command, stdin)

                d05.answer = stuck
                rc, out, err, calls, _, _ = self.run_main(["--apply"], d05)
                self.assertEqual(rc, 3, out + err)
                self.assertIn("d05 is busy: the busy check did not finish", err)
                self.assertNotIn(rp.REBOOT, calls)

    def test_boot_id_timeouts_after_the_reboot_fail_bounded(self):
        d05 = FakeD05()
        real = d05.answer

        def hangs(command, stdin):
            if command == rp.BOOT_CMD and d05.rebooted:
                return subprocess.TimeoutExpired
            return real(command, stdin)

        d05.answer = hangs
        rc, out, err, calls, _, clock = self.run_main(["--apply", "--boot-wait", "90"], d05)
        self.assertEqual(rc, 1, out + err)
        self.assertIn("no new boot id in", out)
        self.assertGreaterEqual(clock, 90)
        self.assertLess(clock, 90 + 2 * rp.POLL)
        r = calls.index(rp.REBOOT)
        self.assertEqual(set(calls[r + 1:]), {rp.BOOT_CMD})

    def test_never_healthy_fails_with_the_rollback(self):
        d05 = FakeD05(health=(("restarting", "starting", 7),))
        rc, out, err, calls, builds, clock = self.run_main(["--apply", "--health-wait", "100"], d05)
        self.assertEqual(rc, 1)
        self.assertIn("not all healthy in 100 s", out)
        self.assertIn("Rollback", out)
        self.assertIn("keycloak RestartCount: 7", out)
        r = calls.index(rp.REBOOT)
        self.assertNotIn(IDP_VERIFY, calls[r:], "no checks after a health timeout")
        self.assertEqual(len(builds), 1)

    def test_check_after_the_reboot_fails(self):
        d05 = FakeD05()
        real = d05.answer

        def after_bad(command, stdin):
            if d05.rebooted and command == rp.JWT_COUNT_CMD:
                return 0, "3\n", ""
            return real(command, stdin)

        d05.answer = after_bad
        rc, out, err, *_ = self.run_main(["--apply"], d05)
        self.assertEqual(rc, 1)
        self.assertIn("[FAIL] 0 JWT-shaped strings in keycloak's logs: 3", out)
        self.assertIn("[FAIL] after the reboot: 0 JWT-shaped strings", out)
        self.assertTrue(out.rstrip().endswith("FAIL"))

    def test_state_differs_after(self):
        d05 = FakeD05()
        real = d05.answer

        def after(command, stdin):
            if d05.rebooted and command == "bash -s" and stdin == tpm.STATE_SH:
                return 0, "unit\tdocker.service\nport\t0.0.0.0:443\nend\n", ""
            return real(command, stdin)

        d05.answer = after
        rc, out, err, _, _, clock = self.run_main(["--apply"], d05)
        self.assertEqual(rc, 1)
        self.assertIn("state: container identity-platform-keycloak-1", out)
        self.assertGreaterEqual(clock, rp.STATE_WAIT)

    # ---- refusals before the reboot
    def test_refused_when_a_check_fails_before(self):
        cases = {
            "unhealthy": {rp.STATES_CMD: (0, "5.0\n/identity-platform-keycloak-db-1 running healthy 0\n"
                                             "/identity-platform-openldap-1 running healthy 0\n"
                                             f"/{rp.KEYCLOAK} restarting starting 4\n", "")},
            "tree": {rp.TREE_CMD: (0, "PID PPID COMMAND\n100 90 docker-init\n102 100 java\n", "")},
            "image": {rp.IMAGE_CMD: (0, "sha256:" + "0" * 64 + "\n", "")},
            "jwt": {rp.JWT_COUNT_CMD: (0, "1\n", "")},
            "verify": {IDP_VERIFY: (0, "[INFO] keycloak-db healthy\n", "")},
            "wi": {rp.WI_VERIFY_CMD: (1, "", "[ERROR] x\n")},
            "agent": {rp.AGENT_VERIFY_CMD: (1, "", "")},
            "ssh": {rp.TREE_CMD: subprocess.TimeoutExpired},
        }
        for name, answers in cases.items():
            with self.subTest(name=name):
                rc, out, err, calls, _, _ = self.run_main(["--apply"], FakeD05(answers=answers))
                self.assertEqual(rc, 3, out + err)
                self.assertNotIn(rp.REBOOT, calls)
                self.assertIn("nothing was rebooted", err)
                self.assertIn("Rollback", err)

    def test_refused_when_http_or_build_verify_fails(self):
        for kw in ({"http": (502, "")}, {"http": (0, "no route")}, {"build_rc": 1}):
            with self.subTest(**kw):
                rc, out, err, calls, _, _ = self.run_main(["--apply"], **kw)
                self.assertEqual(rc, 3)
                self.assertNotIn(rp.REBOOT, calls)

    def test_env_names_with_a_token_or_the_password(self):
        for bad in ("KC_DB_PASSWORD", "OPENBAO_TOKEN", "some_token_file"):
            with self.subTest(bad=bad):
                rc, out, err, calls, _, _ = self.run_main(["--apply"], FakeD05(env_names=f"KC_DB_URL\n{bad}\n"))
                self.assertEqual(rc, 3)
                self.assertIn(f"not allowed: {bad}", out)
                self.assertNotIn(rp.REBOOT, calls)

    def test_an_env_value_is_never_printed(self):
        d05 = FakeD05(env_names=f"KC_DB_URL\nSOME_SETTING={self.marker}\n")
        rc, out, err, calls, _, _ = self.run_main(["--apply"], d05)   # run_main: the marker is not printed
        self.assertEqual(rc, 3)
        self.assertIn("not names only", out)

    # ---- the process tree (#1889): kc.sh may stand between secretspec and java
    def tree(self, rows):
        bh.ssh = FakeD05(answers={rp.TREE_CMD: (0, "PID PPID COMMAND\n" + rows, "")})
        return rp.check_tree()

    def test_tree_direct_passes(self):
        self.assertEqual(self.tree("100 90 docker-init\n101 100 secretspec\n102 101 java\n"),
                         (True, "docker-init > secretspec > java"))

    def test_tree_through_kc_sh_passes(self):
        self.assertEqual(self.tree("100 90 docker-init\n101 100 secretspec\n102 101 kc.sh\n103 102 java\n"),
                         (True, "docker-init > secretspec > kc.sh > java"))

    def test_tree_kc_sh_without_java_fails(self):
        self.assertEqual(self.tree("100 90 docker-init\n101 100 secretspec\n102 101 kc.sh\n"),
                         (False, "docker-init > secretspec > kc.sh"))

    def test_tree_other_middle_process_fails(self):
        self.assertEqual(self.tree("100 90 docker-init\n101 100 secretspec\n102 101 sh\n103 102 java\n"),
                         (False, "docker-init > secretspec"))

    def test_tree_java_under_docker_init_fails(self):
        self.assertEqual(self.tree("100 90 docker-init\n102 100 java\n"), (False, "docker-init"))

    def test_tree_label_names_both_shapes(self):
        labels = [label for label, _ in rp.checks_list({}, "")]
        self.assertIn("keycloak's process tree docker-init > secretspec > [kc.sh >] java", labels)
        self.assertIn("docker-init > secretspec > [kc.sh >] java", rp.__doc__)

    def test_refused_when_busy(self):
        d05 = FakeD05(busy="busy\thost-maintenance run not finished: x\n")
        rc, out, err, calls, _, _ = self.run_main(["--apply"], d05)
        self.assertEqual(rc, 3)
        self.assertIn("d05 is busy: host-maintenance run not finished", err)
        self.assertNotIn(rp.REBOOT, calls)

    def test_refused_without_a_boot_id(self):
        rc, out, err, calls, _, _ = self.run_main(["--apply"], FakeD05(answers={rp.REPORT_CMD: (255, "", "")}))
        self.assertEqual(rc, 3)
        self.assertEqual(calls, [rp.REPORT_CMD])

    # ---- --checks
    def test_checks_only_never_reboots(self):
        rc, out, err, calls, builds, _ = self.run_main(["--checks"])
        self.assertEqual(rc, 0, out + err)
        self.assertNotIn(rp.REBOOT, calls)
        self.assertNotIn("bash -s", calls)
        self.assertIn("PASS: every check", out)
        rc, out, err, calls, _, _ = self.run_main(["--checks"], FakeD05(answers={rp.JWT_COUNT_CMD: (0, "2\n", "")}))
        self.assertEqual(rc, 1)
        rc, out, err, calls, _, _ = self.run_main(["--checks"], FakeD05(answers={rp.REPORT_CMD: (255, "", "")}))
        self.assertEqual(rc, 1)

    # ---- the README
    def test_readme_has_the_command(self):
        text = (REPO / "d05/apps/identity-platform/README.md").read_text()
        self.assertIn("cd ~/local/asyla && python3 projects/asyla-hosts/d05/apps/identity-platform/reboot_proof.py "
                      "--apply", text)
        self.assertNotIn("There is no scripted reboot path for d05", text)


if __name__ == "__main__":
    unittest.main()
