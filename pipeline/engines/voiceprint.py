"""Local speaker embeddings for diarization and voice enrollment."""
import numpy as np


def extractor(model):
    import sherpa_onnx
    return sherpa_onnx.SpeakerEmbeddingExtractor(
        sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=model, num_threads=4, provider="cpu"))


def embed(ex, samples, rate):
    s = ex.create_stream()
    s.accept_waveform(rate, samples)
    s.input_finished()
    v = np.array(ex.compute(s), dtype="float32")
    return v / np.linalg.norm(v)


def turn_embeddings(ex, audio, rate, turns, label, min_seconds=1.0):
    return [embed(ex, audio[int(t["start"] * rate):int(t["end"] * rate)], rate)
            for t in turns if t["speaker"] == label and t["end"] - t["start"] >= min_seconds]
