import Foundation

/// App 对 murmur.sqlite 的读写：只写 recordings 行，其余（说话人、句子、声纹）由流水线写。
final class RecordingStore: Sendable {
    let db: Database

    init(path: String) throws {
        db = try Database(path: path)
        try db.execute(Schema.sql)
    }

    private static let recordingColumns =
        "id, started_at, duration, title, status, progress, error, audio_path, "
        + "(select value from meta where key = 'topic:' || recordings.id), "
        + "(select value from meta where key = 'seq:' || recordings.id), "
        + "(select value from meta where key = 'engine:' || recordings.id), "
        + "(select value from meta where key = 'trev:' || recordings.id), "
        + "(select value from meta where key = 'crev:' || recordings.id)"

    private static func recording(_ r: Row) -> Recording {
        Recording(id: r.string(0), startedAt: r.string(1), duration: r.optDouble(2), title: r.optString(3),
                  status: RecordingStatus(rawValue: r.string(4)) ?? .failed, progress: r.optString(5),
                  error: r.optString(6), audioPath: r.string(7), topic: r.optString(8),
                  seq: r.optString(9).flatMap { Int($0) }, engine: r.optString(10).flatMap(ASREngine.init),
                  transcriptRev: r.optString(11).flatMap { Int($0) } ?? 0, cleanupRev: r.optString(12).flatMap { Int($0) } ?? 0)
    }

    func recordings() throws -> [Recording] {
        try db.query("select \(Self.recordingColumns) from recordings order by started_at desc", map: Self.recording)
    }

    func recordings(status: RecordingStatus) throws -> [Recording] {
        try db.query("select \(Self.recordingColumns) from recordings where status = ? order by started_at",
                     [.text(status.rawValue)], map: Self.recording)
    }

    /// 录音表里最新的 updated_at（App 和 pipeline 改状态、进度、标题都会更新它）
    func lastUpdate() throws -> String? {
        try db.query("select max(updated_at) from recordings") { $0.optString(0) }.first ?? nil
    }

    /// 同上，但不算「转写中」的行：它们只是每隔几秒写一次进度，不代表文稿数据变了
    func lastStableUpdate() throws -> String? {
        try db.query("select max(updated_at) from recordings where status != 'processing'") { $0.optString(0) }.first ?? nil
    }

    func recording(id: String) throws -> Recording? {
        try db.query("select \(Self.recordingColumns) from recordings where id = ?", [.text(id)],
                     map: Self.recording).first
    }

    func insertRecording(id: String, startedAt: String, audioPath: String, status: String) throws {
        try db.execute("""
            insert or ignore into recordings (id, started_at, audio_path, status, updated_at) values (?,?,?,?,?)
            """, [.text(id), .text(startedAt), .text(audioPath), .text(status), .text(ISO8601.nowUTC())])
        try assignSeq(id: id)
    }

    // MARK: 序号（和 pipeline/murmur/store.py 的 assign_seq / backfill_seqs 同一套 meta 键：seq:<id>、seq:next）

    private func seqValue(id: String) throws -> Int? {
        try db.query("select value from meta where key = ?", [.text("seq:\(id)")], map: { Int($0.string(0)) }).first ?? nil
    }

    private func nextSeq() throws -> Int {
        if let n = try db.query("select value from meta where key = 'seq:next'", map: { Int($0.string(0)) }).first ?? nil { return n }
        let top = try db.query("select max(cast(value as integer)) from meta where key like 'seq:%' and key != 'seq:next'",
                               map: { $0.optString(0).flatMap { Int($0) } }).first ?? nil
        return (top ?? 0) + 1
    }

    /// 没有序号就领下一个；立即事务，和 pipeline 共用计数器
    func assignSeq(id: String) throws {
        if try seqValue(id: id) != nil { return }
        try db.execute("begin immediate")
        do {
            if try seqValue(id: id) == nil {
                let n = try nextSeq()
                try db.execute("insert or replace into meta values (?, ?)", [.text("seq:\(id)"), .text(String(n))])
                try db.execute("insert or replace into meta values ('seq:next', ?)", [.text(String(n + 1))])
            }
            try db.execute("commit")
        } catch {
            try? db.execute("rollback")
            throw error
        }
    }

    /// 给还没有序号的录音按开始时间补号，并更新 updated_at（memlog 插件会重新交一遍，会话名里带序号）。返回补了几条。
    @discardableResult
    func backfillSeqs() throws -> Int {
        let missing = try db.query("select id from recordings where 'seq:' || id not in (select key from meta) order by started_at, id",
                                   map: { $0.string(0) })
        for id in missing {
            try assignSeq(id: id)
            try db.execute("update recordings set updated_at = ? where id = ?", [.text(ISO8601.nowUTC()), .text(id)])
        }
        return missing.count
    }

    /// 录完：写结束时间、时长，状态改成 queued 等转写。
    func finishRecording(id: String, endedAt: String, duration: Double) throws {
        try db.execute("""
            update recordings set ended_at = ?, duration = ?, status = 'queued', updated_at = ? where id = ?
            """, [.text(endedAt), .real(duration), .text(ISO8601.nowUTC()), .text(id)])
    }

    /// 录完转成 m4a 后（或转换失败、保留 .aac 时）更新文件位置
    func setAudioPath(id: String, _ path: String) throws {
        try db.execute("update recordings set audio_path = ?, updated_at = ? where id = ?",
                       [.text(path), .text(ISO8601.nowUTC()), .text(id)])
    }

