import AppKit
import Foundation
import Testing
@testable import Murmur

private func rec(_ id: String, _ started: String, dur: Double? = 60) -> Recording {
    Recording(id: id, startedAt: started, duration: dur, status: .done, audioPath: "/x.m4a")
}

private func utt(_ id: String, _ start: Double, _ end: Double, _ label: String, _ name: String? = nil, _ text: String = "文") -> Utterance {
    Utterance(id: id, start: start, end: end, at: "t", speakerLabel: label, name: name, text: text)
}

@Test func recordingsAreGroupedIntoTodayYesterdayEarlier() {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    let now = ISO8601DateFormatter().date(from: "2026-11-03T12:00:00+08:00")!
    let groups = RecordingGroups.group([
        rec("a", "2026-11-03T10:00:00+08:00"), rec("b", "2026-11-03T09:00:00+08:00"),
        rec("c", "2026-11-02T23:30:00+08:00"), rec("d", "2026-10-30T10:00:00+08:00"),
    ], now: now, calendar: cal)
    #expect(groups.map(\.title) == ["今天", "昨天", "更早"])
    #expect(groups.map { $0.items.map(\.id) } == [["a", "b"], ["c"], ["d"]])
    #expect(RecordingGroups.group([], now: now, calendar: cal).isEmpty)
}

@Test func speakerColorsAreStableAcrossLaunches() {
    // FNV-1a（不用 Swift 的 hashValue：每次启动都会变）
    #expect(SpeakerPalette.hashIndex(for: "Alex") == 5)
    #expect(SpeakerPalette.hashIndex(for: "Sam") == 4)
    #expect(SpeakerPalette.hashIndex(for: "Taylor") == 2)
    #expect(SpeakerPalette.hashIndex(for: nil) == nil)
    #expect(SpeakerPalette.count == 8)
}

@Test func speakerDisplayNamesMatchTheMarkdownTranscript() {
    #expect(SpeakerName.display(name: "Alex", label: "S1") == "Alex")
    #expect(SpeakerName.display(name: nil, label: "S8") == "未识别 · S8")
    #expect(SpeakerName.display(name: nil, label: "?") == "未知")
}

@Test func playbackRangeAddsPaddingAndStaysInsideTheRecording() {
    #expect(PlaybackRange.around(start: 10, end: 12, duration: 100) == PlaybackRange(start: 9.7, end: 12.3))
    #expect(PlaybackRange.around(start: 0.1, end: 2, duration: 100).start == 0)
    #expect(PlaybackRange.around(start: 98, end: 99.9, duration: 100).end == 100)
}

@Test func longestLinesOfASpeakerForListening() {
    let us = [utt("1", 0, 2, "S1"), utt("2", 10, 18, "S1"), utt("3", 20, 21, "S1"), utt("4", 30, 40, "S2"),
              utt("5", 50, 59, "S1"), utt("6", 60, 66, "S1")]
    let picks = SpeakerSample.longest(label: "S1", in: us, count: 3)
    #expect(picks.map(\.id) == ["2", "5", "6"].sorted { a, b in us.first { $0.id == a }!.start < us.first { $0.id == b }!.start })
    #expect(SpeakerSample.longest(label: "S9", in: us, count: 3).isEmpty)
    #expect(SpeakerSample.longest(label: "S1", in: [utt("x", 0, 0.5, "S1")], count: 3).isEmpty)   // 太短的不听
}

@Test func searchHighlightFindsEveryMatchIgnoringCase() {
    let ranges = SearchHighlight.ranges(in: "登录很简单，先 Login 再登录", query: "登录")
    #expect(ranges.count == 2)
    #expect(SearchHighlight.ranges(in: "Login login", query: "login").count == 2)
    #expect(SearchHighlight.ranges(in: "abc", query: "").isEmpty)
    let attributed = SearchHighlight.attributed("登录很简单", query: "登录")
    #expect(String(attributed.characters) == "登录很简单")
}

@Test func personRecordingCountsAndTitles() throws {
    let s = try tempStore()
    try s.insertRecording(id: "r1", startedAt: "2026-11-02T10:00:00+08:00", audioPath: "/a", status: "done")
    try s.insertRecording(id: "r2", startedAt: "2026-11-02T11:00:00+08:00", audioPath: "/b", status: "done")
    try addUtterance(s, "r1", 1, "一", name: "Sam")
    try addUtterance(s, "r1", 5, "二", name: "Sam")
    try addUtterance(s, "r2", 1, "三", name: "Sam")
    try addUtterance(s, "r2", 5, "四", name: "Alex")
    try addUtterance(s, "r2", 9, "五")
    #expect(try s.personRecordingCounts() == ["Sam": 2, "Alex": 1])
    try s.setTitle(id: "r1", "周会")
    #expect(try s.recording(id: "r1")?.title == "周会")
    try s.setTitle(id: "r1", nil)
    #expect(try s.recording(id: "r1")?.title == nil)
}

