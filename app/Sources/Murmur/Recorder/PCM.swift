import CoreMedia
import Foundation

enum PCM {
    /// CMSampleBuffer（LPCM，Float32 或 Int16，单 / 多声道）→ 单声道 Float 和它的主机时间（秒）。
    static func mono(_ sb: CMSampleBuffer) -> (samples: [Float], time: Double)? {
        guard let fd = sb.formatDescription, let asbd = fd.audioStreamBasicDescription,
              asbd.mFormatID == kAudioFormatLinearPCM else { return nil }
        let channels = max(1, Int(asbd.mChannelsPerFrame))
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let nonInterleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0
        let bytes = Int(asbd.mBitsPerChannel) / 8
        guard bytes == (isFloat ? 4 : 2) else { return nil }
        let frames = CMSampleBufferGetNumSamples(sb)
        var out = [Float](repeating: 0, count: frames)

        func value(_ p: UnsafeRawPointer, _ i: Int) -> Float {
            isFloat ? p.load(fromByteOffset: i * 4, as: Float.self) : Float(p.load(fromByteOffset: i * 2, as: Int16.self)) / 32768
        }
        do {
            try sb.withAudioBufferList { list, _ in
                if nonInterleaved {
                    for buf in list {
                        guard let p = buf.mData else { continue }
                        let n = min(frames, Int(buf.mDataByteSize) / bytes)
                        for i in 0..<n { out[i] += value(p, i) / Float(channels) }
                    }
                } else if let buf = list.first, let p = buf.mData {
                    let n = min(frames, Int(buf.mDataByteSize) / (bytes * channels))
                    for i in 0..<n {
                        var sum: Float = 0
                        for c in 0..<channels { sum += value(p, i * channels + c) }
                        out[i] = sum / Float(channels)
                    }
                }
            }
        } catch { return nil }
        let duration = Double(frames) / max(1, asbd.mSampleRate)
        return (out, alignedTime(pts: sb.presentationTimeStamp.seconds, hostNow: hostNow(), duration: duration))
    }

    static func hostNow() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    /// 时间戳和主机时钟差得远（不是同一个时钟）就用到达时间往回推；否则信时间戳。
    static func alignedTime(pts: Double, hostNow: Double, duration: Double) -> Double {
        abs(pts - hostNow) < 10 ? pts : hostNow - duration
    }
}