    func setStatus(id: String, _ status: RecordingStatus, error: String? = nil) throws {
        try db.execute("update recordings set status = ?, progress = null, error = ?, updated_at = ? where id = ?",
                       [.text(status.rawValue), error.map { .text($0) } ?? .null, .text(ISO8601.nowUTC()), .text(id)])
    }

    /// 录音用的设备，存在 meta（和 pipeline store.set_device 同格式）；灵敏度按设备取
    func setDevice(id: String, device: InputDevice) throws {
        let data = try JSONSerialization.data(withJSONObject: ["id": device.id, "name": device.name], options: .sortedKeys)
        try db.execute("insert or replace into meta values (?, ?)",
                       [.text("device:\(id)"), .text(String(decoding: data, as: UTF8.self))])
    }

    func device(id: String) throws -> InputDevice? {
        guard let json = try db.query("select value from meta where key = ?", [.text("device:\(id)")], map: { $0.string(0) }).first,
              let obj = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: String],
              let did = obj["id"] else { return nil }
        return InputDevice(id: did, name: obj["name"] ?? did)
    }

    /// 这条录音录的是什么声音（meta source:<id>）；没记的当麦克风
    func setSource(id: String, _ source: AudioSource) throws {
        try db.execute("insert or replace into meta values (?, ?)", [.text("source:\(id)"), .text(source.rawValue)])
    }

    func source(id: String) throws -> AudioSource {
        try db.query("select value from meta where key = ?", [.text("source:\(id)")],
                     map: { AudioSource(rawValue: $0.string(0)) }).first.flatMap { $0 } ?? .mic
    }

    /// 这条录音上次选的识别粒度（pipeline 写的 meta asrchunk:<id>），没选 = 标准
    func asrDetail(id: String) throws -> ASRDetail {
        let v = try db.query("select value from meta where key = ?", [.text("asrchunk:\(id)")],
                             map: { Double($0.string(0)) }).first ?? nil
        return (v ?? 0) > 0 ? .fine : .standard
    }

    /// 这条录音上次选的灵敏度（pipeline 写的 meta vad:<id>）
    func vad(id: String) throws -> Double? {
        try db.query("select value from meta where key = ?", [.text("vad:\(id)")], map: { Double($0.string(0)) }).first ?? nil
    }

    /// 转写前自动放大了多少 dB（pipeline 写的 meta gain:<id>），没有记 0
    func gainDb(id: String) throws -> Double {
        try db.query("select value from meta where key = ?", [.text("gain:\(id)")], map: { Double($0.string(0)) }).first.flatMap { $0 } ?? 0
    }

    func setTitle(id: String, _ title: String?) throws {
        try db.execute("update recordings set title = ?, updated_at = ? where id = ?",
                       [title.map { .text($0) } ?? .null, .text(ISO8601.nowUTC()), .text(id)])
    }

    private static func utterance(_ r: Row) -> Utterance {
        Utterance(id: r.string(0), start: r.double(1), end: r.double(2), at: r.string(3), speakerLabel: r.string(4),
                  name: r.optString(5), text: r.string(6), recordingId: r.string(7))
    }

    func utterances(recordingId: String) throws -> [Utterance] {
        try db.query("""
            select id, start, "end", at, speaker_label, name, text, recording_id from utterances
            where recording_id = ? order by start
            """, [.text(recordingId)], map: Self.utterance)
    }

    /// 手动改过的句子 id（pipeline 写的 meta edit:<句子 id>）
    func editedIds(recordingId: String) throws -> Set<String> {
        let head = "edit:\(recordingId):"
        let keys = try db.query("select key from meta where substr(key, 1, ?) = ?",
                                [.int(Int64(head.count)), .text(head)], map: { $0.string(0) })
        return Set(keys.map { String($0.dropFirst("edit:".count)) })
    }

    func search(_ text: String) throws -> [Utterance] {
        let pattern = "%" + text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_") + "%"
        return try db.query("""
            select id, start, "end", at, speaker_label, name, text, recording_id from utterances
            where text like ? escape '\\' order by at desc, start limit 200
            """, [.text(pattern)], map: Self.utterance)
    }

    func speakers(recordingId: String) throws -> [Speaker] {
        try db.query("""
            select recording_id, label, seconds, name, scores from speakers where recording_id = ? order by seconds desc
            """, [.text(recordingId)]) { r in
            let data = (r.optString(4) ?? "{}").data(using: .utf8) ?? Data()
            let scores = (try? JSONDecoder().decode([String: Double].self, from: data)) ?? [:]
            return Speaker(recordingId: r.string(0), label: r.string(1), seconds: r.double(2), name: r.optString(3),
                           scores: scores)
        }
    }

    /// 每个人出现在几条录音里（按已命名的句子算）
    func personRecordingCounts() throws -> [String: Int] {
        Dictionary(uniqueKeysWithValues: try db.query("""
            select name, count(distinct recording_id) from utterances where name is not null group by name
            """) { ($0.string(0), $0.int(1)) })
    }

    /// 登记顺序（rowid）：说话人颜色按它分配，加人不会改变已有的人
    func enrollOrder() throws -> [String] {
        try db.query("select name from people order by rowid") { $0.string(0) }
    }

    func people() throws -> [Person] {
        try db.query("""
            select p.name, p.is_me, (select count(*) from voice_examples v where v.person = p.name)
            from people p order by p.is_me desc, p.name
            """) { Person(name: $0.string(0), isMe: $0.int(1) == 1, examples: $0.int(2)) }
    }
}
