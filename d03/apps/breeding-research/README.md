# breeding-research on d03

FastAPI dog breeding research app. Data: **`/mnt/docker/breeding-research/`** (`gcp-credentials.json`, etc.).
Source: the breeding-research repo, private on Gitea (`https://gitea.asyla.org/personal/breeding-research.git`;
the GitLab copy `asyla/breeding-research` was archived on 2026-10-11 and gets no new commits). Its CI
(`.gitea/workflows/build.yml`) pushes `gitea.asyla.org/personal/breeding-research:<sha>` and `:latest`
from main and rebuilds them weekly; d03 runs `:latest`, pulled with d03's own login to that registry,
so a rebuilt host needs no source clone.

## Run

```bash
cp .env.example .env   # then fill in BQ_* and BASIC_AUTH_*
~/scripts/d03/apps/breeding-research/breeding-research.sh up verify
```

A deploy runs `up` with the Postgres password from OpenBao (below, Postgres):

```bash
cd ~/local/asyla && python3 core/tools/credentials.py exec BREEDING_RESEARCH_PG_PASSWORD -- \
  python3 projects/asyla-hosts/scripts/build_host.py d03 build --only apps --app breeding-research --apply
```

`up` and `restart` pull the image only when it is not on the host, so the app never moves to a new
image by itself (host-maintenance's rollback re-tags the old image, then runs `up`); `update` pulls
`latest`, and `refresh` pulls it, then runs `up`. host-maintenance's weekly apps run updates it.
Pin another image by hand with `BREEDING_RESEARCH_IMAGE_OVERRIDE=<ref>` in the call's environment.

A local build instead (`BREEDING_RESEARCH_PULL_OVERRIDE=0`): the source in `.src/breeding-research`
or `BREEDING_RESEARCH_SRC` (a clone of the private repo needs a read credential on d03); the image is
`breeding-research:local`, `up` builds it when it is missing, and `refresh` pulls the source
(`git pull --ff-only`), rebuilds, then runs `up`.

## Postgres

`breeding-research-postgres` (`postgres:16.16-bookworm`, pinned by digest in `compose.yml`) is the
central breed database (personal breeding-research plan central-breed-db, phase 1): role and
database `breeding_research`, and the database `dsf` with the same owner, data in `/mnt/docker/breeding-research/pg-data`, no host port (a desktop client uses a tunnel and a
read-only login: below, Desktop client). The app
reaches it on `breeding_research_net` through `DATABASE_URL`
(`postgresql://breeding_research:<password>@breeding-research-postgres:5432/breeding_research`),
which `breeding-research.sh` builds; compose gets both values by name only.

### Password

`BREEDING_RESEARCH_PG_PASSWORD`, stored in OpenBao (asyla hub `data/components.toml`
`[credentials.stored]`) and sent by a deploy over SSH stdin (`d03/host.toml` `start_env`), never a
file; it is not in `.env`. A run without it (host-maintenance's weekly `refresh` and its rollback's
`up`) takes the running container's own `POSTGRES_PASSWORD` (as d06 communications.sh does), so
`up`, `restart`, `rebuild` and `refresh` refuse only when neither exists. It must use only
`A-Za-z0-9._~-` (no URL encoding), e.g. 48 hex characters. Postgres reads `POSTGRES_PASSWORD` only
when it initialises an empty `pg-data`, so a value that differs from the running container's is
refused. To rotate: `ALTER ROLE breeding_research PASSWORD '...'` in the container first, then store
the new value and deploy.

### The OFA page's login

The app's page `/ofa` reaches the `dsf` database through a login of its own, `breeding_research_ofa`
(`DSF_OFA_DATABASE_URL`), which reads what the page shows, adds OFA rows, and changes or deletes
nothing. The breeding-research repo's `scripts/dsf_ofa_login.py --apply` makes it and sets its
password, `BREEDING_RESEARCH_OFA_PASSWORD` (OpenBao). A deploy sends that too (`start_env_optional`);
a run without it keeps what the app's container has. With neither the app runs, and only that page
says it has no connection. Dumps carry no roles or grants (`--no-acl`), so after a rebuild or a restore
run the script again: it makes the role, its rights and its password, and is safe to repeat.
Offline test: `scripts/tests/test_breeding_research_ofa_login_sh.sh`.

### The Capture dog page's login

The app's page `/dogs-global` (the operator's "Capture dog" button) has one too, in the same way:
`breeding_research_dogs_global` (`DSF_CAPTURE_DATABASE_URL`), made by the breeding-research repo's
`scripts/dsf_dogs_global_login.py --apply`, password `BREEDING_RESEARCH_DOGS_GLOBAL_PASSWORD` (OpenBao). It
adds captures and updates the Dogs Global records, deletes nothing, and cannot read the operator's notes. The
bookmark's key comes from this password: after a new one the operator drags a new button from the page. Same
offline test.

### The dog-info backend

Service `intake-backend` (container `breeding-research-intake-backend`, port 8090, no host port) runs
the breeding-research repo's query backend (`app/intake_backend.py`, plan `docs/intake-d03.md`; asyla
#2263) from the app's image. It is internal only: no host port and no LAN name. Only the dog-info page
(below) reaches it, as `http://intake-backend:8090` on `breeding_research_net` (plan option B). The
earlier name `dsf-intake-backend.asyla.org` (option A, the page on ws02) is gone from internal-access's
Caddy and from the Pi-holes. Nothing about it is in external-access.

- It reaches `dsf` through a login of its own, `breeding_research_intake`. That login adds capture rows
  (`intake_sessions`, `intake_messages`, `intake_files`) and reads the AKC lookup columns. It changes or
  deletes nothing, and has no rights on `inbox`.
- The repo's `scripts/dsf_intake_login.py --apply` makes the login and sets its password,
  `BREEDING_RESEARCH_INTAKE_PASSWORD` (OpenBao).
