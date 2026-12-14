import pytest

from murmur import cleanup, paths, run, store, transcript
from tests.test_run import REC, process, setup

UID = f"{REC}:1000"           # 第一句「你好。」从 1.0 秒开始


def prepared(murmur_home):
    db = setup(murmur_home)
    process([])
    return db


def text_of(db, uid=UID):
    return db.execute("select text from utterances where id = ?", (uid,)).fetchone()[0]


def test_edit_changes_the_row_the_transcript_and_bumps_updated_at(murmur_home):
    db = prepared(murmur_home)
    before = db.execute("select updated_at from utterances where id = ?", (UID,)).fetchone()[0]
    emitted = []
    run.edit_utterance(UID, "你好，世界。", emit=emitted.append)
    assert text_of(db) == "你好，世界。"
    assert db.execute("select updated_at from utterances where id = ?", (UID,)).fetchone()[0] > before
    md = (murmur_home / "transcripts" / "2026-10-30 10.00.00.md").read_text()
    assert "你好，世界。" in md and "你好。" not in md.replace("你好，世界。", "")
    assert emitted[-1] == {"stage": "done", "edited": UID}
    # 别的句子不动
    assert text_of(db, f"{REC}:6000") == "在的。"


def test_edits_survive_reattribution_and_a_title_change(murmur_home):
    db = prepared(murmur_home)
    run.edit_utterance(UID, "你好，世界。", emit=[].append)
    run.reattribute([REC], emit=[].append)                       # 起名 / 改标题 / 小声过滤都会触发
    assert text_of(db) == "你好，世界。"
    run.reattribute(None, emit=[].append)
    assert text_of(db) == "你好，世界。"


def test_unchanged_text_after_reattribution_keeps_updated_at(murmur_home):
    db = prepared(murmur_home)
    run.edit_utterance(UID, "你好，世界。", emit=[].append)
    t = db.execute("select updated_at from utterances where id = ?", (UID,)).fetchone()[0]
    run.reattribute([REC], emit=[].append)
    assert db.execute("select updated_at from utterances where id = ?", (UID,)).fetchone()[0] == t   # 没变就不重复交给 memlog


def test_revert_restores_the_recognised_text(murmur_home):
    db = prepared(murmur_home)
    run.edit_utterance(UID, "你好，世界。", emit=[].append)
    emitted = []
    run.revert_utterance(UID, emit=emitted.append)
    assert text_of(db) == "你好。"
    assert store.edits(db, REC) == {}
    assert emitted[-1] == {"stage": "done", "reverted": UID}
    run.reattribute([REC], emit=[].append)
    assert text_of(db) == "你好。"                               # 不会又被改回去


def test_edit_validation(murmur_home):
    prepared(murmur_home)
    with pytest.raises(ValueError, match="没有这一句"):
        run.edit_utterance(f"{REC}:999999", "x", emit=[].append)
    with pytest.raises(ValueError, match="不能为空"):
        run.edit_utterance(UID, "   ", emit=[].append)


def test_newlines_become_spaces_and_edges_are_trimmed(murmur_home):
    db = prepared(murmur_home)
    run.edit_utterance(UID, "  第一行\n第二行 ", emit=[].append)
    assert text_of(db) == "第一行 第二行"


def test_editing_back_to_the_original_text_is_not_an_edit(murmur_home):
    db = prepared(murmur_home)
    run.edit_utterance(UID, "改过", emit=[].append)
    run.edit_utterance(UID, "你好。", emit=[].append)
    assert store.edits(db, REC) == {}                            # 和识别原文一样：不算编辑，界面不显示「已编辑」


def test_cleanup_sends_the_edited_text(murmur_home):
    db = prepared(murmur_home)
    run.edit_utterance(UID, "你好，世界。", emit=[].append)
    assert "你好，世界。" in cleanup.input_lines(db, REC)[0]


def test_deleting_the_recording_removes_its_edits(murmur_home):
    db = prepared(murmur_home)
    run.edit_utterance(UID, "你好，世界。", emit=[].append)
    run.delete_recording(REC, emit=[].append)
    assert db.execute("select count(*) from meta where key like 'edit:%'").fetchone()[0] == 0


def test_cli_accepts_text_that_looks_like_an_option(murmur_home, capsys):
    db = prepared(murmur_home)
    assert run.main(["edit", UID, "--", "-负号开头 --verbose"]) == 0
    assert text_of(db) == "-负号开头 --verbose"
    assert run.main(["revert-edit", UID]) == 0
    assert text_of(db) == "你好。"
