import Foundation
import Testing
@testable import Murmur

@Test func settingsDefaultsAndRoundTrip() throws {
    let home = try tempDir()
    var c = AppConfig.load(home: home)
    #expect(c.autoTranscribe && c.hotkeyEnabled && c.me == "我")
    c.autoTranscribe = false
    c.hotkeyEnabled = false
    try c.save()
    let again = AppConfig.load(home: home)
    #expect(!again.autoTranscribe && !again.hotkeyEnabled)
}

@Test func engineCheckListsMissingRuntimes() throws {
    let home = try tempDir()
    var c = AppConfig.load(home: home)
    c.raw["audio_python"] = home.appendingPathComponent("nope/audio/python").path
    c.raw["qwen_python"] = home.appendingPathComponent("nope/qwen/python").path
    let missing = EngineCheck.missing(config: c)
    #expect(missing.count == 2)
    #expect(missing.contains(home.appendingPathComponent("nope/audio/python").path))
    // 都存在 → 没有缺的
    let a = home.appendingPathComponent("a-python"), q = home.appendingPathComponent("q-python")
    FileManager.default.createFile(atPath: a.path, contents: Data())
    FileManager.default.createFile(atPath: q.path, contents: Data())
    c.raw["audio_python"] = a.path
    c.raw["qwen_python"] = q.path
    #expect(EngineCheck.missing(config: c).isEmpty)
}

@MainActor @Test func finishedRecordingIsHeldWhenAutoTranscribeIsOff() throws {
    let home = try tempDir()
    var cfg = AppConfig.load(home: home)
    cfg.autoTranscribe = false
    let model = AppModel(config: cfg)
    try model.store.insertRecording(id: "rec-1", startedAt: "2026-11-02T13:49:33+08:00", audioPath: "/x", status: "recording")
    try model.store.finishRecording(id: "rec-1", endedAt: "2026-11-02T13:50:33+08:00", duration: 60)
    model.recordingFinished("rec-1")
    #expect(try model.store.recording(id: "rec-1")?.status == .recorded)
    #expect(model.runner.progress["rec-1"] == nil)
}

@MainActor @Test func manualTranscribeAfterHoldingPicksTheEngine() async throws {
    let dir = try tempDir()
    let model = AppModel(config: AppConfig.load(home: dir))
    model.runner.command = try fakePipeline(dir, body: "echo '{\"stage\": \"done\", \"utterances\": 1}'")
    try model.store.insertRecording(id: "rec-1", startedAt: "2026-11-02T10:00:00+08:00", audioPath: "/x", status: "recorded")
    let r = model.allRecordings()[0]
    var noKey = 0, asked = 0
    model.prompts = AppModel.Prompts(noKey: { noKey += 1 }, confirmCloud: { asked += 1; return false })
    func calls() -> String { (try? String(contentsOf: dir.appendingPathComponent("calls.txt"), encoding: .utf8)) ?? "" }

    model.keyProvider = { nil }
    model.transcribeNow(r, engine: .assemblyai)
    #expect(noKey == 1 && asked == 0 && !calls().contains("process"))                // 没 key：提示去设置，不排队
    #expect(try model.store.recording(id: "rec-1")?.status == .recorded)             // 还是「已录音」，等用户再点

    model.keyProvider = { "K" }
    model.transcribeNow(r, engine: .assemblyai)
    #expect(asked == 1 && !calls().contains("process"))                              // 取消上传确认：不转写

    model.transcribeNow(r, engine: .local)                                          // 本地：不问、不要 key
    await model.runner.waitUntilIdle()
    #expect(asked == 1 && calls().contains("--engine local"))
}

@MainActor @Test func settingTogglesPersist() throws {
    let home = try tempDir()
    let model = AppModel(config: AppConfig.load(home: home))
    model.setAutoTranscribe(false)
    model.setHotkeyEnabled(false)
    #expect(!AppConfig.load(home: home).autoTranscribe && !AppConfig.load(home: home).hotkeyEnabled)
    #expect(!model.hotkeyActive)
    model.setHotkeyEnabled(true)
    #expect(model.hotkeyActive)
}

