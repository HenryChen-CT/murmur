import AppKit
import AVFoundation
import Foundation
import Observation
import UserNotifications

/// 把数据库、录音、转写调度、快捷键接在一起；整个 App 只有一份。
@MainActor @Observable
final class AppModel {
    let store: RecordingStore
    let recorder: Recorder
    let runner: PipelineRunner
    let updater: AppUpdater
    var config: AppConfig
    /// 界面刷新用：录音、转写、起名后递增
    private(set) var revision = 0
    /// 列表（进度文字、状态）刷新用；比 revision 勤：转写进度每次变化都会递增它，但不会让打开着的文稿重读
    private(set) var listRevision = 0
    private(set) var startupError: String?
    /// 当前可用的录音设备，插拔时刷新
    private(set) var inputDevices: [InputDevice] = []
    /// 主窗口：侧边栏选中项；从搜索结果跳到某一句时 focusUtterance 是那一句的 id
    var selection: SidebarItem?
    var focusUtterance: String?
    /// 文稿页右侧栏当前显示哪一页
    var inspectorTab: InspectorTab = .speakers
    let player = AudioPlayer()

    /// 云端识别的 key（默认读钥匙串）；测试里可替换
    @ObservationIgnored var keyProvider: () -> String? = { KeyStore.read() }
    /// 整理稿用 DeepSeek 时的 key（默认读钥匙串）；测试里可替换
    @ObservationIgnored var deepseekKeyProvider: () -> String? = { KeyStore.read(service: KeyStore.deepseek) }

    /// 会弹窗的确认，集中放在这里，测试里可替换
    @MainActor struct Prompts {
        var noKey: @MainActor () -> Void = AppModel.alertNoKey
        var noCleanupKey: @MainActor () -> Void = AppModel.alertNoDeepSeekKey
        var confirmCleanup: @MainActor (CleanupProvider) -> (ok: Bool, remember: Bool) = AppModel.confirmCleanup
        var confirmCloud: @MainActor () -> Bool = AppModel.confirmCloud
        var confirmEdits: @MainActor (Int) -> Bool = AppModel.confirmEdits
    }
    @ObservationIgnored var prompts = Prompts()

    @ObservationIgnored private var hotKey: HotKey?
    @ObservationIgnored private var micPrompt: MicPromptController?
    /// 打开设置时要跳到哪一页（用完清掉）
    var requestedSettingsTab: SettingsTab?
    @ObservationIgnored private var refreshTimer: Timer?
    /// 上次看到的录音表最新更新时间；别的进程（命令行、pipeline）改了库，App 也能发现
    @ObservationIgnored private var lastSeenUpdate: String?
    @ObservationIgnored private var lastSeenStable: String?
    @ObservationIgnored private var checkedOnce = false

    init(config: AppConfig = AppConfig.load()) {
        self.config = config
        try? FileManager.default.createDirectory(at: config.home, withIntermediateDirectories: true)
        let store: RecordingStore
        do {
            store = try RecordingStore(path: config.home.appendingPathComponent("murmur.sqlite").path)
        } catch {
            fatalError("打不开 Murmur 数据库：\(error)")
        }
        self.store = store
        recorder = Recorder(store: store, home: config.home)
        runner = PipelineRunner(command: .standard(config: config))
        updater = AppUpdater(home: config.home)
        updater.isRecordingProvider = { [weak self] in (self?.recorder.state ?? .idle) != .idle }
        updater.isPipelineBusyProvider = { [weak self] in self?.runner.isBusy ?? false }
        updater.installedRuntimeVersionProvider = { [weak self] in self?.config.installedRuntimeVersion ?? 1 }
        runner.keyProvider = { [weak self] in MainActor.assumeIsolated { self?.keyProvider() } }
        runner.cleanupKeyProvider = { [weak self] in
            MainActor.assumeIsolated { self?.config.cleanupProvider == .deepseek ? self?.deepseekKeyProvider() : nil }
        }
        runner.describe = { id in Self.describe(id, store: store) }
        recorder.preferredInput = config.inputDevice
        recorder.preferredSource = config.audioSource
        recorder.onFinished = { [weak self] id in self?.recordingFinished(id) }
    }

