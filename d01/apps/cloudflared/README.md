# Cloudflare Tunnel for d01

This directory contains the Cloudflare Tunnel configuration for d01.

**Deploying/updating on d01:** Run `~/update_scripts.sh` on the server (as root or with sudo). It pulls the repo and installs `d01/` into `~/scripts/d01/`, including `apps/cloudflared/`. No secret is kept on d01 (asyla #2407). The tunnel token is `D01_TUNNEL_TOKEN` in OpenBao: `build_host.py` sends it over SSH stdin to the start command (`start_env` of the cloudflared `[[app]]` in `d01/host.toml`), and `cloudflared.sh` hands it to compose as `TUNNEL_TOKEN` in the environment. `up`, `restart` and `refresh` refuse without it, before anything is stopped; `down`, `update`, `logs` and `verify` need none. Its start is `refresh` (pull, then `up -d`), and `verify` waits for the container to be healthy (a tunnel connection). host-maintenance's weekly redeploy job (`runner/redeploy.py`) runs that start with the token read from OpenBao at use, so image updates land each week (asyla #2419). To redeploy or rotate by hand, from the workstation:
```bash
cd ~/local/asyla && python3 core/tools/credentials.py exec D01_TUNNEL_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d01 build --only apps --app cloudflared --apply
```
The Cloudflare API key is `D01_CF_API_TOKEN`, used from the workstation by external-access's scripts; the account ID is `ACCOUNT_ID` in external-access `scripts/push-tunnel-ingress-d03-caddy.py`. `/mnt/docker/cloudflared/.env` is no longer read; `cloudflared.sh` warns if it still holds a `TUNNEL_TOKEN=` or `CLOUDFLARE_API_TOKEN=` line.

## Files

- **docker-compose.yml**: cloudflared service definition
- **apps.yml**: Single source of truth for hostnames and services (used by both API and config-file flows)
- **cloudflared.sh**: Management (up/down/logs/pull), same pattern as apps/media/media.sh
- **setup-tunnel-api.py**: Full automation via Cloudflare API (tunnel, ingress, DNS, Access app for login)
- **generate-config.sh**: Generates local config.yml from apps.yml (for config-file mode)
- **.env.example**: A note only: d01 keeps no `.env` for cloudflared
- **README.md**: This file

## Full tunnel automation (API) – legacy

The live tunnel is managed with external-access `scripts/public-hostname.py` (see Adding Apps). `setup-tunnel-api.py`
is legacy: it creates or updates the tunnel, pushes the whole ingress from `apps.yml`, syncs DNS CNAMEs and the Access
app. It takes `CLOUDFLARE_ACCOUNT_ID`, `CLOUDFLARE_ZONE_ID` and `CLOUDFLARE_API_TOKEN` from the environment only; no
file on d01 holds them (asyla #2407). An API token for it needs:
   - **Account** → Cloudflare Tunnel → Edit
   - **Zone** → DNS → Edit
   - **Account** → Access: Apps and Policies → Edit (so the script can create the Access app for login)
   ([Create token](https://dash.cloudflare.com/profile/api-tokens); see [Create a tunnel (API)](https://developers.cloudflare.com/cloudflare-one/networks/connectors/cloudflare-tunnel/get-started/create-remote-tunnel-api/).)

If it prints a `TUNNEL_TOKEN=...` line, that token goes into OpenBao as `D01_TUNNEL_TOKEN`, never a file; then
redeploy as above.

The script also creates or updates a **Cloudflare Access** application for hostnames with `access: true` in `apps.yml`, so visitors must log in (e.g. One-time PIN or Google) before reaching the app.

## Quick Start (manual token)

1. **Get tunnel token** from Cloudflare Zero Trust dashboard (create a new tunnel for d01 or use an existing one).
2. **Store it in OpenBao** as `D01_TUNNEL_TOKEN` (asyla hub credentials capability); no `.env` on d01.
3. **Start cloudflared** from the workstation with the redeploy command above (`build_host.py ... --app cloudflared
   --apply`). `cloudflared.sh up` run by hand on d01 refuses without the token in its environment.
4. **Verify** on d01: `~/scripts/d01/apps/cloudflared/cloudflared.sh verify` (running and healthy, which
   needs a tunnel connection).

## Automated hostnames (config file) – no manual dashboard entries

To define all hostnames from `apps.yml` so you don’t add each one by hand in the dashboard:

1. **Create the tunnel once** in Zero Trust → Networks → Tunnels → Create tunnel → name it (e.g. `d01`). Choose **Cloudflared** as installer; copy the credentials JSON and save it in this directory as `credentials.json`. Note the tunnel UUID (in the JSON or in the dashboard URL).
2. **Set TUNNEL_ID** in `.env`: `TUNNEL_ID=your-tunnel-uuid`
3. **Generate config** from `apps.yml`: `./generate-config.sh` (writes `config.yml`).
4. **Start** (creates networks automatically, detects config mode):  
   `./cloudflared.sh up`
5. When you add or change apps in `apps.yml`, run `./generate-config.sh` again and restart:  
   `./cloudflared.sh up`

Add `config.yml` and `credentials.json` to `.gitignore` (they contain secrets).

## Protecting apps with Cloudflare Access

The tunnel exposes hostnames (e.g. sonarr.asyla.org, radarr.asyla.org); those apps have little or no built-in auth. **If you use the API automation** (above), the script creates an Access application and an “Allow authenticated” policy for hostnames with `access: true` in `apps.yml`. Otherwise, you can add Access manually:

1. In **Zero Trust** → **Access** → **Applications** → **Add an application**.
2. Choose **Self-hosted**.
3. **Application name**: e.g. `d01 media apps`. **Session Duration**: as you prefer (e.g. 24 hours).
4. **Application domain**: Add each hostname you want to protect, e.g.:
   - `sonarr.asyla.org`
   - `radarr.asyla.org`
   - `overseerr.asyla.org`
   - `jackett.asyla.org`
   - `transmission.asyla.org`
   You can create one Access application with multiple hostnames (add each under the same policy) or one application per hostname.
5. **Identity providers**: Enable at least one (e.g. **One-time PIN** for email, or Google/GitHub). Save.
6. **Policy**: Add a policy that defines who can reach the app (e.g. “Allow” for your email, or a group). Save.

After that, visiting any of those URLs from the internet will show the Cloudflare Access login; only after auth does the request go through the tunnel to the service. The `access: true` entries in `apps.yml` indicate which apps are intended to be protected this way.

## Adding Apps

**On the live d01 tunnel, publish one name with external-access, not `setup-tunnel-api.py`:**
`TUNNEL_ID=<d01 tunnel id> scripts/public-hostname.py add --host <name> --like sonarr --service http://<container>:<port>`
from `asyla/projects/external-access` on the workstation (dry run first, then `--apply`). It adds the ingress rule,
the DNS record and the name in the `d01 media` Access app, and changes nothing else. `setup-tunnel-api.py` would
publish every `apps.yml` entry (homebridge, cameraui and duplicati are deliberately not public) and replace the
whole tunnel config and the Access app's settings. Still add the name to `apps.yml`, which records what is public.

When you add an app that should be exposed via the tunnel:

1. Ensure the app’s compose uses a network that cloudflared is attached to (e.g. `media_net`), and add that network to cloudflared’s `networks` in `apps/cloudflared/docker-compose.yml` if needed.
2. Add the app to `apps.yml` (hostname, service name, port).
3. **If using API automation (legacy):** `setup-tunnel-api.py`, with the three `CLOUDFLARE_*` values in its environment (above); prefer external-access `public-hostname.py`.
4. **If using manual token mode:** add the Public Hostname and DNS CNAME in the Cloudflare dashboard.
5. **If using config file mode:** run `./generate-config.sh` and restart cloudflared with the config override.
6. Restart cloudflared if you changed docker-compose or config.
