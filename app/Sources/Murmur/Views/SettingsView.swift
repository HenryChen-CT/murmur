import AppKit
import ServiceManagement
import SwiftUI

/// 设置窗口：录音、转写、数据三组。改动马上保存；转写强度下一次转写生效，小声过滤马上重新归属。
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var loginItem = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    @State private var keyDraft = ""
    @State private var hasKey = false
    @State private var deepseekDraft = ""
    @State private var hasDeepSeekKey = false

    var body: some View {
        Form {
            Section("录音") {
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
            Section("整理稿") {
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
            Section("转写") {
                Toggle("录完自动转写", isOn: Binding(
                    get: { model.config.autoTranscribe }, set: { model.setAutoTranscribe($0) }))
                Text("关掉后，录完先不转写；在弹窗或文稿页点「开始转写」，当时再选本地还是云端。")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("转写强度", selection: Binding(get: { model.config.intensity }, set: { model.setIntensity($0) })) {
                    ForEach(Intensity.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                Text("\(model.config.intensity.caption)。下一次转写生效。").font(.caption).foregroundStyle(.secondary)
                Picker("小声过滤", selection: Binding(get: { model.config.quietDb }, set: { model.setQuietDb($0) })) {
                    ForEach(QuietFilter.options, id: \.self) { Text(QuietFilter.label($0)).tag($0) }
                }
                Text("太小声的句子（比如远处别人的话）不进文稿。改后马上对所有录音重新生效。")
                    .font(.caption).foregroundStyle(.secondary)
            }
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
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { name = model.config.me; model.refreshInputDevices(); hasKey = model.hasCloudKey
                     hasDeepSeekKey = model.hasDeepSeekKey }
        .onDisappear { commitName() }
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
}
