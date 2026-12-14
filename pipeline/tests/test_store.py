from murmur import store


def test_schema_and_recording_roundtrip(murmur_home):
    db = store.connect()
    store.add_recording(db, "rec-20261030-100000", "2026-10-30T10:00:00+08:00", "/x.m4a")
    store.set_status(db, "rec-20261030-100000", "processing", progress="转写 3/41")
    r = db.execute("select status, progress from recordings").fetchone()
    assert tuple(r) == ("processing", "转写 3/41")


def test_replace_utterances_keeps_updated_at_when_unchanged(murmur_home):
    db = store.connect()
    store.add_recording(db, "r", "2026-10-30T10:00:00+08:00", "/x.m4a")
    u = [{"start": 1.0, "end": 2.0, "at": "2026-10-30T10:00:01+08:00", "speaker": "S1", "name": "Alex", "text": "好"}]
    store.replace_utterances(db, "r", u)
    first = db.execute("select updated_at from utterances").fetchone()[0]
    store.replace_utterances(db, "r", u)
    assert db.execute("select updated_at from utterances").fetchone()[0] == first
    u[0]["name"] = "Taylor"
    store.replace_utterances(db, "r", u)
    assert tuple(db.execute("select name, updated_at > ? from utterances", (first,)).fetchone()) == ("Taylor", 1)


def test_vanished_utterances_are_deleted_and_remembered(murmur_home):
    db = store.connect()
    store.add_recording(db, "r", "2026-10-30T10:00:00+08:00", "/x.m4a")
    a = {"start": 1.0, "end": 2.0, "at": "t", "speaker": "S1", "name": None, "text": "一"}
    b = {"start": 3.5, "end": 4.0, "at": "t", "speaker": "S2", "name": None, "text": "二"}
    store.replace_utterances(db, "r", [a, b])
    store.replace_utterances(db, "r", [a])
    assert [r[0] for r in db.execute("select id from utterances")] == ["r:1000"]
    assert db.execute("select count(*) from meta where key = 'deleted:r:3500'").fetchone()[0] == 1
    store.replace_utterances(db, "r", [a, b])                     # 又出现了：不再算删除
    assert db.execute("select count(*) from meta where key = 'deleted:r:3500'").fetchone()[0] == 0


def test_replace_speakers(murmur_home):
    db = store.connect()
    store.add_recording(db, "r", "2026-10-30T10:00:00+08:00", "/x.m4a")
    store.replace_speakers(db, "r", {"S1": {"seconds": 12.5, "segments": 3, "vector": [1.0, 0.0],
                                            "name": "Alex", "scores": {"Alex": 0.9}}})
    store.replace_speakers(db, "r", {"S2": {"seconds": 1.0, "segments": 0, "vector": None,
                                            "name": None, "scores": {}}})
    rows = db.execute("select label, name, vector from speakers").fetchall()
    assert [tuple(r) for r in rows] == [("S2", None, None)]


def test_now_is_strictly_increasing():
    a, b = store.now(), store.now()
    assert b > a


def test_two_utterances_with_the_same_start_both_survive(murmur_home):
    # 2026-11-03 在 2 小时会议里撞到：一句 0 秒长的「对的。」和下一句起始时间相同，id 一样，后写的覆盖了先写的
    db = store.connect()
    store.add_recording(db, "r", "2026-10-30T10:00:00+08:00", "/x.m4a")
    u = [{"start": 994.71, "end": 994.71, "at": "t", "speaker": "?", "name": None, "text": "对的。"},
         {"start": 994.71, "end": 997.99, "at": "t", "speaker": "S4", "name": None, "text": "就我一个消息，"}]
    store.replace_utterances(db, "r", u)
    rows = db.execute("select id, text from utterances order by id").fetchall()
    assert [tuple(r) for r in rows] == [("r:994710", "对的。"), ("r:994711", "就我一个消息，")]
    first = db.execute("select updated_at from utterances where id='r:994711'").fetchone()[0]
    store.replace_utterances(db, "r", u)                          # 同样的输入：id 稳定，updated_at 不动
    assert db.execute("select updated_at from utterances where id='r:994711'").fetchone()[0] == first
    assert db.execute("select count(*) from utterances").fetchone()[0] == 2
