import json

import pytest

from murmur import paths, run, store, voices

REC = "rec-20261030-100000"
X, Y = [1.0, 0.0], [0.0, 1.0]

STAGE1 = {
    "duration": 10.0, "chunks": [[0, 10]],
    "turns": [{"start": 0.0, "end": 3.0, "speaker": "S1"}, {"start": 5.0, "end": 8.0, "speaker": "S2"}],
    "speakers": {"S1": {"seconds": 3.0, "segments": 2, "vector": X, "segment_vectors": [X, X]},
                 "S2": {"seconds": 3.0, "segments": 1, "vector": Y, "segment_vectors": [Y]}},
    "loudness_step": 0.1, "loudness_db": [-30.0] * 100,
}
RAW = {"chunks": [{"start": 0, "end": 10, "text": "你好。在的。",
                   "items": [{"start": 1.0, "end": 1.5, "from": 0, "to": 3},
                             {"start": 6.0, "end": 6.5, "from": 3, "to": 6}]}]}


def fake_convert(src, wav):
    wav.write_bytes(b"wav")


def fake_stage1(wav, on_progress, threshold):
    on_progress("speakers", None, None)
    return STAGE1


def fake_stage2(wav, stage1_path, on_progress):
    assert json.loads(stage1_path.read_text())["duration"] == 10.0
    for i in (1, 2):
        on_progress("transcribe", i, 2)
    on_progress("align", 2, 2)
    return RAW


def setup(murmur_home):
    db = store.connect()
    audio = murmur_home / "recordings" / f"{REC}.m4a"
    audio.parent.mkdir(parents=True)
    audio.write_bytes(b"m4a")
    store.add_recording(db, REC, "2026-10-30T10:00:00+08:00", str(audio))
    voices.enroll(db, "Alex", [X], None, None)
    return db


def process(lines, **kw):
    return run.process(REC, convert=fake_convert, run_stage1=fake_stage1, run_stage2=kw.get("stage2", fake_stage2),
                       emit=lines.append)


def test_process_writes_transcript_and_reports_progress(murmur_home):
    db = setup(murmur_home)
    lines = []
    assert process(lines) == 2
    r = store.recording(db, REC)
    assert (r["status"], r["progress"], r["error"], r["duration"], r["pipeline_version"]) == ("done", None, None, 10.0, 1)
    rows = db.execute("select speaker_label, name, text, at from utterances order by start").fetchall()
    assert [tuple(x) for x in rows] == [("S1", "Alex", "你好。", "2026-10-30T10:00:01+08:00"),
                                        ("S2", None, "在的。", "2026-10-30T10:00:06+08:00")]
    assert db.execute("select name from speakers where label='S1'").fetchone()[0] == "Alex"
    stages = [x.get("stage") for x in lines]
    assert stages == ["prepare", "speakers", "transcribe", "transcribe", "align", "attribute", "done"]
    assert lines[2] == {"stage": "transcribe", "n": 1, "total": 2}
    assert lines[-1]["utterances"] == 2
    work = paths.work_dir(REC)
    assert (work / "stage1.json").exists() and (work / "raw.json").exists() and not (work / "a.wav").exists()
    md = (murmur_home / "transcripts" / "2026-10-30 10.00.00.md").read_text()
    assert "**00:00:01 Alex**：你好。" in md and "未识别 · S2" in md


def test_failure_marks_failed_never_processing(murmur_home):
    db = setup(murmur_home)

    def boom(wav, stage1_path, on_progress):
        raise RuntimeError("Qwen 崩了")
    lines = []
    with pytest.raises(RuntimeError):
        process(lines, stage2=boom)
    r = store.recording(db, REC)
    assert r["status"] == "failed" and "Qwen 崩了" in r["error"]
    assert lines[-1] == {"error": "Qwen 崩了"}


def test_enroll_names_speaker_everywhere_and_forget_undoes_it(murmur_home):
    db = setup(murmur_home)
    process([])
    lines = []
    run.enroll(REC, "S2", "Sam", emit=lines.append)
    assert lines[0] == {"enrolled": 1, "skipped": 0, "name": "Sam"}
    assert db.execute("select name from utterances where speaker_label='S2'").fetchone()[0] == "Sam"
    assert "**00:00:06 Sam**：在的。" in (murmur_home / "transcripts" / "2026-10-30 10.00.00.md").read_text()
    run.forget("Sam", emit=lines.append)
    assert db.execute("select name from utterances where speaker_label='S2'").fetchone()[0] is None
    assert "Sam" not in voices.people(db)
    assert db.execute("select count(*) from meta where key like 'confirmed:%'").fetchone()[0] == 0


