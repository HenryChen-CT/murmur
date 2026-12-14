"""Murmur 的 SQLite：唯一的数据来源。App 只写 recordings 行，其余由流水线写。
SCHEMA 和 app/Sources/Murmur/Store/Schema.swift 必须一致（App 有测试比对），memlog 插件测试里也有一份拷贝。"""
import json
import sqlite3
from datetime import datetime, timezone

from murmur import paths

SCHEMA = """
create table if not exists recordings (
  id text primary key, started_at text not null, ended_at text, duration real,
  audio_path text not null, title text,
  status text not null,
  progress text, error text, pipeline_version integer, updated_at text not null);
create table if not exists speakers (
  recording_id text not null, label text not null, seconds real not null, segments integer not null,
  vector text, name text, scores text,
  primary key (recording_id, label));
create table if not exists utterances (
  id text primary key,
  recording_id text not null, start real not null, "end" real not null, at text not null,
  speaker_label text not null, name text, text text not null, updated_at text not null);
create index if not exists utterances_by_rec on utterances(recording_id, start);
create index if not exists utterances_by_update on utterances(updated_at);
create table if not exists people (name text primary key, is_me integer not null default 0);
create table if not exists voice_examples (
  id integer primary key, person text not null references people(name) on delete cascade,
  vector text not null, recording_id text, label text, added_at text not null);
create table if not exists meta (key text primary key, value text);
"""

_last = ""


def now() -> str:
    """UTC 微秒时间，同一进程里严格递增（memlog 插件靠 updated_at 增量读取）。"""
    global _last
    t = datetime.now(timezone.utc).isoformat(timespec="microseconds")
    if t <= _last:
        dt = datetime.fromisoformat(_last).timestamp() + 1e-6
        t = datetime.fromtimestamp(dt, timezone.utc).isoformat(timespec="microseconds")
    _last = t
    return t


def connect(path=None) -> sqlite3.Connection:
    p = path or paths.db_path()
    p.parent.mkdir(parents=True, exist_ok=True)
    db = sqlite3.connect(p, timeout=10)
    db.row_factory = sqlite3.Row
    db.execute("pragma journal_mode=wal")
    db.execute("pragma busy_timeout=10000")
    db.execute("pragma foreign_keys=on")
    db.executescript(SCHEMA)
    backfill_seqs(db)
    return db


# ---- 录音序号（2026-11-06）：给每条录音一个简短的数字，在 memlog 里好锁定（「#12」）。
# 存在 meta：seq:<录音 id> = 序号，seq:next = 下一个号。按录音时间补号，只增不复用（删掉的号不再用）。

def seq_of(db, rec: str):
    row = db.execute("select value from meta where key = ?", (f"seq:{rec}",)).fetchone()
    return int(row[0]) if row else None


def _next_seq(db) -> int:
    row = db.execute("select value from meta where key = 'seq:next'").fetchone()
    if row:
        return int(row[0])
    top = db.execute("select max(cast(value as integer)) from meta where key like 'seq:%' and key != 'seq:next'").fetchone()[0]
    return (top or 0) + 1


def assign_seq(db, rec: str) -> int:
    """没有序号就领下一个；已有的不变。和 App（Swift 那边的同名逻辑）共用同一个计数器，所以用立即事务。"""
    have = seq_of(db, rec)
    if have is not None:
        return have
    db.commit()
    db.execute("begin immediate")
    try:
        have = seq_of(db, rec)
        if have is not None:
            return have
        n = _next_seq(db)
        db.execute("insert or replace into meta values (?, ?)", (f"seq:{rec}", str(n)))
        db.execute("insert or replace into meta values ('seq:next', ?)", (str(n + 1),))
        return n
    finally:
        db.commit()


def backfill_seqs(db) -> int:
    """给还没有序号的录音按开始时间从早到晚补号；补过号的录音 updated_at 更新，memlog 插件会重新交一遍（会话名里带序号）。"""
    missing = [r[0] for r in db.execute(
        "select id from recordings where 'seq:' || id not in (select key from meta) order by started_at, id")]
    for rec in missing:
        assign_seq(db, rec)
        db.execute("update recordings set updated_at = ? where id = ?", (now(), rec))
    if missing:
        db.commit()
    return len(missing)


def add_recording(db, id: str, started_at: str, audio_path: str, status: str = "queued") -> None:
    db.execute("insert or ignore into recordings (id, started_at, audio_path, status, updated_at) values (?,?,?,?,?)",
               (id, started_at, audio_path, status, now()))
    db.commit()
    assign_seq(db, id)


