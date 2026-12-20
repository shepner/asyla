#!/usr/bin/env python3
"""Cloudflare side of breeding-program.asyla.org (run on the workstation, ws01; stdlib only).

  cloudflare-access.py --email a@x --email b@y         ensure the dedicated Access app + email policy; print AUD
  cloudflare-access.py --email ... --publish           also add the tunnel ingress rule and the DNS CNAME
  cloudflare-access.py --open                          option B: any verified email (one-time PIN); the app authorizes
  cloudflare-access.py --status                        show what exists; change nothing

Run it under the credentials capability, which puts the Cloudflare API key in $D01_CF_API_TOKEN:

  cd ~/local/asyla && python3 core/tools/credentials.py exec D01_CF_API_TOKEN -- \\
    python3 projects/asyla-hosts/d01/apps/breeding-program/cloudflare-access.py --status

The key comes only from the environment (asyla #2407: no file on d01 holds it any more; until
2026-12-20 this ran on d01 and read the cloudflared app's env file). The account and zone IDs are plain
data (ACCOUNT_ID, ZONE_ID). The tunnel ID is $TUNNEL_ID when set, else the one tunnel named "d01" in the
account (refused unless exactly one matches). Nothing secret is printed.

Unlike ../cloudflared/setup-tunnel-api.py this never replaces the tunnel's ingress list: it inserts one
rule before the catch-all. The app is its own Access application (access: false in ../cloudflared/apps.yml
keeps it out of the shared "d01 media" app). Publishing refuses unless the Access app and its allow
policy already exist, so the hostname is never reachable without sign-in.
"""

import argparse
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request

HOSTNAME = "breeding-program.asyla.org"
SERVICE = "http://breeding-program:8080"
APP_NAME = "breeding-program"
POLICY_NAME = "Allowed emails"
OPEN_POLICY_NAME = "Any verified email"
API = "https://api.cloudflare.com/client/v4"
# Plain data, not secrets (the same values as external-access's scripts).
ACCOUNT_ID = "1b76c3972bf4ac89c52a5a1f567098a1"
ZONE_ID = "3c0e099fbff25a306597d5573e2f5539"
TUNNEL_NAME = "d01"
ENV_NAME = "D01_CF_API_TOKEN"   # the Cloudflare API key, from the credentials capability
RUN_AS = ("cd ~/local/asyla && python3 core/tools/credentials.py exec D01_CF_API_TOKEN -- "
          "python3 projects/asyla-hosts/d01/apps/breeding-program/cloudflare-access.py ...")
UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")


def api_token(environ: dict | None = None) -> str:
    """$D01_CF_API_TOKEN, or exit naming how to run under the credentials capability. Never printed."""
    tok = (os.environ if environ is None else environ).get(ENV_NAME, "")
    if not tok or any(c.isspace() for c in tok):
        why = "not in the environment" if not tok else "malformed (whitespace)"
        raise SystemExit(f"[ERROR] ${ENV_NAME} is {why}: run on the workstation as\n  {RUN_AS}")
    return tok


class CF:
    def __init__(self, token: str):
        self.token = token

    def req(self, method: str, path: str, body: dict | None = None) -> dict:
        data = json.dumps(body).encode() if body is not None else None
        r = urllib.request.Request(
            API + path,
            data=data,
            method=method,
            headers={"Authorization": f"Bearer {self.token}", "Content-Type": "application/json"},
        )
        try:
            with urllib.request.urlopen(r, timeout=30) as resp:
                out = json.loads(resp.read().decode())
        except urllib.error.HTTPError as e:
            raise SystemExit(f"[ERROR] {method} {path}: HTTP {e.code} {e.read().decode()[:400]}") from None
        if not out.get("success", False):
            raise SystemExit(f"[ERROR] {method} {path}: {out.get('errors')}")
        return out


