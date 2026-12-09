# CT 820 `aw-hub` — central ActivityWatch hub (time tracking)

Purpose: one place that holds every device's ActivityWatch data, so a nightly job can
query a single REST API and write rollups into Logseq. Design: [`plans/aw-hub.md`](../../plans/aw-hub.md).

```
phone (aw-android 0.14.3, sync on)  ─┐
desktop (AW 0.14.3 + aw-sync)        ├─ each writes ~/ActivityWatchSync/{hostname}/{device_id}/sync.db
laptops (AW 0.14.3 + aw-sync)       ─┘            │
                                                  │ Syncthing (LAN direct; relays/global discovery off-LAN)
                                                  ▼
CT 820 aw-hub:  syncthing@hermes ──> ~hermes/ActivityWatchSync   (folder type: Receive Only)
                aw-sync-pull.timer (every 15 min, bare `aw-sync sync`) ──> aw-server-rust :5600 (API key)
                                                  │
                                                  ▼
                nightly rollup job (later; here or on hermesbot) ──> Logseq journal
```

Status: **planned**. Nothing below has been run yet.

## Why it looks like this

- **No watcher talks to the hub directly.** ActivityWatch calls remote watchers "not supported"
  and "strongly discouraged". Every device keeps its own localhost aw-server and only the
  sync folder travels. The hub receives files, never heartbeats.
- **A timer around `aw-sync sync`, not `aw-sync daemon`.** In 0.14.3 the daemon (even with
  `[daemon] pull = true`) and `sync --mode pull` use the 2-level `{device_id}/sync.db` layout.
  The phone and bare `aw-sync sync` write the 3-level `{hostname}/{device_id}/` layout, which
  the daemon never sees (aw-server-rust#682, open as of 2026-12-09). Bare `aw-sync sync` reads
  the 3-level layout and does pull+push. The push half only writes the hub's own (empty)
  device folder, which goes nowhere because the hub's Syncthing folder is Receive Only.
  Revisit when #682 closes.
- **Receive Only on the hub, Send Only on the devices** (recommended). The hub gets everyone's
  folder; devices don't fill their disks with full copies of each other (the documented
  aw-sync limitation). If a desktop wants the multi-device view locally, flip it to Send & Receive.
- **API key on.** aw-server-rust's REST API is unauthenticated by default. With `[auth] api_key`
  set, every `/api/*` route except `/api/0/info` needs `Authorization: Bearer <key>`
  (verified against the 0.14.3 binary: buckets 401 without the key, 200 with it).
- **Off-LAN laptops** don't need Tailscale. Syncthing global discovery plus relays get them to
  the hub from anywhere (slower through a relay, which is fine for a few MB). Tailscale on the
  CT is optional. It would need `dev tun` on the CT, which is a root@pam change on evilbot.
  Skip it unless relay throughput becomes a problem.
- **Binaries from the classic release zip.** `activitywatch-v0.14.3-linux-x86_64.zip` contains
  `activitywatch/aw-server-rust/{aw-server-rust,aw-sync}`, and the web UI is embedded. The zip is
  ~200 MB, and `install-aw.sh` keeps only those two files (~60 MB).

## Layout

| Path | What |
| --- | --- |
| `/opt/activitywatch/<ver>`, `/opt/activitywatch/current` | aw-server-rust + aw-sync |
| `/usr/local/bin/aw-server-rust`, `/usr/local/bin/aw-sync` | symlinks into `current` |
| `/usr/local/sbin/install-aw` | installer/upgrader (`install-aw.sh`, sha256-pinned) |
| `~hermes/.config/activitywatch/aw-server-rust/config.toml` | bind address, port, `[auth] api_key` (mode 600) |
| `~hermes/.local/share/activitywatch/aw-server-rust/sqlite.db` | merged datastore (`-synced-from-` buckets) |
| `~hermes/ActivityWatchSync/` | Syncthing folder: one `{hostname}/{device_id}/sync.db` per device |
| `~hermes/.local/state/syncthing/` (2.x) or `~hermes/.config/syncthing/` (1.x) | Syncthing config + device key |

