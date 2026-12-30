import AppKit
import CoreAudio
import Darwin
import Foundation

/// 一个正在用麦克风的 App（helper 进程已归并到主 App）。
struct MicApp: Equatable, Sendable {
    let id: String          // 主 App 的 bundle id
    let name: String
    let path: String?       // .app 路径，用来取图标
}

/// 哪些 App 用麦时要提醒：只认常见浏览器和会议软件，永远不含微信。
enum MicAppFilter {
    static let defaults: [String] = [
        // 浏览器
        "com.google.Chrome", "company.thebrowser.Browser", "company.thebrowser.dia", "com.dia",
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.microsoft.edgemac", "com.brave.Browser",
        "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly",
        "com.operasoftware.Opera", "com.operasoftware.OperaGX", "com.vivaldi.Vivaldi", "com.kagi.kagimacOS",
        "ai.perplexity.comet",
        // 会议软件
        "us.zoom.xos", "com.tinyspeck.slackmacgap", "com.microsoft.teams2", "com.microsoft.teams",
        "com.electron.lark", "com.bytedance.lark", "com.larksuite.larkApp", "com.tencent.meeting",
        "com.tencent.voovmeeting", "com.alibaba.DingTalkMac", "com.cisco.webexmeetingsapp",
        "com.webex.meetingmanager", "com.hnc.Discord", "com.apple.FaceTime", "com.loom.desktop", "com.pop.pop.app",
    ]

    /// 完全相同，或是它的子标识（com.google.Chrome.beta、…slackmacgap.helper）
    static func matches(_ id: String, _ entry: String) -> Bool {
        let id = id.lowercased(), entry = entry.lowercased()
        return !entry.isEmpty && (id == entry || id.hasPrefix(entry + "."))
    }

    static func isWeChat(_ id: String) -> Bool {
        let id = id.lowercased()
        return id.hasPrefix("com.tencent.xin") || id.contains("wechat")
    }

    static func allows(_ id: String, ignored: [String] = [], extra: [String] = []) -> Bool {
        if isWeChat(id) || ignored.contains(where: { matches(id, $0) }) { return false }
        return (defaults + extra).contains { matches(id, $0) }
    }
}

/// 进程 → 主 App。
enum MicAppResolver {
    /// 最外层的 .app：`…/Google Chrome.app/…/Helper.app/Contents/MacOS/x` → `…/Google Chrome.app`
    static func outermostApp(_ executablePath: String) -> String? {
        let parts = executablePath.split(separator: "/", omittingEmptySubsequences: false)
        guard let i = parts.firstIndex(where: { $0.hasSuffix(".app") }) else { return nil }
        return parts[...i].joined(separator: "/")
    }

    static func executablePath(_ pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        return n > 0 ? String(decoding: buf.prefix(Int(n)).map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
    }

    /// Safari 录音的是系统目录里的 com.apple.WebKit.GPU，路径上找不到 Safari；问系统「这个进程替谁干活」。
    /// 这是私有接口，拿不到时返回原 pid。
    static func responsiblePid(_ pid: pid_t) -> pid_t {
        typealias Fn = @convention(c) (pid_t) -> pid_t
        guard let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else { return pid }
        let r = unsafeBitCast(sym, to: Fn.self)(pid)
        return r > 0 ? r : pid
    }

    static func resolve(pid: pid_t, bundleID: String,
                        path: (pid_t) -> String? = executablePath,
                        responsible: (pid_t) -> pid_t = responsiblePid,
                        bundleInfo: (String) -> (id: String, name: String)? = readBundle) -> MicApp {
        var target = pid
        if bundleID.hasPrefix("com.apple.WebKit") { target = responsible(pid) }
        // FaceTime 的麦克风在系统后台进程手里
        if bundleID == "com.apple.avconferenced" {
            return MicApp(id: "com.apple.FaceTime", name: "FaceTime", path: "/System/Applications/FaceTime.app")
        }
        if let app = path(target).flatMap(outermostApp), let info = bundleInfo(app) {
            return MicApp(id: info.id, name: info.name, path: app)
        }
        let id = bundleID.hasSuffix(".helper") ? String(bundleID.dropLast(7)) : bundleID
        let name = NSRunningApplication(processIdentifier: target)?.localizedName ?? id
        return MicApp(id: id, name: name, path: nil)
    }

    static func readBundle(_ appPath: String) -> (id: String, name: String)? {
        guard let id = Bundle(path: appPath)?.bundleIdentifier else { return nil }
        var name = FileManager.default.displayName(atPath: appPath)
        if name.hasSuffix(".app") { name.removeLast(4) }
        return (id, name)
    }
}

/// 防抖状态机（纯逻辑，时间由外面给）：
/// 连续占用 ≥5 秒才弹；一次「占用」只弹一次；释放 ≥60 秒才算新的一次。
struct MicPromptState {
    static let debounce: TimeInterval = 5
    static let cooldown: TimeInterval = 60
    /// 卡片显示着时，释放超过这么久才收起（静音、切设备会短暂释放）
    static let hideGrace: TimeInterval = 3

    private struct Session {
        var activeSince: TimeInterval?
        var releasedAt: TimeInterval?
        var handled = false
    }

    private var sessions: [String: Session] = [:]
    private(set) var showing: String?

    enum Change: Equatable { case show(String), hide }

