# Murmur

[中文](README.md) · English

Record a microphone, system audio or both from the macOS menu bar. Review timestamped transcripts, name speakers, edit text and generate optional notes with decisions and action items. Press **⌘⇧R** to start or stop. Obtain consent from everyone involved before recording. Verify important details against the audio.

## Install from source

Target: Apple Silicon, macOS 14 or later, Swift 6. This is a locally built app, not a notarized installer. Ask your coding agent:

> Install https://github.com/HenryChen-CT/murmur following AGENT_INSTALL.md. Ask me which transcription mode and notes provider to use. Do not consent to uploads or synchronization on my behalf.

[Installation guide](AGENT_INSTALL.md) (Chinese). Local speaker detection, separation and voice matching are included. Choose recording only, local Qwen transcription, cloud transcription via AssemblyAI, or both. Local transcription requires several additional GB. AI notes are built in; choose Claude Code or DeepSeek during setup.

## Privacy

Audio, voiceprints, transcripts and notes are stored under `~/Library/Application Support/Murmur/`. Cloud transcription sends audio to AssemblyAI. Manually requesting notes sends transcript text to the selected provider. These services may charge fees. Enter API keys in the app; they are stored in macOS Keychain.

[Memlog](https://github.com/HenryChen-CT/memlog) is optional. Opting in indexes past and future transcripts, notes, speaker names, timestamps and local audio paths. Retrieval and hooks may pass text to an external agent. Disabling sync does not erase indexed history.

## Development and license

Run `swift test --package-path app` and `python -m pytest -q pipeline/tests` (Python 3.12, NumPy, pytest). `scripts/build-app.sh` builds under `build/` without installing.

[MIT](LICENSE) for the source. Models and third-party software and services remain under their own terms. Setup downloads Silero VAD, pyannote segmentation 3.0 and 3D-Speaker CAM++ from [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx/releases). Optional local transcription uses [Qwen3-ASR](https://huggingface.co/mlx-community/Qwen3-ASR-1.7B-8bit) and [ForcedAligner](https://huggingface.co/mlx-community/Qwen3-ForcedAligner-0.6B-8bit).
