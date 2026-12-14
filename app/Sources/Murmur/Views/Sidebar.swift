import SwiftUI

/// 主窗口左侧：录音按 今天 / 昨天 / 更早 分组；底部是「搜索」「声纹」。
struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var m = model
        let groups = RecordingGroups.group(model.allRecordings())
        List(selection: $m.selection) {
            ForEach(groups, id: \.title) { g in
                Section(g.title) {
                    ForEach(g.items) { r in
                        SidebarRow(recording: r, group: g.title).tag(SidebarItem.recording(r.id))
                    }
                }
            }
            if groups.isEmpty {
                Text("还没有录音").foregroundStyle(.secondary)
            }
        }
        .listStyle(.sidebar)
        .onDeleteCommand {                                   // 选中一条后按 ⌫
            if case .recording(let id) = model.selection, let r = model.allRecordings().first(where: { $0.id == id }) {
                Task { await model.delete(r) }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 2) {
                Divider()
                bottomItem("搜索", "magnifyingglass", .search)
                bottomItem("声纹", "person.wave.2", .voices)
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 8)
            .background(.regularMaterial)
        }
    }

    private func bottomItem(_ title: String, _ icon: String, _ item: SidebarItem) -> some View {
        let on = model.selection == item
        return Button { model.selection = item } label: {
            Label(title, systemImage: icon)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.accentColor.opacity(0.18) : .clear))
                .foregroundStyle(on ? Color.accentColor : .primary)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct SidebarRow: View {
    @Environment(AppModel.self) private var model
    let recording: Recording
    let group: String

    var body: some View {
        let progress = model.progress(for: recording)
        VStack(alignment: .leading, spacing: 2) {
            Text(Format.sidebarTitle(recording)).lineLimit(1)
            HStack(spacing: 6) {
                if recording.seq != nil {
                    Text(Format.seq(recording)).foregroundStyle(.tertiary).monospacedDigit()
                }
                if let icon = Format.engineIcon(recording) {
                    Image(systemName: icon.name).font(.system(size: 10))
                        .foregroundStyle(recording.effectiveEngine == .assemblyai ? Color.blue : Color.secondary.opacity(0.6))
                        .help(icon.help)
                }
                if let date = Format.sidebarDate(recording, group: group) {
                    Text(date).foregroundStyle(.secondary)
                    if let d = recording.duration, d > 0 { Text("·").foregroundStyle(.tertiary) }
                }
                if let d = recording.duration, d > 0 {
                    Text(Format.duration(d)).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                badge(progress)
            }
            .font(.caption)
            if let f = progress?.fraction {
                ProgressView(value: f).progressViewStyle(.linear).controlSize(.mini)
            }
        }
        .padding(.vertical, 2)
        .contextMenu {
            Button("打开文稿") { model.openTranscript(recording) }.disabled(recording.status != .done)
            Button("用 \(model.config.cleanupProvider.label) 整理…") { model.cleanup(recording) }.disabled(recording.status != .done)
            Divider()
            Button("在访达中显示录音") { model.revealAudio(recording) }
            ReprocessMenu(recording: recording)
            Divider()
            Button("删除…", role: .destructive) { Task { await model.delete(recording) } }
                .disabled(model.deleteBlocker(recording) != nil)
        }
    }

    @ViewBuilder private func badge(_ progress: JobProgress?) -> some View {
        switch recording.status {
        case .processing:
            Text(progress?.text ?? "转写中").foregroundStyle(.secondary).monospacedDigit()
        case .queued: Image(systemName: "clock").foregroundStyle(.secondary)
        case .recorded: Image(systemName: "waveform").foregroundStyle(.secondary)
        case .failed: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        case .recording: Image(systemName: "record.circle.fill").foregroundStyle(.red)
        case .done:
            if progress != nil { Text(progress?.text ?? "").foregroundStyle(.secondary).monospacedDigit() }
        }
    }
}
