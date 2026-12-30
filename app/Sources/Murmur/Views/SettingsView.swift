import AppKit
import ServiceManagement
import SwiftUI

enum SettingsTab: String { case recording, transcription, cleanup, general }

/// 设置窗口：分四页，每页不长。改动马上保存；转写强度下一次转写生效，小声过滤马上重新归属。
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var loginItem = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var keyDraft = ""
    @State private var hasKey = false
    @State private var deepseekDraft = ""
    @State private var hasDeepSeekKey = false
    @State private var tab: SettingsTab

    static let generalTitle = "更新与通用"

    init(tab: SettingsTab = .recording) { _tab = State(initialValue: tab) }

    var body: some View {
        TabView(selection: $tab) {
            page { recordingSections }
                .tabItem { Text("录音") }.tag(SettingsTab.recording)
            page { transcriptionSections }
                .tabItem { Text("转写") }.tag(SettingsTab.transcription)
            page { cleanupSection }
                .tabItem { Text("整理稿") }.tag(SettingsTab.cleanup)
            page { generalSections }
                .tabItem { Text(SettingsView.generalTitle) }.tag(SettingsTab.general)
        }
        .padding(.top, 8)
        .frame(minWidth: 480, idealWidth: 480, minHeight: 380, idealHeight: 500)
        .onAppear { name = model.config.me; model.refreshInputDevices(); hasKey = model.hasCloudKey
                     hasDeepSeekKey = model.hasDeepSeekKey }
        .onDisappear { commitName() }
        .onChange(of: model.requestedSettingsTab, initial: true) { _, wanted in
            guard let wanted else { return }
            tab = wanted
            model.requestedSettingsTab = nil
        }
    }

    /// 内容放不下时 Form 自己滚动
    private func page(@ViewBuilder _ content: () -> some View) -> some View {
        Form { content() }.formStyle(.grouped)
    }

    @ViewBuilder
    private var recordingSections: some View {
            Section {
                Picker("音源", selection: Binding(get: { model.config.audioSource }, set: { model.setAudioSource($0) })) {
                    ForEach(AudioSource.allCases) { Text($0.label).tag($0) }
                }
                Text("\(model.config.audioSource.caption)。系统声音需要「屏幕与系统音频录制」权限。")
                    .font(.caption).foregroundStyle(.secondary)
                if let hint = model.config.audioSource.echoHint {
                    Text(hint).font(.caption).foregroundStyle(.secondary)
                }
                Picker("录音设备", selection: deviceBinding) {
                    Text("跟随系统").tag(String?.none)
                    ForEach(model.inputDevices) { Text($0.name).tag(String?.some($0.id)) }
                    if let d = model.config.inputDevice, !model.inputDevices.contains(where: { $0.id == d.id }) {
                        Text("\(d.name)（未连接）").tag(String?.some(d.id))
                    }
                }
                .disabled(!model.config.audioSource.usesMic)
                Toggle("全局快捷键 ⌘⇧R 开始 / 停止录音", isOn: Binding(
                    get: { model.config.hotkeyEnabled }, set: { model.setHotkeyEnabled($0) }))
                Toggle("登录时启动 Murmur", isOn: Binding(get: { loginItem }, set: { setLoginItem($0) }))
                if let loginError { Text(loginError).font(.caption).foregroundStyle(.red) }
            }
            Section {
                Toggle("会议用麦时提醒录音", isOn: Binding(
                    get: { model.config.micPromptEnabled }, set: { model.setMicPromptEnabled($0) }))
                    .disabled(!MicUsageMonitor.isSupported)
                Text(MicUsageMonitor.isSupported
                     ? "检测到常见会议软件或浏览器使用麦克风时弹出悬浮提醒，不包含微信。"
                     : "需要 macOS 14.2 或更新版本。")
                    .font(.caption).foregroundStyle(.secondary)
            }
    }

    @ViewBuilder
    private var transcriptionSections: some View {
            Section("识别引擎") {
                Picker("默认引擎", selection: Binding(get: { model.config.asrEngine }, set: { model.setDefaultEngine($0) })) {
                    ForEach(ASREngine.allCases) { Text($0.label).tag($0) }
                }
                Text("\(model.config.asrEngine.detail)。新录音用它；每条录音也可以右键「重新转写」单独选。")
                    .font(.caption).foregroundStyle(.secondary)
                if hasKey {
                    LabeledContent("AssemblyAI key") {
                        HStack {
                            Text("已保存在钥匙串").foregroundStyle(.secondary)
                            Button("删除", role: .destructive) { KeyStore.delete(); hasKey = model.hasCloudKey }
                        }
                    }
                } else {
                    HStack {
                        SecureField("AssemblyAI API key", text: $keyDraft)
                        Button("保存") {
                            if KeyStore.save(keyDraft) { keyDraft = "" }
                            hasKey = model.hasCloudKey
                        }.disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
                Text("云端识别会把音频上传到 AssemblyAI（按服务商标准收费），只在你选云端时才上传；说话人区分和起名仍在本机。key 保存在 macOS 钥匙串（服务名 Murmur-AssemblyAI）。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("转写") {
                Toggle(isOn: Binding(get: { model.config.autoTranscribe }, set: { model.setAutoTranscribe($0) })) {
                    Text("录完自动转写")
                    Text("关掉后在弹窗或文稿页手动开始。")
                }
                Picker(selection: Binding(get: { model.config.intensity }, set: { model.setIntensity($0) })) {
                    ForEach(Intensity.allCases) { Text($0.label).tag($0) }
                } label: {
                    Text("转写强度")
                    Text("\(model.config.intensity.caption)。下一次生效。")
                }
                Picker(selection: Binding(get: { model.config.quietDb }, set: { model.setQuietDb($0) })) {
                    ForEach(QuietFilter.options, id: \.self) { Text(QuietFilter.label($0)).tag($0) }
                } label: {
                    Text("小声过滤")
                    Text("太小声的句子不进文稿，对所有录音生效。")
                }
            }
    }

    @ViewBuilder
    private var cleanupSection: some View {
            Section {
                Picker("大模型", selection: Binding(get: { model.config.cleanupProvider }, set: { model.setCleanupProvider($0) })) {
                    ForEach(CleanupProvider.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Text("\(model.config.cleanupProvider.detail)。只在你点「整理」时才发送这一条录音的文字。")
                    .font(.caption).foregroundStyle(.secondary)
                if model.config.cleanupProvider == .deepseek {
                    if hasDeepSeekKey {
                        LabeledContent("DeepSeek key") {
                            HStack {
                                Text("已保存在钥匙串").foregroundStyle(.secondary)
                                Button("删除", role: .destructive) {
                                    KeyStore.delete(service: KeyStore.deepseek); hasDeepSeekKey = model.hasDeepSeekKey
                                }
                            }
                        }
                    } else {
                        HStack {
                            SecureField("DeepSeek API key（sk-…）", text: $deepseekDraft)
                            Button("保存") {
                                if KeyStore.save(deepseekDraft, service: KeyStore.deepseek) { deepseekDraft = "" }
                                hasDeepSeekKey = model.hasDeepSeekKey
                            }.disabled(deepseekDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                    Text("key 保存在 macOS 钥匙串（服务名 Murmur-DeepSeek），在 platform.deepseek.com 申请。")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if AppConfig.hasMemlog() {
                    Toggle("参考本机 memlog 术语表", isOn: Binding(
                        get: { model.config.useMemlogGlossary }, set: { model.setUseMemlogGlossary($0) }))
                    Text("整理前从本机 memlog 提取常用术语与同事名字，帮大模型纠正同音错词。只传词条，不传聊天原文。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
    }

    @ViewBuilder
    private var generalSections: some View {
            Section("我") {
                TextField("我的名字", text: $name, prompt: Text("你的名字"))
                    .onSubmit { commitName() }
                Text("文稿里你说的话会用这个名字；回车保存。").font(.caption).foregroundStyle(.secondary)
            }
            Section("数据") {
                LabeledContent("位置") {
                    Text(model.config.home.path).font(.caption).textSelection(.enabled).foregroundStyle(.secondary)
                }
                Button("在访达中显示") { model.revealDataFolder() }
                Text("文件保存在本机。云端转写发送音频，AI 整理发送文字。").font(.caption).foregroundStyle(.secondary)
            }
            updateSection
    }

    private var deviceBinding: Binding<String?> {
        Binding(
            get: { model.config.inputDevice?.id },
            set: { id in model.setInputDevice(id.flatMap { id in model.inputDevices.first { $0.id == id } }) })
    }

    private func commitName() {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, n != model.config.me else { return }
        Task { await model.setMe(n) }
    }

    private func setLoginItem(_ on: Bool) {
        loginError = nil
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            loginError = "设置失败：\(error.localizedDescription)（需要把 Murmur 放进「应用程序」文件夹）"
        }
        loginItem = SMAppService.mainApp.status == .enabled
    }

    @ViewBuilder
    private var updateSection: some View {
        let updater = model.updater
        Section("更新") {
            LabeledContent("当前版本") {
                HStack(spacing: 8) {
                    Text("v\(updater.currentVersion)").foregroundStyle(.secondary)
                    Button("检查更新") { Task { await updater.checkForUpdates() } }
                        .disabled(updater.isInProgress)
                }
            }

            if updater.runtimeUpgradeNeeded {
                VStack(alignment: .leading, spacing: 4) {
                    Label("外部 Python 运行时需要补齐依赖", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.medium)).foregroundStyle(.orange)
                    Text("新版要求运行时版本 v\(updater.currentRuntimeVersion)（当前已安装 v\(model.config.installedRuntimeVersion)）。请退出 Murmur 后按项目安装说明补齐运行时（源码安装可运行 scripts/setup.py；不会删除录音与配置）。")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("打开安装说明") {
                        NSWorkspace.shared.open(URL(string: "https://github.com/HenryChen-CT/murmur/blob/main/AGENT_INSTALL.md")!)
                    }
                    .buttonStyle(.link).font(.caption)
                }
            }

            if let rollback = updater.postUpdateError {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .top) {
                        Label(
                            "刚才更新到 v\(rollback.targetVersion) 失败（原因：\(rollback.reason)），已自动还原到当前版本 v\(updater.currentVersion)",
                            systemImage: "exclamationmark.triangle.fill"
                        )
                        .font(.callout.weight(.medium)).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("关闭") { updater.dismissPostUpdateError() }
                            .buttonStyle(.link).font(.caption)
                    }
                    HStack(spacing: 8) {
                        Button("重试更新") {
                            updater.dismissPostUpdateError()
                            Task { await updater.checkForUpdates() }
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                        .disabled(updater.isInProgress)
                        Button("查看发布页") {
                            NSWorkspace.shared.open(UpdateChecker.releasesPageURL)
                        }
                        .buttonStyle(.link).font(.caption)
                    }
                }
            }

            if let notice = updater.postUpdateNotice {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Label("已从 v\(notice.previousVersion) 更新到 v\(notice.newVersion)", systemImage: "checkmark.circle.fill")
                            .font(.callout.weight(.medium)).foregroundStyle(.green)
                        Spacer()
                        Button("知道了") { updater.dismissPostUpdateNotice() }
                            .buttonStyle(.link).font(.caption)
                    }
                    Text("旧版备份保存在：\(notice.backupPath)")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    if notice.sourceCheckoutDetected {
                        Text("提示：本机仍保留有源码目录，如后续用源码重编请先 git pull，以免把刚更新的新版覆盖回去。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            switch updater.state {
            case .idle:
                Text("点击「检查更新」从 GitHub Releases 检查最新版本。不会触碰录音、配置与外部 Python 环境。")
                    .font(.caption).foregroundStyle(.secondary)
            case .checking:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在检查最新版本…").font(.caption).foregroundStyle(.secondary)
                }
            case .upToDate(let current):
                Text("当前 v\(current) 已是最新版本。").font(.caption).foregroundStyle(.secondary)
            case .available(let update):
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("发现新版本 v\(update.version)").font(.callout.weight(.medium))
                        Spacer()
                        Button("查看发布页") { NSWorkspace.shared.open(update.releaseUrl) }
                            .buttonStyle(.link).font(.caption)
                        Button("一键更新") { updater.requestUpdateConfirmation(update) }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                    }
                    if !update.releaseNotes.isEmpty {
                        Text(update.releaseNotes.prefix(320))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            case .confirmingUpdate(let update):
                VStack(alignment: .leading, spacing: 6) {
                    Text("确认更新到 v\(update.version)").font(.callout.weight(.medium))
                    Text("更新将自动备份当前版本、短暂退出并重启 Murmur；若新版启动失败会自动回滚，配置与录音数据不受影响。")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("确认更新") { Task { await updater.startUpdate(update) } }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                        Button("取消") { updater.cancelUpdateConfirmation() }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
            case .blockedByHardCheck(let update, let blocks):
                VStack(alignment: .leading, spacing: 4) {
                    Label("暂时无法更新到 v\(update.version)", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.weight(.medium)).foregroundStyle(.orange)
                    ForEach(blocks.indices, id: \.self) { i in
                        Text("• \(blocks[i].message)").font(.caption).foregroundStyle(.secondary)
                    }
                }
            case .blockedByModifications(let update, let report):
                VStack(alignment: .leading, spacing: 6) {
                    Label("检测到本地改动，已暂停自动覆盖", systemImage: "exclamationmark.shield.fill")
                        .font(.callout.weight(.medium)).foregroundStyle(.orange)
                    ForEach(report.modifications) { mod in
                        Text("• \(mod.summary)").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("若继续更新，当前版本会先完整备份到：\(report.backupURL.path)")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    HStack(spacing: 8) {
                        Button("备份旧版后强行更新") {
                            Task { await updater.startUpdate(update, forceAfterBackup: true) }
                        }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                        Button("查看发布页") { NSWorkspace.shared.open(update.releaseUrl) }
                            .buttonStyle(.link).font(.caption)
                    }
                }
            case .downloading(let update, let progress):
                VStack(alignment: .leading, spacing: 4) {
                    if let fraction = progress.fraction {
                        ProgressView(value: fraction)
                            .progressViewStyle(.linear)
                    } else {
                        ProgressView()
                            .progressViewStyle(.linear)
                    }
                    Text("正在下载 v\(update.version)：\(progress.detailText)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            case .verifying(let update):
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在校验 v\(update.version) 安装包（SHA-256）…")
                        .font(.caption).foregroundStyle(.secondary)
                }
            case .unpackingAndResigning(let update):
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在解压并重新签名 v\(update.version)…")
                        .font(.caption).foregroundStyle(.secondary)
                }
            case .installing(let update):
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在备份旧版并重启到 v\(update.version)…")
                        .font(.caption).foregroundStyle(.secondary)
                }
            case .failed(let msg):
                VStack(alignment: .leading, spacing: 4) {
                    Text(msg).font(.caption).foregroundStyle(.red)
                    Button("前往 GitHub Releases 页面") {
                        NSWorkspace.shared.open(UpdateChecker.releasesPageURL)
                    }
                    .buttonStyle(.link).font(.caption)
                }
            }
        }
    }
}