def test_enrolled_label_is_named_even_below_threshold(murmur_home):
    db = setup(murmur_home)
    process([])
    STAGE1_LOW = json.loads((paths.work_dir(REC) / "stage1.json").read_text())
    STAGE1_LOW["speakers"]["S2"]["vector"] = [0.76, 0.65]        # 和自己的片段只有 0.65 分，按分数起不了名
    (paths.work_dir(REC) / "stage1.json").write_text(json.dumps(STAGE1_LOW))
    run.enroll(REC, "S2", "Sam", emit=[].append)
    assert db.execute("select name from utterances where speaker_label='S2'").fetchone()[0] == "Sam"


def test_reattribute_skips_recordings_without_stage_files(murmur_home):
    db = setup(murmur_home)
    process([])
    store.add_recording(db, "rec-x", "2026-10-30T11:00:00+08:00", "/nope.m4a", status="done")
    lines = []
    assert run.reattribute(None, emit=lines.append) == [REC]


def test_cli_import_voiceprints(murmur_home, tmp_path, capsys):
    f = tmp_path / "v.json"
    f.write_text(json.dumps({"people": {"Taylor": {"embeddings": [Y]}}}))
    assert run.main(["import-voiceprints", str(f)]) == 0
    assert json.loads(capsys.readouterr().out.strip().splitlines()[-1]) == {"imported": {"Taylor": 1}}


def test_cli_reports_errors_as_json(murmur_home, capsys):
    assert run.main(["process", "rec-missing"]) == 1
    assert "error" in json.loads(capsys.readouterr().out.strip().splitlines()[-1])


def test_closed_stdout_does_not_fail_the_job(murmur_home):
    db = setup(murmur_home)

    def broken(line):
        raise BrokenPipeError(32, "Broken pipe")
    assert run.process(REC, convert=fake_convert, run_stage1=fake_stage1, run_stage2=fake_stage2,
                       emit=run.Emitter(broken)) == 2
    assert store.recording(db, REC)["status"] == "done"


def test_second_process_waits_for_the_lock_then_sees_done(murmur_home):
    import fcntl
    db = setup(murmur_home)
    process([])
    lock = run.job_lock(REC)
    fcntl.flock(lock, fcntl.LOCK_EX)
    lines = []
    import threading
    t = threading.Thread(target=lambda: run.process(REC, convert=fake_convert, run_stage1=fake_stage1,
                                                    run_stage2=fake_stage2, emit=lines.append))
    t.start()
    t.join(0.3)
    assert t.is_alive() and lines == [{"stage": "waiting"}]          # 另一个进程在转写：等它
    fcntl.flock(lock, fcntl.LOCK_UN)
    lock.close()
    t.join(5)
    assert lines[-1] == {"stage": "done", "utterances": 2}
    assert [x.get("stage") for x in lines].count("prepare") == 0      # 已经是 done：不重跑


def test_sigterm_stops_the_stage_child(murmur_home, tmp_path):
    import os
    import signal
    import subprocess
    import sys
    import time
    pidfile = tmp_path / "child.pid"
    code = f"""
import signal, sys
sys.path.insert(0, {str(paths.engines_dir().parent)!r})
from murmur import run
from pathlib import Path
signal.signal(signal.SIGTERM, run._on_term)
run._run(["sh", "-c", "echo $$ > {pidfile}; exec sleep 60"], Path({str(tmp_path / 'out.txt')!r}), lambda l: None)
"""
    p = subprocess.Popen([sys.executable, "-c", code])
    for _ in range(50):
        if pidfile.exists() and pidfile.read_text().strip():
            break
        time.sleep(0.1)
    child = int(pidfile.read_text())
    p.send_signal(signal.SIGTERM)
    assert p.wait(5) == 128 + signal.SIGTERM
    time.sleep(0.2)
    try:
        os.kill(child, 0)
        alive = True
    except ProcessLookupError:
        alive = False
    assert not alive


def test_vad_threshold_per_device(murmur_home):
    assert paths.VAD_FALLBACK == 0.25                                      # 自动放大之后所有设备共用的默认值
    assert paths.VAD_DEVICE_DEFAULTS == {}
    assert paths.vad_threshold(None) == paths.VAD_FALLBACK
    assert paths.vad_threshold("BuiltInMicrophoneDevice") == paths.VAD_FALLBACK
    (murmur_home / "config.json").write_text(json.dumps({"vad_threshold": {"BuiltInMicrophoneDevice": 0.3,
                                                                           "AirPods": 0.2}}))
    assert paths.vad_threshold("BuiltInMicrophoneDevice") == 0.3
    assert paths.vad_threshold("AirPods") == 0.2
    assert paths.vad_threshold("other") == paths.VAD_FALLBACK


