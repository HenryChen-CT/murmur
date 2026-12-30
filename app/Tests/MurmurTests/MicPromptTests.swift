import Foundation
import Testing
@testable import Murmur

@Test func micFilterAllowsMeetingAppsAndBrowsersOnly() {
    for id in ["com.google.Chrome", "com.google.Chrome.canary", "com.google.Chrome.beta", "com.apple.Safari",
               "company.thebrowser.Browser", "us.zoom.xos", "com.tinyspeck.slackmacgap.helper",
               "com.microsoft.teams2", "com.tencent.meeting", "com.apple.FaceTime", "com.electron.lark"] {
        #expect(MicAppFilter.allows(id), "\(id)")
    }
    for id in ["com.tencent.QQMusicMac", "com.apple.CoreSpeech", "com.google.ChromeRemoteDesktop",
               "org.murmurapp.desktop", ""] {
        #expect(!MicAppFilter.allows(id), "\(id)")
    }
}

@Test func micFilterNeverAllowsWeChatEvenIfAddedByHand() {
    for id in ["com.tencent.xinWeChat", "com.tencent.xinWeChat.helper", "com.tencent.flue.WeChatAppEx"] {
        #expect(!MicAppFilter.allows(id))
        #expect(!MicAppFilter.allows(id, extra: [id, "com.tencent"]))
    }
}

@Test func micFilterHonorsIgnoredAndExtraApps() {
    #expect(!MicAppFilter.allows("com.hnc.Discord", ignored: ["com.hnc.Discord"]))
    #expect(MicAppFilter.allows("com.example.meet", extra: ["com.example.meet"]))
    #expect(!MicAppFilter.allows("com.example.meet", ignored: ["com.example.meet"], extra: ["com.example.meet"]))
}

@Test func micHelperPathsResolveToTheOutermostApp() {
    let chrome = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
    #expect(MicAppResolver.outermostApp(chrome) == "/Applications/Google Chrome.app")
    #expect(MicAppResolver.outermostApp("/usr/sbin/coreaudiod") == nil)

    let app = MicAppResolver.resolve(pid: 10, bundleID: "com.google.Chrome.helper",
                                     path: { _ in chrome }, responsible: { $0 },
                                     bundleInfo: { $0 == "/Applications/Google Chrome.app" ? ("com.google.Chrome", "Google Chrome") : nil })
    #expect(app == MicApp(id: "com.google.Chrome", name: "Google Chrome", path: "/Applications/Google Chrome.app"))
}

@Test func safariWebKitProcessResolvesThroughItsResponsibleApp() {
    let app = MicAppResolver.resolve(pid: 20, bundleID: "com.apple.WebKit.GPU",
                                     path: { $0 == 7 ? "/Applications/Safari.app/Contents/MacOS/Safari" : "/System/x.xpc/Contents/MacOS/x" },
                                     responsible: { _ in 7 }, bundleInfo: { _ in ("com.apple.Safari", "Safari") })
    #expect(app.id == "com.apple.Safari")
    // 解析不到路径时退回进程的 bundle id（去掉 .helper）
    let fallback = MicAppResolver.resolve(pid: 99_999, bundleID: "com.tinyspeck.slackmacgap.helper",
                                          path: { _ in nil }, responsible: { $0 }, bundleInfo: { _ in nil })
    #expect(fallback.id == "com.tinyspeck.slackmacgap" && fallback.path == nil)
}

private let zoom = "us.zoom.xos"

@Test func micPromptWaitsFiveSecondsAndShowsOncePerUse() {
    var s = MicPromptState()
    #expect(s.update(active: [zoom], now: 0) == nil)
    #expect(s.update(active: [zoom], now: 4) == nil)
    #expect(s.update(active: [zoom], now: 5) == .show(zoom))
    #expect(s.update(active: [zoom], now: 100) == nil)
    s.close()
    #expect(s.update(active: [zoom], now: 200) == nil)
}

@Test func micPromptIgnoresShortGrabs() {
    var s = MicPromptState()
    _ = s.update(active: [zoom], now: 0)
    _ = s.update(active: [], now: 2)
    #expect(s.update(active: [zoom], now: 4) == nil)
    #expect(s.update(active: [zoom], now: 8) == nil)       // 从第 4 秒重新数
    #expect(s.update(active: [zoom], now: 9) == .show(zoom))
}

