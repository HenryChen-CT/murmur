"""「整理稿」：用大模型（Claude 或 DeepSeek）把一条录音的转写稿整理通顺，并写要点 / 结论 / 待办。

只在用户点「用 Claude 整理」时才跑，从不自动发：Murmur 的内容默认只留在本机。调用方式和 memlog 一样，走
`claude -p`（Claude Code 登录的账号），关掉工具、MCP、hooks 和会话记录。
长录音分段整理（每段 CHUNK_CHARS 字以内，带上前一段最后几句做衔接），再根据整理后的全文写纪要。
DeepSeek 走它的 HTTP 接口（OpenAI 兼容），key 在钥匙串（服务名 Murmur-DeepSeek）或环境变量 MURMUR_DEEPSEEK_KEY；
用哪个由 config.json 的 cleanup_provider 决定（claude / deepseek，默认 claude）。
整理稿不改库：说话人来自声纹，Claude 只负责把话说通顺；逐句原文仍是库里的那份（memlog 读的也是它）。"""
import json
import os
import re
import shutil
import subprocess
import tempfile
import urllib.error
import urllib.request
from datetime import datetime

from murmur import paths, transcript
from murmur.run import emit_json

CHUNK_CHARS = 5000
CONTEXT_LINES = 2
TOPIC_MAX = 20
DEFAULT_MODEL = "claude-opus-5-5"          # config.json "cleanup_model" 可改
DEEPSEEK_MODEL = "deepseek-chat"            # config.json "deepseek_model" 可改
DEEPSEEK_API = "https://api.deepseek.com/chat/completions"
DEEPSEEK_KEYCHAIN = "Murmur-DeepSeek"

TIDY_SYSTEM = """你在整理一份中文对话的语音转写稿。输入是按时间排列的转写行，格式「[时:分:秒 说话人] 文字」。
说话人标签来自声纹，可能不准；「未知」「未识别 · S8」表示没认出是谁。

把它整理成通顺的文字：
- 保留原意和原有的信息：不增不减，不总结，不评论，不回答里面的问题；
- 去掉「嗯」「呃」「就是」这类语气词和口吃式的重复，把被停顿切碎的句子接起来；
- 根据上下文改正明显的识别错误（同音字、英文产品名、专有名词）；拿不准的词保持原样，后面加（?）；
- 说话人标签照抄输入，不要自己判断谁在说话，也不要把标签不同的行合并；
- 同一个标签连续的话合成一段，每段以「**[时:分:秒] 说话人**：」开头，时间用这一段第一行的；
- 只输出整理后的正文，不要前言、解释或标题。"""

SUMMARY_SYSTEM = """你在读一份中文对话 / 会议的整理稿，写一份给没参加的人看的纪要。只根据稿子里有的内容，不编造；
稿子没说清的写「稿中没说清」。输出 Markdown。

第一行写「主题：」加一个不超过 15 个字的短标题，概括这段对话主要在谈什么（名词短语，不加标点和引号），然后空一行。
接着只包含这几节：

## 一句话概括

## 要点
（5～10 条，每条一句）

## 决定 / 结论
（没有就写「无」）

## 待办
（谁、做什么；稿里没说谁就写「未指定」；没有就写「无」）"""


TOPIC_LINE = re.compile(r"^\s*\**主题\**\s*[:：]\s*\**(.*?)\**\s*$")


def split_topic(summary: str) -> tuple[str | None, str]:
    """纪要第一行「主题：…」拆出来（侧栏显示用），返回 (主题或 None, 剩下的纪要)。"""
    first, _, rest = summary.partition("\n")
    m = TOPIC_LINE.match(first)
    if not m:
        return None, summary
    topic = m.group(1).strip("「」“”\"'。.，,；; \t")[:TOPIC_MAX]
    return (topic or None), rest.lstrip("\n")


class CleanupError(Exception):
    pass


