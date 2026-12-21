import Foundation
import Observation
import UserNotifications

/// 怎么启动 pipeline：<audio_python> -I <pipeline>/main.py <命令>，按转写强度包一层 nice / taskpolicy。
struct PipelineCommand: Sendable {
    var executable: String
    var prefix: [String]
    var home: URL
    var intensity: Intensity

    /// App 包里的 Contents/Resources/pipeline；开发时直接跑仓库里的 pipeline/
    static func standard(config: AppConfig) -> PipelineCommand {
        let bundled = Bundle.main.resourceURL?.appendingPathComponent("pipeline/main.py")
        let script = bundled.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("pipeline/main.py")
        return PipelineCommand(executable: config.audioPython, prefix: ["-I", script.path], home: config.home,
                               intensity: config.intensity)
    }

    func launch(_ args: [String]) -> [String] {
        let base = [executable] + prefix + args
        switch intensity {
        case .fast: return base
        case .balanced: return ["/usr/bin/nice", "-n", "10"] + base
        case .quiet: return ["/usr/sbin/taskpolicy", "-b"] + base
        }
    }
}

/// pipeline 每行输出的 JSON
struct ProgressLine: Decodable, Sendable {
    var stage: String?
    var n: Int?
    var total: Int?
    var error: String?
    var utterances: Int?
    var file: String?
}

struct JobProgress: Equatable, Sendable {
    var stage: String
    var n: Int?
    var total: Int?

    var fraction: Double? {
        if stage == "glossary" { return 0.08 }
        if stage == "summary" { return 0.95 }
        guard let n, let total, total > 0 else { return nil }
        // 转写约占 70%，对齐 25%，其余 5%
        switch stage {
        case "transcribe": return 0.05 + 0.7 * Double(n) / Double(total)
        case "align": return 0.75 + 0.25 * Double(n) / Double(total)
        case "tidy": return 0.1 + 0.8 * Double(n) / Double(total)
        default: return nil
        }
    }

    /// pipeline 写进库里的进度文字（run.PROGRESS_TEXT，如「转写 70/413」）还原成进度
    static func fromStored(_ text: String?) -> JobProgress {
        let stages = ["准备音频": "prepare", "识别说话人": "speakers", "转写": "transcribe", "对齐": "align",
                      "比对声音": "voices", "整理": "attribute", "上传到云端": "upload", "云端转写": "cloud"]
        let parts = (text ?? "").split(separator: " ")
        let stage = parts.first.flatMap { stages[String($0)] } ?? "prepare"
        if parts.count == 2 {
            let nt = parts[1].split(separator: "/").compactMap { Int($0) }
            if nt.count == 2 { return JobProgress(stage: stage, n: nt[0], total: nt[1]) }
        }
        return JobProgress(stage: stage)
    }

    var text: String {
        let names = ["upload": "上传到云端", "cloud": "云端转写中", "prepare": "准备音频", "speakers": "识别说话人", "transcribe": "转写中", "align": "对齐中",
                     "voices": "比对声音", "attribute": "整理中", "done": "完成", "glossary": "提取术语中", "tidy": "大模型整理中",
                     "summary": "大模型写纪要",
                     "waiting": "等上一次转写结束", "queued": "排队等待转写"]
        let name = names[stage] ?? stage
        if let n, let total { return "\(name) \(n)/\(total)" }
        return name
    }
}

struct JobResult: Sendable {
    var error: String?
    var utterances: Int?
    var file: String?
}

/// 转写调度：process 一次只跑一个（串行队列）；起名 / 删除声纹 / 重新归属直接跑（秒级）。
/// 进度也会被 pipeline 写进 SQLite，界面拿不到内存进度时可以回退读库。
@MainActor @Observable
final class PipelineRunner {
    private(set) var progress: [String: JobProgress] = [:]
    private(set) var errors: [String: String] = [:]
    private(set) var queue: [String] = []
    private(set) var current: String?
    /// 起名 / 删除声纹后数据变了，界面据此刷新
    private(set) var revision = 0

    @ObservationIgnored var command: PipelineCommand
    @ObservationIgnored private let notify: (String, String) -> Void
    @ObservationIgnored private var worker: Task<Void, Never>?
    @ObservationIgnored var describe: (String) -> String = { $0 }
    @ObservationIgnored private var running: Set<Int32> = []
    @ObservationIgnored private var vads: [String: Double] = [:]
    @ObservationIgnored private var chunks: [String: Double] = [:]
    @ObservationIgnored private var engines: [String: ASREngine] = [:]
    /// 云端任务启动时才取 key（本地任务拿不到），经环境变量交给 pipeline
    @ObservationIgnored var keyProvider: () -> String? = { nil }
    /// 整理任务启动时取 DeepSeek 的 key（选的是 Claude 时返回 nil），经环境变量交给 pipeline；别的任务拿不到
    @ObservationIgnored var cleanupKeyProvider: () -> String? = { nil }
    @ObservationIgnored private var terminating = false

