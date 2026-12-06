#!/usr/bin/env python3
"""Offline test of d05/apps/identity-platform/README.md "Rebuild from the nas01 mirror (#1101)"
and "Rollback inside the Mini's window (M5)" (stdlib unittest; asyla #1101, #654).

    python3 scripts/tests/test_identity_platform_mirror_runbook.py

The runbook's commands must match what they drive: each app_switch.sh line's switch and VARs are
d05/host.toml's switch_env for identity-platform (credentials exec names and app_switch VARs
alike), the switches run in the order identity-platform.sh's header gives, and the build line
names build_host.py's CREDENTIALS, the app's pull token and start_env, and --confirm d05.
theOrg #1891: up refuses keycloak-db's empty data dir, so the first build stops in its apps phase;
init-db (the one switch that takes keycloak-db's value) comes next, then the same build line again.
After a keycloak reset (reset-mirror, rollback-reset) init-db comes before the apps phase alone.
"""
from __future__ import annotations

import ast
import re
import shlex
import tomllib
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[2]
README = REPO / "d05" / "apps" / "identity-platform" / "README.md"
HEADING = "## Rebuild from the nas01 mirror (#1101)"
ROLLBACK_HEADING = "## Rollback inside the Mini's window (M5)"
ORDER = ["restore-mirror", "mirror-check", "leaf-issue", "leaf-schedule-install",
         "start-openldap", "start-keycloak", "configure", "check-reset-off", "check-mail-off",
         "cutover-done"]
CD = "cd ~/local/asyla && "

with open(REPO / "d05" / "host.toml", "rb") as f:
    APP = next(a for a in tomllib.load(f)["app"] if a["name"] == "identity-platform")


def build_host_credentials() -> list[str]:
    tree = ast.parse((REPO / "scripts" / "build_host.py").read_text())
    for node in tree.body:
        if isinstance(node, ast.Assign) and any(getattr(t, "id", None) == "CREDENTIALS" for t in node.targets):
            return list(ast.literal_eval(node.value))
    raise AssertionError("no CREDENTIALS in build_host.py")


def section(heading: str = HEADING) -> str:
    text = README.read_text()
    assert text.count(heading) == 1, f"{heading!r} is not in the README exactly once"
    body = text.split(heading, 1)[1]
    m = re.search(r"^## ", body, re.M)
    return body[: m.start()] if m else body


def blocks(text: str) -> list[list[str]]:
    """The fenced blocks' non-empty lines, indentation stripped."""
    out, cur = [], None
    for line in text.splitlines():
        s = line.strip()
        if s == "```":
            if cur is None:
                cur = []
            else:
                out.append(cur)
                cur = None
        elif cur is not None and s:
            cur.append(s)
    assert cur is None, "an unclosed fence"
    return out


def parse(line: str) -> tuple[list[str], list[str]]:
    """(credentials exec names, the command after --), the leading cd removed."""
    assert line.startswith(CD), f"not the README's form ({CD!r}): {line}"
    words = shlex.split(line[len(CD):])
    if words[:3] == ["python3", "core/tools/credentials.py", "exec"]:
        i = words.index("--")
        return words[3:i], words[i + 1:]
    return [], words


def switch_of(cmd: list[str]) -> tuple[str, list[str]]:
    assert cmd[:3] == ["projects/asyla-hosts/scripts/app_switch.sh", "d05", "identity-platform"], cmd
    return cmd[3], cmd[4:]


APPS_ONLY = ["python3", "projects/asyla-hosts/scripts/build_host.py", "d05", "build",
             "--apply", "--only", "apps", "--app", "identity-platform"]


def assert_init_db(case: unittest.TestCase, line: str) -> None:
    """init-db with keycloak-db's value alone, as switch_env lists it (theOrg #1891)."""
    names, cmd = parse(line)
    sw, rest = switch_of(cmd)
    case.assertEqual(sw, "init-db")
    case.assertEqual(APP["switch_env"][sw], ["IDP_KEYCLOAK_DB_PASSWORD"])
    case.assertEqual((names, rest), (APP["switch_env"][sw], APP["switch_env"][sw]))


