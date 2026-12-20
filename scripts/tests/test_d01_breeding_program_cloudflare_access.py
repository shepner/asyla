#!/usr/bin/env python3
"""Offline test of d01/apps/breeding-program/cloudflare-access.py (asyla #2407; stdlib unittest).

    python3 scripts/tests/test_d01_breeding_program_cloudflare_access.py </dev/null

The Cloudflare API key comes from $D01_CF_API_TOKEN only (run on the workstation under the credentials
capability); no file on d01 is read and no tunnel token is decoded. The tunnel is $TUNNEL_ID or the one
tunnel named d01. Every HTTP call is stubbed; nothing reaches the network.
"""
from __future__ import annotations

import contextlib
import importlib.util
import io
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

SCRIPT = Path(__file__).resolve().parents[2] / "d01" / "apps" / "breeding-program" / "cloudflare-access.py"
_spec = importlib.util.spec_from_file_location("cloudflare_access", SCRIPT)
ca = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(ca)
ca.urllib.request.urlopen = lambda *a, **kw: (_ for _ in ()).throw(AssertionError("network"))

VAR = "D01_CF_API_TOKEN"
STAND_IN = "-".join(["dummy", "api", "value"])   # plainly fake, built from parts
TID = "00000000-0000-4000-8000-000000000001"
TID2 = "00000000-0000-4000-8000-000000000002"


class StubCF:
    """CF with req() answering from a table of path -> result; records each call."""

    def __init__(self, routes: dict[str, object]):
        self.routes, self.calls = routes, []

    def req(self, method: str, path: str, body: dict | None = None) -> dict:
        self.calls.append((method, path))
        for prefix, result in self.routes.items():
            if path.startswith(prefix):
                return {"success": True, "result": result}
        raise AssertionError(f"unexpected call {method} {path}")


def tunnels(*rows) -> StubCF:
    return StubCF({f"/accounts/{ca.ACCOUNT_ID}/cfd_tunnel?": list(rows)})


class ApiKey(unittest.TestCase):
    def refused(self, environ: dict) -> str:
        with self.assertRaises(SystemExit) as cm:
            ca.api_token(environ)
        return str(cm.exception.code)

    def test_missing_refuses_naming_the_exec_command(self):
        msg = self.refused({})
        self.assertIn(f"${VAR} is not in the environment", msg)
        self.assertIn(f"credentials.py exec {VAR} -- python3 projects/asyla-hosts/d01/apps/breeding-program/"
                      f"cloudflare-access.py", msg)

    def test_empty_refuses(self):
        self.assertIn("not in the environment", self.refused({VAR: ""}))

    def test_whitespace_refuses_without_echoing_it(self):
        for bad in (" ", f"{STAND_IN} x", f"{STAND_IN}\n", f"\t{STAND_IN}"):
            msg = self.refused({VAR: bad})
            self.assertIn("malformed (whitespace)", msg)
            self.assertNotIn(STAND_IN, msg)

    def test_set_is_returned(self):
        self.assertEqual(ca.api_token({VAR: STAND_IN}), STAND_IN)

    def test_main_refuses_before_any_call_without_the_key(self):
        cf = mock.Mock(side_effect=AssertionError("CF built"))
        err = io.StringIO()
        with mock.patch.dict(os.environ, {}, clear=True), mock.patch.object(ca, "CF", cf), \
                mock.patch.object(sys, "argv", ["cloudflare-access.py", "--status"]), \
                contextlib.redirect_stderr(err), self.assertRaises(SystemExit) as cm:
            ca.main()
        self.assertIn("not in the environment", str(cm.exception.code))
        cf.assert_not_called()


