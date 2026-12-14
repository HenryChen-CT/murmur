"""按句归属说话人并按声纹命名（纯函数，无文件读写），移植自 AudayWorkflow engines/pipeline/attribute.py。

一句话在 。？！ 处结束（或停顿超过 1.2 秒）；说话人取覆盖这句话已对齐字符时长最多的那个，「?」（不在任何
说话段里）不会压过已知说话人。同一说话人 2 秒内的连续句子合并。命名：最高分 ≥ NAME_MIN 且领先第二名
NAME_MARGIN（分数 = 与此人存下的片段向量里最接近的 TOP_K 个的平均余弦）。比整段录音响亮语音（90 分位）
低 quiet_db 以上的句子视为远处 / 背景人声丢掉（可配置，None = 不过滤）；「嗯」这类语气词保留。

不在任何说话段里的句子（「?」，远处说话常见）按声音认：和本场每个说话人的片段向量比，最高分 ≥ UNKNOWN_MIN 且
领先第二名 UNKNOWN_MARGIN 才归过去，否则仍是「未知」。门槛在 11-02 的会议上标定（去掉和这句重叠的样本后，
认对率 91.5%，覆盖约 36% 的未知句）；不用「就近归给相邻说话人」：39% 的未知句夹在两个不同的人之间。"""
import math
from collections import Counter
from datetime import datetime, timedelta

ENDS = set("。？！?!")
NAME_MIN, NAME_MARGIN, TOP_K = 0.7, 0.15, 5
UNKNOWN_MIN, UNKNOWN_MARGIN = 0.7, 0.05
QUIET_DB = 25        # 默认 25（原 20）：会议里远处主讲人比近处低 20~25 dB，20 会把他丢掉一半
SAME_VOICE_MIN = 0.40   # 合并相邻「?」句时，两句声纹相似度低于它就当成两个人，不合并（2026-11-06，见 _utterances）
PAUSE_SPLIT = 1.2
DANGLING_JOIN = 3.0
MERGE_GAP = 2.0


def person_score(vec, examples) -> float:
    sims = sorted((sum(a * b for a, b in zip(vec, e)) for e in examples), reverse=True)[:TOP_K]
    return sum(sims) / len(sims) if sims else 0.0


def name_speakers(speakers: dict, people: dict, confirmed: dict | None = None) -> dict:
    """confirmed：用户在这条录音里亲口指认过的 {label: name}，直接用，不看分数
    （平均向量和这个人自己的片段常常也只有 0.6~0.7 分，按分数会起不了名）。"""
    out = {}
    for label, info in speakers.items():
        s = {k: v for k, v in info.items() if k != "segment_vectors"}
        s["scores"], s["name"] = {}, None
        if s.get("vector") and people:
            ranked = sorted(((round(person_score(s["vector"], ex), 2), n) for n, ex in people.items() if ex),
                            reverse=True)
            s["scores"] = {n: sc for sc, n in ranked}
            if ranked:
                runner_up = ranked[1][0] if len(ranked) > 1 else 0.0
                if ranked[0][0] >= NAME_MIN and ranked[0][0] - runner_up >= NAME_MARGIN:
                    s["name"] = ranked[0][1]
        if (confirmed or {}).get(label) in people:
            s["name"] = confirmed[label]
        out[label] = s
    return out


def _level_db(stage1, start, end) -> float:
    env, step = stage1["loudness_db"], stage1["loudness_step"]
    frames = env[int(start / step):max(int(start / step) + 1, int(end / step))]
    return 10 * math.log10(sum(10 ** (d / 10) for d in frames) / len(frames)) if frames else -120.0


def _speaker_at(turns, t) -> str:
    best, dist = "?", 0.5
    for x in turns:
        d = 0.0 if x["start"] <= t <= x["end"] else min(abs(t - x["start"]), abs(t - x["end"]))
        if d <= dist:
            best, dist = x["speaker"], d
            if d == 0.0:
                break
    return best


