import Foundation

/// 把监测、防抖状态、悬浮卡片接起来。AppModel 持有一个。
@MainActor
final class MicPromptController {
    private let recorder: Recorder
    private let panel = MicPromptPanel()
    /// 建了就一直留着：监听没法注销，重新打开时复用，免得越挂越多
    private var monitor: MicUsageMonitor?
    private var enabled = false
    private var state = MicPromptState()
    private var apps: [String: MicApp] = [:]
    /// 白名单微调（config.json）
    var filter: () -> (ignored: [String], extra: [String]) = { ([], []) }
    /// 暂时不弹（OSS 版更新中）
    var hold: () -> Bool = { false }

    init(recorder: Recorder) { self.recorder = recorder }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        if on {
            let m = monitor ?? MicUsageMonitor { [weak self] apps in self?.update(apps) }
            monitor = m
            m.start()
        } else {
            monitor?.stop()
            state = MicPromptState()
            panel.hide()
        }
    }

    private func update(_ found: [MicApp]) {
        guard enabled else { return }        // 关掉开关后迟到的结果
        let (ignored, extra) = filter()
        let allowed = found.filter { MicAppFilter.allows($0.id, ignored: ignored, extra: extra) }
        for a in allowed { apps[a.id] = a }
        // 卡片上正在开始录音或显示「没能开始」时不自动收起，免得失败提示丢掉
        if let phase = panel.model?.phase, phase != .ask { return }
        let change = state.update(active: Set(allowed.map(\.id)), now: Date().timeIntervalSinceReferenceDate,
                                  recording: recorder.state != .idle, hold: hold())
        switch change {
        case .show(let id):
            guard let app = apps[id] else { return }
            panel.show(app, onStart: { [weak self] in self?.startRecording() }, onClose: { [weak self] in self?.close() })
        case .hide: panel.hide()
        case nil: break
        }
    }

    private func close() {
        state.close()
        panel.hide()
    }

    /// 固定录「麦克风 + 系统声音」，只管这一次，不改设置里的音源
    private func startRecording() {
        guard let card = panel.model, card.phase == .ask else { return }
        card.phase = .starting
        Task {
            let failure = await recorder.begin(source: .both)
            guard panel.model === card else { return }
            switch failure {
            case nil: close()
            case .micDenied:
                card.phase = .problem("缺少麦克风权限", settings: MicPermission.settingsURL)
            case .screenDenied:
                card.phase = .problem("缺少「屏幕与系统音频录制」权限，授权后请重启 Murmur", settings: ScreenPermission.settingsURL)
            case .failed(let message):
                card.phase = .problem(message, settings: nil)
            }
        }
    }
}
