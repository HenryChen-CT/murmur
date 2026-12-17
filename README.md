# Murmur

中文 · [English](README.en.md)

macOS 菜单栏会议与线下讨论录音转写工具。一键同时录制麦克风与系统声音，本地识别说话人并转写为带时间戳的逐字稿，可按需生成 AI 整理稿（结论、要点、待办），并可接入 [Memlog](https://github.com/HenryChen-CT/memlog) 让编程 Agent 直接检索你的会议讨论。

## 核心优势

- **本地录音、声纹与转写零 token 消耗**：语音检测、说话人分离、声纹匹配和 `Qwen3-ASR` 转写全部在 Apple Silicon 本机运行，不花任何 API / token 费用，音频与原文默认不出本机。
- **灵活切换云端转写**：除本地转写外，也可按单条录音随时切换云端 AssemblyAI 重新转写，兼顾零成本与高难度录音场景。
- **声纹积累越用越准**：给说话人起名后会保存本地声纹，后续会议自动认出是谁在说话；改名后已有整理稿的说话人标题也会自动同步，不再消耗 AI 额度。
- **按需 AI 整理，不自动烧 token**：不会对每条录音自动调大模型；只有你主动点击整理时才发送该条逐字稿给 Claude Code 或 DeepSeek，生成要点、结论、待办和通顺全文。
- **打通线下讨论与 AI 编程工作流**：可选接入 [Memlog](https://github.com/HenryChen-CT/memlog)，会后直接让 Claude Code / Cursor / Codex 按会议编号（如 `#12`）或关键词检索录音原文，对照核实决策、更新需求文档或拆解任务。

## 主要功能与日常用法

1. **一键开始 / 停止录音**：在菜单栏点录音键，或全局快捷键 **⌘⇧R**；支持只录麦克风、只录系统声音（线上会议）或两者同时录制。
2. **自动说话人识别与转写**：录完后本地自动切分语音、分离说话人并生成带时间戳的逐字稿，支持音频回放定位与逐句搜索。
3. **起名、修原文、重转写**：
   - 给识别出的说话人命名，声纹自动入库供下次复用；
   - 支持手动修正逐字稿（重新识别说话人时保留人工修改）；
   - 单条录音支持切换本地 / 云端引擎或开启更细粒度切分后重新转写。
4. **按需生成 AI 整理稿**：点一下生成包含要点、结论、待办和通顺全文的整理稿，支持 Claude Code CLI 或 DeepSeek。
5. **接入 Memlog（可选）**：开启同步后，历史和后续录音的逐字稿与整理稿自动进入 Memlog，可直接问 Agent：
   - `"看下录音 #12 里大家对性能方案定了什么结论"`
   - `"对照今天评审会的录音，帮我检查 MD-104 的需求文档有没有漏点"`

> 请在录音前取得所有参与者的同意，并确认有权使用所选服务。说话人识别和整理结果可能有误，重要信息请对照录音核实。

## 安装

环境要求：Apple Silicon Mac、macOS 14+、Swift 6。当前提供源码安装，非公证安装包。

### 让编程 Agent 帮你装（推荐）

把下面这句话交给 Claude Code、Cursor 或 Codex，或按 [安装指南](AGENT_INSTALL.md) 手动执行：

> 请安装 https://github.com/HenryChen-CT/murmur ，按 AGENT_INSTALL.md 先询问我的转写方式和 AI 整理来源，再安装。不要替我同意上传或同步。

安装时 Agent 会先询问你的选择：
- **转写方式**：仅录音 / 本地 `Qwen3-ASR`（零 token 消耗，需额外下载数 GB 模型）/ 云端 AssemblyAI / 两者都装（默认本地）；
- **AI 整理来源**：本机已登录的 Claude Code CLI，或 DeepSeek API Key；
- **是否接入 Memlog**：默认不接入，需要时再开启。

## 数据去哪里

- **本机目录**：录音、声纹、逐字稿和整理稿保存在 `~/Library/Application Support/Murmur/`。本地声纹识别必装；选择本地转写时音频与原文全部留在本机。
- **云端服务（仅按需外发）**：只有选择 AssemblyAI 转写时才会上传音频；只有手动点击 AI 整理时才会发送该条录音文字给所选服务。API Key 在 App 内输入，存于 macOS 钥匙串。
- **可选 [Memlog](https://github.com/HenryChen-CT/memlog) 同步**：开启后会索引已有和后续录音的文字、说话人、时间、整理稿及本地音频路径（音频本身不入库）；Agent 检索或 hook 注入的文字可能随对话发给该 Agent 使用的模型。不接入也可完全独立使用，停用不清除历史。

## 开发与许可

```bash
swift test --package-path app
python -m pytest -q pipeline/tests   # Python 3.12 + NumPy + pytest
scripts/build-app.sh                 # 仅构建到 build/，不替换已安装应用
```

源码采用 [MIT](LICENSE)，不附带模型、用户数据或第三方服务授权。安装时从 [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx/releases) 下载 Silero VAD、pyannote segmentation 3.0 和 3D-Speaker CAM++；本地转写另下载 [Qwen3-ASR](https://huggingface.co/mlx-community/Qwen3-ASR-1.7B-8bit) 与 [ForcedAligner](https://huggingface.co/mlx-community/Qwen3-ForcedAligner-0.6B-8bit)。各模型、依赖与云服务适用各自许可与条款。
