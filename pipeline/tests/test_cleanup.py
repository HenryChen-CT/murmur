import json

import pytest

from murmur import cleanup, paths, store

REC = "rec-20261102-134933"


def seed(db, n=6, chars=40):
    store.add_recording(db, REC, "2026-11-02T13:49:33+08:00", "/x.m4a")
    store.set_status(db, REC, "done", duration=9842.4)
    us = []
    for i in range(n):
        label, name = [("S1", "Alex"), ("S8", None), ("?", None)][i % 3]
        us.append({"start": 10.0 * i, "end": 10.0 * i + 5, "at": "t", "speaker": label, "name": name,
                   "text": f"第{i}句" + "字" * chars + "。"})
    store.replace_utterances(db, REC, us)


class FakeLLM:
    def __init__(self):
        self.calls = []

    def __call__(self, system, user):
        self.calls.append((system, user))
        if "术语预扫描" in system:
            return "1. 主题：X 方案\n2. 术语：Catalog, SLA\n3. 错词：无"
        if "纪要" in system:
            return "主题：X 方案的上线计划\n\n## 一句话概括\n\n讨论了 X。\n\n## 待办\n\n无"
        return "**[00:00:00] Alex**：整理后的一段。"


def test_input_lines_carry_time_and_speaker_label_as_transcribed(murmur_home):
    db = store.connect()
    seed(db, n=3, chars=2)
    lines = cleanup.input_lines(db, REC)
    assert lines[0].startswith("[00:00:00 Alex] 第0句")
    assert lines[1].startswith("[00:00:10 未识别 · S8] 第1句")
    assert lines[2].startswith("[00:00:20 未知] 第2句")


def test_chunks_split_on_line_boundaries_within_the_limit():
    lines = [f"[00:00:{i:02d} S1] " + "字" * 100 for i in range(10)]
    chunks = cleanup.chunk(lines, max_chars=350)
    assert [len(c) for c in chunks] == [3, 3, 3, 1]
    assert sum(chunks, []) == lines
    assert cleanup.chunk(["很长的一行" * 200], max_chars=50) == [["很长的一行" * 200]]     # 一行超长也不拆行
    assert cleanup.chunk([], max_chars=50) == []


def test_clean_up_writes_summary_then_cleaned_text_and_reports_progress(murmur_home, monkeypatch):
    monkeypatch.setattr(cleanup, "fetch_memlog_glossary", lambda *a, **k: None)
    db = store.connect()
    seed(db, n=6, chars=100)
    llm, seen = FakeLLM(), []
    f = cleanup.run(REC, llm=llm, emit=seen.append, max_chars=250)
    assert f == paths.home() / "transcripts" / "2026-11-02 13.49.33.整理.md"
    text = f.read_text()
    assert text.startswith("# 11月2日 13:49 的对话（整理稿）\n")
    assert "Claude 整理，可能有误" in text and "2026-11-02 13.49.33.md" in text
    assert text.index("## 一句话概括") < text.index("## 全文") < text.index("整理后的一段")
    assert len(llm.calls) == 5                           # 1 次术语预扫描 + 3 段（每段 2 句）+ 1 次纪要
    assert [x.get("stage") for x in seen] == ["glossary", "tidy", "tidy", "tidy", "summary", "done"]
    assert seen[2] == {"stage": "tidy", "n": 2, "total": 3}
    assert seen[-1]["file"] == str(f)


def test_later_chunks_see_the_tail_of_the_previous_one_for_context(murmur_home, monkeypatch):
    monkeypatch.setattr(cleanup, "fetch_memlog_glossary", lambda *a, **k: None)
    db = store.connect()
    seed(db, n=4, chars=100)
    llm = FakeLLM()
    cleanup.run(REC, llm=llm, emit=[].append, max_chars=250)
    first_tidy = llm.calls[1][1]
    second_tidy = llm.calls[2][1]
    assert "本场词表与纠错参考" in first_tidy and "Catalog" in first_tidy
    assert "前文最后几句" in second_tidy and "第1句" in second_tidy and "不要重复整理" in second_tidy
    assert "前文最后几句" not in first_tidy


def test_memlog_glossary_hints_are_passed_into_glossary_pass_and_noted(murmur_home, monkeypatch):
    monkeypatch.setattr(cleanup, "fetch_memlog_glossary",
                        lambda *a, **k: {"terms": ["GraphQL", "Catalog"], "people": ["Alex"]})
    db = store.connect()
    seed(db, n=2, chars=20)
    llm = FakeLLM()
    f = cleanup.run(REC, llm=llm, emit=[].append)
    assert "GraphQL, Catalog" in llm.calls[0][1]
    assert "Alex" in llm.calls[0][1]
    assert "已参考本机 memlog 术语表" in f.read_text()


def test_memlog_glossary_can_be_disabled_via_config(murmur_home, monkeypatch):
    called = []
    monkeypatch.setattr(cleanup, "find_memlog_bin", lambda *a, **k: called.append(1) or "/bin/memlog")
    assert cleanup.fetch_memlog_glossary("hello", config={"use_memlog_glossary": False}) is None
    assert called == []


