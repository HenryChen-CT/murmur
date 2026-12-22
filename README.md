<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/banner-zh-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/media/banner-zh-light.svg">
    <img alt="Murmur — 录下来、认出谁在说、随时查回当时怎么定的。" src="docs/media/banner-zh-light.svg" width="960">
  </picture>
</p>

<p align="center">
  <a href="README.en.md">English</a> · <strong>中文</strong> ·
  <a href="#快速安装">快速安装</a> ·
  <a href="#架构与开发">架构与开发</a> ·
  <a href="docs/reference.md">配置与参考</a> ·
  <a href="CHANGELOG.md">更新记录</a>
</p>

<p align="center">
  <strong>Murmur</strong> 是一个开源、本地优先的 macOS 菜单栏会议录音与转写工具（Apple Silicon）。<br>
  无需虚拟声卡一键混录麦克风与系统声音，本机完成声纹说话人识别与 Qwen3-ASR 转写，按需生成两遍术语表 AI 整理稿，并可随时按关键词查回当时怎么定的。
</p>

<p align="center">
  <img alt="Murmur 流程演示（合成界面示意）：录音、本地转写、两遍术语表整理与跨录音搜索" src="docs/media/murmur-demo.gif" width="820">
</p>

---

## 开完一场会，把结论和原声一起留下来

一场 30 分钟的评审会刚结束：会上口头敲定了限流阈值、降级交互和灰度时间，没人来得及逐字记笔记。三天后开发和 QA 对降级超时是 2 秒还是 5 秒记混了——不用凭印象猜，也不用拖半小时录音进度条。

按下 **⌘⇧R** 停录后，Murmur 在本机自动分出说话人并产出带时间戳的逐字稿；需要纪要时点一下整理，AI 先扫描本场术语表（把同音错词「里迪斯」纠回 `Redis`），再输出要点、结论和待办（*以下为虚构会议示例，与上方合成演示图一致*）：

