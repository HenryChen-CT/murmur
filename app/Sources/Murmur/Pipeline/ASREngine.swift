import Foundation

/// 识别引擎（2026-11-06）：本地 Qwen3-ASR，或云端 AssemblyAI。每条录音可以单独选，记在录音上（meta engine:<id>）。
/// 云端只替换「语音转文字」这一步；说话人分离、声纹起名、编辑、整理、搜索、memlog 都还是本地那一套。
enum ASREngine: String, CaseIterable, Identifiable, Sendable {
    case local, assemblyai
    var id: String { rawValue }

    var label: String { self == .local ? "本地" : "云端" }
    var detail: String {
        self == .local ? "本地 Qwen3-ASR（语音不出这台 Mac）" : "云端 AssemblyAI（音频会上传到 AssemblyAI）"
    }
    var headerLabel: String { self == .local ? "本地识别" : "云端识别 · AssemblyAI" }
}

/// AssemblyAI 的 key 存在 macOS 钥匙串（服务名 Murmur-AssemblyAI）。读写都走 /usr/bin/security：
/// 这样 pipeline 里同样用 security 读（命令行手动运行时）不会弹授权框；App 读出来后通过环境变量交给云端任务。
enum KeyStore {
    static let service = "Murmur-AssemblyAI"
    /// 整理稿用 DeepSeek 时的 key（2026-11-12）
    static let deepseek = "Murmur-DeepSeek"

    static func readArguments(service: String) -> [String] { ["find-generic-password", "-s", service, "-w"] }

    static func writeArguments(service: String, account: String, key: String) -> [String] {
        ["add-generic-password", "-a", account, "-s", service, "-w", key, "-U"]
    }

    static func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    private static func security(_ args: [String]) -> (status: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return (-1, "") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    static func read(service: String = service) -> String? {
        let r = security(readArguments(service: service))
        let k = clean(r.out)
        return r.status == 0 && !k.isEmpty ? k : nil
    }

    @discardableResult
    static func save(_ key: String, service: String = service) -> Bool {
        let k = clean(key)
        guard !k.isEmpty else { return false }
        return security(writeArguments(service: service, account: NSUserName(), key: k)).status == 0
    }

    @discardableResult
    static func delete(service: String = service) -> Bool {
        security(["delete-generic-password", "-s", service]).status == 0
    }
}

/// 整理稿用哪个大模型（2026-11-12 用户要求可选 DeepSeek）。存在 config.json 的 cleanup_provider，pipeline 读同一个键。
enum CleanupProvider: String, CaseIterable, Identifiable, Sendable {
    case claude, deepseek
    var id: String { rawValue }

    var label: String { self == .claude ? "Claude" : "DeepSeek" }
    var detail: String {
        switch self {
        case .claude: "通过本机 Claude Code 登录的账号调用，不用另填 key"
        case .deepseek: "调用 DeepSeek 的接口，需要填写 DeepSeek 的 API key（按用量计费）"
        }
    }
}
