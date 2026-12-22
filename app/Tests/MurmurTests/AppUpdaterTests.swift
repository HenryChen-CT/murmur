import Foundation
import Testing
@testable import Murmur

/// 构造一个用于测试的最小 Murmur.app 目录（带 Info.plist、pipeline 与可选 update-manifest.json）。
private func makeFakeApp(
    in dir: URL,
    name: String = "Murmur.app",
    version: String = "0.2.0",
    bundleId: String = UpdateChecker.expectedBundleId,
    runtimeVersion: Int = 1,
    pipelineFiles: [String: String] = ["main.py": "print('ok')\n", "murmur/run.py": "x = 1\n"],
    writeManifest: Bool = true
) throws -> URL {
    let fm = FileManager.default
    let app = dir.appendingPathComponent(name, isDirectory: true)
    let macos = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
    let res = app.appendingPathComponent("Contents/Resources", isDirectory: true)
    let pipe = res.appendingPathComponent("pipeline", isDirectory: true)
    try fm.createDirectory(at: macos, withIntermediateDirectories: true)
    try fm.createDirectory(at: pipe, withIntermediateDirectories: true)
    try Data("#!/bin/sh\necho ok\n".utf8).write(to: macos.appendingPathComponent("Murmur"))
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: macos.appendingPathComponent("Murmur").path)

    let plist: [String: Any] = [
        "CFBundleIdentifier": bundleId,
        "CFBundleShortVersionString": version,
        "CFBundleVersion": version,
        "CFBundleExecutable": "Murmur",
        "CFBundlePackageType": "APPL",
    ]
    let plistData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    try plistData.write(to: app.appendingPathComponent("Contents/Info.plist"))

    for (rel, body) in pipelineFiles {
        let target = pipe.appendingPathComponent(rel)
        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(body.utf8).write(to: target)
    }

    if writeManifest {
        let hashes = try UpdateChecker.collectPipelineHashes(in: pipe)
        let manifest = UpdateManifest(version: version, bundleId: bundleId, runtimeVersion: runtimeVersion, pipeline: hashes)
        let data = try JSONEncoder().encode(manifest)
        try data.write(to: res.appendingPathComponent("update-manifest.json"))
    }
    return app
}

private func zipApp(_ appURL: URL, to zipURL: URL) throws {
    let res = try UpdateInstaller.runTool("/usr/bin/ditto", args: ["-c", "-k", "--keepParent", appURL.path, zipURL.path])
    #expect(res.status == 0)
}

@Test func semVerParsesAndComparesCorrectly() {
    #expect(SemVer("0.1") == SemVer("0.1.0"))
    #expect(SemVer("v0.2.0") == SemVer("0.2.0"))
    #expect(SemVer("0.1")! < SemVer("0.2.0")!)
    #expect(SemVer("0.2.0")! < SemVer("0.10.0")!)
    #expect(SemVer("0.2.0-beta.1")! < SemVer("0.2.0")!)
    #expect(SemVer("1.0.0")! > SemVer("0.9.9")!)
    #expect(SemVer("not-a-version") == nil)
    #expect(SemVer("") == nil)
}

@Test func sha256SumsParserMatchesAssetName() {
    let text = """
    deadbeef1234  Murmur-0.2.0-arm64.app.zip
    cafebabe5678  *dist/other.zip
    """
    #expect(UpdateChecker.parseSHA256Sums(text, assetName: "Murmur-0.2.0-arm64.app.zip") == "deadbeef1234")
    #expect(UpdateChecker.parseSHA256Sums(text, assetName: "other.zip") == "cafebabe5678")
    #expect(UpdateChecker.parseSHA256Sums(text, assetName: "missing.zip") == nil)
}

