# Off-site failover while the operator travels

Goal: if evilbot loses power or hangs while nobody is home (first window:
Dec 22 - Jan 3), the agent and the knowledge-graph automation keep running from a
cloud standby, the operator is told, and evilbot comes back by itself when power does.

Status (2026-12-27): section 1 (power) done and tested 2026-12-22. The cloud standby is
not built; it waits on the VPS (T1.1).

## What actually breaks today when evilbot dies

| Piece | Lives on | Effect of evilbot down |
|---|---|---|
| Hermes gateway (Telegram bot, crons) | hermesbot CT 700 | bot silent, all crons stop |
| Logseq graph | Logseq cloud (source of truth) | **graph is safe**; only the headless client CT 810 and its ~22 crons stop |
| Long-term memory (Hindsight) | LAN host :8888 | unavailable; agent runs without it |
| Monitoring dead-man's switch | opsbot CT 600 | **also on evilbot**, so a whole-host outage sends no alert at all |
| Off-site backups | B2 (host config/system only) | vzdump images and agent state are not off-site |

Boot history shows unexplained gaps (e.g. 2026-12-03 18:19 -> 21:44 local, no clean
shutdown logged), plus two power cuts 2026-11-18/19. Unclear whether the host came back
on its own or someone pressed the button.

## Design

### 1. Power: come back by itself (cheap, do first)
- **BIOS** (Gigabyte Z390, F10): `Settings > Platform Power > AC BACK = Always On`.
  In person only. Test: pull the plug, plug it back in, host must boot.
- **Guests**: confirm `onboot: 1` (and startup order: nas, then hindsight/logseq,
  then hermesbot) on every guest that matters. Needs root (`grep onboot /etc/pve/...`).
- **UPS** (CyberPower CP1500PFCLCD, pure sine, USB HID) on evilbot + router/modem.
  NUT on evilbot as server (`usbhid-ups`). On low battery: shut guests + host, then
  `upsdrvctl shutdown` so the UPS **cuts its outlets** and restores them when mains
  returns (`ondelay`). Without that last step, if mains returns before the battery
  dies the host stays off forever, because AC never "came back" from its point of view.
- **Remote hard reset**: a smart plug between UPS and host (with AC BACK = Always On)
  turns "host hung" into "toggle the plug from the phone". Optional, ~$15.

### 2. Alerting that survives the host
- Move the dead-man's switch off evilbot: the cloud standby receives the 15-min
  heartbeat (same forced-command SSH pattern as opsbot) and alerts via the Telegram
  Bot API directly if it goes stale > 20 min.

### 3. Cloud standby (one small VM)
- One VPS. Recommended 2026-12-27: Vultr Atlanta, 2 vCPU / 4 GB / 80 GB, $20/mo, billed
  hourly. Hetzner CX33 and OVH VPS-2 (both 8 GB, ~$10/mo) are sold out for Linux. 4 GB is
  tight (gateway ~0.9 GB + Logseq worker ~1.4 GB): add swap, limit parallel jobs,
  resize to 8 GB if needed. Joins the tailnet. Location doesn't matter:
  Telegram and Logseq cloud are both remote anyway.
- **Hermes, warm standby**: same Hermes version installed; hermesbot pushes
  `~/.hermes` (config, skills, memories, cron, scripts, state, auth) every 15 min via
  rsync over the tailnet, excluding caches and the 2.3 GB session db (weekly).
  Gateway **installed but stopped**.
- **Logseq, warm standby**: second headless sync client (same install as CT 810's
  runbook), synced continuously so it's current, crons **disabled**.
- **Fencing (the hard part)**: Telegram long-polling allows one consumer per bot
  token, and two Logseq cron sets would double-write. A single lease decides who's
  active:
  - standby watchdog: hermesbot heartbeat stale > 20 min -> take lease, start
    gateway + enable Logseq crons, alert "failed over".
  - hermesbot gateway and CT 810 crons get an `ExecStartPre`/wrapper that checks the
    lease on the standby and **refuses to start** while the standby holds it.
  - hand-back: when evilbot is healthy for 30 min, the standby asks in Telegram;
    on "hand back" it syncs state back to hermesbot, stops, releases the lease.
- Degraded while failed over: no Hindsight, no local GPU/Ollama, no NAS/Jellyfin,
  no LAN hosts. Telegram, Logseq, web research, crons that only need the internet
  keep working.

### 3b. On-demand variant (proposed 2026-12-27, awaiting operator decision)
- Watcher: scheduled Cloudflare Worker (receives heartbeats, holds the lease, alerts).
- State: encrypted restic repo on R2, every 15 min.
- After 20 min of silence the Worker creates the VPS from a saved image; it restores
  state, takes the lease and starts. Destroyed after hand-back.
- Vultr bills stopped servers, so destroy/recreate rather than power off. AWS EC2 does
  not bill compute while stopped (disk only): the fallback option.
- Build and drill on the always-on VPS first, then image it and destroy it.

### 3c. Mini PC at a friend's house (option, 2027-01-01)
- Always-on box replaces the VPS; the Worker still holds the lease, so a network split
  cannot start two gateways. Outbound Tailscale only, no router changes.
- Needs 8 GB RAM minimum (16 preferred), SSD, Ethernet, power-on after outage.
- Encrypt the disk (host has physical access) with TPM or remote unlock.
- Prefer a friend in another city: a local one can share the same storm outage.
- Not a cost win over 3b; gains are faster takeover, more RAM, off-site backup.

### 4. Off-site copies
- The standby itself is the off-site copy of agent state.
- Add CT 810 hourly graph snapshots (latest only) to the restic -> B2 leg.

## Work breakdown

| ID | Task | Who | Gate |
|---|---|---|---|
| T0.1 | AC BACK = Always On, plug-pull test | operator (in person) | host boots after plug-in |
| T0.2 | Check/set guest `onboot` + order | operator (root cmd) | all critical guests up after reboot |
| T0.3 | Buy UPS (evilbot + router) | operator | ordered 2026-12-14 (Amazon CP1500PFCLCD, $239.95), ETA Dec 17-18 |
| T0.4 | NUT server + FSD + `upsdrvctl shutdown` | agent writes, operator installs | pull mains: clean shutdown, mains back: host boots. Written 2026-12-14: `proxmox-host/ups/` (install-nut.sh + README test) |
| T1.1 | Create VPS account + server, add to tailnet | operator | ssh works |
| T1.2 | Provision standby: Hermes + Logseq CLI (idempotent install.sh) | agent | both run by hand |
| T1.3 | State sync hermesbot -> standby (rsync, 15 min) | agent | standby state < 20 min old |
| T1.4 | Lease + watchdog + fencing wrappers | agent writes, operator installs on hermesbot/CT 810 | never two gateways in drill |
| T1.5 | Heartbeat watchdog off-host | agent | stop heartbeats -> alert in 20 min |
| T2.1 | Drill: stop hermesbot + CT 810 for 30 min | both, before Dec 20 | failover, Telegram replies, hand-back clean |
| T2.2 | Graph snapshot to B2 | agent writes, operator installs | snapshot listed in B2 |

The original T2.1 deadline (Dec 20) passed without a VPS. New target: drill by Dec 30.

## Open questions
1. VPS provider: Vultr recommended 2026-12-27, operator to confirm by creating it.
2. Hand-back: automatic or ask first? (Plan assumes ask.)
3. Did the host self-boot after the Nov outages? (Decides urgency of T0.1.)
4. ~~One UPS now or wait?~~ Resolved 2026-12-14: bought one at $239.95; the price watch continues for the second (desktop) unit only.
