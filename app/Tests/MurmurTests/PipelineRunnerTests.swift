import Foundation
import Testing
@testable import Murmur

func tempDir() throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("murmur-pr-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

/// 假 pipeline：$1 是命令，$2 是录音 id；把调用记到 calls.txt
func fakePipeline(_ dir: URL, body: String) throws -> PipelineCommand {
    let script = dir.appendingPathComponent("fake.sh")
    try "#!/bin/sh\necho \"start $*\" >> \"\(dir.path)/calls.txt\"\n\(body)\necho \"end $*\" >> \"\(dir.path)/calls.txt\"\n"
        .write(to: script, atomically: true, encoding: .utf8)
    return PipelineCommand(executable: "/bin/sh", prefix: [script.path], home: dir, intensity: .fast)
}

@MainActor @Test func processReportsProgressAndResult() async throws {
    let dir = try tempDir()
    let cmd = try fakePipeline(dir, body: """
        echo '{"stage": "prepare"}'
        echo '{"stage": "transcribe", "n": 12, "total": 41}'
        echo '[asr] 不是 JSON 的行忽略'
        echo '{"stage": "done", "utterances": 97}'
        """)
    var seen: [String] = []
    let runner = PipelineRunner(command: cmd, notify: { _, _ in })
    let result = await runner.run(["process", "rec-1"], recordingId: "rec-1") { seen.append(runner.progress["rec-1"]?.text ?? "") }
    #expect(result.error == nil && result.utterances == 97)
    #expect(seen.contains("转写中 12/41"))
    #expect(runner.progress["rec-1"] == nil)               // 结束后清掉
}

@MainActor @Test func failureLineSurfacesError() async throws {
    let dir = try tempDir()
    let cmd = try fakePipeline(dir, body: "echo '{\"error\": \"Qwen 崩了\"}'\nexit 1")
    let runner = PipelineRunner(command: cmd, notify: { _, _ in })
    let result = await runner.run(["process", "rec-1"], recordingId: "rec-1")
    #expect(result.error == "Qwen 崩了")
    #expect(runner.errors["rec-1"] == "Qwen 崩了")
}

@MainActor @Test func crashWithoutErrorLineStillFails() async throws {
    let dir = try tempDir()
    let cmd = try fakePipeline(dir, body: "exit 3")
    let result = await PipelineRunner(command: cmd, notify: { _, _ in }).run(["process", "r"], recordingId: "r")
    #expect(result.error?.contains("3") == true)
}

@MainActor @Test func processJobsRunOneAtATime() async throws {
    let dir = try tempDir()
    let cmd = try fakePipeline(dir, body: "sleep 0.2\necho '{\"stage\": \"done\", \"utterances\": 1}'")
    var notes: [String] = []
    let runner = PipelineRunner(command: cmd, notify: { _, body in notes.append(body) })
    runner.enqueue("rec-a")
    runner.enqueue("rec-b")
    runner.enqueue("rec-a")                                   // 已在队列里：不重复
    await runner.waitUntilIdle()
    let calls = try String(contentsOf: dir.appendingPathComponent("calls.txt"), encoding: .utf8)
        .split(separator: "\n").map(String.init)
    #expect(calls == ["start process rec-a", "end process rec-a", "start process rec-b", "end process rec-b"])
    #expect(notes.count == 2)
}

@Test func intensityWrapsTheCommand() throws {
    let home = try tempDir()
    func args(_ i: Intensity) -> [String] {
        PipelineCommand(executable: "/py", prefix: ["-I", "/m.py"], home: home, intensity: i).launch(["process", "r"])
    }
    #expect(args(.fast) == ["/py", "-I", "/m.py", "process", "r"])
    #expect(args(.balanced) == ["/usr/bin/nice", "-n", "10", "/py", "-I", "/m.py", "process", "r"])
    #expect(args(.quiet) == ["/usr/sbin/taskpolicy", "-b", "/py", "-I", "/m.py", "process", "r"])
}

@Test func configKeepsOtherKeysWhenIntensityChanges() throws {
    let home = try tempDir()
    try #"{"me": "Alex", "audio_python": "/x/python"}"#.write(to: home.appendingPathComponent("config.json"),
                                                               atomically: true, encoding: .utf8)
    var cfg = AppConfig.load(home: home)
    #expect(cfg.intensity == .balanced && cfg.audioPython == "/x/python")
    cfg.intensity = .quiet
    try cfg.save()
    let again = AppConfig.load(home: home)
    #expect(again.intensity == .quiet && again.audioPython == "/x/python" && again.me == "Alex")
}