@Test func requestHeadersAndRateLimitMessages() {
    let apiReq = AppUpdater.buildRequest(for: UpdateChecker.latestReleaseAPI)
    #expect(apiReq.value(forHTTPHeaderField: "Accept") == "application/vnd.github+json")

    let assetReq = AppUpdater.buildRequest(for: URL(string: "https://github.com/HenryChen-CT/murmur/releases/download/v0.2.0/Murmur.zip")!)
    #expect(assetReq.value(forHTTPHeaderField: "Accept") == nil)

    #expect(AppUpdater.httpErrorMessage(statusCode: 403, isDownload: false).contains("限流"))
    #expect(AppUpdater.httpErrorMessage(statusCode: 429, isDownload: true).contains("限流"))
}

@Test func pipelineDiffDetectsModifiedAddedDeletedAndIgnoresPycache() throws {
    let dir = try tempDir()
    let app = try makeFakeApp(in: dir)
    let res = app.appendingPathComponent("Contents/Resources")
    let pipe = res.appendingPathComponent("pipeline")
    let manifest = try JSONDecoder().decode(UpdateManifest.self, from: Data(contentsOf: res.appendingPathComponent("update-manifest.json")))

    // 干净状态 + __pycache__ 与 .DS_Store 不应报错
    let pycache = pipe.appendingPathComponent("murmur/__pycache__")
    try FileManager.default.createDirectory(at: pycache, withIntermediateDirectories: true)
    try Data("bytecode".utf8).write(to: pycache.appendingPathComponent("run.cpython-312.pyc"))
    try Data("ds".utf8).write(to: pipe.appendingPathComponent(".DS_Store"))
    #expect(try UpdateChecker.diffPipeline(manifest: manifest, pipelineDir: pipe).isEmpty)

    // 修改、新增、删除文件都应检出
    try Data("x = 999\n".utf8).write(to: pipe.appendingPathComponent("murmur/run.py"))
    try Data("custom\n".utf8).write(to: pipe.appendingPathComponent("murmur/local_patch.py"))
    try FileManager.default.removeItem(at: pipe.appendingPathComponent("main.py"))

    let diff = try UpdateChecker.diffPipeline(manifest: manifest, pipelineDir: pipe)
    #expect(diff.contains(.pipelineModified("murmur/run.py")))
    #expect(diff.contains(.pipelineAdded("murmur/local_patch.py")))
    #expect(diff.contains(.pipelineDeleted("main.py")))
    #expect(diff.count == 3)
}

@Test func preflightDetectsHardBlocksMinMacOSAndLocalModifications() throws {
    let dir = try tempDir()
    let home = dir.appendingPathComponent("home", isDirectory: true)
    let cleanApp = try makeFakeApp(in: dir, name: "Clean.app")

    // 干净包：直接通过
    let ok = UpdateChecker.runPreflight(
        appURL: cleanApp, home: home, currentVersion: "0.2.0",
        isRecording: false, isPipelineBusy: false,
        minMacos: "14.0",
        osVersion: OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0),
        signatureInspector: { _ in SignatureInfo(isAdHoc: true, summary: "adhoc") }
    )
    #expect(ok.canUpdateDirectly)
    #expect(ok.backupURL.path.hasPrefix(home.appendingPathComponent("backups/Murmur-0.2.0-").path))

    // 正在录音 + 转写中 + macOS 版本不满足：硬拦截
    let busy = UpdateChecker.runPreflight(
        appURL: cleanApp, home: home, currentVersion: "0.2.0",
        isRecording: true, isPipelineBusy: true,
        minMacos: "15.0",
        osVersion: OperatingSystemVersion(majorVersion: 14, minorVersion: 6, patchVersion: 0),
        signatureInspector: { _ in SignatureInfo(isAdHoc: true, summary: "adhoc") }
    )
    #expect(busy.isHardBlocked)
    #expect(busy.hardBlocks.contains(.recordingActive))
    #expect(busy.hardBlocks.contains(.pipelineBusy))
    #expect(busy.hardBlocks.contains(.unsupportedMacOS(required: "15.0", current: "14.6")))

    // 自定义 Bundle ID + 自定义签名 + 缺 manifest：拦截并列出 3 项本地改动
    let customApp = try makeFakeApp(in: dir, name: "Custom.app", bundleId: "com.user.murmur", writeManifest: false)
    let mod = UpdateChecker.runPreflight(
        appURL: customApp, home: home, currentVersion: "0.1.0",
        isRecording: false, isPipelineBusy: false,
        signatureInspector: { _ in SignatureInfo(isAdHoc: false, summary: "Authority=My Custom Cert") }
    )
    #expect(!mod.isHardBlocked)
    #expect(mod.hasLocalModifications)
    #expect(mod.modifications.contains(.customBundleId(actual: "com.user.murmur", expected: UpdateChecker.expectedBundleId)))
    #expect(mod.modifications.contains(.customSignature(detail: "Authority=My Custom Cert")))
    #expect(mod.modifications.contains(.missingManifest))
}

