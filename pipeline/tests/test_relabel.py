from murmur import cleanup, run, store, transcript, voices
from tests.test_cleanup import FakeLLM, REC, seed

START = "2026-11-02T13:49:33+08:00"


def make(db):
    """3 句：S1 Alex、S8 未识别、? 未知；整理稿按当时的名字生成"""
    seed(db, n=3, chars=5)
    cleanup.run(REC, llm=FakeLLM(), emit=[].append)
    f = cleanup.path_for(START)
    f.write_text(
        "# 标题（整理稿）\n\n主题：X\n\n## 全文\n\n"
        "**[00:00:00] Alex**：第一句。\n\n"
        "**[00:00:10] 未识别 · S8**：第二句。\n\n"
        "**[00:00:20] 未知**：第三句。\n\n"
        "**[00:00:30] 未识别 · S8**：这一句已经不在库里了。\n")
    return f


def test_names_given_later_replace_the_unrecognised_headers(murmur_home):
    db = store.connect()
    f = make(db)
    db.execute("update utterances set name = 'Sam' where speaker_label = 'S8'")
    db.commit()
    assert cleanup.relabel(db, REC) == 1
    text = f.read_text()
    assert "**[00:00:10] Sam**：第二句。" in text
    assert "**[00:00:00] Alex**：第一句。" in text                       # 本来就有名字的不动
    assert "**[00:00:20] 未知**：第三句。" in text                        # 「未知」是逐句按声音猜的，整段合并过，不动
    assert "**[00:00:30] 未识别 · S8**：这一句已经不在库里了。" in text     # 对不上库里的句子：宁可不改


def test_nothing_to_change_does_not_rewrite_the_file(murmur_home):
    db = store.connect()
    f = make(db)
    mtime = f.stat().st_mtime_ns
    assert cleanup.relabel(db, REC) == 0
    assert f.stat().st_mtime_ns == mtime


def test_no_cleanup_file_is_fine(murmur_home):
    db = store.connect()
    seed(db, n=2, chars=5)
    assert cleanup.relabel(db, REC) == 0


def test_summary_prose_and_body_text_are_never_touched(murmur_home):
    db = store.connect()
    f = make(db)
    f.write_text(f.read_text() + "\n**[00:00:10] 未识别 · S8**：正文里提到 **[00:00:10] 未识别 · S8**：不该被改。\n")
    db.execute("update utterances set name = 'Sam' where speaker_label = 'S8'")
    db.commit()
    cleanup.relabel(db, REC)
    assert "正文里提到 **[00:00:10] 未识别 · S8**：不该被改。" in f.read_text()        # 只改每行开头的标题


def test_naming_a_speaker_updates_the_cleanup_without_calling_claude(murmur_home):
    # enroll → reattribute → 整理稿跟着换名字（不重新跑 Claude）
    from tests.test_run import REC as RREC, process, setup
    db = setup(murmur_home)
    process([])
    started = "2026-10-30T10:00:00+08:00"
    f = cleanup.path_for(started)
    f.write_text("## 全文\n\n**[00:00:06] 未识别 · S2**：在的。\n")
    voices.enroll(db, "Sam", [[0.0, 1.0]], RREC, "S2")
    voices.confirm(db, RREC, "S2", "Sam")
    run.reattribute([RREC], emit=[].append)
    assert "**[00:00:06] Sam**：在的。" in f.read_text()


def test_cli_relabel_command_reports_the_count(murmur_home, capsys):
    db = store.connect()
    make(db)
    db.execute("update utterances set name = 'Sam' where speaker_label = 'S8'")
    db.commit()
    assert run.main(["relabel-cleanup", REC]) == 0
    assert '"relabeled": 1' in capsys.readouterr().out