@MainActor @Test func terminateSendsSigtermToRunningJob() async throws {
    let dir = try tempDir()
    let cmd = try fakePipeline(dir, body: """
        trap 'echo "term" >> "\(dir.path)/calls.txt"; exit 143' TERM
        echo '{"stage": "transcribe", "n": 1, "total": 41}'
        sleep 10 >/dev/null 2>&1 & wait
        """)
    let runner = PipelineRunner(command: cmd, notify: { _, _ in })
    runner.enqueue("rec-a")
    runner.enqueue("rec-b")
    for _ in 0..<50 where runner.progress["rec-a"]?.stage != "transcribe" { try await Task.sleep(for: .milliseconds(50)) }
    let started = Date()
    runner.terminateAll()
    await runner.waitUntilIdle()
    #expect(Date().timeIntervalSince(started) < 3)
    let calls = try String(contentsOf: dir.appendingPathComponent("calls.txt"), encoding: .utf8)
    #expect(calls.contains("term") && !calls.contains("rec-b"))      // 队列里剩下的不再启动
}

@Test func storedProgressTextIsParsedBack() {
    #expect(JobProgress.fromStored("转写 70/413") == JobProgress(stage: "transcribe", n: 70, total: 413))
    #expect(JobProgress.fromStored("识别说话人").text == "识别说话人")
    #expect(JobProgress.fromStored(nil).stage == "prepare")
    #expect(JobProgress.fromStored("比对声音") == JobProgress(stage: "voices"))
    #expect(JobProgress(stage: "voices").text == "比对声音")
    #expect(JobProgress.fromStored("转写 70/413").text == "转写中 70/413")
}

@Test func cleanupPathMatchesPipeline() {
    // 和 pipeline/murmur/cleanup.py path_for 一致：文稿同名，后缀 .整理.md
    let r = Recording(id: "rec-20261102-134933", startedAt: "2026-11-02T13:49:33+08:00", status: .done,
                      audioPath: "/x.m4a")
    #expect(r.cleanupURL(home: URL(fileURLWithPath: "/h")).path == "/h/transcripts/2026-11-02 13.49.33.整理.md")
}

@Test func cleanupProgressText() {
    #expect(JobProgress(stage: "tidy", n: 2, total: 7).text == "大模型整理中 2/7")
    #expect(JobProgress(stage: "summary").text == "大模型写纪要")
    #expect((JobProgress(stage: "tidy", n: 7, total: 7).fraction ?? 0) < (JobProgress(stage: "summary").fraction ?? 0))
}

@MainActor @Test func cleanupRunsTheCommandAndReturnsTheFile() async throws {
    let dir = try tempDir()
    let cmd = try fakePipeline(dir, body: """
        echo '{"stage": "tidy", "n": 1, "total": 3}'
        echo '{"stage": "summary"}'
        echo '{"stage": "done", "file": "/x/整理.md"}'
        """)
    let runner = PipelineRunner(command: cmd, notify: { _, _ in })
    let result = await runner.cleanup("rec-a")
    #expect(result.error == nil && result.file == "/x/整理.md")
    #expect(runner.progress["rec-a"] == nil && runner.cleaning.isEmpty)
    let calls = try String(contentsOf: dir.appendingPathComponent("calls.txt"), encoding: .utf8)
    #expect(calls.contains("start cleanup rec-a"))
}

@MainActor @Test func cleanupFailureIsReportedAndSecondClickIsRefusedWhileRunning() async throws {
    let dir = try tempDir()
    let cmd = try fakePipeline(dir, body: "sleep 0.3\necho '{\"error\": \"Claude Code 调用失败：403\"}'\nexit 1")
    let runner = PipelineRunner(command: cmd, notify: { _, _ in })
    let first = Task { await runner.cleanup("rec-a") }
    await Task.yield()
    #expect(runner.cleaning == ["rec-a"] && runner.isBusy)
    let second = await runner.cleanup("rec-a")
    #expect(second.error == "已经在整理这条录音")
    let result = await first.value
    #expect(result.error == "Claude Code 调用失败：403" && result.file == nil)
    #expect(runner.errors["rec-a"] == "Claude Code 调用失败：403")
}

