#!/bin/bash
# logseq-backup — hourly SQLite snapshot of the synced graph, with pruning:
#   auto snapshots (the hourly timer, minute :00-:04):
#                     every one from the last 12h, then one per 8h UTC slot (00/08/16) up to 2 days;
#                     nothing older.
#   prewrite snapshots (`systemctl start logseq-backup.service` at any other minute, i.e. Hermes's
#                     backup before a batch of graph edits): kept 12h. Skipped entirely if any
#                     snapshot is less than 10 min old (back-to-back edit batches share one).
#   other manual snapshots (named, e.g. hlidskjalf-task-<id>-...): deleted after 24h.
# Snapshots are ~220 MB each (Dec 2026). Steady state is ~17 auto (12 hourly + ~5 slots) plus a
# few prewrite/manual, roughly 4-6 GB of the 40G rootfs. The 2026-12-09 disk-full had ~60 kept (~15G).
# Disk guard: before a new snapshot is taken, if free space on the graph's filesystem is below
# 3x the newest snapshot's size, the script prunes ahead of schedule (oldest manual/prewrite first,
# then the oldest 8h-slot auto) and prints a WARNING. If one snapshot still won't fit, it skips the
# snapshot and exits 1 so the unit fails visibly instead of filling the disk.
# Snapshots land in ~/logseq/graphs/<graph>/backup/. The nightly vzdump of CT 810
# (nightly-guests job) covers anything older.
# Restore: logseq graph backup restore --graph <graph> --src <name>  (stop sync first).
# DRY_RUN=1 skips the new snapshot and only prints what it would create and prune.
set -euo pipefail
. /home/hermes/.config/logseq-sync.env
[ -n "${GRAPH:-}" ] || { echo "GRAPH unset; nothing to back up"; exit 0; }

GRAPH_DIR=/home/hermes/logseq/graphs/$GRAPH
[ -d "$GRAPH_DIR" ] || GRAPH_DIR=/home/hermes/logseq
GUARD_FACTOR=${GUARD_FACTOR:-3}  # env override is for testing

list() { logseq graph backup list --graph "$GRAPH" -o json; }
avail() { df -B1 --output=avail "$GRAPH_DIR" | tail -1 | tr -d ' '; }
remove() {
  if [ -n "${DRY_RUN:-}" ]; then echo "would prune $1 ($2)"
  else logseq graph backup remove --graph "$GRAPH" --src "$1" >/dev/null; echo "pruned $1 ($2)"; fi
}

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

# Retention prune runs before the new snapshot so its space is free first. The same pass
# decides whether the disk guard has to prune early.
# Output lines: "retention <name>", "guard <name>", "warn <text>", "short <0|1>".
plan=$(list | KIND="$kind" AVAIL="$(avail)" FACTOR="$GUARD_FACTOR" python3 -c '
import json, os, sys, time
HOUR = 3600
now = time.time()
backups = sorted(json.load(sys.stdin)["data"]["backups"], key=lambda x: x["created-at"], reverse=True)
retention, kept, slot_autos = [], [], []
kept_slots = set()
for b in backups:  # newest first, so each 8h slot keeps its newest snapshot
    age = now - b["created-at"]
    n = b["name"]
    if "-prewrite-" in n:
        (retention if age > 12 * HOUR else kept).append(b)
        continue
    if "-auto-" not in n:
        (retention if age > 24 * HOUR else kept).append(b)
        continue
    if age <= 12 * HOUR:
        kept.append(b)
        continue
    if age > 2 * 24 * HOUR:
        retention.append(b)
        continue
    slot = int(b["created-at"] // (8 * HOUR))
    if slot in kept_slots:
        retention.append(b)
    else:
        kept_slots.add(slot)
        kept.append(b)
        slot_autos.append(b)
for b in retention:
    print("retention", b["name"])
GiB = 1024 ** 3
size = lambda b: b.get("size-bytes") or 0
newest = size(backups[0]) if backups else 0
free = int(os.environ["AVAIL"]) + sum(size(b) for b in retention)
need = int(os.environ["FACTOR"]) * newest
short = 0
if os.environ["KIND"] != "none" and newest and free < need:
    print("warn low disk: %.1f GiB free (after retention) < %sx newest snapshot = %.1f GiB; pruning early"
          % (free / GiB, os.environ["FACTOR"], need / GiB))
    manual = [b for b in kept if "-auto-" not in b["name"]]
    order = sorted(manual, key=lambda b: b["created-at"]) + sorted(slot_autos, key=lambda b: b["created-at"])
    for b in order:
        if free >= need:
            break
        print("guard", b["name"])
        free += size(b)
    if free < need:
        print("warn still only %.1f GiB free after early pruning (want %.1f GiB)" % (free / GiB, need / GiB))
    if free < newest:
        short = 1
print("short", short)
')

short=0
while read -r what arg; do
  case "$what" in
    retention) remove "$arg" retention ;;
    guard)     remove "$arg" "disk guard" ;;
    warn)      echo "WARNING: $arg" >&2 ;;
    short)     short=$arg ;;
  esac
done <<< "$plan"

if [ "$kind" != none ]; then
  if [ "$short" = 1 ]; then
    echo "WARNING: not enough free space on $GRAPH_DIR for a $kind snapshot; skipped" >&2
    exit 1
  fi
  if [ -n "${DRY_RUN:-}" ]; then echo "would create $kind snapshot"
  else logseq graph backup create --graph "$GRAPH" --name "$kind" | tail -1; fi
fi
exit 0
