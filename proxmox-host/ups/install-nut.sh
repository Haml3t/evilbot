#!/usr/bin/env bash
# install-nut.sh — NUT for the CyberPower CP1500PFCLCD on evilbot (run as root, on evilbot).
#
#   bash proxmox-host/ups/install-nut.sh            # install / re-run (idempotent)
#   bash proxmox-host/ups/install-nut.sh --no-ups   # install even if the UPS isn't plugged in yet
#
# What it does: apt install nut-server nut-client; writes /etc/nut/{nut.conf,ups.conf,
# upsd.conf,upsd.users,upsmon.conf} (upsmon password generated here, kept on re-run,
# never in git); installs ups-notify.sh + ups-shutdown.sh to /usr/local/sbin; enables
# the driver, upsd and upsmon; prints the live UPS status.
#
# Testing hooks (used to check this script off-host; leave unset on evilbot):
#   DESTDIR=/tmp/x   write every file under /tmp/x instead of /
#   SKIP_APT=1       don't apt install
#   SKIP_SYSTEMD=1   don't touch services or query the UPS
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
D="${DESTDIR:-}"
NO_UPS=0
[ "${1:-}" = "--no-ups" ] && NO_UPS=1

say() { printf '\n== %s\n' "$*"; }

if [ -z "$D" ] && [ "$(id -u)" -ne 0 ]; then
  echo "run as root on evilbot" >&2; exit 1
fi

# The UPS on evilbot enumerates as 0764:0601 (older CP1500PFCLCD units: 0501). Refuse to enable a driver for a UPS that
# isn't there (the driver would just crash-loop) unless --no-ups.
if [ -z "${SKIP_SYSTEMD:-}" ] && [ "$NO_UPS" -eq 0 ]; then
  if ! lsusb -d 0764:0601 >/dev/null 2>&1; then
    echo "CyberPower UPS (USB 0764:0601) not found. Plug in its USB cable, or re-run with --no-ups." >&2
    exit 1
  fi
fi

if [ -z "${SKIP_APT:-}" ]; then
  say "apt install nut-server nut-client"
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends nut-server nut-client
fi

etc="$D/etc/nut"
install -d -m 0750 "$etc"

say "configs -> $etc"
# Back up whatever the package (or an earlier run) left, once per run.
stamp="$(date +%Y%m%d-%H%M%S)"
for f in nut.conf ups.conf upsd.conf upsd.users upsmon.conf; do
  if [ -f "$etc/$f" ]; then cp -p "$etc/$f" "$etc/$f.bak-$stamp"; fi
done

# Keep the existing upsmon password on re-runs so upsd and upsmon stay in step.
pw=""
if [ -f "$etc/upsd.users" ]; then
  pw="$(sed -n 's/^[[:space:]]*password[[:space:]]*=[[:space:]]*//p' "$etc/upsd.users" | head -n1)"
fi
[ -n "$pw" ] || pw="$(head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 24)"

cat > "$etc/nut.conf" <<'EOF'
# Installed by evilbot proxmox-host/ups/install-nut.sh
MODE=standalone
# After nutshutdown runs `upsdrvctl shutdown` (outlets off in offdelay=60 s), wait
# this long and then force a reboot. Normally the UPS has cut power by then. If it
# didn't (mains came back mid-shutdown and the UPS ignored the command), the host
# reboots by itself instead of sitting powered off until someone visits.
POWEROFF_WAIT=180
EOF

install -m 0640 "$HERE/etc/ups.conf"  "$etc/ups.conf"
install -m 0640 "$HERE/etc/upsd.conf" "$etc/upsd.conf"

umask 077
cat > "$etc/upsd.users" <<EOF
# Installed by evilbot proxmox-host/ups/install-nut.sh (password generated on the host)
[upsmon]
  password = $pw
  upsmon primary
EOF
sed "s|@UPSMON_PASSWORD@|$pw|" "$HERE/etc/upsmon.conf.in" > "$etc/upsmon.conf"
umask 022
chmod 0640 "$etc/upsd.users" "$etc/upsmon.conf"
if [ -z "$D" ]; then
  chown root:nut "$etc" "$etc"/*.conf "$etc/upsd.users"
fi

say "scripts -> $D/usr/local/sbin"
install -d "$D/usr/local/sbin"
install -m 0755 "$HERE/bin/ups-notify.sh"   "$D/usr/local/sbin/ups-notify.sh"
install -m 0755 "$HERE/bin/ups-shutdown.sh" "$D/usr/local/sbin/ups-shutdown.sh"
# upsmon runs NOTIFYCMD as the unprivileged nut user, so the Telegram creds must be
# group-readable by nut (they were root-only 0600; first real ONBATT on 2026-12-22
# logged "missing/unreadable /etc/zfs-alert.env" and sent nothing).
if [ -f "$D/etc/zfs-alert.env" ] && [ -z "${SKIP_SYSTEMD:-}" ]; then
  chgrp nut "$D/etc/zfs-alert.env" && chmod 0640 "$D/etc/zfs-alert.env"
fi
if [ ! -x "$D/usr/local/bin/notify-telegram.sh" ]; then
  echo "note: $D/usr/local/bin/notify-telegram.sh missing: UPS alerts will only go to syslog"
  echo "      (install it from proxmox-host/monitoring/bin/)"
fi

# The Debian package ships the hook that turns /etc/killpower into the outlet cycle.
if [ -z "$D" ] && [ ! -x /lib/systemd/system-shutdown/nutshutdown ]; then
  echo "WARNING: /lib/systemd/system-shutdown/nutshutdown missing: outlets will NOT cycle" >&2
fi

if [ -n "${SKIP_SYSTEMD:-}" ]; then
  say "SKIP_SYSTEMD set: not starting services"; exit 0
fi

say "services"
rm -f /etc/killpower    # a stale flag would make the next ordinary shutdown cut power
upsdrvsvcctl resync || true           # (re)generates nut-driver@cp1500 from ups.conf
systemctl enable nut-driver-enumerator.path nut-driver.target nut-server.service nut-monitor.service nut.target
if [ "$NO_UPS" -eq 0 ]; then
  systemctl restart nut-driver@cp1500.service
fi
systemctl restart nut-server.service nut-monitor.service

say "status"
sleep 5
if [ "$NO_UPS" -eq 0 ]; then
  upsc cp1500@localhost 2>/dev/null | grep -E '^(device.model|ups.status|battery.charge|battery.charge.low|battery.runtime|battery.runtime.low|ups.load|ups.delay.shutdown|ups.delay.start):' \
    || echo "upsc failed: journalctl -u nut-driver@cp1500 -u nut-server -n 50"
  upscmd -l cp1500@localhost 2>/dev/null | grep -E 'shutdown|load' || true
fi
systemctl --no-pager --lines=0 status nut-server.service nut-monitor.service | grep -E '●|Active:' || true
echo
echo "Done. Next: the pull-mains test in proxmox-host/ups/README.md."
