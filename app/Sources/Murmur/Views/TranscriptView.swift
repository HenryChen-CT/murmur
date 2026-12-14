import SwiftUI

/// 主窗口的正文：一条录音的文稿。转写中显示进度，转完显示逐句文稿；右侧是说话人面板。
struct TranscriptView: View {
    @Environment(AppModel.self) private var model
    let recording: Recording
    @State private var showInspector = true
    @State private var utterances: [Utterance] = []
    @State private var title = ""
    @State private var gain: Double = 0
    @State private var edited: Set<String> = []
    @State private var query = ""
    @State private var hits: [String] = []
    @State private var hitIndex = 0

    private var currentHit: String? { hits.indices.contains(hitIndex) ? hits[hitIndex] : nil }

    var body: some View {
        Group {
            switch recording.status {
            case .done: transcript
            case .failed: failed
            case .recorded: held
            default: working
            }
        }
        .navigationTitle(Format.title(recording))
        .navigationSubtitle([Format.seq(recording), Format.when(recording)].filter { !$0.isEmpty }.joined(separator: " · "))
        .searchable(text: $query, placement: .toolbar, prompt: "在这条录音里搜索")
        .onSubmit(of: .search) { stepHit(forward: true) }
        .task(id: "\(query)|\(utterances.count)|\(model.revision)") {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let keep = currentHit
            hits = TranscriptSearch.hits(in: utterances, query: query)
            hitIndex = keep.flatMap { hits.firstIndex(of: $0) } ?? 0         // 改动后尽量留在原来那处
        }
        .task(id: "\(recording.id)-\(recording.status.rawValue)-\(model.revision)") { reload() }
        .onChange(of: recording.id) { _, _ in title = recording.title ?? "" }
        .onAppear {
            title = recording.title ?? ""
            if let f = ProcessInfo.processInfo.environment["MURMUR_FIND"] { query = f }       // 开发截图用
        }
        .inspector(isPresented: $showInspector) {
            VStack(spacing: 0) {
                Picker("", selection: Bindable(model).inspectorTab) {
                    ForEach(InspectorTab.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                .padding(.horizontal, 14).padding(.vertical, 10)
                Divider()
                switch model.inspectorTab {
                case .speakers: SpeakersPanel(recording: recording, utterances: utterances)
                case .cleanup: CleanupPanel(recording: recording)
                }
            }
            .inspectorColumnWidth(min: 260, ideal: 320, max: 640)
        }
        .toolbar {
            if recording.status == .done, !query.trimmingCharacters(in: .whitespaces).isEmpty {
                ToolbarItemGroup(placement: .automatic) {
                    Text(hits.isEmpty ? "无结果" : "\(hitIndex + 1) / \(hits.count)")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    Button { stepHit(forward: false) } label: { Image(systemName: "chevron.up") }
                        .keyboardShortcut("g", modifiers: [.command, .shift]).disabled(hits.isEmpty).help("上一处（⇧⌘G）")
                    Button { stepHit(forward: true) } label: { Image(systemName: "chevron.down") }
                        .keyboardShortcut("g", modifiers: .command).disabled(hits.isEmpty).help("下一处（⌘G）")
                }
            }
            if recording.status == .done {
                ToolbarItemGroup(placement: .automatic) {
                    Button { model.openTranscript(recording) } label: { Label("打开文稿", systemImage: "doc.text") }
                        .help("用默认编辑器打开逐句文稿")
                    cleanupButton
                }
            }
            if recording.status == .recorded {
                ToolbarItem(placement: .automatic) {
                    Menu {
                        Button("本地识别（Qwen3-ASR）") { model.transcribeNow(recording, engine: .local) }
                        Button("云端识别（AssemblyAI，音频会上传）") { model.transcribeNow(recording, engine: .assemblyai) }
                    } label: { Label("开始转写", systemImage: "text.bubble") }
                    .help("选择用本地还是云端识别来转写这条录音")
                }
            }
            ToolbarItem(placement: .automatic) {
                Button { Task { await model.delete(recording) } } label: { Label("删除", systemImage: "trash") }
                    .disabled(model.deleteBlocker(recording) != nil)
                    .help(model.deleteBlocker(recording) ?? "删除这条录音和它的所有文件")
            }
            ToolbarItem(placement: .automatic) {
                Button { showInspector.toggle() } label: { Label("侧栏", systemImage: "sidebar.right") }
                    .help("显示 / 隐藏右侧栏（说话人、整理稿）")
            }
        }
    }

    private func reload() {
        utterances = (try? model.store.utterances(recordingId: recording.id)) ?? []
        gain = (try? model.store.gainDb(id: recording.id)) ?? 0
        edited = (try? model.store.editedIds(recordingId: recording.id)) ?? []
    }

    // MARK: 转写中 / 失败

    private var working: some View {
        let p = model.progress(for: recording)
        return VStack(spacing: 14) {
            Text(Format.title(recording)).font(.title2.weight(.semibold))
            if let f = p?.fraction {
                ProgressView(value: f).frame(width: 280)
            } else {
                ProgressView().progressViewStyle(.linear).frame(width: 280)
            }
            Text(p?.text ?? "转写中").foregroundStyle(.secondary).monospacedDigit()
            Text("转写完成后这里会显示文稿。你可以先去做别的，完成后会收到通知。")
                .font(.callout).foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var held: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform").font(.system(size: 34)).foregroundStyle(.secondary)
            Text("已录音，还没有转写").font(.title3)
            Text("现在决定用哪个引擎转写。").font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("本地转写") { model.transcribeNow(recording, engine: .local) }
                    .buttonStyle(.borderedProminent)
                Button("云端转写（AssemblyAI）") { model.transcribeNow(recording, engine: .assemblyai) }
            }
            Text("本地：语音不出这台 Mac，速度慢一些；云端：音频上传到 AssemblyAI，速度快，按时长收费。")
                .font(.caption).foregroundStyle(.tertiary)
                .multilineTextAlignment(.center).frame(maxWidth: 420)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var failed: some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 34)).foregroundStyle(.orange)
            Text("转写失败").font(.title3)
            Text(recording.error ?? "").font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                .multilineTextAlignment(.center).frame(maxWidth: 420)
            Button("重试") { model.retry(recording) }.buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: 文稿

    private var transcript: some View {
        let playing = playingId                // 每次只算一次；逐行算要把几百句扫几百遍
        let focus = model.focusUtterance
        return ScrollViewReader { proxy in
            List {
                header
                    .padding(.top, 22)
                    .padding(.bottom, 14)
                    .plainRow()
                if utterances.isEmpty {
                    Text("这条录音没有识别出文字。").foregroundStyle(.secondary).padding(.top, 30).plainRow()
                }
                ForEach(Array(utterances.enumerated()), id: \.element.id) { i, u in
                    UtteranceRow(recording: recording, utterance: u,
                                 showSpeaker: i == 0 || differentSpeaker(utterances[i - 1], u),
                                 active: u.id == playing || u.id == focus,
                                 query: query.trimmingCharacters(in: .whitespaces),
                                 isCurrentHit: u.id == currentHit, edited: edited.contains(u.id))
                        .plainRow()
                        .id(u.id)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .onChange(of: currentHit) { _, id in
                if let id { withAnimation { proxy.scrollTo(id, anchor: .center) } }
            }
            .onChange(of: model.focusUtterance) { _, id in scrollToFocus(proxy, id) }
            .onChange(of: utterances.count) { _, _ in scrollToFocus(proxy, model.focusUtterance) }
            .onChange(of: playingId) { _, id in
                if let id, model.player.wholeRecording { withAnimation { proxy.scrollTo(id, anchor: .center) } }
            }
        }
    }

    private func stepHit(forward: Bool) {
        hitIndex = TranscriptSearch.step(hitIndex, count: hits.count, forward: forward)
    }

    private func scrollToFocus(_ proxy: ScrollViewProxy, _ id: String?) {
        guard let id, utterances.contains(where: { $0.id == id }) else { return }
        withAnimation { proxy.scrollTo(id, anchor: .center) }
    }

    private func differentSpeaker(_ a: Utterance, _ b: Utterance) -> Bool {
        (a.name ?? a.speakerLabel) != (b.name ?? b.speakerLabel)
    }

    /// 正在播放的那一句（整段播放时按播放位置算）
    private var playingId: String? {
        let p = model.player
        guard p.isPlaying else { return nil }
        if p.wholeRecording { return utterances.last(where: { $0.start <= p.position })?.id }
        return p.activeKey
    }

    private var header: some View {
        let named = Array(Set(utterances.compactMap(\.name))).sorted()
        let unnamedLabels = Set(utterances.filter { $0.name == nil && $0.speakerLabel != "?" }.map(\.speakerLabel))
        return VStack(alignment: .leading, spacing: 10) {
            TextField("标题", text: $title, prompt: Text(Format.title(recording)))
                .textFieldStyle(.plain)
                .font(.system(size: 26, weight: .semibold))
                .onSubmit { model.rename(recording, title: title) }
            HStack(spacing: 8) {
                Text(headerMeta).foregroundStyle(.secondary)
            }
            .font(.callout)
            if !named.isEmpty || !unnamedLabels.isEmpty {
                FlowRow(spacing: 6) {
                    ForEach(named, id: \.self) { SpeakerChip(name: $0, label: "") }
                    if !unnamedLabels.isEmpty {
                        Text("另有 \(unnamedLabels.count) 位未识别").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            HStack(spacing: 8) {
                if model.player.isPlaying && model.player.wholeRecording {
                    Button { model.player.stop() } label: { Label("停止", systemImage: "stop.fill") }
                } else {
                    Button {
                        model.player.playWhole(url: model.audioURL(recording), duration: recording.duration ?? 0)
                    } label: { Label("播放", systemImage: "play.fill") }
                }
            }
            .controlSize(.regular)
            if let err = model.player.lastError { Text(err).font(.caption).foregroundStyle(.red) }
            if let note = Format.gainNote(gain) {
                Label(note, systemImage: "speaker.wave.3").font(.caption).foregroundStyle(.orange)
            }
            Divider().padding(.top, 4)
        }
    }

    private var headerMeta: String {
        var parts = [Format.seq(recording), Format.when(recording)].filter { !$0.isEmpty }
        if let d = recording.duration, d > 0 { parts.append(Format.duration(d)) }
        parts.append("\(utterances.count) 句")
        parts.append(recording.effectiveEngine.headerLabel)
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var cleanupButton: some View {
        let running = model.runner.cleaning.contains(recording.id)
        if running {
            Button {} label: {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(model.runner.progress[recording.id]?.text ?? "\(model.config.cleanupProvider.label) 整理中")
                }
            }.disabled(true)
        } else if model.hasCleanup(recording) {
            Menu {
                Button("在右侧栏查看") { model.inspectorTab = .cleanup; showInspector = true }
                Button("用编辑器打开整理稿") { model.openCleanup(recording) }
                Button("重新整理…") { model.cleanup(recording) }
            } label: { Label("整理稿", systemImage: "sparkles") }
        } else {
            Button { model.cleanup(recording) } label: { Label("用 \(model.config.cleanupProvider.label) 整理", systemImage: "sparkles") }
                .help("把文字发给 \(model.config.cleanupProvider.label) 整理通顺、写要点和待办（只发这一条）")
        }
    }
}

struct UtteranceRow: View {
    @Environment(AppModel.self) private var model
    let recording: Recording
    let utterance: Utterance
    let showSpeaker: Bool
    let active: Bool
    var query = ""
    var isCurrentHit = false
    var edited = false
    @State private var hovering = false
    @State private var editing = false
    @State private var draft = ""
    @State private var error: String?
    @FocusState private var focused: Bool

    /// 几百行都开文字选择会拖慢滚动，只给鼠标所在（或正在播放）的一行
    @ViewBuilder private var lineText: some View {
        if editing {
            VStack(alignment: .leading, spacing: 3) {
                TextField("", text: $draft, axis: .vertical)
                    .textFieldStyle(.plain).font(.system(size: 14)).lineSpacing(3)
                    .focused($focused)
                    .onSubmit { commit() }
                    .onExitCommand { cancel() }
                    .padding(6)
                    .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.accentColor.opacity(0.6), lineWidth: 1))
                Text("回车保存 · Esc 取消").font(.caption2).foregroundStyle(.tertiary)
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }
        } else {
            let t = query.isEmpty || !utterance.text.localizedCaseInsensitiveContains(query)
                ? Text(utterance.text) : Text(SearchHighlight.attributed(utterance.text, query: query))
            let styled = t.font(.system(size: 14)).lineSpacing(3)
            if hovering || active { styled.textSelection(.enabled) } else { styled }
        }
    }

    private func startEdit() {
        draft = utterance.text
        error = nil
        editing = true
        focused = true
    }

    private func cancel() { editing = false; error = nil }

    private func commit() {
        guard editing else { return }
        let t = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t != utterance.text else { cancel(); return }
        Task {
            if let err = await model.editUtterance(utterance, text: t) { error = err } else { editing = false }
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text(Format.clock(utterance.start))
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary)
                .frame(width: 62, alignment: .trailing).padding(.top, showSpeaker ? 5 : 2)
            VStack(alignment: .leading, spacing: 3) {
                if showSpeaker { SpeakerChip(name: utterance.name, label: utterance.speakerLabel) }
                lineText
            }
            Spacer(minLength: 0)
            if edited && !editing {
                Image(systemName: "pencil").font(.system(size: 10)).foregroundStyle(.tertiary)
                    .padding(.top, showSpeaker ? 6 : 3).help("已手动编辑（右键可还原）")
            }
            if !editing {
                Button { startEdit() } label: { Image(systemName: "square.and.pencil").font(.system(size: 15)) }
                    .buttonStyle(.plain).foregroundStyle(.secondary)
                    .opacity(hovering ? 1 : 0).help("编辑这一句")
                Button {
                    if active && model.player.isPlaying { model.player.stop() }
                    else { model.player.playLine(url: model.audioURL(recording), utterance: utterance, duration: recording.duration ?? 1e9) }
                } label: {
                    Image(systemName: active && model.player.isPlaying ? "stop.circle.fill" : "play.circle")
                        .font(.system(size: 17))
                }
                .buttonStyle(.plain)
                .foregroundStyle(active ? Color.accentColor : .secondary)
                .opacity(hovering || (active && model.player.isPlaying) ? 1 : 0)
                .help("播放这一句")
            }
        }
        .padding(.vertical, showSpeaker ? 7 : 3)
        .padding(.horizontal, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(
            isCurrentHit ? Color.orange.opacity(0.16)
                : (active ? Color.accentColor.opacity(0.12) : (hovering ? Color.primary.opacity(0.04) : .clear))))
        .padding(.top, showSpeaker ? 6 : 0)
        .onHover { hovering = $0 }
        .onAppear {                                                         // 开发截图用：MURMUR_EDIT=<句子 id> 直接进入编辑态
            if ProcessInfo.processInfo.environment["MURMUR_EDIT"] == utterance.id { startEdit() }
        }
        .onChange(of: focused) { _, now in if !now { commit() } }          // 点到别处也保存
        .contextMenu {
            Button("编辑这一句") { startEdit() }
            if edited {
                Button("还原为识别原文") { Task { _ = await model.revertUtterance(utterance) } }
            }
            Button("复制文字") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(utterance.text, forType: .string)
            }
        }
    }
}

/// 简单的自动换行横排（标签用）
struct FlowRow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(proposal.width ?? 600, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let l = layout(bounds.width, subviews)
        for (i, f) in l.frames.enumerated() {
            subviews[i].place(at: CGPoint(x: bounds.minX + f.minX, y: bounds.minY + f.minY), proposal: ProposedViewSize(f.size))
        }
    }

    private func layout(_ width: CGFloat, _ subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, maxX: CGFloat = 0
        var frames: [CGRect] = []
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > width { x = 0; y += rowH + spacing; rowH = 0 }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: s))
            x += s.width + spacing
            rowH = max(rowH, s.height)
            maxX = max(maxX, x - spacing)
        }
        return (frames, CGSize(width: maxX, height: y + rowH))
    }
}


private extension View {
    /// List 的一行去掉分隔线、背景和默认边距，看起来和原来的 LazyVStack 一样
    func plainRow() -> some View {
        self.listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 28, bottom: 0, trailing: 28))
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity)
    }
}