def test_process_uses_the_recording_device_threshold(murmur_home):
    db = setup(murmur_home)
    store.set_device(db, REC, "BuiltInMicrophoneDevice", "MacBook Pro麦克风")
    seen = []

    def stage1(wav, on_progress, threshold):
        seen.append(threshold)
        return STAGE1
    run.process(REC, convert=fake_convert, run_stage1=stage1, run_stage2=fake_stage2, emit=[].append)
    assert seen == [paths.vad_threshold("BuiltInMicrophoneDevice")]
    assert store.device(db, REC) == {"id": "BuiltInMicrophoneDevice", "name": "MacBook Pro麦克风"}


def test_explicit_vad_overrides_and_is_remembered(murmur_home):
    db = setup(murmur_home)
    seen = []

    def stage1(wav, on_progress, threshold):
        seen.append(threshold)
        return STAGE1
    run.process(REC, convert=fake_convert, run_stage1=stage1, run_stage2=fake_stage2, emit=[].append, vad=0.15)
    run.process(REC, convert=fake_convert, run_stage1=stage1, run_stage2=fake_stage2, emit=[].append)
    assert seen == [0.15, 0.15]                       # 重转时沿用这条录音上次选的灵敏度


def test_cli_process_accepts_vad(murmur_home, monkeypatch):
    got = {}
    monkeypatch.setattr(run, "process", lambda rec, **kw: got.update(rec=rec, **kw))
    assert run.main(["process", "rec-1", "--vad", "0.2"]) == 0
    assert got == {"rec": "rec-1", "vad": 0.2}


def test_quiet_db_comes_from_config(murmur_home):
    assert paths.config()["quiet_db"] == 25
    db = setup(murmur_home)
    process([])
    loud = json.loads((paths.work_dir(REC) / "stage1.json").read_text())
    loud["loudness_db"] = [-30.0] * 50 + [-52.0] * 50              # S2 那句低 22 dB
    (paths.work_dir(REC) / "stage1.json").write_text(json.dumps(loud))
    run.reattribute(None, emit=[].append)
    assert db.execute("select count(*) from utterances").fetchone()[0] == 2
    (murmur_home / "config.json").write_text(json.dumps({"quiet_db": 20}))
    run.reattribute(None, emit=[].append)
    assert db.execute("select count(*) from utterances").fetchone()[0] == 1


# ---- C7b：按声音认「未知」句子 ----

UNK_STAGE1 = {
    "duration": 30.0, "chunks": [[0, 30]],
    "turns": [{"start": 0.0, "end": 3.0, "speaker": "S1"}, {"start": 5.0, "end": 8.0, "speaker": "S2"}],
    "speakers": {"S1": {"seconds": 3.0, "segments": 2, "vector": X, "segment_vectors": [X, X]},
                 "S2": {"seconds": 3.0, "segments": 1, "vector": Y, "segment_vectors": [Y, Y]}},
    "loudness_step": 0.1, "loudness_db": [-30.0] * 300,
}
UNK_RAW = {"chunks": [{"start": 0, "end": 30, "text": "你好。后来的。",
                       "items": [{"start": 1.0, "end": 1.5, "from": 0, "to": 3},
                                 {"start": 20.0, "end": 21.0, "from": 3, "to": 7}]}]}


def unk_stage1(wav, on_progress, threshold):
    return UNK_STAGE1


def unk_stage2(wav, stage1_path, on_progress):
    return UNK_RAW


def fake_embed(wav, spans, on_progress):
    assert spans == [[20.0, 21.0]]
    return [{"start": 20.0, "end": 21.0, "vector": Y}]


def test_process_names_unknown_lines_by_voice(murmur_home):
    db = setup(murmur_home)
    lines = []
    run.process(REC, convert=fake_convert, run_stage1=unk_stage1, run_stage2=unk_stage2, run_embed=fake_embed,
                emit=lines.append)
    rows = db.execute("select speaker_label, text from utterances order by start").fetchall()
    assert [tuple(r) for r in rows] == [("S1", "你好。"), ("S2", "后来的。")]
    assert json.loads((paths.work_dir(REC) / "span_vectors.json").read_text()) == {"20000": Y}
    assert "voices" in [x.get("stage") for x in lines]