@MainActor @Test func updaterChecksLatestReleaseMinMacOSAndRuntimeVersion() async throws {
    let dir = try tempDir()
    let home = dir.appendingPathComponent("home", isDirectory: true)
    let app = try makeFakeApp(in: dir, version: "0.2.0", runtimeVersion: 1)

    let releaseJSON = """
    {
      "tag_name": "v0.3.0",
      "name": "Murmur 0.3.0",
      "body": "- 新增一键更新",
      "html_url": "https://github.com/HenryChen-CT/murmur/releases/tag/v0.3.0",
      "assets": [
        {"name": "Murmur-0.3.0-arm64.app.zip", "browser_download_url": "https://example.com/Murmur-0.3.0-arm64.app.zip"},
        {"name": "update-meta.json", "browser_download_url": "https://example.com/update-meta.json"}
      ]
    }
    """
    let metaJSON = """
    {
      "version": "0.3.0",
      "min_macos": "15.0",
      "runtime_version": 2,
      "asset_name": "Murmur-0.3.0-arm64.app.zip",
      "sha256": "abc123",
      "release_notes_url": "https://github.com/HenryChen-CT/murmur/releases/tag/v0.3.0"
    }
    """

    let fetcher: (URL) async throws -> Data = { url in
        if url.absoluteString.hasSuffix("update-meta.json") { return Data(metaJSON.utf8) }
        return Data(releaseJSON.utf8)
    }

    // macOS 版本不满足 min_macos → 直接拦截
    let oldOS = AppUpdater(home: home, appURL: app, currentVersion: "0.2.0", currentRuntimeVersion: 1)
    oldOS.dataFetcher = fetcher
    oldOS.osVersionProvider = { OperatingSystemVersion(majorVersion: 14, minorVersion: 5, patchVersion: 0) }
    await oldOS.checkForUpdates()
    guard case .blockedByHardCheck(_, let blocks) = oldOS.state else {
        Issue.record("expected .blockedByHardCheck for min_macos, got \(oldOS.state)")
        return
    }
    #expect(blocks == [.unsupportedMacOS(required: "15.0", current: "14.5")])

    // macOS 满足 → .available
    let updater = AppUpdater(home: home, appURL: app, currentVersion: "0.2.0", currentRuntimeVersion: 1)
    updater.dataFetcher = fetcher
    updater.osVersionProvider = { OperatingSystemVersion(majorVersion: 15, minorVersion: 2, patchVersion: 0) }
    await updater.checkForUpdates()
    guard case .available(let info) = updater.state else {
        Issue.record("expected .available, got \(updater.state)")
        return
    }
    #expect(info.version == "0.3.0")
    #expect(info.expectedSha256 == "abc123")
    #expect(info.runtimeVersion == 2)

    // 已是最新版时返回 .upToDate
    let same = AppUpdater(home: home, appURL: app, currentVersion: "0.3.0", currentRuntimeVersion: 2)
    same.dataFetcher = fetcher
    await same.checkForUpdates()
    #expect(same.state == .upToDate(current: "0.3.0"))

    // 本地已装 runtime=1，但新版本要求 runtime=2 → 触发补齐依赖提示
    same.installedRuntimeVersionProvider = { 1 }
    same.loadPostUpdateState()
    #expect(same.runtimeUpgradeNeeded)
}

