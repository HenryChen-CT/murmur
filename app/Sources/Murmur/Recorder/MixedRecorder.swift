import AVFoundation
import CoreGraphics
import Foundation
import ScreenCaptureKit

/// 系统声音（ScreenCaptureKit，只取音频；屏幕画面压到 2×2 像素、每秒 2 帧，几乎不耗资源）。
final class SystemAudioTap: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "murmur.system-audio")
    private var stream: SCStream?
    var onSamples: (@Sendable ([Float], Double) -> Void)?
    var onFailure: (@Sendable (String) -> Void)?

    func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first else { throw DatabaseError(description: "找不到显示器，没法取系统声音") }
        let cfg = SCStreamConfiguration()
        cfg.capturesAudio = true
        cfg.excludesCurrentProcessAudio = true               // Murmur 自己的播放不录进去
        cfg.sampleRate = AudioMixer.rate
        cfg.channelCount = 1
        cfg.width = 2
        cfg.height = 2
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 2)
        cfg.showsCursor = false
        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)     // 不收画面会刷一堆「丢帧」日志
        try await s.startCapture()
        stream = s
    }

    func stop() async {
        let s = stream
        stream = nil
        try? await s?.stopCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sampleBuffer.isValid, let (samples, time) = PCM.mono(sampleBuffer) else { return }
        onSamples?(samples, time)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onFailure?("系统声音录制中断：\(error.localizedDescription)")
    }
}

/// 麦克风的原始数据流。所有录音（含只录麦克风）都走它，再由 MixedRecorder 自己写文件。
/// 采集会话报运行错误时通知上层（上层的看门狗负责重连）。
final class MicTap: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "murmur.mic")
    private let lock = NSLock()
    private var session: AVCaptureSession?
    private var observer: NSObjectProtocol?
    var onSamples: (@Sendable ([Float], Double) -> Void)?
    var onRuntimeError: (@Sendable (String) -> Void)?

    func start(device: InputDevice?) throws {
        let dev = device.flatMap { AVCaptureDevice(uniqueID: $0.id) } ?? AVCaptureDevice.default(for: .audio)
        guard let dev else { throw DatabaseError(description: "找不到麦克风") }
        let s = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: dev)
        let out = AVCaptureAudioDataOutput()
        out.audioSettings = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: AudioMixer.rate, AVNumberOfChannelsKey: 1,
                             AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false,
                             AVLinearPCMIsNonInterleaved: false]
        out.setSampleBufferDelegate(self, queue: queue)
        guard s.canAddInput(input), s.canAddOutput(out) else { throw DatabaseError(description: "麦克风无法用于录音") }
        s.addInput(input)
        s.addOutput(out)
        let report = onRuntimeError
        let obs = NotificationCenter.default.addObserver(forName: AVCaptureSession.runtimeErrorNotification, object: s,
                                                         queue: nil) { note in
            let err = note.userInfo?[AVCaptureSessionErrorKey] as? Error
            report?(err?.localizedDescription ?? "采集会话出错")
        }
        s.startRunning()
        lock.lock()
        let old = (session, observer)
        session = s
        observer = obs
        lock.unlock()
        Self.tearDown(old.0, old.1)
    }

    /// 重连：新会话先起来再停旧的；设备没了就用系统默认麦克风
    func restart(device: InputDevice?) throws { try start(device: device) }

    /// stopRunning 会阻塞，放到后台线程
    func stop() {
        lock.lock()
        let old = (session, observer)
        session = nil
        observer = nil
        lock.unlock()
        Self.tearDown(old.0, old.1)
    }

    private static func tearDown(_ s: AVCaptureSession?, _ obs: NSObjectProtocol?) {
        if let obs { NotificationCenter.default.removeObserver(obs) }
        guard let s else { return }
        DispatchQueue.global(qos: .userInitiated).async { s.stopRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard sampleBuffer.isValid, let (samples, time) = PCM.mono(sampleBuffer) else { return }
        onSamples?(samples, time)
    }
}