    init(command: PipelineCommand, notify: @escaping (String, String) -> Void = PipelineRunner.systemNotify) {
        self.command = command
        self.notify = notify
    }

    /// 正在用 Claude 整理的录音（手动点的，和转写队列互不排队）
    private(set) var cleaning: Set<String> = []

    var isBusy: Bool { current != nil || !queue.isEmpty || !cleaning.isEmpty || !running.isEmpty }

    /// vad：用这个灵敏度重新转写（界面「重新转写」）；nil = 按录音设备 / 上次选的
    /// chunk：识别更细时长段切到多少秒；0 = 改回标准；nil = 沿用这条录音上次的选择
    func enqueue(_ id: String, vad: Double? = nil, chunk: Double? = nil, engine: ASREngine? = nil) {
        guard id != current, !queue.contains(id) else { return }
        queue.append(id)
        if let vad { vads[id] = vad }
        if let chunk { chunks[id] = chunk }
        if let engine { engines[id] = engine }
        errors[id] = nil
        if worker == nil {
            worker = Task { await self.drain() }
        }
    }

    /// App 退出：清空队列，给正在跑的 pipeline 发 SIGTERM（它会停掉 Qwen 子进程；状态留在 processing，下次启动重排）。
    func terminateAll() {
        terminating = true
        queue.removeAll()
        for pid in running { kill(pid, SIGTERM) }
    }

    func waitUntilIdle() async {
        while let w = worker { await w.value }
    }

    private func drain() async {
        while !queue.isEmpty {
            let id = queue.removeFirst()
            current = id
            progress[id] = JobProgress(stage: "prepare")
            let args = ["process", id] + (vads.removeValue(forKey: id).map { ["--vad", String($0)] } ?? [])
                + (chunks.removeValue(forKey: id).map { ["--chunk", String($0)] } ?? [])
                + (engines.removeValue(forKey: id).map { ["--engine", $0.rawValue] } ?? [])
            let result = await run(args, recordingId: id)
            if terminating {
                errors[id] = nil
            } else if let err = result.error {
                notify("转写失败", "\(describe(id))：\(err)")
            } else {
                notify("转写完成", "\(describe(id))已转写 · \(result.utterances ?? 0) 句")
            }
            current = nil
            revision += 1
        }
        worker = nil
    }

    /// 用大模型整理一条录音（只在用户点了才跑）。返回整理稿路径。
    func cleanup(_ id: String) async -> JobResult {
        guard !cleaning.contains(id) else { return JobResult(error: "已经在整理这条录音") }
        cleaning.insert(id)
        defer { cleaning.remove(id) }
        progress[id] = JobProgress(stage: "tidy")
        let result = await run(["cleanup", id], recordingId: id)
        revision += 1
        return result
    }

    /// 重新归属并重写文稿（改标题后让文稿标题跟着变）
    func reattribute(_ ids: [String]) async -> JobResult {
        await finishEdit(run(["reattribute"] + ids, recordingId: nil))
    }

    func setMe(_ name: String) async -> JobResult {
        await finishEdit(run(["set-me", name], recordingId: nil))
    }

    func enroll(recording: String, label: String, name: String) async -> JobResult {
        await finishEdit(run(["enroll", recording, label, name], recordingId: nil))
    }

    func forget(name: String) async -> JobResult {
        await finishEdit(run(["forget", name], recordingId: nil))
    }

    func reattributeAll() async -> JobResult {
        await finishEdit(run(["reattribute"], recordingId: nil))
    }

    /// 手动改一句的文字（pipeline 存下来并重写文稿）。用 -- 隔开，以 - 开头的文字不会被当成命令行选项。
    func editUtterance(_ id: String, text: String) async -> JobResult {
        await finishEdit(run(["edit", id, "--", text], recordingId: nil))
    }

    func revertUtterance(_ id: String) async -> JobResult {
        await finishEdit(run(["revert-edit", id], recordingId: nil))
    }

    /// 从队列里拿掉还没开始的录音；正在跑的不动。返回是否拿掉了。
    @discardableResult
    func cancelQueued(_ id: String) -> Bool {
        guard let i = queue.firstIndex(of: id) else { return false }
        queue.remove(at: i)
        return true
    }

