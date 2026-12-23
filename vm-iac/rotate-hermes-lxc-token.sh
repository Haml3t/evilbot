#!/usr/bin/env bash
# rotate-hermes-lxc-token.sh: run as root ON evilbot. Replaces the hermes-lxc@pve!lxc API
# token (a token's ACLs are deleted with it, so they are re-created identically) and prints
# ONLY the new secret on stdout, so it can be piped straight to hermesbot without being shown:
#   ssh root@192.168.0.145 'bash -s' < rotate-hermes-lxc-token.sh \
#     | ssh root@192.168.0.225 'install -o hermes -g hermes -m 600 /dev/stdin /home/hermes/.hermes/hermes-lxc-token.new'
# Why: 2026-12-20 a terraform plan.out (contains the token secret) was pushed to the public
# repo for ~2 minutes before the commit was rewritten.
set -euo pipefail
[ "$(id -u)" = 0 ] && [ "$(hostname)" = evilbot ] || { echo "run as root on evilbot" >&2; exit 1; }
U='hermes-lxc@pve'; T='lxc'; TID="$U!$T"
pveum user token remove "$U" "$T" >&2 || true
secret=$(pveum user token add "$U" "$T" --privsep 1 --comment "rotated $(date -I)" --output-format json \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["value"])')
pveum acl modify /                              --tokens "$TID" --roles PVEAuditor  >&2
pveum acl modify /pool/hermesbots               --tokens "$TID" --roles HermesLXC   >&2
pveum acl modify /storage/local-lvm             --tokens "$TID" --roles HermesLXC   >&2
pveum acl modify /sdn/zones/localnetwork/vmbr0  --tokens "$TID" --roles PVESDNUser  >&2
printf '%s\n' "$secret"
