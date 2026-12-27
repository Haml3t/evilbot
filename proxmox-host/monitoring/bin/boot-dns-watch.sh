#!/usr/bin/env bash
# boot-dns-watch.sh — after boot, make sure name resolution actually works.
#
# Why: after the router/modem lose power with evilbot (2026-12-14 power cut, and the
# 2026-12-22 UPS pull-mains test), evilbot came up ~1 min before the WAN and then
# stayed unable to resolve names for the whole boot (chrony never picked an NTP
# source, Hermes got gaierror on every provider) while traffic to raw IPs worked
# (Telegram fallback IPs, Tailscale DERP). A second reboot of evilbot, with the WAN
# already up, fixed it. Root cause not pinned yet, so this script (a) logs enough
# to pin it next time, (b) tries cheap repairs, (c) reboots once as a last resort.
#
# Runs once per boot (boot-dns-watch.service). Logs to the journal, tag boot-dns:
#   journalctl -t boot-dns -b
set -uo pipefail

TAG=boot-dns
NAME=${BOOT_DNS_NAME:-api.telegram.org}
INTERVAL=${BOOT_DNS_INTERVAL:-30}
FLUSH_AFTER=${BOOT_DNS_FLUSH_AFTER:-300}     # s of failure before flushing conntrack
ALERT_AFTER=${BOOT_DNS_ALERT_AFTER:-420}
REBOOT_AFTER=${BOOT_DNS_REBOOT_AFTER:-720}
GIVE_UP=${BOOT_DNS_GIVE_UP:-1800}
STATE=${BOOT_DNS_STATE:-/var/lib/boot-dns-watch}
NOTIFY=${BOOT_DNS_NOTIFY:-/usr/local/bin/notify-telegram.sh}

log() { logger -t "$TAG" -- "$*"; }
mkdir -p "$STATE"

servers() { awk '/^nameserver/{print $2}' /etc/resolv.conf; }

probe() {
  # One line of evidence: system resolver, each configured server over UDP and TCP,
  # a public resolver for comparison, raw-IP HTTPS, and the conntrack table size.
  local out="" s r
  if getent ahostsv4 "$NAME" >/dev/null 2>&1; then out+="getent=ok"; else out+="getent=FAIL"; fi
  for s in $(servers) 1.1.1.1; do
    r=$(dig +time=2 +tries=1 +short @"$s" "$NAME" A 2>/dev/null | head -1)
    out+=" udp@$s=$([ -n "$r" ] && echo ok || echo FAIL)"
    r=$(dig +tcp +time=3 +tries=1 +short @"$s" "$NAME" A 2>/dev/null | head -1)
    out+=" tcp@$s=$([ -n "$r" ] && echo ok || echo FAIL)"
  done
  if curl -s -o /dev/null -m 5 https://1.1.1.1/; then out+=" ip-https=ok"; else out+=" ip-https=FAIL"; fi
  out+=" conntrack=$(cat /proc/sys/net/netfilter/nf_conntrack_count 2>/dev/null || echo ?)"
  out+=" route=$(ip -4 route show default | awk '{print $3; exit}')"
  printf '%s' "$out"
}

start=$(date +%s); flushed=0; alerted=0; okrun=0
while :; do
  now=$(date +%s); t=$((now - start))
  p=$(probe)
  if [[ $p == getent=ok* ]]; then
    okrun=$((okrun + 1))
    if [ "$okrun" -ge 2 ]; then
      log "dns ok ${t}s after start: $p"
      [ "$alerted" -eq 1 ] && "$NOTIFY" "✅ evilbot DNS recovered ${t}s after boot ($p)"
      exit 0
    fi
  else
    okrun=0
    log "dns FAIL at ${t}s: $p"
    if [ "$flushed" -eq 0 ] && [ "$t" -ge "$FLUSH_AFTER" ]; then
      flushed=1
      if command -v conntrack >/dev/null; then
        log "flushing udp/53 conntrack entries"; conntrack -D -p udp --dport 53 >/dev/null 2>&1
      fi
      resolvectl flush-caches >/dev/null 2>&1 || true
    fi
    if [ "$alerted" -eq 0 ] && [ "$t" -ge "$ALERT_AFTER" ]; then
      alerted=1
      "$NOTIFY" "⚠️ evilbot cannot resolve names ${t}s after boot; raw IPs: $( [[ $p == *ip-https=ok* ]] && echo work || echo fail ). Will reboot once at ${REBOOT_AFTER}s if it persists. $p"
    fi
    if [ "$t" -ge "$REBOOT_AFTER" ] && [[ $p == *ip-https=ok* ]]; then
      # Only when the internet itself is up (raw IP works) — an ISP outage won't be
      # fixed by rebooting. At most one auto-reboot per 6 h.
      last=$(cat "$STATE/last-reboot" 2>/dev/null || echo 0)
      if [ $((now - last)) -ge 21600 ]; then
        echo "$now" > "$STATE/last-reboot"
        log "rebooting to recover DNS (last auto-reboot $last)"
        "$NOTIFY" "🔁 evilbot rebooting to recover DNS ($p)"; sleep 5
        systemctl reboot; exit 0
      fi
    fi
    [ "$t" -ge "$GIVE_UP" ] && { log "giving up after ${t}s"; exit 1; }
  fi
  sleep "$INTERVAL"
done
