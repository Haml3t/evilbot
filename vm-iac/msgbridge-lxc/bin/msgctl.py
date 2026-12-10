#!/usr/bin/env python3
"""msgctl — message archive + approval-gated outbox for CT 830 msgbridge. Stdlib only.

Runs as system user `msgsync`. Hermes reaches it only through
`sudo -u msgsync /usr/local/bin/msgctl <cmd>` (see RUNBOOK sudoers). The Matrix access token of
@owner (which can post into bridged rooms = send as the operator) is readable by msgsync only.

Archive commands (read):
  status                         counts per network, newest message, sender/outbox state
  rooms [--network N]            bridged chats: room id, network, name, dm?, message count
  search QUERY [--limit 50]      FTS5 search over bodies (newest first)
  export [--since ISO] [--room ROOM] [--limit N]   JSON lines, oldest first
Outbox (write, never sends by itself):
  draft --room ROOM --text TEXT [--ref REF]       queue a draft (REF = e.g. logseq block id)
  approve ID --ref REF                           mark approved; REF records where the operator approved
  cancel ID
  outbox [--status S]
Services (systemd):
  sync-loop                      long-poll /sync, archive every message, auto-join bridge invites
  send-approved                  send approved rows; refuses unless /etc/msgbridge/send-enabled exists
Install-time (root):
  bootstrap-owner                register @owner with the one-time registration token, save its token
"""
import argparse, json, os, sqlite3, sys, time, urllib.error, urllib.parse, urllib.request, uuid

HS = os.environ.get("MSG_HS", "http://127.0.0.1:8008")
SERVER = "msgbridge.internal"
OWNER = f"@owner:{SERVER}"
STATE = os.environ.get("MSG_STATE", "/var/lib/msgsync")
DB = os.path.join(STATE, "archive.sqlite")
TOKEN_FILE = os.path.join(STATE, "owner.token")
SEND_FLAG = "/etc/msgbridge/send-enabled"      # root-owned; absent = no sending at all
AUDIT = os.path.join(STATE, "send-audit.jsonl")
MAX_PER_DAY = int(os.environ.get("MSG_SEND_MAX_PER_DAY", "20"))
MAX_PER_ROOM_DAY = int(os.environ.get("MSG_SEND_MAX_PER_ROOM_DAY", "3"))
# Ghost/bot localpart prefix -> network, matching each bridge's username_template defaults.
PREFIX = {"gmessages": "gmessages", "signal": "signal", "whatsapp": "whatsapp",
          "meta": "messenger", "messenger": "messenger", "telegram": "telegram"}

SCHEMA = """
CREATE TABLE IF NOT EXISTS kv(k TEXT PRIMARY KEY, v TEXT);
CREATE TABLE IF NOT EXISTS rooms(room_id TEXT PRIMARY KEY, network TEXT, name TEXT, is_dm INTEGER,
  remote_id TEXT, members TEXT, updated INTEGER);
CREATE TABLE IF NOT EXISTS messages(event_id TEXT PRIMARY KEY, room_id TEXT, network TEXT, ts INTEGER,
  sender TEXT, sender_name TEXT, from_owner INTEGER, msgtype TEXT, body TEXT, media TEXT,
  reply_to TEXT, replaces TEXT, redacted INTEGER DEFAULT 0, raw TEXT);
CREATE INDEX IF NOT EXISTS messages_room_ts ON messages(room_id, ts);
CREATE INDEX IF NOT EXISTS messages_ts ON messages(ts);
CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5(body, content='messages', content_rowid='rowid');
CREATE TRIGGER IF NOT EXISTS messages_ai AFTER INSERT ON messages BEGIN
  INSERT INTO messages_fts(rowid, body) VALUES (new.rowid, new.body); END;
CREATE TRIGGER IF NOT EXISTS messages_au AFTER UPDATE OF body ON messages BEGIN
  INSERT INTO messages_fts(messages_fts, rowid, body) VALUES('delete', old.rowid, old.body);
  INSERT INTO messages_fts(rowid, body) VALUES (new.rowid, new.body); END;
CREATE TABLE IF NOT EXISTS outbox(id INTEGER PRIMARY KEY, room_id TEXT, body TEXT, created INTEGER,
  ref TEXT, status TEXT DEFAULT 'draft', approved INTEGER, approval_ref TEXT, sent INTEGER,
  event_id TEXT, error TEXT, txn TEXT UNIQUE);
"""


