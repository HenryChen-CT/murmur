import Foundation
import SwiftUI

/// 主窗口侧边栏的选中项
enum SidebarItem: Hashable {
    case recording(String)
    case search
    case voices
}

/// 侧边栏分组：今天 / 昨天 / 更早（按录音开始的时间）。
enum RecordingGroups {
    struct Group: Equatable {
        let title: String
        let items: [Recording]
    }

    static func group(_ recordings: [Recording], now: Date = Date(), calendar: Calendar = .current) -> [Group] {
        var today: [Recording] = [], yesterday: [Recording] = [], earlier: [Recording] = []
        for r in recordings.sorted(by: { $0.startedAt > $1.startedAt }) {
            guard let d = r.startDate else { earlier.append(r); continue }
            if calendar.isDate(d, inSameDayAs: now) { today.append(r) }
            else if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { yesterday.append(r) }
            else { earlier.append(r) }
        }
        return [Group(title: "今天", items: today), Group(title: "昨天", items: yesterday), Group(title: "更早", items: earlier)]
            .filter { !$0.items.isEmpty }
    }
}

/// 说话人的颜色：8 种彼此好分辨的颜色。登记过声纹的人按登记顺序依次取色（互不相同，加人不会改变已有的人），
/// 没登记的名字退回名字哈希（FNV-1a，不用每次启动都变的 hashValue）。没名字的不上色（灰色虚线框）。
/// 弹窗、文稿、说话人面板用同一套。
enum SpeakerPalette {
    static let count = 8
    static let colors: [Color] = [.blue, .orange, .green, .purple, .red, .teal, .brown,
                                  Color(red: 0.80, green: 0.60, blue: 0.0)]

    /// 登记顺序，AppModel 在数据变化时刷新
    nonisolated(unsafe) static var order: [String] = []

    static func hashIndex(for name: String?) -> Int? {
        guard let name else { return nil }
        var h: UInt32 = 0x811c_9dc5
        for b in name.utf8 { h = (h ^ UInt32(b)) &* 0x0100_0193 }
        return Int(h % UInt32(count))
    }

    static func index(for name: String?, order: [String]) -> Int? {
        guard let name else { return nil }
        if let i = order.firstIndex(of: name) { return i % count }
        return hashIndex(for: name)
    }

    static func color(for name: String?) -> Color? {
        index(for: name, order: order).map { colors[$0] }
    }
}

/// 说话人的显示名，和 pipeline/murmur/transcript.py speaker_name 一致。
enum SpeakerName {
    static func display(name: String?, label: String) -> String {
        if let name, !name.isEmpty { return name }
        return label == "?" ? "未知" : "未识别 · \(label)"
    }
}

/// 播放一句话：前后各多放 0.3 秒，不超出录音。
struct PlaybackRange: Equatable {
    var start: Double
    var end: Double

    static func around(start: Double, end: Double, duration: Double, padding: Double = 0.3) -> PlaybackRange {
        PlaybackRange(start: max(0, start - padding), end: min(duration, end + padding))
    }
}

/// 「听一段」：某个说话人最长的几句（至少 1 秒），按时间顺序。
enum SpeakerSample {
    static func longest(labels: [String], in utterances: [Utterance], count: Int, minSeconds: Double = 1) -> [Utterance] {
        utterances.filter { labels.contains($0.speakerLabel) && $0.end - $0.start >= minSeconds }
            .sorted { $0.end - $0.start > $1.end - $1.start }
            .prefix(count)
            .sorted { $0.start < $1.start }
    }

    static func longest(label: String, in utterances: [Utterance], count: Int, minSeconds: Double = 1) -> [Utterance] {
        utterances.filter { $0.speakerLabel == label && $0.end - $0.start >= minSeconds }
            .sorted { $0.end - $0.start > $1.end - $1.start }
            .prefix(count)
            .sorted { $0.start < $1.start }
    }
}

/// 搜索命中的文字高亮。
enum SearchHighlight {
    static func ranges(in text: String, query: String) -> [Range<String.Index>] {
        guard !query.isEmpty else { return [] }
        var out: [Range<String.Index>] = []
        var from = text.startIndex
        while let r = text.range(of: query, options: [.caseInsensitive], range: from..<text.endIndex) {
            out.append(r)
            from = r.upperBound
        }
        return out
    }

    static func attributed(_ text: String, query: String) -> AttributedString {
        var a = AttributedString(text)
        for r in ranges(in: text, query: query) {
            if let lo = AttributedString.Index(r.lowerBound, within: a), let hi = AttributedString.Index(r.upperBound, within: a) {
                a[lo..<hi].backgroundColor = .yellow.opacity(0.45)
                a[lo..<hi].inlinePresentationIntent = .stronglyEmphasized
            }
        }
        return a
    }
}

enum SearchResults {
    /// 一条录音里的命中按时间顺序排（和读文稿的顺序一致）
    static func inReadingOrder(_ hits: [Utterance]) -> [Utterance] {
        hits.sorted { $0.start < $1.start }
    }
}


/// 声纹把同一个人切成几个声音（S1、S4、S5 都是 Dana）时，说话人面板只显示一张卡，时长合计。
/// 没名字的不合并：它们可能真是不同的人。
enum SpeakerGroups {
    static func merge(_ speakers: [Speaker]) -> [Speaker] {
        var out: [Speaker] = []
        for sp in speakers.sorted(by: { $0.seconds > $1.seconds }) {
            if let name = sp.name, let i = out.firstIndex(where: { $0.name == name }) {
                out[i] = out[i].adding(sp)
            } else {
                out.append(sp)
            }
        }
        return out.sorted { $0.seconds > $1.seconds }
    }
}


/// 删除录音的规则：正在录、正在转写、正在整理的不能删；删完后侧栏选中相邻的一条。
enum DeleteRule {
    static func blocker(_ r: Recording, transcribing: Bool, cleaning: Bool) -> String? {
        if r.status == .recording { return "正在录音，先停止录音" }
        if r.status == .processing || transcribing { return "正在转写，等转完（或重启 Murmur 取消）再删" }
        if cleaning { return "正在整理，等整理完再删" }
        return nil
    }

    /// ids 是侧栏从上到下的顺序（新 → 旧）：优先选下面（更旧）的一条，没有就选上面的。
    static func nextSelection(afterDeleting id: String, in ids: [String]) -> SidebarItem? {
        guard let i = ids.firstIndex(of: id) else { return nil }
        if i + 1 < ids.count { return .recording(ids[i + 1]) }
        if i > 0 { return .recording(ids[i - 1]) }
        return nil
    }
}


/// 在一条录音里搜索：命中的句子 id（按文稿顺序），和上一个 / 下一个（首尾循环）。
enum TranscriptSearch {
    static func hits(in utterances: [Utterance], query: String) -> [String] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        return utterances.filter { $0.text.localizedCaseInsensitiveContains(q) }.map(\.id)
    }

    static func step(_ current: Int, count: Int, forward: Bool) -> Int {
        guard count > 0 else { return 0 }
        return (current + (forward ? 1 : count - 1)) % count
    }
}
