import AVFoundation
import Foundation
import Observation
import UserNotifications

/// 录音设备抽象，测试里换成假的。
protocol AudioRecording: AnyObject, Sendable {
    /// device 为 nil 时用系统默认输入
    func start(url: URL, device: InputDevice?, source: AudioSource) throws
    /// 返回前文件已写完（转写马上就要读它）
    func stop()
    /// 同 stop，但不阻塞调用线程：等文件尾写完才返回（用户点「停止」走这条，主线程不能卡）
    func stopAsync() async
    /// 当前平均电平（dBFS，-160…0）
    func averagePower() -> Float
}

extension AudioRecording {
    func stopAsync() async { stop() }
}

enum ScreenPermission {
    /// 已有权限返回 true；没有就弹一次系统授权框并返回 false（授权后通常要重启 App）
    static func ensure() -> Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        CGRequestScreenCaptureAccess()
        return false
    }

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!
}

enum MicPermission {
    static func request() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
}

/// 录音时「声音很小」的提示：最近 30 秒最响的一刻也没过 -35 dB（正常说话一般在 -25 到 -15 dB），
/// 多半是系统输入音量太低（11-02 的会议就是 27% / 64%）。只提示，不去改用户的系统设置。
enum LevelHint {
    static let windowSamples = 600          // 20 Hz × 30 秒
    static let quietDb: Float = -35
}

@MainActor @Observable
final class Recorder {
    enum State: Equatable {
        case idle, recording(started: Date), finishing
    }

    private(set) var state: State = .idle
    private(set) var currentId: String?
    private(set) var level: Double = 0
    private(set) var levels: [Double] = []
    private(set) var levelWarning = false
    var permissionDenied = false
    /// 系统声音需要「屏幕与系统音频录制」权限；授权后通常要重启 Murmur 才生效
    var screenPermissionDenied = false
    /// 录什么；下一次开始录音时生效
    var preferredSource: AudioSource = .mic
    var lastError: String?
    /// 权限检查可替换，测试用
    @ObservationIgnored var requestMic: () async -> Bool = { await MicPermission.request() }
    @ObservationIgnored var ensureScreen: () -> Bool = { ScreenPermission.ensure() }
    /// 录完后把录音 id 交给转写队列
    @ObservationIgnored var onFinished: (String) -> Void = { _ in }

    let home: URL
    @ObservationIgnored private let store: RecordingStore
    @ObservationIgnored private let audio: AudioRecording
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var window: [Float] = []
    /// 录音期间不让系统闲置睡眠（锁屏没关系，睡眠会停掉麦克风）
    @ObservationIgnored private var activity: NSObjectProtocol?
    /// 停止后把边录边写的 .aac 转成 m4a；测试里换掉
    @ObservationIgnored var finalizeAudio: @Sendable (URL) throws -> URL = { try LiveAudioFile.finalize($0) }

    static let levelCount = 40

    /// 选定的设备（nil = 跟随系统）；设备列表和系统默认可替换，测试用
    var preferredInput: InputDevice?
    private(set) var activeDevice: InputDevice?
    /// 选的设备没连上、改用了别的时的提示
    private(set) var deviceNotice: String?
    /// 录音中出过的状况（麦克风断开又接上等），录音还在继续；下次开始录音时清掉
    private(set) var captureNotice: String?
    @ObservationIgnored var inputDevices: () -> [InputDevice] = InputDevice.available
    @ObservationIgnored var systemDefaultInput: () -> String? = InputDevice.systemDefault

    init(store: RecordingStore, home: URL, audio: AudioRecording = MixedRecorder(), now: @escaping () -> Date = Date.init) {
        self.store = store
        self.home = home
        self.audio = audio
        self.now = now
        if let mixed = audio as? MixedRecorder {
            mixed.onFailure = { [weak self] message in
                Task { @MainActor in self?.lastError = message; Self.notify("录音出错", message) }
            }
            mixed.onNotice = { [weak self] message in
                Task { @MainActor in self?.captureNotice = message; Self.notify("录音状况", message) }
            }
        }
    }

    /// 系统通知：录音时人多半不在看 Murmur 的窗口
    private static func notify(_ title: String, _ body: String) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    var isRecording: Bool { if case .recording = state { true } else { false } }

    static func recordingId(for date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "'rec-'yyyyMMdd-HHmmss"
        return f.string(from: date)
    }

    /// 点按钮 / 快捷键：先要麦克风权限，再开始或停止。
    func toggle() async {
        if isRecording { await stopAsync(); return }
        await begin()
    }

    enum StartFailure: Equatable { case micDenied, screenDenied, failed(String) }

