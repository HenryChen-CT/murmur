from murmur import run, store, transcript
from tests.test_delete import seed


def add(db, rec, started):
    store.add_recording(db, rec, started, f"/{rec}.m4a")


def test_new_recordings_get_increasing_numbers(murmur_home):
    db = store.connect()
    add(db, "rec-a", "2026-11-01T10:00:00+08:00")
    add(db, "rec-b", "2026-11-02T10:00:00+08:00")
    assert (store.seq_of(db, "rec-a"), store.seq_of(db, "rec-b")) == (1, 2)
    add(db, "rec-a", "2026-11-01T10:00:00+08:00")               # 重复插入（insert or ignore）不换号
    assert store.seq_of(db, "rec-a") == 1


def test_backfill_numbers_existing_recordings_in_recording_order(murmur_home):
    db = store.connect()
    for rec, t in (("rec-c", "2026-11-03T10:00:00+08:00"), ("rec-a", "2026-11-01T10:00:00+08:00"),
                   ("rec-b", "2026-11-02T10:00:00+08:00")):
        db.execute("insert into recordings (id, started_at, audio_path, status, updated_at) values (?,?,?,?,?)",
                   (rec, t, "/x", "done", "2026-11-05T00:00:00.000000+00:00"))
    db.commit()
    assert store.backfill_seqs(db) == 3
    assert [store.seq_of(db, r) for r in ("rec-a", "rec-b", "rec-c")] == [1, 2, 3]       # 早的号小
    assert store.backfill_seqs(db) == 0                                                    # 再跑不动
    # 补号后录音的 updated_at 变新，memlog 插件才会重新交一遍（会话名里带序号）
    assert db.execute("select updated_at from recordings where id='rec-a'").fetchone()[0] > "2026-11-05T00:00:00.000000+00:00"
    add(db, "rec-d", "2026-11-04T10:00:00+08:00")
    assert store.seq_of(db, "rec-d") == 4


def test_numbers_are_never_reused_after_a_delete(murmur_home):
    db = store.connect()
    seed(db, "rec-20261030-100000", "2026-10-30T10:00:00+08:00")
    seed(db, "rec-20261030-110000", "2026-10-30T11:00:00+08:00")
    store.backfill_seqs(db)
    last = store.seq_of(db, "rec-20261030-110000")
    run.delete_recording("rec-20261030-110000", emit=[].append)
    assert store.seq_of(db, "rec-20261030-110000") is None
    add(db, "rec-new", "2026-11-09T10:00:00+08:00")
    assert store.seq_of(db, "rec-new") == last + 1                                         # 不会顶替被删的号


def test_numbers_continue_after_the_highest_even_if_the_counter_is_missing(murmur_home):
    db = store.connect()
    add(db, "rec-a", "2026-11-01T10:00:00+08:00")
    db.execute("delete from meta where key = 'seq:next'")
    db.commit()
    add(db, "rec-b", "2026-11-02T10:00:00+08:00")
    assert store.seq_of(db, "rec-b") == 2


def test_transcript_header_carries_the_number(murmur_home):
    db = store.connect()
    seed(db, "rec-20261030-100000", "2026-10-30T10:00:00+08:00", with_files=False)
    store.backfill_seqs(db)
    f = transcript.write(db, "rec-20261030-100000")
    assert "#1 · " in f.read_text().splitlines()[2]
