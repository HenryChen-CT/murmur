import Foundation
import Testing
@testable import Murmur

func tempStore() throws -> RecordingStore {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("murmur-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return try RecordingStore(path: dir.appendingPathComponent("murmur.sqlite").path)
}

func addUtterance(_ s: RecordingStore, _ rec: String, _ start: Double, _ text: String, label: String = "S1",
                  name: String? = nil) throws {
    try s.db.execute("""
        insert into utterances values (?,?,?,?,?,?,?,?,?)
        """, [.text("\(rec):\(Int(start * 1000))"), .text(rec), .real(start), .real(start + 1),
              .text("2026-10-30T10:00:00+08:00"), .text(label), name.map { .text($0) } ?? .null, .text(text),
              .text("2026-10-30T02:00:00.000000+00:00")])
}

@Test func insertAndReadRecordings() throws {
    let s = try tempStore()
    try s.insertRecording(id: "rec-20261030-100000", startedAt: "2026-10-30T10:00:00+08:00", audioPath: "/a.m4a",
                          status: "recording")
    try s.insertRecording(id: "rec-20261030-110000", startedAt: "2026-10-30T11:00:00+08:00", audioPath: "/b.m4a",
                          status: "queued")
    let recs = try s.recordings()
    #expect(recs.map(\.id) == ["rec-20261030-110000", "rec-20261030-100000"])   // 新的在前
    #expect(recs[1].status == .recording)
    try s.finishRecording(id: "rec-20261030-100000", endedAt: "2026-10-30T10:05:00+08:00", duration: 300)
    let r = try #require(try s.recording(id: "rec-20261030-100000"))
    #expect(r.status == .queued && r.duration == 300)
}

@Test func utterancesOrderedByStart() throws {
    let s = try tempStore()
    try s.insertRecording(id: "r", startedAt: "2026-10-30T10:00:00+08:00", audioPath: "/a.m4a", status: "done")
    try addUtterance(s, "r", 5, "后")
    try addUtterance(s, "r", 1, "前", name: "Alex")
    let us = try s.utterances(recordingId: "r")
    #expect(us.map(\.text) == ["前", "后"])
    #expect(us[0].name == "Alex" && us[1].name == nil)
}

@Test func searchFindsChineseSubstrings() throws {
    let s = try tempStore()
    try s.insertRecording(id: "r", startedAt: "2026-10-30T10:00:00+08:00", audioPath: "/a.m4a", status: "done")
    try addUtterance(s, "r", 1, "那个登录很简单")
    try addUtterance(s, "r", 2, "无关")
    #expect(try s.search("登录").map(\.text) == ["那个登录很简单"])
    #expect(try s.search("100%").isEmpty)
}

@Test func speakersAndPeople() throws {
    let s = try tempStore()
    try s.db.execute("insert into speakers values ('r','S1',12.5,3,null,'Alex','{\"Alex\":0.84}')")
    try s.db.execute("insert into people values ('Alex',1)")
    try s.db.execute("insert into voice_examples (person, vector, added_at) values ('Alex','[1]','t'),('Alex','[1]','t')")
    let sp = try s.speakers(recordingId: "r")
    #expect(sp.first?.label == "S1" && sp.first?.scores["Alex"] == 0.84)
    #expect(try s.people() == [Person(name: "Alex", isMe: true, examples: 2)])
}

@Test func schemaMatchesPipeline() throws {
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let py = try String(contentsOf: repo.appendingPathComponent("pipeline/murmur/store.py"), encoding: .utf8)
    let after = py.components(separatedBy: "SCHEMA = \"\"\"")
    #expect(after.count == 2)
    let body = after.last!.components(separatedBy: "\"\"\"")[0]
    func norm(_ s: String) -> String { s.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    #expect(norm(body) == norm(Schema.sql))
}

@Test func transcriptPathMatchesPipeline() {
    // 和 pipeline/murmur/transcript.py path_for 一致：按录音开始的本地时间命名
    let r = Recording(id: "rec-20261102-134933", startedAt: "2026-11-02T13:49:33+08:00", status: .done,
                      audioPath: "/x.m4a")
    let home = URL(fileURLWithPath: "/h")
    #expect(r.transcriptURL(home: home).path == "/h/transcripts/2026-11-02 13.49.33.md")
}