def _sentences(raw, turns) -> list[dict]:
    sentences = []
    for ci, c in enumerate(raw["chunks"]):
        current = None
        for it in c["items"]:
            if current is None or it["start"] - current["end"] > PAUSE_SPLIT:
                current = {"start": it["start"], "end": it["end"], "from": it["from"], "to": it["to"],
                           "chunk": ci, "text": c["text"], "votes": Counter()}
                sentences.append(current)
            current["end"], current["to"] = it["end"], it["to"]
            current["votes"][_speaker_at(turns, (it["start"] + it["end"]) / 2)] += it["end"] - it["start"]
            if c["text"][it["to"] - 1] in ENDS:
                current = None
    # 停顿把一个词劈开时（「现 / 在打」「那 / 个登录」），没结束标点的 1~2 字碎片并入下一句
    merged = []
    for s in sentences:
        prev = merged[-1] if merged else None
        if prev and prev["dangling"] and s["start"] - prev["end"] < DANGLING_JOIN and s["chunk"] == prev["chunk"]:
            merged.pop()
            s["from"], s["start"] = prev["from"], prev["start"]
            s["votes"] = s["votes"] + prev["votes"]
        piece = s["text"][s["from"]:s["to"]].strip()
        s["dangling"] = len(piece) <= 2 and piece[-1:] not in ENDS
        merged.append(s)
    return merged


def _cosine(a, b) -> float:
    na, nb = math.sqrt(sum(x * x for x in a)), math.sqrt(sum(x * x for x in b))
    return sum(x * y for x, y in zip(a, b)) / (na * nb) if na and nb else 0.0


def _norm(v) -> float:
    return math.sqrt(sum(x * x for x in v))


def _mean_vector(weighted):
    """[(权重, 向量)] → 加权平均。模长保持为各向量模长的加权平均（单个向量原样返回；
    不同声音平均后模长会变小，不补回来的话合并后的发言会因为「分数偏低」更难认出是谁）。"""
    total = sum(w for w, _ in weighted)
    dim = len(weighted[0][1])
    mean = [sum(w * v[i] for w, v in weighted) / total for i in range(dim)]
    if len(weighted) == 1:
        return mean
    target = sum(w * _norm(v) for w, v in weighted) / total
    n = _norm(mean)
    return [x * target / n for x in mean] if n else mean


def _utterances(stage1: dict, raw: dict, span_vectors: dict | None = None) -> list[dict]:
    """句子 → 发言。同一说话人 2 秒内的句子合成一条。

    远处开会时说话人识别常常漏掉整段（11-05 的 36 分钟会议里 41% 的句子不在任何说话段里），这些「?」句如果只看间隔
    就合并，会把不同人的话合成一条（相邻 57 对里 25 对声纹相似度 < 0.40，同一个人的相邻句子中位是 0.63）。
    所以相邻「?」句两边都有声纹向量、而且相似度 < SAME_VOICE_MIN 时不合并。没有向量（句子太短 / 还没算）就照旧合并。
    合并后的发言带 _vec（各句向量按时长加权平均），后面按声音认人用它。"""
    utterances = []
    for s in _sentences(raw, stage1["turns"]):
        known = Counter({k: v for k, v in s["votes"].items() if k != "?"})
        who = known.most_common(1)[0][0] if known else "?"
        text = s["text"][s["from"]:s["to"]].strip()
        vec = span_vectors.get(span_key(s["start"])) if (span_vectors and who == "?") else None
        weight = max(s["end"] - s["start"], 0.1)
        prev = utterances[-1] if utterances else None
        mergeable = bool(prev and prev["speaker"] == who and s["start"] - prev["end"] < MERGE_GAP)
        if mergeable and who == "?" and vec and prev.get("_vecs") \
                and _cosine(_mean_vector(prev["_vecs"]), vec) < SAME_VOICE_MIN:
            mergeable = False
        if mergeable:
            prev["end"], prev["text"] = s["end"], prev["text"] + text
            if vec:
                prev.setdefault("_vecs", []).append((weight, vec))
        else:
            u = {"start": s["start"], "end": s["end"], "speaker": who, "text": text}
            if vec:
                u["_vecs"] = [(weight, vec)]
            utterances.append(u)
    for u in utterances:
        if "_vecs" in u:
            u["_vec"] = _mean_vector(u.pop("_vecs"))
    return utterances