@Test func sidebarTitlesDoNotRepeatTheGroupsDay() {
    let r = rec("a", "2026-11-02T13:49:33+08:00")
    let f = DateFormatter(); f.dateFormat = "HH:mm"
    let hhmm = f.string(from: r.startDate!)
    #expect(Format.sidebarTitle(r) == "\(hhmm) 的对话")
    var titled = r; titled.title = "周会"
    #expect(Format.sidebarTitle(titled) == "周会")
    #expect(Format.sidebarDate(r, group: "今天") == nil && Format.sidebarDate(r, group: "昨天") == nil)
    let g = DateFormatter(); g.dateFormat = "M月d日 HH:mm"
    #expect(Format.sidebarDate(r, group: "更早") == g.string(from: r.startDate!))
}

@Test func searchHitsReadInTimeOrderWithinARecording() {
    let hits = [utt("c", 300, 301, "S1"), utt("a", 10, 11, "S1"), utt("b", 100, 101, "S1")]
    #expect(SearchResults.inReadingOrder(hits).map(\.id) == ["a", "b", "c"])
}

@Test func weakVoiceGuessesAreNotShown() {
    let weak = Speaker(recordingId: "r", label: "S8", seconds: 100, name: nil, scores: ["Sam": 0.49, "Alex": 0.3])
    let fair = Speaker(recordingId: "r", label: "S2", seconds: 100, name: nil, scores: ["Sam": 0.66])
    #expect(weak.visibleGuess == nil)
    #expect(fair.visibleGuess?.name == "Sam")
    #expect(Speaker(recordingId: "r", label: "S1", seconds: 1, name: nil, scores: [:]).visibleGuess == nil)
}

@MainActor @Test func topicFillsTheTitleUntilTheUserNamesTheRecording() throws {
    let calendar = Calendar(identifier: .gregorian)
    let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 13, minute: 49, second: 33)))
    var r = Recording(id: "rec-1", startedAt: ISO8601.local(start), duration: 60, title: nil,
                      status: .done, progress: nil, error: nil, audioPath: "/x", topic: "X 方案的上线计划")
    #expect(Format.sidebarTitle(r) == "X 方案的上线计划")
    #expect(Format.title(r) == "X 方案的上线计划")
    r.title = "周会"
    #expect(Format.sidebarTitle(r) == "周会" && Format.title(r) == "周会")
    r.title = nil; r.topic = nil
    #expect(Format.sidebarTitle(r) == "13:49 的对话")
}

@Test func storeReadsTopicFromMeta() throws {
    let store = try RecordingStore(path: try tempDir().appendingPathComponent("m.sqlite").path)
    try store.insertRecording(id: "rec-1", startedAt: "2026-11-02T13:49:33+08:00", audioPath: "/x", status: "done")
    #expect(try store.recording(id: "rec-1")?.topic == nil)
    try store.db.execute("insert or replace into meta values (?, ?)", [.text("topic:rec-1"), .text("上线计划")])
    #expect(try store.recording(id: "rec-1")?.topic == "上线计划")
    #expect(try store.recordings().first?.topic == "上线计划")
}

@Test func sidebarShowsStartTimeWhenTheTitleIsNotTheTime() {
    let r = Recording(id: "rec-1", startedAt: "2026-11-02T13:49:33+08:00", duration: 60, title: nil,
                      status: .done, progress: nil, error: nil, audioPath: "/x")
    #expect(Format.sidebarDate(r, group: "昨天") == nil)               // 标题本身就是「13:49 的对话」
    var topic = r; topic.topic = "上线计划"
    var titled = r; titled.title = "周会"
    let hhmm = DateFormatter(); hhmm.dateFormat = "HH:mm"
    #expect(Format.sidebarDate(topic, group: "昨天") == hhmm.string(from: r.startDate!))
    #expect(Format.sidebarDate(titled, group: "今天") == hhmm.string(from: r.startDate!))
    let full = DateFormatter(); full.dateFormat = "M月d日 HH:mm"
    #expect(Format.sidebarDate(topic, group: "更早") == full.string(from: r.startDate!))
}

