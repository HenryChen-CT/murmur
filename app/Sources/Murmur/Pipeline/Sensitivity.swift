import Foundation

/// 语音检测灵敏度（Silero VAD 阈值，越小越灵敏）。按录音设备分别设置。
/// fallback 和 deviceDefaults 必须和 pipeline/murmur/paths.py 的 VAD_FALLBACK / VAD_DEVICE_DEFAULTS 一致，有测试比对。
struct Sensitivity: Identifiable, Equatable, Sendable {
    let threshold: Double
    let label: String
    let caption: String
    var id: Double { threshold }

    static let fallback = 0.25
    /// 录音会先自动放大到标准音量（pipeline gain.py），所以所有设备共用一个默认值，不再按设备标定
    static let deviceDefaults: [String: Double] = [:]

    /// 从不灵敏到灵敏
    static let presets: [Sensitivity] = [
        Sensitivity(threshold: 0.4, label: "标准", caption: "只收清楚的近处说话"),
        Sensitivity(threshold: 0.25, label: "灵敏", caption: "多收一些小声和远处的话（默认）"),
        Sensitivity(threshold: 0.15, label: "更灵敏", caption: "远处说话也尽量收，碎句会多一些"),
        Sensitivity(threshold: 0.1, label: "最灵敏", caption: "尽量都收，旁人闲聊也会多一些"),
    ]

    static func preset(for threshold: Double) -> Sensitivity {
        presets.min { abs($0.threshold - threshold) < abs($1.threshold - threshold) }!
    }
}

/// 小声过滤：比整段录音里响亮说话低这么多 dB 的句子丢掉（远处 / 背景人声）。可配置，默认 25。
enum QuietFilter {
    static let defaultDb = 25.0
    static let options: [Double?] = [20, 25, 30, nil]

    static func label(_ db: Double?) -> String {
        guard let db else { return "不过滤" }
        return "低于 \(Int(db)) dB 丢掉" + (db == defaultDb ? "（默认）" : "")
    }
}

extension AppConfig {
    /// nil = 不过滤（config.json 里写 null）；没写这个键 = 默认值
    var quietDb: Double? {
        get {
            guard let v = raw["quiet_db"] else { return QuietFilter.defaultDb }
            return v is NSNull ? nil : (v as? Double)
        }
        set { raw["quiet_db"] = newValue.map { $0 as Any } ?? NSNull() }
    }

    func vadThreshold(for deviceId: String?) -> Double {
        if let id = deviceId, let v = (raw["vad_threshold"] as? [String: Any])?[id] as? Double { return v }
        return deviceId.flatMap { Sensitivity.deviceDefaults[$0] } ?? Sensitivity.fallback
    }

    mutating func setVadThreshold(_ value: Double, for deviceId: String) {
        var m = raw["vad_threshold"] as? [String: Any] ?? [:]
        m[deviceId] = value
        raw["vad_threshold"] = m
    }
}


/// 识别粒度（2026-11-05）：标准 = 语音段最长 30 秒一起识别；更细 = 长段在最安静处切到 10 秒以内。
/// 近距离快速交谈里长段偶尔会在中途漏掉一整句，切短能补回；开会录音里切短没有增益，所以默认标准，按录音选。
enum ASRDetail: Equatable, Sendable {
    case standard, fine

    var chunkSeconds: Double { self == .fine ? 10 : 0 }
    var label: String { self == .fine ? "识别更细" : "识别标准" }
    var caption: String { self == .fine ? "长段切短，近距离快速交谈、怕丢话时用" : "开会、多人讨论用，上下文更完整" }
}
