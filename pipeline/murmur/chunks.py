"""识别前把过长的语音段在最安静的地方切短（可选，「识别更细」）。

Qwen3-ASR 对 12～30 秒的长段偶尔会在中途停下，
漏掉段尾的一整句；切成 10 秒左右后能补回。但开会录音（10 分钟）里切短没有增益，切点附近反而会丢几个字，
所以默认不切，由用户按录音选择（重新转写 →「识别更细」），选择记在这条录音上。"""

SMOOTH = 3          # 找安静点时，看前后各 3 个电平点（0.3 秒）的平均


def split(chunks, loudness, step, limit, min_piece=None):
    """把超过 limit 秒的段在最安静的点切开，直到都不超过 limit；每一块至少 min_piece 秒。limit 为空 / 0 = 不切。"""
    if not limit or limit <= 0:
        return [list(c) for c in chunks]
    mp = min_piece or min(2.5, limit / 3)
    out = []

    def quietness(i):
        lo, hi = max(0, i - SMOOTH), min(len(loudness), i + SMOOTH + 1)
        return sum(loudness[lo:hi]) / max(1, hi - lo)

    def rec(a, b):
        if b - a <= limit + 1e-9:
            out.append([a, b])
            return
        lo, hi = a + mp, b - mp
        mid = (a + b) / 2
        if hi <= lo or not loudness:
            t = round(mid, 2)
        else:
            idx = range(max(0, int(lo / step)), min(len(loudness), int(hi / step) + 1))
            if not idx:
                t = round(mid, 2)
            else:
                best = min(idx, key=lambda i: (quietness(i), abs(i * step - mid)))
                t = round(min(hi, max(lo, best * step)), 2)
        rec(a, t)
        rec(t, b)

    for a, b in chunks:
        rec(a, b)
    return out
