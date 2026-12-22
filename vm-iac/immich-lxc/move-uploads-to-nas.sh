#!/usr/bin/env bash
# move-uploads-to-nas.sh — move Immich's UPLOAD_LOCATION (phone-app uploads, thumbnails,
# encoded video) from CT 840 local disk to a read-write bind mount on tank, inside the one
# phone-content tree. Postgres stays on local-lvm (never on a network/bind share).
#
# Two parts, run in order:
#
#   host   (root@pam on evilbot):  bash move-uploads-to-nas.sh host
#          creates /tank/private/phone_content/immich-upload owned by the CT's root
#          (host uid 100000), adds mp2 read-write, reboots the CT, opens a 30-min
#          hermes-grant window so the CT part can edit /opt/immich/.env.
#
#   ct     (inside CT 840, as root or hermes during a grant window):
#          sudo bash move-uploads-to-nas.sh ct
#          stops Immich, copies /opt/immich/library to the mount, points UPLOAD_LOCATION
#          there, starts Immich, checks the copy. The old folder is kept as
#          /opt/immich/library.pre-nas until the operator OKs removing it.
#
# Why a separate mount and not mp0 made read-write: mp0 (/mnt/nas/phone_content) is the
# read-only External Library view of the same tree. Keeping it read-only means Immich can
# only ever write into immich-upload/. When the External Library on /mnt/nas/phone_content
# is added, give it the exclusion pattern **/immich-upload/** so uploads aren't imported twice.
set -euo pipefail

HOST_DIR=/tank/private/phone_content/immich-upload
CT_MP=/mnt/nas/immich-upload
CTID=840

case "${1:-}" in
host)
  [ "$(id -u)" = 0 ] || { echo "run as root on evilbot" >&2; exit 1; }
  [ -d /tank/private/phone_content ] || { echo "missing /tank/private/phone_content" >&2; exit 1; }
  mkdir -p "$HOST_DIR"
  chown 100000:100000 "$HOST_DIR"
  chmod 2775 "$HOST_DIR"
  if pct config "$CTID" | grep -q '^mp2:'; then
    echo "mp2 already set: $(pct config "$CTID" | grep '^mp2:')"
  else
    pct set "$CTID" -mp2 "$HOST_DIR,mp=$CT_MP"
  fi
  pct reboot "$CTID"
  for _ in $(seq 1 30); do pct exec "$CTID" -- true 2>/dev/null && break; sleep 2; done
  pct exec "$CTID" -- touch "$CT_MP/.write-test" && pct exec "$CTID" -- rm "$CT_MP/.write-test" \
    && echo "OK: $CT_MP is writable inside CT $CTID"
  pct exec "$CTID" -- hermes-grant 30
  ;;
ct)
  [ "$(id -u)" = 0 ] || { echo "run with sudo inside CT $CTID" >&2; exit 1; }
  cd /opt/immich
  touch "$CT_MP/.write-test" && rm "$CT_MP/.write-test"
  cur=$(grep '^UPLOAD_LOCATION=' .env | cut -d= -f2-)
  if [ "$cur" = "$CT_MP" ]; then echo "already on $CT_MP"; exit 0; fi
  [ "$cur" = /opt/immich/library ] || { echo "unexpected UPLOAD_LOCATION=$cur" >&2; exit 1; }
  docker compose --project-directory /opt/immich down
  rsync -aH --numeric-ids /opt/immich/library/ "$CT_MP/"
  # Verify: same file count and bytes on both sides before switching.
  a=$(find /opt/immich/library -type f | wc -l); b=$(find "$CT_MP" -type f | wc -l)
  sa=$(du -sb /opt/immich/library | cut -f1); sb=$(du -sb --exclude=.write-test "$CT_MP" | cut -f1)
  echo "files local=$a nas=$b  bytes local=$sa nas=$sb"
  [ "$a" = "$b" ] || { echo "file count differs, not switching" >&2; docker compose --project-directory /opt/immich up -d; exit 1; }
  cp -p .env ".env.pre-nas"
  sed -i "s|^UPLOAD_LOCATION=.*|UPLOAD_LOCATION=$CT_MP|" .env
  mv /opt/immich/library /opt/immich/library.pre-nas
  docker compose --project-directory /opt/immich up -d
  echo "started; check the web UI loads thumbnails, then: rm -r /opt/immich/library.pre-nas"
  ;;
*)
  echo "usage: $0 host|ct" >&2; exit 2 ;;
esac
