# Homebridge on d01

Homebridge runs on d01 with **host network** (required for mDNS/HomeKit discovery). The web UI is exposed via a small proxy container so the cloudflared tunnel and internal proxy can reach it. Access is protected by **Cloudflare Access**.

- **URLs:** `https://homebridge.asyla.org` (Homebridge UI, port 8581), `https://cameraui.asyla.org` (Camera UI, port 8181).
- **Image:** [homebridge/homebridge](https://github.com/homebridge/homebridge/wiki/Install-Homebridge-on-Docker) (official; migrated from oznu/homebridge)
- **Storage:** `${DOCKER_DL}/homebridge` → `/homebridge` in container (config, plugins, etc.)

## Commands

```bash
~/scripts/d01/apps/homebridge/homebridge.sh up      # start
~/scripts/d01/apps/homebridge/homebridge.sh down    # stop
~/scripts/d01/apps/homebridge/homebridge.sh logs     # follow logs
~/scripts/d01/apps/homebridge/homebridge.sh refresh # pull latest images and start
~/scripts/d01/apps/homebridge/homebridge.sh update  # pull latest images only (then up or restart)
```

## Backup

`homebridge.sh backup` mirrors the app directory to `${DOCKER_D1}/homebridge/mirror` every night
(host-maintenance); history is the NAS's snapshots. Homebridge writes the HomeKit pairing files in
`persist/` as root with mode `0600` (since 2.5.1), so the backup first makes the `docker` user the
owner of any file it cannot read outside the excluded directories (`sudo -n chown`; the mode does not
change). Without that, every
backup from 2026-12-01 to 2026-12-14 ended in rsync exit 23 (asyla #2236). host-maintenance also
skips Homebridge's updates while there is no recent good backup.

Test: `scripts/tests/test_homebridge_backup.sh`.

## First-time setup

1. Ensure **cloudflared** and **internal-access** are running (they attach to `homebridge_net`). Start homebridge so the proxy is on `homebridge_net`.
2. Run `homebridge.sh up`.
3. Run **setup-tunnel-api.py** in the cloudflared app dir so `homebridge.asyla.org` gets tunnel ingress, DNS, and Cloudflare Access.
4. Restart cloudflared if it was already running when you added the app.

## Migration from original

The original `docker/homebridge.sh` used:
- **Image:** oznu/homebridge:latest (replaced with homebridge/homebridge:latest)
- **Volume:** `${DOCKER_DL}/homebridge` → `/homebridge` (same: whole app dir)
- **Network:** host (same; required for Avahi/mDNS and HomeKit)
- **Env:** TZ, ENABLE_AVAHI=1 (same)

Ports on the host: 8581 (Homebridge UI → homebridge.asyla.org), 8181 (Camera UI → cameraui.asyla.org), 51956 (Homebridge HAP service).
