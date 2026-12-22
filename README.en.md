<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/banner-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/media/banner-light.svg">
    <img alt="Murmur — Record locally. Know who said what. Recall anytime." src="docs/media/banner-light.svg" width="960">
  </picture>
</p>

<p align="center">
  <strong>English</strong> · <a href="README.md">中文</a> ·
  <a href="#quick-install">Quick Install</a> ·
  <a href="#architecture--development">Architecture &amp; Dev</a> ·
  <a href="docs/reference.en.md">Config &amp; Reference</a> ·
  <a href="CHANGELOG.md">Changelog</a>
</p>

<p align="center">
  <strong>Murmur</strong> is an open, local-first macOS menu bar recorder and transcriber (Apple Silicon).<br>
  Capture mic and system audio together without virtual audio drivers, run speaker voiceprints and Qwen3-ASR locally, generate two-pass glossary-aware AI notes on demand, and search any decision back to the exact audio line.
</p>

<p align="center">
  <img alt="Murmur workflow walkthrough (synthetic UI preview): dual-track recording, local ASR, two-pass AI notes, and cross-recording search" src="docs/media/murmur-demo.gif" width="820">
</p>

---

## Finish a meeting, keep the decisions and the exact audio

A 30-minute design review just wrapped: the team agreed on rate-limit thresholds, fallback UX, and rollout dates, and nobody had time to transcribe every detail. Three days later, engineering and QA disagree on whether the circuit-breaker timeout was 2 seconds or 5 seconds — no need to guess or scrub through a half-hour recording.

Press **⌘⇧R** to stop recording: Murmur separates speakers and writes a timestamped transcript locally. When you want structured notes, click once — AI runs a glossary scan first (fixing mishearings like `Reddis → Redis`), then outputs key takeaways, decisions, and action items (*fictional meeting example matching the synthetic preview above*):

