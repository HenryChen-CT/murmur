import json

import pytest

from murmur import cleanup, cloud, paths, run, store, transcript
from tests.test_run import REC, fake_convert, fake_stage1, fake_stage2, setup

WORDS = [{"text": "你好。", "start": 1000, "end": 1500}, {"text": "在的。", "start": 6000, "end": 6500}]


def fake_cloud(calls=None, error=None):
    def run_cloud(audio_path, on_progress):
        (calls if calls is not None else []).append(audio_path)
        on_progress("upload")
        on_progress("cloud")
        if error:
            raise cloud.CloudError(error)
        return cloud.to_raw(WORDS)
    return run_cloud


def go(db_home, engine=None, lines=None, cloud_fn=None, stage2=fake_stage2):
    return run.process(REC, convert=fake_convert, run_stage1=fake_stage1, run_stage2=stage2,
                       emit=(lines if lines is not None else []).append, engine=engine,
                       run_cloud=cloud_fn or fake_cloud())


def texts(db):
    return [r[0] for r in db.execute("select text from utterances where recording_id=? order by start", (REC,))]


def test_cloud_engine_replaces_only_the_transcription_stage(murmur_home):
    db = setup(murmur_home)
    calls, lines = [], []

    def boom(*a):
        raise AssertionError("本地识别不该被调用")
    go(murmur_home, engine="assemblyai", lines=lines, cloud_fn=fake_cloud(calls), stage2=boom)
    assert calls == [str(murmur_home / "recordings" / f"{REC}.m4a")]                  # 上传的是原始录音
    rows = db.execute("select speaker_label, name, text from utterances order by start").fetchall()
    assert [tuple(r) for r in rows] == [("S1", "Alex", "你好。"), ("S2", None, "在的。")]   # 说话人分离、声纹起名还是本地的
    assert [x.get("stage") for x in lines if x.get("stage") in ("upload", "cloud")] == ["upload", "cloud"]
    assert db.execute("select value from meta where key = ?", (f"engine:{REC}",)).fetchone()[0] == "assemblyai"
    assert store.recording(db, REC)["status"] == "done"


def test_local_engine_is_recorded_too_and_is_the_default(murmur_home):
    db = setup(murmur_home)
    go(murmur_home)
    assert db.execute("select value from meta where key = ?", (f"engine:{REC}",)).fetchone()[0] == "local"


def test_engine_choice_is_remembered_and_an_explicit_choice_wins(murmur_home):
    db = setup(murmur_home)
    calls = []
    go(murmur_home, engine="assemblyai", cloud_fn=fake_cloud(calls))
    go(murmur_home, cloud_fn=fake_cloud(calls))                                        # 没指定：沿用上次（云端）
    assert len(calls) == 2
    go(murmur_home, engine="local", cloud_fn=fake_cloud(calls))                        # 明确改回本地
    assert len(calls) == 2
    assert db.execute("select value from meta where key = ?", (f"engine:{REC}",)).fetchone()[0] == "local"


def test_config_default_engine_applies_to_recordings_without_a_history(murmur_home):
    setup(murmur_home)
    (murmur_home / "config.json").write_text(json.dumps({"asr_engine": "assemblyai"}))
    calls = []
    go(murmur_home, cloud_fn=fake_cloud(calls))
    assert len(calls) == 1


def test_cloud_failure_marks_the_recording_failed_and_keeps_the_old_text(murmur_home):
    db = setup(murmur_home)
    go(murmur_home)
    before = texts(db)
    lines = []
    with pytest.raises(cloud.CloudError):
        go(murmur_home, engine="assemblyai", lines=lines, cloud_fn=fake_cloud(error="云端转写失败：audio too short"))
    r = store.recording(db, REC)
    assert r["status"] == "failed" and "audio too short" in r["error"]
    assert texts(db) == before                                                          # 旧的文字不丢
    assert db.execute("select value from meta where key = ?", (f"engine:{REC}",)).fetchone()[0] == "local"
    assert {"error": "云端转写失败：audio too short"} in lines


def test_transcript_header_says_which_engine_produced_it(murmur_home):
    db = setup(murmur_home)
    go(murmur_home, engine="assemblyai")
    head = transcript.write(db, REC).read_text().splitlines()[2]
    assert "云端识别" in head and "AssemblyAI" in head
    go(murmur_home, engine="local")
    assert "本地识别" in transcript.write(db, REC).read_text().splitlines()[2]


def test_recordings_before_this_feature_count_as_local(murmur_home):
    db = setup(murmur_home)
    go(murmur_home)
    db.execute("delete from meta where key like 'engine:%'")
    db.commit()
    assert "本地识别" in transcript.write(db, REC).read_text().splitlines()[2]


def test_cleanup_goes_stale_when_the_text_is_replaced_or_edited(murmur_home):
    from tests.test_cleanup import FakeLLM
    db = setup(murmur_home)
    go(murmur_home)
    cleanup.run(REC, llm=FakeLLM(), emit=[].append)
    assert store.cleanup_stale(db, REC) is False
    go(murmur_home, engine="assemblyai")                                                # 重新识别：文字换了
    assert store.cleanup_stale(db, REC) is True
    cleanup.run(REC, llm=FakeLLM(), emit=[].append)                                     # 重新整理：不再过期
    assert store.cleanup_stale(db, REC) is False
    run.edit_utterance(f"{REC}:1000", "你好呀。", emit=[].append)                       # 手动改了文字：也过期
    assert store.cleanup_stale(db, REC) is True


def test_delete_removes_engine_and_revision_meta(murmur_home):
    db = setup(murmur_home)
    go(murmur_home, engine="assemblyai")
    run.delete_recording(REC, emit=[].append)
    assert db.execute("select count(*) from meta where key like 'engine:%' or key like 'trev:%' or key like 'crev:%'").fetchone()[0] == 0


def test_cli_engine_option(murmur_home, monkeypatch):
    setup(murmur_home)
    seen = {}
    monkeypatch.setattr(run, "process", lambda rec, **kw: seen.update(kw) or 1)
    assert run.main(["process", REC, "--engine", "assemblyai", "--vad", "0.3"]) == 0
    assert seen == {"vad": 0.3, "engine": "assemblyai"}