/// 看门狗：某个音源超过 stallAfter 秒没送数据就算断了，每 retryEvery 秒重连一次，直到数据重新来。纯逻辑，方便测试。
/// 麦克风采集只要会话在跑，安静时也持续送（静音的）数据，所以「没数据」= 断了。
struct CaptureWatchdog {
    var stallAfter: Double = 3
    var retryEvery: Double = 5
    private(set) var lastSample: Double
    private var lastRestart = -Double.infinity
    /// 断开开始的时间（最后一次收到数据的时刻）；nil = 正常
    private(set) var stalledSince: Double?

    init(now: Double) { lastSample = now }

    enum Event: Equatable { case none, stalled(since: Double), recovered(gap: Double) }

    /// 收到数据。之前断过就返回 recovered 和断了多久
    mutating func sampleArrived(at now: Double) -> Event {
        defer { lastSample = now }
        guard let since = stalledSince else { return .none }
        stalledSince = nil
        return .recovered(gap: now - since)
    }

    /// 定时检查；返回 true 表示该重连了。第一次发现断开时 event 为 stalled
    mutating func check(now: Double) -> (restart: Bool, event: Event) {
        guard now - lastSample > stallAfter else { return (false, .none) }
        var event = Event.none
        if stalledSince == nil {
            stalledSince = lastSample
            event = .stalled(since: lastSample)
        }
        guard now - lastRestart >= retryEvery else { return (false, event) }
        lastRestart = now
        return (true, event)
    }

    /// 采集会话自己报错：当作马上断了
    mutating func forceStall(now: Double) {
        lastSample = min(lastSample, now - stallAfter - 0.001)
    }
}

/// 录音（麦克风 / 系统声音 / 两者）：各自的数据流按主机时钟混到一条时间线上，自己写成边录边可读的 .aac，停止后转成 m4a。
/// - 麦克风断了（锁屏、换设备、系统音频服务重启…）由看门狗自动重连，断开的那段补静音，时间线不乱；
/// - 写文件失败换新分段接着写；
/// - 断开 / 写失败都会通过 onNotice / onFailure 马上告诉界面，不再等录完才发现。
final class MixedRecorder: AudioRecording, @unchecked Sendable {
    private let queue = DispatchQueue(label: "murmur.mixer")
    private var mixer: AudioMixer?
    private var writer: LiveAudioFile?
    private var timer: DispatchSourceTimer?
    private let system = SystemAudioTap()
    private let mic = MicTap()
    private var usesMic = false
    private var usesSystem = false
    private var device: InputDevice?
    private var micDog = CaptureWatchdog(now: 0)
    private var systemFailedAt: Double?
    private var lastSystemRetry = -Double.infinity
    private var writeFailed = false
    private let levelLock = NSLock()
    private var level: Float = -160
    /// 录不下去的错误（写文件失败等）
    var onFailure: (@Sendable (String) -> Void)?
    /// 出了状况但录音还在继续（断开、已自动接上）
    var onNotice: (@Sendable (String) -> Void)?
    /// 主机时钟，测试可换
    var clock: @Sendable () -> Double = { PCM.hostNow() }

