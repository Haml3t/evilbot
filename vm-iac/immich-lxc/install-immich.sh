#!/usr/bin/env bash
# install-immich.sh: run as root on CT 840. Installs Docker (official apt repo) and Immich
# (release docker-compose.yml + .env, version pinned below) under /opt/immich. Re-runnable:
# with a new IMMICH_VERSION it re-fetches the compose file and pulls/recreates.
set -euo pipefail
IMMICH_VERSION="${IMMICH_VERSION:-v4.0.0}"
D=/opt/immich
[ "$(id -u)" = 0 ] || { echo "run as root" >&2; exit 1; }
[ "$(hostname)" = immich ] || { echo "not CT 840 (immich)" >&2; exit 1; }

export DEBIAN_FRONTEND=noninteractive
if ! command -v docker >/dev/null; then
  apt-get update -q
  apt-get install -y -q ca-certificates curl gnupg
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
  echo "deb [arch=amd64 signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian bookworm stable" \
    > /etc/apt/sources.list.d/docker.list
  apt-get update -q
  apt-get install -y -q docker-ce docker-ce-cli containerd.io docker-compose-plugin
fi
systemctl enable --now docker

mkdir -p "$D" && cd "$D"
curl -fsSL -o docker-compose.yml "https://github.com/immich-app/immich/releases/download/${IMMICH_VERSION}/docker-compose.yml"
if [ ! -f .env ]; then
  curl -fsSL -o .env "https://github.com/immich-app/immich/releases/download/${IMMICH_VERSION}/example.env"
  pw=$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')  # hex; `tr </dev/urandom | head` dies on SIGPIPE under pipefail
  sed -i -e "s|^DB_PASSWORD=.*|DB_PASSWORD=${pw}|" -e "s|^# TZ=.*|TZ=America/New_York|" \
         -e "s|^UPLOAD_LOCATION=.*|UPLOAD_LOCATION=/opt/immich/library|" \
         -e "s|^DB_DATA_LOCATION=.*|DB_DATA_LOCATION=/opt/immich/postgres|" .env
  chmod 600 .env
fi
sed -i "s|^IMMICH_VERSION=.*|IMMICH_VERSION=${IMMICH_VERSION}|" .env

# Read-only NAS libraries (bind mounts added on evilbot by root@pam, see RUNBOOK) are passed
# through to immich-server at the same path so they can be added as External Libraries.
cat > docker-compose.override.yml <<'EOF'
services:
  immich-server:
    volumes:
      - /mnt/nas:/mnt/nas:ro
EOF
mkdir -p /mnt/nas
docker compose pull -q
docker compose up -d
for i in $(seq 1 60); do
  curl -fs http://127.0.0.1:2283/api/server/ping >/dev/null && { echo "immich up ($IMMICH_VERSION)"; exit 0; }
  sleep 5
done
echo "immich did not answer on :2283 after 5 min" >&2; docker compose ps; exit 1
