import wave

import numpy as np

from murmur import gain


def write_wav(path, samples, rate=16000):
    pcm = (np.clip(samples, -1, 1) * 32767).astype("<i2")
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(rate)
        w.writeframes(pcm.tobytes())


def tone(seconds, amp, rate=16000):
    t = np.arange(int(seconds * rate)) / rate
    return amp * np.sin(2 * np.pi * 220 * t)


def test_plan_gain_lifts_quiet_recordings_to_the_target():
    assert gain.plan_gain(np.full(100, -45.0)) == 20.0          # 11-02 的会议：p90 -45 dB → +20 dB
    assert gain.plan_gain(np.full(100, -23.0)) == 0.0           # 手表录音本来就够响：不动，也不压低
    assert gain.plan_gain(np.full(100, -80.0)) == gain.MAX_GAIN_DB   # 几乎全是静音：封顶，不无限放大
    assert gain.plan_gain(np.full(100, -25.4)) == 0.0           # 差不到 1 dB：不值得动
    assert gain.plan_gain(np.array([])) == 0.0


def test_p90_ignores_a_few_loud_spikes():
    env = np.full(1000, -50.0)
    env[:20] = -2.0                                              # 2% 的爆音（敲桌子、贴近麦克风）
    assert gain.plan_gain(env) == gain.MAX_GAIN_DB               # p90 仍是 -50：爆音不会把增益拉低


def test_measure_reads_a_wav_and_returns_the_gain_to_apply(tmp_path):
    quiet = tmp_path / "q.wav"
    write_wav(quiet, tone(5, 0.0141))                            # 约 -40 dBFS 平均功率
    g = gain.measure(quiet)
    assert 13.0 <= g <= 17.0
    loud = tmp_path / "l.wav"
    write_wav(loud, tone(5, 0.2))
    assert gain.measure(loud) == 0.0


def test_measure_survives_a_file_that_is_not_a_wav(tmp_path):
    f = tmp_path / "x.wav"
    f.write_bytes(b"wav")
    assert gain.measure(f) == 0.0


def test_ffmpeg_command_applies_gain_with_a_limiter_not_hard_clipping():
    cmd = gain.ffmpeg_command("/ff", "/in.wav", "/out.wav", 20.0)
    assert cmd[0] == "/ff" and "-i" in cmd and cmd[-1] == "/out.wav"
    af = cmd[cmd.index("-af") + 1]
    assert af.startswith("volume=20.0dB") and "alimiter" in af