def test_failure_is_reported_and_nothing_is_written(murmur_home):
    db = store.connect()
    seed(db)

    def boom(system, user):
        raise cleanup.CleanupError("Claude Code 调用失败：403")
    seen = []
    with pytest.raises(cleanup.CleanupError):
        cleanup.run(REC, llm=boom, emit=seen.append)
    assert seen[-1] == {"error": "Claude Code 调用失败：403"}
    assert not list((paths.home() / "transcripts").glob("*.整理.md"))


def test_recording_without_text_is_refused(murmur_home):
    db = store.connect()
    store.add_recording(db, REC, "2026-11-02T13:49:33+08:00", "/x.m4a")
    with pytest.raises(cleanup.CleanupError, match="没有文字"):
        cleanup.run(REC, llm=FakeLLM(), emit=[].append)


def test_claude_cli_command_turns_off_tools_hooks_and_session_files():
    cmd = cleanup.ClaudeCLI(model="claude-sonnet-5-5", binary="/bin/claude").command("系统提示")
    assert cmd[:2] == ["/bin/claude", "-p"]
    assert cmd[cmd.index("--model") + 1] == "claude-sonnet-5-5"
    assert cmd[cmd.index("--system-prompt") + 1] == "系统提示"
    assert cmd[cmd.index("--tools") + 1] == ""
    for flag in ("--strict-mcp-config", "--no-session-persistence"):
        assert flag in cmd
    assert cmd[cmd.index("--setting-sources") + 1] == "project"


def test_claude_cli_parses_result_and_errors():
    ok = cleanup.ClaudeCLI.parse(json.dumps({"result": "好", "is_error": False}))
    assert ok == "好"
    with pytest.raises(cleanup.CleanupError, match="403"):
        cleanup.ClaudeCLI.parse(json.dumps({"result": "Failed to authenticate. API Error: 403", "is_error": True}))
    with pytest.raises(cleanup.CleanupError):
        cleanup.ClaudeCLI.parse("不是 JSON")


def test_claude_cli_reads_usage_and_cost_from_the_json():
    d = {"result": "好", "is_error": False, "total_cost_usd": 0.0123,
         "usage": {"input_tokens": 100, "cache_creation_input_tokens": 50, "cache_read_input_tokens": 10,
                   "output_tokens": 40}}
    assert cleanup.ClaudeCLI.parse_usage(json.dumps(d)) == {"input": 160, "output": 40, "cost": 0.0123}
    assert cleanup.ClaudeCLI.parse_usage("不是 JSON") == {"input": 0, "output": 0, "cost": 0.0}
    assert cleanup.ClaudeCLI.parse_usage(json.dumps({"result": "好"})) == {"input": 0, "output": 0, "cost": 0.0}


def test_usage_is_written_at_the_end_of_the_clean_up_file_and_reported(murmur_home):
    db = store.connect()
    seed(db, n=3, chars=20)
    llm = FakeLLM()
    llm.model, llm.usage = "claude-sonnet-5-5", {"input": 100_000, "output": 50_000, "cost": 0.71}
    seen = []
    f = cleanup.run(REC, llm=llm, emit=seen.append)
    assert "用量：claude-sonnet-5-5 · 输入 100000 · 输出 50000 tokens · 约 $0.71" in f.read_text()
    assert seen[-1]["usage"] == {"input": 100_000, "output": 50_000, "cost": 0.71}
    plain = FakeLLM()                                    # 没有用量信息的实现：不写这一行
    f2 = cleanup.run(REC, llm=plain, emit=[].append)
    assert "用量：" not in f2.read_text()


def test_model_defaults_to_opus_and_config_can_override(murmur_home, monkeypatch):
    # 默认整理模型
    assert cleanup.DEFAULT_MODEL == "claude-opus-5-5"
    db = store.connect()
    seed(db, n=2, chars=10)
    used = []

    class Fake(FakeLLM):
        def __init__(self, model=None, **kw):
            super().__init__()
            used.append(model)
    monkeypatch.setattr(cleanup, "ClaudeCLI", Fake)
    cleanup.run(REC, emit=[].append)
    (murmur_home / "config.json").write_text(json.dumps({"cleanup_model": "claude-sonnet-5-5"}))
    cleanup.run(REC, emit=[].append)
    assert used == ["claude-opus-5-5", "claude-sonnet-5-5"]


def test_topic_is_taken_from_the_summary_stored_and_shown_once(murmur_home):
    db = store.connect()
    seed(db, n=3, chars=20)
    f = cleanup.run(REC, llm=FakeLLM(), emit=[].append)
    assert store.topic(db, REC) == "X 方案的上线计划"
    text = f.read_text()
    assert text.count("主题：X 方案的上线计划") == 1          # 只在抬头出现一次，不在纪要正文里重复
    assert text.index("主题：") < text.index("## 一句话概括")