@MainActor @Test func toctouRecheckAbortsIfRecordingStartsDuringDownload() async throws {
    let dir = try tempDir()
    let home = dir.appendingPathComponent("home", isDirectory: true)
    let app = try makeFakeApp(in: dir, name: "Murmur.app", version: "0.2.0")

    // 准备一个合法的新版 zip
    let srcDir = dir.appendingPathComponent("src", isDirectory: true)
    try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
    let newApp = try makeFakeApp(in: srcDir, name: "Murmur.app", version: "0.3.0", pipelineFiles: ["main.py": "v3\n"])
    let zipURL = dir.appendingPathComponent("Murmur-0.3.0.app.zip")
    try zipApp(newApp, to: zipURL)
    let sha = try UpdateChecker.fileSHA256(zipURL)

    let update = AvailableUpdate(
        version: "0.3.0",
        releaseNotes: "",
        releaseUrl: UpdateChecker.releasesPageURL,
        downloadUrl: URL(string: "https://example.com/Murmur-0.3.0.app.zip")!,
        expectedSha256: sha,
        minMacos: "14.0",
        runtimeVersion: 1
    )

    var recording = false
    var terminated = false
    let updater = AppUpdater(home: home, appURL: app, currentVersion: "0.2.0", currentRuntimeVersion: 1)
    updater.isRecordingProvider = { recording }
    updater.isPipelineBusyProvider = { false }
    updater.signatureInspector = { _ in SignatureInfo(isAdHoc: true, summary: "adhoc") }
    updater.terminateApp = { terminated = true }
    updater.fileDownloader = { _, onProgress in
        onProgress(DownloadProgress(receivedBytes: 512, totalBytes: 1024))
        // 模拟下载过程中用户开始录音
        recording = true
        let copy = dir.appendingPathComponent("dl-\(UUID().uuidString).zip")
        try FileManager.default.copyItem(at: zipURL, to: copy)
        return copy
    }

    await updater.startUpdate(update)

    guard case .blockedByHardCheck(_, let blocks) = updater.state else {
        Issue.record("expected .blockedByHardCheck after TOCTOU, got \(updater.state)")
        return
    }
    #expect(blocks == [.recordingActive])
    #expect(!terminated)
    // stagingDir 已被清理
    let leftovers = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix(".murmur-update-") }
    #expect(leftovers.isEmpty)
}

@MainActor @Test func concurrentReentrancyIsIgnoredWhileInProgress() async throws {
    let dir = try tempDir()
    let home = dir.appendingPathComponent("home", isDirectory: true)
    let app = try makeFakeApp(in: dir, version: "0.2.0")

    let updater = AppUpdater(home: home, appURL: app, currentVersion: "0.2.0", currentRuntimeVersion: 1)
    var fetchCount = 0
    updater.dataFetcher = { _ in
        fetchCount += 1
        try await Task.sleep(for: .milliseconds(120))
        return Data("""
        {"tag_name":"v0.2.0","html_url":"https://example.com","assets":[]}
        """.utf8)
    }

    let t1 = Task { await updater.checkForUpdates() }
    try await Task.sleep(for: .milliseconds(20))
    #expect(updater.isInProgress)
    // 第二次并发调用应直接被守卫忽略
    await updater.checkForUpdates()
    await t1.value

    #expect(fetchCount == 1)
    #expect(updater.state == .upToDate(current: "0.2.0"))
}

