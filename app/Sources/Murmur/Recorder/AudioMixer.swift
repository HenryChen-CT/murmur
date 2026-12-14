import AVFoundation
import Foundation

/// 实时混音：麦克风和系统声音各自到达的片段按主机时钟摆到同一条时间线上，相加后削顶，交给文件写入。
/// 纯逻辑，不碰设备，方便测试。采样率固定 48 kHz 单声道。
struct AudioMixer {
    static let rate = 48_000
    enum Source: Hashable { case mic, system }

    /// 第 0 个采样对应的主机时间（秒）
    let origin: Double
    private var tracks: [Source: [Float]] = [:]
    /// 已经输出的采样数；tracks 里存的是从这个位置往后的部分
    private var written = 0

    init(origin: Double) { self.origin = origin }

    /// samples 的第一个采样发生在主机时间 time。
    mutating func add(_ source: Source, _ samples: [Float], at time: Double) {
        var pos = Int(((time - origin) * Double(Self.rate)).rounded())
        var s = samples[...]
        if pos < written {                                   // 迟到的 / 起点之前的部分丢掉
            let drop = min(s.count, written - pos)
            s = s.dropFirst(drop)
            pos += drop
        }
        guard !s.isEmpty else { return }
        var track = tracks[source] ?? []
        let rel = pos - written
        if rel > track.count { track.append(contentsOf: repeatElement(0, count: rel - track.count)) }   // 缺的补静音
        track.append(contentsOf: s)
        tracks[source] = track
    }

    /// 输出到 (time - latency) 为止的混音；latency 留给迟到的片段。某个来源没送数据就当静音。
    mutating func drain(until time: Double, latency: Double = 0.3) -> [Float] {
        let target = Int(((time - latency - origin) * Double(Self.rate)).rounded())
        guard target > written else { return [] }
        return take(target - written)
    }

    /// 停止时把剩下的输出；stopTime 之后到的数据不要（此时采集会话可能还没真停）
    mutating func finish(at stopTime: Double? = nil) -> [Float] {
        var n = tracks.values.map(\.count).max() ?? 0
        if let stopTime { n = min(n, max(0, Int(((stopTime - origin) * Double(Self.rate)).rounded()) - written)) }
        return take(n)
    }

    private mutating func take(_ n: Int) -> [Float] {
        guard n > 0 else { return [] }
        var out = [Float](repeating: 0, count: n)
        for (key, track) in tracks {
            let m = min(n, track.count)
            for i in 0..<m { out[i] += track[i] }
            tracks[key] = Array(track.dropFirst(m))
        }
        for i in 0..<n { out[i] = max(-1, min(1, out[i])) }
        written += n
        return out
    }
}

enum AudioLevel {
    /// 均方根电平（dBFS），空 = -160
    static func db(_ samples: [Float]) -> Float {
        guard !samples.isEmpty else { return -160 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        let rms = (sum / Float(samples.count)).squareRoot()
        return rms > 1e-8 ? 20 * log10(rms) : -160
    }
}
