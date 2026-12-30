import Foundation

/// 转写强度（可在界面切换）。从下一次转写开始生效：调低的优先级普通用户调不回来。
enum Intensity: String, CaseIterable, Identifiable, Sendable {
    case fast, balanced, quiet
    var id: String { rawValue }

    var label: String {
        switch self {
        case .fast: "快速"
        case .balanced: "均衡"
        case .quiet: "安静"
        }
    }

    /// 2026-11-02 在这台 Mac 上实测：15 分钟录音
    var caption: String {
        switch self {
        case .fast: "全速转写，15 分钟录音约 2 分钟"
        case .balanced: "稍让着前台，速度几乎一样（约 2 分钟）"
        case .quiet: "只用后台资源，几乎不打扰，约 20 分钟"
        }
    }
}

/// <MURMUR_HOME>/config.json，和 pipeline/murmur/paths.py 共用；默认值和 paths.DEFAULTS 一致。
/// 只改认识的键，其余原样保留。
struct AppConfig {
    let home: URL
    var raw: [String: Any]

    static var defaultHome: URL {
        if let env = ProcessInfo.processInfo.environment["MURMUR_HOME"], !env.isEmpty {
            return URL(fileURLWithPath: env)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Murmur")
    }

    static func load(home: URL = defaultHome) -> AppConfig {
        let f = home.appendingPathComponent("config.json")
        let obj = (try? Data(contentsOf: f)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        return AppConfig(home: home, raw: obj ?? [:])
    }

    var audioPython: String {
        raw["audio_python"] as? String ?? home.appendingPathComponent("runtime/audio/venv/bin/python").path
    }

    var qwenPython: String {
        raw["qwen_python"] as? String ?? home.appendingPathComponent("engines/qwen3-asr/.venv/bin/python").path
    }

    var me: String {
        get { raw["me"] as? String ?? "我" }
        set { raw["me"] = newValue }
    }

    var intensity: Intensity {
        get { (raw["intensity"] as? String).flatMap(Intensity.init) ?? .balanced }
        set { raw["intensity"] = newValue.rawValue }
    }

    /// 选定的录音设备；nil = 跟随系统。名字一起存，设备没连上时提示里要用。
    var inputDevice: InputDevice? {
        get {
            guard let id = raw["input_device"] as? String else { return nil }
            return InputDevice(id: id, name: raw["input_device_name"] as? String ?? id)
        }
        set {
            raw["input_device"] = newValue?.id
            raw["input_device_name"] = newValue?.name
        }
    }

    /// 录什么：麦克风 / 系统声音 / 两者（默认麦克风）
    var audioSource: AudioSource {
        get { (raw["audio_source"] as? String).flatMap(AudioSource.init) ?? .mic }
        set { raw["audio_source"] = newValue.rawValue }
    }

    /// 默认识别引擎（默认本地）；每条录音可以单独选
    var asrEngine: ASREngine {
        get { (raw["asr_engine"] as? String).flatMap(ASREngine.init) ?? .local }
        set { raw["asr_engine"] = newValue.rawValue }
    }

    /// 第一次选云端识别时确认过「音频会上传到 AssemblyAI」，以后不再问
    var cloudConfirmed: Bool {
        get { raw["cloud_confirmed"] as? Bool ?? false }
        set { raw["cloud_confirmed"] = newValue }
    }

    /// 录完自动转写（默认开）。关掉后录音停在「已录音」，在文稿页手动开始。
    var autoTranscribe: Bool {
        get { raw["auto_transcribe"] as? Bool ?? true }
        set { raw["auto_transcribe"] = newValue }
    }

    /// 全局快捷键 ⌘⇧R（默认开）
    var hotkeyEnabled: Bool {
        get { raw["hotkey_enabled"] as? Bool ?? true }
        set { raw["hotkey_enabled"] = newValue }
    }

    /// 会议软件 / 浏览器用麦时弹窗提醒录音（默认开）
    var micPromptEnabled: Bool {
        get { raw["mic_prompt_enabled"] as? Bool ?? true }
        set { raw["mic_prompt_enabled"] = newValue }
    }

    /// 提醒白名单微调，只在 config.json 里改：bundle id（含它的子标识）
    var micPromptIgnoredApps: [String] { raw["mic_prompt_ignored_apps"] as? [String] ?? [] }
    var micPromptExtraApps: [String] { raw["mic_prompt_extra_apps"] as? [String] ?? [] }

    /// 第一次「用 Claude 整理」时确认过「文字会发给 Claude」，以后不再问
    var cleanupConfirmed: Bool {
        get { raw["cleanup_confirmed"] as? Bool ?? false }
        set { raw["cleanup_confirmed"] = newValue }
    }

    /// 整理稿用的大模型（默认 Claude）
    var cleanupProvider: CleanupProvider {
        get { (raw["cleanup_provider"] as? String).flatMap(CleanupProvider.init) ?? .claude }
        set { raw["cleanup_provider"] = newValue.rawValue }
    }

    /// 整理时是否参考本机 memlog 术语表（默认开；没装 memlog 时自动忽略）
    var useMemlogGlossary: Bool {
        get { raw["use_memlog_glossary"] as? Bool ?? true }
        set { raw["use_memlog_glossary"] = newValue }
    }

    /// setup.py 安装外部 Python 运行时时写入的版本号（旧安装无此键，默认 1）
    var installedRuntimeVersion: Int {
        raw["runtime_version"] as? Int ?? 1
    }

    /// 探测本机是否装了 memlog（和 pipeline/murmur/cleanup.py 保持一致）
    static func hasMemlog() -> Bool {
        let fm = FileManager.default
        if let path = ProcessInfo.processInfo.environment["PATH"] {
            for dir in path.split(separator: ":") {
                if fm.isExecutableFile(atPath: "\(dir)/memlog") { return true }
            }
        }
        let plist = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/com.memlog.daemon.plist")
        if let data = try? Data(contentsOf: plist),
           let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let argv = dict["ProgramArguments"] as? [String], let bin = argv.first,
           fm.isExecutableFile(atPath: bin) {
            return true
        }
        for p in ["~/.local/bin/memlog", "/opt/homebrew/bin/memlog", "/usr/local/bin/memlog"] {
            if fm.isExecutableFile(atPath: (p as NSString).expandingTildeInPath) { return true }
        }
        return false
    }

    /// 每个模型各确认一次「文字会发给它」：确认过 Claude 不代表同意发给 DeepSeek
    func cleanupConfirmed(for p: CleanupProvider) -> Bool {
        p == .claude ? cleanupConfirmed : raw["cleanup_confirmed_\(p.rawValue)"] as? Bool ?? false
    }

    mutating func setCleanupConfirmed(for p: CleanupProvider) {
        if p == .claude { cleanupConfirmed = true } else { raw["cleanup_confirmed_\(p.rawValue)"] = true }
    }

    func save() throws {
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: raw, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: home.appendingPathComponent("config.json"), options: .atomic)
    }
}

/// 转写引擎（独立 Python 环境）是否在位；缺的路径显示在弹窗横幅里。
enum EngineCheck {
    static func missing(config: AppConfig) -> [String] {
        ([config.audioPython] + (config.raw["local_asr_installed"] as? Bool == false ? [] : [config.qwenPython])).filter { !FileManager.default.fileExists(atPath: $0) }
    }
}
