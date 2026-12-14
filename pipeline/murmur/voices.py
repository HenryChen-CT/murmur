"""声纹：每个人存所有确认过的片段向量（不取平均：同一个人离麦克风远近听起来不一样），存在 SQLite。"""
import json
from pathlib import Path

from murmur import paths, store
from murmur.attribute import person_score


def people(db) -> dict[str, list[list[float]]]:
    out = {r["name"]: [] for r in db.execute("select name from people order by name")}
    for r in db.execute("select person, vector from voice_examples order by id"):
        out.setdefault(r["person"], []).append(json.loads(r["vector"]))
    return out


def _ensure_person(db, person: str) -> None:
    db.execute("insert or ignore into people (name, is_me) values (?, ?)",
               (person, int(person == paths.config()["me"])))


def enroll(db, person: str, vectors, recording_id: str | None, label: str | None) -> tuple[int, int]:
    """返回 (收下, 跳过)。更像另一个已登记的人的片段不收，免得一个聚类里混进的几句别人的话污染声纹。"""
    known = people(db)
    own = known.get(person) or None
    others = [ex for n, ex in known.items() if n != person and ex]
    kept, skipped = [], 0
    for v in vectors:
        mine = person_score(v, own) if own else 1.0
        if others and max(person_score(v, ex) for ex in others) > mine:
            skipped += 1
            continue
        kept.append(v)
    _ensure_person(db, person)
    added = store.now()
    db.executemany("insert into voice_examples (person, vector, recording_id, label, added_at) values (?,?,?,?,?)",
                   [(person, json.dumps(v), recording_id, label, added) for v in kept])
    db.commit()
    return len(kept), skipped


def confirm(db, recording_id: str, label: str, person: str) -> None:
    """记下用户的指认：这条录音里的 label 就是 person（meta 表 confirmed:<录音>:<label>）。"""
    db.execute("insert or replace into meta values (?, ?)", (f"confirmed:{recording_id}:{label}", person))
    db.commit()


def confirmed(db, recording_id: str) -> dict[str, str]:
    prefix = f"confirmed:{recording_id}:"
    return {r["key"][len(prefix):]: r["value"]
            for r in db.execute("select key, value from meta where substr(key, 1, ?) = ?", (len(prefix), prefix))}


def set_me(db, person: str) -> None:
    """把「我」设成这个人：people.is_me（memlog 插件据此标 is_me）和 config.json 的 me（以后新登记 / 归属用）。"""
    if db.execute("select 1 from people where name = ?", (person,)).fetchone() is None:
        raise ValueError(f"没有这个人的声纹：{person}")
    db.execute("update people set is_me = (name = ?)", (person,))
    db.commit()
    f = paths.home() / "config.json"
    cfg = json.loads(f.read_text()) if f.exists() else {}
    cfg["me"] = person
    f.parent.mkdir(parents=True, exist_ok=True)
    f.write_text(json.dumps(cfg, ensure_ascii=False, indent=2))


def forget(db, person: str) -> None:
    db.execute("delete from people where name = ?", (person,))
    db.execute("delete from meta where key like 'confirmed:%' and value = ?", (person,))
    db.commit()


def import_json(db, path) -> dict[str, int]:
    """一次性导入兼容格式的 voiceprints.json（schema 2：每人一组片段向量）。"""
    data = json.loads(Path(path).read_text())
    counts = {}
    added = store.now()
    for name, p in data.get("people", {}).items():
        _ensure_person(db, name)
        db.executemany("insert into voice_examples (person, vector, recording_id, label, added_at) values (?,?,?,?,?)",
                       [(name, json.dumps(v), None, None, added) for v in p.get("embeddings", [])])
        counts[name] = len(p.get("embeddings", []))
    db.commit()
    return counts
