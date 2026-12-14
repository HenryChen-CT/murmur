import Foundation
import Testing
@testable import Murmur

let mac = InputDevice(id: "BuiltInMicrophoneDevice", name: "MacBook Pro 麦克风")
let pods = InputDevice(id: "AirPods-uid", name: "Alex 的 AirPods Pro")

@Test func followSystemUsesTheDefault() {
    let c = InputDevice.resolve(preferred: nil, available: [mac, pods], systemDefault: pods.id)
    #expect(c.device == pods && c.notice == nil)
}

@Test func chosenDeviceWinsOverSystemDefault() {
    let c = InputDevice.resolve(preferred: mac.id, available: [mac, pods], systemDefault: pods.id)
    #expect(c.device == mac && c.notice == nil)
}

@Test func missingChoiceFallsBackWithNotice() {
    let c = InputDevice.resolve(preferred: pods.id, preferredName: pods.name, available: [mac], systemDefault: mac.id)
    #expect(c.device == mac)
    #expect(c.notice == "Alex 的 AirPods Pro 未连接，已用 MacBook Pro 麦克风")
}

@Test func noDevicesAtAll() {
    let c = InputDevice.resolve(preferred: nil, available: [], systemDefault: nil)
    #expect(c.device == nil)
}

@Test func configRemembersDevice() throws {
    let home = try tempDir()
    var cfg = AppConfig.load(home: home)
    #expect(cfg.inputDevice == nil)
    cfg.inputDevice = pods
    try cfg.save()
    #expect(AppConfig.load(home: home).inputDevice == pods)
    var again = AppConfig.load(home: home)
    again.inputDevice = nil
    try again.save()
    #expect(AppConfig.load(home: home).inputDevice == nil)
}

@MainActor @Test func recorderStartsOnResolvedDeviceAndReportsFallback() throws {
    let (r, audio, _, _) = try makeRecorder()
    r.inputDevices = { [mac] }
    r.systemDefaultInput = { mac.id }
    r.preferredInput = pods
    try r.start()
    #expect(audio.device == mac)
    #expect(r.deviceNotice == "Alex 的 AirPods Pro 未连接，已用 MacBook Pro 麦克风")
    r.stop()
    r.preferredInput = mac
    try r.start()
    #expect(r.deviceNotice == nil)
}