    /// 先要权限再开始。source 只管这一次（nil = 设置里选的音源）；返回 nil 表示已开始或本来就在录。
    @discardableResult
    func begin(source: AudioSource? = nil) async -> StartFailure? {
        guard state == .idle else { return nil }
        let wanted = source ?? preferredSource
        if wanted.usesMic {
            guard await requestMic() else { permissionDenied = true; return .micDenied }
        }
        permissionDenied = false
        if wanted.usesSystem {
            guard ensureScreen() else { screenPermissionDenied = true; return .screenDenied }
        }
        screenPermissionDenied = false
        do { try start(source: source) } catch {
            lastError = "\(error)"
            return .failed("\(error)")
        }
        return nil
    }

    func start(source override: AudioSource? = nil) throws {
        guard state == .idle else { return }
        let started = now()
        let id = Self.recordingId(for: started)
        let dir = home.appendingPathComponent("recordings")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("\(id).m4a")
        let source = override ?? preferredSource
        // 只录系统声音时不用麦克风，也就没有「选的设备没连上」之类的事
        let choice = source.usesMic
            ? InputDevice.resolve(preferred: preferredInput?.id, preferredName: preferredInput?.name,
                                  available: inputDevices(), systemDefault: systemDefaultInput())
            : InputDevice.Choice(device: nil, notice: nil)
        try audio.start(url: url, device: choice.device, source: source)
        activeDevice = source == .mic ? choice.device : source.pseudoDevice
        deviceNotice = choice.notice
        try store.insertRecording(id: id, startedAt: ISO8601.local(started), audioPath: url.path, status: "recording")
        if let d = activeDevice { try store.setDevice(id: id, device: d) }
        try store.setSource(id: id, source)
        currentId = id
        levels = []
        window = []
        levelWarning = false
        captureNotice = nil
        state = .recording(started: started)
        lastError = nil
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                         reason: "Murmur 正在录音")
        startMeter()
    }

    /// 同步版（App 退出时）：等文件写完、转好 m4a 才返回
    func stop() {
        guard case .recording(let started) = state, let id = currentId else { return }
        beginFinishing()
        audio.stop()
        let finalized = finalize(id)
        complete(id, started: started, finalized: finalized)
    }

    /// 用户点「停止」：先让界面回到空闲态，文件收尾和停采集会话都不占主线程。
    func stopAsync() async {
        guard case .recording(let started) = state, let id = currentId else { return }
        beginFinishing()
        await audio.stopAsync()
        let path = (try? store.recording(id: id)?.audioPath) ?? nil
        let convert = finalizeAudio
        let finalized: Result<URL, Error>? = if let path {
            await Task.detached { Result { try convert(URL(fileURLWithPath: path)) } }.value
        } else { nil }
        complete(id, started: started, finalized: finalized)
    }

    private func finalize(_ id: String) -> Result<URL, Error>? {
        guard let path = try? store.recording(id: id)?.audioPath else { return nil }
        return Result { try finalizeAudio(URL(fileURLWithPath: path)) }
    }

    private func beginFinishing() {
        state = .finishing
        timer?.invalidate()
        timer = nil
        level = 0
        levelWarning = false
        if let a = activity { ProcessInfo.processInfo.endActivity(a) }
        activity = nil
    }

    private func complete(_ id: String, started: Date, finalized: Result<URL, Error>?) {
        let ended = now()
        do {
            switch finalized {
            case .success(let url): try store.setAudioPath(id: id, url.path)
            case .failure(let error): lastError = "\(error)"
            case nil: break
            }
            try store.finishRecording(id: id, endedAt: ISO8601.local(ended), duration: ended.timeIntervalSince(started))
            onFinished(id)
        } catch {
            lastError = "\(error)"
        }
        currentId = nil
        state = .idle
    }

    /// 20 Hz 取一次电平，留最近 40 个画波形。
    func sampleLevel() {
        let raw = audio.averagePower()
        window.append(raw)
        if window.count > LevelHint.windowSamples { window.removeFirst(window.count - LevelHint.windowSamples) }
        levelWarning = window.count == LevelHint.windowSamples && (window.max() ?? -160) < LevelHint.quietDb
        let db = Double(raw)
        level = min(1, max(0, (db + 50) / 50))
        levels.append(level)
        if levels.count > Self.levelCount { levels.removeFirst(levels.count - Self.levelCount) }
    }

    private func startMeter() {
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sampleLevel() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// 上次退出时还在录的行（崩溃、被杀、断电）：边录边写的 .aac 先转成 m4a，有文件就排队转写，没有就标失败。
    func recoverOnLaunch() {
        guard let rows = try? store.recordings(status: .recording) else { return }
        for r in rows where r.id != currentId {
            if let url = try? finalizeAudio(URL(fileURLWithPath: r.audioPath)) {
                try? store.setAudioPath(id: r.id, url.path)
                try? store.setStatus(id: r.id, .queued)
            } else if FileManager.default.fileExists(atPath: r.audioPath) {
                try? store.setStatus(id: r.id, .queued)
            } else {
                try? store.setStatus(id: r.id, .failed, error: "录音文件不存在")
            }
        }
    }
}
