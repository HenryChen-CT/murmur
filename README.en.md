# Murmur

[中文](README.md) · English

A macOS menu bar recorder and transcriber for meetings and offline discussions. Record your microphone, system audio, or both with a single shortcut, get timestamped speaker-labeled transcripts locally, optionally generate AI notes (decisions, takeaways, action items), and connect to [Memlog](https://github.com/HenryChen-CT/memlog) so your coding agent can search your meetings.

## Why Murmur

- **Zero token cost for recording, diarization, and local transcription**: VAD, speaker separation, voiceprint matching, and `Qwen3-ASR` transcription all run locally on Apple Silicon — no API/token fees, and audio + transcripts stay on your Mac.
- **Per-recording cloud fallback**: optionally switch any individual recording to cloud AssemblyAI for re-transcription when you need it, combining zero-cost local defaults with cloud flexibility.
- **Voiceprints that learn over time**: naming a speaker stores their voiceprint locally so future meetings recognize them automatically; renaming a speaker updates existing notes without another AI call.
- **On-demand AI notes, no automatic token burn**: LLMs are never called in the background. Only when you manually click to generate notes is that recording's transcript sent to Claude Code or DeepSeek.
- **Bridges offline discussions into your AI workflow**: optionally sync with [Memlog](https://github.com/HenryChen-CT/memlog) so Claude Code, Cursor, or Codex can reference recordings by short number (e.g. `#12`) or topic to verify decisions, update specs, or break down tasks.

## Features & everyday workflow

1. **Start / stop in one step**: click the menu bar icon or press **⌘⇧R** anywhere. Record microphone only, system audio only (online calls), or both mixed.
2. **Automatic speaker diarization & transcription**: runs locally right after you stop, producing a timestamped, speaker-attributed transcript with audio playback and in-recording search.
3. **Name, edit, and re-transcribe**:
   - Name speakers to build your local voiceprint library;
   - Hand-edit transcript lines (edits are preserved across speaker re-attribution);
   - Re-transcribe any recording with local or cloud engines, or finer speech chunking.
4. **On-demand AI notes**: generate structured notes (key points, decisions, action items, cleaned text) via Claude Code CLI or DeepSeek.
5. **Optional Memlog integration**: once enabled, transcripts and notes become searchable by your coding agent — e.g. `"Check recording #12 for what we decided on the performance plan"` or `"Compare today's review recording against the MD-104 spec"`.

> Obtain consent from all participants before recording, and confirm you have permission to use any selected services. Speaker recognition and AI notes can make mistakes — verify important details against the audio.

## Install from source

Requirements: Apple Silicon Mac, macOS 14+, Swift 6. Locally built app (not a notarized installer).

### Let your coding agent install it (recommended)

Give this prompt to Claude Code, Cursor, or Codex (or follow [AGENT_INSTALL.md](AGENT_INSTALL.md) manually, in Chinese):

> Install https://github.com/HenryChen-CT/murmur following AGENT_INSTALL.md. Ask me which transcription mode and notes provider to use. Do not consent to uploads or synchronization on my behalf.

During setup, the agent will ask for:
- **Transcription mode**: recording only / local `Qwen3-ASR` (zero token cost, downloads several GB) / cloud AssemblyAI / both (local default);
- **AI notes provider**: local Claude Code CLI or DeepSeek API Key;
- **Memlog integration**: off by default, opt in if desired.

## Privacy & where data goes

- **Local storage**: audio, voiceprints, transcripts, and notes live in `~/Library/Application Support/Murmur/`. Local speaker recognition is always installed; with local transcription, audio and text stay on your Mac.
- **Cloud services (opt-in only)**: audio is uploaded only when you use AssemblyAI; transcript text is sent only when you manually request AI notes. API keys are entered in the app and stored in macOS Keychain.
- **Optional [Memlog](https://github.com/HenryChen-CT/memlog) sync**: indexes existing and future transcripts, notes, speaker names, timestamps, and local audio paths (audio files themselves are not copied). Text retrieved by an agent goes to that agent's model. Works completely standalone without Memlog; disabling sync does not delete indexed history.

## Development & license

```bash
swift test --package-path app
python -m pytest -q pipeline/tests   # Python 3.12 + NumPy + pytest
scripts/build-app.sh                 # builds under build/ without replacing /Applications/Murmur.app
```

Source code is under [MIT](LICENSE). Models, user data, and third-party services remain under their own terms. Setup downloads Silero VAD, pyannote segmentation 3.0, and 3D-Speaker CAM++ from [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx/releases); optional local transcription downloads [Qwen3-ASR](https://huggingface.co/mlx-community/Qwen3-ASR-1.7B-8bit) and [ForcedAligner](https://huggingface.co/mlx-community/Qwen3-ForcedAligner-0.6B-8bit).
