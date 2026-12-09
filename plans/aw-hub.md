# Plan: aw-hub — central ActivityWatch hub (CT 820)

**Goal:** one queryable store of screen/app time from every device, feeding a nightly
rollup into Logseq. IaC + runbook: [`vm-iac/aw-hub-lxc/`](../vm-iac/aw-hub-lxc/RUNBOOK.md).

## Design

- **Collectors stay local.** The phone runs aw-android 0.14.3 with sync on. The desktop and laptops
  run ActivityWatch 0.14.3 (aw-server-rust on localhost, aw-watcher-window/afk, aw-watcher-web in
  Chrome) plus aw-sync. Each device writes only its own `{hostname}/{device_id}/sync.db` in
  `~/ActivityWatchSync`.
- **Transport is Syncthing.** Every device shares folder `activitywatch-sync` with the hub. Off-LAN
  laptops reach it via global discovery and relays, so no Tailscale is needed on the CT.
- **Hub (CT 820, Debian 12, unprivileged, 2 cores / 1 GB / 16 GB, onboot, DHCP on vmbr0,
  pool hermesbots):** `syncthing@hermes`, `aw-server` (aw-server-rust 0.14.3, API key on, :5600),
  and `aw-sync-pull.timer` running bare `aw-sync sync` every 15 min.
  It uses a timer instead of the daemon because the daemon can't read the 3-level layout (aw-server-rust#682).
- **Nightly rollup (later):** a systemd timer, here or on hermesbot. It queries
  `/api/0/query/` with the Bearer key and merges with Logseq task status history. It writes a
  `#TimeLog` block per journal day.
- **Backups:** nightly vzdump (`nightly-guests` + 820). The devices remain the origin of their own data.

## Status

- [x] IaC module + runbook + inventory entry (status: planned), this PR
- [ ] `terraform apply` + bootstrap (RUNBOOK steps 1–7), by the operator
- [ ] Pair phone, desktop and laptops. Gate: fresh `-synced-from-` buckets per device
- [ ] Add 820 to `nightly-guests` vzdump
- [ ] Nightly rollup script (separate PR)
- [ ] Re-evaluate `aw-sync daemon` once #682 is fixed

## Open questions

- Should the API bind to the LAN (rollup on hermesbot) or to localhost (rollup on the CT)? The
  RUNBOOK defaults to LAN plus the key.
- Does the embedded web UI work with an API key set?
- Disk growth per device after a month.
