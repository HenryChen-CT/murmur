import AVFoundation
import Foundation

/// 录音设备（2026-11-02 用户要求可选：有时用耳机，有时用 Mac 自带麦克风）。只给 Murmur 选，不改系统默认输入。
struct InputDevice: Identifiable, Hashable, Sendable {
    let id: String          // AVCaptureDevice.uniqueID
    let name: String

    struct Choice: Equatable {
        var device: InputDevice?
        var notice: String?
    }

    /// preferred 为空 = 跟随系统；选的设备没连上时用系统默认，并给一句提示。
    static func resolve(preferred: String?, preferredName: String? = nil, available: [InputDevice],
                        systemDefault: String?) -> Choice {
        let fallback = available.first { $0.id == systemDefault } ?? available.first
        guard let preferred else { return Choice(device: fallback) }
        if let d = available.first(where: { $0.id == preferred }) { return Choice(device: d) }
        let notice = fallback.map { "\(preferredName ?? "选择的麦克风") 未连接，已用 \($0.name)" }
        return Choice(device: fallback, notice: notice)
    }

    /// 不列虚拟设备（Teams、向日葵这类录的是电脑播放的声音）：只录当面对话
    static func available() -> [InputDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified)
            .devices.filter { $0.transportType != Int32(bitPattern: kAudioDeviceTransportTypeVirtual) }
            .map { InputDevice(id: $0.uniqueID, name: $0.localizedName) }
    }

    static func systemDefault() -> String? {
        AVCaptureDevice.default(for: .audio)?.uniqueID
    }
}