def recording(db, id: str):
    return db.execute("select * from recordings where id = ?", (id,)).fetchone()


def set_status(db, id: str, status: str, progress=None, error=None, **fields) -> None:
    cols = {"status": status, "progress": progress, "error": error, **fields, "updated_at": now()}
    db.execute(f"update recordings set {', '.join(f'{k} = ?' for k in cols)} where id = ?", (*cols.values(), id))
    db.commit()


def replace_speakers(db, rec: str, speakers: dict) -> None:
    db.execute("delete from speakers where recording_id = ?", (rec,))
    db.executemany(
        "insert into speakers values (?,?,?,?,?,?,?)",
        [(rec, label, s["seconds"], s["segments"], json.dumps(s["vector"]) if s.get("vector") else None,
          s.get("name"), json.dumps(s.get("scores") or {}, ensure_ascii=False)) for label, s in speakers.items()])
    db.commit()


def utterance_id(rec: str, start: float, taken=()) -> str:
    """<录音>:<起始毫秒>。同一毫秒已经有一句时顺延 1 毫秒（按输入顺序，所以重新归属时 id 不变）。"""
    ms = round(start * 1000)
    while f"{rec}:{ms}" in taken:
        ms += 1
    return f"{rec}:{ms}"


def edits(db, rec: str) -> dict:
    """用户手动改过的句子：{句子 id: 改后的文字}。存在 meta edit:<句子 id>（JSON：text 改后、orig 识别原文），
    所以重新归属（起名、改标题、小声过滤）不会把改动冲掉。"""
    head = f"edit:{rec}:"
    out = {}
    for r in db.execute("select key, value from meta where substr(key, 1, ?) = ?", (len(head), head)):
        try:
            out[r["key"][len("edit:"):]] = json.loads(r["value"])["text"]
        except (ValueError, KeyError, TypeError):
            pass
    return out


def _edit_record(db, uid: str):
    row = db.execute("select value from meta where key = ?", (f"edit:{uid}",)).fetchone()
    try:
        return json.loads(row[0]) if row else None
    except ValueError:
        return None


# ---- 识别引擎和整理稿是否过期（2026-11-06）----
# engine:<录音> = 当前文字是谁识别的（local / assemblyai）；trev:<录音> = 文字被整体替换或手动改过的次数；
# crev:<录音> = 整理稿生成时的 trev。两者不一样 = 整理稿基于旧文字，该重新整理。

def set_engine(db, rec: str, engine: str) -> None:
    db.execute("insert or replace into meta values (?, ?)", (f"engine:{rec}", engine))
    db.commit()


def engine_of(db, rec: str):
    row = db.execute("select value from meta where key = ?", (f"engine:{rec}",)).fetchone()
    return row[0] if row else None


def _int_meta(db, key: str) -> int:
    row = db.execute("select value from meta where key = ?", (key,)).fetchone()
    return int(row[0]) if row else 0


def bump_trev(db, rec: str) -> None:
    db.execute("insert or replace into meta values (?, ?)", (f"trev:{rec}", str(_int_meta(db, f"trev:{rec}") + 1)))
    db.commit()


def set_crev(db, rec: str) -> None:
    db.execute("insert or replace into meta values (?, ?)", (f"crev:{rec}", str(_int_meta(db, f"trev:{rec}"))))
    db.commit()


def cleanup_stale(db, rec: str) -> bool:
    trev = _int_meta(db, f"trev:{rec}")
    return trev > 0 and _int_meta(db, f"crev:{rec}") != trev


def apply_edit(db, uid: str, text: str) -> None:
    """手动改一句的文字。改回和识别原文一样就当没改。"""
    row = db.execute("select text, recording_id from utterances where id = ?", (uid,)).fetchone()
    if row is None:
        raise ValueError(f"没有这一句：{uid}")
    row_rec = row[1]
    text = " ".join(text.split())
    if not text:
        raise ValueError("文字不能为空")
    prev = _edit_record(db, uid)
    orig = prev["orig"] if prev else row[0]
    if text == orig:
        db.execute("delete from meta where key = ?", (f"edit:{uid}",))
    else:
        db.execute("insert or replace into meta values (?, ?)",
                   (f"edit:{uid}", json.dumps({"text": text, "orig": orig}, ensure_ascii=False)))
    db.execute("update utterances set text = ?, updated_at = ? where id = ?", (text, now(), uid))
    db.commit()
    bump_trev(db, row_rec)