@Test func cleanupMarkdownIsSplitIntoReadableBlocks() {
    let md = """
    # 周会（整理稿）

    2026-11-02 13:49 · 2 小时
    主题：上线计划

    > Claude 整理，可能有误

    ## 要点

    - 第一条
    - 第二条 **重点**

    ## 全文

    **[00:00:01] Alex**：你好。

    ---
    用量：x
    """
    let blocks = CleanupDoc.blocks(md)
    #expect(blocks.first == .heading(1, "周会（整理稿）"))
    #expect(blocks.contains(.heading(2, "要点")) && blocks.contains(.heading(2, "全文")))
    #expect(blocks.contains(.bullet("第一条")) && blocks.contains(.bullet("第二条 **重点**")))
    #expect(blocks.contains(.quote("Claude 整理，可能有误")))
    #expect(blocks.contains(.paragraph("**[00:00:01] Alex**：你好。")))
    #expect(blocks.contains(.paragraph("2026-11-02 13:49 · 2 小时\n主题：上线计划")))
    #expect(blocks.contains(.rule))
}

@MainActor @Test func menuBarSymbolsAllExist() {
    // 11-03：转写时用的 waveform.badge.ellipsis 并不存在，图标变成一张空图（看起来透明）
    for recording in [false, true] {
        for busy in [false, true] {
            let name = MenuBarIcon.symbol(recording: recording, busy: busy)
            #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name) 不存在")
        }
    }
}


@Test func registeredPeopleGetDistinctColorsInEnrollOrder() {
    // 11-03：Dana 和 Robin 的名字哈希到同一种颜色。登记过的人按登记顺序依次取色，互不相同，也不随后来加人而变。
    let order = ["Alex", "Dana", "Robin", "Sam", "Taylor"]
    let idx = order.map { SpeakerPalette.index(for: $0, order: order) }
    #expect(idx == [0, 1, 2, 3, 4])
    #expect(Set(idx).count == 5)
    let more = order + ["Chris"]
    #expect(more.prefix(5).map { SpeakerPalette.index(for: $0, order: more) } == idx)
    // 没登记的名字退回名字哈希；没名字不上色
    #expect(SpeakerPalette.index(for: "Sam", order: []) == SpeakerPalette.hashIndex(for: "Sam"))
    #expect(SpeakerPalette.index(for: nil, order: order) == nil)
    // 登记的人超过色板数量才会重复
    let many = (0..<10).map { "p\($0)" }
    #expect(SpeakerPalette.index(for: "p8", order: many) == 0)
}

@Test func theSamePersonSplitIntoSeveralVoicesIsShownOnce() {
    func sp(_ label: String, _ sec: Double, _ name: String?) -> Speaker {
        Speaker(recordingId: "r", label: label, seconds: sec, name: name, scores: ["Dana": 0.8])
    }
    let merged = SpeakerGroups.merge([sp("S1", 300, "Dana"), sp("S2", 240, "Alex"), sp("S3", 41, "Robin"),
                                      sp("S4", 6, "Dana"), sp("S5", 2, "Dana"), sp("S6", 5, nil), sp("S7", 4, nil)])
    #expect(merged.map { $0.name ?? $0.label } == ["Dana", "Alex", "Robin", "S6", "S7"])
    let dana = merged[0]
    #expect(dana.seconds == 308 && dana.allLabels == ["S1", "S4", "S5"] && dana.label == "S1")
    #expect(merged[3].allLabels == ["S6"])                 // 没名字的不合并：它们可能真是不同的人
}

@Test func listeningSamplesCanSpanSeveralLabels() {
    let us = [utt("1", 0, 5, "S1"), utt("2", 10, 18, "S4"), utt("3", 20, 29, "S9")]
    #expect(SpeakerSample.longest(labels: ["S1", "S4"], in: us, count: 3).map(\.id) == ["1", "2"])
}

@Test func onlyIdleRecordingsCanBeDeleted() {
    func rec(_ s: RecordingStatus) -> Recording {
        Recording(id: "r", startedAt: "2026-11-02T13:49:33+08:00", duration: 1, title: nil, status: s, progress: nil,
                  error: nil, audioPath: "/x")
    }
    #expect(DeleteRule.blocker(rec(.done), transcribing: false, cleaning: false) == nil)
    #expect(DeleteRule.blocker(rec(.failed), transcribing: false, cleaning: false) == nil)
    #expect(DeleteRule.blocker(rec(.recorded), transcribing: false, cleaning: false) == nil)
    #expect(DeleteRule.blocker(rec(.queued), transcribing: false, cleaning: false) == nil)       // 排队中：可以，先退出队列
    #expect(DeleteRule.blocker(rec(.recording), transcribing: false, cleaning: false) != nil)
    #expect(DeleteRule.blocker(rec(.processing), transcribing: true, cleaning: false) != nil)
    #expect(DeleteRule.blocker(rec(.done), transcribing: true, cleaning: false) != nil)
    #expect(DeleteRule.blocker(rec(.done), transcribing: false, cleaning: true) != nil)         // Claude 整理中
}

