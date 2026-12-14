import Foundation
import Testing
@testable import Murmur

@Test func vadDefaultsMatchPipeline() throws {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let py = try String(contentsOf: repo.appendingPathComponent("pipeline/murmur/paths.py"), encoding: .utf8)
    #expect(py.contains("VAD_FALLBACK = \(Sensitivity.fallback)\n"))
    #expect(Sensitivity.fallback == 0.25 && Sensitivity.deviceDefaults.isEmpty)
    #expect(py.contains("VAD_DEVICE_DEFAULTS: dict[str, float] = {}"))
}

@Test func thresholdPerDeviceWithOverride() throws {
    var cfg = AppConfig.load(home: try tempDir())
    #expect(cfg.vadThreshold(for: nil) == Sensitivity.fallback)
    #expect(cfg.vadThreshold(for: "BuiltInMicrophoneDevice") == Sensitivity.fallback)
    cfg.setVadThreshold(0.15, for: "BuiltInMicrophoneDevice")
    try cfg.save()
    #expect(AppConfig.load(home: cfg.home).vadThreshold(for: "BuiltInMicrophoneDevice") == 0.15)
    #expect(AppConfig.load(home: cfg.home).vadThreshold(for: "other") == Sensitivity.fallback)
}

@Test func presetsAreLabelledAndNearestWins() {
    #expect(Sensitivity.preset(for: 0.4).label == "标准")
    #expect(Sensitivity.preset(for: Sensitivity.fallback).label == "灵敏")      // 默认档
    #expect(Sensitivity.preset(for: 0.26).threshold == 0.25)
    #expect(Sensitivity.presets.map(\.threshold) == Sensitivity.presets.map(\.threshold).sorted(by: >))
}

@MainActor @Test func recorderRemembersTheDevice() throws {
    let (r, _, store, _) = try makeRecorder()
    r.inputDevices = { [mac] }
    r.systemDefaultInput = { mac.id }
    try r.start()
    let id = try #require(r.currentId)
    let json = try #require(try store.db.query("select value from meta where key = ?", [.text("device:\(id)")]) { $0.string(0) }.first)
    let obj = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String]
    #expect(obj == ["id": mac.id, "name": mac.name])
}

@MainActor @Test func reprocessPassesVad() async throws {
    let dir = try tempDir()
    let cmd = try fakePipeline(dir, body: "echo '{\"stage\": \"done\", \"utterances\": 1}'")
    let runner = PipelineRunner(command: cmd, notify: { _, _ in })
    runner.enqueue("rec-a", vad: 0.25)
    await runner.waitUntilIdle()
    let calls = try String(contentsOf: dir.appendingPathComponent("calls.txt"), encoding: .utf8)
    #expect(calls.contains("start process rec-a --vad 0.25"))
}

@Test func quietFilterDefaultMatchesPipelineAndCanBeOff() throws {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let py = try String(contentsOf: repo.appendingPathComponent("pipeline/murmur/paths.py"), encoding: .utf8)
    #expect(py.contains("\"quiet_db\": \(Int(QuietFilter.defaultDb)),"))
    var cfg = AppConfig.load(home: try tempDir())
    #expect(cfg.quietDb == QuietFilter.defaultDb)
    cfg.quietDb = nil
    try cfg.save()
    #expect(AppConfig.load(home: cfg.home).quietDb == nil)
    let raw = try String(contentsOf: cfg.home.appendingPathComponent("config.json"), encoding: .utf8)
    #expect(raw.contains("\"quiet_db\" : null"))          // 写成 null，pipeline 才知道是「不过滤」而不是用默认
    cfg.quietDb = 30
    try cfg.save()
    #expect(AppConfig.load(home: cfg.home).quietDb == 30)
}