class ClaudeCLI:
    """`claude -p`，写法和 memlog/llm.py 的 ClaudeCodeLLM 一致。"""
    label = "Claude"

    def __init__(self, model: str = DEFAULT_MODEL, binary: str | None = None, timeout: float = 900):
        self.model, self.timeout = model, timeout
        self.binary = binary or shutil.which("claude") or os.path.expanduser("~/.local/bin/claude")

    usage = None

    @staticmethod
    def parse_usage(stdout: str) -> dict:
        """输入 / 输出 token 和费用（claude -p 的 JSON 里有就取，没有记 0）。"""
        try:
            d = json.loads(stdout)
        except json.JSONDecodeError:
            return {"input": 0, "output": 0, "cost": 0.0}
        u = d.get("usage") or {}
        return {"input": sum(u.get(k) or 0 for k in ("input_tokens", "cache_creation_input_tokens",
                                                       "cache_read_input_tokens")),
                "output": u.get("output_tokens") or 0, "cost": float(d.get("total_cost_usd") or 0.0)}

    def command(self, system: str) -> list[str]:
        return [self.binary, "-p", "--model", self.model, "--system-prompt", system, "--tools", "",
                "--setting-sources", "project", "--strict-mcp-config", "--no-session-persistence",
                "--output-format", "json"]

    @staticmethod
    def parse(stdout: str) -> str:
        try:
            d = json.loads(stdout)
        except json.JSONDecodeError as e:
            raise CleanupError(f"Claude Code 返回的不是 JSON：{stdout[:120]!r}") from e
        result = str(d.get("result") or "")
        if d.get("is_error"):
            raise CleanupError(f"Claude Code 调用失败：{result[:200]}")
        return result

    def __call__(self, system: str, user: str) -> str:
        env = {**os.environ, "CLAUDE_CODE_MAX_OUTPUT_TOKENS": "16000"}
        for k in ("CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_BEDROCK"):
            env.pop(k, None)
        try:
            out = subprocess.run(self.command(system), input=user, capture_output=True, text=True, env=env,
                                 timeout=self.timeout, cwd=tempfile.gettempdir())
        except (OSError, subprocess.TimeoutExpired) as e:
            raise CleanupError(f"Claude Code 调用失败：{type(e).__name__}: {str(e)[:200]}") from e
        result = self.parse(out.stdout)
        got = self.parse_usage(out.stdout)
        self.usage = {k: (self.usage or {}).get(k, 0) + v for k, v in got.items()}
        return result


