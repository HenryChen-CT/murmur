from murmur import paths, store, transcript


def seed(db):
    store.add_recording(db, "rec-20261102-134933", "2026-11-02T13:49:33+08:00", "/x.m4a")
    store.set_status(db, "rec-20261102-134933", "done", duration=9842.4)
    store.replace_utterances(db, "rec-20261102-134933", [
        {"start": 2.0, "end": 4.0, "at": "2026-11-02T13:49:35+08:00", "speaker": "S1", "name": "Alex", "text": "开始吧。"},
        {"start": 3700.0, "end": 3702.0, "at": "2026-11-02T14:51:13+08:00", "speaker": "S2", "name": None, "text": "好的。"},
        {"start": 3703.0, "end": 3704.0, "at": "2026-11-02T14:51:16+08:00", "speaker": "?", "name": None, "text": "嗯。"},
    ])


def test_markdown_lists_lines_with_time_and_speaker(murmur_home):
    db = store.connect()
    seed(db)
    f = transcript.write(db, "rec-20261102-134933")
    assert f == paths.home() / "transcripts" / "2026-11-02 13.49.33.md"
    text = f.read_text()
    assert text.startswith("# 11月2日 13:49 的对话\n")
    assert "2026-11-02 13:49 · 2 小时 44 分 · Alex，另有 1 位未识别" in text
    assert "**00:00:02 Alex**：开始吧。" in text
    assert "**01:01:40 未识别 · S2**：好的。" in text
    assert "**01:01:43 未知**：嗯。" in text


def test_title_is_used_and_rewrite_follows_renames(murmur_home):
    db = store.connect()
    seed(db)
    store.set_status(db, "rec-20261102-134933", "done", title="周会")
    db.execute("update utterances set name='Sam' where speaker_label='S2'")
    db.commit()
    text = transcript.write(db, "rec-20261102-134933").read_text()
    assert text.startswith("# 周会\n") and "**01:01:40 Sam**：好的。" in text
