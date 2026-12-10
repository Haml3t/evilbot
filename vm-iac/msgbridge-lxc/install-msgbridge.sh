#!/bin/bash
# install-msgbridge.sh — install/upgrade the message bridge stack on CT 830 (msgbridge).
#
# Idempotent. Run as root from a checkout of vm-iac/msgbridge-lxc/ copied into the CT:
#   ./install-msgbridge.sh                       # tuwunel + gmessages/signal/whatsapp/meta
#   TG_API_ID=... TG_API_HASH=... ./install-msgbridge.sh   # also telegram (my.telegram.org app)
#
# What it does NOT do: pair any account, send anything, or create /etc/msgbridge/send-enabled.
# Bridges with no login sit idle. Sending stays impossible until the operator creates that file.
#
# Every download is sha256-pinned (GitHub release digests, read 2026-12-10). To upgrade, bump the
# version + hash below, rerun; configs are kept (only generated when missing).
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }
HERE="$(cd "$(dirname "$0")" && pwd)"

TUWUNEL_VER=2.1.0
TUWUNEL_DEB="v${TUWUNEL_VER}-release-default-x86_64-v1-linux-gnu-tuwunel.deb"
TUWUNEL_SHA=c0c5e473354bb5e35d26dc06181f63757ea8f7a2bf681f4f50e06117c73a3f66

MAUTRIX_TAG=v0.2611.0            # v26.11 for all five bridges
declare -A PORT=( [gmessages]=29336 [signal]=29328 [whatsapp]=29318 [meta]=29319 [telegram]=29317 )
declare -A SHA=(
  [gmessages]=db414c88599ec16c8d63cc8e13a178c204feef7b0fbdd941d8527a6923d3143e
  [signal]=ebe29141f18ff1918b68d8993f9d4a56ae2e4c1aef9785d4010a0585e79f0559
  [whatsapp]=db6c98a2c77a26ef71f2981b618908f063ee45bf0d23bfe7b6426ab658a4847b
  [meta]=ad07e801787d421fd6539c17fdb3d08756d6ef4cda1255231076ec0d4ac5e565
  [telegram]=58e0c43186cf17c633e3cad2e17ad046a4605980d2950bd13786ff68c87c2d2b
)
BRIDGES=(gmessages signal whatsapp meta)
if [ -n "${TG_API_ID:-}" ] && [ -n "${TG_API_HASH:-}" ]; then BRIDGES+=(telegram); fi

TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
fetch() {  # url dest sha256
  curl -fsSL --retry 3 -o "$2" "$1"
  echo "$3  $2" | sha256sum -c - >/dev/null || { echo "SHA256 MISMATCH for $1" >&2; exit 1; }
}
rand() { openssl rand -hex 32; }

echo "--- base packages"
grep -q 'VERSION_ID="13"' /etc/os-release || { echo "needs Debian 13 (tuwunel .deb wants glibc >= 2.39)" >&2; exit 1; }
apt-get update -q
DEBIAN_FRONTEND=noninteractive apt-get install -y -q ca-certificates curl openssl ffmpeg \
  python3 python3-yaml sqlite3 sudo unattended-upgrades

echo "--- tuwunel ${TUWUNEL_VER}"
if [ "$(dpkg-query -W -f='${Version}' tuwunel 2>/dev/null || true)" != "${TUWUNEL_VER}-1" ]; then
  fetch "https://github.com/matrix-construct/tuwunel/releases/download/v${TUWUNEL_VER}/${TUWUNEL_DEB}" "$TMP/tuwunel.deb" "$TUWUNEL_SHA"
  DEBIAN_FRONTEND=noninteractive apt-get install -y -q "$TMP/tuwunel.deb"
fi
install -d -m 750 -o root -g tuwunel /etc/tuwunel /etc/tuwunel/appservices
FIRST_RUN=0
if [ ! -f /etc/tuwunel/registration_token ]; then
  FIRST_RUN=1
  install -m 644 "$HERE/tuwunel.toml" /etc/tuwunel/tuwunel.toml
  rand > /etc/tuwunel/registration_token
  chown root:tuwunel /etc/tuwunel/registration_token; chmod 640 /etc/tuwunel/registration_token
fi

echo "--- double-puppet registration (receive-only, namespace @owner)"
DP=/etc/tuwunel/appservices/doublepuppet.yaml
if [ ! -f "$DP" ]; then
  cat > "$DP" <<EOF