    func start(url: URL, device: InputDevice?, source: AudioSource) throws {
        let w = try LiveAudioFile(finalURL: url)
        let now = clock()
        queue.sync {
            writer = w
            mixer = AudioMixer(origin: now)
            micDog = CaptureWatchdog(now: now)
            systemFailedAt = nil
            writeFailed = false
        }
        usesMic = source.usesMic
        usesSystem = source.usesSystem
        self.device = device
        system.onSamples = { @Sendable [weak self] s, t in self?.receive(.system, s, t) }
        system.onFailure = { @Sendable [weak self] m in self?.systemStopped(m) }
        mic.onSamples = { @Sendable [weak self] s, t in self?.receive(.mic, s, t) }
        mic.onRuntimeError = { @Sendable [weak self] m in self?.micRuntimeError(m) }
        if usesMic { try mic.start(device: device) }
        if usesSystem {
            let sys = system
            Task { [weak self] in
                do { try await sys.start() } catch { self?.systemStopped("无法录系统声音：\(error.localizedDescription)") }
            }
        }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 0.25, repeating: 0.25)
        t.setEventHandler { [weak self] in self?.tick() }
        t.resume()
        timer = t
    }

    private func receive(_ source: AudioMixer.Source, _ samples: [Float], _ time: Double) {
        let db = AudioLevel.db(samples)
        levelLock.lock(); level = max(db, level - 2); levelLock.unlock()          // 简单的峰值保持，下落平滑
        let arrived = clock()
        queue.async { [weak self] in
            guard let self, self.mixer != nil else { return }
            self.mixer?.add(source, samples, at: time)
            if source == .mic, case .recovered(let gap) = self.micDog.sampleArrived(at: arrived) {
                self.onNotice?("麦克风在 \(Self.clockText(arrived - gap)) 断了 \(Int(gap.rounded())) 秒，已自动接上，录音继续（断开的那段是静音）")
            }
            if source == .system, self.systemFailedAt != nil {
                self.systemFailedAt = nil
                self.onNotice?("系统声音已重新接上，录音继续")
            }
        }
    }

    private func micRuntimeError(_ message: String) {
        let now = clock()
        queue.async { [weak self] in self?.micDog.forceStall(now: now) }
    }

    private func systemStopped(_ message: String) {
        let now = clock()
        queue.async { [weak self] in
            guard let self, self.mixer != nil, self.systemFailedAt == nil else { return }
            self.systemFailedAt = now
            self.onNotice?("\(message)。正在重新连接，麦克风照常在录")
        }
    }

    /// 每 0.25 秒：把混好的写进文件，顺便看麦克风 / 系统声音是不是断了
    private func tick() {
        guard var m = mixer else { return }
        let now = clock()
        let out = m.drain(until: now)
        mixer = m
        write(out)
        if usesMic {
            let (restart, event) = micDog.check(now: now)
            if case .stalled(let since) = event {
                onNotice?("麦克风从 \(Self.clockText(since)) 起没有声音数据，正在重新连接…")
            }
            if restart {
                do { try mic.restart(device: device) } catch {
                    onNotice?("麦克风重新连接失败：\(error.localizedDescription)，稍后再试")
                }
            }
        }
        if usesSystem, systemFailedAt != nil, now - lastSystemRetry >= 5 {
            lastSystemRetry = now
            let sys = system
            Task { await sys.stop(); try? await sys.start() }
        }
    }

    private func write(_ samples: [Float]) {
        guard let writer, !samples.isEmpty else { return }
        do {
            try writer.write(samples)
            writeFailed = false
        } catch {
            if !writeFailed { onFailure?("录音文件写不进去：\(error.localizedDescription)。请尽快停止录音并检查磁盘") }
            writeFailed = true
        }
    }

    /// 主机时钟秒数 → 墙上时间 HH:mm:ss
    static func clockText(_ host: Double) -> String {
        let date = Date().addingTimeInterval(host - PCM.hostNow())
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
    }

    func averagePower() -> Float {
        levelLock.lock(); defer { levelLock.unlock() }
        let v = level
        level = max(-160, level - 6)                     // 没新数据时逐步回落
        return v
    }

    /// 同步版：只在 App 退出时用
    func stop() {
        let sem = DispatchSemaphore(value: 0)
        Task { await self.stopAsync(); sem.signal() }
        _ = sem.wait(timeout: .now() + 8)
    }

    /// 停采集、把剩下的写完、关文件。转成 m4a 由 Recorder 接着做（LiveAudioFile.finalize）。
    func stopAsync() async {
        guard timer != nil else { return }
        let stopTime = clock()
        timer?.cancel()
        timer = nil
        mic.stop()
        if usesSystem { await system.stop() }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            queue.async { [self] in
                if var m = mixer {
                    write(m.finish(at: stopTime))      // 把还没来得及写的写出去（停止之后到的不要）
                    mixer = m
                }
                writer?.close()
                writer = nil
                mixer = nil
                cont.resume()
            }
        }
    }
}