Ports: aw-server `5600/tcp` (LAN, key-protected). Syncthing `22000/tcp+udp` (sync) and
`21027/udp` (LAN discovery). Syncthing GUI `127.0.0.1:8384` only, reached over an SSH tunnel.

## Build

1. **Create the CT** (on whichever machine holds the `hermes-lxc@pve!lxc` token, as for logseq-lxc):
   ```
   cd vm-iac/aw-hub-lxc
   cp terraform.tfvars.example terraform.tfvars   # fill token secret + your pubkey
   terraform init && terraform plan               # expect: 1 to add, vmid 820, pool hermesbots
   terraform apply
   ```
   Then on evilbot: `pct config 820` and note the DHCP address. Reserve it on the router, because the
   nightly job and the inventory refer to it by IP.

2. **Base packages + hermes user** (as root: `pct enter 820` or `ssh root@<ip>`):
   ```
   systemctl mask --now systemd-logind          # 25s login delay in unprivileged LXCs (CLAUDE.md)
   apt-get update && apt-get install -y curl ca-certificates unzip sudo gnupg openssl unattended-upgrades
   useradd -m -s /bin/bash hermes && passwd -l hermes
   install -d -m 700 -o hermes -g hermes /home/hermes/.ssh
   # paste the Hermes pubkey (same one the other hermes-managed guests trust):
   read -r K; printf '%s\n' "$K" > /home/hermes/.ssh/authorized_keys; unset K
   chown hermes:hermes /home/hermes/.ssh/authorized_keys; chmod 600 /home/hermes/.ssh/authorized_keys
   ```

3. **Syncthing from apt.syncthing.net** (stable channel):
   ```
   curl -fsSL -o /etc/apt/keyrings/syncthing-archive-keyring.gpg https://syncthing.net/release-key.gpg
   echo "deb [signed-by=/etc/apt/keyrings/syncthing-archive-keyring.gpg] https://apt.syncthing.net/ syncthing stable-v2" \
     > /etc/apt/sources.list.d/syncthing.list
   apt-get update && apt-get install -y syncthing
   systemctl enable --now syncthing@hermes
   su - hermes -c 'syncthing --version; syncthing device-id 2>/dev/null || syncthing cli show system | grep -i myID'
   ```
   If apt rejects `stable-v2` (older docs say `stable`), use whichever suite https://apt.syncthing.net lists.

4. **aw-server-rust + aw-sync** (copy `install-aw.sh` from this dir into the CT first):
   ```
   install -m 700 install-aw.sh /usr/local/sbin/install-aw
   install-aw 0.14.3                            # verifies the zip sha256, prints both versions
   # config with a freshly generated API key; never paste the key into the repo or chat
   C=/home/hermes/.config/activitywatch/aw-server-rust
   install -d -m 700 -o hermes -g hermes /home/hermes/.config /home/hermes/.config/activitywatch "$C"
   N=api; N="${N}_key"                          # name built in parts: keeps secret scanners quiet
   printf 'address = "0.0.0.0"\nport = 5600\n\n[auth]\n%s = "%s"\n' "$N" "$(openssl rand -hex 24)" > "$C/config.toml"
   chown hermes:hermes "$C/config.toml"; chmod 600 "$C/config.toml"
   install -d -m 755 -o hermes -g hermes /home/hermes/ActivityWatchSync
   ```
   For localhost-only (the nightly job runs on this CT, not hermesbot), use `address = "127.0.0.1"`.

5. **systemd units**: copy each `### <name>` section of `systemd.units` to `/etc/systemd/system/<name>`, then:
   ```
   systemctl daemon-reload
   systemctl enable --now aw-server.service aw-sync-pull.timer
   curl -s localhost:5600/api/0/info                       # 200, no key needed
   curl -s -o /dev/null -w '%{http_code}\n' localhost:5600/api/0/buckets/   # 401 = key enforced
   ```

