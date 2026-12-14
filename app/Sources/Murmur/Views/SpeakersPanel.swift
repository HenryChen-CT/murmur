import SwiftUI

/// 右侧面板：这条录音里的说话人。给没认出来的人起名 → 登记声纹 → 所有录音里的名字马上更新。
struct SpeakersPanel: View {
    @Environment(AppModel.self) private var model
    let recording: Recording
    let utterances: [Utterance]
    @State private var speakers: [Speaker] = []
    @State private var people: [Person] = []

    private static let minorSeconds = 20.0

    var body: some View {
        let shown = SpeakerGroups.merge(speakers)
        let major = shown.filter { $0.seconds >= Self.minorSeconds || $0.name != nil }
        let minor = shown.filter { !($0.seconds >= Self.minorSeconds || $0.name != nil) }
        let unknownLines = utterances.filter { $0.speakerLabel == "?" }.count
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("说话人").font(.headline)
                ForEach(major) { SpeakerCard(recording: recording, speaker: $0, utterances: utterances, people: people) }
                if !minor.isEmpty {
                    DisclosureGroup("其他 \(minor.count) 位 · 合计 \(Format.duration(minor.reduce(0) { $0 + $1.seconds }))") {
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(minor) { SpeakerCard(recording: recording, speaker: $0, utterances: utterances, people: people) }
                        }.padding(.top, 8)
                    }
                    .font(.callout).foregroundStyle(.secondary)
                }
                if unknownLines > 0 {
                    Label("\(unknownLines) 句没认出是谁（声音太远 / 太短）", systemImage: "questionmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if speakers.isEmpty {
                    Text("转写完成后这里会列出说话人。").font(.callout).foregroundStyle(.tertiary)
                }
            }
            .padding(16)
        }
        .task(id: "\(recording.id)-\(model.revision)-\(utterances.count)") {
            speakers = (try? model.store.speakers(recordingId: recording.id)) ?? []
            people = (try? model.store.people()) ?? []
        }
    }
}

struct SpeakerCard: View {
    @Environment(AppModel.self) private var model
    let recording: Recording
    let speaker: Speaker
    let utterances: [Utterance]
    let people: [Person]
    @State private var draft = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                SpeakerDot(name: speaker.name)
                Text(SpeakerName.display(name: speaker.name, label: speaker.label)).font(.callout.weight(.semibold))
                Spacer()
                Text(Format.duration(speaker.seconds)).font(.caption).foregroundStyle(.secondary)
                listenButton
            }
            if speaker.name == nil {
                if let g = speaker.visibleGuess {
                    Text("像 \(g.name) \(String(format: "%.2f", g.score))").font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    TextField("这是谁？", text: $draft)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { enroll(draft) }
                    if busy { ProgressView().controlSize(.small) }
                }
                if !people.isEmpty {
                    FlowRow(spacing: 5) {
                        ForEach(people) { p in
                            Button { enroll(p.name) } label: { SpeakerChip(name: p.name, label: "") }
                                .buttonStyle(.plain)
                                .help("这就是 \(p.name)")
                        }
                    }
                }
                if let error { Text(error).font(.caption).foregroundStyle(.red) }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
        .disabled(busy)
    }

    private var samples: [Utterance] { SpeakerSample.longest(labels: speaker.allLabels, in: utterances, count: 3) }

    @ViewBuilder private var listenButton: some View {
        let playing = model.player.isPlaying && samples.contains { $0.id == model.player.activeKey }
        Button {
            if playing { model.player.stop(); return }
            let d = recording.duration ?? 1e9
            model.player.play(url: model.audioURL(recording), items: samples.map {
                AudioPlayer.Item(key: $0.id, range: .around(start: $0.start, end: $0.end, duration: d))
            })
        } label: {
            Image(systemName: playing ? "stop.circle.fill" : "play.circle").font(.system(size: 16))
        }
        .buttonStyle(.plain)
        .foregroundStyle(playing ? Color.accentColor : .secondary)
        .disabled(samples.isEmpty)
        .help("听一段（这个人最长的几句）")
    }

    private func enroll(_ name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        busy = true
        error = nil
        Task {
            error = await model.enroll(recording, label: speaker.label, name: n)
            busy = false
        }
    }
}
