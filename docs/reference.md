# Murmur 配置、目录与运维参考

[English](reference.en.md) | 中文 | [返回首页](../README.md)

本页汇总 Murmur 的 `config.json` 配置键、本机目录布局、音频与转写管线参数、构建签名与权限排查，以及应用内一键安全更新机制。

---

## 1. 本机目录布局

默认根目录为 `~/Library/Application Support/Murmur/`（测试或隔离环境可通过环境变量 `MURMUR_HOME` 指定；正式使用请勿设置 `MURMUR_HOME`，以免与 Finder 启动的 App 使用不同目录）。

| 路径 | 用途 |
|---|---|
| `config.json` | App 与 Python 管线共用的配置文件（未知键原样保留） |
| `murmur.sqlite` | 录音元数据、短编号（`#14`）、逐句原文、说话人与声纹向量 |
| `recordings/` | 录音文件（录音中流式写 `.aac` 分段，停录后无损转封装为 `.m4a`） |
| `work/<recording_id>/` | 转写与整理中间产物及 Markdown 整理稿 |
| `models/audio/` | 本机声纹与语音检测 ONNX 模型（约 31 MB）：Silero VAD、pyannote segmentation 3.0、3D-Speaker CAM++ |
| `runtime/audio/venv/` | 独立的音频/声纹 Python 3.12 虚拟环境（`sherpa-onnx`、`soundfile`、`numpy`） |
| `engines/qwen3-asr/` | 可选的本地 `Qwen3-ASR` 独立虚拟环境（`mlx-audio`）与 Hugging Face 模型缓存（`hf/hub/`） |
| `backups/` | 应用内更新时自动保留的旧版 `.app` 备份（`Murmur-<oldVersion>-<timestamp>.app`） |
| `last-update.json` / `last-update-error.json` | 更新器写入的最近一次更新结果或失败恢复记录 |

钥匙串条目（macOS Keychain，不写入 `config.json`）：
- `Murmur-AssemblyAI`：AssemblyAI 云端识别 API Key
- `Murmur-DeepSeek`：DeepSeek AI 整理 API Key

---

## 2. `config.json` 配置键参考

大多数常用项可直接在设置窗口修改；高级参数（如按设备调整 VAD 阈值、修改模型名或上下文提示词）可直接编辑 `config.json`。

| 键名 | 默认值 | 说明 |
|---|---|---|
| `me` | `"我"` | 逐字稿中你本人的显示名称 |
| `audio_source` | `"mic"` | 音源：`mic`（麦克风）/ `system`（系统声音）/ `both`（双轨混录） |
| `input_device` / `input_device_name` | 跟随系统 | 指定录音输入设备 ID 与名称 |
| `hotkey_enabled` | `true` | 全局快捷键 **⌘⇧R** 开始 / 停止录音 |
| `asr_engine` | `"local"` | 默认识别引擎：`local`（Qwen3-ASR）或 `assemblyai`；单条录音可右键单独切换 |
| `auto_transcribe` | `true` | 录完后自动转写（`setup.py --asr none/cloud` 初装时默认关闭） |
| `intensity` | `"balanced"` | 本地转写强度：`fast`（全速）/ `balanced`（均衡，稍让前台）/ `quiet`（后台低打扰） |
| `quiet_db` | `25` | 小声过滤阈值（低于响亮说话多少 dB 的句子丢弃）；`null` 表示不过滤 |
| `vad_threshold` | `{}`（回落 `0.25`） | 按设备 ID 覆盖 Silero VAD 灵敏度，越小越灵敏（如 `{"<device_id>": 0.2}`） |
| `asr_prompt` | 中文技术讨论提示词 | 给 Qwen3-ASR 的上下文提示（勿放人名，避免幻觉插入）；设为空字符串 `""` 关闭 |
| `cleanup_provider` | `"claude"` | AI 整理来源：`claude`（本机 Claude Code CLI）或 `deepseek`（DeepSeek API） |
| `cleanup_model` / `deepseek_model` | `"claude-opus-5-5"` / `"deepseek-chat"` | 分别覆盖 Claude CLI 与 DeepSeek 使用的模型名 |
| `use_memlog_glossary` | `true` | 整理前是否调用本机 `memlog glossary` 获取高频术语与同事名（仅传词条，未装 memlog 自动跳过） |
| `local_asr_installed` | `false` / `true` | 由 `scripts/setup.py` 写入，标记是否已安装本地 Qwen3-ASR 环境 |
| `runtime_version` | `1` | 外部 Python 运行时版本，用于更新器判断是否需提示重跑 `setup.py` |
| `ffmpeg` / `claude_binary` | 自动探测 | 显式指定 `ffmpeg` 或 `claude` 可执行文件路径 |