def revert_edit(db, uid: str) -> None:
    """还原成识别出来的原文"""
    prev = _edit_record(db, uid)
    if prev is None:
        return
    db.execute("delete from meta where key = ?", (f"edit:{uid}",))
    rec_row = db.execute("select recording_id from utterances where id = ?", (uid,)).fetchone()
    db.execute("update utterances set text = ?, updated_at = ? where id = ?", (prev["orig"], now(), uid))
    db.commit()
    if rec_row:
        bump_trev(db, rec_row[0])


def replace_utterances(db, rec: str, utterances: list[dict]) -> None:
    """按 id 对比：文字、名字、说话人、结束时间都没变的行保留原 updated_at；消失的行删掉并记在 meta。
    手动改过的句子（edits）用改后的文字。"""
    old = {r["id"]: r for r in db.execute("select * from utterances where recording_id = ?", (rec,))}
    edited = edits(db, rec)
    seen = set()
    for u in utterances:
        uid = utterance_id(rec, u["start"], seen)
        seen.add(uid)
        if uid in edited:
            u = {**u, "text": edited[uid]}
        row = (u["text"], u.get("name"), u["speaker"], u["end"])
        o = old.get(uid)
        if o is not None and (o["text"], o["name"], o["speaker_label"], o["end"]) == row:
            continue
        db.execute("insert or replace into utterances values (?,?,?,?,?,?,?,?,?)",
                   (uid, rec, u["start"], u["end"], u["at"], u["speaker"], u.get("name"), u["text"], now()))
        db.execute("delete from meta where key = ?", (f"deleted:{uid}",))
    gone = [uid for uid in old if uid not in seen]
    for uid in gone:
        db.execute("delete from utterances where id = ?", (uid,))
        db.execute("insert or replace into meta values (?, ?)", (f"deleted:{uid}", now()))
    db.commit()


def set_device(db, rec: str, device_id: str, name: str) -> None:
    """录音用的设备（App 开始录音时写）；灵敏度按设备取。存在 meta，不改表结构。"""
    db.execute("insert or replace into meta values (?, ?)",
               (f"device:{rec}", json.dumps({"id": device_id, "name": name}, ensure_ascii=False)))
    db.commit()


def device(db, rec: str):
    row = db.execute("select value from meta where key = ?", (f"device:{rec}",)).fetchone()
    return json.loads(row[0]) if row else None


def set_gain(db, rec: str, gain_db: float) -> None:
    """转写前自动放大了多少 dB（meta gain:<录音>）；界面据此提示「录音音量偏小」。"""
    db.execute("insert or replace into meta values (?, ?)", (f"gain:{rec}", str(gain_db)))
    db.commit()


def gain(db, rec: str) -> float:
    row = db.execute("select value from meta where key = ?", (f"gain:{rec}",)).fetchone()
    return float(row[0]) if row else 0.0


def set_topic(db, rec: str, topic: str) -> None:
    """Claude 整理时写的主题（meta topic:<录音>）；没起标题的录音在侧栏用它当名字。"""
    db.execute("insert or replace into meta values (?, ?)", (f"topic:{rec}", topic))
    db.execute("update recordings set updated_at = ? where id = ?", (now(), rec))     # memlog 插件靠它发现会话名变了
    db.commit()


def topic(db, rec: str):
    row = db.execute("select value from meta where key = ?", (f"topic:{rec}",)).fetchone()
    return row[0] if row else None


def delete_recording(db, rec: str) -> None:
    """删这条录音的所有数据库记录。句子经 replace_utterances 删，所以会留下 deleted:<句子 id>，memlog 插件据此删掉已交过的事件。
    声纹登记的人（people / voice_examples）不动：它们是人的声纹，不是这条录音的内容。"""
    replace_utterances(db, rec, [])
    db.execute("delete from speakers where recording_id = ?", (rec,))
    for prefix in ("device", "vad", "gain", "source", "topic", "asrchunk", "seq", "engine", "trev", "crev"):
        db.execute("delete from meta where key = ?", (f"{prefix}:{rec}",))
    for prefix in (f"confirmed:{rec}:", f"edit:{rec}:"):
        db.execute("delete from meta where substr(key, 1, ?) = ?", (len(prefix), prefix))
    db.execute("delete from recordings where id = ?", (rec,))
    db.commit()
