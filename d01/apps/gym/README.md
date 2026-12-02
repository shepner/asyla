# gym on d01

A private static site with videos at `https://gym.asyla.org` (asyla #1728). **LAN and WARP only.** It has no accounts:
whoever reaches it can see everything on it. So it gets no entry in cloudflared's `apps.yml`, no tunnel ingress, no
public DNS.

This folder holds only how the container runs. What it serves, and the server, come from elsewhere:

- **Server and settings:** `/mnt/docker/gym/app/server.py` and `/mnt/docker/gym/site.env` (one line,
  `GYM_SITE_DIR=<the site's folder on this host>`), shipped from the workstation by a push script kept with the site's
  own sources (named in asyla #1728). Never add either to this repo. Without them `gym.sh` refuses to start.
  `server.py` uses the standard library only and runs in the stock `python:3.13-alpine`; nothing is built.
- **Site (read-only):** the folder in `GYM_SITE_DIR`, at `/site`. Nothing here writes to it. A changed site needs no restart.
- **State:** `/mnt/docker/gym/state`, the only writable path.
- **Backup:** all of `/mnt/docker/gym` (server, settings, state) to `/mnt/nas/data1/docker/gym/mirror`, so a rebuilt host
  gets everything back with `restore`.
- **Network:** `d01_internal`, container `gym`, port 8080, not published. Caddy is in `asyla/projects/internal-access`
  (`hosts/d01/Caddyfile`); the name is a Pi-hole CNAME to `d01.asyla.org`.

```bash
~/scripts/d01/apps/gym/gym.sh up verify        # start and check
~/scripts/d01/apps/gym/gym.sh restart verify   # after a new server.py or site.env
~/scripts/d01/apps/gym/gym.sh backup           # run once right after the first start: a rebuild needs a mirror
```

- **Not running after a reboot:** if Docker started before the site's share was mounted, the container does not start
  (the folder is not made on purpose). When the share is mounted, run `gym.sh up verify`.
- **Backing out:** `gym.sh down`, remove the Caddy block and the CNAME. Keep `/mnt/docker/gym/state`.