---

## 3. 录音防丢、转写与两遍整理管线

### 录音与崩溃恢复
- 录音过程使用 `LiveAudioFile` 边录边写 **ADTS 封装的 `.aac`**（每帧自带头），避免 `.m4a` 未关闭时整条损坏。
- 写盘失败时自动开启新分段（`rec-x.2.aac`、`rec-x.3.aac`…）继续录，不中断整场会议。
- 停录后在后台将分段首尾拼接并无损转封装为 `.m4a`（不重编码，1 小时录音约 1–2 秒）；转封装异常时保留 `.aac` 文件不丢数据。

### 本地转写与声纹
- 必装音频管线（约 31 MB）：`Silero VAD` 切分语音 → `pyannote segmentation 3.0` 分离说话人 → `3D-Speaker CAM++` 提取声纹并与本地声纹库匹配。
- 默认本地转写：`mlx-community/Qwen3-ASR-1.7B-8bit` + `mlx-community/Qwen3-ForcedAligner-0.6B-8bit` 字级时间对齐；单条录音支持切换更细粒度切分或切云端 **AssemblyAI** 重转。
- 人工修改逐字稿后，重新识别说话人会保留人工编辑内容。

### 两遍术语表 AI 整理
仅在用户手动点击整理时运行：
1. **Pass 1（术语预扫描）**：抽样转写稿（最多 18,000 字），结合可选的本机 `memlog glossary`（`{terms, people}`，不含聊天原文），提取本场主题、专有名词与同音错词映射（如 `里迪斯 → Redis`）。
2. **Pass 2（分块清洗 + 写纪要）**：按每块 5,000 字带上下文衔接，去掉口水词、合并同说话人连续碎段、将接话头的「未知」归位主讲人，最终生成含主题、一句话概括、要点、决定/结论与待办的 Markdown 纪要。

---

## 4. 构建、稳定签名与权限排查

### 从源码构建与测试

```bash
swift test --package-path app
python -m pytest -q pipeline/tests
scripts/build-app.sh                 # 输出到 build/Murmur.app（不覆盖 /Applications）
scripts/install.sh                   # 编译并交互确认安装到 /Applications/Murmur.app
```

### 为什么重编/升级不会掉权限
`scripts/build-app.sh` 使用固定 Bundle ID 的 designated requirement 进行 ad-hoc 签名：

```sh
codesign --force --deep --sign - --identifier "org.murmurapp.desktop" \
  -r='designated => identifier "org.murmurapp.desktop"' build/Murmur.app
```

macOS 的 TCC（麦克风、屏幕与系统音频录制）会绑定到该 requirement，因此后续重新编译或一键更新后无需反复重新授权。

### 常见权限与环境排查
- **录不到系统声音**：打开「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」，确认已勾选 Murmur 并重启 App。
- **提示找不到 `uv` / `ffmpeg`**：使用 Homebrew 安装 `brew install uv ffmpeg`，或将路径写入 `config.json` 的 `"ffmpeg"` 键。
- **补装本地 Qwen3-ASR 模型**：退出 Murmur 后运行：
  ```sh
  uv run --no-project --python 3.12 python -I scripts/setup.py --asr both --cleanup <claude|deepseek>
  ```
  不会删除已有录音或声纹库。

---

## 5. 应用内一键安全更新机制

官方 Release 包内置 `Contents/Resources/update-manifest.json`，并在 GitHub Releases 附带 `update-meta.json` 与 `SHA256SUMS.txt`：

1. **更新前体检（Preflight）**：
   - 硬阻断条件：正在录音/封装音频、管线任务运行中、非 `.app` 运行、目标目录不可写、macOS 版本低于 `min_macos`。
   - 本地改动提示：对比 `update-manifest.json` 校验 `pipeline/` 哈希、检查 `CFBundleIdentifier` 与签名身份，发现自定义改动时先提示确认，不静默覆盖。
2. **校验与替换**：流式校验下载包的 SHA-256，把旧版备份到 `<MURMUR_HOME>/backups/`，再由独立 helper 完成替换并拉起新版。
3. **失败自动恢复**：替换或启动异常时自动恢复备份并写入 `last-update-error.json`，下次打开弹出说明。
4. **运行时版本检查**：若新版提高了 `runtime_version`，更新完成后会提醒重新执行一次 `scripts/setup.py`。