def db():
    c = sqlite3.connect(DB, timeout=30)
    c.execute("PRAGMA journal_mode=WAL")
    c.executescript(SCHEMA)
    return c


def token():
    with open(TOKEN_FILE) as f:
        return f.read().strip()


class ApiError(RuntimeError):
    def __init__(self, msg, code, body):
        super().__init__(msg)
        self.code, self.body = code, body


def api(method, path, body=None, tok=None, timeout=60):
    req = urllib.request.Request(HS + path, method=method,
                                 data=json.dumps(body).encode() if body is not None else None)
    req.add_header("Content-Type", "application/json")
    if tok:
        req.add_header("Authorization", f"Bearer {tok}")   # tuwunel 2.x refuses ?access_token=
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            return json.load(r)
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            j = json.loads(raw)
        except ValueError:
            j = {}
        raise ApiError(f"{method} {path}: HTTP {e.code} {raw[:300]!r}", e.code, j) from None


def q(s):
    return urllib.parse.quote(s, safe="")


def network_of(user_id):
    local = user_id[1:].split(":", 1)[0]
    for p, n in PREFIX.items():
        if local == f"{p}bot" or local.startswith(f"{p}_"):
            return n
    return None


# ---------------------------------------------------------------- archive (sync-loop)

def store_event(c, room_id, ev, net, names=None):
    t = ev.get("type")
    if t == "m.room.redaction" and ev.get("redacts"):
        c.execute("UPDATE messages SET redacted=1 WHERE event_id=?", (ev["redacts"],))
        return
    if t not in ("m.room.message", "m.sticker"):
        return
    ct = ev.get("content") or {}
    rel = ct.get("m.relates_to") or {}
    replaces = rel.get("event_id") if rel.get("rel_type") == "m.replace" else None
    if replaces:                                   # an edit: archive it and update the original body
        new = (ct.get("m.new_content") or {}).get("body")
        if new is not None:
            c.execute("UPDATE messages SET body=? WHERE event_id=?", (new, replaces))
    reply_to = (rel.get("m.in_reply_to") or {}).get("event_id")
    media = None
    if ct.get("url"):
        media = json.dumps({"url": ct["url"], "info": ct.get("info"), "filename": ct.get("filename")})
    sender = ev.get("sender", "")
    c.execute("INSERT OR IGNORE INTO messages(event_id, room_id, network, ts, sender, sender_name, from_owner,"
              " msgtype, body, media, reply_to, replaces, raw) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)",
              (ev["event_id"], room_id, net, ev.get("origin_server_ts"), sender, (names or {}).get(sender),
               1 if sender == OWNER else 0, ct.get("msgtype", t), ct.get("body"), media, reply_to,
               replaces, json.dumps(ev)))


def refresh_room(c, tok, room_id):
    st = api("GET", f"/_matrix/client/v3/rooms/{q(room_id)}/state", tok=tok)
    name, net, remote, members = None, None, None, []
    for e in st:
        t, ct = e.get("type"), e.get("content") or {}
        if t == "m.room.name":
            name = ct.get("name")
        elif t in ("m.bridge", "uk.half-shot.bridge"):
            net = net or (ct.get("protocol") or {}).get("id")
            remote = remote or (ct.get("channel") or {}).get("id")
        elif t == "m.room.member" and ct.get("membership") == "join":
            members.append([e["state_key"], ct.get("displayname")])
    ghosts = [m for m in members if m[0] != OWNER and not m[0].split(":")[0].endswith("bot")]
    if not net:
        net = next((network_of(m[0]) for m in members if network_of(m[0])), None)
    c.execute("INSERT OR REPLACE INTO rooms VALUES (?,?,?,?,?,?,?)",
              (room_id, net, name, 1 if len(ghosts) <= 1 else 0, remote, json.dumps(members),
               int(time.time())))
    for uid, dn in members:
        c.execute("UPDATE messages SET sender_name=? WHERE room_id=? AND sender=? AND sender_name IS NULL",
                  (dn, room_id, uid))
    return net, dict(members)


