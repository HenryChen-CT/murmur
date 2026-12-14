import SwiftUI

/// 搜索：在所有录音的文字里找，结果按录音分组；点一条跳到那条录音的那一句。
struct SearchView: View {
    @Environment(AppModel.self) private var model
    @State private var query = ""
    @State private var results: [Utterance] = []
    @State private var searched = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索所有录音的文字", text: $query)
                    .textFieldStyle(.plain).font(.system(size: 17)).focused($focused)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            content
        }
        .navigationTitle("搜索")
        .onAppear {
            if query.isEmpty, !model.previewQuery.isEmpty { query = model.previewQuery }
            focused = true
        }
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let q = query.trimmingCharacters(in: .whitespaces)
            results = q.isEmpty ? [] : ((try? model.store.search(q)) ?? [])
            searched = !q.isEmpty
        }
    }

    @ViewBuilder private var content: some View {
        if !searched {
            EmptyHint(icon: "magnifyingglass", text: "输入想找的话", detail: "会在所有录音的文字里找，可以只写几个字。")
        } else if results.isEmpty {
            EmptyHint(icon: "text.magnifyingglass", text: "没有找到「\(query)」")
        } else {
            let recs = Dictionary(uniqueKeysWithValues: model.allRecordings().map { ($0.id, $0) })
            let grouped = Dictionary(grouping: results, by: \.recordingId)
            let order = grouped.keys.sorted { (recs[$0]?.startedAt ?? "") > (recs[$1]?.startedAt ?? "") }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 18) {
                    Text("\(results.count) 处\(results.count >= 200 ? "（只列最近的 200 处）" : "")")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(order, id: \.self) { id in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(recs[id].map(Format.title) ?? id).font(.headline)
                                if let r = recs[id] { Text(Format.when(r)).font(.caption).foregroundStyle(.secondary) }
                            }
                            ForEach(SearchResults.inReadingOrder(grouped[id] ?? [])) { u in hit(u) }
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private func hit(_ u: Utterance) -> some View {
        Button { model.openUtterance(u) } label: {
            HStack(alignment: .top, spacing: 10) {
                Text(Format.clock(u.start)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.tertiary)
                    .frame(width: 62, alignment: .trailing).padding(.top, 3)
                VStack(alignment: .leading, spacing: 3) {
                    SpeakerChip(name: u.name, label: u.speakerLabel)
                    Text(SearchHighlight.attributed(u.text, query: query.trimmingCharacters(in: .whitespaces)))
                        .font(.system(size: 14)).lineSpacing(3).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.03)))
    }
}
