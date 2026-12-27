#!/usr/bin/env bash
# ups-notify.sh — upsmon NOTIFYCMD. upsmon passes the message as $1 and the event
# type in $NOTIFYTYPE. Forwards to Telegram via the host's existing sender
# (proxmox-host/monitoring/bin/notify-telegram.sh, creds in /etc/zfs-alert.env).
set -uo pipefail

msg="${1:-UPS event}"
type="${NOTIFYTYPE:-?}"
case "$type" in
  ONLINE|COMMOK)            icon="✅" ;;
  ONBATT)                   icon="🔋" ;;
  LOWBATT|FSD|SHUTDOWN)     icon="🛑" ;;
  COMMBAD|NOCOMM|REPLBATT)  icon="⚠️" ;;
  *)                        icon="ℹ️" ;;
esac

status=""
if command -v upsc >/dev/null 2>&1; then
  status="$(upsc cp1500@localhost 2>/dev/null \
    | grep -E '^(ups.status|battery.charge|battery.runtime|ups.load):' | tr '\n' ' ')"
fi

logger -t ups-notify "$type: $msg ${status}"
/usr/local/bin/notify-telegram.sh "$(printf '%s UPS %s: %s\n%s' "$icon" "$type" "$msg" "$status")" \
  >/dev/null 2>&1 &
exit 0