def backfill_gap(c, tok, room_id, prev_batch, net, names):
    """Timeline was 'limited': page backwards until we reach an event we already have."""
    frm = prev_batch
    for _ in range(10000):
        r = api("GET", f"/_matrix/client/v3/rooms/{q(room_id)}/messages?dir=b&limit=500&from={q(frm)}", tok=tok)
        chunk = r.get("chunk") or []
        if not chunk:
            return
        known = 0
        for ev in chunk:
            if c.execute("SELECT 1 FROM messages WHERE event_id=?", (ev["event_id"],)).fetchone():
                known += 1
            store_event(c, room_id, ev, net, names)
        c.commit()
        if known or not r.get("end"):
            return
        frm = r["end"]


def sync_loop(_a):
    tok, c = token(), db()
    since = (c.execute("SELECT v FROM kv WHERE k='since'").fetchone() or [None])[0]
    nets, names = {}, {}
    for rid, net, mem in c.execute("SELECT room_id, network, members FROM rooms"):
        nets[rid], names[rid] = net, dict(json.loads(mem or "[]"))
    flt = q(json.dumps({"room": {"timeline": {"limit": 100}}, "presence": {"types": []},
                        "account_data": {"types": []}}))
    while True:
        try:
            path = f"/_matrix/client/v3/sync?timeout=30000&filter={flt}" + (f"&since={q(since)}" if since else "")
            r = api("GET", path, tok=tok, timeout=90)
        except Exception as e:                                         # homeserver restarting etc.
            print(f"sync error: {e}", file=sys.stderr, flush=True)
            time.sleep(10)
            continue
        rooms = r.get("rooms") or {}
        for room_id, inv in (rooms.get("invite") or {}).items():
            inviter = next((e.get("sender") for e in (inv.get("invite_state") or {}).get("events", [])
                            if e.get("type") == "m.room.member" and e.get("state_key") == OWNER), "")
            if network_of(inviter):                                    # only accept bridge invites
                try:
                    api("POST", f"/_matrix/client/v3/rooms/{q(room_id)}/join", {}, tok=tok)
                except Exception as e:
                    print(f"join {room_id}: {e}", file=sys.stderr, flush=True)
        for room_id, jr in (rooms.get("join") or {}).items():
            tl = jr.get("timeline") or {}
            if room_id not in nets or any(e.get("type") in ("m.room.name", "m.room.member", "m.bridge")
                                          for e in (jr.get("state") or {}).get("events", []) + tl.get("events", [])):
                nets[room_id], names[room_id] = refresh_room(c, tok, room_id)
            for ev in tl.get("events", []):
                store_event(c, room_id, ev, nets[room_id], names[room_id])
            if tl.get("limited") and tl.get("prev_batch"):
                backfill_gap(c, tok, room_id, tl["prev_batch"], nets[room_id], names[room_id])
        since = r.get("next_batch", since)
        c.execute("INSERT OR REPLACE INTO kv VALUES ('since', ?)", (since,))
        c.commit()


# ---------------------------------------------------------------- read commands

def status(_a):
    c = db()
    out = {"networks": {}, "send_enabled": os.path.exists(SEND_FLAG),
           "outbox": dict(c.execute("SELECT status, count(*) FROM outbox GROUP BY status"))}
    for net, n, newest in c.execute("SELECT network, count(*), max(ts) FROM messages WHERE replaces IS NULL GROUP BY network"):
        out["networks"][net or "?"] = {"messages": n, "newest": time.strftime("%Y-%m-%dT%H:%MZ", time.gmtime((newest or 0) / 1000)),
                                      "rooms": c.execute("SELECT count(*) FROM rooms WHERE network IS ?", (net,)).fetchone()[0]}
    print(json.dumps(out, indent=1))


