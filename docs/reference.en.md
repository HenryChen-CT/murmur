# Murmur Configuration, Layout & Operations Reference

English | [中文](reference.md) | [Back to README](../README.en.md)

This page documents Murmur's `config.json` keys, local directory layout, recording/transcription/cleanup pipeline details, code-signing & permission troubleshooting, and the in-app updater.

---

## 1. Local Directory Layout

The default data root is `~/Library/Application Support/Murmur/` (override via `MURMUR_HOME` for isolated testing; do not set `MURMUR_HOME` for normal use so CLI runs match Finder launches).

| Path | Purpose |
|---|---|
| `config.json` | Shared config read by the Swift app and Python pipeline (unknown keys are preserved) |
| `murmur.sqlite` | Recording metadata, short IDs (`#14`), utterances, speakers, and voiceprint embeddings |
| `recordings/` | Audio files (streamed as ADTS `.aac` segments while recording, remuxed losslessly to `.m4a` on stop) |
| `work/<recording_id>/` | Intermediate pipeline artifacts and generated Markdown notes |
| `models/audio/` | Required local ONNX models (~31 MB): Silero VAD, pyannote segmentation 3.0, 3D-Speaker CAM++ |
| `runtime/audio/venv/` | Isolated Python 3.12 environment for audio/voiceprints (`sherpa-onnx`, `soundfile`, `numpy`) |
| `engines/qwen3-asr/` | Optional isolated `Qwen3-ASR` Python venv (`mlx-audio`) and Hugging Face cache (`hf/hub/`) |
| `backups/` | Previous `.app` bundle backups created during in-app updates (`Murmur-<oldVersion>-<timestamp>.app`) |
| `last-update.json` / `last-update-error.json` | Post-update status or failure recovery notice written by the updater helper |

macOS Keychain entries (never stored in `config.json`):
- `Murmur-AssemblyAI` — AssemblyAI cloud transcription API key
- `Murmur-DeepSeek` — DeepSeek AI cleanup API key

---

## 2. `config.json` Keys

Common options can be changed in Settings; advanced options (per-device VAD thresholds, custom model IDs, ASR prompt) can be edited directly in `config.json`.

| Key | Default | Description |
|---|---|---|
| `me` | `"我"` | Display name for your own utterances |
| `audio_source` | `"mic"` | Audio source: `mic`, `system`, or `both` (dual-track mix) |
| `input_device` / `input_device_name` | System default | Selected microphone device ID and cached name |
| `hotkey_enabled` | `true` | Global **⌘⇧R** shortcut to start / stop recording |
| `asr_engine` | `"local"` | Default ASR engine: `local` (Qwen3-ASR) or `assemblyai`; overridable per recording |
| `auto_transcribe` | `true` | Auto-transcribe right after stopping (off initially for `--asr none/cloud`) |
| `intensity` | `"balanced"` | Local ASR priority: `fast`, `balanced`, or `quiet` (background-only) |
| `quiet_db` | `25` | Quiet-voice filter in dB below loud speech (`null` disables filtering) |
| `vad_threshold` | `{}` (fallback `0.25`) | Per-device Silero VAD sensitivity override; lower is more sensitive (e.g. `{"<device_id>": 0.2}`) |
| `asr_prompt` | Technical discussion hint | Context prompt for Qwen3-ASR (avoid personal names to prevent hallucinations); `""` disables |
| `cleanup_provider` | `"claude"` | AI notes provider: `claude` (local Claude Code CLI) or `deepseek` (DeepSeek API) |
| `cleanup_model` / `deepseek_model` | `"claude-opus-5-5"` / `"deepseek-chat"` | Override model IDs for Claude CLI or DeepSeek |
| `use_memlog_glossary` | `true` | Query local `memlog glossary` for frequent terms and names before cleanup (terms only; skipped if memlog is absent) |
| `local_asr_installed` | `false` / `true` | Written by `scripts/setup.py` to track local Qwen3-ASR availability |
| `runtime_version` | `1` | External Python runtime version checked by the in-app updater |
| `ffmpeg` / `claude_binary` | Auto-detected | Explicit paths to `ffmpeg` or `claude` binaries |

---

