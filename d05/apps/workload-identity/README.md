# workload-identity (d05)

The server's side of theOrg's SPIRE: it gives hosts a certificate, and their containers an identity that OpenBao
accepts in place of a stored secret. asyla ticket #1745. Every host's side, d05's own too, is
[`workload-identity-agent`](../workload-identity-agent/README.md), and the two belong together: the settings
(`host-certificate.conf`, with the pin of the hostid image), `lib.sh`, the firewall and the pull helper are there.

| Container | What it does |
| --- | --- |
| `hostid-issuer` | Signs the hosts' certificates. The CA's key is in d05's TPM. Keeps the record of hosts in the volume `hostid-state` |
| `hostid-controller` | Reads the holder table each minute and tells the server who gets which identity. No network |
| `spire-server` | SPIRE's server. The agents come to 8081 (mutual TLS) |
| `spire-oidc` | The keys that OpenBao checks identities with |

| File | From |
| --- | --- |
| `compose.yml`, `reenrol.sh`, `smoke/smoke.sh`, `spire/server.conf`, `spire/oidc.conf` | theOrg/workload-identity `main` `08d7fb6e`, unchanged |
| `hostid/spiffe-roles.json` | theOrg/secrets-vault `main` `01c2c87e`, `policies/hubs/spiffe-roles.json`, unchanged: the holder table |
| `hostid/image-digests.json` | asyla: the empty table a new d05 starts with ([Holders](#holders)) |
| `ca/ek-ca.crt` | The hypervisors' TPM authorities: `/var/lib/swtpm-localca/issuercert.pem` of vmh01 and of vmh02, certificates only. `up` places it as `ca/ek-ca.pem`, the name that theOrg's files read |
| `workload-identity.sh` | asyla |

There is no secret in this stack. The only value it is sent is the theorg-registry pull token, for the hostid image.

## Switches

On d05, as the user `docker`, in `~/scripts/d05/apps/workload-identity`. From the workstation, `verify` and `status` with
`scripts/app_switch.sh d05 workload-identity ...`. A deploy from there is `build_host.py` ([First deploy](#first-deploy)): it alone sends `up` the pull token.

| Command | What it does |
| --- | --- |
| `./workload-identity.sh up` | Refuses, starting nothing, without `/dev/tpmrm0` or without both hypervisors in `ca/ek-ca.crt`. Then the firewall of the metrics ports, the udev rule that lets the group `tss` use the TPM, the images, the files, and the four containers in order. Restarts only those whose files changed. It also starts a container that somebody stopped on purpose |
| `./workload-identity.sh verify` | Read-only: the containers, their files, the metrics ports and the firewall |
| `./workload-identity.sh status` | The same to read, with no judgement |
| `./workload-identity.sh down` | Removes the containers. The volumes stay (`hostid-state` is the record of hosts), and so do the networks: Caddy is in one. Agents keep the identities they have until these end |
| `./workload-identity.sh holder-image add SPIFFE_ID IMAGE_ID` | [Holders](#holders): the holder may have this image too, `sha256:` and 64 digits. Waits until SPIRE has the entry, 3 minutes at most after the lock. 1 when it has not: the image stays in the file, and the same command again goes on waiting |
| `./workload-identity.sh holder-image only SPIFFE_ID IMAGE_ID` | Takes the holder's other images out. Refuses an image that was not added before. Does not wait: the controller does it within a minute |
| `./reenrol.sh show`, `approve ID...`, `approve-different-tpm HOST ID`, `approve-still-valid HOST ID` | theOrg's: which hosts wait, and the approvals. When to use which: [A rebuilt host](../workload-identity-agent/README.md#a-rebuilt-host) |

On a host that is not d05 (a replica), `up` places files and fetches images, and starts nothing.

## First deploy

1. `ca/ek-ca.crt` has both certificates. A hypervisor makes its own with its first virtual TPM, so before that
   there is none to take. Read that one file over SSH, add it, and commit.
2. d05 has its TPM: `ls -l /dev/tpmrm0`.
3. From the workstation, with the operator's approval. It starts the server's side, and the agent's app ends with
   "not enrolled":

   ```bash
   cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d05 build --apply --only apps --app workload-identity --app workload-identity-agent
   ```

4. **Then Caddy**: internal-access `hosts/d05`, with the block for `spiffe.asyla.org`, and the name in DNS, LAN only. Not before
   step 3: Caddy joins the network `workload-identity-edge` at 10.213.5.10, and `up` makes that network, with its
   fixed addresses. The hosts, the agents and OpenBao come through this Caddy, so nothing can be enrolled before it answers:

   ```bash
   curl -fsS https://spiffe.asyla.org/host-certificates/v1/ca
   ```

5. Enrol d05, then d06: [First deploy of a host](../workload-identity-agent/README.md#first-deploy-of-a-host), from its step 3 on d05.
6. `smoke/smoke.sh --server`.

## When d05 was rebuilt

[A rebuilt host](../workload-identity-agent/README.md#a-rebuilt-host) is the list. This is its step 2. A new d05 has a new TPM and an empty
`hostid-state`: a new CA, and no record of any host. **Every holder on every host is without its login until its host is approved again**:
884 seconds in theOrg's test, approved as soon as it was possible. Say so before you start.

1. `up` has run (the build does it), and `./workload-identity.sh verify` passes.
2. Caddy comes after that, also here: deploy internal-access to d05, and check the address in [First deploy](#first-deploy), step 4.
3. Read the TPM's value **on each host with an agent**, d05 too, over your own SSH, with `./host-certificate.sh tpm` in
   `workload-identity-agent`. Record each one on d05:

   ```bash
   docker exec workload-identity-hostid-issuer-1 /hostid record-tpm HOST TPM
   ```

4. On d05: `../workload-identity-agent/workload-identity-agent.sh enrol`. The other hosts ask by themselves, within 5 minutes.
5. From 12 minutes after the last one's first request: `./reenrol.sh show`. Every line has to say `same TPM as recorded`. Then `./reenrol.sh approve ID...` with
   the ids of the last line, `approvable:`. The other hosts take their certificate at their next timer run.
6. `hostid/image-digests.json` on d05 is the repo's empty table again, so no holder's image is checked. Put the
   holders' images back in ([Holders](#holders)). For `emporia-collector` the next deploy with d06's observability `deploy_role.py` does it. By hand:
   the first command on the holder's host, with the image's name exactly as its compose file has it, and the second on d05 with the id that it prints.

   ```bash
   docker image inspect -f '{{.Id}}' IMAGE
   ./workload-identity.sh holder-image add spiffe://theorg.asyla.org/HOST/STACK/SERVICE IMAGE_ID
   ```

7. On with the timer, the checks and the old TPM's volume: steps 6 to 8 of the list. Only d05's timer is gone, not the others'.

**d05 with a new TPM and its old disk** is less: the issuer makes a new CA by itself, and the other hosts renew with no approval. Only d05 is enrolled,
and approved with `approve-different-tpm`.

**`hostid-state` is lost or damaged and the rest is not:** the issuer refuses to start and says so in its log. First make sure that it is really lost,
and not a wrong path or a disk that is not mounted. Then, with the operator's approval:

```bash
./workload-identity.sh down
docker volume rm workload-identity_hostid-state
sudo rm /mnt/docker/WorkloadIdentity/ca/devid-ca.pem
./workload-identity.sh up
```

Then steps 3 to 6 above. d05's timer is still there and asks by itself, so step 4 is not needed.

**d05's TPM may have been copied, or the CA's key is to go at once:** DEPLOY.md, "A copy alert" and "The host CA"
(`docker exec workload-identity-hostid-issuer-1 /hostid replace-ca`). Then `./host-certificate.sh run` on d05, and on the other hosts. No approval is needed.

No vzdump of VM 105 or 106 and no snapshot rollback: [why](../workload-identity-agent/README.md#a-rebuilt-host).

## Ports and monitoring

| Port | What | Who may reach it |
| --- | --- | --- |
| 8081 | SPIRE's server | The hosts with an agent |
| 9987 | Metrics of the issuer and the controller | d06 (Prometheus) and d05 itself |
| 9988 | Metrics of SPIRE's server | The same |

The metrics have no password and no TLS. `up` puts in the firewall before a container starts; it is
[the agent's app's](../workload-identity-agent/README.md#ports-and-monitoring). From a third machine each of these has to fail:
`curl -sS -m 5 http://10.0.0.64:9987/metrics`, and 9988, and 9989.

Nothing of this goes through a tunnel. `spiffe.asyla.org` is d05 itself, on the LAN only. Who can change Caddy's block, its certificate or
this name's DNS can be any service to OpenBao.

theOrg's observability on d06 has the scrape jobs `workload-identity-issuer`, `-server`, `-agent` and `-endpoints`, and the alerts. Add them only after the
stack answers: a target that does not is an alert. Each alert's text says what to do.

## Holders

A holder is a container that may have an identity. theOrg says which, in secrets-vault's `policies/spiffe.toml`.

- **The table.** Copy the rendered `policies/hubs/spiffe-roles.json` from its `main` to `hostid/`, with its new checksum and revision (as for
  [a new pin](../workload-identity-agent/README.md#a-new-pin)), and run `up`. No restart: the controller reads it each minute.
- **The image.** `/mnt/docker/WorkloadIdentity/hostid/image-digests.json` maps an identity to the ids of the images it may have, as
  `docker image inspect -f '{{.Id}}' IMAGE` prints them on the holder's host. **The script that updates a holder changes this file on d05, and nobody
  else does**: `holder-image add` with the new image, then it updates the holder, then `holder-image only`, which takes the old one out. For
  `emporia-collector` that is d06's observability `deploy_role.py`; for `mail-relay`, d06's communications `relay_holder.py`
  (asyla #1861); for living-ops' `collector` and `oauth2-proxy`, d06's living-ops `living_ops_holder.py` (asyla #1948). The holder's host has a new entry some 10 s after SPIRE's server.
  A holder's first image in the file shuts out every other image, the running one too. `up` writes the file only if it is
  missing, because the repo's empty table would take the check off every holder. `status` says when the two differ, which is normal.
  A holder that is not in the file gets its identity by its compose labels alone. One that follows `latest` cannot be in it: pin it by digest first.
- **The socket.** The holder's compose file mounts the volume `workload-identity-agent-socket` (external) at `/run/spire/agent/public`, read-only.

`alert-relay` and `mail-relay` deliver the alerts about this stack (DEPLOY.md, "Holders"), so each moves only after an alert
path that needs no OpenBao has been shown to work with d06's identity gone: d03's monitor of the status entry
`alert-path-drill-d06`, drilled by `d06/apps/observability/theorg/alert_path_drill.sh` (asyla #1849). That drill passed on
2026-12-05; `alert-relay` moves with asyla #1849 (part 2), and `mail-relay` after it, with asyla #1861.

## A new pin

[The agent's README](../workload-identity-agent/README.md#a-new-pin) has it for both apps. `HOSTID_IMAGE` is in
`../workload-identity-agent/host-certificate.conf`, and nowhere here.

## Never backed up

There is no `backup` switch here, on purpose, so `docker/backup_all.sh` passes this app by.

- SPIRE's private keys are in memory, new at each start. The CA's key is in d05's TPM.
- `hostid-state` holds which hosts there are and which certificates are current. An old copy would bring back what was retired since. A lost
  one is made again, with a person who looks at each host ([above](#when-d05-was-rebuilt)).
- Everything else is in this repo, but for `image-digests.json`, which the holders' deploys write.

So no backup of the TPM's volume on the hypervisor either: a copy of it is a copy of d05, with the CA's key.

## Removing it

Give every holder another way to its secrets first, and have theOrg turn the SPIFFE logins off in secrets-vault. Take the scrape jobs out of
d06's observability, and these hosts out of the monitor. Remove [the agent's app](../workload-identity-agent/README.md#removing-it) on every other host, then on d05:

1. In `../workload-identity-agent`: `./host-certificate.sh remove`, then `./workload-identity-agent.sh down`.
2. Take the site block and the network `workload-identity-edge` out of internal-access `hosts/d05`, and deploy it.
3. `./workload-identity.sh down`, then `../workload-identity-agent/workload-identity-agent.sh firewall-remove`.
4. The volumes and networks of both projects:

   ```bash
   (cd ../workload-identity-agent && docker compose --env-file host-certificate.conf -f compose.yml down -v)
   TPM_GROUP_ID=0 docker compose --env-file ../workload-identity-agent/host-certificate.conf -f compose.yml down -v
   ```

5. `sudo rm /etc/udev/rules.d/60-asyla-tpmrm.rules && sudo udevadm control --reload-rules`. No switch does this. The device goes back to root at the next boot.
6. `sudo rm -r /mnt/docker/WorkloadIdentity`, and `rm ../workload-identity-agent/host-certificate.env`, which the updater never deletes. Then the DNS name, the two `[[app]]`s in `host.toml`, and the directories here.

## Tests

`scripts/tests/test_workload_identity_files.sh` and `test_workload_identity_sh.sh`, offline. The rehearsal on a fresh test01 with a real virtual TPM:
`scripts/tests/test_workload_identity_test01.sh`, whose first lines say what it needs.
