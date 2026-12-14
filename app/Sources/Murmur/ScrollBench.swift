import AppKit
import QuartzCore

/// 开发用：MURMUR_BENCH=scroll —— 把窗口里最长的 NSScrollView 以固定速度从头滚到尾，
/// 用显示器刷新回调记录每一帧的间隔，打印卡顿统计后退出。用来量化「滚动不丝滑」。
@MainActor
final class ScrollBench: NSObject {
    private var link: CADisplayLink?
    private var scroll: NSScrollView?
    private var last: CFTimeInterval = 0
    private var intervals: [Double] = []
    private var started: CFTimeInterval = 0
    private var stuck = 0
    private var lastHeight: CGFloat = 0
    private let pixelsPerSecond: CGFloat
    private let maxSeconds: Double

    init(pixelsPerSecond: CGFloat = 3000, maxSeconds: Double = 25) {
        self.pixelsPerSecond = pixelsPerSecond
        self.maxSeconds = maxSeconds
    }

    /// MURMUR_BENCH_PANE=inspector：测最右边的滚动视图（右侧栏），默认测最长的（文稿）
    static func rightmostScrollView(in view: NSView) -> NSScrollView? {
        var best: NSScrollView?
        var bestX: CGFloat = -1
        func walk(_ v: NSView) {
            if let s = v as? NSScrollView, let d = s.documentView, d.frame.height > 300 {
                let x = s.convert(s.bounds, to: nil).minX
                if x > bestX { best = s; bestX = x }
            }
            for sub in v.subviews { walk(sub) }
        }
        walk(view)
        return best
    }

    static func longestScrollView(in view: NSView) -> NSScrollView? {
        var best: NSScrollView?
        func walk(_ v: NSView) {
            if let s = v as? NSScrollView, let d = s.documentView, d.frame.height > (best?.documentView?.frame.height ?? 0) { best = s }
            for sub in v.subviews { walk(sub) }
        }
        walk(view)
        return best
    }

    func start(in window: NSWindow) {
        let inspector = ProcessInfo.processInfo.environment["MURMUR_BENCH_PANE"] == "inspector"
        guard let content = window.contentView,
              let s = inspector ? Self.rightmostScrollView(in: content) : Self.longestScrollView(in: content) else {
            print("BENCH no-scrollview"); fflush(stdout); exit(2)
        }
        scroll = s
        s.contentView.scroll(to: .zero)
        s.reflectScrolledClipView(s.contentView)
        let l = content.displayLink(target: self, selector: #selector(tick(_:)))
        l.add(to: .main, forMode: .common)
        link = l
        var all: [String] = []
        func walk(_ v: NSView) {
            if let sv = v as? NSScrollView { all.append("\(type(of: sv.documentView!))=\(Int(sv.documentView!.frame.height))") }
            for sub in v.subviews { walk(sub) }
        }
        walk(content)
        let rows = (s.documentView as? NSTableView)?.numberOfRows ?? -1
        print("BENCH scrollviews=[\(all.joined(separator: ", "))] rows=\(rows) refresh=\(Int(NSScreen.main?.maximumFramesPerSecond ?? 0))Hz")
    }

    /// MURMUR_BENCH_MODE=events：向窗口派发真实的滚轮事件（走点击检测、光标区域那一整套），而不是直接改滚动位置
    private var debugOnce = true
    private lazy var useEvents = ProcessInfo.processInfo.environment["MURMUR_BENCH_MODE"] == "events"

    private func sendWheel(_ s: NSScrollView, perFrame: Int32) {
        guard let w = s.window, let screen = w.screen ?? NSScreen.main else { return }
        let inWindow = s.convert(NSPoint(x: s.bounds.midX, y: s.bounds.midY), to: nil)
        // NSEvent(cgEvent:) 没有窗口号时，locationInWindow 直接取屏幕坐标；这里要的是窗口内坐标，所以把「屏幕坐标」直接设成窗口内坐标
        let global = inWindow
        let primaryH = NSScreen.screens.first?.frame.height ?? screen.frame.height
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -perFrame, wheel2: 0, wheel3: 0)
        else { return }
        cg.location = CGPoint(x: global.x, y: primaryH - global.y)
        if let ev = NSEvent(cgEvent: cg) {
            if debugOnce {
                debugOnce = false
                let hit = w.contentView?.superview?.hitTest(ev.locationInWindow)
                print("BENCH-DEBUG loc=\(ev.locationInWindow) type=\(ev.type.rawValue) window=\(w.frame) scrollFrameInWindow=\(s.convert(s.bounds, to: nil)) hit=\(hit.map { String(describing: type(of: $0)) } ?? "nil") sameScroll=\(hit?.enclosingScrollView === s)")
            }
            w.sendEvent(ev)
        }
    }

    @objc private func tick(_ l: CADisplayLink) {
        guard let s = scroll, let doc = s.documentView else { return }
        let now = l.timestamp
        if started == 0 { started = now; last = now; return }
        if useEvents {
            intervals.append((now - last) * 1000)
            last = now
            sendWheel(s, perFrame: Int32(pixelsPerSecond * CGFloat(1.0 / Double(NSScreen.main?.maximumFramesPerSecond ?? 60))))
            let atBottom = s.contentView.bounds.origin.y >= doc.frame.height - s.contentView.bounds.height - 5
            if atBottom { stuck += 1 } else { stuck = 0 }
            if stuck > 10 || now - started > maxSeconds { finish() }
            return
        }
        if stuck == 0 { intervals.append((now - last) * 1000) }       // 已经停在底部的帧不算
        last = now
        let y = CGFloat(now - started) * pixelsPerSecond
        let maxY = max(0, doc.frame.height - s.contentView.bounds.height)
        s.contentView.scroll(to: NSPoint(x: 0, y: min(y, maxY)))
        s.reflectScrolledClipView(s.contentView)
        // 到了「当前已知的底」且文档高度不再变化 = 真的到底（List 的行高是边滚边量出来的）
        if y >= maxY, doc.frame.height == lastHeight { stuck += 1 } else { stuck = 0 }
        lastHeight = doc.frame.height
        if stuck > 20 || now - started > maxSeconds { finish() }
    }

    private func finish() {
        link?.invalidate()
        let sorted = intervals.sorted()
        func pct(_ p: Double) -> Double { sorted.isEmpty ? 0 : sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))] }
        let target = 1000.0 / Double(NSScreen.main?.maximumFramesPerSecond ?? 60)
        let slow = intervals.filter { $0 > target * 1.5 }.count
        let big = intervals.filter { $0 > 50 }.count
        let mean = intervals.reduce(0, +) / Double(max(1, intervals.count))
        let endY = scroll?.contentView.bounds.origin.y ?? 0
        let endH = scroll?.documentView?.frame.height ?? 0
        print("BENCH end-offset=\(Int(endY)) doc-height=\(Int(endH))", terminator: " ")
        print(String(format: "BENCH frames=%d mean=%.1fms p50=%.1f p95=%.1f p99=%.1f max=%.1f slow(>1.5x)=%d (%.0f%%) hitches(>50ms)=%d",
                     intervals.count, mean, pct(0.5), pct(0.95), pct(0.99), sorted.last ?? 0, slow,
                     100 * Double(slow) / Double(max(1, intervals.count)), big))
        fflush(stdout)
        exit(0)
    }
}
