import AppKit
import SwiftUI

enum Format {
    /// 「13:49」或「昨天 13:49」「11月1日 13:49」
    static func when(_ r: Recording) -> String {
        guard let d = r.startDate else { return r.id }
        let cal = Calendar.current
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        let time = f.string(from: d)
        if cal.isDateInToday(d) { return time }
        if cal.isDateInYesterday(d) { return "昨天 \(time)" }
        f.dateFormat = "M月d日 HH:mm"
        return f.string(from: d)
    }

    /// 侧边栏：分组标题已经写了「今天 / 昨天」，行里只留钟点
    static func sidebarTitle(_ r: Recording) -> String {
        if let t = r.title, !t.isEmpty { return t }
        if let t = r.topic, !t.isEmpty { return t }
        guard let d = r.startDate else { return r.id }
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return "\(f.string(from: d)) 的对话"
    }

    /// 侧栏第二行的开始时间：「更早」分组写日期和钟点；其余分组只在标题不是「HH:mm 的对话」时补上钟点
    static func sidebarDate(_ r: Recording, group: String) -> String? {
        guard let d = r.startDate else { return nil }
        let f = DateFormatter()
        if group == "更早" {
            f.dateFormat = "M月d日 HH:mm"
            return f.string(from: d)
        }
        guard !(r.title ?? "").isEmpty || !(r.topic ?? "").isEmpty else { return nil }
        f.dateFormat = "HH:mm"
        return f.string(from: d)
    }

    /// 自动放大过的录音在文稿页提示一句；放大不到 6 dB 不值得说
    static func gainNote(_ db: Double) -> String? {
        db >= 6 ? "录音音量偏小，已自动放大 \(Int(db.rounded())) dB 后转写。建议把系统的输入音量调高，转写会更准。" : nil
    }

    /// 列表里的小图标：云端识别 = 蓝色云，本地识别 = 灰色电脑；只给已转完的录音
    static func engineIcon(_ r: Recording) -> (name: String, help: String)? {
        guard r.status == .done else { return nil }
        return r.effectiveEngine == .assemblyai ? ("cloud.fill", "云端识别（AssemblyAI）") : ("laptopcomputer", "本地识别")
    }

    /// 「#12」；还没有序号返回空
    static func seq(_ r: Recording) -> String { r.seq.map { "#\($0)" } ?? "" }

    static func title(_ r: Recording) -> String {
        if let t = r.title, !t.isEmpty { return t }
        if let t = r.topic, !t.isEmpty { return t }
        return "\(when(r)) 的对话"
    }

    /// 「2 小时 44 分」「12 分钟」「8 秒」
    static func duration(_ seconds: Double?) -> String {
        guard let s = seconds, s > 0 else { return "" }
        if s < 60 { return "\(Int(s)) 秒" }
        let m = Int((s / 60).rounded())
        return m >= 60 ? "\(m / 60) 小时 \(m % 60) 分" : "\(m) 分钟"
    }

    /// 录音计时 00:12:34
    static func clock(_ seconds: Double) -> String {
        let s = Int(seconds)
        return String(format: "%02d:%02d:%02d", s / 3600, s % 3600 / 60, s % 60)
    }
}

/// 弹窗「最近」里的一行：状态图标、标题、时长；转写中显示细进度条和阶段文字；点击打开文稿。
struct RecordingRow: View {
    @Environment(AppModel.self) private var model
    let recording: Recording
    @State private var hovering = false