def test_embedding_failure_leaves_lines_unknown_but_job_done(murmur_home):
    db = setup(murmur_home)

    def broken(wav, spans, on_progress):
        raise RuntimeError("音频环境坏了")
    run.process(REC, convert=fake_convert, run_stage1=unk_stage1, run_stage2=unk_stage2, run_embed=broken,
                emit=[].append)
    assert store.recording(db, REC)["status"] == "done"
    assert [r[0] for r in db.execute("select speaker_label from utterances order by start")] == ["S1", "?"]


def test_reattribute_reuses_saved_span_vectors(murmur_home):
    db = setup(murmur_home)
    run.process(REC, convert=fake_convert, run_stage1=unk_stage1, run_stage2=unk_stage2, run_embed=fake_embed,
                emit=[].append)
    voices.enroll(db, "Sam", [Y], None, None)
    run.reattribute(None, emit=[].append)
    assert [tuple(r) for r in db.execute("select speaker_label, name from utterances order by start")] == \
        [("S1", "Alex"), ("S2", "Sam")]


def test_embed_spans_command_fills_in_an_older_recording(murmur_home):
    db = setup(murmur_home)
    run.process(REC, convert=fake_convert, run_stage1=unk_stage1, run_stage2=unk_stage2,
                run_embed=lambda *a: (_ for _ in ()).throw(RuntimeError("x")), emit=[].append)
    assert not (paths.work_dir(REC) / "span_vectors.json").exists()
    lines = []
    assert run.embed_spans(REC, convert=fake_convert, run_embed=fake_embed, emit=lines.append) == 1
    assert [r[0] for r in db.execute("select speaker_label from utterances order by start")] == ["S1", "S2"]
    assert lines[-1] == {"stage": "done", "embedded": 1}
    assert not (paths.work_dir(REC) / "a.wav").exists()


def test_cli_cleanup_runs_the_cleanup_and_does_not_double_report(murmur_home, monkeypatch, capsys):
    from murmur import cleanup
    got = []
    monkeypatch.setattr(cleanup, "run", lambda rec, **kw: got.append(rec))
    assert run.main(["cleanup", "rec-1"]) == 0 and got == ["rec-1"]

    def boom(rec, **kw):
        print(json.dumps({"error": "403"}))             # cleanup.run 自己已经汇报过 error
        raise cleanup.CleanupError("403")
    monkeypatch.setattr(cleanup, "run", boom)
    capsys.readouterr()
    assert run.main(["cleanup", "rec-1"]) == 1
    assert capsys.readouterr().out.strip().splitlines() == ['{"error": "403"}']


def test_cli_set_me(murmur_home, capsys):
    db = setup(murmur_home)
    voices.enroll(db, "Taylor", [Y], None, None)
    assert run.main(["set-me", "Taylor"]) == 0
    assert json.loads(capsys.readouterr().out.strip().splitlines()[-1]) == {"me": "Taylor"}
    assert db.execute("select is_me from people where name='Taylor'").fetchone()[0] == 1


# ---- 自动放大：音量太小的录音先放大到标准水平再转写（2026-11-03） ----

def test_process_amplifies_quiet_audio_and_remembers_the_gain(murmur_home):
    db = setup(murmur_home)
    applied = []
    run.process(REC, convert=fake_convert, run_stage1=fake_stage1, run_stage2=fake_stage2, emit=[].append,
                normalize=lambda wav: applied.append(wav.name) or 20.0)
    assert applied == ["a.wav"]
    assert store.gain(db, REC) == 20.0


def test_normalize_failure_does_not_fail_the_job(murmur_home):
    db = setup(murmur_home)

    def boom(wav):
        raise RuntimeError("ffmpeg 坏了")
    run.process(REC, convert=fake_convert, run_stage1=fake_stage1, run_stage2=fake_stage2, emit=[].append,
                normalize=boom)
    assert store.recording(db, REC)["status"] == "done" and store.gain(db, REC) == 0.0


def test_embed_spans_uses_the_same_gain_as_the_transcription(murmur_home):
    db = setup(murmur_home)
    run.process(REC, convert=fake_convert, run_stage1=unk_stage1, run_stage2=unk_stage2,
                run_embed=lambda *a: (_ for _ in ()).throw(RuntimeError("x")), emit=[].append,
                normalize=lambda wav: 12.0)
    seen = []
    run.embed_spans(REC, convert=fake_convert, run_embed=fake_embed, emit=[].append,
                    apply_gain=lambda wav, g: seen.append(g))
    assert seen == [12.0]
