# CT 830 `msgbridge` — personal messaging bridges + archive + approval-gated outbox

Purpose: keep a continuous, automatic copy of the operator's own chats (Google Messages SMS/RCS,
Signal, WhatsApp, Facebook Messenger, Telegram) for Hermes to read, and give Hermes ONE narrow,
approval-gated way to send from those accounts later. Design and trade-offs: the private
hlidskjalf repo, `research/2026-12-10-message-sync-design.md`.

```
phone / accounts                       CT 830 msgbridge (no listening ports except sshd)
-----------------                      -------------------------------------------------
Google Messages (phone proxies) ─┐     mautrix@gmessages :29336 ─┐
Signal (linked device)           ├──>  mautrix@signal    :29328  ├─> tuwunel 127.0.0.1:8008
WhatsApp (linked device)         │     mautrix@whatsapp  :29318  │   (no federation, no public
Messenger (web session)          │     mautrix@meta      :29319  │    listener; one user @owner)
Telegram (MTProto user login)   ─┘     mautrix@telegram  :29317 ─┘          │
                                                                    msgsync.service (/sync)
                                                                            │
                                                     /var/lib/msgsync/archive.sqlite (FTS5)
                                                                            │
hermesbot ── ssh hermes@msgbridge ── sudo -u msgsync msgctl {status,search,export,draft,...}
                                     msgsend.timer: sends APPROVED rows only, and only while
                                     root-owned /etc/msgbridge/send-enabled exists
```

Status: **prepared, not built.** Nothing below has been run. No account is paired.

## Why it looks like this

- **One bridge stack instead of five client libraries.** The mautrix bridges (all Go, shared
  bridgev2 core, v26.11) already solve login, history transfer, reconnects, media and sending for
  all five networks. signal-cli / Telethon / whatsmeow directly would mean five integrations to
  write and keep alive; mautrix-gmessages and mautrix-meta have no maintained non-Matrix equivalent.
- **tuwunel, not Synapse.** One Rust binary with embedded RocksDB, no Postgres, ~150-300 MB RAM.
  Bridges use SQLite (`sqlite3-fk-wal`). No Docker: everything is a static binary or a .deb, so the
  unprivileged CT needs only `nesting` (no `keyctl`, which is root@pam-only).
- **Debian 13 template.** The tuwunel .deb needs glibc >= 2.39 since 1.9.4.
- **Its own CT, not hermesbot.** (1) The bridge sessions are full account access; (2) the
  send gate is a process/user boundary here: the @owner token that can post into bridged rooms is
  readable only by `msgsync`, and Hermes gets a sudo rule for `msgctl` only; (3) the daemons need
  systemd units, which hermesbot (no sudo) can't own; (4) vzdump covers it like CT 810.
- **No end-to-bridge encryption.** Loopback-only homeserver, no other server ever sees these rooms.
  Messages are plaintext at rest inside the CT (and in its vzdump), same as the Logseq CT.
- **Double puppeting via a receive-only registration** (`doublepuppet.yaml`, url null): messages the
  operator sends from the phone land as `@owner`, so the archive knows exactly who said what.

## Layout

