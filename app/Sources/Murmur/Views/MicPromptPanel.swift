import AppKit
import Observation
import SwiftUI

/// 卡片上现在显示什么
@MainActor @Observable
final class MicPromptModel {
    enum Phase: Equatable { case ask, starting, problem(String, settings: URL?) }

    var app: MicApp
    var phase = Phase.ask
    init(app: MicApp) { self.app = app }
}

/// 右上角的悬浮提醒：不抢焦点，跟着当前桌面（含全屏）。
@MainActor
final class MicPromptPanel {
    private var panel: NSPanel?
    private(set) var model: MicPromptModel?

    var isVisible: Bool { panel != nil }

    func show(_ app: MicApp, onStart: @escaping () -> Void, onClose: @escaping () -> Void) {
        hide(animated: false)
        let model = MicPromptModel(app: app)
        let p = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        let view = MicPromptCard(model: model, onStart: onStart, onClose: onClose) { [weak self] in self?.layout() }
        p.contentView = FirstClickHostingView(rootView: view)
        self.panel = p
        self.model = model
        layout()
        let target = p.frame
        p.setFrame(target.offsetBy(dx: 28, dy: 0), display: false)
        p.alphaValue = 0
        p.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { c in
            c.duration = 0.28
            c.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().setFrame(target, display: true)
            p.animator().alphaValue = 1
        }
    }

    /// 按内容定大小，贴在屏幕右上角：第一次用鼠标所在的屏幕，之后内容变化不换屏
    private func layout() {
        guard let p = panel, let content = p.contentView else { return }
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        let mouse = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
        let screen = (p.isVisible ? p.screen : mouse) ?? NSScreen.main
        guard let area = screen?.visibleFrame else { return }
        p.setFrame(NSRect(x: area.maxX - size.width - 14, y: area.maxY - size.height - 12,
                          width: size.width, height: size.height), display: true)
        p.invalidateShadow()
    }

    func hide(animated: Bool = true) {
        guard let p = panel else { return }
        panel = nil
        model = nil
        guard animated else { p.orderOut(nil); return }
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.18
            p.animator().alphaValue = 0
        }, completionHandler: { MainActor.assumeIsolated { p.orderOut(nil) } })
    }
}

/// 非抢焦窗口里第一下点击就要生效
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

private struct Blur: NSViewRepresentable {
    let radius: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .popover           // 和菜单栏弹窗同一种材质，跟随系统深浅色
        v.blendingMode = .behindWindow
        v.state = .active
        // 毛玻璃在 AppKit 层，SwiftUI 的 clipShape 裁不到它，用蒙版图
        let d = radius * 2 + 1
        let mask = NSImage(size: NSSize(width: d, height: d), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        v.maskImage = mask
        return v
    }

    func updateNSView(_ v: NSVisualEffectView, context: Context) {}
}

/// 非抢焦窗口里系统按钮会画成「未激活」的灰色，所以颜色自己画
private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

struct MicPromptCard: View {
    let model: MicPromptModel
    let onStart: () -> Void
    let onClose: () -> Void
    var onResize: () -> Void = {}

    private var problem: (text: String, settings: URL?)? {
        if case .problem(let t, let u) = model.phase { (t, u) } else { nil }
    }

    var body: some View {
        HStack(spacing: 12) {
            icon
            texts
            action
        }
        .fixedSize()
        .padding(.leading, 12).padding(.vertical, 11)
        // 右边给 × 单独留一列，主按钮和它隔开，避免点错
        .padding(.trailing, 48)
        .overlay(alignment: .topTrailing) { closeButton.padding(6) }
        .background(Blur(radius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .circular).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
        .onChange(of: model.phase) { DispatchQueue.main.async { onResize() } }
    }

    private var texts: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(problem == nil ? "要开始录音吗？" : "没能开始录音")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(.primary)
            if let problem {
                Text(problem.text)
                    .font(.system(size: 11.5)).foregroundStyle(.orange)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 190, alignment: .leading)
            } else {
                Text("\(model.app.name) 正在使用麦克风")
                    .font(.system(size: 11.5)).foregroundStyle(.secondary)
                Text("同时录制麦克风与系统声音")
                    .font(.system(size: 10.5)).foregroundStyle(.tertiary)
            }
        }
        .frame(minWidth: 190, alignment: .leading)
    }

    @ViewBuilder private var action: some View {
        if let problem {
            if let url = problem.settings {
                Button { NSWorkspace.shared.open(url) } label: {
                    Text("打开设置")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(.primary)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Color.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                        .contentShape(RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(PressableStyle())
            }
        } else {
            let starting = model.phase == .starting
            Button(action: onStart) {
                VStack(spacing: 3) {
                    ZStack {
                        Circle().fill(Color.red.gradient)
                            .shadow(color: .red.opacity(0.25), radius: 4, y: 2)
                        if starting {
                            ProgressView().controlSize(.small).colorScheme(.dark)
                        } else {
                            Image(systemName: "mic.fill").font(.system(size: 14, weight: .medium)).foregroundStyle(.white)
                        }
                    }
                    .frame(width: 32, height: 32)
                    Text(starting ? "开始中" : "录音").font(.system(size: 10)).foregroundStyle(.secondary)
                }
                .frame(width: 40)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressableStyle())
            .disabled(starting)
            .accessibilityLabel("开始录音")
        }
    }

    private var closeButton: some View {
        Button(action: onClose) {
            Image(systemName: "xmark")
                .font(.system(size: 11, weight: .bold)).foregroundStyle(.secondary)
                .frame(width: 24, height: 24)
                .background(Color.primary.opacity(0.07), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(PressableStyle())
        // 开始中关掉卡片、录音照样开始，所以这时不让点
        .disabled(model.phase == .starting)
        .help(problem == nil ? "忽略" : "关闭")
        .accessibilityLabel(problem == nil ? "忽略" : "关闭")
    }

    private var icon: some View {
        Image(nsImage: NSApp.applicationIconImage)
            .resizable().frame(width: 36, height: 36)
            .overlay(alignment: .bottomTrailing) {
                if let path = model.app.path {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                        .resizable().frame(width: 18, height: 18)
                        .offset(x: 4, y: 3)
                }
            }
    }
}