> **录音 `#14` · Checkout 限流方案评审（28:15 · 本地 Qwen3）**
> - **14:06 · PM** — 这次大促峰值按 3000 QPS 准备，Checkout 接口不能再出现雪崩。
> - **14:12 · 后端** — 网关层上 Redis 令牌桶，下游超过 2 秒就触发熔断降级。
> - **14:18 · 设计** — 触发降级时展示排队页，购物车商品状态保留不清空。
> - **14:24 · QA** — 周三跑全链路压测验收，通过后周四上午切 10% 灰度。
>
> 之后随时在 App 里搜 `熔断`，直接跳到 `14:12` 点一下播原声；如果接了 [memlog](https://github.com/HenryChen-CT/memlog)，也可以直接问编程 Agent：`看下录音 #14 里 Checkout 限流定了什么阈值和降级方案？`

### 核心优势

- **本地优先、零 token 消耗，单条可随时切云端**：语音检测、说话人分离、声纹匹配和 `Qwen3-ASR 1.7B` 转写默认全在 Apple Silicon 本机运行，音频与原文不出本机、零 API 费用；遇到高难度或外语录音，可右键单条切换云端 **AssemblyAI** 重新转写。
- **系统声音 + 麦克风双轨混录，不依赖虚拟声卡**：用 macOS 原生 `ScreenCaptureKit` 采集线上会议声音，同时录制本机麦克风，省去安装配置 BlackHole 等虚拟声卡的折腾，全局快捷键 **⌘⇧R** 一键启停。
- **本地声纹识别说话人，越用越准**：基于 `Silero VAD` + `pyannote 3.0` + `3D-Speaker CAM++` 区分说话人；给说话人起名后声纹自动入库，下次开会直接认出是谁，改名还会自动同步已有整理稿的说话人标题，不额外消耗 AI 额度。
- **两遍术语表 AI 整理，防专有名词翻车**：不会对每条录音自动烧 token，只在你点击整理时调用 **Claude Code CLI** 或 **DeepSeek**——第一遍先做本场术语预扫描（可选参考本机 `memlog glossary`，只传词条不传聊天原文）纠正同音错词，第二遍合并碎段、归位「未知」说话人并生成要点、结论与待办。
- **ADTS 分段防丢保护**：边录边写逐帧自封的 `.aac` 分段，写盘异常自动切新分段续录，即便 App 崩溃或断电已录部分仍可恢复；停录后 1–2 秒无损转封装为 `.m4a`。
- **稳定签名与应用内一键安全更新**：构建时以固定 Bundle ID 签名，重装或升级后不丢 macOS 权限；内置更新器支持 SHA-256 校验、更新前体检与异常自动恢复旧版。

> **环境要求**：**Apple Silicon Mac**、**macOS 14+**。

---

## 快速安装

### 官方发行包（推荐，支持应用内一键更新）

从 [GitHub Releases](https://github.com/HenryChen-CT/murmur/releases) 下载最新预编译包（当前 `v0.2.2`）并校验 `SHA256SUMS.txt`：

```bash
VERSION=0.2.2
shasum -a 256 -c SHA256SUMS.txt --ignore-missing
ditto -x -k "Murmur-${VERSION}-arm64.app.zip" /Applications/
```

#### 让你的 Agent 自动配置运行环境（推荐）

首次安装还需要初始化本机声纹模型（约 31 MB）及可选的本地 `Qwen3-ASR` 模型。在仓库目录或下载目录打开 **Claude Code**、**Cursor** 或 **Codex**，对它说：

> 请帮我安装并配置 https://github.com/HenryChen-CT/murmur ，按 `AGENT_INSTALL.md` 先询问我的转写方式（本地 / 云端 / 两者）和 AI 整理来源（Claude / DeepSeek），再执行安装，不要替我同意上传或同步。

Agent 会按 [AGENT_INSTALL.md](AGENT_INSTALL.md) 检查环境、询问你的选择并执行 `scripts/setup.py`，遇到权限弹窗和填写 API Key 等需要你本人操作的步骤会停下来等你。

<details>
<summary>手动初始化运行环境（或从源码构建）</summary>

需要 `uv` 与 `ffmpeg`（如 `brew install uv ffmpeg`），从源码构建另需 Swift 6：

```bash
git clone https://github.com/HenryChen-CT/murmur.git && cd murmur

# 1) 安装独立 Python 运行时与声纹模型；按需替换 --asr (none|cloud|local|both) 与 --cleanup (claude|deepseek)
uv run --no-project --python 3.12 python -I scripts/setup.py --asr local --cleanup claude

# 2) 若未使用 Release 预编译包，可本地编译并安装到 /Applications/Murmur.app
scripts/install.sh
codesign --verify --strict /Applications/Murmur.app
```

</details>

<details>
<summary>从旧版（0.1 源码安装）平滑过渡到 Release 一键更新</summary>

1. 结束当前录音并退出旧版 Murmur（录音数据库、声纹与配置保存在 `~/Library/Application Support/Murmur/`，不会丢失）。
2. 从 [GitHub Releases](https://github.com/HenryChen-CT/murmur/releases) 下载最新 `Murmur-0.2.2-arm64.app.zip` 解压替换 `/Applications/Murmur.app`（或在设置里点「检查更新」；0.1 早期版缺少 `update-manifest.json` 时的首次提示属正常）。
3. 打开新版后，后续升级可直接在设置页一键完成。

</details>

---

## 现有能力 vs. 可扩展空间

| 层次 | 已内置（开箱即用） | 可扩展工作流 |
|---|---|---|
| **采集与防丢** | 菜单栏与全局快捷键 **⌘⇧R**、麦克风 / 系统声音 / 双轨混录、ADTS 分段防崩溃写入、无损 `.m4a` 封装。 | 接入外接会议麦 / 会议室音频设备，并在 `config.json` 按设备定制 VAD 灵敏度。 |
| **转写与声纹** | 本地 `Silero VAD` + `pyannote 3.0` + `CAM++` 声纹库、本地 `Qwen3-ASR 1.7B`（MLX）、单条切换 **AssemblyAI** 云端重转、人工修稿保留、小声过滤。 | 自定义 `asr_prompt` 上下文提示词或更换兼容的 MLX 模型仓库。 |
| **整理与检索** | 两遍术语表 AI 整理（Claude Code CLI / DeepSeek）、App 内跨录音全文搜索、点句播放原声、短编号（如 `#14`）、标准 Markdown 整理稿。 | 接入 [memlog](https://github.com/HenryChen-CT/memlog) 让 Claude Code / Cursor / Codex 按 `#14` 跨来源检索会议记忆；开启 `memlog glossary` 反哺术语纠错；把 Markdown 整理稿归档到 Obsidian / Notion 或用脚本读本地 SQLite。 |

---

## 架构与开发

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/architecture-zh-dark.svg">
    <source media="(prefers-color-scheme: light)" srcset="docs/media/architecture-zh-light.svg">
    <img alt="Murmur 本地优先录音、转写与整理架构图" src="docs/media/architecture-zh-light.svg" width="960">
  </picture>
</p>

```bash
swift test --package-path app        # Swift 端单测（录音、配置、更新器、数据库）
python -m pytest -q pipeline/tests   # Python 管线单测（需 Python 3.12 + NumPy + pytest）
scripts/build-app.sh                 # 仅构建到 build/Murmur.app，不替换已安装应用
```

---

## 隐私边界与参考文档

- **本机数据**：录音、声纹、SQLite 逐字稿与 Markdown 整理稿保存在 `~/Library/Application Support/Murmur/`；默认本地转写时音频与文字不出本机。
- **按需外发**：仅当你为某条录音选择 **AssemblyAI** 时上传该条音频；仅当你手动点击 **整理** 时发送该条逐字稿文字给 Claude Code 或 DeepSeek。API Key 仅保存在 macOS 钥匙串。
- **macOS 权限**：录制麦克风需「麦克风」权限；录制系统声音需「屏幕与系统音频录制」权限（仅采集音频流，画面压至 2×2 像素丢弃）。
- **可选 memlog 同步**：默认关闭，不接入可完全独立使用；开启后仅索引文字、说话人、时间、整理稿与本地音频路径，音频本身不入库。

### 文档导航

- **配置项、目录结构、构建签名、权限排查与一键更新机制**：[`docs/reference.md`](docs/reference.md)
- **完整 Agent 安装手册**：[`AGENT_INSTALL.md`](AGENT_INSTALL.md)
- **版本更新记录**：[`CHANGELOG.md`](CHANGELOG.md)

## License

源码采用 [MIT](LICENSE)，不附带模型、用户数据或第三方服务授权。安装脚本会下载 [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx/releases) 的 Silero VAD、pyannote segmentation 3.0 与 3D-Speaker CAM++；选择本地转写时另下载 [Qwen3-ASR](https://huggingface.co/mlx-community/Qwen3-ASR-1.7B-8bit) 与 [ForcedAligner](https://huggingface.co/mlx-community/Qwen3-ForcedAligner-0.6B-8bit)。各模型与云服务适用各自许可条款。