def rooms(a):
    c = db()
    sql = ("SELECT r.room_id, r.network, r.name, r.is_dm, count(m.event_id), max(m.ts) FROM rooms r "
           "LEFT JOIN messages m ON m.room_id=r.room_id " + ("WHERE r.network=? " if a.network else "") +
           "GROUP BY r.room_id ORDER BY max(m.ts) DESC")
    for row in c.execute(sql, (a.network,) if a.network else ()):
        print(json.dumps(dict(zip(["room", "network", "name", "dm", "messages", "last_ts"], row))))


def search(a):
    c = db()
    for row in c.execute("SELECT m.ts, m.network, m.room_id, m.sender_name, m.from_owner, m.body FROM messages_fts f "
                         "JOIN messages m ON m.rowid=f.rowid WHERE messages_fts MATCH ? ORDER BY m.ts DESC LIMIT ?",
                         (a.query, a.limit)):
        print(json.dumps(dict(zip(["ts", "network", "room", "sender", "from_owner", "body"], row)), ensure_ascii=False))


def export(a):
    c = db()
    since = 0
    if a.since:
        since = int(time.mktime(time.strptime(a.since[:19], "%Y-%m-%dT%H:%M:%S" if "T" in a.since else "%Y-%m-%d")) * 1000)
    sql = ("SELECT event_id, room_id, network, ts, sender, sender_name, from_owner, msgtype, body, media, reply_to, redacted "
           "FROM messages WHERE ts>=? AND replaces IS NULL" + (" AND room_id=?" if a.room else "") + " ORDER BY ts LIMIT ?")
    args = [since] + ([a.room] if a.room else []) + [a.limit]
    cols = ["event_id", "room", "network", "ts", "sender", "sender_name", "from_owner", "msgtype", "body", "media", "reply_to", "redacted"]
    for row in c.execute(sql, args):
        print(json.dumps(dict(zip(cols, row)), ensure_ascii=False))


# ---------------------------------------------------------------- outbox

def draft(a):
    c = db()
    if not c.execute("SELECT 1 FROM rooms WHERE room_id=?", (a.room,)).fetchone():
        sys.exit(f"unknown room {a.room}")
    cur = c.execute("INSERT INTO outbox(room_id, body, created, ref, txn) VALUES (?,?,?,?,?)",
                    (a.room, a.text, int(time.time()), a.ref, uuid.uuid4().hex))
    c.commit()
    print(json.dumps({"id": cur.lastrowid, "status": "draft"}))


def approve(a):
    c = db()
    n = c.execute("UPDATE outbox SET status='approved', approved=?, approval_ref=? WHERE id=? AND status='draft'",
                  (int(time.time()), a.ref, a.id)).rowcount
    c.commit()
    print(json.dumps({"id": a.id, "approved": bool(n)}))


def cancel(a):
    c = db()
    n = c.execute("UPDATE outbox SET status='canceled' WHERE id=? AND status IN ('draft','approved')", (a.id,)).rowcount
    c.commit()
    print(json.dumps({"id": a.id, "canceled": bool(n)}))


def outbox(a):
    c = db()
    cols = ["id", "room", "body", "created", "ref", "status", "approved", "approval_ref", "sent", "event_id", "error"]
    sql = "SELECT " + ",".join(["id", "room_id"] + cols[2:]) + " FROM outbox" + (" WHERE status=?" if a.status else "") + " ORDER BY id"
    for row in c.execute(sql, (a.status,) if a.status else ()):
        print(json.dumps(dict(zip(cols, row)), ensure_ascii=False))


