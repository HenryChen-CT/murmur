"""识别结果检查（2026-11-05）：给识别模型加了上下文提示后，遇到听不清的段落，模型有时会把提示词本身当成识别结果输出
（实测：一段 21 秒的录音整段被提示词顶替）。结果里只要连续出现提示词里的一长串字，就算泄漏。"""
from difflib import SequenceMatcher

MIN_RUN = 10       # 连续重合这么多个字（忽略空格）就算泄漏；正常说话里的「database」「PRD」这类词只有几个字，不会这么长


def leaked(text: str, prompt: str, min_run: int = MIN_RUN) -> bool:
    t, p = "".join(text.split()), "".join(prompt.split())
    if not t or not p:
        return False
    return SequenceMatcher(None, p, t, autojunk=False).find_longest_match(0, len(p), 0, len(t)).size >= min_run