@MainActor @Test func postUpdateNoticeIgnoresMismatchedVersionAfterRollback() throws {
    let dir = try tempDir()
    let home = dir.appendingPathComponent("home", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    let app = try makeFakeApp(in: dir, version: "0.2.0", runtimeVersion: 1)

    // 残留一个指向 0.3.0 的 last-update.json，但当前实际跑的是回滚后的 0.2.0
    let stale = PostUpdateNotice(
        previousVersion: "0.2.0", newVersion: "0.3.0",
        backupPath: "/tmp/backup.app", requiredRuntimeVersion: 2, sourceCheckoutDetected: false
    )
    let noticeURL = home.appendingPathComponent("last-update.json")
    try JSONEncoder().encode(stale).write(to: noticeURL)

    let updater = AppUpdater(home: home, appURL: app, currentVersion: "0.2.0", currentRuntimeVersion: 1)
    updater.installedRuntimeVersionProvider = { 1 }
    updater.loadPostUpdateState()

    #expect(updater.postUpdateNotice == nil)
    #expect(!updater.runtimeUpgradeNeeded)
    #expect(!FileManager.default.fileExists(atPath: noticeURL.path))
}

@Test func helperScriptSwapsAppCreatesUniqueBackupAndWritesNotice() throws {
    let dir = try tempDir()
    let target = try makeFakeApp(in: dir, name: "Murmur.app", version: "0.2.0", pipelineFiles: ["main.py": "v1\n"])
    let stagingDir = dir.appendingPathComponent(".murmur-update-test", isDirectory: true)
    try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
    let staged = try makeFakeApp(in: stagingDir, name: "Murmur.app", version: "0.3.0", pipelineFiles: ["main.py": "v2\n"])

    // 预先放一个同名 backup 目录，验证不会把旧包嵌进子目录
    let backupsDir = dir.appendingPathComponent("backups", isDirectory: true)
    let existingBackup = backupsDir.appendingPathComponent("Murmur-0.2.0-test.app", isDirectory: true)
    try FileManager.default.createDirectory(at: existingBackup, withIntermediateDirectories: true)
    try Data("older-backup".utf8).write(to: existingBackup.appendingPathComponent("marker.txt"))

    let pendingNotice = stagingDir.appendingPathComponent("pending-notice.json")
    let finalNotice = dir.appendingPathComponent("home/last-update.json")
    try Data("{\"newVersion\":\"0.3.0\"}".utf8).write(to: pendingNotice)

    let script = stagingDir.appendingPathComponent("apply.sh")
    try UpdateInstaller.helperScript.write(to: script, atomically: true, encoding: .utf8)

    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = [script.path]
    var env = ProcessInfo.processInfo.environment
    env["MURMUR_OLD_PID"] = "0"
    env["MURMUR_TARGET_APP"] = target.path
    env["MURMUR_STAGED_APP"] = staged.path
    env["MURMUR_BACKUP_APP"] = existingBackup.path
    env["MURMUR_UPDATE_LOG"] = dir.appendingPathComponent("update.log").path
    env["MURMUR_STAGING_DIR"] = stagingDir.path
    env["MURMUR_PENDING_NOTICE"] = pendingNotice.path
    env["MURMUR_NOTICE_FILE"] = finalNotice.path
    env["MURMUR_SKIP_OPEN"] = "1"
    p.environment = env
    try p.run()
    p.waitUntilExit()

    #expect(p.terminationStatus == 0)
    #expect(try String(contentsOf: target.appendingPathComponent("Contents/Resources/pipeline/main.py"), encoding: .utf8) == "v2\n")
    // 原有同名 backup 没被嵌套覆盖，新备份带唯一后缀
    #expect(!FileManager.default.fileExists(atPath: existingBackup.appendingPathComponent("Murmur.app").path))
    let backupEntries = try FileManager.default.contentsOfDirectory(atPath: backupsDir.path)
    #expect(backupEntries.count == 2)
    let newBackupName = try #require(backupEntries.first { $0 != "Murmur-0.2.0-test.app" })
    let newBackupURL = backupsDir.appendingPathComponent(newBackupName)
    #expect(try String(contentsOf: newBackupURL.appendingPathComponent("Contents/Resources/pipeline/main.py"), encoding: .utf8) == "v1\n")
    // 成功写入 last-update.json 且 stagingDir 已清理
    #expect(FileManager.default.fileExists(atPath: finalNotice.path))
    #expect(!FileManager.default.fileExists(atPath: stagingDir.path))
}

@Test func helperScriptRollsBackCleanlyWithoutLeavingNotice() throws {
    let dir = try tempDir()
    let target = try makeFakeApp(in: dir, name: "Murmur.app", version: "0.2.0", pipelineFiles: ["main.py": "v1-old\n"])
    let stagingDir = dir.appendingPathComponent(".murmur-update-rb", isDirectory: true)
    try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
    let staged = try makeFakeApp(in: stagingDir, name: "Murmur.app", version: "0.3.0", pipelineFiles: ["main.py": "v2-broken\n"])
    let backup = dir.appendingPathComponent("backups/Murmur-0.2.0-rollback.app", isDirectory: true)
    let pendingNotice = stagingDir.appendingPathComponent("pending-notice.json")
    let finalNotice = dir.appendingPathComponent("home/last-update.json")
    let errorFile = dir.appendingPathComponent("home/last-update-error.json")
    try Data("{\"newVersion\":\"0.3.0\"}".utf8).write(to: pendingNotice)

    let script = stagingDir.appendingPathComponent("apply.sh")
    try UpdateInstaller.helperScript.write(to: script, atomically: true, encoding: .utf8)

    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = [script.path]
    var env = ProcessInfo.processInfo.environment
    env["MURMUR_OLD_PID"] = "0"
    env["MURMUR_TARGET_APP"] = target.path
    env["MURMUR_STAGED_APP"] = staged.path
    env["MURMUR_BACKUP_APP"] = backup.path
    env["MURMUR_UPDATE_LOG"] = dir.appendingPathComponent("update.log").path
    env["MURMUR_STAGING_DIR"] = stagingDir.path
    env["MURMUR_PENDING_NOTICE"] = pendingNotice.path
    env["MURMUR_NOTICE_FILE"] = finalNotice.path
    env["MURMUR_ERROR_FILE"] = errorFile.path
    env["MURMUR_TARGET_VERSION"] = "0.3.0"
    env["MURMUR_PREVIOUS_VERSION"] = "0.2.0"
    env["MURMUR_SKIP_OPEN"] = "1"
    env["MURMUR_FORCE_FAIL_AFTER_SWAP"] = "1"
    p.environment = env
    try p.run()
    p.waitUntilExit()

    #expect(p.terminationStatus != 0)
    // 原路径已自动回滚回旧版，不残留 last-update.json，写入 last-update-error.json，stagingDir 已清理
    #expect(try String(contentsOf: target.appendingPathComponent("Contents/Resources/pipeline/main.py"), encoding: .utf8) == "v1-old\n")
    #expect(!FileManager.default.fileExists(atPath: backup.path))
    #expect(!FileManager.default.fileExists(atPath: finalNotice.path))
    #expect(!FileManager.default.fileExists(atPath: stagingDir.path))
    let errData = try Data(contentsOf: errorFile)
    let err = try JSONDecoder().decode(PostUpdateError.self, from: errData)
    #expect(err.outcome == "rolled_back")
    #expect(err.targetVersion == "0.3.0")
    #expect(err.previousVersion == "0.2.0")
    #expect(err.stage == "launch")
    #expect(!err.reason.isEmpty)
    #expect(!err.timestamp.isEmpty)
}

@MainActor @Test func rollbackErrorFileIsLoadedConsumedAndDismissible() throws {
    let dir = try tempDir()
    let home = dir.appendingPathComponent("home", isDirectory: true)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    let app = try makeFakeApp(in: dir, version: "0.2.0", runtimeVersion: 1)

    let err = PostUpdateError(
        outcome: "rolled_back",
        targetVersion: "0.3.0",
        previousVersion: "0.2.0",
        stage: "launch",
        reason: "新版启动失败",
        timestamp: "2026-12-22T06:00:00Z"
    )
    let errURL = home.appendingPathComponent("last-update-error.json")
    try JSONEncoder().encode(err).write(to: errURL)

    let updater = AppUpdater(home: home, appURL: app, currentVersion: "0.2.0", currentRuntimeVersion: 1)
    updater.loadPostUpdateState()

    #expect(updater.postUpdateError == err)
    // 读取即消费，避免下次冷启动重复展示
    #expect(!FileManager.default.fileExists(atPath: errURL.path))

    updater.dismissPostUpdateError()
    #expect(updater.postUpdateError == nil)

    // 若当前版本已经等于 targetVersion（说明后续升级成功了），不展示过时回滚错误
    try JSONEncoder().encode(err).write(to: errURL)
    let upgraded = AppUpdater(home: home, appURL: app, currentVersion: "0.3.0", currentRuntimeVersion: 1)
    upgraded.loadPostUpdateState()
    #expect(upgraded.postUpdateError == nil)
    #expect(!FileManager.default.fileExists(atPath: errURL.path))
}

@MainActor @Test func updateConfirmationCanBeRequestedCancelledAndConfirmed() async throws {
    let dir = try tempDir()
    let home = dir.appendingPathComponent("home", isDirectory: true)
    let app = try makeFakeApp(in: dir, version: "0.2.0")

    let update = AvailableUpdate(
        version: "0.3.0",
        releaseNotes: "修复设置页滚动",
        releaseUrl: UpdateChecker.releasesPageURL,
        downloadUrl: URL(string: "https://example.com/Murmur-0.3.0.app.zip")!,
        expectedSha256: "deadbeef",
        minMacos: "14.0",
        runtimeVersion: 1
    )

    let updater = AppUpdater(home: home, appURL: app, currentVersion: "0.2.0", currentRuntimeVersion: 1)
    updater.requestUpdateConfirmation(update)
    #expect(updater.state == .confirmingUpdate(update))
    #expect(!updater.isInProgress)

    // 取消后回到 .available
    updater.cancelUpdateConfirmation()
    #expect(updater.state == .available(update))

    // 再次请求确认后执行 startUpdate，验证分阶段进度与最终状态
    updater.requestUpdateConfirmation(update)
    updater.isRecordingProvider = { false }
    updater.isPipelineBusyProvider = { false }
    updater.signatureInspector = { _ in SignatureInfo(isAdHoc: true, summary: "adhoc") }

    let badZip = dir.appendingPathComponent("bad.zip")
    try Data("not-matching-sha".utf8).write(to: badZip)

    var observedProgress: [DownloadProgress] = []
    updater.fileDownloader = { _, onProgress in
        let p1 = DownloadProgress(receivedBytes: 512 * 1024, totalBytes: 2 * 1024 * 1024)
        let p2 = DownloadProgress(receivedBytes: 2 * 1024 * 1024, totalBytes: 2 * 1024 * 1024)
        observedProgress.append(p1)
        onProgress(p1)
        try await Task.sleep(for: .milliseconds(30))
        observedProgress.append(p2)
        onProgress(p2)
        let copy = dir.appendingPathComponent("dl-\(UUID().uuidString).zip")
        try FileManager.default.copyItem(at: badZip, to: copy)
        return copy
    }

    await updater.startUpdate(update)
    #expect(observedProgress.count == 2)
    #expect(observedProgress[0].percent == 25)
    #expect(observedProgress[1].percent == 100)
    #expect(observedProgress[0].detailText.contains("25%"))
    // SHA-256 校验阶段失败并正确清理
    guard case .failed(let msg) = updater.state else {
        Issue.record("expected .failed on sha mismatch, got \(updater.state)")
        return
    }
    #expect(msg.contains("SHA-256"))
}

@Test func downloadProgressFormattingCoversKnownAndUnknownTotal() {
    let known = DownloadProgress(receivedBytes: 1_048_576, totalBytes: 2_097_152)
    #expect(known.fraction == 0.5)
    #expect(known.percent == 50)
    #expect(known.detailText.contains("50%"))
    #expect(known.detailText.contains("/"))

    let unknown = DownloadProgress(receivedBytes: 204_800, totalBytes: nil)
    #expect(unknown.fraction == nil)
    #expect(unknown.percent == nil)
    #expect(unknown.detailText.hasPrefix("已下载 "))

    let initial = DownloadProgress(receivedBytes: 0, totalBytes: nil)
    #expect(initial.detailText == "连接中…")
}