def span_key(start: float) -> str:
    return str(round(start * 1000))


def unknown_spans(stage1: dict, raw: dict) -> list[list[float]]:
    """要算声纹的句子时间段：不在任何说话段里的句子，每句一段（只和 stage1、raw 有关，和命名、小声过滤无关）。
    按句而不是按合并后的发言算：是否合并要看相邻两句像不像（_utterances）。"""
    return [[s["start"], s["end"]] for s in _sentences(raw, stage1["turns"])
            if not any(k != "?" for k in s["votes"])]


def _assign_by_voice(utterances: list[dict], stage1: dict, span_vectors: dict, unknown_min: float,
                     unknown_margin: float) -> None:
    import numpy as np
    samples = {k: np.asarray(v["segment_vectors"], dtype="float32") for k, v in stage1["speakers"].items()
               if v.get("segment_vectors")}
    if len(samples) < 1:
        return
    for u in utterances:
        vec = (u.get("_vec") or span_vectors.get(span_key(u["start"]))) if u["speaker"] == "?" else None
        if vec is None:
            continue
        vec = np.asarray(vec, dtype="float32")
        scores = sorted(((float(np.sort(ex @ vec)[::-1][:TOP_K].mean()), k) for k, ex in samples.items()), reverse=True)
        runner_up = scores[1][0] if len(scores) > 1 else 0.0
        if scores[0][0] >= unknown_min and scores[0][0] - runner_up >= unknown_margin:
            u["speaker"] = scores[0][1]


def _merge_adjacent(utterances: list[dict]) -> list[dict]:
    merged = []
    for u in utterances:
        prev = merged[-1] if merged else None
        if prev and prev["speaker"] == u["speaker"] != "?" and u["start"] - prev["end"] < MERGE_GAP:
            prev["end"], prev["text"] = u["end"], prev["text"] + u["text"]
        else:
            merged.append(u)
    return merged


def attribute(stage1: dict, raw: dict, recorded_start: str, people: dict[str, list[list[float]]],
              me: str = "我", confirmed: dict | None = None, quiet_db: float | None = QUIET_DB,
              span_vectors: dict | None = None, unknown_min: float = UNKNOWN_MIN,
              unknown_margin: float = UNKNOWN_MARGIN) -> dict:
    """returns {"speakers": {label: {seconds, segments, vector, name, scores}}, "utterances": [...], "dropped_quiet": n}
    span_vectors：{span_key(start): 向量}，「?」句子的声纹（engines/embed_spans.py 算的），没有就都留「未知」。"""
    speakers = name_speakers(stage1["speakers"], people, confirmed)
    utterances = _utterances(stage1, raw, span_vectors)
    if span_vectors:
        _assign_by_voice(utterances, stage1, span_vectors, unknown_min, unknown_margin)
        utterances = _merge_adjacent(utterances)
    levels = [_level_db(stage1, u["start"], u["end"]) for u in utterances]
    loud = sorted(levels)[int(len(levels) * 0.9)] if levels else 0.0
    kept = [u for u, lv in zip(utterances, levels) if quiet_db is None or loud - lv <= quiet_db]
    for u in kept:
        u.pop("_vec", None)
    base = datetime.fromisoformat(recorded_start)
    for u in kept:
        u["name"] = speakers.get(u["speaker"], {}).get("name")
        u["is_me"] = u["name"] is not None and u["name"] == me
        u["at"] = (base + timedelta(seconds=u["start"])).isoformat(timespec="seconds")
    return {"speakers": speakers, "utterances": kept, "dropped_quiet": len(utterances) - len(kept)}