@Test func afterDeletingTheSelectionMovesToANeighbour() {
    let ids = ["new", "mid", "old"]                     // 侧栏从上到下：新 → 旧
    #expect(DeleteRule.nextSelection(afterDeleting: "mid", in: ids) == .recording("old"))
    #expect(DeleteRule.nextSelection(afterDeleting: "old", in: ids) == .recording("mid"))
    #expect(DeleteRule.nextSelection(afterDeleting: "new", in: ids) == .recording("mid"))
    #expect(DeleteRule.nextSelection(afterDeleting: "only", in: ["only"]) == nil)
}

@Test func cleanupDocRendersToOneAttributedString() {
    let blocks = CleanupDoc.blocks("""
    # 周会（整理稿）

    ## 要点

    - 第一条
    - 第二条 **重点** 在这

    > 提示

    **[00:00:01] Alex**：你好。
    """)
    let a = CleanupDoc.attributed(blocks)
    #expect(a.string.contains("周会（整理稿）") && a.string.contains("要点"))
    #expect(a.string.contains("•\t第一条") && a.string.contains("•\t第二条 重点 在这"))      // ** 标记去掉了
    #expect(a.string.contains("[00:00:01] Alex：你好。"))
    func isBold(_ needle: String) -> Bool {
        let r = (a.string as NSString).range(of: needle)
        guard r.location != NSNotFound, let f = a.attribute(.font, at: r.location, effectiveRange: nil) as? NSFont else { return false }
        return NSFontManager.shared.traits(of: f).contains(.boldFontMask)
    }
    #expect(isBold("重点") && isBold("Alex") && isBold("要点"))
    #expect(!isBold("在这"))
}

@Test func unbalancedBoldMarkersDoNotBreakRendering() {
    let a = CleanupDoc.attributed([.paragraph("前面 **没闭合 后面"), .paragraph("a ** b ** c")])
    #expect(a.string.contains("前面") && a.string.contains("没闭合 后面"))
    #expect(a.length > 0)
}

@Test func searchWithinARecordingFindsLinesInReadingOrder() {
    let us = [utt("a", 0, 1, "S1"), utt("b", 5, 6, "S1"), utt("c", 9, 10, "S2")]
    // utt() 的文字都是固定的，这里改造文字
    func withText(_ u: Utterance, _ t: String) -> Utterance {
        Utterance(id: u.id, start: u.start, end: u.end, at: u.at, speakerLabel: u.speakerLabel, name: u.name, text: t, recordingId: u.recordingId)
    }
    let lines = [withText(us[0], "我们讨论 Schedule 版本"), withText(us[1], "没有相关内容"), withText(us[2], "这个 schedule 要改")]
    #expect(TranscriptSearch.hits(in: lines, query: "schedule") == ["a", "c"])           // 不分大小写
    #expect(TranscriptSearch.hits(in: lines, query: "  ") == [] && TranscriptSearch.hits(in: lines, query: "") == [])
    #expect(TranscriptSearch.hits(in: lines, query: "不存在") == [])
    #expect(TranscriptSearch.hits(in: lines, query: " 版本 ") == ["a"])                   // 首尾空格不算
}

@Test func searchStepsWrapAround() {
    #expect(TranscriptSearch.step(0, count: 3, forward: true) == 1)
    #expect(TranscriptSearch.step(2, count: 3, forward: true) == 0)
    #expect(TranscriptSearch.step(0, count: 3, forward: false) == 2)
    #expect(TranscriptSearch.step(0, count: 0, forward: true) == 0)
}

@Test func storeListsEditedLinesOfOneRecording() throws {
    let store = try RecordingStore(path: try tempDir().appendingPathComponent("m.sqlite").path)
    for key in ["edit:rec-1:1000", "edit:rec-1:6000", "edit:rec-2:1000", "gain:rec-1"] {
        try store.db.execute("insert or replace into meta values (?, ?)", [.text(key), .text("{}")])
    }
    #expect(try store.editedIds(recordingId: "rec-1") == ["rec-1:1000", "rec-1:6000"])
    #expect(try store.editedIds(recordingId: "rec-9").isEmpty)
}

