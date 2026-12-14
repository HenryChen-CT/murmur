import SwiftUI

/// 主窗口：左边录音列表（+ 搜索、声纹），右边文稿和说话人。
struct MainWindow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationSplitView {
            Sidebar().navigationSplitViewColumnWidth(min: 210, ideal: 250, max: 340)
        } detail: {
            detail
        }
        .frame(minWidth: 940, minHeight: 580)
        .onAppear {
            if model.selection == nil {
                model.selection = model.allRecordings().first.map { .recording($0.id) }
            }
        }
    }

    @ViewBuilder private var detail: some View {
        switch model.selection {
        case .recording(let id):
            if let r = model.allRecordings().first(where: { $0.id == id }) {
                TranscriptView(recording: r).id(r.id)
            } else {
                EmptyHint(icon: "waveform", text: "找不到这条录音")
            }
        case .search: SearchView()
        case .voices: VoicesView()
        case nil:
            EmptyHint(icon: "waveform", text: "还没有录音", detail: "点菜单栏的 ● 或按 ⌘⇧R 开始。")
        }
    }
}