id: doublepuppet
url: null
as_token: $(rand)
hs_token: $(rand)
sender_localpart: $(openssl rand -hex 8)
rate_limited: false
namespaces:
  users:
    - regex: '@owner:msgbridge\.internal'
      exclusive: false
EOF
fi
chown root:tuwunel "$DP"; chmod 640 "$DP"
DP_TOKEN="$(awk '/^as_token:/{print $2}' "$DP")"

echo "--- msgctl"
id msgsync >/dev/null 2>&1 || adduser --system --group --home /var/lib/msgsync --shell /usr/sbin/nologin msgsync
install -d -m 700 -o msgsync -g msgsync /var/lib/msgsync
install -m 755 "$HERE/bin/msgctl.py" /usr/local/bin/msgctl
install -m 755 "$HERE/bin/apply-overrides.py" /usr/local/sbin/msgbridge-apply-overrides
install -d -m 755 /etc/msgbridge      # send-enabled lives here; deliberately NOT created

for B in "${BRIDGES[@]}"; do
  echo "--- mautrix-$B $MAUTRIX_TAG"
  U="mautrix-$B"; HOME_B="/var/lib/$U"; REPO="$B"
  id "$U" >/dev/null 2>&1 || adduser --system --group --home "$HOME_B" --shell /usr/sbin/nologin "$U"
  install -d -m 700 -o "$U" -g "$U" "$HOME_B"
  D="/opt/mautrix/$B/$MAUTRIX_TAG"
  if [ ! -x "$D/mautrix-$B" ]; then
    install -d -m 755 "$D"
    fetch "https://github.com/mautrix/$REPO/releases/download/$MAUTRIX_TAG/mautrix-$B-amd64" "$D/mautrix-$B" "${SHA[$B]}"
    chmod 755 "$D/mautrix-$B"
  fi
  ln -sfn "$D" "/opt/mautrix/$B/current"
  if [ ! -f "$HOME_B/config.yaml" ]; then
    ( cd "$HOME_B" && "$D/mautrix-$B" -e -c config.yaml )   # upstream example for this release
    extra=(); [ "$B" = telegram ] && extra=(TG_API_ID="$TG_API_ID" TG_API_HASH="$TG_API_HASH")
    /usr/local/sbin/msgbridge-apply-overrides "$HERE/bridge-overrides.yaml" "$B" "${PORT[$B]}" \
      "$HOME_B/config.yaml" DP_TOKEN="$DP_TOKEN" "${extra[@]}"
    ( cd "$HOME_B" && "$D/mautrix-$B" -g -c config.yaml -r registration.yaml )
    chown -R "$U:$U" "$HOME_B"; chmod 600 "$HOME_B/config.yaml" "$HOME_B/registration.yaml"
  fi
  install -m 640 -o root -g tuwunel "$HOME_B/registration.yaml" "/etc/tuwunel/appservices/$B.yaml"
done

echo "--- systemd units"
awk '/^### /{f="/etc/systemd/system/"$2; next} f{print > f}' "$HERE/systemd.units"
systemctl daemon-reload
systemctl enable --now tuwunel.service
for i in $(seq 30); do curl -fsS http://127.0.0.1:8008/_matrix/client/versions >/dev/null 2>&1 && break; sleep 2; done
systemctl restart tuwunel.service   # pick up appservice_dir files written above
sleep 3

if [ ! -f /var/lib/msgsync/owner.token ]; then
  echo "--- register @owner (one time), then close registration"
  MSG_STATE=/var/lib/msgsync /usr/local/bin/msgctl bootstrap-owner
  chown msgsync:msgsync /var/lib/msgsync/owner.token /var/lib/msgsync/owner.password
  sed -i 's/^enable = true$/enable = false/' /etc/tuwunel/tuwunel.toml
  grep -A2 '^\[global.registration\]' /etc/tuwunel/tuwunel.toml
  systemctl restart tuwunel.service; sleep 3
fi

for B in "${BRIDGES[@]}"; do systemctl enable --now "mautrix@$B.service"; done
systemctl enable --now msgsync.service msgsend.timer

echo
echo "=== done. Status:"
systemctl --no-pager --plain list-units 'tuwunel*' 'mautrix@*' 'msgsync*' 'msgsend*' | head -20
sudo -u msgsync /usr/local/bin/msgctl status
echo "Sending: $( [ -e /etc/msgbridge/send-enabled ] && echo ENABLED || echo 'disabled (no /etc/msgbridge/send-enabled)')"
echo "Next: RUNBOOK 'Pairing' (nothing is paired yet)."