@MainActor @Test func audioSourceChoicePersistsAndDrivesTheRecorderAndSensitivityDevice() throws {
    let home = try tempDir()
    let model = AppModel(config: AppConfig.load(home: home))
    #expect(model.recorder.preferredSource == .mic)
    model.setAudioSource(.system)
    #expect(model.recorder.preferredSource == .system)
    #expect(AppConfig.load(home: home).audioSource == .system)
    #expect(model.sensitivityDevice == AudioSource.system.pseudoDevice)      // 灵敏度按「系统声音」单独记
    model.setAudioSource(.both)
    #expect(model.sensitivityDevice == AudioSource.both.pseudoDevice)
    // 重开 App 后沿用
    #expect(AppModel(config: AppConfig.load(home: home)).recorder.preferredSource == .both)
}

@Test func engineDefaultsToLocalAndPersists() throws {
    let home = try tempDir()
    var c = AppConfig.load(home: home)
    #expect(c.asrEngine == .local && !c.cloudConfirmed)
    c.asrEngine = .assemblyai
    c.cloudConfirmed = true
    try c.save()
    let again = AppConfig.load(home: home)
    #expect(again.asrEngine == .assemblyai && again.cloudConfirmed)
}

@MainActor @Test func choosingTheCloudEngineNeedsAKeyAndAConfirmation() async throws {
    let dir = try tempDir()
    let model = AppModel(config: AppConfig.load(home: dir))
    model.runner.command = try fakePipeline(dir, body: "echo '{\"stage\": \"done\", \"utterances\": 1}'")
    try model.store.insertRecording(id: "rec-1", startedAt: "2026-11-02T10:00:00+08:00", audioPath: "/x", status: "done")
    let r = model.allRecordings()[0]
    var noKey = 0, asked = 0, editAsked: [Int] = []
    model.prompts = AppModel.Prompts(
        noKey: { noKey += 1 }, confirmCloud: { asked += 1; return asked > 1 },       // 第一次点「取消」，第二次点「上传」
        confirmEdits: { n in editAsked.append(n); return true })
    let sens = Sensitivity.presets[1]
    func calls() -> String { (try? String(contentsOf: dir.appendingPathComponent("calls.txt"), encoding: .utf8)) ?? "" }

    model.keyProvider = { nil }
    model.reprocess(r, sensitivity: sens, engine: .assemblyai)
    #expect(noKey == 1 && asked == 0 && !calls().contains("process"))                // 没 key：提示去设置，不排队

    model.keyProvider = { "K" }
    model.reprocess(r, sensitivity: sens, engine: .assemblyai)
    #expect(asked == 1 && !calls().contains("process") && !model.config.cloudConfirmed)   // 取消：什么都没发生
    model.reprocess(r, sensitivity: sens, engine: .assemblyai)
    await model.runner.waitUntilIdle()
    #expect(asked == 2 && calls().contains("--engine assemblyai") && model.config.cloudConfirmed)
    model.reprocess(r, sensitivity: sens, engine: .assemblyai)                       // 以后不再问
    await model.runner.waitUntilIdle()
    #expect(asked == 2)

    model.reprocess(r, sensitivity: sens, engine: .local)                            // 本地：不问、不要 key
    await model.runner.waitUntilIdle()
    #expect(asked == 2 && noKey == 1 && calls().contains("--engine local"))
}