    /// 启动时：上次没录完的排队；queued 和中断的 processing 重新转写；注册快捷键。
    func start() {
        updater.loadPostUpdateState()
        refreshPalette()
        _ = try? store.backfillSeqs()            // 早于序号功能的录音按时间补号
        recorder.recoverOnLaunch()
        let pending = ((try? store.recordings(status: .queued)) ?? []) + ((try? store.recordings(status: .processing)) ?? [])
        // 预览模式（开发截图）不自动转写，库里的进度原样显示
        if ProcessInfo.processInfo.environment["MURMUR_PREVIEW"] == nil {
            for r in pending.sorted(by: { $0.startedAt < $1.startedAt }) { queueJob(r.id) }
        }
        applyHotkey()
        startMicPrompt()
        // 用 async 版：回调版的闭包在后台线程被调用，Swift 6 会判定违反 MainActor 隔离直接中止 App（11-02 实测崩溃）
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
        // 每 2 秒看一眼库有没有变（进度、别的进程改的状态），变了才刷新
        let t = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkForChanges() }
        }
        RunLoop.main.add(t, forMode: .common)
        refreshTimer = t
        refreshInputDevices()
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshInputDevices() }
            }
        }
        // 自己监听退出：不靠 AppDelegate（它拿到 model 的时机取决于弹窗有没有打开过，11-02 实测退出时转写没停）
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil,
                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.willTerminate() }
        }
    }

    /// 录完：自动转写开着就排队；关着就停在「已录音」等用户手动开始
    func recordingFinished(_ id: String) {
        if config.autoTranscribe {
            queueJob(id)
        } else {
            try? store.setStatus(id: id, .recorded)
        }
        bump()
    }

    /// 关掉「录完自动转写」后手动开始。engine = nil 时按这条录音上次用的 / 默认引擎。
    /// 选云端和「重新转写」一样：没 key 先提示去设置，第一次用先确认音频会上传。
    func transcribeNow(_ r: Recording, engine choice: ASREngine? = nil) {
        if choice == .assemblyai {
            guard keyProvider() != nil else { prompts.noKey(); return }
            if !config.cloudConfirmed {
                guard prompts.confirmCloud() else { return }
                config.cloudConfirmed = true
                try? config.save()
            }
        }
        try? store.setStatus(id: r.id, .queued)
        queueJob(r.id, engine: choice)
        bump()
    }

    /// 重试（转写失败后）：沿用这条录音原来的引擎
    func retry(_ r: Recording) { queueJob(r.id) }

    /// 这条录音这次该用哪个引擎：明确选的 > 这条录音上次用的 > 默认。总是明确传给 pipeline，
    /// 这样只有云端任务才会拿到 key。
    func engine(for id: String, choice: ASREngine? = nil) -> ASREngine {
        choice ?? (try? store.recording(id: id))?.engine ?? config.asrEngine
    }

    func queueJob(_ id: String, vad: Double? = nil, chunk: Double? = nil, engine choice: ASREngine? = nil) {
        let selected = engine(for: id, choice: choice)
        if selected == .local && config.raw["local_asr_installed"] as? Bool == false {
            try? store.setStatus(id: id, .recorded)
            let alert = NSAlert()
            alert.messageText = "尚未安装本地转写模型"
            alert.informativeText = "请按 AGENT_INSTALL.md 补装本地转写，或手动选择云端识别。"
            alert.runModal()
            return
        }
        if selected == .assemblyai && !config.cloudConfirmed {
            guard keyProvider() != nil, prompts.confirmCloud() else {
                try? store.setStatus(id: id, .recorded)
                return
            }
            config.cloudConfirmed = true
            try? config.save()
        }
        runner.enqueue(id, vad: vad, chunk: chunk, engine: selected)
    }

    var hotkeyActive: Bool { hotKey != nil }

    private func applyHotkey() {
        hotKey?.unregister()
        hotKey = nil
        guard config.hotkeyEnabled else { return }
        hotKey = HotKey { [weak self] in Task { await self?.recorder.toggle() } }
    }

    func setHotkeyEnabled(_ on: Bool) {
        config.hotkeyEnabled = on
        try? config.save()
        applyHotkey()
    }

    private func startMicPrompt() {
        // 开发用的预览 / 自测不监测麦克风
        let env = ProcessInfo.processInfo.environment
        guard env["MURMUR_PREVIEW"] == nil, env["MURMUR_SELFTEST"] == nil else { return }
        let controller = MicPromptController(recorder: recorder)
        controller.filter = { [weak self] in
            (self?.config.micPromptIgnoredApps ?? [], self?.config.micPromptExtraApps ?? [])
        }
        controller.hold = { [weak self] in self?.updater.isInProgress ?? false }
        micPrompt = controller
        controller.setEnabled(config.micPromptEnabled)
    }

    func setMicPromptEnabled(_ on: Bool) {
        config.micPromptEnabled = on
        try? config.save()
        micPrompt?.setEnabled(on)
    }

    func setAutoTranscribe(_ on: Bool) {
        config.autoTranscribe = on
        try? config.save()
    }

    /// 缺失的转写引擎路径；空 = 就绪
    var missingEngines: [String] { EngineCheck.missing(config: config) }

    func revealDataFolder() {
        NSWorkspace.shared.activateFileViewerSelecting([config.home])
    }

    func willTerminate() {
        recorder.stop()
        runner.terminateAll()
    }

    func bump() {
        revision += 1
        refreshPalette()
    }

    /// 说话人颜色按登记顺序分配
    func refreshPalette() {
        SpeakerPalette.order = (try? store.enrollOrder()) ?? []
    }

    // MARK: 主窗口

    func allRecordings() -> [Recording] {
        _ = revision; _ = listRevision; _ = runner.revision
        return (try? store.recordings()) ?? []
    }

    func audioURL(_ r: Recording) -> URL { URL(fileURLWithPath: r.audioPath) }

    func openUtterance(_ u: Utterance) {
        focusUtterance = u.id
        selection = .recording(u.recordingId)
    }

    func rename(_ r: Recording, title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t != (r.title ?? "") else { return }
        try? store.setTitle(id: r.id, t.isEmpty ? nil : t)
        bump()
        Task { _ = await runner.reattribute([r.id]); bump() }          // 文稿的标题跟着改
    }

    func enroll(_ r: Recording, label: String, name: String) async -> String? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return nil }
        let result = await runner.enroll(recording: r.id, label: label, name: n)
        bump()
        return result.error
    }

    func forget(_ name: String) async {
        _ = await runner.forget(name: name)
        bump()
    }

    func setMe(_ name: String) async {
        _ = await runner.setMe(name)
        config = AppConfig.load(home: config.home)
        bump()
    }

    /// 开发截图用：MURMUR_SELECT = latest | voices | search:<词> | <录音 id>
    func applyPreviewSelection(_ spec: String?) {
        guard let spec else { return }
        switch spec {
        case "voices": selection = .voices
        case let s where s.hasPrefix("search:"): selection = .search; previewQuery = String(s.dropFirst(7))
        case "latest": selection = allRecordings().first(where: { $0.status == .done }).map { .recording($0.id) }
        default: selection = .recording(spec)
        }
    }
    var previewQuery = ""

    func checkForChanges() {
        let latest = try? store.lastUpdate()
        let stable = try? store.lastStableUpdate()
        defer { checkedOnce = true }
        if latest != lastSeenUpdate {
            lastSeenUpdate = latest
            if checkedOnce { listRevision += 1 }
        }
        if stable != lastSeenStable {
            lastSeenStable = stable
            if checkedOnce { bump() }
        }
    }

    func setIntensity(_ i: Intensity) {
        config.intensity = i
        try? config.save()
        runner.command.intensity = i
    }

    func refreshInputDevices() {
        inputDevices = InputDevice.available()
    }

    /// nil = 跟随系统；下一次开始录音时生效
    func setInputDevice(_ d: InputDevice?) {
        config.inputDevice = d
        try? config.save()
        recorder.preferredInput = d
    }

    /// 音源：下一次开始录音时生效
    func setAudioSource(_ s: AudioSource) {
        config.audioSource = s
        try? config.save()
        recorder.preferredSource = s
    }

    /// 灵敏度设置作用的设备：系统声音 / 混音时是对应的「虚拟设备」；录麦克风时选了设备就是它，跟随系统时是系统默认输入
    var sensitivityDevice: InputDevice? {
        if let d = config.audioSource.pseudoDevice { return d }
        return InputDevice.resolve(preferred: config.inputDevice?.id, preferredName: config.inputDevice?.name,
                            available: inputDevices, systemDefault: InputDevice.systemDefault()).device
    }

    var currentSensitivity: Sensitivity {
        Sensitivity.preset(for: config.vadThreshold(for: sensitivityDevice?.id))
    }

    /// 只影响以后的转写；已转写的录音用「重新转写」
    func setSensitivity(_ s: Sensitivity) {
        guard let d = sensitivityDevice else { return }
        config.setVadThreshold(s.threshold, for: d.id)
        try? config.save()
    }

    /// 改小声过滤：马上对所有录音重新归属（秒级，不重跑 ASR），文稿跟着更新
    func setQuietDb(_ db: Double?) {
        config.quietDb = db
        try? config.save()
        Task {
            _ = await runner.reattributeAll()
            bump()
        }
    }

    /// 某条录音会用（或上次用）的灵敏度
    func sensitivity(for r: Recording) -> Sensitivity {
        if let v = try? store.vad(id: r.id) { return Sensitivity.preset(for: v) }
        let d = try? store.device(id: r.id)
        return Sensitivity.preset(for: config.vadThreshold(for: d?.id))
    }

    /// 这条录音上次用的识别粒度
    func asrDetail(for r: Recording) -> ASRDetail { (try? store.asrDetail(id: r.id)) ?? .standard }

    /// detail / engine 为 nil = 沿用这条录音上次的选择。
    /// 选云端：没 key 先提示去设置；第一次用先确认「音频会上传」；这条有手动编辑过的句子，重转会让它们对不上，也先确认。
    func reprocess(_ r: Recording, sensitivity: Sensitivity, detail: ASRDetail? = nil, engine: ASREngine? = nil) {
        if engine == .assemblyai {
            guard keyProvider() != nil else { prompts.noKey(); return }
            if !config.cloudConfirmed {
                guard prompts.confirmCloud() else { return }
                config.cloudConfirmed = true
                try? config.save()
            }
        }
        let edits = (try? store.editedIds(recordingId: r.id).count) ?? 0
        if edits > 0, !prompts.confirmEdits(edits) { return }
        try? store.setStatus(id: r.id, .queued)
        queueJob(r.id, vad: sensitivity.threshold, chunk: detail?.chunkSeconds, engine: engine)
        bump()
    }

    /// 设置里改默认引擎（新录音用它）；选云端同样要有 key 并确认
    func setDefaultEngine(_ e: ASREngine) {
        if e == .assemblyai {
            guard keyProvider() != nil else { prompts.noKey(); return }
            if !config.cloudConfirmed {
                guard prompts.confirmCloud() else { return }
                config.cloudConfirmed = true
            }
        }
        config.asrEngine = e
        try? config.save()
    }

    var hasCloudKey: Bool { keyProvider() != nil }

    static func alertNoKey() {
        let a = NSAlert()
        a.messageText = "还没有 AssemblyAI 的 key"
        a.informativeText = "云端识别需要 AssemblyAI 的 API key。请先在「设置 → 识别引擎」里填写（存在 macOS 钥匙串里）。"
        a.alertStyle = .informational
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    static func confirmCloud() -> Bool {
        let a = NSAlert()
        a.messageText = "用云端识别？"
        a.informativeText = "会把这条录音的音频上传到 AssemblyAI 的服务器来识别文字（按服务商标准收费）。"
            + "说话人区分和起名仍在本机完成。只在你选云端时才上传，不会自动上传其他录音。"
        a.addButton(withTitle: "上传并识别")
        a.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal() == .alertFirstButtonReturn
    }

    static func confirmEdits(_ n: Int) -> Bool {
        let a = NSAlert()
        a.messageText = "重新转写会丢掉你手动改的内容"
        a.informativeText = "这条录音有 \(n) 句是你手动编辑过的。重新转写后句子的时间点会变，这些改动就对不上了。继续吗？"
        a.alertStyle = .warning
        let go = a.addButton(withTitle: "继续重新转写")
        go.hasDestructiveAction = true
        go.keyEquivalent = ""                        // 回车不触发，要点按钮
        a.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal() == .alertFirstButtonReturn
    }

    /// 整理稿是否已经生成
    func hasCleanup(_ r: Recording) -> Bool {
        FileManager.default.fileExists(atPath: r.cleanupURL(home: config.home).path)
    }

    func openCleanup(_ r: Recording) {
        NSWorkspace.shared.open(r.cleanupURL(home: config.home))
    }

    var hasDeepSeekKey: Bool { deepseekKeyProvider() != nil }

    /// 设置里选整理稿用的模型
    func setCleanupProvider(_ p: CleanupProvider) {
        config.cleanupProvider = p
        try? config.save()
    }

    /// 设置里开关「参考本机 memlog 术语表」
    func setUseMemlogGlossary(_ on: Bool) {
        config.useMemlogGlossary = on
        try? config.save()
    }

    /// 用大模型整理：只在用户点了才发，第一次先说明文字会发给谁（云端）。选 DeepSeek 但没 key 时提示去设置。
    func cleanup(_ r: Recording) {
        guard !runner.cleaning.contains(r.id) else { return }
        let provider = config.cleanupProvider
        if provider == .deepseek, deepseekKeyProvider() == nil { prompts.noCleanupKey(); return }
        guard confirmCleanup(provider) else { return }
        let name = Self.describe(r.id, store: store)
        Task {
            let result = await runner.cleanup(r.id)
            bump()
            if result.file != nil {
                PipelineRunner.systemNotify(title: "整理完成", body: "\(name)的整理稿已生成")
                if selection == .recording(r.id) { inspectorTab = .cleanup }        // 在右侧栏直接看
            } else {
                PipelineRunner.systemNotify(title: "整理失败", body: "\(name)：\(result.error ?? "未知错误")")
            }
        }
    }

    private func confirmCleanup(_ p: CleanupProvider) -> Bool {
        if config.cleanupConfirmed(for: p) { return true }
        let answer = prompts.confirmCleanup(p)
        guard answer.ok else { return false }
        if answer.remember {
            config.setCleanupConfirmed(for: p)
            try? config.save()
        }
        return true
    }

    static func confirmCleanup(_ p: CleanupProvider) -> (ok: Bool, remember: Bool) {
        let alert = NSAlert()
        alert.messageText = "用 \(p.label) 整理这条录音？"
        alert.informativeText = "会把这条录音的全部文字发送给 \(p.label)（云端）来整理通顺、写要点和待办。只发这一条，不会自动发送其他录音。"
        alert.addButton(withTitle: "整理")
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "以后不再提示"
        NSApp.activate(ignoringOtherApps: true)
        let ok = alert.runModal() == .alertFirstButtonReturn
        return (ok, alert.suppressionButton?.state == .on)
    }

    static func alertNoDeepSeekKey() {
        let a = NSAlert()
        a.messageText = "还没有 DeepSeek 的 key"
        a.informativeText = "整理稿选的是 DeepSeek，需要它的 API key。请先在「设置 → 整理稿」里填写（存在 macOS 钥匙串里），或者改回 Claude。"
        a.alertStyle = .informational
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    // MARK: 编辑文稿

    /// 手动改一句的文字；返回错误信息（成功为 nil）。改动会保留，重新归属不会冲掉。
    func editUtterance(_ u: Utterance, text: String) async -> String? {
        let result = await runner.editUtterance(u.id, text: text)
        bump()
        return result.error
    }

    func revertUtterance(_ u: Utterance) async -> String? {
        let result = await runner.revertUtterance(u.id)
        bump()
        return result.error
    }

    // MARK: 删除

    func deleteBlocker(_ r: Recording) -> String? {
        DeleteRule.blocker(r, transcribing: runner.current == r.id, cleaning: runner.cleaning.contains(r.id))
    }

    /// 删除一条录音和它的所有文件。先确认；正在录 / 转写 / 整理的不删。
    func delete(_ r: Recording, confirm: @MainActor (Recording) -> Bool = AppModel.confirmDelete) async {
        guard deleteBlocker(r) == nil, confirm(r) else { return }
        if player.isPlaying { player.stop() }
        let ids = allRecordings().map(\.id)
        let result = await runner.deleteRecording(r.id)
        if let err = result.error {
            let alert = NSAlert()
            alert.messageText = "没能删除"
            alert.informativeText = err
            alert.alertStyle = .warning
            alert.runModal()
        } else if selection == .recording(r.id) {
            selection = DeleteRule.nextSelection(afterDeleting: r.id, in: ids)
        }
        bump()
    }

    static func confirmDelete(_ r: Recording) -> Bool {
        let alert = NSAlert()
        alert.messageText = "删除这条录音？"
        alert.informativeText = "「\(Format.title(r))」（\(Format.when(r))\(r.duration.map { " · " + Format.duration($0) } ?? "")）\n"
            + "会永久删除录音文件、转写结果、文稿和整理稿，无法恢复。已登记的声纹不受影响。"
        alert.alertStyle = .warning
        let delete = alert.addButton(withTitle: "删除")
        delete.hasDestructiveAction = true
        delete.keyEquivalent = ""
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }

    func revealAudio(_ r: Recording) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r.audioPath)])
    }

    /// 弹窗里显示的设备名：录音中显示正在用的，否则显示下次会用的
    var inputDeviceLabel: String {
        if recorder.isRecording, let d = recorder.activeDevice { return d.name }
        let c = InputDevice.resolve(preferred: config.inputDevice?.id, preferredName: config.inputDevice?.name,
                                    available: inputDevices, systemDefault: InputDevice.systemDefault())
        if config.inputDevice == nil { return "跟随系统（\(c.device?.name ?? "无麦克风")）" }
        return c.notice == nil ? (c.device?.name ?? "") : "\(config.inputDevice!.name)（未连接）"
    }

    func recentRecordings(limit: Int = 5) -> [Recording] {
        _ = revision; _ = listRevision; _ = runner.revision
        return Array(((try? store.recordings()) ?? []).prefix(limit))
    }

    /// 转写中 / 排队中的进度。优先用内存里的实时进度；App 重开后接手前读库里 pipeline 写的进度文字。
    func progress(for r: Recording) -> JobProgress? {
        if let p = runner.progress[r.id] { return p }
        switch r.status {
        case .queued: return JobProgress(stage: "queued")
        case .processing: return JobProgress.fromStored(r.progress)
        default: return nil
        }
    }

    func openTranscript(_ r: Recording) {
        let url = r.transcriptURL(home: config.home)
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: r.audioPath)])
        }
    }

    func openTranscriptsFolder() {
        let dir = config.home.appendingPathComponent("transcripts")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    static func describe(_ id: String, store: RecordingStore) -> String {
        guard let r = try? store.recording(id: id), let d = r.startDate else { return id }
        if let t = r.title, !t.isEmpty { return "「\(t)」" }
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm" : "M月d日 HH:mm"
        return "\(f.string(from: d)) 的录音"
    }
}
