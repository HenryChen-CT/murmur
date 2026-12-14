# Murmur

中文 · [English](README.en.md)

macOS 菜单栏录音工具。录下麦克风、系统声音或两者，生成带时间戳和说话人的逐字稿。可以给说话人起名、修正原文、重新转写，也可以手动生成整理稿、结论和待办。

## 安装

Apple Silicon Mac，macOS 14+，Swift 6。当前提供源码安装，非公证安装包。把下面一句交给你的编程 Agent，或按 [安装指南](AGENT_INSTALL.md) 手动执行：

> 请安装 https://github.com/HenryChen-CT/murmur ，按 AGENT_INSTALL.md 先询问我的转写方式和 AI 整理来源，再安装。不要替我同意上传或同步。

在菜单栏按录音键或使用 **⌘⇧R** 开始或停止。请先取得所有参与者的同意，并确认有权使用所选服务。说话人识别和整理结果可能有误，重要信息请对照录音。

## 数据去哪里

- 录音、声纹、转写和整理稿保存在 `~/Library/Application Support/Murmur/`。本地说话人识别必装。可选只录音、Qwen 本地转写、AssemblyAI 云端转写或两者。选择云端会上传音频，服务可能收费。
- AI 整理内置，安装时选 Claude Code 或 DeepSeek。只有主动整理时才向该服务发送这条录音的文字。每个服务单独确认。API Key 在 App 内输入，存入钥匙串。
- 可选 [Memlog](https://github.com/HenryChen-CT/memlog) 插件：允许后索引已有和后续录音的文字、说话人、时间及音频路径；Agent 检索或自动注入的上下文可能交给外部模型。不接入也能独立使用。停用不清除历史。

## 开发与许可

`swift test --package-path app`；在装有 NumPy 和 pytest 的 Python 3.12 中执行 `python -m pytest -q pipeline/tests`。`scripts/build-app.sh` 只构建到 `build/`，不替换已安装应用。

源码采用 [MIT](LICENSE)。不附带模型、用户数据或第三方服务授权。安装时从 [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx/releases) 下载 Silero VAD、pyannote segmentation 3.0 和 3D-Speaker CAM++；本地转写另下载 [Qwen3-ASR](https://huggingface.co/mlx-community/Qwen3-ASR-1.7B-8bit) 与 [ForcedAligner](https://huggingface.co/mlx-community/Qwen3-ForcedAligner-0.6B-8bit)。模型、依赖与云服务适用各自的许可和条款。
