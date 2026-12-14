"""Stage 2 (Qwen venv): transcribe speech chunks and align every character to a time.
Speaker attribution is a separate fast step (attribute.py), so it can be re-tuned without re-running ASR.
Usage: transcribe.py <asr-model> <aligner-model> <wav16k> <stage1.json> [prompt] > raw.json
prompt：给识别模型的上下文提示（空 = 不用）。提示能纠正夹杂英文术语的谐音错字，但对很难听清的段落偶尔会让输出变空，
或把提示词原样当成结果输出（asr_guard.leaked），这两种情况都退回不带提示再识别一次。"""
import gc, json, re, sys, time, unicodedata
from pathlib import Path
import mlx.core as mx
import numpy as np, soundfile as sf
from mlx_audio.stt.utils import load_model

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))      # 引擎在隔离模式下跑，要自己加路径才能用 murmur 包
from murmur.asr_guard import leaked

asr_dir, aligner_dir, wav, stage1_path = sys.argv[1:5]
prompt = sys.argv[5] if len(sys.argv) > 5 else ""
stage1 = json.load(open(stage1_path))
audio, rate = sf.read(wav, dtype="float32")


def is_punct(ch):
    return unicodedata.category(ch)[0] in "PZ"


def attach(text, items):
    """Map aligned items back to character spans of the punctuated ASR text (punctuation follows its item)."""
    spans, pos, low = [], 0, text.lower()
    for it in items:
        k = low.find(it.text.lower(), pos)
        if k < 0:                       # 对不上就放弃这一项，避免把后面的文字整体错位
            spans.append(None)
            continue
        end = k + len(it.text)
        while end < len(text) and is_punct(text[end]):
            end += 1
        spans.append((k, end))
        pos = end
    return spans


REPEAT = re.compile(r"(.{1,8}?)\1{3,}")   # 同一短语连续 4 次以上视为解码循环


def clean(text):
    """Collapse decoding loops such as 嗯。嗯。嗯。… (seen on a 16 s chunk producing 8k characters)."""
    return REPEAT.sub(lambda m: m.group(1) * 2, text).strip()


def piece(cs, ce):
    return np.asarray(audio[int(cs * rate):int(ce * rate)])


# 两个模型分开加载：16 GB 内存的 Mac 上同时加载会严重换页（实测 12 分钟 vs 1 分钟）
chunks, t0, total = [], time.time(), len(stage1["chunks"])
asr = load_model(asr_dir)
for n, (cs, ce) in enumerate(stage1["chunks"], 1):
    seg, budget = piece(cs, ce), int((ce - cs) * 8) + 32
    text = clean(asr.generate(seg, language="zh", max_tokens=budget,
                              **({"system_prompt": prompt} if prompt else {})).text)
    if prompt and (not text or leaked(text, prompt)):      # 带提示识别出空，或把提示词本身当结果输出了：退回不带提示
        text = clean(asr.generate(seg, language="zh", max_tokens=budget).text)
    chunks.append({"start": cs, "end": ce, "text": text, "items": []})
    print(f"[asr] {n}/{total}", file=sys.stderr, flush=True)
del asr
gc.collect()
mx.clear_cache()
aligner = load_model(aligner_dir)
for n, c in enumerate(chunks, 1):
    if c["text"]:
        aligned = aligner.generate(piece(c["start"], c["end"]), text=c["text"], language="Chinese").items
        for it, sp in zip(aligned, attach(c["text"], aligned)):
            if sp:
                c["items"].append({"start": round(c["start"] + it.start_time, 2),
                                   "end": round(c["start"] + it.end_time, 2), "from": sp[0], "to": sp[1]})
    print(f"[align] {n}/{total}", file=sys.stderr, flush=True)
print(f"[asr] done in {time.time() - t0:.0f}s", file=sys.stderr, flush=True)
json.dump({"chunks": chunks}, sys.stdout, ensure_ascii=False)
