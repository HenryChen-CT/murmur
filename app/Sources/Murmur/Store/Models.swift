import Foundation

enum RecordingStatus: String, Sendable {
    case recording, recorded, queued, processing, done, failed
}

struct Recording: Identifiable, Equatable, Sendable {
    let id: String
    let startedAt: String
    var duration: Double?
    var title: String?
    var status: RecordingStatus
    var progress: String?
    var error: String?
    var audioPath: String
    /// Claude 整理时写的主题（meta topic:<id>）；没起标题时当名字用
    var topic: String? = nil
    /// 简短序号（meta seq:<id>），在 memlog 里用「#12」锁定这条录音；只增不复用
    var seq: Int? = nil
    /// 当前文字是谁识别的（meta engine:<id>）；nil = 早于这个功能的录音，都是本地识别
    var engine: ASREngine? = nil
    /// 文字被整体替换 / 手动改过的次数，和整理稿生成时的版本（meta trev / crev）
    var transcriptRev: Int = 0
    var cleanupRev: Int = 0

    var startDate: Date? { ISO8601.parse(startedAt) }

    var effectiveEngine: ASREngine { engine ?? .local }
    /// 整理稿是基于旧文字生成的（之后重新识别过、或手动改过）
    var cleanupStale: Bool { transcriptRev > 0 && cleanupRev != transcriptRev }

    /// Markdown 文稿，和 pipeline/murmur/transcript.py path_for 同名：开始时的本地时间（不换算时区）
    func transcriptURL(home: URL) -> URL {
        let s = Array(startedAt)
        let name = s.count >= 19
            ? "\(String(s[0..<10])) \(String(s[11..<13])).\(String(s[14..<16])).\(String(s[17..<19])).md" : "\(id).md"
        return home.appendingPathComponent("transcripts").appendingPathComponent(name)
    }

    /// Claude 整理稿，和 pipeline/murmur/cleanup.py path_for 同名：文稿名 + .整理.md
    func cleanupURL(home: URL) -> URL {
        let t = transcriptURL(home: home)
        return t.deletingPathExtension().appendingPathExtension("整理.md")
    }
}

struct Utterance: Identifiable, Equatable, Sendable {
    let id: String
    let start: Double
    let end: Double
    let at: String
    let speakerLabel: String
    let name: String?
    let text: String
    var recordingId: String = ""
}

struct Speaker: Identifiable, Equatable, Sendable {
    let recordingId: String
    let label: String
    let seconds: Double
    let name: String?
    let scores: [String: Double]
    /// 同一个人被切成的其他声音（合并显示用）
    var extraLabels: [String] = []
    var id: String { "\(recordingId):\(label)" }
    var allLabels: [String] { [label] + extraLabels }

    func adding(_ other: Speaker) -> Speaker {
        Speaker(recordingId: recordingId, label: label, seconds: seconds + other.seconds, name: name, scores: scores,
                extraLabels: extraLabels + other.allLabels)
    }

    /// 最像的人和分数（未识别时给「像 Sam 0.66」的提示）
    var bestGuess: (name: String, score: Double)? {
        scores.max { $0.value < $1.value }.map { ($0.key, $0.value) }
    }

    /// 低于 0.5 的猜测太弱，不显示（免得误导）
    var visibleGuess: (name: String, score: Double)? {
        bestGuess.flatMap { $0.score >= 0.5 ? $0 : nil }
    }
}

struct Person: Identifiable, Equatable, Sendable {
    let name: String
    let isMe: Bool
    let examples: Int
    var id: String { name }
}

enum ISO8601 {
    // ISO8601DateFormatter 本身线程安全（Apple 文档），只是没标 Sendable
    nonisolated(unsafe) private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    nonisolated(unsafe) private static let plain = ISO8601DateFormatter()

    static func parse(_ s: String) -> Date? { withFraction.date(from: s) ?? plain.date(from: s) }

    /// 本地时间带时区，秒级："2026-10-30T10:00:00+08:00"
    static func local(_ d: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ssxxx"
        return f.string(from: d)
    }

    /// 和 pipeline store.now() 同格式：UTC 微秒 "2026-10-30T02:00:00.123456+00:00"
    static func nowUTC() -> String {
        let d = Date()
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        let micro = Int((d.timeIntervalSince1970.truncatingRemainder(dividingBy: 1)) * 1_000_000)
        return f.string(from: d) + String(format: ".%06d+00:00", micro)
    }
}
