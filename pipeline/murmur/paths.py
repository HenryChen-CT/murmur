"""Murmur 独立运行环境。"""
import json
import os
from pathlib import Path

ROOT = Path(os.environ.get("MURMUR_HOME") or Path.home() / "Library/Application Support/Murmur")
DEFAULTS = {
    "audio_python": str(ROOT / "runtime/audio/venv/bin/python"),
    "qwen_python": str(ROOT / "engines/qwen3-asr/.venv/bin/python"),
    "models_dir": str(ROOT / "models/audio"),
    "hf_hub": str(ROOT / "engines/qwen3-asr/hf/hub"),
    "asr_repo": "mlx-community/Qwen3-ASR-1.7B-8bit",
    "aligner_repo": "mlx-community/Qwen3-ForcedAligner-0.6B-8bit",
    "me": "我",
    "asr_engine": "local",      # 识别用本地还是云端（assemblyai）；每条录音可以单独选，记在 meta engine:<录音>
    # 给识别模型的上下文提示（2026-11-05）：工作讨论里夹杂英文术语，不给提示时「bug 一个」会被写成「亏一个块」。
    # 不放人名（热词里放人名会被凭空插进文字）。空字符串 = 关掉。
    "asr_prompt": "这是一段中文工作讨论，夹杂英文技术词，比如 bug、PRD、schedule、database、version、API、Python、"
                  "ticket、release。英文词请直接写英文。",
    "intensity": "balanced",    # 转写强度 fast / balanced / quiet，App 启动转写时读
    "quiet_db": 25,             # 小声过滤：比响亮说话低这么多 dB 的句子丢掉；null = 不过滤
}


# 语音检测灵敏度 = Silero VAD 阈值，越小越灵敏（远处、小声的说话也算）。转写前已经把音量自动放到标准水平
# （murmur/gain.py），所以所有设备共用一个默认值 0.25；config.json "vad_threshold": {设备 id: 值} 可以按设备覆盖。
# 依据（11-02 会议片段放大 20 dB 后）：0.4 → 3160 字，0.25 → 3690 字，0.15 → 3845 字，再低收益很小、碎句变多。
VAD_FALLBACK = 0.25
VAD_DEVICE_DEFAULTS: dict[str, float] = {}


def vad_threshold(device_id) -> float:
    custom = config().get("vad_threshold") or {}
    if device_id in custom:
        return float(custom[device_id])
    return VAD_DEVICE_DEFAULTS.get(device_id, VAD_FALLBACK)


def asr_prompt() -> str:
    return str(config().get("asr_prompt") or "")


def home() -> Path:
    return Path(os.environ.get("MURMUR_HOME") or Path.home() / "Library/Application Support/Murmur")


def config() -> dict:
    f = home() / "config.json"
    return {**DEFAULTS, **(json.loads(f.read_text()) if f.exists() else {})}


def snapshot(repo: str) -> str:
    d = Path(config()["hf_hub"]) / ("models--" + repo.replace("/", "--")) / "snapshots"
    return str(next(iter(sorted(d.iterdir()))))


def ffmpeg() -> str:
    cfg = config()
    if cfg.get("ffmpeg"):
        return cfg["ffmpeg"]
    return "ffmpeg"


def db_path() -> Path:
    return home() / "murmur.sqlite"


def work_dir(recording_id: str) -> Path:
    return home() / "work" / recording_id


def engines_dir() -> Path:
    return Path(__file__).resolve().parent.parent / "engines"
