# identity-platform (d05)

theOrg's Keycloak (realm `theorg`, https://id.asyla.org), its keycloak-db and the openldap it
federates, moved from the Mac Mini. asyla deploys it from theOrg identity-platform `DEPLOY.md`,
"Production on d05", and `deploy/d05/compose.example.yml` at `701e893` (main, the #82 merge),
carried to `47f65add` (`47f65add39763bc3ccd086e69e4b3c571d85098a`, *Publish images* run 22377
green): keycloak and openldap in profile `restored`, and `deploy/d05/openldap-leaf.sh`; then to
`fcbed3fe` (`fcbed3febc7e65bc7afbab980d6b3868a0b3fe53`, the #85 merge, *Publish images* run 22553
green): `openldap-leaf.sh issue` takes the provisioner password on stdin only; then to merged main
`5dd8de6` (`5dd8de606a38b74c883eb7137770c37017ca8303`, the #88 merge, after #86 `a5415377` and #87
`8ff2201a`; its tree is PR #88's `bd0c6bff`): every one-shot takes its value on stdin; then to
merged main `bb456ee` (`bb456ee07d47cf9beb906d5492c92d09a7239bfc`, the #89 merge, *test* run 26060
and *Publish images* run 26059 green): keycloak-configure's read-only `check-reset-off` (DEPLOY.md
cutover step 6). From `5dd8de6` to `bb456ee` nothing under `deploy/d05/` changed but
`CUTOVER-BUNDLE.md`'s line references, and neither `scripts/keycloak_backup.sh`,
`scripts/openldap_backup.sh`, `scripts/cutover_bundle.sh` nor a `Dockerfile.*`; then to merged
main `d706369c` (`d706369c435a092948f4e86fad36f1a8a74cac51`, the #98 merge, 2026-11-22): the
explicit mail switch `KEYCLOAK_MAIL` (`on` or `off`, unset is off) and keycloak-configure's
read-only `check-mail-off` (`scripts/keycloak_realm.py`). From `bb456ee` to `d706369c` the only
change to a d05 interface is in `deploy/d05/compose.example.yml`, which adds `- KEYCLOAK_MAIL` by
name to keycloak-configure; `compose.yml` here sets it, `- KEYCLOAK_MAIL=on`, by the operator's
decision ("yes", turning on Keycloak's mail once asyla #657, theOrg's relay on d06, landed; this
replaces R3's mail off; theOrg #1097), so `configure` turns on mail and "Forgot password?" when the
relay's client record is complete ("Mail on" below). `check-reset-off` and its stdin form,
`scripts/cutover_bundle.sh`, `scripts/keycloak_backup.sh`, `scripts/openldap_backup.sh`, the
`Dockerfile.*`, `publish-images.yml` and the rest of `deploy/` did not change; `cutover_mini.py`
changed on the Mini's side only, and the bundle and manifest formats are unchanged; then to merged
main `10b25f39` (`10b25f3905dd3240cf9651773a17b8d41eb29adb`, identity-platform#112: client gitea
without PKCE; asyla #645, theOrg 1031). From `d706369c` to `10b25f39` nothing under `deploy/d05/`
changed, nor `scripts/keycloak_backup.sh`, `scripts/openldap_backup.sh` or
`scripts/cutover_bundle.sh`; `Dockerfile.cutover-bundle` changed one comment and
`scripts/keycloak_realm.py` only `NO_PKCE`, adding Keycloak client `gitea`; then to merged main
`2c9beed9` (`2c9beed9b87b48d5fd24df784bcac3c18b112afa`, the #115 merge, after #110, #113 and #114;
theOrg #1716): the keycloak-spiffe image and `deploy/d05/compose.keycloak-spiffe.yml`, the only
change under `deploy/d05/` ("Keycloak through SecretSpec (theOrg #1716)" below). From `10b25f39` to `2c9beed9` no source input of the
other five images changed: they were rebuilt with equal content (equal image config; only `.pyc`
bytecode in keycloak-configure and apt logs in cutover-bundle differ, read 2026-12-05).
theOrg's four images, the cutover-bundle image and keycloak-spiffe are tagged with that sha by
`publish-images.yml` on a push to main (`docker-compose.yml:438-442` at `d706369c`); at `2c9beed9`
all six were read present in the registry (2026-12-05); the two upstream digests did not change.
Then `IDENTITY_PLATFORM_TAG` to merged main `e2f17119` (`e2f1711931876a0d6c9176319a07adfbdfa4ddfc`,
the #116 merge; theOrg #1891): keycloak-backup's `keycloak_backup.sh` takes a socket `PGHOST` (a
directory) with no password ("keycloak-db's password (theOrg #1891)"), keycloak-configure differs
only in comments, and openldap, openldap-backup and keycloak-spiffe are equal (registry read
2026-12-06, amd64 layers and config); `compose.example.yml` took the no-password form `compose.yml`
already had. keycloak-spiffe and the cutover bundle stay pinned at `2c9beed9`: keycloak-spiffe's
content is equal, and a new digest would need `keycloak_holder.py deploy`; d05's cutover is done.
Then `IDENTITY_PLATFORM_TAG` to merged main `cb177851` (`cb177851f7f7fab9957650f732655fa883970b40`,
the #119 merge; theOrg #1634, asyla #1948): keycloak-configure's `scripts/keycloak_realm.py` adds
Keycloak client `living-ops` (redirect `https://living-ops.asyla.org/oauth2/callback`) and writes,
once, its oauth2-proxy cookie secret; `configure` (below) is what applies both. From `e2f17119`
to `cb177851` nothing under `deploy/d05/` changed, and no source input of the other images either
(their Dockerfiles, `keycloak_backup.sh`, `openldap_backup.sh`, `config/bootstrap.ldif`, the
keycloak-spiffe sources; `git diff --stat`, read 2026-12-08); they were rebuilt by publish-images
run 35400. The four tags were read in the registry on 2026-12-08, each an OCI index:
keycloak-configure `sha256:8c88f1ef…3b02b`, openldap `sha256:aaebf822…0d699`, openldap-backup
`sha256:06b7d901…5906d`, keycloak-backup `sha256:7746e159…7cf`. keycloak-spiffe and the cutover
bundle stay at `2c9beed9`.
Since theOrg #1031 keycloak-configure has **its own pin**, tag and digest, in `compose.yml` and as
`KEYCLOAK_CONFIGURE_IMAGE` in `identity-platform.sh` (a test compares them): `da1d0ca0`
(`da1d0ca01dd8751f996cdaac9b76de941215da21`, PR 120's merge). `IDENTITY_PLATFORM_TAG` stays at
`cb177851` for openldap and the two backup images, so a change of the realm's settings recreates
no container and the nightly backup needs no new image. From `cb177851` to `da1d0ca0` the one file
that differs in the image, compiled bytecode aside, is `keycloak_realm.py` (registry read
2026-12-13): it sets how long a sign-in lasts ("Deploying the sign-in length" below).
`IDENTITY_PLATFORM_TAG_OVERRIDE` does not move this pin.
Then **every** theOrg image here to merged main `e9eb3598`
(`e9eb3598889a2cd0393c151762bcb827ef6e95ac`, the #124 merge, 2026-12-15; asyla #2395): the builds
at `cb177851`, `da1d0ca0` and `2c9beed9` left the registry, so `IDENTITY_PLATFORM_TAG` (openldap,
keycloak-backup, openldap-backup), `KEYCLOAK_CONFIGURE_IMAGE` (with `compose.yml`), keycloak-spiffe
(`compose.keycloak-spiffe.yml`) and `CUTOVER_BUNDLE_COMMIT` all moved to it. From those pins to
`e9eb3598` nothing under `deploy/d05/` changed, nor any image's source input (the Dockerfiles,
`config/bootstrap.ldif`, `keycloak_backup.sh`, `openldap_backup.sh`, `keycloak_realm.py`,
`catalog.py`, `directory.py`, `keycloak-spiffe/`, `cutover_bundle.sh`; `git diff --stat`, read
2026-12-20); PRs 121-124 changed Dex clients and `publish_images.sh`, none of it on d05. The images
are rebuilds, so the realm needs no `configure`; keycloak-spiffe's digest is new, so its deploy is
`keycloak_holder.py deploy`. The registry's lead-manifest digests at `e9eb3598` (read 2026-12-20):
keycloak-configure `sha256:a55d6bd4…2f19`, keycloak-spiffe `sha256:481aeb64…6f2`, openldap
`sha256:c9e668c9…051e`, openldap-backup `sha256:3fb34847…98a`, keycloak-backup
`sha256:d2f1e00c…0d60e`, cutover-bundle `sha256:44e0bbdb…5696`.
Since asyla #2466 (2026-12-22) all but the cutover bundle are pinned by theOrg's date-time tag, the
build's UTC time (`YYYYMMDDhhmmss`), and theOrg's Renovate moves the pins ("A new theOrg build"
below). So this history ends here; the pins themselves say what d05 should run.

This folder is **M1** (agreed with theOrg): `up` creates the two networks, pulls the six images
(keycloak-spiffe in place of upstream keycloak, which compose.yml still names),
places theOrg's root CA, reports on the openldap leaf, and starts **keycloak-db alone**. openldap
and keycloak first start at the M5 cutover (DEPLOY.md steps 5-6), after a restore into empty
targets; `configure` runs keycloak-configure after them (behind the cutover marker gate below),
then `check-reset-off` checks the realm's password reset is off and `check-mail-off` that mail is
off (before configure too, without the realm),
and `restore` refuses and points at `restore-openldap` and `restore-keycloak`. The cutover
bundle's switches, the two restores, `start-openldap` / `start-keycloak`, `configure`,
`check-reset-off`, `check-mail-off`, `count-check` and `cutover-done` are M5's switches ("Cutover bundle (M5 G2)"), and
`rollback-stop` / `rollback-reset` stand d05's copy down and clear it after a rollback to the Mini
("Rollback inside the Mini's window (M5)"). Once `cutover-done` exists (on d05,
never a replica), `up` starts keycloak-db, openldap and keycloak together (openldap with no
password: "openldap's passwords (theOrg #1891)"), and `verify` checks all three, and that keycloak runs through
SecretSpec ("Keycloak through SecretSpec (theOrg #1716)"). The ops
one-shots (backups, keycloak-configure) are never started by `up`.

- `compose.yml`: the example with both networks external, every secret passed by name only,
  `KC_BOOTSTRAP_ADMIN_*` left out, keycloak and openldap in profile `restored` (as the example),
  and keycloak-configure's settings filled in (its header lists each change). After the M5 cutover
  every compose command needs `COMPOSE_PROFILES=restored` (DEPLOY.md); M1 never sets it.
- `compose.keycloak-spiffe.yml`: asyla's, written from theOrg identity-platform `2c9beed9`
  `deploy/d05/compose.keycloak-spiffe.yml` (unchanged to `e9eb3598` but for `KC_BOOTSTRAP_ADMIN_*`)
  with two asyla changes, each said in its header:
  `KC_BOOTSTRAP_ADMIN_USERNAME` and `KC_BOOTSTRAP_ADMIN_PASSWORD` left out (as `compose.yml`), and
  the image pinned by its own date-time tag and index digest, not by `${IDENTITY_PLATFORM_TAG}`. It replaces keycloak's image and environment
  (`environment: !override`: `compose.yml`'s list without `KC_DB_PASSWORD`, plus `OPENBAO_ADDR`,
  `OPENBAO_SPIFFE_ROLE`, `OPENBAO_CACERT` and `KEYCLOAK_SECRETSPEC_PROFILE`), adds `init: true` and
  mounts the external volume `workload-identity-agent-socket` read-only. `identity-platform.sh`
  names it after `compose.yml` on every compose call (`COMPOSE_F`), so no call here creates keycloak
  from `compose.yml` alone.
- `keycloak_holder.py`: runs on the workstation; puts keycloak's image id on d05's
  `hostid/image-digests.json` for its SPIFFE identity, and is keycloak's deploy (`add`, the build,
  `only`; "Keycloak through SecretSpec (theOrg #1716)"). Its docstring has the step-by-step commands.
- Networks (created by `identity-platform.sh up`, idempotent; an existing one with other settings
  is refused, never changed, its IPAM compared whole): `identity-platform-net` 10.213.5.64/26,
  gateway .65, and `identity-platform-edge`
  10.213.5.0/29, `--internal`, gateway .1, ip-range .4/30 (Caddy at .2 from internal-access
  hosts/d05, Keycloak at .3).
- `theorg-v2-root.crt`: theOrg's root ("theOrg-v2 Root CA", expires 2036-08-29), copied from
  internal-access `hosts/d03/upstream-ca/theorg-v2-root.pem`. `up` checks its SHA-256
  (`CD:39:...:87:D3`, also keycloak-configure's `KEYCLOAK_CA_FINGERPRINT`) before placing it at
  `/mnt/docker/IdentityPlatform/ca/root_ca.crt`, and refuses on a mismatch.
- openldap leaf: `/mnt/docker/IdentityPlatform/openldap-tls/{ldap.crt,ldap.key,ca.crt}`. `up` and
  `verify` only report it (missing is a warning, never fatal) and never issue.
  - `openldap-leaf.sh`: a byte-identical copy of theOrg identity-platform
    `deploy/d05/openldap-leaf.sh` at `2c9beed9`, unchanged since `fcbed3fe` (git blob `1fae6b5c1c598e76e586899fca9250781825aea4`,
    SHA-256 `2ea98d896a8c6085ea30f539883c33a543204fe994e231ef8663f2ff740681b1`). Never edit it
    here; a new version is a new copy and a new provenance line. It needs util-linux `flock` on the
    host (d05: util-linux 2.41.5, read 2026-11-14) and pulls `smallstep/step-cli:0.30.2` (pinned by
    digest in the script) from Docker Hub on its first run.
  - `leaf-issue`: networks, the checked root CA, `openldap-tls`, then `openldap-leaf.sh issue`
    (a 24h leaf from step-ca's JWK provisioner `ldap`). Before openldap's first start: osixia
    self-signs when the files are missing. It reads step-ca's `ldap` provisioner password
    (`secret/v2/certificate-management/step-ca/provisioners/ldap`, field `password`) as one line on
    its own stdin, into an unexported variable, and writes it with bash's builtin `printf` into a
    pipe to `openldap-leaf.sh issue`, which hands it to `docker run -i` on the container's stdin
    (no `-e`); the variable is unset after that run. The value is never in an environment, an argv,
    a file or a log. Refused (exit 3, no docker call, no status write) when
    `LDAP_PROVISIONER_PASSWORD` is set in its environment at all (even empty), when stdin is a
    terminal, when the line read is empty, and when another switch is given with it; refused over a
    valid leaf (openldap-leaf.sh, exit 3) and on a replica. It is in no `host.toml` `start_env` (a
    start runs `up`, which must never get it): the operator runs the leaf switches from the
    workstation with `scripts/app_switch.sh`, which runs one switch over one ssh with ssh's stdin
    passed straight to the app script and nothing exported on the host. With a VAR it reads that
    one value from its own environment (the credentials capability puts it there), unsets it before
    any child runs (so neither ssh nor the remote shell inherits it) and writes it with builtin
    `printf` to ssh's stdin; it allows only the switches and the one VAR in this app's `switch_env`
    in `d05/host.toml`. The leaf lives 24 hours, so the schedule is installed right after the first
    issue, in the same sitting:

    ```
    cd ~/local/asyla && python3 core/tools/credentials.py exec LDAP_PROVISIONER_PASSWORD -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform leaf-issue LDAP_PROVISIONER_PASSWORD
    cd ~/local/asyla && projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform leaf-schedule-install
    ```

    `leaf-schedule-status`, `leaf-renew` and `leaf-schedule-remove` run the same way, with no VAR.
  - `leaf-renew`: `openldap-leaf.sh renew`, no secret (refused when `LDAP_PROVISIONER_PASSWORD` is set): renews at half
    life over mTLS with the current leaf and reloads slapd when openldap runs. Not on a replica.
  - The schedule (theOrg DEPLOY.md item 13: every 3 hours): `identity-platform-leaf-renew.timer`
    (`OnCalendar=*-*-* 00/3:17:00`, `Persistent=true`, up to 5 min random delay) and its oneshot
    service (a template: `User=` and `ExecStart=` filled in at install; `RequiresMountsFor=/mnt/docker`,
    where the leaf and the status file live), both here. Not installed by
    `up`, a build or the updater: `identity-platform.sh leaf-schedule-install` installs and enables
    them (sudo), once the operator has approved the exact schedule and after `leaf-issue`;
    `leaf-schedule-status` (read-only) and `leaf-schedule-remove`. The service runs this folder's
    `identity-platform.sh`, which the 02:30 updater keeps at master. The updater does not touch the
    installed units: after a change to either template here (`identity-platform-leaf-renew.service`
    or `.timer`) reaches d05, re-run `leaf-schedule-install` (the command above). It is idempotent:
    it installs only a unit that differs, daemon-reloads only then, and enables the timer.
  - Status: every `leaf-issue` and `leaf-renew` past their refusals writes
    `/mnt/docker/IdentityPlatform/leaf-status.json` atomically (a temp file, then `mv`; a failed
    write fails the switch): `time` (UTC, `...Z`, which host-maintenance's `parse_iso`,
    `datetime.fromisoformat` on Python 3.12, reads), `action`, `result` (ok, fail or refused),
    `exit`, `not_after` (the leaf's), `issued_ok` (the last successful issue; `leaf-schedule-install`
    needs it) and `problems`: none when ok; on a failure one problem `leaf`, `warn` (a work item)
    while the leaf has 6 hours or more left, `urgent` when it has less, has expired or cannot be read.
    A `leaf-issue` that `openldap-leaf.sh` refuses (exit 3: a valid leaf already there, or its lock
    held) is `refused` and keeps the previous file's problems unchanged: no new work item. No
    secret is in it. host-maintenance alerts on it through its `[[status]]` entry
    `identity-platform-leaf` (`config/maintenance.toml`, `max_age_minutes = 200`), which is there
    commented out until the first `leaf-issue` and `leaf-schedule-install`, because a missing file
    alerts as urgent; uncommenting it is a host-maintenance change approved with those steps.
- No secret is in any file, here or on the host. The workstation resolves them from OpenBao at
  use, and the switches take them on ssh stdin (`d05/host.toml` `switch_env`). `start_env` is
  empty (theOrg #1891, below): `up` and a deploy take no value. `IDP_KEYCLOAK_DB_PASSWORD` goes
  only to `init-db`, once, for an empty keycloak-db data dir ("keycloak-db's password (theOrg
  #1891)"); `IDP_LDAP_ADMIN_PASSWORD` goes only to `start-openldap`'s admin bind check and
  `configure`, never to openldap ("openldap's passwords (theOrg #1891)");
  `IDP_DEPLOY_DEX_CLIENT_SECRET` goes only to `configure`, `check-reset-off` and `check-mail-off`.
  keycloak reads its database password from OpenBao by its SPIFFE identity ("Keycloak through
  SecretSpec (theOrg #1716)"), and the override's `!override` list drops the `KC_DB_PASSWORD` that
  `compose.yml` still names. No service gets a secret from compose at `up`: keycloak-db's
  `POSTGRES_PASSWORD` is gone from `compose.yml`, and only `compose.keycloak-db-init.yml`, used by
  `init-db` alone, names it. Every one-shot that takes a value (keycloak-configure) takes it on
  stdin, as theOrg's merged main since `5dd8de6` (PR #88), and the keycloak-backup runs (backup, the restores, the
  count checks) take none: they use keycloak-db's socket. openldap and the two backup images are pinned by
  `IDENTITY_PLATFORM_TAG` in `identity-platform.sh`, a date-time tag; two images have their own pin, tag and
  digest, keycloak-spiffe and keycloak-configure. Images are pulled with the theorg-registry token the
  workstation hands over at use (`pull_token_env`, as `IDENTITY_PLATFORM_REGISTRY_PULL_TOKEN`)
  through `docker-credential-identity-platform-env`, under a throwaway `DOCKER_CONFIG`.
- Data: `/mnt/docker/IdentityPlatform/{ca,keycloak-db}` in M1. The system of record stays on the
  Mini until the M5 cutover; `backup` refuses before `cutover-done` (see "Backup (M5 unit D)").
- Replica (test01 as `[replica] of = "d05"`): `images` pulls what is missing and lists keycloak-db's
  image for build_host.py's egress probe; `up` on a host not named d05 makes the networks, places
  the CA and starts keycloak-db alone. On an empty data dir it runs `init-db`'s steps itself with a
  throwaway password made at run time, never d05's; on an initialised one, a plain start with no
  value. `init-db` is refused on a replica. openldap and keycloak never start on a replica.

## A new theOrg build

theOrg's Renovate checks the registry every hour and opens one merge request here that moves the four
pins together: `IDENTITY_PLATFORM_TAG` and `KEYCLOAK_CONFIGURE_IMAGE` in `identity-platform.sh`, and
the images in `compose.yml` and `compose.keycloak-spiffe.yml` (theOrg #2404). It never merges.

1. The tag is the build's UTC time, so what is new is theOrg identity-platform's `main` between the
   two times. The weekly rebuild has no new commits, only newer base images. If `deploy/d05/` changed, carry that into the files here in the same merge request. If
   `scripts/keycloak_realm.py`, `catalog.py` or `directory.py` changed what the realm gets, run
   `configure` after the deploy ("Deploying the sign-in length (theOrg #1031)" below).
2. By hand instead: the new date-time tag in all four places, with the digest the registry gives for
   keycloak-configure and keycloak-spiffe. The tests check the form.
3. Take a backup before the merge: `python3 tools/host_maintenance_run.py --task backup --hosts d05
   --apps identity-platform` in `~/local/asyla`.
4. Merge, then at once install master on d05 and run `keycloak_holder.py deploy` ("Keycloak through
   SecretSpec (theOrg #1716)", The commands). Until that deploy, `verify` and the
   nightly 03:45 backup fail. It recreates openldap and keycloak, so sign-in is down once;
   keycloak-db keeps running.
5. Check the directory's password with `check-admin-bind` (the next section), then sign in at
   https://id.asyla.org.

To go back: revert the merge, then step 4 again. The old build stays in the registry only while master
pins it or it is under 7 days old (`d04/apps/gitea/README.md`, How a pinned image is kept).

## openldap's passwords (theOrg #1891)

openldap gets neither `LDAP_ADMIN_PASSWORD` nor `LDAP_CONFIG_PASSWORD` in its compose environment,
not even by name, and runs with `KEEP_EXISTING_CONFIG=true` (`compose.yml`). The directory keeps
the passwords it holds: the restored copy's at the cutover, then whatever a rotation (theOrg's
`rotate_ldap_admin_password.py`, over ldapi) sets. `up`, `start-openldap` and a deploy pass no LDAP
value to compose; `d05/host.toml`'s `start_env` no longer names `IDP_LDAP_ADMIN_PASSWORD`.
`start-openldap` still reads it on stdin, for its admin bind check alone, and `configure` for
keycloak-configure.

- `check-admin-bind` is that bind check alone, read-only: it reads `IDP_LDAP_ADMIN_PASSWORD`'s
  value as one line on stdin (the same read and the same bind code as `start-openldap`), then runs
  `ldapwhoami -x -H ldaps://localhost:636 -D cn=admin,dc=theorg,dc=local -y /dev/stdin` in the
  running openldap through `docker exec -i`, the value on its stdin. It is not a cutover switch (no
  cutover lock, no gate, no marker) and starts, recreates or writes nothing, so it runs before or
  past `cutover-done`: after any deploy that recreates openldap, it proves the directory still
  holds OpenBao's admin password. Exit 0 on a bind; 1 on a failed bind (`ldapwhoami exited 49`:
  the directory's admin password is not OpenBao's `IDP_LDAP_ADMIN_PASSWORD`); 3, nothing done,
  when openldap is not running, with the value's name in the environment, a terminal or an empty
  read, or on a replica (openldap never runs on one, and `app_switch.sh` refuses a replica's spec);
  2 for an ARG. From the workstation, alone:

  ```bash
  cd ~/local/asyla && python3 core/tools/credentials.py exec IDP_LDAP_ADMIN_PASSWORD -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform check-admin-bind IDP_LDAP_ADMIN_PASSWORD
  ```

- Why both changes go together: osixia/openldap 1.5.0 treats every new container as a first start,
  and when the config holds the marker `docker-openldap-was-admin-password-set` (d05's does) it
  re-applies `LDAP_ADMIN_PASSWORD` and `LDAP_CONFIG_PASSWORD` to `cn=admin` and `cn=config`. With
  the names gone and no `KEEP_EXISTING_CONFIG=true`, a recreate would reset both to the image
  defaults. `KEEP_EXISTING_CONFIG=true` skips that whole block (and the TLS re-apply, which d05
  does not need: the restored `cn=config` holds its TLS settings, and `start-openldap` writes
  `dhparam.pem`). Proven by the lab identity-platform `a040ba8`, `lab/openldap-no-env`: 7 of 7.
- The accepted trade-off: on EMPTY volumes `KEEP_EXISTING_CONFIG=true` initialises the directory
  with the image default admin password and no bootstrap or TLS (that lab's check 7). The scripted
  paths never start openldap on empty volumes: `start-openldap` needs a restore first
  (`restore-openldap` or `restore-mirror`), and `up` refuses empty `openldap-data` or
  `openldap-config` past `cutover-done`. So a rebuild restores from the bundle or the nas01 mirror
  ("Rebuild from the nas01 mirror (#1101)") and needs nothing below.
- Only when no copy exists to restore, a new empty directory needs a one-off start with
  `KEEP_EXISTING_CONFIG` off and the two values given. No script does this: it is a manual step,
  **untested** (no lab has run it), and needs the operator's approval of the exact commands. First
  the leaf in `openldap-tls` (`leaf-issue`), openldap not running, and `openldap-data` and
  `openldap-config` empty. Then, on d05 in one interactive shell (`ssh -t -i ~/.ssh/docker_rsa
  docker@d05`), the value pasted at the silent `read` (from OpenBao, `IDP_LDAP_ADMIN_PASSWORD`;
  never an argv, a file or a log), no secret in the override file:

  ```
  cd ~/scripts/d05/apps/identity-platform
  export IDENTITY_PLATFORM_ROOT=/mnt/docker/IdentityPlatform
  export IDENTITY_PLATFORM_TAG="$(sed -n 's/^IDENTITY_PLATFORM_TAG="${IDENTITY_PLATFORM_TAG_OVERRIDE:-\([0-9]\{14\}\)}"$/\1/p' identity-platform.sh)"
  echo "$IDENTITY_PLATFORM_TAG"
  o="$(mktemp -d)"
  printf 'services:\n  openldap:\n    environment:\n      - KEEP_EXISTING_CONFIG=false\n      - LDAP_ADMIN_PASSWORD\n      - LDAP_CONFIG_PASSWORD\n' > "$o/init.yml"
  IFS= read -rs v
  ( export LDAP_ADMIN_PASSWORD="$v" LDAP_CONFIG_PASSWORD="$v"
    docker compose -f compose.yml -f compose.keycloak-spiffe.yml -f "$o/init.yml" --project-directory . --profile restored up -d --no-deps --wait --wait-timeout 300 openldap )
  docker compose -f compose.yml -f compose.keycloak-spiffe.yml --project-directory . --profile restored up -d --no-deps --force-recreate --wait --wait-timeout 300 openldap
  printf '%s' "$v" | docker exec -i "$(docker compose -f compose.yml -f compose.keycloak-spiffe.yml --project-directory . --profile restored ps -q openldap)" ldapwhoami -x -H ldaps://localhost:636 -D cn=admin,dc=theorg,dc=local -y /dev/stdin
  unset v
  rm -r "$o"
  ```

  The tag line must print 14 digits (it reads the pin from the script; never source it).
  The first `up` initialises the directory with the value (osixia's bootstrap and TLS); the second
  recreates openldap as `compose.yml` has it, `KEEP_EXISTING_CONFIG=true` and no value, which keeps
  that password (the lab's recreate case); `ldapwhoami` must print `dn:cn=admin,dc=theorg,dc=local`.
  The directory then holds no theOrg entries: what fills it is theOrg's call.

## keycloak-db's password (theOrg #1891)

keycloak-db gets no `POSTGRES_PASSWORD` in its compose environment, not even by name
(`compose.yml`), and no value reaches it at `up`. The operator ended the exception of 2026-11-16
(long-running services keep their values in their environment) for these values on 2026-12-05.
postgres reads the password only to initialise an empty data dir (no `PG_VERSION`); an initialised
one starts without it and keeps the password it holds. The value stays in OpenBao, where keycloak
reads it (`KC_DB_PASSWORD` through SecretSpec, "Keycloak through SecretSpec (theOrg #1716)").

- `up`, and so a deploy, takes no value: `d05/host.toml`'s `start_env` is empty. Before it starts
  keycloak-db it reads the data dir (as root, through keycloak-db's image) and refuses (exit 1,
  nothing started) without `PG_VERSION`: "empty volume: run init-db". A dir with files but no
  `PG_VERSION` is refused too (an initialisation that did not finish).
- keycloak-backup takes no password. `backup`, `count-check`, `restore-keycloak`, `restore-mirror`
  and `mirror-check` run it with nothing on its stdin, `network_mode: none` and
  `PGHOST=/var/run/postgresql`, over the volume `keycloak-db-socket`, which keycloak-db mounts at
  `/var/run/postgresql`. The data dir's `pg_hba.conf`, which the image's initdb wrote, trusts a
  login on the socket (d05's holds `local all all trust`: a read-only `docker exec` read of
  d05's keycloak-db, 2026-12-06); TCP still needs the password. So `restore-keycloak`'s
  `switch_env` is empty too.
- Proven by the lab identity-platform `5819205`, `lab/keycloak-db-no-env`: 13 of 13. An
  initialised volume recreated without the name stays healthy with its data, and the init password
  still works over TCP; keycloak-backup backup, verify and restore work over the shared socket with
  no network and no password; an empty volume without the name refuses to initialise.
- The accepted trade-off: anything that mounts `keycloak-db-socket` or shares keycloak-db's network
  namespace is the database's superuser with no password. That is the same reach the docker group
  has today (inference: before this change it could read the value with `docker inspect`).
- The dependency: keycloak-backup needs theOrg identity-platform's `scripts/keycloak_backup.sh`
  change in which `require_password` accepts a socket `PGHOST` with no password, in the published
  keycloak-backup image. That change is #116, merged as `e2f17119`.
  On an older image keycloak-backup fails closed with "no password": `backup` exits 1 at its
  step 2, so the nightly backup fails, and (inference, the same check) so do `count-check`,
  `restore-keycloak`, `restore-mirror` and `mirror-check`.
- `init-db` is the one place the value is passed, once, into an empty data dir. It reads
  `IDP_KEYCLOAK_DB_PASSWORD`'s value as one line on stdin, starts keycloak-db with
  `compose.keycloak-db-init.yml` (which names `POSTGRES_PASSWORD`, exported to that one compose
  process alone), waits until the final server answers on TCP, then recreates keycloak-db without
  the override and checks that its environment no longer names `POSTGRES_PASSWORD`. Any step
  failing is exit 1. Refused (exit 3, nothing started or changed) with the value's name in the
  environment, on a replica (its `up` initialises with a throwaway), with the cutover lock busy, a
  symlinked data dir, past `cutover-done` (keycloak-db's data is then the live copy: bring it back
  with `restore-mirror`, or `rollback-stop` and `rollback-reset`, which removes `cutover-done`,
  before `init-db`), keycloak-db's image missing (run the build first: its `up` pulls the image,
  then refuses the empty dir), a data dir that is not empty or that cannot be listed (state
  `unreadable`, which `up` refuses too), or a terminal or an empty read on stdin; exit 2 with an
  ARG. **init-db is untested**: the lab measured its two halves (an empty
  volume started with the name, then recreated without it), not the script. It is needed after a
  d05 rebuild, after `reset-mirror` reset keycloak, and after `rollback-reset` (each section below
  has it in its commands). d05's keycloak-db needs none today (inference: it has run there since
  M1, so its data dir is initialised); the first `up` after this change recreates it without the
  name (inference: compose recreates a service whose config changed). From the workstation, alone:

  ```
  cd ~/local/asyla && python3 core/tools/credentials.py exec IDP_KEYCLOAK_DB_PASSWORD -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform init-db IDP_KEYCLOAK_DB_PASSWORD
  ```

- If `init-db` stops partway (exit 1), its last error says which step. keycloak-db may then still
  run with `POSTGRES_PASSWORD` in its environment (after a failed first start, a TCP wait that ran
  out, a failed second start or a failed environment check). The build's `apps` phase alone (or a
  plain `up`) reads the data dir first and acts on its state: with `PG_VERSION` it starts
  keycloak-db with no value, which recreates it without the name (inference: compose recreates a
  service whose config changed; the lab proved the recreate, not this path); still empty, it
  refuses with "run init-db", so run `init-db` again; files but no `PG_VERSION` (state `other`: an
  initialisation that did not finish), both `up` and `init-db` refuse, and the dir must be wiped
  by hand (as root, `lost+found` kept) before `init-db` again; no switch empties it alone.

  ```
  cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d05 build --apply --only apps --app identity-platform
  ```

### Deploying #1891 (from 2c9beed9)

d05 ran the tree before this change: `IDENTITY_PLATFORM_TAG` `2c9beed9`, with keycloak-db and
openldap taking their values from compose. The order, each command run alone from the workstation:

1. **Before the merge**: nothing to do in Gitea; d04's nightly pruner keeps every build that master
   pins (`d04/apps/gitea/README.md`, How a pinned image is kept).
2. **Merge, then at once**, not at the 02:30 updater: the bootstrap, then the apps build, back to
   back. Once master reaches d05, the nightly backup (03:45, host-maintenance
   `config/maintenance.toml`) runs this tree's `identity-platform.sh backup`: before the apps build
   it would pull the missing `e2f17119` ops images with no registry login and fail. And
   keycloak-db should create and own the `keycloak-db-socket` volume before any keycloak-backup run
   does (inference: Docker fills a new, empty volume from the image of the first container that
   mounts it, so a keycloak-backup run first could leave the socket directory without postgres's
   owner and mode).

   ```bash
   cd ~/local/asyla && python3 core/tools/credentials.py exec ASYLA_HOSTS_DEPLOY_USER ASYLA_HOSTS_DEPLOY_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d05 build --only bootstrap --apply
   ```

   ```bash
   cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d05 build --apply --only apps --app identity-platform
   ```

   Expected recreates: keycloak-db (its environment and volumes changed) and openldap (its
   environment and its image tag changed). keycloak is not recreated: its service config and image
   are unchanged, so `keycloak_holder.py` is not needed (keycloak-spiffe's pin and image are
   unchanged).

   Then at once the bind check ("openldap's passwords (theOrg #1891)"): a `cn=admin` bind with
   OpenBao's `IDP_LDAP_ADMIN_PASSWORD` against the recreated openldap, read-only, allowed past
   `cutover-done` (`start-openldap` is refused there). It must print
   `dn:cn=admin,dc=theorg,dc=local` and exit 0; `ldapwhoami exited 49` means the recreate did not
   keep the directory's admin password: stop there, before step 3.

   ```bash
   cd ~/local/asyla && python3 core/tools/credentials.py exec IDP_LDAP_ADMIN_PASSWORD -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform check-admin-bind IDP_LDAP_ADMIN_PASSWORD
   ```
3. **Then by hand**: the nightly backup now, not at 03:45 (the hub's `tools/host_maintenance_run.py`
   form, with host-maintenance's app name; no form for it in this README). Its step 2 is
   keycloak-backup's backup and verify over the socket ("Backup (M5 unit D)"). `count-check` cannot
   be the check here: it is a cutover switch, refused once `cutover-done` exists.

   ```bash
   cd ~/local/asyla && python3 tools/host_maintenance_run.py --task backup --hosts d05 --apps identity-platform
   ```

   Then `build_host.py d05 verify` (read-only):

   ```bash
   cd ~/local/asyla/projects/asyla-hosts && scripts/build_host.py d05 verify
   ```

   Then the operator's check on d05 (`ssh -t -i ~/.ssh/docker_rsa docker@d05`) that no container
   environment names the three values. Names only, never values: docker's template prints each
   entry's name alone, so no value reaches the pipe or the terminal. The output must list no
   `POSTGRES_PASSWORD`, `LDAP_ADMIN_PASSWORD` or `LDAP_CONFIG_PASSWORD`.

   ```bash
   docker inspect -f '{{range .Config.Env}}{{println (index (split . "=") 0)}}{{end}}' identity-platform-keycloak-db-1 identity-platform-openldap-1
   ```

4. **Why the backup needs no password**: on 2026-12-06 d05's keycloak-db data dir `pg_hba.conf`
   holds `local all all trust` (a read-only `docker exec` read), so a login on the socket is
   trusted.

- **Rollback**: revert this change's merge on master (an MR), then the bootstrap (step 2's first
  command), then the apps build with BOTH values. The reverted tree's `up` needs
  `IDP_KEYCLOAK_DB_PASSWORD` always and `IDP_LDAP_ADMIN_PASSWORD` past `cutover-done`, and exits 1
  without them (`identity-platform.sh` at `47dae22`, `require_db_secret` and `up_secrets`; that
  tree's `d05/host.toml` `start_env` names both). The line is that tree's own (README at `47dae22`,
  "Rollback inside the Mini's window (M5)" and "Rebuild from the nas01 mirror (#1101)"):

  ```bash
  cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN IDP_KEYCLOAK_DB_PASSWORD IDP_LDAP_ADMIN_PASSWORD -- python3 projects/asyla-hosts/scripts/build_host.py d05 build --apply --only apps --app identity-platform
  ```

  postgres reads `POSTGRES_PASSWORD` only on an empty data dir, so the old compose starts keycloak-db
  on the existing dir unchanged (above; lab/keycloak-db-no-env). The `keycloak-db-socket` volume is
  left as an orphan, harmless (inference: nothing in the old tree mounts it). The old images stay
  pullable only while master pins them or they are under 7 days old (`d04/apps/gitea/README.md`, How
  a pinned image is kept); `2c9beed9`'s builds left the registry on 2026-12-20 (asyla #2395). Where
  the revert touches `d04/apps/gitea`, keep master's lines.

### Deploying #1634 (from e2f17119; Living Ops sign-in, asyla #1948)

d05 ran `IDENTITY_PLATFORM_TAG` `e2f17119`. The change moved the tag to `cb177851` and nothing
else here; the realm's new client and the cookie secret come only from `configure`. Each command
is run alone from the workstation, with the operator's approval of that command:

1. **Before the merge**: nothing to do in Gitea. `cb177851f7f7fab9957650f732655fa883970b40` is
   publish-images run 35400. A later build: "A new theOrg build" above.
2. **Merge, then at once**, not at the 02:30 updater, the bootstrap, then the apps build, back to
   back (the nightly backup at 03:45 would otherwise run this tree's `backup`, which pulls the
   `cb177851` ops images with no registry login, as in #1891 step 2):

   ```bash
   cd ~/local/asyla && python3 core/tools/credentials.py exec ASYLA_HOSTS_DEPLOY_USER ASYLA_HOSTS_DEPLOY_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d05 build --only bootstrap --apply
   ```

   ```bash
   cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d05 build --apply --only apps --app identity-platform
   ```

   Expected recreate: openldap alone (its image tag changed), a short gap in LDAP sign-in.
   keycloak-db (upstream digest, same environment) and keycloak (keycloak-spiffe, pinned at
   `2c9beed9`) are not recreated, so `keycloak_holder.py` is not needed. Then the read-only bind
   check against the recreated openldap (prints `dn:cn=admin,dc=theorg,dc=local`, exit 0):

   ```bash
   cd ~/local/asyla && python3 core/tools/credentials.py exec IDP_LDAP_ADMIN_PASSWORD -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform check-admin-bind IDP_LDAP_ADMIN_PASSWORD
   ```
3. **Then `configure`** (the switch below, re-runnable past `cutover-done`): `apply` adds client
   `living-ops` with its secret at `secret/v2/identity-platform/keycloak-client-living-ops`
   (`client_secret`) and the oauth2-proxy cookie secret at
   `secret/v2/identity-platform/oauth2-proxy-cookie-living-ops` (`cookie_secret`), each written
   once when absent; `reconcile` then gives the administrator group `ops-viewer` from LDAP:

   ```bash
   cd ~/local/asyla && python3 core/tools/credentials.py exec IDP_LDAP_ADMIN_PASSWORD IDP_DEPLOY_DEX_CLIENT_SECRET -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform configure IDP_LDAP_ADMIN_PASSWORD IDP_DEPLOY_DEX_CLIENT_SECRET
   ```

   `configure` removes `counted` and `reset-off`; with mail on, `check-reset-off` is not run on d05
   ("Mail on" below).
4. Then `build_host.py d05 verify` (read-only):

   ```bash
   cd ~/local/asyla/projects/asyla-hosts && scripts/build_host.py d05 verify
   ```

- **Rollback**: revert this change's merge on master (an MR), then step 2's two commands. Client
  `living-ops` and the two OpenBao entries stay (inference: `e2f17119`'s `apply` does not name the
  client and never deletes one). `e2f17119`'s images stay pullable only while master pins them or
  they are under 7 days old; where the revert touches `d04/apps/gitea`, keep master's lines.

### Deploying the sign-in length (theOrg #1031)

keycloak-configure at `da1d0ca0` sets realm theorg's sign-in to 9 hours idle and 12 hours at most
(`ssoSessionIdleTimeout` 32400, `ssoSessionMaxLifespan` 43200), no "remember me", and no separate
limit for each tool. Only `configure` writes these; merging and building change nothing in the
realm. Each command is run alone from the workstation, with the operator's approval of that command:

1. **Before the merge**: nothing to do in Gitea. `da1d0ca0` is pinned by digest, and d04 keeps every
   build that master pins (`d04/apps/gitea/README.md`, How a pinned image is kept).
2. A backup, then merge, then the bootstrap:

   ```bash
   cd ~/local/asyla && python3 tools/host_maintenance_run.py --task backup --hosts d05 --apps identity-platform
   ```

   ```bash
   cd ~/local/asyla && python3 core/tools/credentials.py exec ASYLA_HOSTS_DEPLOY_USER ASYLA_HOSTS_DEPLOY_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d05 build --only bootstrap --apply
   ```
3. **The apps build, before `configure`**: it pulls the new image. `configure` has no registry
   login and does not check that the image is here, so run first it would remove its markers and
   then fail (inference, not tried). Expected recreate: none (the three services' compose config
   hashes are the same with and without this change).

   ```bash
   cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d05 build --apply --only apps --app identity-platform
   ```
4. **`configure`, twice.** The first run logs `session settings changed: ssoSessionIdleTimeout OLD
   -> 32400, ...`: keep that line, it holds the values before. The second logs no such line, which
   shows that the realm has the new values:

   ```bash
   cd ~/local/asyla && python3 core/tools/credentials.py exec IDP_LDAP_ADMIN_PASSWORD IDP_DEPLOY_DEX_CLIENT_SECRET -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform configure IDP_LDAP_ADMIN_PASSWORD IDP_DEPLOY_DEX_CLIENT_SECRET
   ```

   As on every re-run, it also syncs roles and groups from LDAP and puts back any setting it names
   that was changed by hand in the admin console. With mail on, `check-reset-off` and
   `check-mail-off` fail by design ("Mail on" below): do not run them.
5. Then `build_host.py d05 verify` (read-only), and a person signs in and opens two tools:

   ```bash
   cd ~/local/asyla && python3 projects/asyla-hosts/scripts/build_host.py d05 verify
   ```

- **How to undo the session values. Pinning the old image again does not restore them**, with or
  without another `configure`: `cb177851`'s `keycloak_realm.py` does not set them, so it writes
  back what it finds, and 9 and 12 hours stay. Reverting this change alone therefore undoes only
  the pin. To go back, the values must be set:
  1. theOrg publishes a keycloak-configure whose `REALM_SESSION` names the old values,
     `ssoSessionIdleTimeout` 1800 and `ssoSessionMaxLifespan` 36000, with both keys kept (theOrg
     identity-platform `DEPLOY.md`, "Rolling back"). 1800 and 36000 are Keycloak 26.8.2's defaults
     and what d05 is expected to have had (inference: they were not read); step 4's first log line
     is the record.
  2. asyla pins that image here by digest (`compose.yml`, `KEYCLOAK_CONFIGURE_IMAGE`; d04 keeps
     it in Gitea: `d04/apps/gitea/README.md`, How a pinned image is kept) and runs steps 2 to 5
     again; the first `configure` must log the two values going back.

  Lower limits end every sign-in already past them: those people sign in again.

## Keycloak through SecretSpec (theOrg #1716)

Keycloak no longer gets its database password from compose. It runs theOrg's keycloak-spiffe image
(`compose.keycloak-spiffe.yml`), in which SecretSpec signs in to OpenBao by keycloak's SPIFFE
identity, `spiffe://theorg.asyla.org/d05/identity-platform/keycloak`, reads the password and starts
Keycloak with it. d05's SPIRE gives that identity only to the container of compose project
`identity-platform`, service `keycloak`, on d05, and only while it runs an image whose id d05's
`hostid/image-digests.json` lists for it (`d05/apps/workload-identity/README.md`, Holders).
`keycloak_holder.py` puts the id there.

- **Every start of Keycloak now depends on** OpenBao on the Mac Mini, reached through d03's Caddy
  at `vault.asyla.org`; DNS for that name; and d05's SPIRE agent (`workload-identity-agent`, which
  serves the socket in the volume `workload-identity-agent-socket`) with d05's SPIRE server behind
  it. If one of them is down when keycloak starts (a restart, a recreate, a d05 reboot), keycloak
  gets no database password and does not become healthy, so sign-in at https://id.asyla.org is down
  until it is back (the restart policy, `unless-stopped`, starts it again). The operator accepted
  this dependency on 2026-12-05. A keycloak that is already running is not affected.
- **`image-id keycloak`** (`identity-platform.sh`, runs alone): prints the id of the image here
  that the merged compose config names for keycloak, `sha256:<64 hex>`. With d05's containerd image
  store that is the index digest the override pins. Local only: no pull, no token, no start. Exit 2
  for any other ARG, 1 when the image is missing (`images` pulls it). `keycloak_holder.py` compares
  it with the pin before it writes anything on d05.
- **`verify`**, on d05 once `cutover-done` exists and keycloak is healthy, also checks that
  keycloak's container runs that image and that its environment names neither `KC_DB_PASSWORD` nor
  any name containing `TOKEN` (names only, read by a docker template; no value passes through the
  shell). Then it prints `[INFO] keycloak healthy, started through SecretSpec by its SPIFFE
  identity`. Its exit 0 alone proves nothing: before the cutover it exits 0 without that check.
- **The first start is the test**: nothing can prove the OpenBao side ahead of it. A
  `docker compose run` one-off carries `com.docker.compose.oneoff=True`, which the SPIRE entry
  excludes (theOrg workload-identity `hostid/controller.go`, `wantedHolders`), so it gets no
  identity. Have the rollback commands (below) ready before the deploy. Deploy promptly after the
  merge: once master is installed on d05, its nightly ops runs use the new tag's images
  (`up` and `images` pull them).
- **The order**:
  1. The holder-table MR, https://gitlab.com/asyla/asyla-hosts/-/merge_requests/19, is merged and
     deployed to d05, and SPIRE has its entry for keycloak's identity
     (`hostid.holder.any-image.d05.identity-platform.keycloak`; `holder-image add` also waits up to
     3 minutes for the entry and stops without it).
  2. Nothing to do in Gitea: d04 keeps every build that master pins (`d04/apps/gitea/README.md`, How
     a pinned image is kept).
  3. This change is merged, and master's scripts tree is installed on d05 (the bootstrap below).
  4. `keycloak_holder.py deploy`, its `--dry-run` first: `add` (the images, `image-id keycloak`
     against the pin, then `holder-image add`), the deploy (`build_host.py d05 build --only apps
     --app identity-platform --apply`), then `only` (`verify` with the line above, then
     `holder-image only`). The deploy's post-cutover `up` (no `--no-deps`) recreates keycloak on
     the new image and openldap too: openldap's image is
     `identity-platform-openldap:${IDENTITY_PLATFORM_TAG}` (`compose.yml`), and the tag moves to
     `2c9beed9`. Its content equals `10b25f39`'s (only rebuilt layers, the same files; registry
     comparison 2026-12-05). So sign-in is down once: keycloak's start, plus openldap's restart.
     If openldap is not healthy in time, `up --wait` fails after keycloak was recreated. A failed
     `add` builds nothing. A failed deploy stops before `only`: d05 then accepts both images, but
     keycloak may be down (restarting over and over) if SPIRE, OpenBao (role
     `spiffe-identity-platform-keycloak`, policy `identity-platform-d05-keycloak`) or the record
     (`secret/data/v2/identity-platform/keycloak-db`) fails; the way back is the rollback below
     (revert, bootstrap, deploy). `--confirm d05` is not needed: `build_host.py` asks it only for a
     VM recreate or a destroy. The script's docstring has the step-by-step commands (`add`, the
     build, `only`).
- **The commands**, each run alone from the workstation. Install master's scripts on d05:

  ```bash
  cd ~/local/asyla && python3 core/tools/credentials.py exec ASYLA_HOSTS_DEPLOY_USER ASYLA_HOSTS_DEPLOY_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d05 build --only bootstrap --apply
  ```

  The plan, which contacts nothing:

  ```bash
  cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- python3 projects/asyla-hosts/d05/apps/identity-platform/keycloak_holder.py deploy --dry-run
  ```

  The deploy:

  ```bash
  cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- python3 projects/asyla-hosts/d05/apps/identity-platform/keycloak_holder.py deploy
  ```

  The deploy takes the pull token alone: `start_env` is empty since theOrg #1891 ("keycloak-db's
  password (theOrg #1891)").

- **Verification**:
  - The deploy's `only` step shows `verify`'s line `[INFO] keycloak healthy, started through
    SecretSpec by its SPIFFE identity`. To check again later, `only` alone needs no value; with the
    same image it changes nothing in `image-digests.json`:

    ```bash
    cd ~/local/asyla && python3 projects/asyla-hosts/d05/apps/identity-platform/keycloak_holder.py only
    ```

  - keycloak's environment, names only: no `KC_DB_PASSWORD` and no name containing `TOKEN` in the
    list:

    ```bash
    cd ~/local/asyla && ssh -i ~/.ssh/docker_rsa docker@d05 'docker inspect -f "{{range .Config.Env}}{{index (split . \"=\") 0}}{{println}}{{end}}" identity-platform-keycloak-1'
    ```

  - A sign-in at https://id.asyla.org.
  - A d05 reboot that recovers with no person (keycloak healthy again, then a sign-in): only with
    the operator's approval of that exact step, by `reboot_proof.py` (below, A d05 reboot proof).
- **Rollback**: revert this change's merge on master (an MR): the pin goes back to `10b25f39`,
  there is no override, and `identity-platform.sh` maps `IDP_KEYCLOAK_DB_PASSWORD` onto
  `KC_DB_PASSWORD` again. `10b25f39`'s images stay only while master pins them or they are under 7
  days old (`d04/apps/gitea/README.md`, How a pinned image is kept). Where the revert touches
  `d04/apps/gitea`, keep master's lines. Then install master on d05 (the bootstrap command above) and
  deploy, whose `up` recreates keycloak on the plain image and openldap on `10b25f39`'s. Since
  theOrg #1891 that revert touches the same lines of `identity-platform.sh` and `d05/host.toml`, so
  it is a hand merge, not a plain revert: the plain image needs `KC_DB_PASSWORD` from compose, so
  the reverted tree's `start_env` names `IDP_KEYCLOAK_DB_PASSWORD` again (for keycloak, not
  keycloak-db), and the build line below is that tree's form:

  ```bash
  cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN IDP_KEYCLOAK_DB_PASSWORD -- python3 projects/asyla-hosts/scripts/build_host.py d05 build --only apps --app identity-platform --apply
  ```

  `image-digests.json` may keep keycloak-spiffe's entry: harmless, the plain image mounts no socket
  and asks for no identity.
- **After a d05 rebuild**, `image-digests.json` is the repo's empty table again
  (`d05/apps/workload-identity/README.md`, When d05 was rebuilt, step 6): SPIRE then gives keycloak
  its identity by its compose labels alone, until `keycloak_holder.py add` and `only` put its image
  back. Keycloak starts only once d05's SPIRE runs again.
- Tests: `scripts/tests/test_d05_keycloak_holder.py` (stubs, no network) and the
  `scripts/tests/test_identity_platform*` suites.

### A d05 reboot proof (theOrg #1716, plan step 5)

`reboot_proof.py` proves that Keycloak comes back from a d05 reboot by itself, started through
SecretSpec. It runs on the workstation and needs no value. d05 is production: `--apply` needs the
operator's approval of that exact run. The plan, which contacts nothing (also the default without
`--apply`):

```bash
cd ~/local/asyla && python3 projects/asyla-hosts/d05/apps/identity-platform/reboot_proof.py --dry-run
```

The read-only checks alone, with no reboot:

```bash
cd ~/local/asyla && python3 projects/asyla-hosts/d05/apps/identity-platform/reboot_proof.py --checks
```

The proof, in which d05 reboots:

```bash
cd ~/local/asyla && python3 projects/asyla-hosts/d05/apps/identity-platform/reboot_proof.py --apply
```

- **The steps**:
  1. It reports the boot id, `/run/reboot-required` and the pending updates. This is a report only:
     the reboot carries none of them, so patch d05 first if the window should take them.
  2. It runs the checks, and any FAIL refuses with exit 3. The checks: the three containers are
     healthy; the process tree is docker-init > secretspec > java or docker-init > secretspec >
     kc.sh > java (#1889: Keycloak's `kc.sh` starts java in the background and waits on it; it
     `exec`s java, replacing itself, only when java exits 10 to relaunch after an implicit
     re-augmentation); keycloak's environment names have no `KC_DB_PASSWORD` and no name
     containing `TOKEN`; `.Image` is the pin's digest; the logs hold 0 JWT-shaped strings (a count
     only); the realm's OpenID configuration answers 200;
     `identity-platform.sh verify` prints its SecretSpec line; `workload-identity.sh verify`,
     `workload-identity-agent.sh verify` and `build_host.py d05 verify` exit 0.
  3. It records d05's state and refuses when d05 is busy, or when that check does not finish
     (`scripts/add_vm_tpm.py`'s checks). It then reads the boot id again and refuses when it cannot
     be read or differs from the report's, since the checks can take about an hour.
  4. It runs `sudo systemctl reboot` on d05. This is a guest reboot, as in
     `scripts/tests/test_workload_identity_test01.sh` `step_reboot`, with no Proxmox command. An
     SSH exit of 0 or 255, a timeout or a dropped connection is not judged; the new boot id is. Any
     other exit means d05 said no (sudo refused, for example): it refuses with exit 3 at once and
     waits for no boot.
  5. It waits up to 15 minutes, counted from just before the reboot was sent, for a new boot id.
     The old boot id is never taken as success.
  6. It waits up to 15 minutes, polling every 10 s, until the three containers are healthy. It
     records the states that were not healthy on the way, keycloak's `RestartCount`, and the
     seconds from the kernel's start to keycloak's first healthy poll.
  7. It runs the checks again and compares d05's state with the record.
- **The result**: PASS exits 0 and FAIL exits 1. A refusal before the reboot exits 3, and d05 is not
  rebooted; that includes a reboot command that d05 refused. A second run is another proof. A run after a failure starts with the checks; if
  keycloak is down, they refuse, and the way back is the Rollback above.
- **What a reboot takes down**, from d05's boot until each service is back:
  - Sign-in at https://id.asyla.org is down. That covers the boot and Keycloak's start, which
    waits for OpenBao (through d03's Caddy) and d05's SPIRE (above, "Every start of Keycloak now
    depends on"). Restarts on the way are expected.
  - d05's SPIRE server (`d05/apps/workload-identity`) and agent are down. So are
    `https://spiffe.asyla.org` and the tunnel and proxy on d05 (`cloudflared-d05`,
    `caddy-internal-d05`). Those two are not defined in this repo: they live in the
    external-access and internal-access repos, under `hosts/d05`.
  - Holders on other hosts (d06) get their JWT-SVIDs through d05's server. A JWT-SVID lives 5
    minutes, and `d05/apps/workload-identity/spire/server.conf` (`default_jwt_svid_ttl`) says this
    is "how long logins go on while the server is away". OpenBao accepts one for 60 s more, so about
    6 minutes, measured.
  - Inference, not read: a holder that needs a new OpenBao login after those minutes cannot get one
    until d05 is back. One that is already logged in keeps its OpenBao token. A d06 holder tries
    again by itself, and turns unhealthy after 15 minutes without a login
    (`d06/apps/observability/README.md`, A holder without a login; the mail relay,
    `d06/apps/communications/README.md`).
  - A down time longer than an agent's SVID costs nothing more: the agent attests again once the
    server is back (`server.conf`, `agent_ttl`).
- **If Keycloak does not come back**: this is step 4's way back, the Rollback above (revert,
  bootstrap, deploy).
- Tests: `scripts/tests/test_d05_reboot_proof.py` (stubs, no network).

## Cutover bundle (M5 G2)

The Mini's data comes to d05 as theOrg's cutover bundle (theOrg identity-platform
`deploy/d05/CUTOVER-BUNDLE.md`, asyla #654): the Mini's `pack` writes an age-encrypted
`bundle.tar.age` to the theorg generic package `identity-platform-cutover`, and d05 downloads it and
runs the cutover image's `unpack` into the two dirs the restores read (`backup/` and
`openldap-backup/` under `/mnt/docker/IdentityPlatform`).

- Pin: `CUTOVER_BUNDLE_COMMIT` in `identity-platform.sh` (one line) is theOrg identity-platform
  merged main `2c9beed9` (`2c9beed9b87b48d5fd24df784bcac3c18b112afa`, the #115 merge; #87
  merged as `8ff2201a`, #89 as `bb456ee`, #98 as `d706369c`, #112 in `10b25f39`). From `10b25f39`
  the cutover image's inputs did not change: it was rebuilt, differing only in apt logs (above). It
  stayed at `2c9beed9` when `IDENTITY_PLATFORM_TAG` moved to `e2f17119`: d05's cutover is done,
  nothing ties the two. `2c9beed9`'s build left the registry (asyla #2395), so the pin is now
  `e9eb3598` (`e9eb3598889a2cd0393c151762bcb827ef6e95ac`; `cutover_bundle.sh` and
  `Dockerfile.cutover-bundle` unchanged); d04's `prune_images.py` keeps it, a pin. The image is
  `gitea.asyla.org/theorg/identity-platform-cutover-bundle:<that commit>`.
- The relay: the operator copies pack's output on the Mini into the commands below: its `version`
  line (`m5-<12 hex>`, fetch-bundle's ARG) and its three sha256 lines, `manifests-sha256`,
  `keycloak-summary-sha256` and `openldap-summary-sha256` (unpack-bundle's three ARGs, in that
  order). unpack-bundle refuses a fetched version that is not `m5-` and the manifests sum's first
  12 hex, and after unpack checks its four lines against the fetched version and the three ARGs.
- The operator commands, each run alone from the workstation (`scripts/app_switch.sh` allows them
  through `switch_env` and `switch_args` in `d05/host.toml`; a value goes on ssh stdin, never an
  argv or an environment on d05):

  ```
  cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform fetch-bundle THEORG_REGISTRY_PULL_TOKEN VERSION
  cd ~/local/asyla && python3 core/tools/credentials.py exec IDP_CUTOVER_BUNDLE_IDENTITY -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform unpack-bundle IDP_CUTOVER_BUNDLE_IDENTITY MANIFESTS_SHA256 KC_SUM OL_SUM
  cd ~/local/asyla && projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform reset-cutover
  cd ~/local/asyla && projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform cutover-clean
  cd ~/local/asyla && projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform restore-openldap
  cd ~/local/asyla && projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform restore-keycloak
  ```

  - `fetch-bundle VERSION`: pulls the cutover image if missing (the theorg-registry token through
    the credential helper, as `pull`) and downloads `bundle.tar.age` to `cutover/` (the token on
    curl's config stdin alone); prints its size and sha256; writes the `fetched` marker. Refused
    over an existing bundle (`cutover-clean` first) or an `unpacked` marker (`reset-cutover`
    first).
  - `unpack-bundle MANIFESTS_SHA256 KC_SUM OL_SUM`: reads the age identity on stdin and writes it
    to the image's `unpack` on stdin alone; the contract's docker run plus `--pull never`:
    `docker run --rm -i --pull never --network none`. Right before it, past every refusal and the
    identity read, it writes the `unpack-started` marker (the fetched version and
    `MANIFESTS_SHA256`). The `IDP_CUTOVER_BUNDLE_IDENTITY` credentials slot waits on
    secrets-vault#65: until it exists this command cannot run. Refused with no `fetched` marker or
    bundle, a bundle whose sha256 is not the fetched one, an `unpacked` marker, an `unpack-started`
    marker without `unpacked` ("a previous unpack did not finish: run reset-cutover"), or a target
    holding more than `lost+found` (`reset-cutover` first).
  - `reset-cutover`: after a failed unpack (or to unpack again), removes the `unpacked` marker,
    empties both targets but for `lost+found` with the pinned image's `find` (`--pull never`,
    `--network none`: unpack's files are root-owned), and once both are verified empty removes the
    `unpack-started` marker; keeps the bundle and the `fetched` marker. It deletes only what an
    unpack wrote: with neither `unpack-started` nor `unpacked` it refuses (exit 3, nothing
    changed), unless both targets are already empty (a no-op). Refused once `cutover-done` or a
    `restored-*` marker exists, when `docker compose --profile restored --profile ops ps -a -q
    openldap keycloak keycloak-backup openldap-backup` lists a container, or when that call fails:
    past a restore the targets are never emptied here. With the image missing it succeeds when both
    targets are already empty; otherwise it removes `unpacked` (keeping `unpack-started`) and fails:
    run `cutover-clean` and `fetch-bundle` (which pulls the image), then `reset-cutover` again.
  - `cutover-clean`: removes `cutover/bundle.tar.age`, fetch-bundle's temp downloads
    (`cutover/.bundle.*`), and keeps the `fetched` marker, which the gate checks `unpacked`
    against (a new `fetch-bundle` rewrites it); idempotent, gated only on `cutover-done`
    (refused once it exists; a bundle can be fetched again).
  - `restore-openldap` (cutover step 5): `docker compose --profile ops run --rm -T openldap-backup
    restore` with `OPENLDAP_BACKUP_CONFIG_MOUNT=rw` in compose's environment for that run (compose.yml
    mounts openldap-config read-only otherwise, and the restore refuses a read-only target); no
    secret (theOrg's `openldap_backup.sh` reads none). Writes `restored-openldap`.
  - `restore-keycloak` (cutover step 5): takes no value (theOrg #1891): `docker compose --profile
    ops run --rm -T keycloak-backup restore` with stdin `/dev/null`, over keycloak-db's socket
    ("keycloak-db's password (theOrg #1891)"). keycloak-db must be running and healthy. Refused
    (exit 3) with `IDP_KEYCLOAK_DB_PASSWORD` in its environment. Writes `restored-keycloak`.
  - `start-openldap` (cutover step 5): reads `IDP_LDAP_ADMIN_PASSWORD`'s value as one line on stdin,
    then ensures `openldap-tls/dhparam.pem`, which the restored cn=config names and no osixia first
    start writes on a restored start ("with an empty TLS volume the restored slapd does not start",
    theOrg DEPLOY.md at d706369c): one that parses is kept, else the pinned openldap image (as root,
    no network) writes 2048-bit parameters to a `.tmp`, sets 911:911 0600 and renames it; a failure
    exits 1 with no up and no marker. Then it runs `docker compose --profile restored up -d --no-deps --wait --wait-timeout 300 openldap`
    (DEPLOY.md's form; the timeout is asyla's, `IDENTITY_PLATFORM_START_WAIT_S`) with no value in
    its environment: openldap keeps the restored copy's passwords (`KEEP_EXISTING_CONFIG=true`,
    "openldap's passwords (theOrg #1891)"). Then it checks an admin bind with the value read (the
    admin password is the copy's) in theOrg's stdin form
    (`rotate_ldap_admin_lab.py` at bb456ee): `docker exec -i ID ldapwhoami -x -H
    ldaps://localhost:636 -D cn=admin,dc=theorg,dc=local -y /dev/stdin`, the value on its stdin
    with no newline. A failed bind (49: the copy's password is not OpenBao's) leaves openldap
    running, writes no marker and exits 1. Writes `started-openldap` (`date`, `admin-bind ok`).
  - `start-keycloak` (cutover step 6): the same `up` for keycloak, with no value: it reads nothing
    on stdin and passes keycloak no password (keycloak reads its database password from OpenBao by
    its SPIFFE identity, "Keycloak through SecretSpec (theOrg #1716)"); an
    `IDP_KEYCLOAK_DB_PASSWORD` or `KC_DB_PASSWORD` set by hand is dropped from compose's
    environment, not refused. Before the `up` it creates the external volume
    `workload-identity-agent-socket` empty if it is absent (a failure is exit 1, no marker).
    keycloak-db must be running and healthy. Writes `started-keycloak`.
  - Both starts take no ARG (exit 2 with one) and refuse (exit 3, no docker call, nothing changed)
    on a replica, without their markers (below), or once their own `started-*` marker or
    `cutover-done` exists; `start-openldap` also with its value's name in the environment, or with
    a terminal or an empty read on stdin. A service not healthy in time is exit 1 with no marker.
  - `configure` (cutover step 6): reads `IDP_LDAP_ADMIN_PASSWORD`'s then
    `IDP_DEPLOY_DEX_CLIENT_SECRET`'s value, one line each on stdin (`scripts/app_switch.sh` writes
    them in host.toml's `switch_env` order), and writes both, in theOrg's form (DEPLOY.md "Secrets on
    stdin only" at bb456ee: `LDAP_ADMIN_PASSWORD=` and `VAULT_DEX_CLIENT_SECRET=` lines), to the
    stdin of `docker compose --profile ops run --rm -T keycloak-configure apply`, then of the same
    with `reconcile` (never an argv, an environment, a file or a log; compose.yml passes neither by
    name, so the compose process needs neither). keycloak must be running and healthy. An apply
    that fails skips reconcile; either failing passes its exit through (3: it refused its stdin or
    a setting) with no marker. Past the refusals, before apply, it removes `counted`, `reset-off`
    and `configured`, so a re-run leaves none stale (`check-reset-off` and `count-check` are run
    again after it). On both 0
    it writes `configured` (`date`, `apply ok`, `reconcile ok`). It is re-runnable, after `configured` and `cutover-done` too (DEPLOY.md
    "Updating": the configuration steps are idempotent). Refused (exit 3, no docker run, nothing
    changed) with either name in the environment, on a replica, a terminal or an empty read of
    either line; exit 2 for an ARG. The operator's run, the two VARs in that order:

    ```
    cd ~/local/asyla && python3 core/tools/credentials.py exec IDP_LDAP_ADMIN_PASSWORD IDP_DEPLOY_DEX_CLIENT_SECRET -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform configure IDP_LDAP_ADMIN_PASSWORD IDP_DEPLOY_DEX_CLIENT_SECRET
    ```
  - `check-reset-off` (cutover step 6, right after `configure`; DEPLOY.md at `bb456ee`): reads
    `IDP_DEPLOY_DEX_CLIENT_SECRET`'s value as one line on stdin and writes it, in theOrg's form
    (exactly one `VAULT_DEX_CLIENT_SECRET=` line), to the stdin of `docker compose --profile ops
    run --rm -T keycloak-configure check-reset-off` alone (never an argv, an environment, a file or
    a log). theOrg's check is read-only: it GETs realm `theorg` over the admin API and exits 1
    unless `resetPasswordAllowed` is false (an absent realm or field fails too); a failure stops the
    cutover before step 7. Needs configure's markers and a valid `configured`, and keycloak running
    and healthy. Past the refusals, before the run, it removes `reset-off`. On 0 it writes
    `reset-off` (`date`, `resetPasswordAllowed false`), which `count-check` (M5 path) and
    `cutover-done` (both paths) need; otherwise its exit passes through (1: not false; 3: it
    refused its stdin) with no marker. Re-runnable, after `cutover-done` too. Refused (exit 3, no
    docker run, nothing changed) as `configure` is: the name in the environment, a replica, the
    lock busy, a missing or invalid marker, keycloak not healthy, a terminal or an empty read; exit
    2 for an ARG. The operator's run:

    ```
    cd ~/local/asyla && python3 core/tools/credentials.py exec IDP_DEPLOY_DEX_CLIENT_SECRET -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform check-reset-off IDP_DEPLOY_DEX_CLIENT_SECRET
    ```
  - Mail on (operator "yes" once asyla #657 landed; theOrg #1097): `compose.yml` passes
    `KEYCLOAK_MAIL=on` to keycloak-configure (theOrg's `mail_switch` at `d706369c` takes `on`,
    `off`, unset or empty; anything else is refused before any call). `apply` then sets the realm's
    SMTP server (`mail-relay.asyla.org:2587`) and `resetPasswordAllowed` true only when the relay's
    client record is complete; otherwise it keeps both off. On d05, past `cutover-done`, mail goes
    on by re-running `configure` (the command above) once this `compose.yml` is on d05; `configure`
    removes `counted` and `reset-off`, which nothing past `cutover-done` needs (`up` and `backup`
    read `cutover-done` alone). From then on:
    - `check-reset-off` exits 1 (`resetPasswordAllowed` true) and writes no `reset-off`: it is not
      run on d05 any more. A rebuild (M5 or the mirror path) still needs `reset-off` for
      `cutover-done` (`cutover_gate`), so a rebuild with mail on stops there: an open gap, for a
      later change with its own approval.
    - `check-mail-off` exits 1 (mail on) in both modes: it is run only to prove mail off, after a
      decision to turn it off again (`KEYCLOAK_MAIL` off or removed here, then `configure`).
  - `check-mail-off` (theOrg #98 at `d706369c`; DEPLOY.md "Production on d05" and cutover step 6, and
    `scripts/keycloak_realm.py check-mail-off`): proves mail off, read-only; with
    `KEYCLOAK_MAIL=on` and a complete relay record it exits 1 ("Mail on" above).
    It reads `IDP_DEPLOY_DEX_CLIENT_SECRET`'s value as one line on stdin and writes it, in theOrg's
    form (exactly one `VAULT_DEX_CLIENT_SECRET=` line, theOrg's only stdin name for it), to the
    stdin of `docker compose --profile ops run --rm -T keycloak-configure check-mail-off [--without-realm]`
    alone. It runs on d05 only (refused on a replica), alone, under the cutover lock. The mode
    follows `cutover-state/configured`, and the switch prints which ran:
    - without-realm mode (no `configured`): `check-mail-off --without-realm` reads only
      `KEYCLOAK_MAIL` and the mail relay's client record from OpenBao, no Keycloak, and exits 1 if
      the coming `apply` would turn mail on. In the M5 cutover it runs **before step 6** (DEPLOY.md
      at `d706369c`: no Keycloak yet, so before `start-keycloak` and `configure`). The run there is
      the same operator command; the mode is automatic, and the output names it ("without-realm
      mode (live realm not read; run again after configure)"):

      ```
      cd ~/local/asyla && python3 core/tools/credentials.py exec IDP_DEPLOY_DEX_CLIENT_SECRET -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform check-mail-off IDP_DEPLOY_DEX_CLIENT_SECRET
      ```
    - realm mode (`configured` present): `check-mail-off` reads the live realm `theorg` as
      theorg-iga too (no LDAP password), and needs configure's markers, a valid `configured`
      (`cutover_gate`, as `check-reset-off`) and keycloak running and healthy. In the M5 cutover it
      runs again **after `configure` and `check-reset-off`**; on the mirror path, after `configure`
      ("Rebuild from the nas01 mirror").
    - After a failed `configure` there is no `configured`, so it runs without-realm mode though a
      realm exists: run `configure` again first, then `check-mail-off`.

    Exit codes pass through: 0 mail off; 1 on, not proven off, or a setting refused (a bad
    `KEYCLOAK_MAIL` too); 3 its stdin refused. Refused (exit 3, no docker run, nothing changed)
    with the name in the environment, on a replica, the lock busy, `rolled-back`, in realm mode a
    missing or invalid marker or keycloak not healthy, the keycloak-configure image not on d05
    (pull it first: the apps phase; so a pull failure never reads as exit 1), a terminal or an
    empty read; exit 2 for an ARG. It writes no marker, removes none and is **not a `cutover-done` gate**: a failure is the
    operator's stop, not the gate's. It always reads the relay record (the deploy role may read
    `secret/v2/communications/mail-relay/clients/keycloak`). The operator's run, in both modes:

    ```
    cd ~/local/asyla && python3 core/tools/credentials.py exec IDP_DEPLOY_DEX_CLIENT_SECRET -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform check-mail-off IDP_DEPLOY_DEX_CLIENT_SECRET
    ```
  - `count-check` (cutover step 7, Counts; DEPLOY.md at `bb456ee`): no value, no ARG. First the
    Mini's `backup/summary.txt` is read once (as root through keycloak-db's image, read-only) and
    its sha256 must equal `unpacked`'s `keycloak-summary-sha256` (theOrg `bb456ee`
    `scripts/cutover_bundle.sh`: the sha256 of `keycloak/summary.txt`), so the counts compared are
    the Mini's copy's; not equal: exit 1, no backup run, no marker. Then
    keycloak-backup backup on d05 into the emptied `count-check/` (`docker compose --profile ops
    run --rm -T -v .../count-check:/backup keycloak-backup backup`: the `-v` replaces the
    service's `backup/` mount for that run, so the Mini's copy is untouched; no value, over
    keycloak-db's socket with stdin `/dev/null`, as `backup`), then its `summary.txt` compared
    with the Mini's `backup/summary.txt`: the `realm`, `users`, `clients`, `credentials` and `changesets` lines, sorted. `changesets` is count(*) of
    Keycloak's Liquibase changelog (theOrg bb456ee `scripts/keycloak_backup.sh:175-182`), which
    restore already requires equal (`:553`): a difference means d05 ran a different Keycloak
    against the copy, and step 7 stops (exit 1, no marker). Both are read, and `count-check/` emptied, as root through keycloak-db's image
    (`--pull never --network none`, read-only for the reads). After the backup, whatever the
    comparison, the same `find` removes everything in `count-check/` but `summary.txt`, so no
    Keycloak dump stays on disk; anything else left is exit 1, no marker. Equal: writes `counted` (`date`,
    `manifests-sha256`, `counts equal`), exit 0. Not equal: exit 1, both differing line sets
    printed (counts, not secrets), no marker. The backup failing: its exit, no marker. Refused
    (exit 3, nothing changed) on a replica, when `count-check/`, a target or `cutover-state/` is a
    symlink, with the lock busy, once `cutover-done` exists, and unless `unpacked`, both
    `restored-*`, both `started-*`, `configured` and `reset-off` are valid. Re-runnable until `cutover-done`.

    ```
    cd ~/local/asyla/projects/asyla-hosts && scripts/app_switch.sh d05 identity-platform count-check
    ```
  - `cutover-done` (after the cutover's step 8 verification): no value, no ARG. Refused (exit 3,
    nothing written) on a replica, with the lock busy, unless every marker is there and valid
    (`unpacked`, both `restored-*` naming `unpacked`'s `manifests-sha256`, both `started-*`,
    `configured` with `apply ok` and `reconcile ok`, `reset-off` with `resetPasswordAllowed
    false`, and `counted` with `counts equal` naming
    `unpacked`'s `manifests-sha256`), and unless openldap and keycloak are running
    and healthy. Writes `cutover-done` (`date`, `manifests-sha256`); once it exists it says so and
    exits 0. From then on a build's `up` starts all three services, with no value (`start_env` is empty).

    ```
    cd ~/local/asyla/projects/asyla-hosts && scripts/app_switch.sh d05 identity-platform cutover-done
    ```
  - Both restores need a valid `unpacked` marker (its `manifests-sha256` 64 hex) and take no ARG;
    each is refused (exit 3, no docker run, nothing changed) on a replica and once its own
    `restored-*` marker or `cutover-done` exists. On 0 each writes its marker (`date`, the unpacked
    `manifests-sha256`); otherwise the restore's own exit passes through with no marker (3: it
    refused a target that is not empty; 2: a mount or usage problem; 1: it failed).
  - `reset-cutover`, `unpack-bundle` and both restores refuse (exit 3, nothing touched) when `backup/`,
    `openldap-backup/` or `cutover-state/` is a symlink (both starts, `configure`, `check-reset-off` and `check-mail-off`: `cutover-state/`). The fifteen switches (these twelve, `check-mail-off`, `rollback-stop` and `rollback-reset`) run one at a time: each
    holds util-linux `flock -n` on `cutover-state/.lock` for its whole run, and refuses (exit 3,
    "another cutover switch is running") when it is busy.
- The marker gate: one marker per step in `/mnt/docker/IdentityPlatform/cutover-state/`, each
  written atomically and then synced (`sync -f`): `fetched`, `unpack-started`, `unpacked`,
  `restored-openldap` / `restored-keycloak` from the restores, and `cutover-done` from the
  `cutover-done` switch (`cutover-done` stops the starts, `reset-cutover`, `cutover-clean` and the restores;
  a `restored-*` marker stops `reset-cutover`), `started-openldap` / `started-keycloak` from the
  starts, `configured` from `configure`, `reset-off` from `check-reset-off`, `counted` from `count-check`. `start-openldap` needs `unpacked` and `restored-openldap`,
  `start-keycloak` needs `unpacked`, `restored-keycloak` and `started-openldap`, `configure` needs
  both `restored-*` and both `started-*`, `check-reset-off` those and `configured` (only with its
  `apply ok` and `reconcile ok` lines), `count-check` all of those, `unpacked` and `reset-off`
  (only with its `resetPasswordAllowed false` line), `cutover-done` those and `counted` (only
  with its `counts equal` line); `unpacked` counts only with a non-empty version equal to
  `fetched`'s, `started-openldap` only with its `admin-bind ok` line, a `restored-*` or `started-*`
  marker only when not empty. Each names the missing or invalid marker and exits 3. `restore` refuses (exit 1, never build_host.py's skip status 3) and
  points at `restore-openldap` and `restore-keycloak`. `rolled-back`, from `rollback-stop` (below),
  stops the starts, the restores, `configure`, `check-reset-off`, `check-mail-off`, `count-check`, `cutover-done` and
  `backup` (exit 3) and `up` past `cutover-done` (exit 1), until
  `rollback-reset` removes it.
- Exit codes of the fifteen cutover switches (`check-mail-off` passes its run's exit through,
  above: 1 there is mail on or not proven off): 0 done; 2 a usage error (a wrong ARG, an ARG to
  `reset-cutover`, `cutover-clean`, a restore, a start, `configure`, `check-reset-off`, `check-mail-off`, `count-check`, `cutover-done`, `rollback-stop` or `rollback-reset`); 3 refused, nothing changed (a replica, the value's name set
  in the environment, a terminal or an empty read on stdin, a marker or state check, combined with
  another switch); 1 a failure (a pull or download, a check after unpack, a target left not empty).
  unpack-bundle keeps unpack's own exit: 2 and 3 changed nothing; 1, 4 or any other failure may have
  left files: run `reset-cutover` before a retry. The restores keep the restore's own exit, as
  above. None runs on a replica.

## Rollback inside the Mini's window (M5)

When the cutover is rolled back to the Mini (theOrg `DEPLOY.md`'s 3-day rollback window), two
switches stand d05's copy down and then clear it, each its own approval, run alone from the
workstation. Both are the M5 path only (refused past any mirror-path marker), take no value and no
ARG, hold the cutover lock and never run on a replica; both are allowed after `cutover-done`. They
touch no DNS and no tunnel.

- `rollback-stop`, once traffic is back on the Mini (or before step 9): it stops keycloak, then
  openldap (keycloak reads openldap), and checks that neither runs. Containers, volumes, data dirs
  and markers are kept for inspection; keycloak-db runs on. It writes `rolled-back`, which refuses
  the gated switches, `cutover-done` and `backup` (exit 3) and `up` past `cutover-done` (exit 1).
  It needs a `restored-*` or `started-*` marker (exit 3 otherwise: nothing to stand down). Run again,
  it stops what runs, keeps the first `rolled-back` and exits 0. A stop failing, or one still
  running: exit 1, no marker.

  ```
  cd ~/local/asyla && projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform rollback-stop
  ```

- `rollback-reset`, when d05's copy is to go: it needs `rolled-back` and nothing running
  (openldap, keycloak, the ops one-shots). It removes the keycloak and openldap containers, stops
  keycloak-db, empties as root (lost+found kept; `find -xdev`, `rm --one-file-system
  --preserve-root=all`) `backup/`, `openldap-backup/`, `openldap-data/`, `openldap-config/`,
  keycloak-db's data dir, `count-check/` and `openldap-count-check/`, then removes every cutover
  marker but `fetched`, `rolled-back` last. `openldap-tls/`, `ca/`, the bundle (`cutover/`) and the
  NAS mirror are never touched. It refuses (exit 3, nothing changed) with `APP_ROOT` on the NAS
  share, a symlink, a non-dir or a mount point among its dirs (or `APP_ROOT` a mount point); exit 1,
  nothing changed, without `mountpoint` or keycloak-db's image. A failure after that is exit 1 with
  `rolled-back` kept: run it again. Then `init-db` initialises keycloak-db's emptied data dir with
  its password, once (`up` refuses an empty one: "keycloak-db's password (theOrg #1891)"), the
  build's `apps` phase alone starts it with no value, and the cutover starts over from
  `unpack-bundle` (the same bundle, as `fetched` is kept; or `cutover-clean` and `fetch-bundle` for
  a new one):

  ```
  cd ~/local/asyla && projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform rollback-reset
  cd ~/local/asyla && python3 core/tools/credentials.py exec IDP_KEYCLOAK_DB_PASSWORD -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform init-db IDP_KEYCLOAK_DB_PASSWORD
  cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d05 build --apply --only apps --app identity-platform
  cd ~/local/asyla && python3 core/tools/credentials.py exec IDP_CUTOVER_BUNDLE_IDENTITY -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform unpack-bundle IDP_CUTOVER_BUNDLE_IDENTITY MANIFESTS_SHA256 KC_SUM OL_SUM
  ```

- Tests: `scripts/tests/test_identity_platform_rollback_sh.sh` (the switches) and
  `scripts/tests/test_identity_platform_mirror_runbook.py` (this section's commands against
  `switch_env` and `switch_args`).

## Backup (M5 unit D)

`identity-platform.sh backup` is host-maintenance's nightly backup task (asyla #654; the operator's
"Yes, mirror nightly", 2026-11-16). host-maintenance runs it with stdin `/dev/null` and
`MAINT_FOREGROUND=1`, blocks until it exits and reads only the exit status: 0 counts as a fresh
backup. So it exits 0 only when every step passed, in this order (theOrg `DEPLOY.md` at `bb456ee`):

1. `openldap-backup backup`, then `openldap-backup verify` (no secret).
2. `keycloak-backup backup`, then `keycloak-backup verify`, both with stdin `/dev/null` and no
   password (theOrg #1891): keycloak-backup reaches keycloak-db over its socket (the
   `keycloak-db-socket` volume, `PGHOST=/var/run/postgresql`, `network_mode: none`), and theOrg's
   verify needs no password. The nightly run takes no value, and keycloak-db's environment holds
   none. On a build before theOrg's socket change (`e2f17119`, 2026-12) this step fails closed
   ("keycloak-db's password (theOrg #1891)", the dependency).
3. Each copy (`openldap-backup/`, `backup/`) mirrored to
   `/mnt/nas/data1/docker/IdentityPlatform/mirror/{openldap,keycloak}` once
   `/mnt/nas/data1/docker` is a mount point.

A failed step exits 1 naming it; the later steps are skipped.

- Refused (exit 3, nothing run or written, so never counted as a fresh backup): on a replica, before
  `cutover-state/cutover-done` exists (the data is the Mini's until then), when `backup/`,
  `openldap-backup/`, `mirror-stage/` or `cutover-state/` is a symlink, when combined with another
  switch, and when the cutover lock is busy.
- The lock: `backup` takes the cutover switches' exclusive `flock -n` on `cutover-state/.lock`. No
  `configure`, restore or second `backup` runs meanwhile, and a second `backup` is refused here
  (3) rather than by theOrg's own `/backup/.lock` (1).
- The stage: the copies' files are root-owned and owner-only, so `mirror-stage.sh` runs as root in
  the copy's own image (`docker run --rm --network none --pull never --user 0:0`; steps 1 and 2 just
  used it) with the copy and `mirror-stage/NAME` mounted. Under `flock -s` on the copy's `.lock`
  (theOrg's mirroring rule: it waits for a running backup) it empties the stage, copies the files
  `manifest.sha256` names and the manifest, checks them with `sha256sum -c`, copies `STATUS` last
  and chowns the stage to this user. That the images carry `flock`, `sha256sum` and `find` is an
  inference (they are Debian-based, and theOrg's own backup scripts use `flock`), not checked on d05.
- The mirror, as this user: the stage's `STATUS` must be `OK`; the mirror's `STATUS` is removed
  first, then the named files and `manifest.sha256` are copied, then `STATUS` last, so a mirror cut
  off part-way has no `STATUS`. `.work`, `.prev`, `.lock` and unnamed files never reach the stage or
  the mirror. Files an older manifest named and the current one does not stay in the mirror.
- Tests: `scripts/tests/test_identity_platform_backup_sh.sh` (stubs; the real `mirror-stage.sh`).

## Rebuild from the nas01 mirror (#1101)

After d05 is rebuilt, both copies come back from the nightly mirror above, not from the Mini's
bundle (`identity-platform.sh`'s header, "After a rebuild"). The operator commands, in order, each
run alone from the workstation:

```
cd ~/local/asyla && python3 core/tools/credentials.py exec GITLAB_TOKEN GITEA_TOKEN ASYLA_HOSTS_DEPLOY_USER ASYLA_HOSTS_DEPLOY_TOKEN THEORG_REGISTRY_PULL_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d05 build --apply --confirm d05
cd ~/local/asyla && python3 core/tools/credentials.py exec IDP_KEYCLOAK_DB_PASSWORD -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform init-db IDP_KEYCLOAK_DB_PASSWORD
cd ~/local/asyla && python3 core/tools/credentials.py exec GITLAB_TOKEN GITEA_TOKEN ASYLA_HOSTS_DEPLOY_USER ASYLA_HOSTS_DEPLOY_TOKEN THEORG_REGISTRY_PULL_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d05 build --apply --confirm d05
cd ~/local/asyla && projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform restore-mirror
cd ~/local/asyla && projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform mirror-check
cd ~/local/asyla && python3 core/tools/credentials.py exec LDAP_PROVISIONER_PASSWORD -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform leaf-issue LDAP_PROVISIONER_PASSWORD
cd ~/local/asyla && projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform leaf-schedule-install
cd ~/local/asyla && python3 core/tools/credentials.py exec IDP_LDAP_ADMIN_PASSWORD -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform start-openldap IDP_LDAP_ADMIN_PASSWORD
cd ~/local/asyla && projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform start-keycloak
cd ~/local/asyla && python3 core/tools/credentials.py exec IDP_LDAP_ADMIN_PASSWORD IDP_DEPLOY_DEX_CLIENT_SECRET -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform configure IDP_LDAP_ADMIN_PASSWORD IDP_DEPLOY_DEX_CLIENT_SECRET
cd ~/local/asyla && python3 core/tools/credentials.py exec IDP_DEPLOY_DEX_CLIENT_SECRET -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform check-reset-off IDP_DEPLOY_DEX_CLIENT_SECRET
cd ~/local/asyla && python3 core/tools/credentials.py exec IDP_DEPLOY_DEX_CLIENT_SECRET -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform check-mail-off IDP_DEPLOY_DEX_CLIENT_SECRET
cd ~/local/asyla && projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform cutover-done
```

- `check-mail-off` runs after `configure` (and `check-reset-off`), so `configured` exists and it
  runs in realm mode: it proves mail and "Forgot password?" are off in the restored realm. It
  writes no marker and is not a `cutover-done` gate; a failure (exit 1) stops the runbook here for
  the operator's decision. With `KEYCLOAK_MAIL=on` in `compose.yml` both `check-reset-off` and
  `check-mail-off` exit 1 and `cutover-done` is refused for want of `reset-off` ("Mail on" above).

- The build: d05 is not disposable, so the operator approves the exact command. The line above is
  for a d05 whose VM is gone: its `vm` phase skips a VM that still exists unless `--recreate`
  (`phase_vm` in `build_host.py`), and the rest of the build then runs on the old VM. For a d05 VM
  that still exists, the build replaces it with `--recreate`; `--confirm d05` is what `build_host.py`
  checks before it destroys d05's VM:

  ```
  cd ~/local/asyla && python3 core/tools/credentials.py exec GITLAB_TOKEN GITEA_TOKEN ASYLA_HOSTS_DEPLOY_USER ASYLA_HOSTS_DEPLOY_TOKEN THEORG_REGISTRY_PULL_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d05 build --apply --recreate --confirm d05
  ```

  Either way the first build stops in its `apps` phase (theOrg #1891): identity-platform is d05's
  first app, and its `up` pulls the images, then refuses the new, empty keycloak-db data dir (exit
  1, "empty volume: run init-db"); a failed app stops `build_host.py` there, so the later apps and
  phases do not run. Then `init-db` initialises it with its password, once ("keycloak-db's
  password (theOrg #1891)"), and the build runs again, always the first block's line, never
  `--recreate` (which would destroy the VM again): its `vm` phase skips the VM, and the other phases
  run again (inference: they are meant to be re-runnable; not proven on d05). That build's `up`
  starts keycloak-db alone, with no value, which `restore-mirror` needs running and healthy.
- `restore-mirror` refuses (exit 3, nothing changed) a mirror older than 48 hours, among other
  checks. To restore an older mirror anyway, run `restore-mirror-accept-age` in its place (the same
  switch with the age check off, with a warning):

  ```
  cd ~/local/asyla && projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform restore-mirror-accept-age
  ```

  A copy already restored (a valid `mirror-restored-*` marker) is skipped on a re-run.
- When `restore-mirror` fails part-way (exit 1, or 3 over a target it left not empty), its error
  names `reset-mirror`: it empties, as root, the dirs of each copy whose restore did not finish
  (keycloak: keycloak-db stopped, its data dir too) and removes its marker and stage; a valid
  `mirror-restored-*` is never touched and the NAS mirror is never read or written. It refuses
  (exit 3, nothing changed) past `mirror-checked`, a start or any M5 marker, with an openldap,
  keycloak or backup one-shot container, a symlink or a mount point among its dirs, `APP_ROOT` on
  the NAS share, or data no `restore-mirror` wrote. When it reset keycloak (its last line says so),
  `init-db` initialises keycloak-db's emptied data dir with its password, once, and the build's
  `apps` phase alone starts keycloak-db again with no value (`--confirm` is the `vm` phase's only;
  this phase takes the pull token and `start_env`, which is empty). Then `restore-mirror` again:

  ```
  cd ~/local/asyla && projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform reset-mirror
  cd ~/local/asyla && python3 core/tools/credentials.py exec IDP_KEYCLOAK_DB_PASSWORD -- projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform init-db IDP_KEYCLOAK_DB_PASSWORD
  cd ~/local/asyla && python3 core/tools/credentials.py exec THEORG_REGISTRY_PULL_TOKEN -- python3 projects/asyla-hosts/scripts/build_host.py d05 build --apply --only apps --app identity-platform
  cd ~/local/asyla && projects/asyla-hosts/scripts/app_switch.sh d05 identity-platform restore-mirror
  ```

- `mirror-check` compares fresh summaries with the restored ones; exit 1 prints the lines that
  differ. Do not start anything until it exits 0.
- `leaf-issue` goes after `mirror-check`, right before `start-openldap`: the restored slapd does not
  start with an empty TLS volume (theOrg `DEPLOY.md` at `bb456ee`), the restore itself starts no
  slapd, and issuing last keeps the 24-hour leaf fresh for the start and issues nothing when
  `restore-mirror` refuses. If `leaf-issue` refuses over a valid leaf (exit 3), go on.
- On this path the starts, `configure`, `check-reset-off` and `cutover-done` take `mirror-restored-openldap`,
  `mirror-restored-keycloak` and `mirror-checked` in place of `unpacked`, both `restored-*` and
  `counted`; `cutover-done` needs `reset-off` here too. `restore-openldap`, `restore-keycloak` and `count-check` are refused on it.
- Cadence: once before the Mini's rollback window closes, then quarterly as a ticket (not a
  schedule), and after a change to these switches or a theOrg repin. The proof runs on a test01
  replica of d05, never on d05 (the header of the script names the operator's steps):

  ```
  cd ~/local/asyla/projects/asyla-hosts && scripts/tests/test_identity_platform_mirror_restore_test01.sh
  ```

- Tests: `scripts/tests/test_identity_platform_mirror_runbook.py` (this section's switches and
  values against `switch_env`, in order).
