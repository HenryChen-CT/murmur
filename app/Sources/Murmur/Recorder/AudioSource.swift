import Foundation

/// 录什么声音（2026-11-03 用户要求加系统声音，改了计划里「只录当面对话」的决定）。
/// 选系统声音需要 macOS 的「屏幕与系统音频录制」权限（ScreenCaptureKit）。
enum AudioSource: String, CaseIterable, Identifiable, Sendable {
    case mic, system, both
    var id: String { rawValue }

    var label: String {
        switch self {
        case .mic: "麦克风"
        case .system: "系统声音"
        case .both: "麦克风 + 系统声音"
        }
    }

    var shortLabel: String {
        switch self {
        case .mic: "麦克风"
        case .system: "系统声音"
        case .both: "两者"
        }
    }

    var caption: String {
        switch self {
        case .mic: "当面对话"
        case .system: "看视频、听播客（不录你的声音）"
        case .both: "视频会议：你的声音 + 对方的声音"
        }
    }

    var usesMic: Bool { self != .system }
    var usesSystem: Bool { self != .mic }

    /// 灵敏度等按设备记的设置，用它当「设备」：系统声音没有麦克风设备
    var pseudoDevice: InputDevice? {
        switch self {
        case .mic: nil
        case .system: InputDevice(id: "murmur:system", name: "系统声音")
        case .both: InputDevice(id: "murmur:mic+system", name: "麦克风 + 系统声音")
        }
    }

    /// 扬声器外放时，麦克风会把对方的声音再录一遍
    var echoHint: String? {
        self == .both ? "用扬声器时，对方的声音会被麦克风再录一遍；戴耳机效果最好。" : nil
    }
}
