# Murmur 安装指南（给 Agent）

这是源码安装，不是预签名的 DMG。先读完再执行。按用户的语言沟通，未经同意不录音、不发送文件、不启用同步。不要把用户的密钥、录音、转写或声纹写进对话或仓库。

## 1. 先问选择

- 转写：`none` 先录音、`cloud` AssemblyAI（音频会上传，可能收费）、`local` 本地 Qwen（额外下载数 GB）、`both` 两者（默认本地）。不要替用户决定是否下载大模型。`none` 和 `cloud` 初装关闭自动转写；`local` 和 `both` 开启本地自动转写。四种都安装本地语音检测、说话人分离、声纹识别，模型约 31 MB，另需 Python 环境及 FFmpeg。
- **必选 AI 整理来源**：`claude` 使用用户已登录的 Claude Code CLI，或 `deepseek` 使用用户自己的 DeepSeek API Key。只有手动整理才会向选定服务发送转写文本，可能产生费用。没有账号时可安装，但必须报告尚未配置，不能擅自换服务。不能以安装选择代替首次发送确认。
- 是否接入 Memlog？默认不接入。若从 Memlog 安装指南跳转过来，完成后回到原来的目录，不要循环安装。

## 2. 检查环境

在 Murmur 仓库根目录运行 `uname -m; sw_vers -productVersion; swift --version; command -v uv; command -v ffmpeg; df -h .`。目标是 Apple Silicon、macOS 14+，Swift 6 与匹配的 macOS SDK。本地转写还要求当前 MLX 支持该系统；先确认有数 GB 空间和可用网络。缺工具时征得同意再安装，例如 `xcode-select --install` 或已有 Homebrew 时 `brew install uv ffmpeg`。不自动提升权限。

先检查 `/Applications/Murmur.app` 和 `~/Library/Application Support/Murmur` 是否已有旧版。升级先让用户结束录音、退出并备份。已有非本安装器管理的数据时停下，不覆盖、不导入其他 App 的文件。正式安装不要设置 `MURMUR_HOME`，以免和 Finder 启动的 App 用不同目录。

## 3. 安装与验证

如选择 Claude，先检查 `command -v claude` 和 `claude --version`；未安装时请用户按 [官方说明](https://code.claude.com/docs/en/setup) 安装登录。让用户亲自操作账号。下列是示例，**必须用第 1 步的实际选择替换两个参数**：

```sh
uv run --no-project --python 3.12 python -I scripts/setup.py --asr cloud --cleanup deepseek
```

脚本安装独立 Python 环境，下载并核验三个 ONNX 文件，用合成静音测试。选本地时还会从 Hugging Face 获取并加载两个 Qwen 模型。等待成功再执行：

```sh
scripts/install.sh
codesign --verify --strict /Applications/Murmur.app
```

脚本本地编译、签名并打开菜单栏 App。遇到已有 App 时不要代答覆盖。下载失败先核对网络和可用空间，哈希不匹配则停止，不关闭校验。构建失败先核对 `xcode-select -p` 与 Swift 版本，不要修改系统安全设置。安装后补装本地模型：退出 App，重跑 `setup.py --asr both --cleanup <原来的来源>`（通过上面的 uv 命令），再打开 App。重跑会按所选模式重设默认引擎及自动转写，不删除已装的模型。

## 4. 用户操作

1. 在设置中填写自己的名字。由用户在系统弹窗里授权麦克风；录系统声音时还需要屏幕与系统音频录制权限，授权后可能需要重开 App。
2. 使用 AssemblyAI 或 DeepSeek 时，由用户在 App 设置里填写对应 Key，保存在 macOS 钥匙串。不要在终端或聊天中索取 Key。核对整理来源，后续可在设置里切换。
3. 先取得参与人同意，请用户只用无敏感内容的短测试录音验收。仅录音模式验证播放；本地模式验证文字；云端识别需要用户确认音频外发，整理需要另行确认文字外发。用户拒绝则跳过，不能把未测试的步骤报为成功。
4. 若用户明确要求接入，按 [Memlog 的 Murmur 章节](https://github.com/HenryChen-CT/memlog/blob/main/AGENT_INSTALL.md#可选murmur) 操作。没有 `plugins/murmur/manifest.toml` 时说明版本不匹配，先询问是否更新。同步范围是全部已有和后续录音文本，不是只同步一条。确认可检索前不要宣称已接入。

最后报告已安装的运行环境、默认转写方式、整理来源、权限和同步状态，以及未验证项。升级或移除 App 不会自动删除本机录音、模型、钥匙串项目或已同步到 Memlog 的记录；禁止擅自清除。
