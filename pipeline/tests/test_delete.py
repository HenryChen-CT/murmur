import fcntl

import pytest

from murmur import cleanup, paths, run, store, transcript, voices

REC, OTHER = "rec-20261030-100000", "rec-20261030-110000"


def seed(db, rec, started, with_files=True):
    audio = paths.home() / "recordings" / f"{rec}.m4a"
    audio.parent.mkdir(parents=True, exist_ok=True)
    audio.write_bytes(b"audio")
    store.add_recording(db, rec, started, str(audio))
    store.set_status(db, rec, "done", duration=60.0)
    store.replace_speakers(db, rec, {"S1": {"seconds": 5.0, "segments": 1, "vector": [1.0, 0.0]}})
    store.replace_utterances(db, rec, [{"start": 1.0, "end": 2.0, "at": "t", "speaker": "S1", "name": "Alex", "text": f"你好{rec}"}])
    for key in (f"device:{rec}", f"vad:{rec}", f"gain:{rec}", f"source:{rec}", f"topic:{rec}", f"confirmed:{rec}:S1"):
        db.execute("insert or replace into meta values (?, ?)", (key, "x"))
    db.commit()
    if with_files:
        work = paths.work_dir(rec)
        work.mkdir(parents=True, exist_ok=True)
        (work / "stage1.json").write_text("{}")
        for f in (transcript.path_for(started), cleanup.path_for(started)):
            f.parent.mkdir(parents=True, exist_ok=True)
            f.write_text("文稿")
    return audio


def test_delete_removes_rows_meta_and_every_file_but_leaves_other_recordings(murmur_home):
    db = store.connect()
    audio = seed(db, REC, "2026-10-30T10:00:00+08:00")
    other_audio = seed(db, OTHER, "2026-10-30T11:00:00+08:00")
    uid = db.execute("select id from utterances where recording_id = ?", (REC,)).fetchone()[0]
    voices.enroll(db, "Alex", [[1.0, 0.0]], REC, "S1")
    emitted = []
    run.delete_recording(REC, emit=emitted.append)
    assert store.recording(db, REC) is None
    assert db.execute("select count(*) from utterances where recording_id = ?", (REC,)).fetchone()[0] == 0
    assert db.execute("select count(*) from speakers where recording_id = ?", (REC,)).fetchone()[0] == 0
    # 这条录音的设置类 meta 都清掉，只剩给 memlog 的「句子已删除」记号
    assert {r[0] for r in db.execute("select key from meta where key like ?", (f"%{REC}%",))} == {f"deleted:{uid}"}
    # 文件都没了
    assert not audio.exists() and not paths.work_dir(REC).exists()
    assert not transcript.path_for("2026-10-30T10:00:00+08:00").exists()
    assert not cleanup.path_for("2026-10-30T10:00:00+08:00").exists()
    # 别的录音原样
    assert store.recording(db, OTHER) is not None and other_audio.exists() and paths.work_dir(OTHER).exists()
    assert db.execute("select count(*) from utterances where recording_id = ?", (OTHER,)).fetchone()[0] == 1
    # memlog 插件靠它删掉已交过的事件；声纹登记的人不受影响
    assert db.execute("select count(*) from meta where key = ?", (f"deleted:{uid}",)).fetchone()[0] == 1
    assert db.execute("select count(*) from people where name = 'Alex'").fetchone()[0] == 1
    assert emitted[-1] == {"stage": "done", "deleted": REC}


def test_missing_files_are_not_an_error(murmur_home):
    db = store.connect()
    audio = seed(db, REC, "2026-10-30T10:00:00+08:00", with_files=False)
    audio.unlink()
    run.delete_recording(REC, emit=[].append)
    assert store.recording(db, REC) is None


def test_unknown_recording_is_an_error(murmur_home):
    store.connect()
    with pytest.raises(ValueError, match="没有这条录音"):
        run.delete_recording("rec-nope", emit=[].append)


@pytest.mark.parametrize("status", ["recording", "processing"])
def test_busy_recordings_are_refused_and_untouched(murmur_home, status):
    db = store.connect()
    audio = seed(db, REC, "2026-10-30T10:00:00+08:00")
    store.set_status(db, REC, status)
    with pytest.raises(ValueError, match="录制或转写"):
        run.delete_recording(REC, emit=[].append)
    assert store.recording(db, REC) is not None and audio.exists()


def test_a_running_job_holds_the_lock_and_blocks_deletion(murmur_home):
    db = store.connect()
    audio = seed(db, REC, "2026-10-30T10:00:00+08:00")
    held = run.job_lock(REC)
    fcntl.flock(held, fcntl.LOCK_EX)
    with pytest.raises(ValueError, match="转写"):
        run.delete_recording(REC, emit=[].append)
    assert store.recording(db, REC) is not None and audio.exists()
    held.close()
