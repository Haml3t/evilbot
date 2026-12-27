#!/usr/bin/env bash
# ups-shutdown.sh — upsmon SHUTDOWNCMD on evilbot (runs as root).
# 1. alert, 2. stop all guests with a bounded timeout (force-stop stragglers),
# 3. halt the host. pve-guests would also stop guests during a plain shutdown, but
# with each guest's own timeout (up to 180 s each); on battery we want a hard bound.
# The outlet cycle happens later: nutshutdown (systemd-shutdown hook) sees
# /etc/killpower and runs `upsdrvctl shutdown`.
set -uo pipefail

GUEST_TIMEOUT="${GUEST_TIMEOUT:-90}"   # seconds per guest before force-stop
node="$(hostname -s)"

logger -t ups-shutdown "power-fail shutdown: stopping guests (timeout ${GUEST_TIMEOUT}s)"
timeout 10 /usr/local/bin/notify-telegram.sh \
  "🛑 UPS low battery: stopping all guests (≤${GUEST_TIMEOUT}s each), then halting the host. It boots again when mains returns." \
  >/dev/null 2>&1 || true

if command -v pvesh >/dev/null 2>&1; then
  if ! timeout $((GUEST_TIMEOUT + 120)) pvesh create "/nodes/${node}/stopall" \
        --timeout "$GUEST_TIMEOUT" --force-stop 1 >/dev/null 2>&1; then
    logger -t ups-shutdown "stopall failed or timed out; pve-guests will stop the rest"
  fi
fi

logger -t ups-shutdown "halting host"
exec /sbin/shutdown -h +0 "UPS power-fail shutdown"