@Test func cleanupConfirmationIsRemembered() throws {
    var cfg = AppConfig.load(home: try tempDir())
    #expect(cfg.cleanupConfirmed == false)
    cfg.cleanupConfirmed = true
    try cfg.save()
    #expect(AppConfig.load(home: cfg.home).cleanupConfirmed == true)
}

@MainActor @Test func deleteRunsTheDeleteCommandAndDropsAQueuedJob() async throws {
    let dir = try tempDir()
    let cmd = try fakePipeline(dir, body: "echo '{\"stage\": \"done\", \"deleted\": \"rec-b\"}'")
    let runner = PipelineRunner(command: cmd, notify: { _, _ in })
    let result = await runner.deleteRecording("rec-b")
    #expect(result.error == nil)
    let calls = try String(contentsOf: dir.appendingPathComponent("calls.txt"), encoding: .utf8)
    #expect(calls.contains("start delete rec-b"))
    // 排着队还没开始的，先从队列里拿掉
    let slow = try fakePipeline(try tempDir(), body: "sleep 0.3\necho '{\"stage\": \"done\", \"utterances\": 1}'")
    let r2 = PipelineRunner(command: slow, notify: { _, _ in })
    r2.enqueue("rec-a")
    r2.enqueue("rec-b")
    #expect(r2.cancelQueued("rec-b") && !r2.queue.contains("rec-b"))
    #expect(!r2.cancelQueued("rec-a") || r2.current == nil)           // 正在跑的不能取消
    await r2.waitUntilIdle()
}

@MainActor @Test func enqueueCanPassTheAsrChunkOption() async throws {
    let dir = try tempDir()
    let cmd = try fakePipeline(dir, body: "echo '{\"stage\": \"done\", \"utterances\": 1}'")
    let runner = PipelineRunner(command: cmd, notify: { _, _ in })
    runner.enqueue("rec-a", vad: 0.3, chunk: 10)
    runner.enqueue("rec-b", chunk: 0)
    runner.enqueue("rec-c")
    await runner.waitUntilIdle()
    let calls = try String(contentsOf: dir.appendingPathComponent("calls.txt"), encoding: .utf8)
    #expect(calls.contains("start process rec-a --vad 0.3 --chunk 10.0"))
    #expect(calls.contains("start process rec-b --chunk 0.0"))                 // 0 = 改回标准
    #expect(calls.contains("start process rec-c\n"))                           // 没选就不带参数，沿用录音上的选择
}

@MainActor @Test func cloudJobsPassTheEngineAndTheKeyOnlyForCloud() async throws {
    let dir = try tempDir()
    let cmd = try fakePipeline(dir, body: "echo \"KEY=[$MURMUR_ASSEMBLYAI_KEY]\" >> \"\(dir.path)/env.txt\"\necho '{\"stage\": \"done\", \"utterances\": 1}'")
    let runner = PipelineRunner(command: cmd, notify: { _, _ in })
    runner.keyProvider = { "secret-key" }
    runner.enqueue("rec-a", engine: .assemblyai)
    runner.enqueue("rec-b", engine: .local)
    runner.enqueue("rec-c")
    await runner.waitUntilIdle()
    let calls = try String(contentsOf: dir.appendingPathComponent("calls.txt"), encoding: .utf8)
    #expect(calls.contains("start process rec-a --engine assemblyai"))
    #expect(calls.contains("start process rec-b --engine local"))
    #expect(calls.contains("start process rec-c\n"))
    let env = try String(contentsOf: dir.appendingPathComponent("env.txt"), encoding: .utf8).split(separator: "\n").map(String.init)
    #expect(env == ["KEY=[secret-key]", "KEY=[]", "KEY=[]"])            // 只有云端任务带 key，本地任务拿不到
}

@Test func progressNamesForTheCloudStages() {
    #expect(JobProgress(stage: "upload").text == "上传到云端")
    #expect(JobProgress(stage: "cloud").text == "云端转写中")
    #expect(JobProgress.fromStored("上传到云端").stage == "upload")
    #expect(JobProgress.fromStored("云端转写").stage == "cloud")
}