def send_approved(_a):
    if not os.path.exists(SEND_FLAG):
        print("sending disabled (no /etc/msgbridge/send-enabled); nothing sent")
        return
    c, tok = db(), token()
    day = int(time.time()) - 86400
    for oid, room, body, txn in c.execute("SELECT id, room_id, body, txn FROM outbox WHERE status='approved' "
                                         "AND approval_ref IS NOT NULL ORDER BY id").fetchall():
        if c.execute("SELECT count(*) FROM outbox WHERE status='sent' AND sent>?", (day,)).fetchone()[0] >= MAX_PER_DAY:
            print("daily cap reached"); break
        if c.execute("SELECT count(*) FROM outbox WHERE status='sent' AND sent>? AND room_id=?", (day, room)).fetchone()[0] >= MAX_PER_ROOM_DAY:
            print(f"room cap reached for {room}, holding #{oid}"); continue
        try:
            r = api("PUT", f"/_matrix/client/v3/rooms/{q(room)}/send/m.room.message/{txn}",
                    {"msgtype": "m.text", "body": body}, tok=tok)      # txn makes retries idempotent
            c.execute("UPDATE outbox SET status='sent', sent=?, event_id=? WHERE id=?", (int(time.time()), r.get("event_id"), oid))
            res = {"id": oid, "room": room, "event_id": r.get("event_id")}
        except Exception as e:
            c.execute("UPDATE outbox SET status='failed', error=? WHERE id=?", (str(e)[:500], oid))
            res = {"id": oid, "room": room, "error": str(e)[:200]}
        c.commit()
        with open(AUDIT, "a") as f:
            f.write(json.dumps({"t": int(time.time()), **res}) + "\n")
        print(json.dumps(res))


def bootstrap_owner(_a):
    """Root, once: register @owner with the registration token, store its access token for msgsync."""
    reg_tok = open(os.environ.get("MSG_REG_TOKEN_FILE", "/etc/tuwunel/registration_token")).read().strip()
    pw = uuid.uuid4().hex + uuid.uuid4().hex                     # never used again; token login only
    body = {"username": "owner", "password": pw, "initial_device_display_name": "msgsync"}
    try:
        r = api("POST", "/_matrix/client/v3/register", body)
    except ApiError as e:                                        # expected: 401 + UIAA session
        if e.code != 401:
            raise
        body["auth"] = {"type": "m.login.registration_token", "token": reg_tok, "session": e.body.get("session")}
        r = api("POST", "/_matrix/client/v3/register", body)
    os.makedirs(STATE, exist_ok=True)
    fd = os.open(TOKEN_FILE, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    os.write(fd, (r["access_token"] + "\n").encode())
    os.close(fd)
    with open(os.path.join(STATE, "owner.password"), "w") as f:   # for mautrix-manager login; 0600 below
        f.write(pw + "\n")
    os.chmod(os.path.join(STATE, "owner.password"), 0o600)
    print(f"registered {r.get('user_id')}; token in {TOKEN_FILE}")


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    s = p.add_subparsers(dest="cmd", required=True)
    s.add_parser("status").set_defaults(f=status)
    x = s.add_parser("rooms"); x.add_argument("--network"); x.set_defaults(f=rooms)
    x = s.add_parser("search"); x.add_argument("query"); x.add_argument("--limit", type=int, default=50); x.set_defaults(f=search)
    x = s.add_parser("export"); x.add_argument("--since"); x.add_argument("--room"); x.add_argument("--limit", type=int, default=100000); x.set_defaults(f=export)
    x = s.add_parser("draft"); x.add_argument("--room", required=True); x.add_argument("--text", required=True); x.add_argument("--ref"); x.set_defaults(f=draft)
    x = s.add_parser("approve"); x.add_argument("id", type=int); x.add_argument("--ref", required=True); x.set_defaults(f=approve)
    x = s.add_parser("cancel"); x.add_argument("id", type=int); x.set_defaults(f=cancel)
    x = s.add_parser("outbox"); x.add_argument("--status"); x.set_defaults(f=outbox)
    s.add_parser("sync-loop").set_defaults(f=sync_loop)
    s.add_parser("send-approved").set_defaults(f=send_approved)
    s.add_parser("bootstrap-owner").set_defaults(f=bootstrap_owner)
    a = p.parse_args()
    a.f(a)


if __name__ == "__main__":
    main()