    /// recording：Murmur 自己在录，现在占用中的都当处理过；hold：暂时不弹（更新中），之后还可以弹
    mutating func update(active: Set<String>, now: TimeInterval, recording: Bool = false, hold: Bool = false) -> Change? {
        for id in Set(sessions.keys).union(active) {
            var s = sessions[id] ?? Session()
            if active.contains(id) {
                if let r = s.releasedAt, now - r >= Self.cooldown { s = Session() }
                s.releasedAt = nil
                if s.activeSince == nil { s.activeSince = now }
                if recording { s.handled = true }
            } else {
                s.activeSince = nil
                if s.releasedAt == nil { s.releasedAt = now }
                if now - s.releasedAt! >= Self.cooldown { sessions[id] = nil; continue }
            }
            sessions[id] = s
        }
        if let id = showing {
            let released = sessions[id]?.releasedAt.map { now - $0 >= Self.hideGrace } ?? (sessions[id] == nil)
            guard recording || hold || released else { return nil }
            showing = nil
            // 因为更新中收起的，之后还能再弹
            if hold, !recording, !released { sessions[id]?.handled = false }
            return .hide
        }
        guard !recording, !hold else { return nil }
        let ready = sessions.filter { !$0.value.handled && $0.value.activeSince.map { now - $0 >= Self.debounce } == true }
        guard let id = ready.keys.sorted().first else { return nil }
        sessions[id]?.handled = true
        showing = id
        return .show(id)
    }

    /// 点了「忽略」或「开始录音」：卡片关掉，本次占用不再弹
    mutating func close() { showing = nil }
}

/// 盯着麦克风：输入设备「在被使用」的监听 + 2 秒兜底，查出是哪些 App。CoreAudio 和路径解析都在后台队列。
/// 进程级的 IsRunningInput 监听实测从不回调，所以用设备级的。
final class MicUsageMonitor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "murmur.mic-usage", qos: .utility)
    private let onUpdate: @MainActor @Sendable ([MicApp]) -> Void
    // 下面几个只在 queue 上读写
    private var timer: DispatchSourceTimer?
    private var watchedDevices: Set<AudioObjectID> = []
    private var watchingSystem = false
    private var running = false

    init(onUpdate: @escaping @MainActor @Sendable ([MicApp]) -> Void) { self.onUpdate = onUpdate }

    static var isSupported: Bool { if #available(macOS 14.2, *) { true } else { false } }

    func start() {
        guard Self.isSupported else { return }
        queue.async { [self] in
            guard !running else { return }
            running = true
            watchSystem()
            watchDevices()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: 2, leeway: .milliseconds(500))
            t.setEventHandler { [weak self] in self?.scan() }
            t.resume()
            timer = t
        }
    }

    /// 监听不注销（Swift 闭包桥接后注销不可靠），停了以后回调什么都不做
    func stop() {
        queue.async { [self] in
            running = false
            timer?.cancel()
            timer = nil
        }
    }

    private func watchSystem() {
        guard !watchingSystem else { return }
        watchingSystem = true
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice] {
            var a = Self.address(selector)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, queue) { [weak self] _, _ in
                guard let self, self.running else { return }
                self.watchDevices()
                self.scan()
            }
        }
    }

    private func watchDevices() {
        let all = Self.objects(kAudioHardwarePropertyDevices)
        watchedDevices.formIntersection(all)       // 拔掉的设备忘掉，插回来重新挂
        let devices = Set(all.filter(Self.hasInput))
        for d in devices.subtracting(watchedDevices) {
            var a = Self.address(kAudioDevicePropertyDeviceIsRunningSomewhere)
            AudioObjectAddPropertyListenerBlock(d, &a, queue) { [weak self] _, _ in
                guard let self, self.running else { return }
                self.scan()
            }
        }
        watchedDevices.formUnion(devices)
    }

    private func scan() {
        guard running, #available(macOS 14.2, *) else { return }
        let apps = Self.activeApps()
        let report = onUpdate
        DispatchQueue.main.async { MainActor.assumeIsolated { report(apps) } }
    }

    @available(macOS 14.2, *)
    static func activeApps() -> [MicApp] {
        let me = ProcessInfo.processInfo.processIdentifier
        let myID = Bundle.main.bundleIdentifier
        var found: [String: MicApp] = [:]
        for o in objects(kAudioHardwarePropertyProcessObjectList) {
            guard uint32(o, kAudioProcessPropertyIsRunningInput) == 1 else { continue }
            let pid = pid_t(bitPattern: uint32(o, kAudioProcessPropertyPID))
            guard pid > 0, pid != me else { continue }
            let app = MicAppResolver.resolve(pid: pid, bundleID: string(o, kAudioProcessPropertyBundleID))
            if app.id != myID { found[app.id] = app }
        }
        return Array(found.values)
    }

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func objects(_ selector: AudioObjectPropertySelector) -> [AudioObjectID] {
        var a = address(selector)
        var size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    private static func hasInput(_ device: AudioObjectID) -> Bool {
        var a = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
        var size: UInt32 = 0
        return AudioObjectGetPropertyDataSize(device, &a, 0, nil, &size) == noErr && size > 0
    }

    private static func uint32(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var a = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr ? value : 0
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String {
        var a = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, &value) == noErr else { return "" }
        return (value?.takeRetainedValue() as String?) ?? ""
    }
}
