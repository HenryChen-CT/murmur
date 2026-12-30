import AppKit
import SwiftUI

/// 菜单栏弹窗：一个主操作（大录音按钮），下面是最近的录音。宽 300。
struct PopoverView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            if let banner = engineBanner { banner }
            if let banner = updateBanner { banner }
            recordSection
                .padding(.top, 18)
                .padding(.bottom, 14)
            Divider()
            recentSection
                .padding(.vertical, 8)
            Divider()
            footer
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
        }
        .frame(width: 300)
    }

    /// 转写引擎缺失时的提示：说明缺哪个路径，录音本身不受影响
    private var engineBanner: AnyView? {
        let missing = model.missingEngines
        guard !missing.isEmpty else { return nil }
        return AnyView(
            VStack(alignment: .leading, spacing: 3) {
                Label("转写引擎未就绪", systemImage: "exclamationmark.triangle.fill")
                    .font(.callout.weight(.medium)).foregroundStyle(.orange)
                Text("找不到：\(missing.joined(separator: "\n"))")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text("仍可录音，录音会保存，等引擎就绪后重试。").font(.caption).foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(Color.orange.opacity(0.12))
        )
    }

    private var updateBanner: AnyView? {
        if case .available(let update) = model.updater.state {
            return AnyView(
                HStack(spacing: 6) {
                    Label("有新版本 v\(update.version)", systemImage: "arrow.down.circle.fill")
                        .font(.caption.weight(.medium)).foregroundStyle(.blue)
                    Spacer()
                    Button("前往更新") {
                        model.requestedSettingsTab = .general
                        openWindow(id: "settings")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    .buttonStyle(.link).font(.caption)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.blue.opacity(0.1))
            )
        } else if model.updater.runtimeUpgradeNeeded {
            return AnyView(
                HStack(spacing: 6) {
                    Label("运行时需要补齐依赖", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.medium)).foregroundStyle(.orange)
                    Spacer()
                    Button("查看") {
                        model.requestedSettingsTab = .general
                        openWindow(id: "settings")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    .buttonStyle(.link).font(.caption)
                }
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.orange.opacity(0.1))
            )
        } else {
            return nil
        }
    }

    // MARK: 录音

    private var recordSection: some View {
        let recorder = model.recorder
        return VStack(spacing: 10) {
            RecordButton(recording: recorder.isRecording, level: recorder.level) {
                Task { await recorder.toggle() }
            }
            if case .recording(let started) = recorder.state {
                TimelineView(.periodic(from: started, by: 1)) { ctx in
                    Text(Format.clock(ctx.date.timeIntervalSince(started)))
                        .font(.system(size: 22, weight: .medium, design: .monospaced))
                }
                LevelMeter(levels: recorder.levels)
            } else {
                Text("点击开始录音 · ⌘⇧R").font(.callout).foregroundStyle(.secondary)
            }
            sourcePicker
            HStack(spacing: 14) {
                if model.config.audioSource.usesMic { deviceMenu }
                sensitivityMenu
            }
            if let hint = model.config.audioSource.echoHint {
                Label(hint, systemImage: "headphones").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).multilineTextAlignment(.leading)
            }
            if recorder.screenPermissionDenied {
                VStack(spacing: 4) {
                    Text("录系统声音需要「屏幕与系统音频录制」权限。授权后请重新打开 Murmur。")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    HStack(spacing: 10) {
                        Button("打开系统设置") { NSWorkspace.shared.open(ScreenPermission.settingsURL) }
                            .buttonStyle(.link).font(.caption)
                        Button("已经授权了，重启 Murmur") { relaunch() }
                            .buttonStyle(.link).font(.caption)
                    }
                }
                .padding(.horizontal, 16)
            }
            if let notice = recorder.deviceNotice {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange).padding(.horizontal, 16)
            }
            if let notice = recorder.captureNotice {
                Label(notice, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange).padding(.horizontal, 16)
                    .multilineTextAlignment(.leading)
            }
            if recorder.levelWarning {
                VStack(spacing: 4) {
                    Label("最近 30 秒声音很小，可能是输入音量太低", systemImage: "speaker.slash")
                        .font(.caption).foregroundStyle(.orange)
                    Button("打开声音设置") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!)
                    }
                    .buttonStyle(.link).font(.caption)
                }
                .padding(.horizontal, 16)
            }
            if recorder.permissionDenied {
                VStack(spacing: 4) {
                    Text("没有麦克风权限").font(.caption).foregroundStyle(.secondary)
                    Button("打开系统设置") { NSWorkspace.shared.open(MicPermission.settingsURL) }
                        .buttonStyle(.link).font(.caption)
                }
            }
            if let err = recorder.lastError {
                Text(err).font(.caption).foregroundStyle(.red).lineLimit(2).padding(.horizontal, 16)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var sourcePicker: some View {
        Picker("", selection: Binding(get: { model.config.audioSource }, set: { model.setAudioSource($0) })) {
            ForEach(AudioSource.allCases) { Text($0.shortLabel).tag($0) }
        }
        .pickerStyle(.segmented).labelsHidden()
        .padding(.horizontal, 20)
        .disabled(model.recorder.isRecording)
        .help(model.recorder.isRecording ? "录音中不能切换，下一次录音生效"
                                         : "\(model.config.audioSource.label)：\(model.config.audioSource.caption)")
    }

    private var deviceMenu: some View {
        Menu {
            Button { model.setInputDevice(nil) } label: {
                checked("跟随系统", model.config.inputDevice == nil)
            }
            Divider()
            ForEach(model.inputDevices) { d in
                Button { model.setInputDevice(d) } label: {
                    checked(d.name, model.config.inputDevice?.id == d.id)
                }
            }
        } label: {
            Label(model.inputDeviceLabel, systemImage: "mic").lineLimit(1).truncationMode(.middle)
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .frame(maxWidth: 170)
        .foregroundStyle(.secondary)
        .disabled(model.recorder.isRecording)
        .help(model.recorder.isRecording ? "录音中不能切换，下一次录音生效" : "选择录音设备")
    }

    private var sensitivityMenu: some View {
        Menu {
            Section("灵敏度（\(model.sensitivityDevice?.name ?? "麦克风")，下一次转写生效）") {
                ForEach(Sensitivity.presets) { p in
                    Button { model.setSensitivity(p) } label: {
                        checked("\(p.label) — \(p.caption)", model.currentSensitivity == p)
                    }
                }
            }
        } label: {
            Label(model.currentSensitivity.label, systemImage: "dial.medium")
                .font(.caption)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .foregroundStyle(.secondary)
        .help("语音检测灵敏度：越灵敏，远处和小声的话越能收进来")
    }

    // MARK: 最近

    private var recentSection: some View {
        let recent = model.recentRecordings()
        return VStack(alignment: .leading, spacing: 2) {
            Text("最近").font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.bottom, 2)
            if recent.isEmpty {
                Text("还没有录音 — 点上面的 ● 或按 ⌘⇧R 开始")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.vertical, 14)
            } else {
                ForEach(recent) { r in
                    RecordingRow(recording: r).padding(.horizontal, 8)
                }
            }
        }
    }

    // MARK: 底部

    private var footer: some View {
        HStack(spacing: 4) {
            Button {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            } label: { Label("打开 Murmur", systemImage: "macwindow") }
                .keyboardShortcut("o", modifiers: .command)
            Button { model.openTranscriptsFolder() } label: { Image(systemName: "folder") }
                .help("打开文稿文件夹")
            Menu {
                Toggle("录完自动转写", isOn: Binding(
                    get: { model.config.autoTranscribe }, set: { model.setAutoTranscribe($0) }))
                Divider()
                Section("录完自动转写用的引擎") {
                    ForEach(ASREngine.allCases) { e in
                        Button {
                            model.setDefaultEngine(e)
                        } label: { checked(e.label, model.config.asrEngine == e) }
                    }
                }
            } label: { Image(systemName: "text.bubble") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden)
                .help("录完自动转写（关掉后每条录音手动选本地 / 云端）")
            Spacer()
            Button {
                model.requestedSettingsTab = .general
                openWindow(id: "settings")
                NSApp.activate(ignoringOtherApps: true)
                Task { await model.updater.checkForUpdates() }
            } label: { Image(systemName: "arrow.triangle.2.circlepath") }
                .disabled(model.updater.isInProgress)
                .help("检查更新（v\(model.updater.currentVersion)）")
            Button {
                openWindow(id: "settings")
                NSApp.activate(ignoringOtherApps: true)
            } label: { Image(systemName: "gearshape") }
                .keyboardShortcut(",", modifiers: .command)
                .help("设置")
            Button("退出") { NSApp.terminate(nil) }
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    @ViewBuilder private func checked(_ text: String, _ on: Bool) -> some View {
        if on { Label(text, systemImage: "checkmark") } else { Text(text) }
    }

    /// 「屏幕与系统音频录制」授权后要重启 App 才生效：等进程退出后再打开同一个 App
    private func relaunch() {
        let path = Bundle.main.bundleURL.path
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 1; open \"\(path)\""]
        try? p.run()
        NSApp.terminate(nil)
    }
}

/// 64 pt 圆形主按钮。空闲：红色实心圆 + 麦克风；录音中：圆角方块停止图标 + 随音量起伏的红色光环。
struct RecordButton: View {
    let recording: Bool
    let level: Double
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            ZStack {
                if recording {
                    Circle()
                        .stroke(Color.red.opacity(0.35), lineWidth: 4)
                        .frame(width: 64, height: 64)
                        .scaleEffect(1.08 + 0.25 * level)
                        .animation(.easeOut(duration: 0.12), value: level)
                }
                Circle()
                    .fill(Color.red.gradient)
                    .frame(width: 64, height: 64)
                    .shadow(color: .red.opacity(hovering ? 0.45 : 0.25), radius: hovering ? 8 : 5, y: 2)
                if recording {
                    RoundedRectangle(cornerRadius: 5).fill(.white).frame(width: 22, height: 22)
                } else {
                    Image(systemName: "mic.fill").font(.system(size: 26, weight: .medium)).foregroundStyle(.white)
                }
            }
            .frame(width: 84, height: 84)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(recording ? "停止录音（⌘⇧R）" : "开始录音（⌘⇧R）")
        .accessibilityLabel(recording ? "停止录音" : "开始录音")
    }
}
