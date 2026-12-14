"""音频环境：给每句话的时间段算一个 CAM++ 声纹向量，用来按声音认「未知」句子。
Usage: embed_spans.py <wav16k> <models-dir> <spans.json: [[start, end], ...]> > vectors.json
输出 [{"start", "end", "vector"}]；不足 MIN_SECONDS 的句子太短、声纹不可靠，vector 为 null。"""
import json, os, sys
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))   # -I 模式不会自动加入脚本目录
import soundfile as sf
from voiceprint import embed, extractor

MIN_SECONDS = 0.8

if __name__ == "__main__":
    wav, models, spans_path = sys.argv[1:4]
    audio, rate = sf.read(wav, dtype="float32")
    ex = extractor(os.path.join(models, "campplus-zh-en-advanced.onnx"))
    out = []
    for n, (s, e) in enumerate(json.load(open(spans_path)), 1):
        v = None
        if e - s >= MIN_SECONDS:
            v = embed(ex, audio[int(s * rate):int(e * rate)], rate).round(5).tolist()
        out.append({"start": s, "end": e, "vector": v})
        if n % 50 == 0:
            print(f"[embed] {n}", file=sys.stderr, flush=True)
    json.dump(out, sys.stdout)
