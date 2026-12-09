#!/bin/bash
# logseq-backup — hourly SQLite snapshot of the synced graph, then prune:
#   auto snapshots (the hourly timer, minute :00-:04):
#                     every one from the last 12h; then one per 8h UTC slot (00/08/16) up to 4 days;
#                     nothing older.
#   prewrite snapshots (`systemctl start logseq-backup.service` at any other minute, i.e. Hermes's
#                     backup before a batch of graph edits): kept 12h. Skipped entirely if any
#                     snapshot is less than 10 min old (back-to-back edit batches share one).
#   other manual snapshots (named, e.g. hlidskjalf-task-<id>-...): deleted after 48h.
# Snapshots are ~220 MB each (Dec 2026). Steady state ~22 auto + a few prewrite/manual.
# Snapshots land in ~/logseq/graphs/<graph>/backup/ and are covered by the nightly
# vzdump of CT 810 (nightly-guests job) for anything older.
# Restore: logseq graph backup restore --graph <graph> --src <name>  (stop sync first).
# DRY_RUN=1 skips the new snapshot and only prints what it would create and prune.
set -euo pipefail
. /home/hermes/.config/logseq-sync.env
[ -n "${GRAPH:-}" ] || { echo "GRAPH unset; nothing to back up"; exit 0; }

list() { logseq graph backup list --graph "$GRAPH" -o json; }

# hourly timer fires at :00 + up to 120 s random delay -> minute 0-4 = auto
min=$((10#$(date -u +%M)))
if [ "$min" -le 4 ]; then kind=auto; else kind=prewrite; fi
if [ "$kind" = prewrite ]; then
  newest_age=$(list | python3 -c '
import json, sys, time
b = json.load(sys.stdin)["data"]["backups"]
print(int(time.time() - max(x["created-at"] for x in b)) if b else 999999)')
  if [ "$newest_age" -lt 600 ]; then
    echo "prewrite: newest snapshot is ${newest_age}s old, not taking another"
    kind=none
  fi
fi
if [ "$kind" != none ]; then
  if [ -n "${DRY_RUN:-}" ]; then echo "would create $kind snapshot"
  else logseq graph backup create --graph "$GRAPH" --name "$kind" | tail -1; fi
fi

victims=$(list | python3 -c '
import json, sys, time
HOUR = 3600
now = time.time()
kept_slots = set()
out = []
backups = sorted(json.load(sys.stdin)["data"]["backups"], key=lambda x: x["created-at"], reverse=True)
for b in backups:  # newest first, so each 8h slot keeps its newest snapshot
    age = now - b["created-at"]
    if "-prewrite-" in b["name"]:
        if age > 12 * HOUR:
            out.append(b["name"])
        continue
    if "-auto-" not in b["name"]:
        if age > 48 * HOUR:
            out.append(b["name"])
        continue
    if age <= 12 * HOUR:
        continue
    if age > 4 * 24 * HOUR:
        out.append(b["name"])
        continue
    slot = int(b["created-at"] // (8 * HOUR))
    if slot in kept_slots:
        out.append(b["name"])
    else:
        kept_slots.add(slot)
print("\n".join(out))
')

for n in $victims; do
  if [ -n "${DRY_RUN:-}" ]; then
    echo "would prune $n"
  else
    logseq graph backup remove --graph "$GRAPH" --src "$n" >/dev/null
    echo "pruned $n"
  fi
done
exit 0
