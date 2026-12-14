"""每条录音一份 Markdown 文稿：<MURMUR_HOME>/transcripts/<YYYY-MM-DD HH.mm.ss>.md（同一分钟可能有两条录音）。
转写完、重新归属（起名 / 删除声纹）后重写，名字跟着更新。库仍是唯一数据来源，文稿只是方便打开看。"""
from datetime import datetime

from murmur import paths


def speaker_name(name, label) -> str:
    if name:
        return name
    return "未知" if label == "?" else f"未识别 · {label}"


def _clock(seconds: float) -> str:
    s = int(seconds)
    return f"{s // 3600:02d}:{s % 3600 // 60:02d}:{s % 60:02d}"


def _duration(seconds) -> str:
    if not seconds:
        return ""
    m = int(round(seconds / 60))
    return f"{m // 60} 小时 {m % 60} 分" if m >= 60 else f"{max(m, 1)} 分钟"


def path_for(started_at: str):
    return paths.home() / "transcripts" / (datetime.fromisoformat(started_at).strftime("%Y-%m-%d %H.%M.%S") + ".md")


def write(db, rec_id: str):
    rec = db.execute("select * from recordings where id = ?", (rec_id,)).fetchone()
    rows = db.execute('select start, speaker_label, name, text from utterances where recording_id = ? order by start',
                      (rec_id,)).fetchall()
    start = datetime.fromisoformat(rec["started_at"])
    title = rec["title"] or f"{start.month}月{start.day}日 {start:%H:%M} 的对话"
    named = list(dict.fromkeys(r["name"] for r in rows if r["name"]))
    unnamed = {r["speaker_label"] for r in rows if not r["name"] and r["speaker_label"] != "?"}
    people = "、".join(named) + (f"{'，' if named else ''}另有 {len(unnamed)} 位未识别" if unnamed else "")
    from murmur import store
    seq = store.seq_of(db, rec_id)
    engine = "云端识别（AssemblyAI）" if store.engine_of(db, rec_id) == "assemblyai" else "本地识别"
    meta = " · ".join(x for x in ((f"#{seq}" if seq else ""), f"{start:%Y-%m-%d %H:%M}", _duration(rec["duration"]),
                                  people, engine) if x)
    lines = [f"# {title}", "", meta, ""]
    lines += [f"**{_clock(r['start'])} {speaker_name(r['name'], r['speaker_label'])}**：{r['text']}" + "  " for r in rows]
    f = path_for(rec["started_at"])
    f.parent.mkdir(parents=True, exist_ok=True)
    f.write_text("\n".join(lines).rstrip() + "\n")
    return f
