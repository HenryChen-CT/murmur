"""云端识别（AssemblyAI，2026-11-06，用户要求可切换）。只替换「语音转文字」这一步：
说话人分离、声纹起名、小声过滤、手动编辑、整理、搜索、memlog 都还是本地那一套，所以把云端返回的词和时间戳
转成本地引擎同样的中间格式（raw.json：chunks → text + items[start, end, from, to]）。

音频会上传到 AssemblyAI 的服务器；key 在 macOS 钥匙串（服务名 Murmur-AssemblyAI）或环境变量 MURMUR_ASSEMBLYAI_KEY。
实测（11-06）：中文有毫秒级词时间戳，标点跟在词后面；英文词偶尔被拆成碎片（it+em、loc+al）且碎片间没有时间间隔，
所以只把「有一边 ≤ 3 个字母」的相邻碎片接回去（完整的两个词如 security team 不接）。"""
import json
import os
import re
import subprocess
import time
import urllib.error
import urllib.request

API = "https://api.assemblyai.com/v2"
KEYCHAIN_SERVICE = "Murmur-AssemblyAI"
CHUNK_GAP = 1.0        # 词与词间隔超过这么多秒就另起一段
CHUNK_MAX = 30.0       # 一段最长（秒）
JOIN_GAP = 0.05        # 英文碎片接回去的最大间隔（秒）
FRAGMENT_MAX = 3       # 相邻两个英文 token，较短的那个 ≤ 这么多字母才当碎片


class CloudError(Exception):
    pass


def keychain_key():
    try:
        r = subprocess.run(["/usr/bin/security", "find-generic-password", "-s", KEYCHAIN_SERVICE, "-w"],
                           capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        return None
    key = r.stdout.strip()
    return key if r.returncode == 0 and key else None


def api_key():
    return os.environ.get("MURMUR_ASSEMBLYAI_KEY") or keychain_key()


def _ascii_alnum(ch: str) -> bool:
    return ch.isascii() and ch.isalnum()


def _letters_only(t: str) -> bool:
    return bool(t) and t.isascii() and t.isalpha()


def to_raw(words: list[dict]) -> dict:
    """AssemblyAI 的 words（text 含标点；start / end 毫秒）→ {"chunks": [{start, end, text, items}]}（秒）"""
    chunks, cur = [], None
    prev_word = None
    for wd in words:
        text = wd["text"]
        if not text:
            continue
        s, e = wd["start"] / 1000.0, wd["end"] / 1000.0
        new_chunk = cur is None or s - cur["end"] > CHUNK_GAP or s - cur["start"] >= CHUNK_MAX
        if new_chunk:
            cur = {"start": round(s, 2), "end": round(e, 2), "text": "", "items": []}
            chunks.append(cur)
            prev_word = None
        item = cur["items"][-1] if cur["items"] else None
        if (item is not None and prev_word is not None and _letters_only(prev_word) and _letters_only(text)
                and s - cur["end"] <= JOIN_GAP and min(len(prev_word), len(text)) <= FRAGMENT_MAX):
            cur["text"] += text                                   # 英文碎片接回去
            item["to"] = len(cur["text"])
            item["end"] = round(e, 2)
            prev_word = prev_word + text
        else:
            last = cur["text"][-1:]
            first = text[0]
            if last and ((_ascii_alnum(last) and (_ascii_alnum(first) or not first.isascii()))
                         or (not last.isascii() and last.isalnum() and _ascii_alnum(first))):
                cur["text"] += " "                                # 英文词和中文 / 另一个英文词之间留一个空格（和本地文字一致）
            start = len(cur["text"])
            cur["text"] += text
            cur["items"].append({"start": round(s, 2), "end": round(e, 2), "from": start, "to": len(cur["text"])})
            prev_word = text
        cur["end"] = round(e, 2)
    return {"chunks": chunks}


class Http:
    """AssemblyAI REST（只用标准库）。key 只放在请求头里，不写日志。"""

    def _call(self, method, path, key, data=None, raw=None, timeout=600):
        body = raw if raw is not None else (json.dumps(data).encode() if data is not None else None)
        headers = {"authorization": key}
        if body is not None:
            headers["content-type"] = "application/octet-stream" if raw is not None else "application/json"
        req = urllib.request.Request(API + path, data=body, method=method, headers=headers)
        try:
            with urllib.request.urlopen(req, timeout=timeout) as r:
                return json.loads(r.read())
        except urllib.error.HTTPError as e:
            detail = e.read().decode("utf-8", "replace")[:300]
            if e.code in (401, 403):
                raise CloudError("AssemblyAI 拒绝了 key（401/403），请在设置里检查 key") from None
            raise CloudError(f"AssemblyAI 返回 {e.code}：{detail}") from None
        except (urllib.error.URLError, TimeoutError, OSError) as e:
            raise CloudError(f"连不上 AssemblyAI：{getattr(e, 'reason', e)}") from None

    def upload(self, path, key):
        with open(path, "rb") as f:
            return self._call("POST", "/upload", key, raw=f.read())["upload_url"]

    def submit(self, audio_url, key):
        return self._call("POST", "/transcript", key, data={
            "audio_url": audio_url, "language_code": "zh", "punctuate": True, "format_text": True,
            "speech_models": ["universal-2"]})["id"]

    def poll(self, tid, key):
        return self._call("GET", f"/transcript/{tid}", key)


def transcribe(audio_path, on_progress, key=None, http=None, sleep=time.sleep, poll_interval=3.0,
               max_wait=3 * 3600) -> dict:
    key = key or api_key()
    if not key:
        raise CloudError("没有 AssemblyAI 的 key：在 Murmur 设置里填写，或改用本地识别")
    http = http or Http()
    on_progress("upload")
    url = http.upload(audio_path, key)
    tid = http.submit(url, key)
    on_progress("cloud")
    waited = 0.0
    while True:
        t = http.poll(tid, key)
        status = t.get("status")
        if status == "completed":
            return to_raw(t.get("words") or [])
        if status == "error":
            raise CloudError(f"云端转写失败：{t.get('error') or '未知错误'}")
        if waited >= max_wait:
            raise CloudError("云端转写超时")
        sleep(poll_interval)
        waited += poll_interval
