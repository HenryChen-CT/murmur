import Carbon.HIToolbox
import Foundation

/// 全局快捷键 ⌘⇧R（Carbon RegisterEventHotKey，不需要辅助功能权限）。
@MainActor
final class HotKey {
    private var ref: EventHotKeyRef?
    nonisolated(unsafe) private static var actions: [UInt32: () -> Void] = [:]
    nonisolated(unsafe) private static var installed: EventHandlerRef?
    private let id: UInt32

    init(keyCode: Int = kVK_ANSI_R, modifiers: Int = cmdKey | shiftKey, id: UInt32 = 1, action: @escaping () -> Void) {
        self.id = id
        Self.installHandler()
        Self.actions[id] = action
        let hotKeyID = EventHotKeyID(signature: OSType(0x4D52_4D52), id: id)   // 'MRMR'
        RegisterEventHotKey(UInt32(keyCode), UInt32(modifiers), hotKeyID, GetApplicationEventTarget(), 0, &ref)
    }

    func unregister() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
        Self.actions[id] = nil
    }

    private static func installHandler() {
        guard installed == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hk = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &hk)
            let id = hk.id
            DispatchQueue.main.async { HotKey.actions[id]?() }
            return noErr
        }, 1, &spec, nil, &installed)
    }
}