class Runbook(unittest.TestCase):
    def setUp(self):
        self.blocks = blocks(section())
        self.assertGreaterEqual(len(self.blocks), 5, "the main block, the --recreate build, the accept-age "
                                                     "block, the reset-mirror block, the proof")

    def test_order(self):
        # build (stops at up: keycloak-db's dir empty), init-db, the same build again, then ORDER.
        main = self.blocks[0]
        assert_init_db(self, main[1])
        self.assertEqual(main[2], main[0], "the build again: the first line, never --recreate")
        got = [switch_of(parse(l)[1])[0] for l in main[3:]]
        self.assertEqual(got, ORDER)
        sh = (REPO / "d05" / "apps" / "identity-platform" / "identity-platform.sh").read_text()
        self.assertRegex(sh, r"(?m)^\s+init-db\)", "the dispatcher has no init-db")
        self.assertIn("run init-db", sh, "up no longer names init-db for an empty data dir: reword the README")

    def test_switch_values_match_switch_env(self):
        reset = [l for l in self.blocks[3] if "app_switch.sh" in l]
        lines = self.blocks[0][1:2] + self.blocks[0][3:] + self.blocks[2] + reset
        for line in lines:
            names, cmd = parse(line)
            sw, rest = switch_of(cmd)
            with self.subTest(switch=sw):
                self.assertIn(sw, APP["switch_env"])
                want = APP["switch_env"][sw]
                self.assertEqual(names, want, "credentials exec names")
                self.assertEqual(rest, want, "app_switch VARs (no ARG on this path)")

    def test_accept_age_block(self):
        self.assertEqual([switch_of(parse(l)[1])[0] for l in self.blocks[2]], ["restore-mirror-accept-age"])

    def test_build_line(self):
        names, cmd = parse(self.blocks[0][0])
        self.assertEqual(cmd, ["python3", "projects/asyla-hosts/scripts/build_host.py", "d05", "build",
                               "--apply", "--confirm", "d05"])
        want = build_host_credentials() + [APP["pull_token_env"]] + APP["start_env"]
        self.assertEqual(names, want)

    def test_recreate_build_line(self):
        # phase_vm skips a VM that exists unless --recreate; this is the form for a d05 VM that does.
        self.assertEqual(len(self.blocks[1]), 1)
        names, cmd = parse(self.blocks[1][0])
        self.assertEqual(cmd, ["python3", "projects/asyla-hosts/scripts/build_host.py", "d05", "build",
                               "--apply", "--recreate", "--confirm", "d05"])
        self.assertEqual(names, parse(self.blocks[0][0])[0])
        src = (REPO / "scripts" / "build_host.py").read_text()
        self.assertIn("skipping (use --recreate)", src, "phase_vm no longer skips an existing VM: reword the README")

    def test_reset_block(self):
        # reset-mirror, then (after a keycloak reset) init-db, the apps phase alone, then
        # restore-mirror again.
        b = self.blocks[3]
        self.assertEqual(len(b), 4)
        self.assertEqual(switch_of(parse(b[0])[1])[0], "reset-mirror")
        assert_init_db(self, b[1])
        self.assertEqual(switch_of(parse(b[3])[1])[0], "restore-mirror")
        names, cmd = parse(b[2])
        self.assertEqual(cmd, APPS_ONLY)
        # env_needed for apps: the pull token and start_env (no CREDENTIALS, no --confirm: phase_vm's).
        self.assertEqual(names, [APP["pull_token_env"]] + APP["start_env"])
        sh = (REPO / "d05" / "apps" / "identity-platform" / "identity-platform.sh").read_text()
        self.assertIn("reset-mirror)", sh, "the dispatcher has no reset-mirror")

    def test_proof_line(self):
        self.assertEqual(self.blocks[-1], [
            "cd ~/local/asyla/projects/asyla-hosts && scripts/tests/test_identity_platform_mirror_restore_test01.sh"])
        self.assertTrue((REPO / "scripts/tests/test_identity_platform_mirror_restore_test01.sh").is_file())


class RollbackRunbook(unittest.TestCase):
    """README "Rollback inside the Mini's window (M5)" (asyla #654): rollback-stop alone; then
    rollback-reset, init-db (theOrg #1891), the apps phase alone and unpack-bundle, each against
    switch_env/switch_args."""

    def setUp(self):
        self.blocks = blocks(section(ROLLBACK_HEADING))
        self.assertEqual(len(self.blocks), 2, "the rollback-stop block, the rollback-reset block")

    def test_stop_block(self):
        b = self.blocks[0]
        self.assertEqual(len(b), 1)
        names, cmd = parse(b[0])
        sw, rest = switch_of(cmd)
        self.assertEqual(sw, "rollback-stop")
        self.assertEqual(APP["switch_env"][sw], [])
        self.assertEqual((names, rest), ([], []), "no value, no ARG")

    def test_reset_block(self):
        b = self.blocks[1]
        self.assertEqual(len(b), 4)
        names, cmd = parse(b[0])
        sw, rest = switch_of(cmd)
        self.assertEqual(sw, "rollback-reset")
        self.assertEqual(APP["switch_env"][sw], [])
        self.assertEqual((names, rest), ([], []), "no value, no ARG")
        self.assertNotIn(sw, APP.get("switch_args", {}))
        # init-db, then the apps phase alone, as in the reset-mirror block (the same lines).
        assert_init_db(self, b[1])
        reset = blocks(section())[3]
        self.assertEqual(b[1], reset[1])
        self.assertEqual(b[2], reset[2])
        self.assertEqual(parse(b[2])[1], APPS_ONLY)

    def test_unpack_line(self):
        line = self.blocks[1][3]
        names, cmd = parse(line)
        sw, rest = switch_of(cmd)
        self.assertEqual(sw, "unpack-bundle")
        want = APP["switch_env"][sw]
        self.assertEqual(names, want, "credentials exec names")
        self.assertEqual(rest[: len(want)], want, "app_switch VARs")
        self.assertEqual(len(rest) - len(want), len(APP["switch_args"][sw]), "one placeholder per switch_args ARG")
        cut = blocks(section("## Cutover bundle (M5 G2)"))
        self.assertIn(line, [l for b in cut for l in b], "the Cutover section's unpack-bundle line")

    def test_dispatcher(self):
        sh = (REPO / "d05" / "apps" / "identity-platform" / "identity-platform.sh").read_text()
        for sw in ("rollback-stop", "rollback-reset"):
            with self.subTest(switch=sw):
                self.assertRegex(sh, rf"(?m)^\s+{re.escape(sw)}\)", "the dispatcher has no " + sw)


if __name__ == "__main__":
    unittest.main()