## 3. Recording Safety, ASR & Two-Pass Cleanup

### Crash-Safe Recording
- `LiveAudioFile` writes self-framed **ADTS `.aac`** segments continuously while recording so an unexpected crash or power loss never corrupts already-recorded audio (unlike unclosed `.m4a` containers).
- On any write error, Murmur rotates to a new segment (`rec-x.2.aac`, `rec-x.3.aac`, …) and keeps recording.
- On stop, segments are concatenated and losslessly remuxed to `.m4a` in the background (1–2 seconds for an hour-long meeting); if remuxing fails, the `.aac` file is kept intact.

### Local Diarization & ASR
- Required local models (~31 MB): `Silero VAD` → `pyannote segmentation 3.0` → `3D-Speaker CAM++` voiceprint embeddings.
- Default local ASR: `mlx-community/Qwen3-ASR-1.7B-8bit` + `mlx-community/Qwen3-ForcedAligner-0.6B-8bit` word alignment. Individual recordings can be re-transcribed with finer chunking or switched to cloud **AssemblyAI**.
- Manual transcript edits are preserved when re-running speaker attribution.

### Two-Pass Glossary AI Cleanup
Runs only when you click to generate notes:
1. **Pass 1 (Glossary Pre-Scan)**: samples up to 18,000 characters plus optional `memlog glossary` (`{terms, people}`, never raw chat logs) to extract the meeting topic, domain terms, and ASR mishearing mappings (e.g. `Reddis → Redis`).
2. **Pass 2 (Chunked Tidy + Summary)**: cleans 5,000-character overlapping chunks, removes filler words, merges fragmented same-speaker lines, attributes continuation `"Unknown"` lines, and produces structured Markdown notes (topic, one-line summary, takeaways, decisions, action items).

---

## 4. Build, Stable Signing & Permissions

### Building & Testing from Source

```bash
swift test --package-path app
python -m pytest -q pipeline/tests
scripts/build-app.sh                 # Builds to build/Murmur.app without touching /Applications
scripts/install.sh                   # Builds and prompts before replacing /Applications/Murmur.app
```

### Preserving macOS Permissions Across Rebuilds
`scripts/build-app.sh` signs the bundle with a fixed Bundle ID designated requirement instead of the default per-build `cdhash`:

```sh
codesign --force --deep --sign - --identifier "org.murmurapp.desktop" \
  -r='designated => identifier "org.murmurapp.desktop"' build/Murmur.app
```

Because macOS TCC tracks Microphone and Screen & System Audio Recording permissions against that requirement, rebuilding or updating in place preserves your existing grants.

### Troubleshooting
- **System audio is silent**: enable Murmur under *System Settings → Privacy & Security → Screen & System Audio Recording*, then relaunch the app.
- **`uv` or `ffmpeg` not found**: install via Homebrew (`brew install uv ffmpeg`) or set `"ffmpeg"` in `config.json`.
- **Add local Qwen3-ASR models later**: quit Murmur and run:
  ```sh
  uv run --no-project --python 3.12 python -I scripts/setup.py --asr both --cleanup <claude|deepseek>
  ```
  Existing recordings and voiceprints are untouched.

---

## 5. In-App Updater Architecture

Official Release bundles include `Contents/Resources/update-manifest.json` alongside `update-meta.json` and `SHA256SUMS.txt` on GitHub Releases:

1. **Preflight checks**:
   - Hard blocks: active recording/finalization, running pipeline job, non-`.app` launch path, unwritable target directory, or macOS older than `min_macos`.
   - Local modification detection: diffs `pipeline/` hashes against `update-manifest.json`, checks `CFBundleIdentifier` and signing identity, and asks for confirmation before replacing customized bundles.
2. **Verify & swap**: streams SHA-256 verification of the downloaded zip, backs up the existing app into `<MURMUR_HOME>/backups/`, and hands off atomic replacement + relaunch to a detached helper.
3. **Automatic recovery**: if replacement or relaunch fails, the backup is restored and `last-update-error.json` surfaces the failure reason on next launch.
4. **Runtime compatibility**: if a new release bumps `runtime_version`, Murmur notifies you to re-run `scripts/setup.py`.
