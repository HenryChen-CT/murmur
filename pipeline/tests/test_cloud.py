import json

import pytest

from murmur import cloud


def w(text, start, end):
    return {"text": text, "start": start, "end": end, "confidence": 0.9, "speaker": None}


def test_words_become_raw_chunks_with_character_spans():
    raw = cloud.to_raw([w("你好，", 1000, 1500), w("我们", 1500, 1800), w("开会。", 1800, 2400)])
    assert len(raw["chunks"]) == 1
    c = raw["chunks"][0]
    assert c["text"] == "你好，我们开会。" and (c["start"], c["end"]) == (1.0, 2.4)
    spans = [(c["text"][i["from"]:i["to"]], i["start"], i["end"]) for i in c["items"]]
    assert spans == [("你好，", 1.0, 1.5), ("我们", 1.5, 1.8), ("开会。", 1.8, 2.4)]


def test_a_long_pause_starts_a_new_chunk():
    raw = cloud.to_raw([w("前面。", 1000, 1500), w("后面。", 4000, 4500)])
    assert [c["text"] for c in raw["chunks"]] == ["前面。", "后面。"]
    assert raw["chunks"][1]["start"] == 4.0


def test_a_chunk_never_runs_longer_than_the_limit():
    words = [w("词", i * 1000, i * 1000 + 900) for i in range(80)]          # 不间断的 80 秒
    chunks = cloud.to_raw(words)["chunks"]
    assert len(chunks) >= 3 and all(c["end"] - c["start"] <= cloud.CHUNK_MAX + 1 for c in chunks)
    assert "".join(c["text"] for c in chunks) == "词" * 80


def test_english_words_get_spaces_around_them_like_the_local_text():
    raw = cloud.to_raw([w("这个", 0, 300), w("pipeline", 300, 900), w("要改", 900, 1200), w("QA", 1200, 1500), w("确认。", 1500, 2000)])
    assert raw["chunks"][0]["text"] == "这个 pipeline 要改 QA 确认。"
    c = raw["chunks"][0]
    assert [c["text"][i["from"]:i["to"]].strip() for i in c["items"]] == ["这个", "pipeline", "要改", "QA", "确认。"]
    assert all(c["text"][i["from"]:i["to"]] == c["text"][i["from"]:i["to"]].strip() for i in c["items"])    # 范围不含空格


def test_adjacent_english_words_are_separated_but_short_fragments_are_joined():
    # 云端有时把一个英文词拆成碎片（it+em、loc+al）：相邻、没有间隔、有一边 ≤ 3 个字母 → 接回去；两个完整的词不接
    raw = cloud.to_raw([w("it", 0, 100), w("em", 100, 200), w("security", 300, 600), w("team", 600, 800), w("loc", 900, 1000), w("al", 1000, 1100)])
    assert raw["chunks"][0]["text"] == "item security team local"
    assert len(raw["chunks"][0]["items"]) == 4


def test_no_words_means_no_chunks():
    assert cloud.to_raw([]) == {"chunks": []}


class FakeHttp:
    def __init__(self, replies):
        self.replies, self.calls = list(replies), []

    def upload(self, path, key):
        self.calls.append(("upload", key))
        return "https://cdn/x"

    def submit(self, audio_url, key):
        self.calls.append(("submit", audio_url))
        return "tid-1"

    def poll(self, tid, key):
        self.calls.append(("poll", tid))
        return self.replies.pop(0)


def test_transcribe_uploads_submits_polls_and_reports_progress():
    http = FakeHttp([{"status": "queued"}, {"status": "processing"},
                     {"status": "completed", "words": [w("你好。", 500, 900)], "speech_model_used": "m"}])
    seen = []
    raw = cloud.transcribe("/a.m4a", lambda stage, *a: seen.append(stage), key="K", http=http, sleep=lambda s: None)
    assert raw["chunks"][0]["text"] == "你好。"
    assert [c[0] for c in http.calls] == ["upload", "submit", "poll", "poll", "poll"] and http.calls[0][1] == "K"
    assert seen[0] == "upload" and "cloud" in seen


def test_transcribe_surfaces_api_errors():
    http = FakeHttp([{"status": "error", "error": "audio too short"}])
    with pytest.raises(cloud.CloudError, match="audio too short"):
        cloud.transcribe("/a.m4a", lambda *a: None, key="K", http=http, sleep=lambda s: None)


def test_transcribe_without_a_key_explains_what_to_do(monkeypatch):
    monkeypatch.setattr(cloud, "keychain_key", lambda: None)
    monkeypatch.delenv("MURMUR_ASSEMBLYAI_KEY", raising=False)
    with pytest.raises(cloud.CloudError, match="没有 AssemblyAI 的 key"):
        cloud.transcribe("/a.m4a", lambda *a: None, http=FakeHttp([]), sleep=lambda s: None)


def test_key_comes_from_the_environment_first(monkeypatch):
    monkeypatch.setenv("MURMUR_ASSEMBLYAI_KEY", "from-env")
    monkeypatch.setattr(cloud, "keychain_key", lambda: "from-keychain")
    assert cloud.api_key() == "from-env"
    monkeypatch.delenv("MURMUR_ASSEMBLYAI_KEY")
    assert cloud.api_key() == "from-keychain"


def test_an_empty_transcript_is_an_empty_result_not_an_error():
    http = FakeHttp([{"status": "completed", "words": []}])
    assert cloud.transcribe("/a.m4a", lambda *a: None, key="K", http=http, sleep=lambda s: None) == {"chunks": []}