    /// 删一条录音（数据库记录、录音文件、文稿等，由 pipeline 的 delete 命令做）
    func deleteRecording(_ id: String) async -> JobResult {
        cancelQueued(id)
        progress[id] = nil
        return await finishEdit(run(["delete", id], recordingId: nil))
    }

    func importVoiceprints(path: String) async -> JobResult {
        await finishEdit(run(["import-voiceprints", path], recordingId: nil))
    }

    private func finishEdit(_ r: JobResult) -> JobResult {
        revision += 1
        return r
    }

    /// 跑一条命令，逐行解析进度。onUpdate 每次进度变化后调用（测试用）。
    func run(_ args: [String], recordingId: String?, onUpdate: (() -> Void)? = nil) async -> JobResult {
        let argv = command.launch(args)
        var env = ProcessInfo.processInfo.environment
        env["MURMUR_HOME"] = command.home.path
        env.removeValue(forKey: "PYTHONPATH")
        env.removeValue(forKey: "MURMUR_ASSEMBLYAI_KEY")
        env.removeValue(forKey: "MURMUR_DEEPSEEK_KEY")
        if args.first == "cleanup", let key = cleanupKeyProvider() {
            env["MURMUR_DEEPSEEK_KEY"] = key
        }
        if let i = args.firstIndex(of: "--engine"), args.indices.contains(i + 1), args[i + 1] == ASREngine.assemblyai.rawValue,
           let key = keyProvider() {
            env["MURMUR_ASSEMBLYAI_KEY"] = key
        }
        let stream = Self.spawn(argv, env: env)
        var result = JobResult()
        var pid: Int32?
        for await event in stream {
            switch event {
            case .started(let p):
                pid = p
                running.insert(p)
                if terminating { kill(p, SIGTERM) }
            case .line(let line):
                if let err = line.error { result.error = err }
                if let u = line.utterances { result.utterances = u }
                if let f = line.file { result.file = f }
                if let id = recordingId, let stage = line.stage {
                    progress[id] = JobProgress(stage: stage, n: line.n, total: line.total)
                    onUpdate?()
                }
            case .exit(let code, let tail):
                if code != 0 && result.error == nil {
                    result.error = "转写进程退出码 \(code)" + (tail.isEmpty ? "" : "：\(tail)")
                }
            }
        }
        if let pid { running.remove(pid) }
        if let id = recordingId {
            progress[id] = nil
            errors[id] = result.error
        }
        return result
    }

    enum Event: Sendable {
        case started(Int32)
        case line(ProgressLine)
        case exit(Int32, String)
    }

    nonisolated static func spawn(_ argv: [String], env: [String: String]) -> AsyncStream<Event> {
        AsyncStream { cont in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: argv[0])
            p.arguments = Array(argv.dropFirst())
            p.environment = env
            p.qualityOfService = .utility
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            do { try p.run() } catch {
                cont.yield(.line(ProgressLine(error: "启动转写失败：\(error.localizedDescription)")))
                cont.yield(.exit(-1, ""))
                cont.finish()
                return
            }
            cont.yield(.started(p.processIdentifier))
            DispatchQueue.global(qos: .utility).async {
                // stderr 另起一个线程读完，免得管道写满把 pipeline 卡住
                let errBox = DataBox()
                let errDone = DispatchGroup()
                DispatchQueue.global(qos: .utility).async(group: errDone) {
                    errBox.data = err.fileHandleForReading.readDataToEndOfFile()
                }
                var buffer = Data()
                let decoder = JSONDecoder()
                while true {
                    let chunk = out.fileHandleForReading.availableData
                    if chunk.isEmpty { break }
                    buffer.append(chunk)
                    while let nl = buffer.firstIndex(of: 0x0A) {
                        let lineData = buffer[buffer.startIndex..<nl]
                        buffer.removeSubrange(buffer.startIndex...nl)
                        if let line = try? decoder.decode(ProgressLine.self, from: lineData) {
                            cont.yield(.line(line))
                        }
                    }
                }
                p.waitUntilExit()
                errDone.wait()
                let tail = String(decoding: errBox.data, as: UTF8.self)
                    .split(separator: "\n").suffix(2).joined(separator: " | ")
                cont.yield(.exit(p.terminationStatus, String(tail.suffix(300))))
                cont.finish()
            }
        }
    }

    nonisolated static func systemNotify(title: String, body: String) {
        guard Bundle.main.bundleIdentifier != nil else { return }      // swift test 下没有 bundle
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content,
                                                                     trigger: nil))
    }
}

private final class DataBox: @unchecked Sendable {
    var data = Data()
}