class TunnelLookup(unittest.TestCase):
    def test_picks_the_one_d01_tunnel(self):
        cf = tunnels({"id": TID, "name": "d01"})
        self.assertEqual(ca.tunnel_id(cf, ca.ACCOUNT_ID, {}), TID)
        method, path = cf.calls[0]
        self.assertEqual(method, "GET")
        self.assertEqual(path, f"/accounts/{ca.ACCOUNT_ID}/cfd_tunnel?name=d01&is_deleted=false")

    def test_ignores_other_names_and_deleted_rows(self):
        cf = tunnels({"id": TID2, "name": "d01-old"}, {"id": TID2, "name": "d01", "deleted_at": "2026-01-01"},
                     {"id": TID, "name": "d01"})
        self.assertEqual(ca.tunnel_id(cf, ca.ACCOUNT_ID, {}), TID)

    def test_refuses_on_no_match(self):
        with self.assertRaises(SystemExit) as cm:
            ca.tunnel_id(tunnels(), ca.ACCOUNT_ID, {})
        self.assertIn("0 live tunnels named 'd01'", str(cm.exception.code))

    def test_refuses_on_two_matches(self):
        with self.assertRaises(SystemExit) as cm:
            ca.tunnel_id(tunnels({"id": TID, "name": "d01"}, {"id": TID2, "name": "d01"}), ca.ACCOUNT_ID, {})
        self.assertIn("2 live tunnels named 'd01'", str(cm.exception.code))

    def test_tunnel_id_from_the_environment_skips_the_lookup(self):
        cf = tunnels()
        self.assertEqual(ca.tunnel_id(cf, ca.ACCOUNT_ID, {"TUNNEL_ID": TID}), TID)
        self.assertEqual(cf.calls, [])

    def test_tunnel_id_not_a_uuid_refuses(self):
        with self.assertRaises(SystemExit):
            ca.tunnel_id(tunnels(), ca.ACCOUNT_ID, {"TUNNEL_ID": "not-a-uuid"})


class StatusEndToEnd(unittest.TestCase):
    def test_status_uses_the_constants_and_the_looked_up_tunnel(self):
        cf = StubCF({
            f"/accounts/{ca.ACCOUNT_ID}/cfd_tunnel?": [{"id": TID, "name": "d01"}],
            f"/accounts/{ca.ACCOUNT_ID}/access/apps": [],
            f"/accounts/{ca.ACCOUNT_ID}/cfd_tunnel/{TID}/configurations":
                {"config": {"ingress": [{"hostname": ca.HOSTNAME, "service": ca.SERVICE}, {"service": "x"}]}},
            f"/zones/{ca.ZONE_ID}/dns_records": [{"type": "CNAME", "proxied": True}],
        })
        out = io.StringIO()
        with mock.patch.dict(os.environ, {VAR: STAND_IN}, clear=True), \
                mock.patch.object(ca, "CF", lambda key: cf if key == STAND_IN else None), \
                mock.patch.object(sys, "argv", ["cloudflare-access.py", "--status"]), \
                contextlib.redirect_stdout(out):
            ca.main()
        self.assertIn(f"tunnel ingress has {ca.HOSTNAME}: True", out.getvalue())
        self.assertNotIn(STAND_IN, out.getvalue())
        self.assertEqual(cf.calls[0], ("GET", f"/accounts/{ca.ACCOUNT_ID}/cfd_tunnel?name=d01&is_deleted=false"))


class Source(unittest.TestCase):
    text = SCRIPT.read_text()

    def test_no_env_file_and_no_tunnel_token(self):
        for gone in ("/mnt/docker/cloudflared", "cloudflared/.env", "CF_ENV_FILE", "TUNNEL_TOKEN", "load_env",
                     "base64", "CLOUDFLARE_API_TOKEN"):
            self.assertNotIn(gone, self.text, gone)

    def test_ids_are_constants(self):
        self.assertRegex(ca.ACCOUNT_ID, r"^[0-9a-f]{32}$")
        self.assertRegex(ca.ZONE_ID, r"^[0-9a-f]{32}$")

    def test_readme_runs_it_from_the_workstation(self):
        readme = (SCRIPT.parent / "README.md").read_text()
        self.assertNotIn("python3 ~/scripts/d01/apps/breeding-program/cloudflare-access.py", readme)
        self.assertIn(f"credentials.py exec {VAR} --", readme)


if __name__ == "__main__":
    unittest.main()
