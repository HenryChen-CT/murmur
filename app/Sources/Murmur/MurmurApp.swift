import AppKit
import SwiftUI

@main
struct MurmurApp: App {
    @State private var model: AppModel

    init() {
        let m = AppModel()
        _model = State(initialValue: m)
        m.start()
        let env = ProcessInfo.processInfo.environment
        // 开发用：MURMUR_SELFTEST=mic|system|both：录 6 秒（用临时 MURMUR_HOME）、打印结果后退出。系统声音需要屏幕录制权限
        if let spec = env["MURMUR_SELFTEST"], let source = AudioSource(rawValue: spec) {
            Task { @MainActor in
                m.recorder.preferredSource = source
                guard !source.usesSystem || ScreenPermission.ensure() else {
                    print("SELFTEST no-screen-permission"); fflush(stdout); exit(2)
                }
                do { try m.recorder.start() } catch { print("SELFTEST start-failed \(error)"); fflush(stdout); exit(3) }
                try? await Task.sleep(for: .seconds(6))
                await m.recorder.stopAsync()
                let id = (try? m.store.recordings().first?.id) ?? nil
                let path = (try? m.store.recordings().first?.audioPath) ?? ""
                print("SELFTEST done id=\(id ?? "-") err=\(m.recorder.lastError ?? "-") file=\(path)")
                fflush(stdout); exit(0)
            }
        }
        // 开发用：MURMUR_PREVIEW=popover 时把弹窗内容放进普通窗口，方便截图（菜单栏图标可能被 Bartender 藏起来）
        if let preview = env["MURMUR_PREVIEW"] {
            DispatchQueue.main.async {
                if env["MURMUR_APPEARANCE"] == "dark" { NSApp.appearance = NSAppearance(named: .darkAqua) }
                if env["MURMUR_APPEARANCE"] == "light" { NSApp.appearance = NSAppearance(named: .aqua) }
                if preview == "mic-prompt" {
                    PreviewWindow.showMicPrompt(problem: env["MURMUR_PROMPT"] == "problem")
                } else if preview == "settings" {
                    let tab = SettingsTab(rawValue: env["MURMUR_TAB"] ?? "") ?? .recording
                    PreviewWindow.show(SettingsView(tab: tab).environment(m), title: "Murmur 设置", size: NSSize(width: 480, height: 500))
                } else if preview == "main" {
                    m.applyPreviewSelection(env["MURMUR_SELECT"] ?? "latest")
                    if env["MURMUR_TAB"] == "cleanup" { m.inspectorTab = .cleanup }
                    PreviewWindow.show(MainWindow().environment(m), title: "Murmur", size: NSSize(width: 1120, height: 720))
                    if env["MURMUR_BENCH"] == "scroll" {
                        Task { @MainActor in
                            try? await Task.sleep(for: .seconds(3))
                            // 窗口标题会随选中的录音变，按「里面有滚动视图」找
                            if let w = NSApp.windows.first(where: { $0.isVisible && ($0.contentView.flatMap(ScrollBench.longestScrollView) != nil) }) {
                                ScrollBench().start(in: w)
                            } else { print("BENCH no-window"); fflush(stdout); exit(2) }
                        }
                    }
                } else {
                    PreviewWindow.show(PopoverView().environment(m), title: "Murmur 弹窗预览")
                }
            }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environment(model)
        } label: {
            MenuBarIcon(model: model)
        }
        .menuBarExtraStyle(.window)

        Window("Murmur", id: "main") {
            MainWindow()
                .environment(model)
        }

        Window("Murmur 设置", id: "settings") {
            SettingsView()
                .environment(model)
        }
        .defaultSize(width: 480, height: 500)
        .windowResizability(.contentMinSize)
    }
}

struct MenuBarIcon: View {
    let model: AppModel

    /// 三种状态的符号名；都必须是系统里真有的（11-03 用过不存在的 waveform.badge.ellipsis，图标变成空白）
    static func symbol(recording: Bool, busy: Bool) -> String {
        if recording { return "record.circle.fill" }
        return busy ? "waveform.badge.magnifyingglass" : "waveform"
    }

    var body: some View {
        let name = Self.symbol(recording: model.recorder.isRecording, busy: model.runner.isBusy)
        if model.recorder.isRecording {
            Image(systemName: name).symbolRenderingMode(.palette).foregroundStyle(.red, .primary)
        } else {
            Image(systemName: name)
        }
    }
}

@MainActor
enum PreviewWindow {
    private static var windows: [NSWindow] = []
    private static let micPrompt = MicPromptPanel()

    static func showMicPrompt(problem: Bool) {
        let path = "/Applications/Google Chrome.app"
        micPrompt.show(MicApp(id: "com.google.Chrome", name: "Google Chrome", path: path), onStart: {}, onClose: { NSApp.terminate(nil) })
        if problem {
            micPrompt.model?.phase = .problem("缺少「屏幕与系统音频录制」权限，授权后请重启 Murmur", settings: ScreenPermission.settingsURL)
        }
    }

    static func show(_ view: some View, title: String, size: NSSize? = nil) {
        let w = NSWindow(contentViewController: NSHostingController(rootView: view))
        w.title = title
        w.styleMask = size == nil ? [.titled, .closable] : [.titled, .closable, .resizable, .miniaturizable]
        if let size { w.setContentSize(size) }
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        windows.append(w)
    }
}