@Test func micPromptStartsANewUseOnlyAfterSixtySecondsReleased() {
    var s = MicPromptState()
    _ = s.update(active: [zoom], now: 0)
    #expect(s.update(active: [zoom], now: 5) == .show(zoom))
    s.close()                                             // 忽略
    _ = s.update(active: [], now: 10)
    _ = s.update(active: [zoom], now: 69)                 // 释放了 59 秒：还是同一次
    #expect(s.update(active: [zoom], now: 80) == nil)
    _ = s.update(active: [], now: 100)
    _ = s.update(active: [zoom], now: 160)                // 释放满 60 秒：新的一次
    #expect(s.update(active: [zoom], now: 165) == .show(zoom))
}

@Test func micPromptCardHidesWhenTheUseEndsButNotOnABlip() {
    var s = MicPromptState()
    _ = s.update(active: [zoom], now: 0)
    _ = s.update(active: [zoom], now: 5)
    #expect(s.update(active: [], now: 6) == nil)
    #expect(s.update(active: [zoom], now: 7) == nil)
    #expect(s.update(active: [], now: 10) == nil)
    #expect(s.update(active: [], now: 13) == .hide)
    #expect(s.showing == nil)
}

@Test func micPromptStaysQuietWhileMurmurRecordsAndAfterwards() {
    var s = MicPromptState()
    _ = s.update(active: [zoom], now: 0)
    #expect(s.update(active: [zoom], now: 5) == .show(zoom))
    #expect(s.update(active: [zoom], now: 6, recording: true) == .hide)
    #expect(s.update(active: [zoom], now: 60) == nil)      // 停录后同一场会不再问
}

@Test func micPromptHoldDefersWithoutForgetting() {
    var s = MicPromptState()
    _ = s.update(active: [zoom], now: 0, hold: true)
    #expect(s.update(active: [zoom], now: 6, hold: true) == nil)
    #expect(s.update(active: [zoom], now: 7) == .show(zoom))
    #expect(s.update(active: [zoom], now: 8, hold: true) == .hide)
    #expect(s.update(active: [zoom], now: 9) == .show(zoom))
}

@Test func micPromptSettingsDefaultOnAndPersist() throws {
    let home = try tempDir()
    var c = AppConfig.load(home: home)
    #expect(c.micPromptEnabled && c.micPromptIgnoredApps.isEmpty && c.micPromptExtraApps.isEmpty)
    c.micPromptEnabled = false
    c.raw["mic_prompt_ignored_apps"] = ["com.hnc.Discord"]
    try c.save()
    let again = AppConfig.load(home: home)
    #expect(!again.micPromptEnabled && again.micPromptIgnoredApps == ["com.hnc.Discord"])
}

@MainActor @Test func promptRecordingUsesBothWithoutChangingTheSavedSource() async throws {
    let (r, audio, _, _) = try makeRecorder()
    r.preferredSource = .mic
    r.requestMic = { true }
    r.ensureScreen = { true }
    #expect(await r.begin(source: .both) == nil)
    #expect(audio.source == .both && r.preferredSource == .mic)
    r.stop()
    try r.start()
    #expect(audio.source == .mic)
}

@MainActor @Test func promptRecordingReportsMissingPermissions() async throws {
    let (r, audio, _, _) = try makeRecorder()
    r.requestMic = { false }
    #expect(await r.begin(source: .both) == .micDenied)
    r.requestMic = { true }
    r.ensureScreen = { false }
    #expect(await r.begin(source: .both) == .screenDenied)
    #expect(audio.started == nil && r.state == .idle)
}

@MainActor @Test func promptRecordingShowsTheReasonWhenStartFails() async throws {
    let (r, audio, _, _) = try makeRecorder()
    r.requestMic = { true }
    r.ensureScreen = { true }
    audio.startError = DatabaseError(description: "找不到麦克风")
    #expect(await r.begin(source: .both) == .failed("找不到麦克风"))
}