| Path | What |
| --- | --- |
| `/etc/tuwunel/tuwunel.toml` | homeserver config (`tuwunel.toml` here) |
| `/etc/tuwunel/appservices/*.yaml` | bridge registrations + `doublepuppet.yaml` (640 root:tuwunel) |
| `/var/lib/tuwunel` | RocksDB: every bridged room/event + media store |
| `/opt/mautrix/<b>/<tag>/`, `/opt/mautrix/<b>/current` | bridge binaries (sha256-pinned) |
| `/var/lib/mautrix-<b>/{config,registration}.yaml, bridge.db` | per-bridge state, sessions (600) |
| `/var/lib/msgsync/archive.sqlite` | flat archive: rooms, messages (+FTS5), outbox |
| `/var/lib/msgsync/owner.token`, `owner.password` | @owner credentials (600 msgsync) |
| `/var/lib/msgsync/send-audit.jsonl` | one line per send attempt |
| `/etc/msgbridge/send-enabled` | **absent** = no sending at all (root creates it, on the operator's word) |
| `/usr/local/bin/msgctl` | `bin/msgctl.py` (stdlib only) |

## Build (operator, as root — Hermes has no root here)

1. **Template** (on evilbot, once): `pveam update && pveam available --section system | grep debian-13`
   then `pveam download local <that file>` and put the exact name in `terraform.tfvars`.
2. **Create the CT** (where the `hermes-lxc@pve!lxc` token lives, as for logseq-lxc / aw-hub-lxc):
   ```
   cd vm-iac/msgbridge-lxc
   cp terraform.tfvars.example terraform.tfvars   # token secret, pubkey, template name
   terraform init && terraform plan               # expect: 1 to add, vmid 830, pool hermesbots
   terraform apply
   ```
   `pct config 830` for the DHCP address; reserve it on the router.
3. **Base + hermes user** (`pct enter 830`):
   ```
   systemctl mask --now systemd-logind
   apt-get update && apt-get install -y git sudo
   useradd -m -s /bin/bash hermes && passwd -l hermes
   install -d -m 700 -o hermes -g hermes /home/hermes/.ssh
   read -r K; printf '%s\n' "$K" > /home/hermes/.ssh/authorized_keys; unset K   # Hermes pubkey
   chown hermes:hermes /home/hermes/.ssh/authorized_keys; chmod 600 /home/hermes/.ssh/authorized_keys
   usermod -aG systemd-journal hermes            # read bridge logs without sudo
   ```
4. **Install the stack** (copy this directory in, e.g. `scp -r vm-iac/msgbridge-lxc root@<ip>:/root/`):
   ```
   cd /root/msgbridge-lxc && ./install-msgbridge.sh
   # Telegram too (needs the operator's own app from https://my.telegram.org > API development tools):
   #   read -r TG_API_ID; read -rs TG_API_HASH; export TG_API_ID TG_API_HASH; ./install-msgbridge.sh
   ```
   Expect at the end: tuwunel + 4 (or 5) `mautrix@*` units + `msgsync` active, `msgctl status`
   printing empty networks, and `Sending: disabled`.
5. **Hermes access** — `fleet/install-hermes-grant.sh`, then `/etc/sudoers.d/hermes` with the usual
   `Defaults:hermes` audit block from `fleet/grant-hermes-sudo.sh` plus:
   ```
   hermes ALL=(msgsync) NOPASSWD: /usr/local/bin/msgctl
   hermes ALL=(root) NOPASSWD: /usr/bin/systemctl restart mautrix@gmessages.service, \
     /usr/bin/systemctl restart mautrix@signal.service, /usr/bin/systemctl restart mautrix@whatsapp.service, \
     /usr/bin/systemctl restart mautrix@meta.service, /usr/bin/systemctl restart mautrix@telegram.service, \
     /usr/bin/systemctl restart msgsync.service
   ```
   `visudo -cf /etc/sudoers.d/hermes`. Note what is NOT there: no rule touches `/etc/msgbridge`,
   bridge configs, or `owner.token`.
6. **Nightly vzdump**: append 830 to `nightly-guests` (read the current list first):
   `pvesh get /cluster/backup/nightly-guests --output-format json | grep -o '"vmid":"[^"]*"'` then
   `pvesh set /cluster/backup/nightly-guests --vmid <current-list>,830`.
7. Empty `/root/.ssh/authorized_keys` after pairing (step below). Recovery: `pct enter 830`.

## Pairing (operator, once per network; one sitting of ~30 min)

Use **mautrix-manager** (https://github.com/mautrix/manager, Electron) on the desktop: it does the
cookie logins (Google, Messenger) without devtools and shows QR codes for the rest. It needs to
reach the homeserver and the bridges, which only listen on the CT's loopback, so open a tunnel
with a key that can do nothing else:

```
# on the CT, as root: a forwarding-only account for the desktop's key
useradd -m -s /usr/sbin/nologin pair && install -d -m 700 -o pair -g pair /home/pair/.ssh
read -r K; printf 'restrict,port-forwarding,permitopen="127.0.0.1:8008",permitopen="127.0.0.1:29336",permitopen="127.0.0.1:29328",permitopen="127.0.0.1:29318",permitopen="127.0.0.1:29319",permitopen="127.0.0.1:29317" %s\n' "$K" > /home/pair/.ssh/authorized_keys; unset K
chown pair:pair /home/pair/.ssh/authorized_keys; chmod 600 /home/pair/.ssh/authorized_keys
cat /var/lib/msgsync/owner.password      # the login for mautrix-manager (user: owner)

# on the desktop
ssh -N -L 8008:127.0.0.1:8008 -L 29336:127.0.0.1:29336 -L 29328:127.0.0.1:29328 \
    -L 29318:127.0.0.1:29318 -L 29319:127.0.0.1:29319 -L 29317:127.0.0.1:29317 pair@<msgbridge-ip>
```
In mautrix-manager: homeserver `http://localhost:8008`, user `owner`, then add each bridge by URL
`http://localhost:<port>` (the manager's well-known discovery isn't served here). Order, lowest
risk first, one at a time, checking `msgctl status` between:

| # | Network | Login | Operator does | History it brings |
| --- | --- | --- | --- | --- |
| 1 | Signal | QR (linked device) | Signal > Settings > Linked devices > scan; **accept "transfer message history"** | all messages; media only from the last 45 days |
| 2 | Telegram | phone + code, or QR | approve the code; approve the "data export" prompt (takeout) | full server-side history |
| 3 | WhatsApp | QR or pairing code | WhatsApp > Linked devices > scan | full-sync request: ~1 year+, up to what the phone holds |
| 4 | Google Messages | Google account (cookies) + emoji tap | sign in inside the manager's window, tap the emoji on the phone | per-chat history fetched from the phone (1000 chats) |
| 5 | Messenger | messenger.com cookies + encrypted-backup PIN | sign in inside the manager; enter the Messenger PIN when asked | encrypted-chat history (pre-E2EE history: use the Facebook data download) |

History backfill happens ONCE, right after login (Matrix can't insert history into existing rooms
later), so the backfill settings in `bridge-overrides.yaml` must be final before pairing.
Afterwards: `userdel -r pair` (or keep it for re-pairs, it can only forward those ports).

### Keeping links alive
- **WhatsApp**: the phone must come online at least every ~14 days or linked devices drop
  (the bridge warns after 12 days). Many login/logout cycles in a short time have gotten accounts
  flagged; don't re-pair in a loop.
- **Google Messages**: every message is proxied through the phone, so the phone needs data.
  Google dropped QR pairing in 2026; only Google-account pairing remains, and cookie sessions made
  in a normal browser window die in 1-2 h. mautrix-manager logins have held. Don't join the
  Messages beta (it broke pairing once, Aug 2026). Re-pair = tap the emoji again (v26.10+).
- **Signal**: linked devices are dropped after ~30 days offline; the bridge stays online, so only
  a long CT outage matters.
- **Messenger**: Meta can demand a "checkpoint" on the website; the bridge then reports
  `fb-checkpoint-required`. Clear it in a browser, then relogin.
- **Telegram**: sessions persist until revoked under Settings > Devices.

Hermes watches `msgctl status` (newest message per network) and the bridges' `BAD_CREDENTIALS`
journal lines, and tells the operator when a relogin is needed.

## Sending

Off at two levels: no file `/etc/msgbridge/send-enabled` (root), and `msgctl send-approved` only
sends outbox rows in status `approved` with an `approval_ref`. Caps: 20/day total, 3/day per chat
(defaults in msgctl; override with `Environment=MSG_SEND_MAX_PER_DAY=` / `MSG_SEND_MAX_PER_ROOM_DAY=` on msgsend.service). Every attempt is in
`send-audit.jsonl`. To enable, only on the operator's word: `touch /etc/msgbridge/send-enabled`.
To kill instantly: `rm /etc/msgbridge/send-enabled` (or `systemctl stop msgsend.timer`).

The per-message approval is a policy gate (Hermes records the operator's approval), not a
cryptographic one. What the CT boundary guarantees: nothing sends while the flag is absent, nothing
sends without an approved row, and sends are rate-capped and audited.

## Media

Bridges copy media into tuwunel's store (`/var/lib/tuwunel`). Signal history media older than 45
days is gone server-side anyway. If disk grows: tuwunel's media retention settings, or set
`whatsapp.network.history_sync.media_requests.auto_request_media: false` before pairing.

## Upgrades

Bump `TUWUNEL_VER`/`TUWUNEL_SHA` or `MAUTRIX_TAG` + `SHA[...]` in `install-msgbridge.sh` (digests from
`gh api repos/mautrix/<b>/releases/latest --jq '.assets[]|.name+" "+.digest'`), rerun it, restart
the units. Configs are never regenerated; read the release notes for new required keys.
mautrix releases monthly (~16th). Telegram's bridge was rewritten in Go in v26.04; older guides
don't apply.

## Troubleshooting

- tuwunel fails with `226/NAMESPACE` (its unit sets PrivateUsers/PrivateMounts etc.): add a
  drop-in `systemctl edit tuwunel` with `PrivateUsers=no`, `PrivateMounts=no`, `ProtectProc=default`.
- `msgctl status` stuck on a network: `journalctl -u mautrix@<b> -n 100`; `BAD_CREDENTIALS` = relogin.
- Archive missing a chat: check it exists in `msgctl rooms`; bridges create portals lazily for
  chats not in the initial sync, so the first new message creates it.