@Test func newRecordingsGetIncreasingNumbersAndNumbersAreNotReused() throws {
    let store = try RecordingStore(path: try tempDir().appendingPathComponent("m.sqlite").path)
    try store.insertRecording(id: "rec-a", startedAt: "2026-11-01T10:00:00+08:00", audioPath: "/a", status: "done")
    try store.insertRecording(id: "rec-b", startedAt: "2026-11-02T10:00:00+08:00", audioPath: "/b", status: "done")
    try store.insertRecording(id: "rec-a", startedAt: "2026-11-01T10:00:00+08:00", audioPath: "/a", status: "done")   // 重复插入不换号
    #expect(try store.recording(id: "rec-a")?.seq == 1 && store.recording(id: "rec-b")?.seq == 2)
    // 删掉最后一条，再录一条：不顶替被删的号
    try store.db.execute("delete from recordings where id = 'rec-b'")
    try store.db.execute("delete from meta where key = 'seq:rec-b'")
    try store.insertRecording(id: "rec-c", startedAt: "2026-11-03T10:00:00+08:00", audioPath: "/c", status: "done")
    #expect(try store.recording(id: "rec-c")?.seq == 3)
    #expect(try store.recordings().map(\.seq) == [3, 1])
}

@Test func backfillNumbersExistingRecordingsByStartTimeAndBumpsThem() throws {
    let store = try RecordingStore(path: try tempDir().appendingPathComponent("m.sqlite").path)
    for (id, t) in [("rec-c", "2026-11-03T10:00:00+08:00"), ("rec-a", "2026-11-01T10:00:00+08:00"), ("rec-b", "2026-11-02T10:00:00+08:00")] {
        try store.db.execute("insert into recordings (id, started_at, audio_path, status, updated_at) values (?,?,?,?,?)",
                             [.text(id), .text(t), .text("/x"), .text("done"), .text("2026-11-05T00:00:00.000000+00:00")])
    }
    #expect(try store.backfillSeqs() == 3)
    #expect(try store.recording(id: "rec-a")?.seq == 1 && store.recording(id: "rec-b")?.seq == 2 && store.recording(id: "rec-c")?.seq == 3)
    #expect(try store.backfillSeqs() == 0)
    #expect(try store.lastUpdate()! > "2026-11-05T00:00:00.000000+00:00")                      // memlog 插件靠它重新交一遍
}

@Test func seqLabelFormat() {
    var r = Recording(id: "r", startedAt: "2026-11-02T13:49:33+08:00", duration: 1, title: nil, status: .done, progress: nil,
                      error: nil, audioPath: "/x")
    #expect(Format.seq(r) == "")
    r.seq = 12
    #expect(Format.seq(r) == "#12")
}

@Test func asrEngineLabelsAndParsing() {
    #expect(ASREngine(rawValue: "assemblyai") == .assemblyai && ASREngine(rawValue: "local") == .local && ASREngine(rawValue: "x") == nil)
    #expect(ASREngine.local.label == "本地" && ASREngine.assemblyai.label == "云端")
    #expect(ASREngine.assemblyai.detail.contains("AssemblyAI") && ASREngine.local.detail.contains("Qwen"))
}

@Test func storeReadsEngineAndCleanupStaleness() throws {
    let store = try RecordingStore(path: try tempDir().appendingPathComponent("m.sqlite").path)
    try store.insertRecording(id: "rec-1", startedAt: "2026-11-02T13:49:33+08:00", audioPath: "/x", status: "done")
    func set(_ k: String, _ v: String) throws { try store.db.execute("insert or replace into meta values (?, ?)", [.text(k), .text(v)]) }
    var r = try #require(try store.recording(id: "rec-1"))
    #expect(r.engine == nil && r.effectiveEngine == .local && !r.cleanupStale)          // 老录音：当本地，整理稿不算过期
    try set("engine:rec-1", "assemblyai"); try set("trev:rec-1", "2")
    r = try #require(try store.recording(id: "rec-1"))
    #expect(r.engine == .assemblyai && r.transcriptRev == 2 && r.cleanupStale)           // 文字换过、整理稿没跟上（crev 缺 = 0）
    try set("crev:rec-1", "2")
    #expect(try store.recording(id: "rec-1")?.cleanupStale == false)
    try set("trev:rec-1", "3")                                                           // 又手动改了一句
    #expect(try store.recording(id: "rec-1")?.cleanupStale == true)
}

@Test func keyStoreBuildsTheSecurityCommands() {
    #expect(KeyStore.readArguments(service: "S") == ["find-generic-password", "-s", "S", "-w"])
    #expect(KeyStore.writeArguments(service: "S", account: "me", key: "K") == ["add-generic-password", "-a", "me", "-s", "S", "-w", "K", "-U"])
    #expect(KeyStore.clean("  abc\n") == "abc")
}
