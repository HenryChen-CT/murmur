import AVFoundation
import Foundation
import Observation

/// 回放录音：整段，或一句 / 几句（前后各留 0.3 秒）。一次只放一处。
@MainActor @Observable
final class AudioPlayer {
    struct Item {
        let key: String               // 正在放哪一句（utterance id），文稿据此高亮
        let range: PlaybackRange
    }

    private(set) var activeKey: String?
    private(set) var position: Double = 0
    private(set) var isPlaying = false
    private(set) var wholeRecording = false
    private(set) var lastError: String?

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var loaded: URL?
    @ObservationIgnored private var queue: [Item] = []
    @ObservationIgnored private var current: Item?
    @ObservationIgnored private var timer: Timer?

    func play(url: URL, items: [Item], whole: Bool = false) {
        stop()
        guard !items.isEmpty else { return }
        do {
            if loaded != url || player == nil {
                player = try AVAudioPlayer(contentsOf: url)
                loaded = url
            }
        } catch {
            lastError = "打不开录音：\(error.localizedDescription)"
            return
        }
        lastError = nil
        queue = items
        wholeRecording = whole
        advance()
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func playLine(url: URL, utterance u: Utterance, duration: Double) {
        play(url: url, items: [Item(key: u.id, range: .around(start: u.start, end: u.end, duration: duration))])
    }

    func playWhole(url: URL, duration: Double) {
        play(url: url, items: [Item(key: "", range: PlaybackRange(start: 0, end: duration))], whole: true)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        player?.stop()
        isPlaying = false
        activeKey = nil
        current = nil
        queue = []
        wholeRecording = false
    }

    private func advance() {
        guard !queue.isEmpty, let p = player else { stop(); return }
        let item = queue.removeFirst()
        current = item
        activeKey = item.key
        p.currentTime = item.range.start
        position = item.range.start
        p.play()
        isPlaying = true
    }

    private func tick() {
        guard let p = player, let cur = current else { return }
        position = p.currentTime
        if p.currentTime >= cur.range.end || !p.isPlaying { advance() }
    }
}