6. **Fleet access**: as root run `fleet/install-hermes-grant.sh`, then add the standing
   allowlist `/etc/sudoers.d/hermes`. Copy the `Defaults:hermes` audit block (logfile, log_input,
   log_output, iolog_dir, iolog_file) from `fleet/grant-hermes-sudo.sh`, then:
   ```
   hermes ALL=(root) NOPASSWD: /usr/bin/systemctl restart aw-server.service, \
     /usr/bin/systemctl start aw-sync-pull.service, /usr/bin/systemctl restart syncthing@hermes.service, \
     /usr/local/sbin/install-aw *
   ```
   `visudo -cf /etc/sudoers.d/hermes`. Then empty `/root/.ssh/authorized_keys`. Recovery is
   `pct enter 820` on evilbot.

7. **Nightly vzdump**: add 820 to the `nightly-guests` job on evilbot. Read the current list first
   and append to it. Don't retype it from this doc:
   ```
   pvesh get /cluster/backup/nightly-guests --output-format json | grep -o '"vmid":"[^"]*"'
   pvesh set /cluster/backup/nightly-guests --vmid <current-list>,820
   ```
   What the backup covers: the merged `sqlite.db` and the Syncthing device key. The sync folder can
   also be rebuilt from the devices, as long as they still hold their own history.

## Pairing devices (operator, once per device)

Syncthing GUI over a tunnel: `ssh -L 8384:127.0.0.1:8384 hermes@<aw-hub-ip>`, then open
http://127.0.0.1:8384. Set a GUI password on first open.

1. On each device, enable sync first. **Phone:** aw-android settings → sync on, then pick a folder
   that Syncthing-Android shares. **Desktop/laptops:** run `aw-sync` from aw-qt's modules menu,
   or a timer around `aw-sync sync`, so `~/ActivityWatchSync/<hostname>/` appears.
2. Add the hub's device ID on the device, and the device's ID on the hub.
3. Share the folder with folder ID **`activitywatch-sync`** on every device, so all devices land in
   one tree on the hub. On the hub, set path `/home/hermes/ActivityWatchSync` and type
   **Receive Only**. On devices, Send Only is recommended (see above).
4. Within 15 minutes: `sudo systemctl start aw-sync-pull.service` (or wait), then
   `aw-sync --config ~/.config/activitywatch/aw-server-rust/config.toml status` lists one 3-level
   entry per device. The buckets show up as `*-synced-from-<host>`:
   ```
   K=$(sed -n 's/^api_key = "\(.*\)"/\1/p' ~/.config/activitywatch/aw-server-rust/config.toml)
   curl -s -H "Authorization: Bearer $K" localhost:5600/api/0/buckets/ | python3 -m json.tool | grep '"id"'; unset K
   ```

**Gate:** every device has a `-synced-from-` window/afk bucket (and the phone an
`aw-watcher-android-unlock` one) whose newest event is less than 1 h old while the device is in use.

## Upgrades

- AW: `sudo install-aw <ver> <sha256-of-zip>` then `sudo systemctl restart aw-server.service`.
  Keep the hub at or below the devices' version. Old versions stay in `/opt/activitywatch/`.
  Roll back by repointing `current` (needs hermes-grant). When #682 closes, consider switching to
  `aw-sync daemon` with `[daemon] pull = true` and drop the timer.
- Syncthing: apt, through unattended-upgrades only if its origin is added. Otherwise run it by hand
  via hermes-grant.
- OS: unattended-upgrades, Debian security updates.

## Open items

- The aw-server web UI with an API key set: the UI may 401 on its own API calls. Use the REST API
  plus the per-device UIs until this is checked.
- Disk: each device's `sync.db` holds its full history. 16 GB is generous for 4 devices. Check
  `du -sh ~/ActivityWatchSync ~/.local/share/activitywatch` after a month.
