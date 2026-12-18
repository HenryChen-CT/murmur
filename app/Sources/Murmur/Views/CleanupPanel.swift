import SwiftUI

/// 整理稿（Markdown）拆成的几种块，够用就行：标题、要点、引用、分隔线、段落。
enum CleanupDoc {
    enum Block: Equatable {
        case heading(Int, String)
        case bullet(String)
        case quote(String)
        case paragraph(String)
        case rule
    }

    static func blocks(_ md: String) -> [Block] {
        var out: [Block] = []
        var para: [String] = []
        func flush() {
            if !para.isEmpty { out.append(.paragraph(para.joined(separator: "\n"))); para = [] }
        }
        for raw in md.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw).trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if let h = heading(line) { flush(); out.append(.heading(h.0, h.1)); continue }
            if line == "---" { flush(); out.append(.rule); continue }
            if line.hasPrefix("- ") || line.hasPrefix("* ") { flush(); out.append(.bullet(String(line.dropFirst(2)))); continue }
            if line.hasPrefix("> ") { flush(); out.append(.quote(String(line.dropFirst(2)))); continue }
            para.append(line)
        }
        flush()
        return out
    }

    private static func heading(_ line: String) -> (Int, String)? {
        let level = line.prefix { $0 == "#" }.count
        guard (1...3).contains(level), line.dropFirst(level).hasPrefix(" ") else { return nil }
        return (level, String(line.dropFirst(level + 1)))
    }
}

extension CleanupDoc {
    /// 整份整理稿渲染成一个 NSAttributedString（交给 NSTextView：整篇一次排版，滚动和选择都由系统处理）
    static func attributed(_ blocks: [Block]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        func font(_ size: CGFloat, _ weight: NSFont.Weight = .regular) -> NSFont { .systemFont(ofSize: size, weight: weight) }
        func style(spacingBefore: CGFloat = 0, after: CGFloat = 0, line: CGFloat = 2, head: CGFloat = 0, first: CGFloat = 0) -> NSParagraphStyle {
            let p = NSMutableParagraphStyle()
            p.paragraphSpacingBefore = spacingBefore
            p.paragraphSpacing = after
            p.lineSpacing = line
            p.headIndent = head
            p.firstLineHeadIndent = first
            if head > 0 { p.tabStops = [NSTextTab(textAlignment: .left, location: head)] }
            return p
        }
        func add(_ text: String, base: NSFont, color: NSColor = .labelColor, para: NSParagraphStyle) {
            let bold = NSFontManager.shared.convert(base, toHaveTrait: .boldFontMask)
            var isBold = false
            for part in text.components(separatedBy: "**") {                  // **加粗**；不成对的只当普通文字
                if !part.isEmpty {
                    out.append(NSAttributedString(string: part, attributes: [
                        .font: isBold ? bold : base, .foregroundColor: color, .paragraphStyle: para]))
                }
                isBold.toggle()
            }
            out.append(NSAttributedString(string: "\n", attributes: [.font: base, .paragraphStyle: para]))
        }
        for b in blocks {
            switch b {
            case .heading(let level, let t):
                add(t, base: font(level == 1 ? 17 : 14, .semibold), para: style(spacingBefore: level == 1 ? 0 : 14, after: 6))
            case .bullet(let t):
                add("•\t" + t, base: font(13), para: style(after: 3, line: 3, head: 16))
            case .quote(let t):
                add(t, base: font(11), color: .secondaryLabelColor, para: style(after: 6))
            case .paragraph(let t):
                add(t, base: font(13), para: style(after: 9, line: 4))
            case .rule:
                add(String(repeating: "─", count: 14), base: font(10), color: .tertiaryLabelColor, para: style(spacingBefore: 6, after: 6))
            }
        }
        return out
    }
}

/// 原生文本视图：只读、可选择、跨段复制；背景透明，随系统深浅色。
struct CleanupTextView: NSViewRepresentable {
    let blocks: [CleanupDoc.Block]

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = false
        if let tv = scroll.documentView as? NSTextView {
            tv.isEditable = false
            tv.isSelectable = true
            tv.drawsBackground = false
            tv.textContainerInset = NSSize(width: 14, height: 12)
            tv.isAutomaticLinkDetectionEnabled = false
            tv.usesFindBar = true                      // 点进文字后 ⌘F 在整理稿里查找
            tv.isIncrementalSearchingEnabled = true
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView, context.coordinator.blocks != blocks else { return }
        context.coordinator.blocks = blocks
        tv.textStorage?.setAttributedString(CleanupDoc.attributed(blocks))
        tv.scroll(.zero)
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator { var blocks: [CleanupDoc.Block] = [] }
}

enum InspectorTab: String, CaseIterable, Identifiable {
    case speakers = "说话人", cleanup = "整理稿"
    var id: String { rawValue }
}

/// 右侧栏的「整理稿」页：直接在 App 里读 Claude 整理的纪要和通顺全文。
struct CleanupPanel: View {
    @Environment(AppModel.self) private var model
    let recording: Recording
    @State private var blocks: [CleanupDoc.Block] = []

    var body: some View {
        let running = model.runner.cleaning.contains(recording.id)
        Group {
            if running {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(model.runner.progress[recording.id]?.text ?? "\(model.config.cleanupProvider.label) 整理中").foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !model.hasCleanup(recording) {
                VStack(spacing: 10) {
                    Image(systemName: "sparkles").font(.system(size: 28)).foregroundStyle(.secondary)
                    Text("还没有整理稿").font(.callout)
                    Text("让 \(model.config.cleanupProvider.label) 把话整理通顺，写要点和待办。只发这一条录音的文字。")
                        .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("用 \(model.config.cleanupProvider.label) 整理") { model.cleanup(recording) }.buttonStyle(.borderedProminent)
                }
                .padding(20)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    if recording.cleanupStale { staleBanner }
                    actionBar
                    Divider()
                    CleanupTextView(blocks: blocks)
                }
            }
        }
        .task(id: "\(recording.id)-\(model.revision)-\(running)") { load() }
    }

    private var actionBar: some View {
        HStack(spacing: 8) {
            Button {
                model.cleanup(recording)
            } label: {
                Label("重新整理", systemImage: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help("用 \(model.config.cleanupProvider.label) 重新整理这条录音")
            Spacer(minLength: 0)
            Button {
                model.openCleanup(recording)
            } label: {
                Label("打开文件", systemImage: "arrow.up.right.square")
            }
            .buttonStyle(.borderless)
            .controlSize(.small)
            .help("用默认编辑器打开整理稿 Markdown")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    /// 重新识别过、或手动改过文字之后，整理稿还是基于旧文字
    private var staleBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("整理稿基于旧的文字").font(.callout.weight(.medium))
                Text("这条录音之后重新识别过或手动改过，整理稿还是旧内容。").font(.caption).foregroundStyle(.secondary)
                Button("重新整理…") { model.cleanup(recording) }.buttonStyle(.link).font(.caption)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(Color.orange.opacity(0.12))
    }

    private func load() {
        let url = recording.cleanupURL(home: model.config.home)
        blocks = (try? String(contentsOf: url, encoding: .utf8)).map(CleanupDoc.blocks) ?? []
    }
}
