import json

import pytest

from murmur import chunks, paths, run, store
from tests.test_run import REC, STAGE1, fake_convert, fake_stage1, setup

STEP = 0.1


def loud(n, quiet_at=()):
    """n 秒、每 0.1 秒一个电平：默认 -20 dB，quiet_at 里的秒数附近是 -50 dB（安静点）"""
    v = [-20.0] * int(n / STEP)
    for t in quiet_at:
        for i in range(int((t - 0.2) / STEP), int((t + 0.2) / STEP) + 1):
            v[i] = -50.0
    return v


def test_short_chunks_are_left_alone():
    assert chunks.split([[0.0, 8.0], [9.0, 14.5]], loud(20), STEP, limit=10) == [[0.0, 8.0], [9.0, 14.5]]


def test_a_long_chunk_is_cut_at_the_quietest_point():
    out = chunks.split([[0.0, 16.0]], loud(20, quiet_at=[7.0]), STEP, limit=10)
    assert len(out) == 2 and out[0][0] == 0.0 and out[1][1] == 16.0
    assert abs(out[0][1] - 7.0) <= 0.3 and out[0][1] == out[1][0]          # 在 7 秒附近安静处切，两段首尾相接


def test_pieces_are_never_longer_than_the_limit_nor_tiny():
    out = chunks.split([[0.0, 30.0]], loud(32), STEP, limit=10)
    assert all(b - a <= 10.0 + 1e-6 for a, b in out)
    assert all(b - a >= 2.5 for a, b in out)
    assert out[0][0] == 0.0 and out[-1][1] == 30.0
    assert all(out[i][1] == out[i + 1][0] for i in range(len(out) - 1))     # 不丢也不重叠


def test_cut_stays_away_from_the_ends_even_if_the_quiet_spot_is_right_there():
    out = chunks.split([[0.0, 12.0]], loud(14, quiet_at=[0.5]), STEP, limit=10)
    assert out[0][1] >= 2.5


def test_no_limit_means_unchanged():
    assert chunks.split([[0.0, 28.0]], loud(30), STEP, limit=None) == [[0.0, 28.0]]
    assert chunks.split([[0.0, 28.0]], loud(30), STEP, limit=0) == [[0.0, 28.0]]


def test_missing_loudness_falls_back_to_even_cuts():
    out = chunks.split([[0.0, 20.0]], [], STEP, limit=10)
    assert len(out) == 2 and all(b - a <= 10 for a, b in out)


def seen_stage2(seen):
    def stage2(wav, stage1_path, on_progress):
        seen.append(json.loads(stage1_path.read_text()))
        return {"chunks": [{"start": 0, "end": 10, "text": "你好。在的。",
                            "items": [{"start": 1.0, "end": 1.5, "from": 0, "to": 3},
                                      {"start": 6.0, "end": 6.5, "from": 3, "to": 6}]}]}
    return stage2


def test_process_splits_chunks_for_asr_and_remembers_the_choice(murmur_home):
    db = setup(murmur_home)
    seen = []
    run.process(REC, convert=fake_convert, run_stage1=fake_stage1, run_stage2=seen_stage2(seen), emit=[].append,
                asr_chunk=4.0)
    s1 = seen[0]
    assert len(s1["chunks"]) > 1 and all(b - a <= 4.0 + 1e-6 for a, b in s1["chunks"])
    assert s1["chunks_vad"] == [[0, 10]]                                    # 原来的语音段留着
    assert db.execute("select value from meta where key = ?", (f"asrchunk:{REC}",)).fetchone()[0] == "4.0"
    # 再转一次不带参数：沿用上次的选择
    seen.clear()
    run.process(REC, convert=fake_convert, run_stage1=fake_stage1, run_stage2=seen_stage2(seen), emit=[].append)
    assert len(seen[0]["chunks"]) > 1


def test_default_is_unchanged_and_zero_clears_the_choice(murmur_home):
    db = setup(murmur_home)
    seen = []
    run.process(REC, convert=fake_convert, run_stage1=fake_stage1, run_stage2=seen_stage2(seen), emit=[].append)
    assert seen[0]["chunks"] == [[0, 10]] and "chunks_vad" not in seen[0]
    run.process(REC, convert=fake_convert, run_stage1=fake_stage1, run_stage2=seen_stage2(seen), emit=[].append,
                asr_chunk=4.0)
    run.process(REC, convert=fake_convert, run_stage1=fake_stage1, run_stage2=seen_stage2(seen), emit=[].append,
                asr_chunk=0)
    assert seen[-1]["chunks"] == [[0, 10]]
    assert db.execute("select count(*) from meta where key = ?", (f"asrchunk:{REC}",)).fetchone()[0] == 0


def test_config_default_applies_when_the_recording_has_no_choice(murmur_home):
    setup(murmur_home)
    (murmur_home / "config.json").write_text(json.dumps({"asr_chunk_max": 4}))
    seen = []
    run.process(REC, convert=fake_convert, run_stage1=fake_stage1, run_stage2=seen_stage2(seen), emit=[].append)
    assert len(seen[0]["chunks"]) > 1


def test_cli_chunk_option_and_delete_cleans_the_meta(murmur_home):
    db = setup(murmur_home)
    run.process(REC, convert=fake_convert, run_stage1=fake_stage1, run_stage2=seen_stage2([]), emit=[].append,
                asr_chunk=4.0)
    run.delete_recording(REC, emit=[].append)
    assert db.execute("select count(*) from meta where key like 'asrchunk:%'").fetchone()[0] == 0


def test_asr_prompt_default_override_and_off(murmur_home):
    assert "英文" in paths.asr_prompt()                           # 默认：中文工作讨论夹杂英文术语的说明
    (murmur_home / "config.json").write_text(json.dumps({"asr_prompt": "这是医学讲座。"}))
    assert paths.asr_prompt() == "这是医学讲座。"
    (murmur_home / "config.json").write_text(json.dumps({"asr_prompt": ""}))
    assert paths.asr_prompt() == ""                              # 空字符串 = 关掉


def test_stage2_passes_the_prompt_to_the_engine(murmur_home, monkeypatch):
    seen = {}

    def fake_run(cmd, out, on_line):
        seen["cmd"] = cmd
        out.write_text('{"chunks": []}')

    monkeypatch.setattr(run, "_run", fake_run)
    monkeypatch.setattr(paths, "snapshot", lambda repo: f"/models/{repo}")
    wav = murmur_home / "a.wav"
    run.run_stage2(wav, murmur_home / "stage1.json", lambda *a: None)
    assert seen["cmd"][-1] == paths.asr_prompt() and len(seen["cmd"]) == 8
    (murmur_home / "config.json").write_text(json.dumps({"asr_prompt": ""}))
    run.run_stage2(wav, murmur_home / "stage1.json", lambda *a: None)
    assert seen["cmd"][-1] == ""