def deepseek_key():
    key = os.environ.get("MURMUR_DEEPSEEK_KEY")
    if key:
        return key
    try:
        r = subprocess.run(["/usr/bin/security", "find-generic-password", "-s", DEEPSEEK_KEYCHAIN, "-w"],
                           capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        return None
    key = r.stdout.strip()
    return key if r.returncode == 0 and key else None


class DeepSeekAPI:
    """DeepSeek 的 chat/completions（OpenAI 兼容格式）。post 可换（测试用），签名 post(url, headers, body) -> (status, 文本)。"""
    label = "DeepSeek"
    usage = None

    def __init__(self, model: str = DEEPSEEK_MODEL, key: str | None = None, timeout: float = 600, post=None):
        self.model, self.timeout = model, timeout
        self.key = key or deepseek_key()
        if not self.key:
            raise CleanupError("还没有 DeepSeek 的 key：请在「设置 → 整理稿」里填写")
        self.post = post or self._post

    def _post(self, url, headers, body):
        req = urllib.request.Request(url, data=body, headers=headers, method="POST")
        try:
            with urllib.request.urlopen(req, timeout=self.timeout) as r:
                return r.status, r.read().decode()
        except urllib.error.HTTPError as e:
            return e.code, e.read().decode(errors="replace")

    ERRORS = {401: "key 不对或已失效", 402: "账户余额不足", 429: "请求太频繁，稍后再试"}

    def __call__(self, system: str, user: str) -> str:
        body = json.dumps({"model": self.model, "stream": False, "max_tokens": 8192, "temperature": 0.3,
                           "messages": [{"role": "system", "content": system}, {"role": "user", "content": user}]})
        headers = {"Authorization": f"Bearer {self.key}", "Content-Type": "application/json"}
        try:
            status, text = self.post(DEEPSEEK_API, headers, body.encode())
        except (OSError, TimeoutError) as e:
            raise CleanupError(f"DeepSeek 调用失败：{type(e).__name__}: {str(e)[:200]}") from e
        if status != 200:
            reason = self.ERRORS.get(status) or text[:200]
            raise CleanupError(f"DeepSeek 调用失败（{status}）：{reason}")
        try:
            d = json.loads(text)
            choice = d["choices"][0]
            result = choice["message"]["content"] or ""
        except (json.JSONDecodeError, KeyError, IndexError, TypeError) as e:
            raise CleanupError(f"DeepSeek 返回的格式不对：{text[:120]!r}") from e
        if choice.get("finish_reason") == "length":
            raise CleanupError("DeepSeek 输出超长被截断，这一段没整理完")
        u = d.get("usage") or {}
        got = {"input": u.get("prompt_tokens") or 0, "output": u.get("completion_tokens") or 0, "cost": 0.0}
        self.usage = {k: (self.usage or {}).get(k, 0) + v for k, v in got.items()}
        return result


def make_llm(config: dict | None = None):
    """按 config.json 的 cleanup_provider 选模型"""
    c = config if config is not None else paths.config()
    if c.get("cleanup_provider") == "deepseek":
        return DeepSeekAPI(model=c.get("deepseek_model") or DEEPSEEK_MODEL)
    return ClaudeCLI(model=c.get("cleanup_model") or DEFAULT_MODEL, binary=c.get("claude_binary"))


def input_lines(db, rec_id: str) -> list[str]:
    rows = db.execute("select start, speaker_label, name, text from utterances where recording_id = ? order by start",
                      (rec_id,)).fetchall()
    return [f"[{transcript._clock(r['start'])} {transcript.speaker_name(r['name'], r['speaker_label'])}] {r['text']}"
            for r in rows]


def chunk(lines: list[str], max_chars: int = CHUNK_CHARS) -> list[list[str]]:
    """按行分段，每段不超过 max_chars；一行超长也不拆开。"""
    chunks, cur, size = [], [], 0
    for line in lines:
        if cur and size + len(line) > max_chars:
            chunks.append(cur)
            cur, size = [], 0
        cur.append(line)
        size += len(line)
    return chunks + ([cur] if cur else [])


# 整理稿里每段的标题：**[时:分:秒] 说话人**：（只认行首）
HEADER = re.compile(r"^(\*\*\[(\d+:\d{2}:\d{2})\] )(未识别 · (S\d+))(\*\*：)", re.M)


def relabel(db, rec_id: str) -> int:
    """整理稿生成之后才给说话人起了名：把标题里的「未识别 · Sx」换成现在的名字，不用重新跑 Claude。
    靠「时间 + 旧标签」对回库里的那一句。「未知」是逐句按声音猜的、整段合并过，不动；对不上的（重新转写过）也不动。
    返回改了几处。"""
    rec = db.execute("select started_at from recordings where id = ?", (rec_id,)).fetchone()
    if rec is None:
        return 0
    f = path_for(rec["started_at"])
    if not f.exists():
        return 0
    names: dict = {}
    for r in db.execute("select start, speaker_label, name from utterances where recording_id = ? order by start",
                        (rec_id,)):
        names.setdefault((transcript._clock(r["start"]), r["speaker_label"]), r["name"])
    changed = 0

    def sub(m):
        nonlocal changed
        name = names.get((m.group(2), m.group(4)))
        if not name:
            return m.group(0)
        changed += 1
        return m.group(1) + name + m.group(5)

    text = f.read_text()
    new = HEADER.sub(sub, text)
    if changed:
        f.write_text(new)
    return changed


def path_for(started_at: str):
    return transcript.path_for(started_at).with_suffix(".整理.md")


def run(rec_id: str, llm=None, emit=emit_json, max_chars: int = CHUNK_CHARS):
    from murmur import store
    try:
        llm = llm or make_llm()
        db = _connect()
        rec = db.execute("select * from recordings where id = ?", (rec_id,)).fetchone()
        if rec is None:
            raise CleanupError(f"没有这条录音：{rec_id}")
        lines = input_lines(db, rec_id)
        if not lines:
            raise CleanupError("这条录音没有文字，不用整理")
        chunks = chunk(lines, max_chars)
        tidy = []
        for n, part in enumerate(chunks, 1):
            emit({"stage": "tidy", "n": n, "total": len(chunks)})
            user = "\n".join(part)
            if n > 1:
                user = ("前文最后几句（只供衔接上下文，不要重复整理）：\n" + "\n".join(chunks[n - 2][-CONTEXT_LINES:])
                        + "\n\n---\n要整理的部分：\n" + user)
            tidy.append(llm(TIDY_SYSTEM, user).strip())
        emit({"stage": "summary"})
        topic, summary = split_topic(llm(SUMMARY_SYSTEM, "\n\n".join(tidy)).strip())
        if topic:
            store.set_topic(db, rec_id, topic)
        start = datetime.fromisoformat(rec["started_at"])
        title = rec["title"] or f"{start.month}月{start.day}日 {start:%H:%M} 的对话"
        seq = store.seq_of(db, rec_id)
        meta = " · ".join(x for x in ((f"#{seq}" if seq else ""), f"{start:%Y-%m-%d %H:%M}",
                                      transcript._duration(rec["duration"])) if x)
        original = transcript.path_for(rec["started_at"]).name
        body = "\n".join([f"# {title}（整理稿）", "", meta, *([f"主题：{topic}"] if topic else []), "",
                          f"> {getattr(llm, 'label', 'Claude')} 整理，可能有误；逐句原文见《{original}》。说话人来自声纹，「未知」表示没认出是谁。",
                          "", summary, "", "## 全文", "", "\n\n".join(tidy), ""])
        usage = getattr(llm, "usage", None)
        if usage and (usage.get("input") or usage.get("output")):
            cost = f" · 约 ${usage['cost']:.2f}" if usage.get("cost") else ""
            body += f"\n---\n用量：{getattr(llm, 'model', '')} · 输入 {usage['input']} · 输出 {usage['output']} tokens{cost}\n"
        f = path_for(rec["started_at"])
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(body)
        store.set_crev(db, rec_id)          # 记下整理稿对应哪一版文字；之后重新识别 / 手动编辑就会标成「过期」
        emit({"stage": "done", "file": str(f), **({"usage": usage} if usage else {})})
        return f
    except Exception as e:
        emit({"error": str(e) or type(e).__name__})
        raise


def _connect():
    from murmur import store
    return store.connect()