@pytest.mark.parametrize("raw,topic,rest", [
    ("主题：上线计划\n\n## 要点", "上线计划", "## 要点"),
    ("主题: 「上线计划」。\n## 要点", "上线计划", "## 要点"),
    ("**主题**：上线计划\n\n## 要点", "上线计划", "## 要点"),
    ("主题：" + "很长" * 20 + "\n## 要点", ("很长" * 20)[:cleanup.TOPIC_MAX], "## 要点"),
    ("## 要点\n没有主题行", None, "## 要点\n没有主题行"),
])
def test_split_topic(raw, topic, rest):
    assert cleanup.split_topic(raw) == (topic, rest)


def test_missing_topic_line_does_not_fail_the_cleanup(murmur_home):
    class NoTopic(FakeLLM):
        def __call__(self, system, user):
            return "## 一句话概括\n\n讨论了 X。" if "纪要" in system else "**[00:00:00] Alex**：整理后的一段。"
    db = store.connect()
    seed(db, n=3, chars=20)
    cleanup.run(REC, llm=NoTopic(), emit=[].append)
    assert store.topic(db, REC) is None


def test_setting_a_topic_bumps_the_recording_so_memlog_re_reads_it(murmur_home):
    db = store.connect()
    seed(db, n=2, chars=5)
    before = db.execute("select updated_at from recordings where id=?", (REC,)).fetchone()[0]
    store.set_topic(db, REC, "上线计划")
    after = db.execute("select updated_at from recordings where id=?", (REC,)).fetchone()[0]
    assert after > before


def deepseek_reply(content="整理好的", finish="stop", status=200):
    body = {"choices": [{"message": {"content": content}, "finish_reason": finish}],
            "usage": {"prompt_tokens": 120, "completion_tokens": 30}}
    return lambda url, headers, data: (status, json.dumps(body) if status == 200 else '{"error": "x"}')


def test_deepseek_sends_system_and_user_and_adds_up_usage():
    sent = []

    def post(url, headers, data):
        sent.append((url, headers, json.loads(data)))
        return deepseek_reply()(url, headers, data)

    llm = cleanup.DeepSeekAPI(model="deepseek-chat", key="sk-1", post=post)
    assert llm("系统", "用户") == "整理好的"
    llm("系统", "用户2")
    url, headers, body = sent[0]
    assert url == "https://api.deepseek.com/chat/completions"
    assert headers["Authorization"] == "Bearer sk-1"
    assert body["model"] == "deepseek-chat" and body["stream"] is False
    assert body["messages"] == [{"role": "system", "content": "系统"}, {"role": "user", "content": "用户"}]
    assert llm.usage == {"input": 240, "output": 60, "cost": 0.0}


def test_deepseek_errors_are_readable():
    with pytest.raises(cleanup.CleanupError, match="余额不足"):
        cleanup.DeepSeekAPI(key="k", post=deepseek_reply(status=402))("s", "u")
    with pytest.raises(cleanup.CleanupError, match="key 不对"):
        cleanup.DeepSeekAPI(key="k", post=deepseek_reply(status=401))("s", "u")
    with pytest.raises(cleanup.CleanupError, match="截断"):
        cleanup.DeepSeekAPI(key="k", post=deepseek_reply(finish="length"))("s", "u")


def test_deepseek_without_a_key_says_where_to_set_it(monkeypatch):
    monkeypatch.delenv("MURMUR_DEEPSEEK_KEY", raising=False)
    monkeypatch.setattr(cleanup, "deepseek_key", lambda: None)
    with pytest.raises(cleanup.CleanupError, match="设置 → 整理稿"):
        cleanup.DeepSeekAPI()


def test_provider_comes_from_config(monkeypatch):
    monkeypatch.setenv("MURMUR_DEEPSEEK_KEY", "sk-env")
    ds = cleanup.make_llm({"cleanup_provider": "deepseek", "deepseek_model": "deepseek-reasoner"})
    assert isinstance(ds, cleanup.DeepSeekAPI) and ds.model == "deepseek-reasoner" and ds.key == "sk-env"
    assert isinstance(cleanup.make_llm({}), cleanup.ClaudeCLI)
    assert isinstance(cleanup.make_llm({"cleanup_provider": "claude"}), cleanup.ClaudeCLI)


def test_cleanup_note_names_the_model_that_did_it(murmur_home):
    db = store.connect()
    seed(db, n=2, chars=5)
    llm = FakeLLM()
    llm.label = "DeepSeek"
    text = cleanup.run(REC, llm=llm, emit=lambda e: None).read_text()
    assert "DeepSeek 整理，可能有误" in text


def test_missing_deepseek_key_is_reported_as_an_error_event(murmur_home, monkeypatch):
    (paths.home() / "config.json").write_text(json.dumps({"cleanup_provider": "deepseek"}))
    monkeypatch.delenv("MURMUR_DEEPSEEK_KEY", raising=False)
    monkeypatch.setattr(cleanup, "deepseek_key", lambda: None)
    seen = []
    with pytest.raises(cleanup.CleanupError):
        cleanup.run(REC, emit=seen.append)
    assert "DeepSeek 的 key" in seen[-1]["error"]
