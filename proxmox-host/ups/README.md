# evilbot UPS: NUT with outlet-cycle shutdown

CyberPower CP1500PFCLCD (USB HID, `0764:0601`; seen on the host 2026-12-22) feeding evilbot + the modem/router.
Plan: `plans/offsite-failover.md` T0.4.

## What happens on a power cut

1. Mains drops → `ONBATT` alert on Telegram (via `notify-telegram.sh`, `/etc/zfs-alert.env`).
2. Battery reaches **40 % or 10 min runtime** (driver-computed LB, `ignorelb` +
   overrides; CyberPower's own LB fires too late) → `LOWBATT` alert. upsmon
   writes `/etc/killpower` and runs `ups-shutdown.sh`:
   - `pvesh create /nodes/evilbot/stopall --timeout 90 --force-stop 1` (every guest
     gets 90 s, then a hard stop)
   - `shutdown -h +0`
3. At the very end of shutdown, Debian's `/lib/systemd/system-shutdown/nutshutdown`
   sees the flag and runs `upsdrvctl shutdown`: the UPS turns its outlets **off
   60 s later** (`offdelay`) and back **on 120 s after the command once mains is
   present** (`ondelay`).
4. Mains back → outlets on → BIOS **AC BACK = Always On** boots evilbot, and
   `onboot` guests start.

Edge case: mains returns *during* the shutdown. The outlet cycle still produces an
off→on edge so the host boots. If the UPS ignores the command while on mains (some
CyberPower firmware does), `POWEROFF_WAIT=180` in `nut.conf` makes nutshutdown
force a reboot 3 min later, so the host never sits powered off waiting for someone.

## Files

```
install-nut.sh          run as root on evilbot (idempotent; --no-ups to install before the cable is in)
etc/ups.conf            usbhid-ups driver, delays, LB thresholds
etc/upsd.conf           listens on localhost only
etc/upsmon.conf.in      template; install-nut.sh fills in the generated password
bin/ups-notify.sh       NOTIFYCMD -> Telegram + syslog
bin/ups-shutdown.sh     SHUTDOWNCMD: stop guests (bounded) then halt
```

`upsd.users` and the upsmon password are generated on the host and never
committed. Re-running the installer keeps the existing password and saves
`*.bak-<timestamp>` copies of the old configs.

## Install (operator, as root on evilbot)

Prerequisites: UPS plugged in (evilbot + modem/router on the **battery** outlets,
USB cable to evilbot), `notify-telegram.sh` installed (`proxmox-host/monitoring`),
BIOS AC BACK = Always On.

```bash
cd /root/evilbot && git fetch && git checkout plan/offsite-failover   # or wherever the repo lives
bash proxmox-host/ups/install-nut.sh
```

The script prints `ups.status` (expect `OL`), charge, runtime, the low thresholds
(expect 40 / 600) and `ups.delay.shutdown` / `ups.delay.start`.

## Pull-mains test

1. `upsc cp1500@localhost ups.status` → `OL`. Note the load and runtime.
2. Pull the UPS's wall plug. Expect a 🔋 `ONBATT` Telegram alert within ~10 s.
3. Either wait for 40 % (roughly 10-20 min at evilbot's load), or speed it up with
   `upsmon -c fsd` (forced shutdown, same path as a real low battery).
4. Expect: 🛑 alert, guests stop, host powers off, and **~60 s later the UPS
   outlets go dark** (router too).
5. Plug mains back in. Within ~2 min the outlets come on and evilbot boots; the
   opsbot heartbeat watchdog sends RECOVERED.
6. Afterwards: `ls /etc/killpower` should be gone (upsmon deletes a stale flag
   when it starts, so the next ordinary shutdown won't cut power), `journalctl -t ups-shutdown -t ups-notify -b -1` shows the run.

Optional second test (the edge case): repeat with `upsmon -c fsd` while mains
stays connected. The outlets should still cycle; if they don't, the host reboots
by itself after `POWEROFF_WAIT`.

## Verified off-host (2026-12-14)

- `install-nut.sh` with `DESTDIR` + `SKIP_APT` + `SKIP_SYSTEMD`: files land with
  0640 perms, the upsmon/upsd password matches, and a re-run keeps it.
- Real NUT 2.8.0 binaries (Debian bookworm debs, same version evilbot will install)
  with `dummy-ups` standing in for the UPS and the generated upsd/upsmon configs:
  OL → OB raised `ONBATT`, OB LB raised `LOWBATT` + `SHUTDOWN`, SHUTDOWNCMD ran,
  the killpower flag was written and `upsmon -K` returned 0 (the check nutshutdown
  makes before `upsdrvctl shutdown`). Restarting upsmon deleted the stale flag.
- `usbhid-ups` 2.8.0 parsed `ups.conf` without option errors (no UPS attached there).
- `pvesh .../stopall` options `timeout` and `force-stop` confirmed in evilbot's
  PVE 8.4 API code.

Not verified: the real UPS's outlet cycle, CyberPower's delay handling, and the
guest stop timing. That is what the pull-mains test is for.