    var body: some View {
        let progress = model.progress(for: recording)
        let canOpen = recording.status == .done
        HStack(alignment: .center, spacing: 10) {
            icon.frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(Format.title(recording)).lineLimit(1)
                    Spacer(minLength: 6)
                    if recording.status == .done && recording.effectiveEngine == .assemblyai {
                        Image(systemName: "cloud.fill").font(.system(size: 10)).foregroundStyle(.blue).help("云端识别（AssemblyAI）")
                    }
                    if recording.seq != nil { Text(Format.seq(recording)).foregroundStyle(.tertiary).monospacedDigit() }
                    Text(Format.duration(recording.duration)).foregroundStyle(.secondary).monospacedDigit()
                }
                .font(.system(size: 13))
                if let progress {
                    if progress.stage == "queued" {
                        EmptyView()                   // 排队时只显示文字，不画进度条
                    } else if let f = progress.fraction {
                        ProgressView(value: f).progressViewStyle(.linear).controlSize(.small).tint(.accentColor)
                    } else {
                        ProgressView().progressViewStyle(.linear).controlSize(.small)
                    }
                    Text(progress.text).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                } else if recording.status == .done, let err = model.runner.errors[recording.id] {
                    Text("整理失败：\(err)").lineLimit(2).font(.caption).foregroundStyle(.orange)
                } else if recording.status == .recorded {
                    HStack(spacing: 6) {
                        Text("已录音，未转写").font(.caption).foregroundStyle(.secondary)
                        Menu("开始转写") {
                            Button("\(ASREngine.local.label)识别（Qwen3-ASR，语音不出这台 Mac）") {
                                model.transcribeNow(recording, engine: .local)
                            }
                            Button("\(ASREngine.assemblyai.label)识别（AssemblyAI，音频会上传）") {
                                model.transcribeNow(recording, engine: .assemblyai)
                            }
                        }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden)
                        .font(.caption).fixedSize()
                    }
                } else if recording.status == .failed {
                    HStack(spacing: 6) {
                        Text(recording.error ?? "转写失败").lineLimit(1).font(.caption).foregroundStyle(.secondary)
                        Button("重试") { model.retry(recording) }
                            .buttonStyle(.link).font(.caption)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(hovering && canOpen ? Color.primary.opacity(0.06) : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { if canOpen { model.openTranscript(recording) } }
        .help(canOpen ? "打开文稿（右键：重新转写）" : "")
        .contextMenu {
            Button("打开文稿") { model.openTranscript(recording) }.disabled(!canOpen)
            if model.hasCleanup(recording) {
                Button("打开整理稿") { model.openCleanup(recording) }
            }
            Button(model.hasCleanup(recording) ? "用 \(model.config.cleanupProvider.label) 重新整理…" : "用 \(model.config.cleanupProvider.label) 整理…") { model.cleanup(recording) }
                .disabled(!canOpen || model.runner.cleaning.contains(recording.id))
            Divider()
            Button("在访达中显示录音") { model.revealAudio(recording) }
            ReprocessMenu(recording: recording)
            Divider()
            Button("删除…", role: .destructive) { Task { await model.delete(recording) } }
                .disabled(model.deleteBlocker(recording) != nil)
        }
    }

    @ViewBuilder private var icon: some View {
        switch recording.status {
        case .done: Image(systemName: "checkmark.circle").foregroundStyle(.secondary)
        case .processing: ProgressView().controlSize(.small)
        case .queued: Image(systemName: "clock").foregroundStyle(.secondary)
        case .recorded: Image(systemName: "waveform").foregroundStyle(.secondary)
        case .recording: Image(systemName: "record.circle.fill").foregroundStyle(.red)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }
}


/// 「重新转写」子菜单：灵敏度 + 识别粒度。弹窗列表和主窗口侧边栏共用。
struct ReprocessMenu: View {
    @Environment(AppModel.self) private var model
    let recording: Recording

    var body: some View {
        Menu("重新转写") {
            let used = model.sensitivity(for: recording)
            let usedDetail = model.asrDetail(for: recording)
            Section("灵敏度") {
                ForEach(Sensitivity.presets) { p in
                    Button(p == used ? "\(p.label)（上次）" : p.label) { model.reprocess(recording, sensitivity: p) }
                }
            }
            Section("识别引擎（会记住）") {
                ForEach(ASREngine.allCases) { e in
                    Button("\(e.label)\(e == recording.effectiveEngine ? "（当前）" : "") — \(e.detail)") {
                        model.reprocess(recording, sensitivity: used, engine: e)
                    }
                }
            }
            Section("识别粒度（会记住）") {
                ForEach([ASRDetail.standard, .fine], id: \.self) { d in
                    Button("\(d.label)\(d == usedDetail ? "（当前）" : "") — \(d.caption)") {
                        model.reprocess(recording, sensitivity: used, detail: d)
                    }
                }
            }
        }
        .disabled(recording.status == .recording || recording.status == .processing || recording.status == .queued)
    }
}
