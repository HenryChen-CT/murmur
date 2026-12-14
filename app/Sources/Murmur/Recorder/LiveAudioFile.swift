import AVFoundation
import Foundation

/// 录音中的文件：边录边写 ADTS 格式的 AAC（.aac），每一帧自带头，App 崩溃 / 被杀 / 断电时已经写下的部分都还能读。
/// 不直接写 m4a：m4a 的目录（moov）要到关文件时才写，没关上的 m4a 整个打不开（11-09 实测）。
/// 停止后由 `LiveAudioFile.finalize` 把 .aac 无损转封装成正式的 .m4a（不重新编码，一小时的录音一两秒）。
///
/// 11-09 #8：AVCaptureAudioFileOutput 录了 3.5 秒就不再写文件，没有任何报错，一小时的会议全丢。
/// 所以写文件这一步自己做，写失败时换一个新分段接着写，不让一次失败毁掉整条录音。
final class LiveAudioFile {
    let finalURL: URL
    private var file: AVAudioFile?
    private var segment = 0
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(AudioMixer.rate), channels: 1,
                                       interleaved: false)!
    /// 写过的采样数（含失败后换分段重写成功的），给停止后的核对用
    private(set) var samplesWritten = 0
    /// 写失败、换了新分段的次数
    private(set) var recoveries = 0

    init(finalURL: URL) throws {
        self.finalURL = finalURL
        try openNextSegment()
    }

    /// 第 n 个分段：rec-x.aac、rec-x.2.aac、rec-x.3.aac…
    static func segmentURL(_ finalURL: URL, _ n: Int) -> URL {
        let base = finalURL.deletingPathExtension()
        return n <= 1 ? base.appendingPathExtension("aac")
                      : base.deletingLastPathComponent().appendingPathComponent("\(base.lastPathComponent).\(n).aac")
    }

    /// 这条录音已有的分段，按顺序
    static func segments(for finalURL: URL) -> [URL] {
        var out: [URL] = []
        var n = 1
        while FileManager.default.fileExists(atPath: segmentURL(finalURL, n).path) {
            out.append(segmentURL(finalURL, n))
            n += 1
        }
        return out
    }

    private func openNextSegment() throws {
        file = nil
        segment += 1
        let url = Self.segmentURL(finalURL, segment)
        try? FileManager.default.removeItem(at: url)
        file = try AVAudioFile(forWriting: url, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: AudioMixer.rate, AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 96_000,
        ])
    }

    /// 写失败就关掉当前分段、开一个新的再写一次；还失败才抛出（交给上层提示用户）。
    func write(_ samples: [Float]) throws {
        guard !samples.isEmpty,
              let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)) else { return }
        buf.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            buf.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
        }
        do {
            guard let file else { throw DatabaseError(description: "录音文件没有打开") }
            try file.write(from: buf)
        } catch {
            recoveries += 1
            try openNextSegment()
            try file!.write(from: buf)
        }
        samplesWritten += samples.count
    }

    /// 释放 AVAudioFile 才会把最后几帧写下去
    func close() { file = nil }

    enum FinalizeError: Error, CustomStringConvertible {
        case noAudio, exportFailed(String)
        var description: String {
            switch self {
            case .noAudio: "没有录到声音"
            case .exportFailed(let m): "录音文件转换失败：\(m)"
            }
        }
    }

    /// 停止后：分段拼成一个 .aac（ADTS 帧直接首尾相接即可），再无损转成 finalURL（.m4a），成功后删掉 .aac。
    /// 转换失败时保留拼好的 .aac 并返回它（ffmpeg 和播放器都能读），录音不会因此丢。
    /// 没有分段、finalURL 已存在：说明已经处理过（或不是这套写法录的），原样返回。
    /// 会阻塞调用线程（等转换），不要在主线程调。
    @discardableResult
    static func finalize(_ finalURL: URL, timeout: TimeInterval = 120) throws -> URL {
        let fm = FileManager.default
        let parts = segments(for: finalURL)
        if parts.isEmpty {
            if fm.fileExists(atPath: finalURL.path) { return finalURL }
            throw FinalizeError.noAudio
        }
        let joined = segmentURL(finalURL, 1)
        if parts.count > 1 {
            let handle = try FileHandle(forWritingTo: joined)
            handle.seekToEndOfFile()
            for p in parts.dropFirst() {
                handle.write(try Data(contentsOf: p))
            }
            try handle.close()
            for p in parts.dropFirst() { try? fm.removeItem(at: p) }
        }
        let tmp = finalURL.deletingPathExtension().appendingPathExtension("tmp.m4a")
        try? fm.removeItem(at: tmp)
        let session = AVAssetExportSession(asset: AVURLAsset(url: joined), presetName: AVAssetExportPresetPassthrough)
        guard let session else { return joined }
        session.outputURL = tmp
        session.outputFileType = .m4a
        let done = DispatchSemaphore(value: 0)
        session.exportAsynchronously { done.signal() }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            session.cancelExport()
            return joined
        }
        guard session.status == .completed, (try? AVAudioFile(forReading: tmp))?.length ?? 0 > 0 else {
            try? fm.removeItem(at: tmp)
            return joined
        }
        try? fm.removeItem(at: finalURL)
        try fm.moveItem(at: tmp, to: finalURL)
        try? fm.removeItem(at: joined)
        return finalURL
    }
}
