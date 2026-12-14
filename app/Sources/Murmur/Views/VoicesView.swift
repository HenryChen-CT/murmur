import SwiftUI

/// 声纹：登记过的人。可以设为「我」、删除声纹。
struct VoicesView: View {
    @Environment(AppModel.self) private var model
    @State private var people: [Person] = []
    @State private var counts: [String: Int] = [:]
    @State private var pendingDelete: Person?
    @State private var busy = false

    var body: some View {
        Group {
            if people.isEmpty {
                VStack(spacing: 16) {
                    EmptyHint(icon: "person.wave.2", text: "还没有声纹",
                              detail: "在一条录音的说话人面板里，给没认出来的人起名，Murmur 就会记住这个人的声音。")
                }
            } else {
                List {
                    Section {
                        ForEach(people) { p in row(p) }
                    } footer: {
                        Text("删除声纹后，用到它的名字会变回「未识别」，随时可以重新起名。")
                            .font(.caption).foregroundStyle(.secondary).padding(.top, 6)
                    }
                }
                .listStyle(.inset)
            }
        }
        .navigationTitle("声纹")
        .overlay(alignment: .topTrailing) { if busy { ProgressView().controlSize(.small).padding(16) } }
        .task(id: model.revision) {
            people = (try? model.store.people()) ?? []
            counts = (try? model.store.personRecordingCounts()) ?? [:]
        }
        .confirmationDialog("删除「\(pendingDelete?.name ?? "")」的声纹？", isPresented: Binding(
            get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
            Button("删除声纹", role: .destructive) {
                if let p = pendingDelete { run { await model.forget(p.name) } }
                pendingDelete = nil
            }
            Button("取消", role: .cancel) { pendingDelete = nil }
        } message: {
            Text("所有录音里的这个名字都会变回「未识别」。")
        }
    }

    private func row(_ p: Person) -> some View {
        HStack(spacing: 12) {
            SpeakerDot(name: p.name, size: 14)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(p.name).font(.system(size: 15, weight: .semibold))
                    if p.isMe {
                        Text("我").font(.caption2.weight(.bold)).padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.18))).foregroundStyle(Color.accentColor)
                    }
                }
                Text("\(p.examples) 个声音样本 · " + ((counts[p.name] ?? 0) == 0 ? "还没在录音里出现" : "出现在 \(counts[p.name] ?? 0) 条录音里"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if !p.isMe {
                Button("设为我") { run { await model.setMe(p.name) } }.buttonStyle(.link)
            }
            Button("删除声纹", role: .destructive) { pendingDelete = p }.buttonStyle(.link)
        }
        .padding(.vertical, 5)
    }

    private func run(_ work: @escaping () async -> Void) {
        busy = true
        Task { await work(); busy = false }
    }
}