> **Recording `#14` · Checkout Rate-Limit Review (28:15 · Local Qwen3)**
> - **14:06 · PM** — Size the promo peak for 3,000 QPS so Checkout doesn't cascade again.
> - **14:12 · Backend** — Put a Redis token bucket at the gateway with a 2-second circuit breaker.
> - **14:18 · Design** — Show a queue page during fallback and preserve the user's cart state.
> - **14:24 · QA** — Run full load testing on Wednesday; if green, start a 10% canary Thursday morning.
>
> Later, search `breaker` inside Murmur to jump straight to `14:12` and play the original audio. With [memlog](https://github.com/HenryChen-CT/memlog) connected, you can also ask any coding agent: `"Check recording #14 for the Checkout rate-limit threshold and fallback plan."`

### Key Advantages

- **Local-first with zero token cost, plus per-recording cloud fallback**: VAD, diarization, voiceprint matching, and `Qwen3-ASR 1.7B` run locally on Apple Silicon — audio and transcripts stay on your Mac with zero API spend. For tough acoustics or other languages, right-click any recording to re-transcribe via cloud **AssemblyAI**.
- **Dual-track mic + system audio, no virtual sound card**: captures online calls natively via `ScreenCaptureKit` mixed with your microphone — no BlackHole or audio routing hacks required, toggled anywhere with **⌘⇧R**.
- **Local voiceprints that learn as you go**: powered by `Silero VAD` + `pyannote 3.0` + `3D-Speaker CAM++`. Naming a speaker stores their voiceprint locally so future meetings identify them automatically; renaming syncs speaker headers across existing notes without another AI call.
- **Two-pass glossary AI cleanup**: never burns tokens in the background. When you click to clean up via **Claude Code CLI** or **DeepSeek**, pass 1 scans domain terms and mishearings (optionally reading your local `memlog glossary` — terms only, never raw chats), and pass 2 merges fragmented lines, attributes stray unknown lines, and writes takeaways, decisions, and action items.
- **Crash-safe ADTS segment recording**: streams self-framed `.aac` segments while recording and rotates to a fresh segment on write errors, preserving captured audio even if the app crashes or loses power; remuxes losslessly to `.m4a` on stop.
- **Stable signing & safe in-app updates**: signed with a fixed Bundle ID designated requirement so macOS permissions survive updates; the built-in updater verifies SHA-256 checksums, runs preflight checks, and automatically restores the previous bundle if anything goes wrong.

> **Requirements**: **Apple Silicon Mac**, **macOS 14+**.

---

## Quick Install

### Official Release Package (Recommended — supports in-app updates)

Download the latest prebuilt archive (`v0.2.2`) from [GitHub Releases](https://github.com/HenryChen-CT/murmur/releases) and verify against `SHA256SUMS.txt`:

```bash
VERSION=0.2.2
shasum -a 256 -c SHA256SUMS.txt --ignore-missing
ditto -x -k "Murmur-${VERSION}-arm64.app.zip" /Applications/
```

#### Let your coding agent set up the local runtime (recommended)

First-time setup installs the local diarization/voiceprint runtime (~31 MB) and optional local `Qwen3-ASR` models. Open **Claude Code**, **Cursor**, or **Codex** in the repo or download directory and say:

> Install and configure https://github.com/HenryChen-CT/murmur following `AGENT_INSTALL.md`. Ask me for my transcription mode (local / cloud / both) and AI cleanup provider (Claude / DeepSeek) first, and do not consent to uploads or sync on my behalf.

The agent follows [AGENT_INSTALL.md](AGENT_INSTALL.md) (written in Chinese; agents follow it in any language), runs `scripts/setup.py` with your choices, and pauses for steps only you should do (macOS permissions and entering API keys in Settings).

<details>
<summary>Manual runtime setup (or build from source)</summary>

Requires `uv` and `ffmpeg` (e.g. `brew install uv ffmpeg`); building from source also requires Swift 6:

```bash
git clone https://github.com/HenryChen-CT/murmur.git && cd murmur

# 1) Install isolated Python runtime & voiceprint models; pick --asr (none|cloud|local|both) & --cleanup (claude|deepseek)
uv run --no-project --python 3.12 python -I scripts/setup.py --asr local --cleanup claude

# 2) If not using the prebuilt Release zip, build and install to /Applications/Murmur.app
scripts/install.sh
codesign --verify --strict /Applications/Murmur.app
```

</details>

<details>
<summary>Upgrading from an older 0.1 source install to Release updates</summary>

1. Stop any active recording and quit the old Murmur app (your database, voiceprints, and config in `~/Library/Application Support/Murmur/` are preserved).
2. Download `Murmur-0.2.2-arm64.app.zip` from [GitHub Releases](https://github.com/HenryChen-CT/murmur/releases) and replace `/Applications/Murmur.app` (or trigger "Check for Updates" in Settings; a first-time notice about missing `update-manifest.json` on 0.1 builds is expected).
3. Future releases can be installed in one click from Settings.

</details>

---

## Built-In Capabilities vs. Extensible Workflows

| Layer | Built In (Ready to Use) | Extensible Workflows |
|---|---|---|
| **Capture & Safety** | Menu bar & **⌘⇧R** hotkey, mic / system / dual-track mixing, crash-safe ADTS `.aac` segments, lossless `.m4a` remux. | Pair with external conference mics and tune per-device `vad_threshold` in `config.json`. |
| **ASR & Voiceprints** | Local `Silero VAD` + `pyannote 3.0` + `CAM++` voiceprint library, local `Qwen3-ASR 1.7B` (MLX), per-recording **AssemblyAI** cloud fallback, preserved manual edits, quiet-voice filter. | Customize `asr_prompt` domain hints or swap compatible MLX model repos. |
| **Notes & Retrieval** | Two-pass glossary AI cleanup (Claude Code CLI / DeepSeek), cross-recording search, click-to-play audio verification, short IDs (`#14`), plain Markdown notes. | Connect [memlog](https://github.com/HenryChen-CT/memlog) so Claude Code / Cursor / Codex can query `#14` alongside chats & tickets; feed `memlog glossary` into cleanup; archive Markdown notes to Obsidian / Notion or script against local SQLite. |

---

## Architecture & Development

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/architecture-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/media/architecture-light.svg">
    <img alt="Murmur local-first recording, transcription, and cleanup architecture" src="docs/media/architecture-light.svg" width="960">
  </picture>
</p>

```bash
swift test --package-path app        # Swift unit tests (recorder, config, updater, store)
python -m pytest -q pipeline/tests   # Python pipeline tests (Python 3.12 + NumPy + pytest)
scripts/build-app.sh                 # Builds to build/Murmur.app without touching /Applications
```

---

## Privacy Boundary & Reference

- **Local data**: audio files, voiceprints, SQLite transcripts, and Markdown notes live under `~/Library/Application Support/Murmur/`. With default local ASR, audio and text stay on your Mac.
- **Opt-in network calls**: audio is uploaded only when you choose **AssemblyAI** for a recording; transcript text is sent only when you manually click **Clean up** for Claude Code or DeepSeek. API keys are stored solely in macOS Keychain.
- **macOS permissions**: microphone recording requires Microphone access; system audio recording requires Screen & System Audio Recording access (audio stream only — video is downscaled to 2×2 px and discarded).
- **Optional memlog sync**: off by default; Murmur works fully standalone. When enabled, only text, speaker names, timestamps, notes, and local audio paths are indexed (audio files are not copied).

### Documentation

- **Config keys, directory layout, signing, permissions & in-app updater internals**: [`docs/reference.en.md`](docs/reference.en.md)
- **Full Agent Install Guide**: [`AGENT_INSTALL.md`](AGENT_INSTALL.md)
- **Changelog**: [`CHANGELOG.md`](CHANGELOG.md)

## License

Source code is licensed under [MIT](LICENSE) and does not bundle models, user data, or third-party service rights. Setup downloads Silero VAD, pyannote segmentation 3.0, and 3D-Speaker CAM++ from [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx/releases); optional local ASR downloads [Qwen3-ASR](https://huggingface.co/mlx-community/Qwen3-ASR-1.7B-8bit) and [ForcedAligner](https://huggingface.co/mlx-community/Qwen3-ForcedAligner-0.6B-8bit). Models and cloud services remain under their own licenses and terms.
