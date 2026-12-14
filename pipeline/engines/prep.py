"""Stage 1 (audio venv): VAD speech chunks, anonymous speaker turns, a voice embedding per
speaker, and a 100 ms loudness envelope. Naming against voiceprints happens later in attribute.py,
so enrolling someone new only needs that fast step re-run.
Usage: prep.py <wav16k> <models-dir> [vad-threshold] > stage1.json"""
import json, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))   # -I 模式不会自动加入脚本目录
import numpy as np, sherpa_onnx, soundfile as sf
from voiceprint import extractor, turn_embeddings

CLUSTER_THRESHOLD = 1.0      # 0.5（skill 默认）会把手表录音切成二十多个人
CHUNK_MAX, JOIN_GAP, PAD = 30.0, 1.0, 0.3


def speech_chunks(audio, rate, model, threshold=0.4):
    c = sherpa_onnx.VadModelConfig()
    c.silero_vad.model, c.silero_vad.threshold = model, threshold
    c.silero_vad.min_silence_duration, c.silero_vad.min_speech_duration = 0.5, 0.25
    c.sample_rate = rate
    vad = sherpa_onnx.VoiceActivityDetector(c, buffer_size_in_seconds=len(audio) / rate + 10)
    w = c.silero_vad.window_size
    for i in range(0, len(audio), w):
        vad.accept_waveform(audio[i:i + w])
    vad.flush()
    chunks, total = [], len(audio) / rate
    while not vad.empty():
        s = vad.front.start / rate
        e = min(total, s + len(vad.front.samples) / rate + PAD)
        s = max(0.0, s - PAD)
        vad.pop()
        if chunks and s - chunks[-1][1] < JOIN_GAP and e - chunks[-1][0] <= CHUNK_MAX:
            chunks[-1][1] = e
        else:
            while e - s > CHUNK_MAX:            # 一口气说超过 30 秒的硬切
                chunks.append([s, s + CHUNK_MAX])
                s += CHUNK_MAX
            chunks.append([s, e])
    return [[round(s, 2), round(e, 2)] for s, e in chunks]


def speaker_turns(audio, seg, emb):
    config = sherpa_onnx.OfflineSpeakerDiarizationConfig(
        segmentation=sherpa_onnx.OfflineSpeakerSegmentationModelConfig(
            pyannote=sherpa_onnx.OfflineSpeakerSegmentationPyannoteModelConfig(model=seg),
            num_threads=4, provider="cpu"),
        embedding=sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=emb, num_threads=4, provider="cpu"),
        clustering=sherpa_onnx.FastClusteringConfig(num_clusters=-1, threshold=CLUSTER_THRESHOLD),
        min_duration_on=0.3, min_duration_off=0.5)
    assert config.validate()
    names, turns = {}, []
    for r in sherpa_onnx.OfflineSpeakerDiarization(config).process(audio).sort_by_start_time():
        label = names.setdefault(r.speaker, f"S{len(names) + 1}")
        turns.append({"start": round(float(r.start), 2), "end": round(float(r.end), 2), "speaker": label})
    return turns


def speaker_vectors(audio, rate, turns, emb):
    ex, result = extractor(emb), {}
    for label in sorted({t["speaker"] for t in turns}, key=lambda s: int(s[1:])):
        vs = turn_embeddings(ex, audio, rate, turns, label)
        # segment_vectors：≥1 秒的每段各一个向量，给说话人起名时直接登记进声纹，不用再跑音频环境
        entry = {"seconds": round(sum(t["end"] - t["start"] for t in turns if t["speaker"] == label), 1),
                 "segments": len(vs), "vector": None,
                 "segment_vectors": [v.round(5).tolist() for v in vs]}
        if vs:
            c = np.mean(vs, axis=0)
            entry["vector"] = (c / np.linalg.norm(c)).round(5).tolist()
        result[label] = entry
    return result


def loudness(audio, rate, step=0.1):
    n = int(rate * step)
    frames = audio[:len(audio) // n * n].reshape(-1, n)
    return np.round(10 * np.log10(np.mean(frames ** 2, axis=1) + 1e-12), 1).tolist()


if __name__ == "__main__":
    wav, models = sys.argv[1:3]
    threshold = float(sys.argv[3]) if len(sys.argv) > 3 else 0.4   # 越小越灵敏，按录音设备设置
    audio, rate = sf.read(wav, dtype="float32")
    seg, emb, vad = (os.path.join(models, n) for n in
                     ("pyannote-segmentation-3.0.int8.onnx", "campplus-zh-en-advanced.onnx", "silero_vad.onnx"))
    print("[prep] speech detection", file=sys.stderr, flush=True)
    chunks = speech_chunks(audio, rate, vad, threshold)
    print("[prep] speaker turns", file=sys.stderr, flush=True)
    turns = speaker_turns(audio, seg, emb)
    print("[prep] speaker vectors", file=sys.stderr, flush=True)
    json.dump({"duration": round(len(audio) / rate, 2), "vad_threshold": threshold, "chunks": chunks, "turns": turns,
               "speakers": speaker_vectors(audio, rate, turns, emb), "loudness_step": 0.1,
               "loudness_db": loudness(audio, rate)}, sys.stdout, ensure_ascii=False)
