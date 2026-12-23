# CT 840 `immich` — self-hosted photo library (evaluation)

Purpose: run Immich alongside Google Photos so David can judge it (mainly search) before moving
photos and videos off Google One. Context lives in the Logseq project "Google One subscription"
(page "Phone storage cleanup").

```
phone (Immich app, backup on)  ──>  CT 840 immich :2283  (immich-server, machine-learning on CPU,
                                     Postgres + VectorChord, valkey; docker compose in /opt/immich)
NAS /tank/media/... (read-only bind mounts) ──> /mnt/nas/* ──> Immich "External libraries"
```

Status: CT created with Terraform (2026-12-20), Immich v4.0.0 installed by `install-immich.sh`.

## Why it looks like this

- **Docker compose, the upstream-supported install.** No native/LXC-script port: upgrades are
  `IMMICH_VERSION=vX install-immich` (re-fetches the release compose file, pulls, recreates).
- **Unprivileged LXC with nesting only.** Docker works on PVE 8.4 without `keyctl`. If a
  container fails with a keyctl/permission error, root@pam on evilbot:
  `pct set 840 --features nesting=1,keyctl=1 && pct reboot 840`.
- **Uploads and DB on local-lvm (NVMe), 96 GB.** Postgres must not live on a network share.
  Phone-app uploads during the evaluation land in `/opt/immich/library`. Before the full Google
  Takeout import (~536 GB), either grow the disk or move `UPLOAD_LOCATION` to a tank bind mount.
  **Planned (Logseq task 183737):** `move-uploads-to-nas.sh` moves uploads to
  `/tank/private/phone_content/immich-upload` (host uid 100000, read-write `mp2` at
  `/mnt/nas/immich-upload`), so phone uploads live inside the one by-year phone tree.
  Run `bash move-uploads-to-nas.sh host` as root on evilbot, then `sudo bash move-uploads-to-nas.sh ct`
  inside the CT during the grant window it opens. The External Library on `/mnt/nas/phone_content`
  must exclude `**/immich-upload/**`.
- **NAS content read-only.** Existing NAS photos are added as External Libraries through
  read-only bind mounts (root@pam only, the hermes-lxc token can't add host paths):
  ```
  pct set 840 -mp0 /tank/private/phone_content,mp=/mnt/nas/phone_content,ro=1 \
              -mp1 /tank/media/Photos,mp=/mnt/nas/Photos,ro=1
  pct reboot 840
  ```
  Files must be world-readable (the CT's root is uid 100000 on the host).
- **ML on CPU.** Smart search (CLIP) and face recognition run on the CT's 4 cores. The first
  pass over a large library takes hours to days. The RTX 3070 on evilbot could take it later
  (`-cuda` ML image + GPU passthrough to the CT, root@pam), but it's shared with ComfyUI/Ollama.
- **Off-LAN phone access**: not yet. Options: evilbot's tailnet subnet route (if the ACL lets
  David's devices reach 192.168.0.59:2283), or Tailscale on the CT.

## Layout

| Path | What |
| --- | --- |
| `/opt/immich/docker-compose.yml` | release compose file (pinned by `IMMICH_VERSION` in `.env`) |
| `/opt/immich/docker-compose.override.yml` | passes `/mnt/nas` read-only into immich-server |
| `/opt/immich/.env` | mode 600; random `DB_PASSWORD`, TZ, paths |
| `/opt/immich/library` | uploads, thumbnails, encoded video |
| `/opt/immich/postgres` | database |
| `/usr/local/sbin/install-immich` | this module's `install-immich.sh` |

Port: `2283/tcp` (web UI + API + phone app), LAN `http://192.168.0.59:2283`.

## Steps

1. `terraform apply` (token `hermes-lxc@pve!lxc`, pool hermesbots, same as aw-hub).
2. Reserve the DHCP lease on the router (MAC in `pct config 840`).
3. `scp install-immich.sh root@<ip>:/usr/local/sbin/install-immich && ssh root@<ip> install-immich`.
4. Open `http://<ip>:2283`, create the admin account (David, his own password).
5. Bind mounts above (root@pam), then add External Libraries in Administration > External Libraries.
6. Fleet treatment (done 2026-12-21): `sudo` + user `hermes` (pubkey only, password locked),
   `fleet/install-hermes-grant.sh`, systemd-logind masked, and the standing allowlist
   `/etc/sudoers.d/hermes` (audit `Defaults:hermes` block from `fleet/grant-hermes-sudo.sh`):
   ```
   hermes ALL=(root) NOPASSWD: /usr/local/sbin/install-immich, \
     /usr/bin/docker ps, /usr/bin/docker ps *, /usr/bin/docker logs *, \
     /usr/bin/docker compose --project-directory /opt/immich ps, \
     /usr/bin/docker compose --project-directory /opt/immich restart, \
     /usr/bin/docker compose --project-directory /opt/immich restart *
   ```
   `/root/.ssh/authorized_keys` is empty. Recovery is `pct enter 840` on evilbot. sudo resets the
   environment, so a version bump (`IMMICH_VERSION=...`) or Tailscale install needs `hermes-grant`.

Terraform ignores `mount_point` (lifecycle) because the bind mounts are root@pam `pct set`
changes; without it, `terraform apply` would strip them.
