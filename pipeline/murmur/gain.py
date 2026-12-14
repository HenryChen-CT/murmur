"""自动放大：录音音量太小（系统输入音量低、离麦克风远）时，转写前先把音量放到标准水平（2026-11-03）。

11-02 的会议里说话声中位数 -49 dB，只比底噪高 2 dB；同一段放大 20 dB 后，同样的 VAD 阈值能检出的说话从
42 秒变成 673 秒。Silero VAD 对音量很敏感，所以与其为每个设备手调阈值，不如先把音量拉到标准。
只做固定增益（不降噪、不压缩动态），加限幅器防止近处大声说话被削波。录音文件本身不改，只改分析用的 wav。"""
import subprocess
import wave
from pathlib import Path

import numpy as np

TARGET_DB = -25.0        # 目标：100 ms 平均功率的 90 分位（手表录音是 -23 左右，会议是 -45）
MAX_GAIN_DB = 24.0
MIN_APPLY_DB = 1.0       # 差不到 1 dB 不值得动
STEP = 0.1


def envelope_db(samples: np.ndarray, rate: int, step: float = STEP) -> np.ndarray:
    n = max(1, int(rate * step))
    frames = samples[:len(samples) // n * n].reshape(-1, n)
    return 10 * np.log10(np.mean(frames ** 2, axis=1) + 1e-12) if len(frames) else np.array([])


def plan_gain(env_db) -> float:
    """要放大多少 dB：把 90 分位拉到 TARGET_DB；只放大不压低，封顶 MAX_GAIN_DB。"""
    env = np.asarray(env_db, dtype=float)
    if env.size == 0:
        return 0.0
    g = min(MAX_GAIN_DB, TARGET_DB - float(np.percentile(env, 90)))
    return g if g >= MIN_APPLY_DB else 0.0


def measure(wav_path) -> float:
    """读 16 kHz 单声道 16-bit wav，返回该放大多少 dB；读不了就当 0（不影响转写）。"""
    try:
        with wave.open(str(wav_path), "rb") as w:
            if w.getsampwidth() != 2:
                return 0.0
            rate, data = w.getframerate(), w.readframes(w.getnframes())
        samples = np.frombuffer(data, dtype="<i2").astype("float32") / 32768.0
        return plan_gain(envelope_db(samples, rate))
    except (wave.Error, EOFError, OSError, ValueError):
        return 0.0


def ffmpeg_command(ffmpeg: str, src: str, dst: str, gain_db: float) -> list[str]:
    return [ffmpeg, "-v", "error", "-nostdin", "-y", "-i", src, "-af",
            f"volume={gain_db}dB,alimiter=limit=0.95:level=disabled", dst]


def apply(wav: Path, gain_db: float, ffmpeg: str | None = None) -> None:
    """把 wav 就地放大 gain_db。"""
    from murmur import paths
    tmp = wav.with_name(wav.stem + ".gain.wav")
    r = subprocess.run(ffmpeg_command(ffmpeg or paths.ffmpeg(), str(wav), str(tmp), gain_db),
                       capture_output=True, text=True)
    if r.returncode != 0:
        tmp.unlink(missing_ok=True)
        raise RuntimeError("ffmpeg 放大音量失败：" + r.stderr.strip()[-200:])
    tmp.replace(wav)


def normalize(wav: Path) -> float:
    """量一下，需要的话放大；返回放大了多少 dB（0 = 没动）。"""
    g = measure(wav)
    if g > 0:
        apply(wav, g)
    return g