def tunnel_id(cf: CF, account: str, environ: dict | None = None) -> str:
    """$TUNNEL_ID when set, else the ID of the one live tunnel named TUNNEL_NAME (refused on 0 or 2+)."""
    given = (os.environ if environ is None else environ).get("TUNNEL_ID", "").strip()
    if given:
        if not UUID.fullmatch(given):
            raise SystemExit("[ERROR] $TUNNEL_ID is not a tunnel UUID")
        return given
    q = urllib.parse.urlencode({"name": TUNNEL_NAME, "is_deleted": "false"})
    found = [t for t in cf.req("GET", f"/accounts/{account}/cfd_tunnel?{q}")["result"]
             if t.get("name") == TUNNEL_NAME and not t.get("deleted_at")]
    if len(found) != 1:
        raise SystemExit(f"[ERROR] {len(found)} live tunnels named {TUNNEL_NAME!r} in the account (need exactly 1); "
                         f"set $TUNNEL_ID to choose one")
    return found[0]["id"]


def find_app(cf: CF, account: str) -> dict | None:
    apps = cf.req("GET", f"/accounts/{account}/access/apps")["result"]
    return next((a for a in apps if a.get("domain") == HOSTNAME or a.get("name") == APP_NAME), None)


def allow_policy(cf: CF, account: str, app_id: str) -> dict | None:
    policies = cf.req("GET", f"/accounts/{account}/access/apps/{app_id}/policies")["result"]
    return next((p for p in policies if p.get("decision") == "allow"), None)


def policy_emails(policy: dict) -> list[str]:
    return sorted(i["email"]["email"] for i in policy.get("include", []) if "email" in i)


def policy_mode(policy: dict) -> str:
    return "open (any verified email)" if any("everyone" in i for i in policy.get("include", [])) else "email list"


def ensure_access(cf: CF, account: str, emails: list[str] | None) -> dict:
    """emails=None writes the open policy (option B); a list writes the allow list."""
    idps = cf.req("GET", f"/accounts/{account}/access/identity_providers")["result"]
    otp = [i["id"] for i in idps if i.get("type") == "onetimepin"]
    if not otp:
        raise SystemExit("[ERROR] no one-time PIN identity provider in this account")
    payload = {
        "name": APP_NAME,
        "type": "self_hosted",
        "domain": HOSTNAME,
        "session_duration": "730h",  # one month (owner decision 2026-09-28)
        "allowed_idps": otp,
        "auto_redirect_to_identity": True,
        "app_launcher_visible": False,
    }
    app = find_app(cf, account)
    if app:
        app = cf.req("PUT", f"/accounts/{account}/access/apps/{app['id']}", payload)["result"]
        print(f"[INFO] Access app '{APP_NAME}' updated")
    else:
        app = cf.req("POST", f"/accounts/{account}/access/apps", payload)["result"]
        print(f"[INFO] Access app '{APP_NAME}' created")
    policy = {
        "name": POLICY_NAME if emails is not None else OPEN_POLICY_NAME,
        "decision": "allow",
        "include": [{"email": {"email": e}} for e in emails] if emails is not None else [{"everyone": {}}],
        "precedence": 1,
    }
    existing = allow_policy(cf, account, app["id"])
    if existing:
        cf.req("PUT", f"/accounts/{account}/access/apps/{app['id']}/policies/{existing['id']}", policy)
    else:
        cf.req("POST", f"/accounts/{account}/access/apps/{app['id']}/policies", policy)
    if emails is None:
        print(f"[INFO] policy '{OPEN_POLICY_NAME}': everyone who completes a one-time PIN (the app authorizes)")
    else:
        print(f"[INFO] policy '{POLICY_NAME}': {', '.join(emails)}")
    return app


def ingress_state(cf: CF, account: str, tunnel: str) -> tuple[dict, list[dict]]:
    cfg = cf.req("GET", f"/accounts/{account}/cfd_tunnel/{tunnel}/configurations")["result"].get("config") or {}
    return cfg, cfg.get("ingress") or []


