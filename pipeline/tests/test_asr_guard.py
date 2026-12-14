from murmur import paths
from murmur.asr_guard import leaked

PROMPT = paths.DEFAULTS["asr_prompt"]


def test_the_whole_prompt_echoed_back_is_a_leak():
    # 11-05 实测：一段 21 秒听不清的录音，模型把提示词原样当成了识别结果
    assert leaked("这是一段中文工作讨论，夹杂英文技术词，比如 bug、PRD、schedule、database、version、API、Python、ticket、release。", PROMPT)


def test_part_of_the_prompt_is_a_leak_too():
    assert leaked("好的。英文词请直接写英文。", PROMPT)
    assert leaked("夹杂英文技术词，比如", PROMPT)


def test_spaces_do_not_hide_a_leak():
    assert leaked("这是一段 中文 工作讨论， 夹杂 英文技术词", PROMPT)


def test_normal_text_with_a_few_of_the_same_words_is_not_a_leak():
    assert not leaked("这个 PRD 的 coding 我们计划下周做，database 和 version 都要改，还有 ticket。", PROMPT)
    assert not leaked("那其他有好几个 query，再其次就是一些线上的 ticket，然后还有 release 的事。", PROMPT)
    assert not leaked("我觉得现在店里面你要搞那种大咖，比较好。", PROMPT)


def test_empty_prompt_or_empty_text_never_leaks():
    assert not leaked("任何文字", "")
    assert not leaked("", PROMPT)
    assert not leaked("   ", PROMPT)


def test_a_custom_prompt_is_checked_against_itself():
    assert leaked("这是医学讲座，请注意专业名词。", "这是医学讲座，请注意专业名词。")
    assert not leaked("这是一段普通的话。", "这是医学讲座，请注意专业名词。")