- Callers send `BREEDING_RESEARCH_INTAKE_BACKEND_KEY` (OpenBao, at least 24 characters) as a bearer key.
- It reads both from OpenBao by its SPIFFE identity (personal #2290, section 5a), as the page reads its
  key: with `INTAKE_BACKEND_SECRETS=spiffe` it asks d03's SPIRE agent for
  `spiffe://theorg.asyla.org/d03/breeding-research/intake-backend` through the same socket volume, logs in
  as role `spiffe-breeding-research-intake-backend` (d05's `spiffe-roles.json`) and reads its two KV
  paths. It reaches OpenBao only through Caddy on `dsf-intake-vault` (below).
- No secret in compose, in its environment, or sent at a deploy: `up`, `refresh` and `restart` give it
  nothing, and it exits at start if `DSF_INTAKE_DATABASE_URL` or `INTAKE_BACKEND_KEY` is set. Its image
  line takes a digest pin of its own, as the page's, and moves only by the holder's `deploy` (below).
- After a rebuild or a `dbrestore`, run `dsf_intake_login.py --apply` again: dumps carry no roles or
  grants. `dbrestore` stops this service too, since it writes to `dsf`.
- The captures are personal data.

Check from d03's Caddy container:
- `GET http://breeding-research-intake-backend:8090/healthz` answers `{"status": "ok"}`.
- `POST /v1/lookup` without a key answers 401. A 503 means it has no key. Its `/healthz` `secrets` reads `ready`
  once it has read both by its identity (`intake-verify` waits for that).

Offline test: `scripts/tests/test_breeding_research_intake_no_values_sh.sh` (`up`, `refresh` and `restart`
give the backend no value).

### The dog-info page

Service `intake-page` (container `breeding-research-intake-page`, port 8081, no host port) runs the
breeding-research repo's dog-info page (`app/intake_serve.py`: chat at `/`, form at `/form`; plan
`docs/intake-d03.md`, option B; asyla #2263) on d03, from the app's image. It is LAN only:
internal-access's Caddy serves it as `dsf-intake.asyla.org` to any LAN client, with no `http://` block,
and its name is a Pi-hole CNAME only. Nothing about it is in external-access.

- No secret of any kind: no secret in its environment, no env file, no stdin. Its settings
  (`INTAKE_BACKEND_URL`, `INTAKE_PUBLIC_URL`, `INTAKE_MODEL`) are plain names and addresses.
- Its backend key comes from OpenBao by its SPIFFE identity (asyla #2272; the repo's
  `app/intake_spiffe.py`, `docs/intake-d03.md` "Secrets by SPIFFE"). With `INTAKE_SECRETS=spiffe` it asks
  d03's SPIRE agent for its identity through the external volume `workload-identity-agent-socket`
  (mounted read-only at `/run/spire/agent/public`; workload-identity-agent creates it), logs in to OpenBao
  as role `spiffe-breeding-research-intake-page`, reads
  `secret/hubs/asyla/own/breeding-research-intake-backend-key` (field `value`), holds it in memory and
  revokes its token. It retries until it has the key, and reads it again at each start.
- No secret in compose: the client's defaults name the socket, OpenBao, the mount, the role and the KV
  path, so compose sets only `INTAKE_SECRETS=spiffe`.
- `/healthz` `saving` shows the stage: `waiting for workload identity`, `waiting for OpenBao login`,
  `waiting for the backend key in OpenBao`, then `ready`. Until `ready`, the pages load and ask, and the
  first capture answers that nothing could be saved.
- Its image line in `compose.yml` takes a registry digest pin, on its own line
  (`gitea.asyla.org/personal/breeding-research[:<40 hex>]@sha256:<64 hex>`), not
  `BREEDING_RESEARCH_IMAGE` as the other services (the operator's decision on #2272, 2026-12-15: "Pin by
  digest"). intake-backend's line takes one the same way. Until G1's digest is filled in, both lines hold
  the zero placeholder (confinement section below), and the holder script, `image-id`, `images`,
  `intake-up` and `intake-move` refuse it. d05's SPIRE gives the page its identity only while it runs an image whose id
  d05 lists for it, and d03's CI builds and tags `latest` on d03 before its tests, so only a pin names the
  registry's image.
- Only `breeding_research_holder.py deploy` (beside this README) moves the pins, intake-page's and
  intake-backend's together, and acts on both image ids: it puts each new id on d05's list for its
  service (`add`; its `images` pulls both pins every time, so d03 has them under their digest names even
  when CI built the same image there), recreates intake-backend and intake-page together and alone
  (`breeding-research.sh intake-up`: `compose up -d --no-deps --pull never intake-backend intake-page`,
  refused unless both lines are real digest pins), waits for `breeding-research.sh intake-verify` (the
  page's saving and the backend's secrets `ready`, each by its SPIFFE identity, and, when compose turns
  it on, each service's bot check `on`: see "The dog-info page" below), then leaves only the new
  ids on d05's list (`only`). The deploy moves no other service: not `up` (build_host.py's `--only apps`),
  whose whole-project `compose up -d` would recreate breeding-research and the jobs on any untested
  `latest` d03's CI left there. It needs no value (neither service's entries hold one). Run it on the
  workstation, from `~/local/asyla` (`--dry-run` prints the plan and contacts nothing):

  ```bash
  cd ~/local/asyla && python3 projects/asyla-hosts/d03/apps/breeding-research/breeding_research_holder.py deploy
  ```

  `add` and `only` also run alone, as the script's docstring shows.
- A new pin needs its holder `add` (or the whole `deploy`) run right after the merge, before d03's 02:30
  install and the next weekly refresh: otherwise d03 starts an image whose id d05 does not list, and
  intake-page loses its identity (saving goes back to `waiting for workload identity`), and so does
  intake-backend (its secrets are not `ready`). `add` checks
  that d03 has this change's `compose.yml` and prints the bootstrap command if it does not.
- No model yet (`INTAKE_MODEL_URL` unset until theOrg's broker is live): the chat asks fixed questions.
- It writes to no database itself, so `dbrestore` does not stop it; while the backend is stopped the
  page still loads and a capture fails as above.

Check from d03's Caddy container: `GET http://breeding-research-intake-page:8081/healthz` answers
`{"status": "ok", "saving": ...}`.

#### The dog-info page's confinement (personal #2290)

The page and its backend leave `breeding_research_net` for six networks of their own, each with a fixed
bridge name so the firewall can name it. A seventh, `dsf-intake-tunnel`, carries the public page's
traffic from the tunnel to Caddy. `breeding-research.sh` makes all seven, and the Sheets job's four
(below, "The dog-info Sheets job"), when missing (`up`, `intake-up`, `rebuild`, `sheet-up` and
`intake-networks`) and refuses one that exists with other settings; it never changes or removes one.

| network | bridge | internal | subnet | members |
|---|---|---|---|---|
| `dsf-intake-edge` | `br-dsf-edge` | yes | 10.213.3.0/29 | Caddy .2, page .3 |
| `dsf-intake-backend` | `br-dsf-back` | yes | 10.213.3.8/29 | page .10, backend .11 |
| `dsf-intake-db` | `br-dsf-db` | yes | 10.213.3.16/29 | backend .18, postgres .19 |
| `dsf-intake-egress` | `br-dsf-egress` | no | 10.213.3.24/29 | page .26 alone |
| `dsf-intake-vault` | `br-dsf-vault` | yes | 10.213.3.32/29 | Caddy .34, backend .35 |
| `dsf-intake-mail` | `br-dsf-mail` | no | 10.213.3.40/29 | backend .42 alone |
| `dsf-intake-tunnel` | `br-dsf-tunnel` | yes | 10.213.3.48/29 | Caddy .50, cloudflared-d03 .51 |

- The backend's one route out is `dsf-intake-mail` (#2290 phase C), for its email codes: the firewall lets
  `br-dsf-mail` reach only theOrg's mail relay on d06, 10.0.0.65:2587, which the backend names as
  `mail-relay.asyla.org` (`extra_hosts`) so the relay's certificate name checks. Its `dns:` is the mail
  gateway, 10.213.3.41, as the page's is egress's: Docker's resolver would otherwise forward unknown names
  to d03's resolver past the firewall, and the firewall drops lookups sent to the gateway. It checks the
  relay's step-ca leaf against theOrg's v2 root, `theorg-v2-root.crt` here (d06 communications' file,
  same fingerprint), mounted read-only at `/run/theorg/root-ca-v2.pem`. The page is not on this network.
  Its other networks are internal. Postgres stays on `breeding_research_net` as well, and is on the Sheets
  job's `dsf-sheet-db`.
- `dsf-intake-vault` is the backend's only way to OpenBao, through Caddy, for its SPIFFE login and its
  two secrets. It is internal, so it has no route out, and it needs no new firewall rule:
  `dsf-intake-firewall.sh`'s `INPUT -i br-dsf-+` guard already covers `br-dsf-vault`.
- `dsf-intake-tunnel` (personal #2379, asyla #2380) is the only path on which Caddy trusts
  `Cf-Connecting-IP`: Caddy's `:80` trusts that header from cloudflared-d03's fixed .51 alone, and the
  tunnel's `dsf-intake.asyla.org` rule points at Caddy's .50. Through the published `:80`, cloudflared
  would arrive from `breeding_research_net`'s gateway, the same address as every container on that
  network and as any LAN client on IPv6 (docker-proxy), so trusting it would let those clients forge the
  header and pick their own tarpit key. Caddy and cloudflared-d03 are set in internal-access and
  external-access, not here. The network is internal and needs no firewall rule: `INPUT -i br-dsf-+`
  covers `br-dsf-tunnel`.
- The firewall is `dsf-intake-firewall.sh` (`apply`, `check`, `remove`), installed as
  `/usr/local/sbin/dsf-intake-firewall` and run by `dsf-intake-firewall.service` before each start of
  Docker, after workload-identity's `metrics-firewall`, which makes the same DOCKER-USER chain. Side by side
  one of the two could fail: on 2026-12-23 a reboot left these rules out for 28 hours (asyla #2505).
  `dsf_intake_watch.py` now checks them every 5 minutes (below).
  From `br-dsf-egress` it lets through only new TCP to theOrg's model broker (10.0.0.150:8790),
  and from `br-dsf-mail` only new TCP to the mail relay (10.0.0.65:2587), and the answers; it drops the
  internet, the LAN, d06's other ports, d03's published ports and DNS. From the Sheets job's `br-dsf-sout` it
  lets through only new TCP to port 443 of public addresses (never the private, CGNAT, link-local or
  loopback ranges). Each rule names its bridge, so none reaches another's destination. Nothing on any `br-dsf-*` bridge reaches d03 itself.
- Subcommands:
  - `intake-networks` makes or checks the seven networks and the Sheets job's four.
  - `intake-firewall` installs or refreshes the script and its unit, enables and starts the unit, then
    checks the rules.
  - `intake-move` recreates postgres, intake-backend and intake-page on compose.yml's networks
    (`--no-deps --pull never`), and nothing else. It refuses unless Caddy is on `dsf-intake-edge` at
    10.213.3.2 and the firewall checks clean.
  - `intake-confinement-check` probes from inside the page: the broker, Caddy and the backend must
    answer; the internet, the mail relay, d03's sshd and published ports, Postgres, the main app and
    external DNS must fail; Caddy must refuse other names. The page must not reach Siteverify: TCP to
    Caddy on `dsf-intake-vault` (10.213.3.34:443) must fail, and Caddy on `dsf-intake-edge` must refuse
    its POST for Host `dsf-intake-turnstile.asyla.org` (aborted or 403 without CF-Ray). Then 17 probes from inside the backend: its one OpenBao login
    must be answered; Caddy must refuse vault `/v1/sys/health`, a real KV path off the backend's list
    (`/v1/secret/data/v2/identity-platform/dex-client-svc-breeding-research-chat-a`, the page's Dex
    secret, sent with no token: aborted or 403 passes, any other status fails), and Host dex and Host
    grafana; the relay 10.0.0.65:2587 must connect (TCP only, no SMTP); 1.1.1.1:443, the broker
    10.0.0.150:8790, d06's ports 25 and 587, ws02's sshd, DNS for example.com and smtp.gmail.com and the
    gateway .33 must be blocked. The bot check (personal #2379): Caddy must pass the GET of the Turnstile
    secret's KV path (`/v1/secret/data/hubs/asyla/own/breeding-research-intake-turnstile-secret`, no
    token) to OpenBao (any HTTP status passes, OpenBao's own 403 included; an abort is Caddy's off-list
    refusal and fails); a POST `{}` to `https://dsf-intake-turnstile.asyla.org/turnstile/v0/siteverify`
    must reach Cloudflare (the answer must carry the CF-Ray header; Cloudflare answers 400
    missing-input-secret); a GET there must be refused by Caddy itself (aborted, 403 or 405, without
    CF-Ray). Only the header's name is printed, never its value. 32 probes in all (15 page, 17 backend);
    it prints one PASS or FAIL line per probe.
- Both the backend and the page run on compose.yml's digest pins, never on d03's local `:latest` (d03's
  CI tags `:latest` here before its tests, so it can be an untested build). `intake-up` recreates the two
  together, `--no-deps --pull never`, and nothing else. It refuses while the firewall is not in place.
- Pins: a pin is moved by hand in both image lines, through breeding-research's ordered deploy. The
  scripts refuse an all-zero placeholder digest. The holder (`breeding_research_holder.py`) acts on both
  SPIFFE IDs, `.../intake-page` and `.../intake-backend`; a third, `.../intake-sheet`, and a fourth,
  `.../dog-research`, each have a pin of their own, which only `sheet-deploy` and `research-deploy` move (below).
- Rollback: there is no switch for it. Going back to an earlier pin is a pin move like any other (both image
  lines on master, then the holder's `deploy`), and works only while the registry still holds that image.
- The Caddy side is in internal-access `hosts/d03`. Caddy joins `dsf-intake-edge` at 10.213.3.2. The page
  reaches Dex and OpenBao through it (`extra_hosts`), and Caddy refuses the page everything but those Dex
  and OpenBao calls.
- New egress for the page or the backend needs a firewall change in `dsf-intake-firewall.sh` first, and a
  Caddy change for any new OpenBao path.
- The backend's mail settings (`INTAKE_SMTP_*`, `INTAKE_MAIL_PAGE_URL`; breeding-research PR #67) are set
  in compose.yml, none secret: the relay login is the backend's JWT-SVID, audience `mail-relay`. The page
  has none of them.
- The bot check on "send code" (Cloudflare Turnstile, Managed, hostname `dsf-intake.asyla.org`; personal
  #2379; breeding-research PR #79, `docs/intake-d03.md` "Bot check"). Its settings in compose.yml:
  - backend `INTAKE_TURNSTILE_SECRET_KV=secret/hubs/asyla/own/breeding-research-intake-turnstile-secret#value`:
    the secret, read from OpenBao by the backend's SPIFFE identity with its other two (role
    `spiffe-breeding-research-intake-backend`), never in compose or `.env`;
  - backend `INTAKE_TURNSTILE_VERIFY_URL=https://dsf-intake-turnstile.asyla.org/turnstile/v0/siteverify`
    and `extra_hosts` `dsf-intake-turnstile.asyla.org:10.213.3.34`: Siteverify through internal-access's
    Caddy site on `dsf-intake-vault`, which takes only `POST /turnstile/v0/siteverify` from 10.213.3.32/29
    and proxies it to `https://challenges.cloudflare.com`. No firewall change: the backend never leaves
    `dsf-intake-vault` for it;
  - page `INTAKE_TURNSTILE_SITEKEY`: the widget's sitekey, public (it is in the HTML), of widget `dsf-intake`
    (Managed, dsf-intake.asyla.org, 2026-12-20); the offline test fails on master if it reads `PENDING`.

  Fail closed: with `INTAKE_TURNSTILE_SECRET_KV` set, the backend refuses every send until it holds the
  secret and Siteverify answers. So the widget, the secret in OpenBao, its read in the role's policy, Caddy's
  vault path and Siteverify site, and the real sitekey all land before anything recreates the two on these
  lines (breeding-research's holder deploy, `intake-up`, or the Tuesday weekly refresh after d03's 02:30
  install). Both `/healthz` answers carry `turnstile`; both must say `on`. `intake-verify` reads them
  (asyla #2410), each only when compose sets its key: the backend's `http://intake-backend:8090/healthz` from
  inside the page container (`docker exec breeding-research-intake-page python`, the page's own path), then
  the page's public `https://dsf-intake.asyla.org/healthz`. It prints the `turnstile` words and the HTTP
  status only, never the environment or the rest of the answer. No answer or `waiting ...` is read again
  every 5 s, for at least `BREEDING_RESEARCH_TURNSTILE_WAIT_S` (60 s); any other word (`off`,
  `misconfigured: ...`) fails at once. The holder's `only` (so `deploy`) needs both OK lines whenever this
  repo's compose.yml sets the keys, and names a d03 scripts tree older than this change when they are
  missing. Then `intake-confinement-check`.

Offline test: `scripts/tests/test_breeding_research_intake_confine_sh.sh`; the bot check's reads in
`scripts/tests/test_breeding_research_holder_sh.sh` and `scripts/tests/test_d03_breeding_research_holder.py`.

#### The dog-info Sheets job (asyla #2472)

`intake-sheet` (container `breeding-research-intake_sheet`, job name `intake_sheet`) is `job_runner.py`'s
`intake_sheet` job, on a digest pin of its own. **It is on** since 2026-12-24 (the operator's yes, personal
#2467): compose.yml has `INTAKE_SHEET=on`. To switch it off: `INTAKE_SHEET=off` there, on d03, then `sheet-up`; what is in
Google stays, and nothing deletes old copies while it is off. It reads its database password and Google's three records
from OpenBao by its SPIFFE identity; no secret is in compose, in its environment, or sent at a start. It is confined to Caddy (for
OpenBao), Postgres, and Google through `intake-sheet-relay`. The page and the backend are on none of its four networks:

| network | bridge | internal | subnet | members |
|---|---|---|---|---|
| `dsf-sheet-vault` | `br-dsf-svault` | yes | 10.213.3.56/29 | Caddy .58, job .59, `dog-research` .60 |
| `dsf-sheet-db` | `br-dsf-sdb` | yes | 10.213.3.64/29 | job .66, postgres .67, `dog-research` .68 |
| `dsf-sheet-relay` | `br-dsf-srelay` | yes | 10.213.3.72/29 | job .74, relay .75, `dog-research` .76 |
| `dsf-sheet-out` | `br-dsf-sout` | no | 10.213.3.80/29 | relay .82 alone |

- The relay is nginx (`intake-sheet-relay.conf`). It passes a TLS connection for `oauth2.googleapis.com`,
  `www.googleapis.com` or `sheets.googleapis.com` on to that same host, port 443, and closes every other. It
  holds no key and decrypts nothing. **What it does not limit:** it sees only the host name in the TLS hello, so
  inside a connection to one of the three, other Google APIs may answer. What the job may do at Google is
  limited by its Google login, not here.
- `intake-sheet-relay.conf` is mounted as a single file, so a running relay keeps the old one after a change, and
  `sheet-up` does not see the change. Remove the relay by name, then start it again:
  `docker rm -f breeding-research-intake-sheet-relay && breeding-research.sh sheet-up`. This also cuts off
  `dog-research` (next section) until the relay is back.
- On d03, `breeding-research.sh` (each alone):
  - `sheet-up`, or `jobs up intake_sheet`: starts the job and the relay alone (`--no-deps --pull never`; it
    pulls their pins when they are not here). It joins the running postgres to `dsf-sheet-db` live, without
    recreating it. It refuses unless the networks, the firewall and postgres's address are right. Caddy not on
    `dsf-sheet-vault` is a warning while the job is off, and refused once it is on.
  - `sheet-check`: 59 probes from inside the job, the relay, the page and the backend, of what each must and must not
    reach; one PASS or FAIL line each.
  - `sheet-verify`: both containers healthy on their pins, the job logged in to OpenBao, its database password held
    (with the job on, Google's three records too).
  - `jobs`, `jobs run intake_sheet`, `jobs resume intake_sheet`: as for the other jobs (Scheduled jobs, below).
- `breeding_research_holder.py sheet-deploy` (workstation, from `~/local/asyla`; `--dry-run` prints the plan) moves
  its pin: the new image id onto d05's list, `sheet-up`, `sheet-verify`, then only that id stays on the list. The
  page's and the backend's `deploy` does not touch it.

First deploy, in this order. The first two come before any `up` or weekly `refresh` on the new compose.yml, which
would start the relay too, and `up` does not check the firewall:

1. Once this compose.yml is on d03: `breeding-research.sh intake-firewall`.
2. `breeding-research.sh intake-networks`.
3. internal-access's d03 Caddy, which joins `dsf-sheet-vault` at .58 (the network must exist first).
4. d05's role and policy for `.../intake-sheet`, and the job's database password in OpenBao.
5. `breeding_research_holder.py sheet-deploy`, then on d03 `breeding-research.sh sheet-check`.

The first whole `up` or weekly `refresh` after that is expected to recreate postgres once: compose.yml now gives it
`dsf-sheet-db`, which the running container was not made with, although `sheet-up` joined it live.

Rollback, on d03: `docker rm -f breeding-research-intake_sheet breeding-research-intake-sheet-relay`. The networks,
the firewall rule and `jobs/intake_sheet/` may stay. The next `up` or weekly `refresh` starts both again unless their
two services are out of compose.yml. `dog-research` needs the relay: while that job is in use, remove
`breeding-research-intake_sheet` alone.

Offline tests: `scripts/tests/test_breeding_research_sheet_up_sh.sh`, `test_intake_sheet_relay.sh`,
`test_intake_sheet_check.sh` and `test_d03_breeding_research_holder.py` there.

#### The "Dog research" Sheet's job (asyla #2579)

`dog-research` (container `breeding-research-dog_research`, job name `dog_research`) is `job_runner.py`'s
`dog_research` job, on a digest pin of its own. It answers searches typed into the Google Sheet "Dog research" from
the live `dsf` database; what it does and who sees it is in the breeding-research repo's `docs/dog-research.md`.
**It is on** since 2026-12-27 (the operator's yes, asyla #2579): compose.yml has `DOG_RESEARCH=on`. Switched off, it
runs, and asks neither Google nor the database anything. With `DOGS_GLOBAL_UPDATES=on` (since 2026-12-28, the
operator's yes) it also keeps the Google Sheet "Dogs Global updates" in step with `dsf`; `off` there and `research-up`
stops only that. As
`intake-sheet`, it reads its database password and Google's three records from OpenBao by its SPIFFE identity.

- **On:** only on the operator's own yes. Set `DOG_RESEARCH=on` in compose.yml, on d03, then `research-up`; for a new
  pin, `research-deploy` instead (below).
- **Off:** `DOG_RESEARCH=off` there, then `research-up`. Never stop the container to switch it off: it writes
  `jobs/dog_research/status.json` every minute, also while off, and a stale one is an urgent mail from host-maintenance.
- **Shared with `intake-sheet`:** three of its networks (this job is .60, .68 and .76 in the table above) and its relay,
  so a fault of the relay stops both jobs. `sheet-up` can recreate the relay and `intake-sheet`: do not use it lightly
  to restart the relay, and never to start this job.
- What Caddy lets it ask of OpenBao is a list of its own for 10.213.3.60, in internal-access `hosts/d03/Caddyfile`.
- On d03, `breeding-research.sh` (each alone):
  - `research-up`, or `jobs up dog_research`: starts this job alone (`--no-deps --pull never`; it pulls the pin when it
    is not here). It makes, joins and starts nothing else: it refuses unless the networks, the firewall, postgres, Caddy
    and the relay are already right. With `DOG_RESEARCH=off`, Caddy or the relay being wrong is only a warning, so
    switching off always works.
  - `research-check`: probes from inside the job, the page and the backend, of what each must and must not reach; one
    PASS or FAIL line each. The relay's own probes are `sheet-check`'s.
  - `research-verify`: the job and the relay healthy on their pins, the job logged in to OpenBao, its database password
    held (with the job on, Google's three records too).
- `breeding_research_holder.py research-deploy` (workstation, from `~/local/asyla`; `--dry-run` prints the plan) moves
  its pin: the new image id onto d05's list, `research-up`, `research-verify`, then only that id stays on the list.
  No other form touches it, and it touches no other service.

Undo, in this order:

1. Remove the `[[status]]` entry `breeding-research-dog_research` from host-maintenance's `config/maintenance.toml`, or
   it alarms.
2. On d03: `docker stop breeding-research-dog_research && docker rm breeding-research-dog_research`.
3. Take the service out of compose.yml, or the next `up` or weekly `refresh` starts it again.

`intake-sheet`, the relay and the networks stay.

Offline tests: as the Sheets job's.

#### The dog-info page's refusals (dsf-intake watch, asyla #2380)

`dsf_intake_watch.py` counts the page's refusals in Docker's logs and writes
`/mnt/docker/dsf-intake-watch/status.json`. host-maintenance's monitor reads that file (`[[status]]
dsf-intake-watch` in its `config/maintenance.toml`, stale after 20 minutes) and makes a ticket of each
problem. A refusal is a `warn`, never mail: a work item, not an action needed now.

It also runs `dsf-intake-firewall check` (asyla #2505). A missing rule, or a check that cannot run, is its one
`urgent` problem, `firewall` (an urgent ticket): without the rules the public page can reach the LAN. The check
covers the Sheets job and its relay as well (all bridges are `br-dsf-*`). Put the rules back with
`breeding-research.sh intake-firewall`; the watch itself changes nothing.

What it reads, in the last 60 minutes of `docker logs` (stdout and stderr) of:

- `caddy-internal-d03`: the `dsf_tarpit` handler's lines (projects/caddy `dsftarpit/dsftarpit.go`,
  `logVerdict`): "key entered delay band", "key over hard limit; refusing" and "key table full; refusing
  new keys". The handler logs one line when a client first enters a band, not one per request.
- `breeding-research-intake-page`: the page's `intake_limit` lines. These include the backend's database
  refusals, which the page logs.

| Problem | When | Why that line |
| --- | --- | --- |
| `firewall` (urgent) | `dsf-intake-firewall check` fails, times out or cannot start | the page, its backend or the Sheets job may reach the LAN, the internet or d03 itself |
| `logs:<container>` | its `docker logs` failed: an exit code, no such container, or over 120 s | its refusals are not counted |
| `tarpit-refusing` | any over-hard-limit line | normal use never reaches hard (480, twice soft) |
| `tarpit-table-full` | any table-full line | new clients are refused outright |
| `tarpit-delaying` | more than 5 delay-band lines | normal use stays under soft. A few slow visitors are not worth a ticket |
| `limit-global-refused` | any `global_*` refusal, `global_tarpit` included, but `global_model` | a site-wide limit refuses everyone |
| `limit-global-delaying` | any `delaying` line | the site-wide tarpit is holding everyone's requests |
| `limit-refused` | more than 20 per-address, `db_*`, `global_model` or unknown refusals | a person who meets a per-address limit, or clicks "resend code" twice, adds a few lines. More than 20 is a scripted client, or a cap too low for real visitors |

Each run counts the last 60 minutes, which is longer than the monitor's 15 minutes plus the timer's 5,
so no burst falls between two checks. A problem clears once its lines are older than that.

No log line leaves the script: the tarpit's lines carry the visitor's IP address. The file holds counts,
and scope names only from the list below. An unknown scope is counted as `global_other` if it starts with
`global`, else as `other`, so a new scope never goes missing.

- `dsf_intake_watch.py run` counts and writes the file. It is safe to run by hand at any time; `--window
  MIN` and `--status FILE` change the defaults.
- `dsf_intake_watch.py status` shows the timer and the last file. It changes nothing.
- `dsf_intake_watch.py install` installs and starts `dsf-intake-watch.timer` (every 5 minutes, and 2
  minutes after boot) and its service. The service is a template; install fills in the user and this
  script's path. Install writes a unit only when it differs, reloads systemd only then, and then runs
  `enable --now`. Run it once the operator has approved the schedule for d03. Run it as the user docker,
  from `~/scripts/d03/apps/breeding-research/`. It refuses to run as root, or on any host but d03.
- `dsf_intake_watch.py remove` stops the timer and removes both units. It has the same refusals.

The `intake_limit` format is the one in breeding-research's launch PR. That PR was not merged when this was
written, so the format may change. `refused` and `delaying` are matched after the `intake_limit` prefix;
`scope=` and `limit=` are read loosely, so an added field does not break the count.

```
intake_limit refused scope=<scope> window=<min|h|day|any> retry_after=<seconds|none>
intake_limit delaying scope=global limit=<scope> window=<min|h> delay=<s.s>
```

Scopes: per address `address_message`, `conversation_message`, `address_new_conversation`,
`address_form`, `address_lookup`, `address_model`, `address_tarpit` (the site-wide tarpit holds at most 2
requests per visitor and refuses the next); site-wide `global_message`, `global_new_conversation`,
`global_model`; the page's tarpit refusing over hard, `global_tarpit`; the database caps `db_capture`,
`db_file`, `db_code_send`, `db_code_resend`. `global_model` holds and refuses no one (the chat switches to
its fixed questions), so it counts with the per-address scopes, at the threshold. If the merged format differs, change `SCOPES` and `LIMIT` in
the script and the test.

Offline test: `scripts/tests/test_dsf_intake_watch.py`.

### Backup, restore, restore test

The server holds two databases: `breeding_research` and `dsf` (Danish-Swedish Farmdog, made and
migrated by the breeding-research repo's `scripts/dsf_db.py`). `backup` and `dbcheck` ask the server
which databases it has, so a later third one is covered without a change here.

- `backup` runs `pg_dump -Fc` for each database (local socket, which the image trusts: no password)
  into `pgdump/DB.dump.partial` (owner-only), reads it back with `pg_restore --list`, then moves it
  into place as `pgdump/DB.dump`; then the usual mirror to
  `/mnt/nas/data1/docker/breeding-research/mirror`, without the live `pg-data/`. One dump per
  database is kept; the NAS's ZFS snapshots of the mirror hold the history. The dumps are made and
  restored with `--no-acl`: they carry no roles, and a grant to a role the target lacks fails
  `--exit-on-error`.
- A failed dump leaves that database's last good one, in `pgdump/` and in the mirror; the other
  databases are still dumped and mirrored, and `backup` exits 1. host-maintenance's nightly backup
  run on d03 then reports a failed backup of breeding-research.
- `backup` also exits 1 when `pgdump/` or the mirror has a dump of a database the server no longer
  has, or when there are dumps but no `pg-data/`, and keeps those dumps. Lost: `dbrestore DB`. Dropped on purpose: move its dump out of both
  places.
- `dbrestore DB` loads `pgdump/DB.dump`; `dbrestore FILE` (a path, or a name ending in `.dump`)
  loads another file. Both write only to the database the dump itself says it was made from, and
  print its name; without an argument it refuses. One transaction
  (`--single-transaction --exit-on-error`: a failure changes nothing). A database the server lacks
  is created. Refused while the database has a user table, unless `RESTORE_FORCE=1`
  (`--clean --if-exists`). The app, the intake backend, every `job-*` service of `compose.yml`,
  `intake-sheet` and `dog-research` are stopped meanwhile;
  those that were running, and only those, are started again, also when the restore fails. If the
  service list cannot be read or one of them does not stop, nothing is restored. Give a `job-*`
  service no compose `profiles`: `docker compose config --services` leaves such a service out.
- `dbcheck` is the restore test of every database, `dbcheck DB|FILE` of one: each dump goes into a
  throwaway container of the same image (`--network none`, removed afterwards), and its table list
  and each table's row count are compared with what the dump holds; exit 1 on any difference, or when
  a database has no dump. Then it reads the same counts from the live database: equal is said, a
  difference is a warning with the tables and counts, since the live one can change after its dump.
- A rebuilt host: `restore` brings `pgdump/` back from the mirror; the deploy's `up` then finds
  `pg-data` empty with dumps present, starts postgres alone and loads every dump before the app
  starts. If one does not load, the app stays down, `backup` leaves every dump as it is
  (`pgdump/.restore-pending` marks this), and the next `up` goes on with the ones still missing.
  Deleting `pg-data` by hand does the same on the next `up`.
- The read-only desktop login's rights are in no dump. A `dbrestore` into a database that is still
  there keeps them. After a rebuilt host, or once a database was created again, in this order:
  `dbclient_from_workstation.sh setup` (below) makes the login and its rights in
  `breeding_research`; then, in the breeding-research repo, `scripts/dsf_db.py --apply` gives it
  `SELECT` in `dsf` (it applies no migration again: the dump has `schema_migrations`). `dbrestore`
  says which of these is missing.

Tests: `scripts/tests/test_breeding_research_backup_sh.sh` (offline, a docker stub) and
`scripts/tests/test_breeding_research_databases_pg.sh` (throwaway Postgres containers; needs a
running docker).

### Desktop client (read-only)

`dbclient_from_workstation.sh` (in this directory, run on the Mac) gives TablePlus or DBeaver
read-only access through SSH, with no port opened on d03.

Every time:

1. Open the tunnel, and leave its window open (Ctrl-C closes it):
   `~/local/asyla/projects/asyla-hosts/d03/apps/breeding-research/dbclient_from_workstation.sh`
2. Connect the client to host `127.0.0.1`, port `15432`, user `breeding_research_ro`, database
   `breeding_research` or `dsf` (one connection each). The client's own SSH option stays off.

The first time, put the password on the clipboard (nothing is printed), paste it into the client,
then clear the clipboard with `pbcopy </dev/null`:

```bash
cd ~/local/asyla && python3 core/tools/credentials.py exec BREEDING_RESEARCH_RO_PASSWORD -- \
  projects/asyla-hosts/d03/apps/breeding-research/dbclient_from_workstation.sh copy-password
```

While it is there, clipboard managers and Universal Clipboard can see it. TablePlus keeps a saved
password in the macOS Keychain ([its docs](https://docs.tableplus.com/gui-tools/manage-connections)).
In DBeaver leave "Save password" off, since credentials do not go in files (hub SEC-7) and where it
keeps them has not been checked.

- The tunnel goes to the container's address, read from d03 at each start. A recreated container
  (the weekly `refresh`, `restart`) can get a new one: if the client stops connecting, close the
  tunnel and start it again. A busy local port is refused; `tunnel 15433` uses another.
- The login (`dbreadonly`): `SELECT` on every table and view in `public`, including those later
  migrations create, and nothing else; at most 10 connections, 60 s per statement, 5 min idle in an
  open transaction (which would otherwise block `dbmigrate`). Its sessions start read-only, but what
  prevents writes is the missing rights, since any session can turn that setting off. The role can
  change its own password and settings, as any Postgres role can; `setup` puts them back.
- `setup` creates or updates the login and its rights in `breeding_research`; its rights in `dsf`
  come from the breeding-research repo's `scripts/dsf_db.py --apply`, run after it.
  It takes the password from OpenBao on ssh's stdin. Run it once,
  after a password change, and after Postgres starts on an empty `pg-data` (a rebuilt host):
  `dbrestore` brings back the data but not the role, and says so. A `dbrestore` into the same
  Postgres keeps the login working.

```bash
cd ~/local/asyla && python3 core/tools/credentials.py exec BREEDING_RESEARCH_RO_PASSWORD -- \
  projects/asyla-hosts/d03/apps/breeding-research/dbclient_from_workstation.sh setup
```

To remove it, as the owner in `psql`: `DROP OWNED BY breeding_research_ro;` in `dsf` and in
`breeding_research`, then `DROP ROLE breeding_research_ro;` (it owns nothing, so this drops only its
grants).

Tests: `scripts/tests/test_breeding_research_dbclient_sh.sh` (offline) and
`scripts/tests/test_breeding_research_readonly_pg.sh` (a throwaway Postgres; needs a running docker).

### Schema and data load (BigQuery export)

The schema and the loader are the app image's own (breeding-research repo `db/migrations/`,
`scripts/db_migrate.py`, `scripts/pg_load.py`; central breed DB milestone 3). These run them in the
running `breeding-research` container (`/app`, uid 65534), which already has `DATABASE_URL`, so no
password passes through them:

- `dbmigrate` applies the pending migrations (`python scripts/db_migrate.py`); `dbstatus` lists
  them and changes nothing (`--status`).
- `dbload` reads a tar of one export directory (`manifest.json` and `<table>.jsonl`, from the
  repo's `scripts/bq_export.py`) on stdin and runs `python scripts/pg_load.py --tar -`, which loads
  each table in its own transaction, prints each table's export-vs-Postgres row count and checksums,
  and exits nonzero on any mismatch. Running the same export again adds no rows. Refused when stdin
  is a terminal.
- All three are refused, with nothing run, when the app is not running or its image has no such
  script ("update the app image first"): images built before milestone 3 do not ship them.

From the workstation, `dbload_from_workstation.sh EXPORT_DIR` (in this directory) sends the
export: it packs `manifest.json` and the top-level `*.jsonl` (macOS-safe: `COPYFILE_DISABLE=1 tar
--no-xattrs`, no `._` members) and pipes it, in memory, into one `ssh -o BatchMode=yes docker@d03`
running `breeding-research.sh dbmigrate dbload`. `D03_SSH` and `D03_SCRIPT` override the target.
Offline test: `bash scripts/tests/test_breeding_research_db_sh.sh`.

Operator steps, each approved on its own:

1. Push breeding-research: its CI builds `:<sha>` and `:latest` with the scripts in the image.
2. Merge and push this repo's branch.
3. Sync the scripts to d03: `python3 tools/host_maintenance_run.py --task scripts --hosts d03`
   (asyla hub).
4. Move the app to the new image: `python3 tools/host_maintenance_run.py --task apps --hosts d03
   --apps breeding-research` (runs `refresh`); `dbstatus` on d03 then lists the migrations.
5. Export from BigQuery (breeding-research `scripts/bq_export.py`), then
   `d03/apps/breeding-research/dbload_from_workstation.sh <export dir>`; every table must report a
   match. Take a `backup` afterwards so the loaded data is in `pgdump/` and the mirror.

The app's own mount (`/mnt/docker/breeding-research` as `/data/app`, uid 65534) covers `pg-data/`
(Postgres's, 0700) and `pgdump/` (the docker user's, 0700); it can read neither.

## Scheduled jobs

One container per job, from the app's image: compose service `job-<name>`, container
`breeding-research-<name>`. What a job does, and its days, are the breeding-research repo's
(`scripts/job_runner.py`); its files are in `/mnt/docker/breeding-research/jobs/<name>/` (the docker
user's, 0700), in the nightly mirror.

| Job | What | When (America/Chicago) |
| --- | --- | --- |
| `akc_fastcat` | AKC's public Fast CAT rankings of the breed: lifetime, this year, and from January to April last year too; 2 or 3 requests, loaded into `dsf` | the 20th, 10:00 |
| `akc_titles` | AKC's three public lists of titles and abbreviations; 3 requests, loaded into `dsf`'s `akc_titles` | the 12th, 05:00; an hour later while `akc_littermates` or `akc_fastcat` runs |
| `barn_hunt` | the Barn Hunt Association's public list of the breed; a handful of requests (about 145 the first time, 25 minutes), loaded into `dsf`'s `barn_hunt_dsf` | the 16th, 05:00 |
| `ofa_reminder` | one Vikunja task from the 1st of a month until OFA's list is uploaded on the app's page `/ofa`; asks only `dsf`, never OFA | every day, 09:10 |
| `rasdata` | rasdata.nu: looks for new Swedish Kennel Club data, reads what changed into `jobs/rasdata/harvests/` | the 5th, 12:00 |
| `akc_littermates` | AKC Breeder Toolkit: opens Manage Dogs (keeps the sign-in alive), then that day's share of the littermate recheck (each possible number of a litter under 183 days old, once a week), stored in `dsf` | daily, a different time each day between 07:00 and 22:00 |
| `intake_purge` | deletes intake conversations older than 348 days (348 + 1 + 16 days of backups = 365) | daily, 06:30 |
| `intake_sheet` | the dog-info Sheets job: on since 2026-12-24. Its service is `intake-sheet`, not `job-intake_sheet`, on a digest pin and networks of its own ("The dog-info Sheets job", above) | at most 5 minutes after its last run |
| `dog_research` | answers searches in the Google Sheet "Dog research", and keeps the Sheet "Dogs Global updates" in step. Its service is `dog-research`, not `job-dog_research`, on a digest pin of its own and `intake-sheet`'s networks ("The "Dog research" Sheet's job", above) | off |

- `breeding-research.sh jobs`: each job's state, last and next run. Its output is in `job.log`.
- A job that meets a block, an error or anything unexpected stops and is **not** started again, on any
  day or by any restart: host-maintenance makes a ticket from `status.json`. Read `job.log`, decide with
  the operator, then `breeding-research.sh jobs resume NAME`. For a block by the site: do not resume before the
  operator decided.
- To stop a job for good, or for now: `docker compose stop job-NAME` lasts until the next `up`
  (the weekly `refresh`); to keep it off, remove its service from `compose.yml`.
- `akc_fastcat` loads `dsf` itself, all lists or none, into the one table `akc_fastcat_dsf` (its column `year` is `Lifetime`
  or the year; a new year needs no new table). After a stop the page AKC sent is in `jobs/akc_fastcat/pulls/<UTC time>/<year>/`; do not ask AKC
  again to find out. The rest is in the breeding-research repo's `AGENTS.md` (AKC Fast CAT, monthly on d03).
- `akc_titles` stops, with nothing written, when the lists look broken (many titles gone, a heading empty). Look at the pages in
  `jobs/akc_titles/pulls/<UTC time>/`; do not ask AKC again to find out. If AKC really changed that much:
  `docker exec breeding-research-akc_titles sh -c 'JOB_DIR=/data/jobs/akc_titles python scripts/akc_titles_monthly.py load --accept'`,
  then `jobs resume akc_titles`. It needs the table (breeding-research migration 0047) first.
- `barn_hunt` stops, with nothing written, when the site does not answer as it did or the list looks broken. Look at the pages in
  `jobs/barn_hunt/pulls/<UTC time>/`; do not ask the site again to find out. If the list really changed that much:
  `docker exec breeding-research-barn_hunt sh -c 'JOB_DIR=/data/jobs/barn_hunt python scripts/barn_hunt_monthly.py load --accept'`,
  then `jobs resume barn_hunt`. It needs the table (breeding-research migration 0048) first. Its tickets give our numbers of dogs, never
  names: breeding-research's `docs/barn-hunt.md` says how to answer them.
- `ofa_reminder` uses the OFA page's login (above), so it needs that. A test task for an hour:
  `docker exec -e JOB_DIR=/data/jobs/ofa_reminder breeding-research-ofa_reminder python scripts/ofa_reminder.py --test`.
- What `rasdata` read is loaded into the `dsf` database after the operator's yes:
  `docker exec breeding-research-rasdata sh -c 'JOB_DIR=/data/jobs/rasdata python scripts/rasdata_monthly.py load'`.
- `akc_littermates` runs in its own image (`breeding-research-akc-browser`: the app's plus Chrome, Xvfb and noVNC;
  `BREEDING_RESEARCH_AKC_BROWSER_IMAGE`), with a headed Chrome and one AKC profile in `jobs/akc_littermates/profile/`. When AKC's
  sign-in has lapsed it starts a viewer (noVNC, no password) and raises an urgent problem with the link
  https://akc-signin.asyla.org/vnc.html?autoconnect=1&resize=scale, which host-maintenance mails: open it on the home network or
  the VPN and sign in to AKC in the browser there (MFA included). The viewer runs only until the sign-in is done (or 12 h), and
  only internal-access's Caddy reaches it; nothing is in external-access. A block or error stops the job (as above). The rest is
  the breeding-research repo's `docs/akc-littermates-d03.md`.
  Its last step puts what the matched `inbox` rows have and Dogs Global has no field for into `dsf`'s `dog_extra_` tables:
  on since 2026-12-27 (the operator's yes), `INBOX_EXTRA=on` in compose.yml. To switch that step off: `INBOX_EXTRA=off`
  there, on d03, then `jobs up akc_littermates`.
- `breeding-research.sh jobs run NAME` starts it now, once; the schedule stays.
- A weekly `refresh` or a reboot interrupts a job; it goes on where it was.

The app image must have `scripts/job_runner.py` before this compose file reaches d03, or the new container
restarts over and over and host-maintenance rolls the update back.
Likewise `breeding-research-akc-browser:latest` must be in the registry before `job-akc_littermates` reaches d03:
without it `update`, `refresh` and `up` fail at its pull.

Moved off the retired k3s cluster on 2026-05-29. The one-time data migration script is in the
breeding-research repo's history (`scripts/migrate-data-k3s-to-d03.sh`, removed in `48099ba`).

## Edge

d03 serves it directly: the internal-access d03 Caddy proxies `breeding-research.asyla.org` to
`breeding-research:8080` on the LAN, and external-access publishes it through the d03 tunnel
(`hosts/d03/apps.yml`).