def publish(cf: CF, account: str, zone: str, tunnel: str) -> None:
    app = find_app(cf, account)
    if not app or not allow_policy(cf, account, app["id"]):
        raise SystemExit("[ERROR] refusing to publish: the Access app and its allow policy must exist first")
    cfg, ingress = ingress_state(cf, account, tunnel)
    rule = {"hostname": HOSTNAME, "service": SERVICE}
    if any(r.get("hostname") == HOSTNAME for r in ingress):
        ingress = [rule if r.get("hostname") == HOSTNAME else r for r in ingress]
    else:
        catch_all = [r for r in ingress if "hostname" not in r] or [{"service": "http_status:404"}]
        ingress = [r for r in ingress if "hostname" in r] + [rule] + catch_all[-1:]
    cfg["ingress"] = ingress
    cf.req("PUT", f"/accounts/{account}/cfd_tunnel/{tunnel}/configurations", {"config": cfg})
    print(f"[INFO] tunnel ingress: {HOSTNAME} -> {SERVICE} ({len(ingress) - 1} hostnames total)")
    target = f"{tunnel}.cfargotunnel.com"
    recs = cf.req("GET", f"/zones/{zone}/dns_records?name={HOSTNAME}")["result"]
    body = {"type": "CNAME", "name": HOSTNAME, "content": target, "proxied": True}
    if recs:
        if recs[0]["type"] != "CNAME":
            raise SystemExit(f"[ERROR] {HOSTNAME} already has a {recs[0]['type']} record; resolve by hand")
        cf.req("PATCH", f"/zones/{zone}/dns_records/{recs[0]['id']}", body)
    else:
        cf.req("POST", f"/zones/{zone}/dns_records", body)
    print(f"[INFO] DNS: {HOSTNAME} CNAME -> tunnel (proxied)")


def status(cf: CF, account: str, zone: str, tunnel: str) -> None:
    app = find_app(cf, account)
    if app:
        pol = allow_policy(cf, account, app["id"])
        print(f"[INFO] Access app '{app['name']}' domain={app['domain']} aud={app['aud']}")
        print(f"[INFO] allow policy mode: {policy_mode(pol) if pol else 'NONE'}")
        print(f"[INFO] allow policy emails: {policy_emails(pol) if pol else 'NONE'}")
    else:
        print("[INFO] Access app: none")
    _, ingress = ingress_state(cf, account, tunnel)
    print(f"[INFO] tunnel ingress has {HOSTNAME}: {any(r.get('hostname') == HOSTNAME for r in ingress)}")
    recs = cf.req("GET", f"/zones/{zone}/dns_records?name={HOSTNAME}")["result"]
    print(f"[INFO] DNS records for {HOSTNAME}: {[(r['type'], r['proxied']) for r in recs]}")


def main() -> None:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--email", action="append", default=[], help="allowed email (repeat)")
    ap.add_argument("--open", action="store_true", help="option B: allow any verified email (replaces the email list)")
    ap.add_argument("--publish", action="store_true", help="add ingress rule + DNS (after Access exists)")
    ap.add_argument("--status", action="store_true")
    args = ap.parse_args()

    if not args.status:
        if args.open and args.email:
            ap.error("--open and --email are mutually exclusive")
        if not args.open and not args.email:
            ap.error("--email is required (the full allow list; it replaces the policy's list), or use --open")
    cf = CF(api_token())
    account, zone = ACCOUNT_ID, ZONE_ID

    if args.status:
        status(cf, account, zone, tunnel_id(cf, account))
        return
    app = ensure_access(cf, account, None if args.open else sorted(set(args.email)))
    print(f"CF_ACCESS_AUD={app['aud']}")
    if args.publish:
        publish(cf, account, zone, tunnel_id(cf, account))


if __name__ == "__main__":
    sys.exit(main())
