#!/usr/bin/env python3
"""Counts of an OpenBao, never values: openbao.sh fingerprint runs this (the cutover's before/after
diff; secrets-vault docs/production-cutover.md B2, B8, gap 4).

    printf '%s\\n' "$TOKEN" | fingerprint.py BASE_URL [CA_FILE SERVERNAME:PORT:ADDRESS]

The token is the first line of stdin, never an argument. Each request is curl with the token as a
header read from curl's stdin (`-H @-`), so the token is in no argv. With CA_FILE and the resolve
triple, curl trusts only that CA and reaches the name at that address (a node directly, as
openbao.sh verify does); without them, system trust (https://vault.asyla.org).

Prints on stdout, one line per item, in a stable order (so a before and an after can be diffed):
    auth_methods N
    auth PATH TYPE [LIST N]   (one per auth method; LIST N: its users, roles or certs by count,
                              for the types in AUTH_LISTS)
    secret_mounts N
    mount PATH TYPE [kvVERSION]  (one per secret mount)
    policies N               (ACL policies, by count only)
    kv PATH keys N           (one per kv mount: leaf keys, listed recursively)
Mount and auth paths and types are configuration, not secrets; no key name, no value, no policy
text, no accessor is printed. Exit 1, with one line on stderr, on any read that fails.
"""

import json
import subprocess
import sys

MAX_KEYS = 200000
# What an auth method holds besides its mount entry, listed under auth/PATH/LIST. Its entries live in
# their own storage folder (auth/<uuid>/ in the file storage, beside core, sys and logical: the test01
# rehearsal of 2026-12-20 found a copy without it keeps the method and loses its users and roles), so
# the before/after diff counts them.
AUTH_LISTS = {"userpass": "users", "approle": "role", "jwt": "role", "oidc": "role",
              "kubernetes": "role", "cert": "certs", "token": "roles"}


def main():
    args = sys.argv[1:]
    if len(args) not in (1, 3):
        sys.exit("fingerprint: usage: fingerprint.py BASE_URL [CA_FILE NAME:PORT:ADDRESS]")
    base = args[0].rstrip("/")
    tls = ["--cacert", args[1], "--resolve", args[2]] if len(args) == 3 else []
    token = sys.stdin.readline().rstrip("\r\n")
    if not token:
        sys.exit("fingerprint: no token on stdin")
    header = f"X-Vault-Token: {token}\n"

    def get(path, listing=False):
        """The JSON of GET /v1/PATH (?list=true when listing); None for a 404 on a listing."""
        url = f"{base}/v1/{path}" + ("?list=true" if listing else "")
        r = subprocess.run(
            ["curl", "-sS", "--max-time", "20", *tls, "-H", "@-", "-w", "\n%{http_code}", url],
            input=header, capture_output=True, text=True)
        body, _, code = r.stdout.rpartition("\n")
        if r.returncode != 0:
            sys.exit(f"fingerprint: no answer from {base} for {path} (curl exit {r.returncode})")
        if code == "404" and listing:
            return None
        if code != "200":
            sys.exit(f"fingerprint: HTTP {code} for {path}")
        try:
            return json.loads(body)
        except ValueError:
            sys.exit(f"fingerprint: the answer for {path} is not JSON")

    def table(d):
        # sys/auth and sys/mounts: the table is under "data" (2.x), else at the top level (older).
        t = d.get("data") if isinstance(d.get("data"), dict) else d
        return {k: v for k, v in t.items() if isinstance(v, dict) and "type" in v}

    lines = []
    auth = table(get("sys/auth"))
    lines.append(f"auth_methods {len(auth)}")
    for p in sorted(auth):
        t = auth[p]["type"]
        what = AUTH_LISTS.get(t)
        if what:
            d = get(f"auth/{p}{what}", listing=True) or {}
            lines.append(f"auth {p} {t} {what} {len((d.get('data') or {}).get('keys') or [])}")
        else:
            lines.append(f"auth {p} {t}")
    mounts = table(get("sys/mounts"))
    lines.append(f"secret_mounts {len(mounts)}")
    kv = []
    for p in sorted(mounts):
        m = mounts[p]
        ver = str((m.get("options") or {}).get("version") or "1") if m["type"] == "kv" else ""
        lines.append(f"mount {p} {m['type']}" + (f" kv{ver}" if ver else ""))
        if ver:
            kv.append((p, ver))
    pol = get("sys/policies/acl", listing=True) or {}
    lines.append(f"policies {len((pol.get('data') or {}).get('keys') or [])}")
    for p, ver in kv:
        lines.append(f"kv {p} keys {leaves(get, p + ('metadata/' if ver == '2' else ''))}")
    print("\n".join(lines))


def leaves(get, prefix):
    """Leaf keys under the list path prefix (ending in /), listed recursively, depth first."""
    n, todo = 0, [prefix]
    while todo:
        cur = todo.pop()
        d = get(cur, listing=True)
        if d is None:
            continue
        for k in (d.get("data") or {}).get("keys") or []:
            if k.endswith("/"):
                todo.append(cur + k)
            else:
                n += 1
        if n > MAX_KEYS:
            sys.exit(f"fingerprint: more than {MAX_KEYS} keys under {prefix}; stopped")
    return n


if __name__ == "__main__":
    main()