@MainActor @Test func reprocessingARecordingWithEditsWarnsFirst() async throws {
    let dir = try tempDir()
    let model = AppModel(config: AppConfig.load(home: dir))
    model.runner.command = try fakePipeline(dir, body: "echo '{\"stage\": \"done\", \"utterances\": 1}'")
    try model.store.insertRecording(id: "rec-1", startedAt: "2026-11-02T10:00:00+08:00", audioPath: "/x", status: "done")
    try model.store.db.execute("insert into meta values (?, ?)", [.text("edit:rec-1:1000"), .text("{}")])
    try model.store.db.execute("insert into meta values (?, ?)", [.text("edit:rec-1:2000"), .text("{}")])
    var counts: [Int] = []
    var proceed = false
    model.prompts = AppModel.Prompts(noKey: {}, confirmCloud: { true }, confirmEdits: { n in counts.append(n); return proceed })
    let r = model.allRecordings()[0]
    model.reprocess(r, sensitivity: Sensitivity.presets[1], engine: .local)
    #expect(counts == [2] && model.runner.queue.isEmpty && model.runner.current == nil)      // 取消：不转写
    proceed = true
    model.reprocess(r, sensitivity: Sensitivity.presets[1], engine: .local)
    await model.runner.waitUntilIdle()
    let calls = try String(contentsOf: dir.appendingPathComponent("calls.txt"), encoding: .utf8)
    #expect(counts == [2, 2] && calls.contains("process"))
}

@Test func cleanupProviderDefaultsToClaudeAndEachProviderIsConfirmedSeparately() throws {
    let home = try tempDir()
    var c = AppConfig.load(home: home)
    #expect(c.cleanupProvider == .claude)
    c.cleanupConfirmed = true                                            // 以前确认过 Claude
    c.cleanupProvider = .deepseek
    try c.save()
    var again = AppConfig.load(home: home)
    #expect(again.cleanupProvider == .deepseek && again.raw["cleanup_provider"] as? String == "deepseek")   // pipeline 读同一个键
    #expect(again.cleanupConfirmed(for: .claude) && !again.cleanupConfirmed(for: .deepseek))   // 不算同意发给 DeepSeek
    again.setCleanupConfirmed(for: .deepseek)
    #expect(again.cleanupConfirmed(for: .deepseek))
}

@MainActor @Test func deepseekCleanupNeedsAKeyAndPassesItOnlyToTheCleanupJob() async throws {
    let dir = try tempDir()
    let model = AppModel(config: AppConfig.load(home: dir))
    model.runner.command = try fakePipeline(dir, body: """
        echo "$1 KEY=[$MURMUR_DEEPSEEK_KEY]" >> "\(dir.path)/env.txt"
        echo '{"stage": "done", "file": "/tmp/x.md", "utterances": 1}'
        """)
    try model.store.insertRecording(id: "rec-1", startedAt: "2026-11-02T10:00:00+08:00", audioPath: "/x", status: "done")
    let r = model.allRecordings()[0]
    var noKey = 0, asked: [CleanupProvider] = []
    model.prompts.noCleanupKey = { noKey += 1 }
    model.prompts.confirmCleanup = { p in asked.append(p); return (true, true) }
    func env() -> [String] {
        ((try? String(contentsOf: dir.appendingPathComponent("env.txt"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    model.setCleanupProvider(.deepseek)
    model.deepseekKeyProvider = { nil }
    model.cleanup(r)
    #expect(noKey == 1 && asked.isEmpty)                                 // 没 key：提示去设置，不发

    model.deepseekKeyProvider = { "sk-ds" }
    model.cleanup(r)
    while model.runner.cleaning.contains("rec-1") || env().isEmpty { try await Task.sleep(for: .milliseconds(20)) }
    #expect(asked == [.deepseek] && model.config.cleanupConfirmed(for: .deepseek))
    #expect(env() == ["cleanup KEY=[sk-ds]"])

    _ = await model.runner.run(["reattribute"], recordingId: nil)        // 别的任务拿不到 key
    model.setCleanupProvider(.claude)
    _ = await model.runner.run(["cleanup", "rec-1"], recordingId: "rec-1")   // 选回 Claude 也不带
    #expect(env() == ["cleanup KEY=[sk-ds]", "reattribute KEY=[]", "cleanup KEY=[]"])
}

@Test func optionalQwenDoesNotReportAMissingDependency() throws {
    let home = try tempDir()
    var cfg = AppConfig.load(home: home)
    cfg.raw["local_asr_installed"] = false
    #expect(EngineCheck.missing(config: cfg) == [cfg.audioPython])
    cfg.raw["audio_python"] = "/bin/sh"
    #expect(EngineCheck.missing(config: cfg).isEmpty)
}
