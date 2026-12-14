import Foundation
import Testing
@testable import Murmur

@MainActor @Test func externalDatabaseChangesRefreshTheList() throws {
    let home = try tempDir()
    let model = AppModel(config: AppConfig.load(home: home))
    try model.store.insertRecording(id: "rec-1", startedAt: "2026-11-02T13:49:33+08:00", audioPath: "/x", status: "processing")
    model.checkForChanges()
    let before = model.revision
    model.checkForChanges()
    #expect(model.revision == before)                        // 没变化：不刷新
    // 另一个进程（命令行 / pipeline）把它改成完成
    let other = try RecordingStore(path: home.appendingPathComponent("murmur.sqlite").path)
    try other.setStatus(id: "rec-1", .done)
    model.checkForChanges()
    #expect(model.revision == before + 1)
    #expect(model.recentRecordings().first?.status == .done)
}

@MainActor @Test func firstRecordingInAnEmptyDatabaseRefreshes() throws {
    let model = AppModel(config: AppConfig.load(home: try tempDir()))
    model.checkForChanges()                                  // 空库
    let before = model.revision
    try model.store.insertRecording(id: "rec-1", startedAt: "2026-11-02T13:49:33+08:00", audioPath: "/x", status: "queued")
    model.checkForChanges()
    #expect(model.revision == before + 1)
}

@MainActor @Test func progressOnlyChangesDoNotReloadOpenDocuments() throws {
    // 转写别的录音时，pipeline 每次写进度都会改 updated_at；打开着的文稿不该每 2 秒重读一遍
    let home = try tempDir()
    let model = AppModel(config: AppConfig.load(home: home))
    try model.store.insertRecording(id: "rec-old", startedAt: "2026-11-02T13:00:00+08:00", audioPath: "/x", status: "done")
    try model.store.insertRecording(id: "rec-new", startedAt: "2026-11-02T13:49:33+08:00", audioPath: "/y", status: "processing")
    model.checkForChanges()
    let (rev, list) = (model.revision, model.listRevision)
    let other = try RecordingStore(path: home.appendingPathComponent("murmur.sqlite").path)
    try other.db.execute("update recordings set progress = ?, updated_at = ? where id = ?",
                         [.text("转写 10/400"), .text(ISO8601.nowUTC()), .text("rec-new")])
    model.checkForChanges()
    #expect(model.revision == rev)                   // 文稿数据没变
    #expect(model.listRevision == list + 1)          // 但列表里的进度文字要刷新
    try other.setStatus(id: "rec-new", .done)
    model.checkForChanges()
    #expect(model.revision == rev + 1)               // 转完了：文稿数据要刷新
}

@MainActor @Test func deletingTheSelectedRecordingCallsThePipelineAndSelectsANeighbour() async throws {
    let dir = try tempDir()
    let model = AppModel(config: AppConfig.load(home: dir))
    model.runner.command = try fakePipeline(dir, body: "echo '{\"stage\": \"done\", \"deleted\": \"x\"}'")
    try model.store.insertRecording(id: "rec-1", startedAt: "2026-11-02T10:00:00+08:00", audioPath: "/x", status: "done")
    try model.store.insertRecording(id: "rec-2", startedAt: "2026-11-02T11:00:00+08:00", audioPath: "/y", status: "done")
    model.selection = .recording("rec-2")
    var asked = 0
    await model.delete(model.allRecordings().first { $0.id == "rec-2" }!, confirm: { _ in asked += 1; return false })
    #expect(asked == 1 && model.selection == .recording("rec-2"))          // 取消：什么都没发生
    let calls0 = (try? String(contentsOf: dir.appendingPathComponent("calls.txt"), encoding: .utf8)) ?? ""
    #expect(!calls0.contains("delete"))
    await model.delete(model.allRecordings().first { $0.id == "rec-2" }!, confirm: { _ in true })
    let calls = try String(contentsOf: dir.appendingPathComponent("calls.txt"), encoding: .utf8)
    #expect(calls.contains("start delete rec-2"))
    #expect(model.selection == .recording("rec-1"))
}

@MainActor @Test func busyRecordingsAreNotEvenAsked() async throws {
    let dir = try tempDir()
    let model = AppModel(config: AppConfig.load(home: dir))
    try model.store.insertRecording(id: "rec-1", startedAt: "2026-11-02T10:00:00+08:00", audioPath: "/x", status: "recording")
    var asked = false
    await model.delete(model.allRecordings()[0], confirm: { _ in asked = true; return true })
    #expect(!asked)
}

@MainActor @Test func editingALineCallsThePipelineAndRevertUndoesIt() async throws {
    let dir = try tempDir()
    let model = AppModel(config: AppConfig.load(home: dir))
    model.runner.command = try fakePipeline(dir, body: "echo '{\"stage\": \"done\"}'")
    let u = Utterance(id: "rec-1:1000", start: 1, end: 2, at: "t", speakerLabel: "S1", name: nil, text: "你好。", recordingId: "rec-1")
    let before = model.revision
    let err = await model.editUtterance(u, text: "-你好，世界。")
    #expect(err == nil && model.revision > before)
    _ = await model.revertUtterance(u)
    let calls = try String(contentsOf: dir.appendingPathComponent("calls.txt"), encoding: .utf8)
    #expect(calls.contains("start edit rec-1:1000 -- -你好，世界。"))                  // 用 -- 隔开，以 - 开头的文字不会被当成选项
    #expect(calls.contains("start revert-edit rec-1:1000"))
}

@MainActor @Test func aFailedEditReportsTheError() async throws {
    let dir = try tempDir()
    let model = AppModel(config: AppConfig.load(home: dir))
    model.runner.command = try fakePipeline(dir, body: "echo '{\"error\": \"没有这一句\"}'\nexit 1")
    let u = Utterance(id: "x:1", start: 1, end: 2, at: "t", speakerLabel: "S1", name: nil, text: "a", recordingId: "x")
    #expect(await model.editUtterance(u, text: "b") == "没有这一句")
}

@MainActor @Test func reprocessWithFinerRecognitionPassesTheChunkAndKeepsTheSensitivity() async throws {
    let dir = try tempDir()
    let model = AppModel(config: AppConfig.load(home: dir))
    model.runner.command = try fakePipeline(dir, body: "echo '{\"stage\": \"done\", \"utterances\": 1}'")
    try model.store.insertRecording(id: "rec-1", startedAt: "2026-11-05T13:58:08+08:00", audioPath: "/x", status: "done")
    let r = model.allRecordings()[0]
    model.reprocess(r, sensitivity: Sensitivity.presets[0], detail: .fine)
    await model.runner.waitUntilIdle()
    let calls = try String(contentsOf: dir.appendingPathComponent("calls.txt"), encoding: .utf8)
    #expect(calls.contains("--chunk 10.0"))
    model.reprocess(r, sensitivity: Sensitivity.presets[0], detail: .standard)
    await model.runner.waitUntilIdle()
    let calls2 = try String(contentsOf: dir.appendingPathComponent("calls.txt"), encoding: .utf8)
    #expect(calls2.contains("--chunk 0.0"))
}

@Test func storeReadsTheAsrDetailOfARecording() throws {
    let store = try RecordingStore(path: try tempDir().appendingPathComponent("m.sqlite").path)
    #expect(try store.asrDetail(id: "rec-1") == .standard)
    try store.db.execute("insert or replace into meta values (?, ?)", [.text("asrchunk:rec-1"), .text("10.0")])
    #expect(try store.asrDetail(id: "rec-1") == .fine)
}
