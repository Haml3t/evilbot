#!/bin/bash
# install-aw.sh — install/upgrade aw-server-rust + aw-sync on CT 820 (aw-hub).
#
# Pulls the classic ActivityWatch Linux release zip, verifies its sha256, and
# extracts ONLY the two binaries the hub needs (the web UI is embedded in
# aw-server-rust). Versions live side by side in /opt/activitywatch/<ver>;
# /opt/activitywatch/current points at the active one, so rollback = repoint.
#
# Usage (root):  install-aw 0.14.3            # pinned hash below
#                install-aw 0.14.4 <sha256>   # any other version: pass the hash
set -euo pipefail
[ "$(id -u)" -eq 0 ] || { echo "run as root (sudo install-aw <ver>)" >&2; exit 1; }
VER="${1:?usage: install-aw <x.y.z> [sha256-of-zip]}"
[[ "$VER" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "bad version: $VER" >&2; exit 1; }

declare -A PINNED=(
  # sha256 of activitywatch-v0.14.3-linux-x86_64.zip, computed 2026-12-09
  [0.14.3]=bbe6604aa3db4b18af546b3ec5f57314d193fa4ecc3f05404351f05d6dd2c351
)
SHA="${2:-${PINNED[$VER]:-}}"
[ -n "$SHA" ] || { echo "no pinned sha256 for $VER; pass it as the 2nd argument" >&2; exit 1; }

ZIP="activitywatch-v${VER}-linux-x86_64.zip"
URL="https://github.com/ActivityWatch/activitywatch/releases/download/v${VER}/${ZIP}"
DEST="/opt/activitywatch/${VER}"
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT

echo "--- download $URL"
curl -fsSL --retry 3 -o "$TMP/$ZIP" "$URL"
echo "$SHA  $TMP/$ZIP" | sha256sum -c -

echo "--- extract aw-server-rust + aw-sync -> $DEST"
install -d -m 755 "$DEST"
unzip -o -j -q "$TMP/$ZIP" \
  'activitywatch/aw-server-rust/aw-server-rust' \
  'activitywatch/aw-server-rust/aw-sync' -d "$DEST"
chmod 755 "$DEST/aw-server-rust" "$DEST/aw-sync"
"$DEST/aw-server-rust" --version
"$DEST/aw-sync" --version

ln -sfn "$DEST" /opt/activitywatch/current
ln -sfn /opt/activitywatch/current/aw-server-rust /usr/local/bin/aw-server-rust
ln -sfn /opt/activitywatch/current/aw-sync /usr/local/bin/aw-sync
echo "--- current -> $DEST. Restart: systemctl restart aw-server.service"
