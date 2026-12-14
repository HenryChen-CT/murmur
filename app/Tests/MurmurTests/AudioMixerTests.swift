import AVFoundation
import Foundation
import Testing
@testable import Murmur

private let rate = Double(AudioMixer.rate)

private func tone(_ seconds: Double, _ value: Float) -> [Float] {
    [Float](repeating: value, count: Int(seconds * rate))
}

@Test func oneSourceIsPassedThroughAfterTheLatency() {
    var m = AudioMixer(origin: 100)
    m.add(.mic, tone(1, 0.25), at: 100)
    // 到 101.3 秒时，已可输出到 101.3 - 0.3 = 101.0 秒：整整 1 秒
    let out = m.drain(until: 101.3, latency: 0.3)
    #expect(out.count == AudioMixer.rate && out.allSatisfy { $0 == 0.25 })
    #expect(m.drain(until: 101.3, latency: 0.3).isEmpty)               // 不重复输出
}

@Test func twoSourcesAreSummedAndLimited() {
    var m = AudioMixer(origin: 0)
    m.add(.mic, tone(1, 0.3), at: 0)
    m.add(.system, tone(1, 0.4), at: 0)
    #expect(m.drain(until: 1.3, latency: 0.3).allSatisfy { abs($0 - 0.7) < 1e-6 })
    var loud = AudioMixer(origin: 0)
    loud.add(.mic, tone(1, 0.9), at: 0)
    loud.add(.system, tone(1, 0.9), at: 0)
    #expect(loud.drain(until: 1.3, latency: 0.3).allSatisfy { $0 == 1 })    // 削顶，不溢出
}

@Test func gapsBetweenBuffersBecomeSilence() {
    var m = AudioMixer(origin: 0)
    m.add(.system, tone(0.5, 0.5), at: 0)
    m.add(.system, tone(0.5, 0.5), at: 1.0)                          // 中间缺 0.5 秒
    let out = m.drain(until: 2.3, latency: 0.3)
    #expect(out.count == 2 * AudioMixer.rate)
    #expect(out[Int(0.25 * rate)] == 0.5 && out[Int(0.75 * rate)] == 0 && out[Int(1.25 * rate)] == 0.5)
}

@Test func aSilentSourceDoesNotStallTheOther() {
    // 系统没在放声音时 ScreenCaptureKit 可能一直不送数据；只有麦克风也要照常输出
    var m = AudioMixer(origin: 0)
    m.add(.mic, tone(2, 0.2), at: 0)
    let out = m.drain(until: 2.3, latency: 0.3)
    #expect(out.count == 2 * AudioMixer.rate && out.allSatisfy { $0 == 0.2 })
}

@Test func lateBuffersBeforeWhatWasAlreadyWrittenAreDropped() {
    var m = AudioMixer(origin: 0)
    m.add(.mic, tone(1, 0.2), at: 0)
    _ = m.drain(until: 1.3, latency: 0.3)
    m.add(.system, tone(0.5, 0.9), at: 0.2)                           // 迟到：0.2–0.7 秒早已写出去了，整段丢掉
    m.add(.mic, tone(1, 0.2), at: 1.0)
    let out = m.drain(until: 2.3, latency: 0.3)
    #expect(out.count == AudioMixer.rate)
    #expect(out.allSatisfy { abs($0 - 0.2) < 1e-6 })                  // 1.0–2.0 秒只有麦克风
}

@Test func samplesBeforeTheOriginAreTrimmed() {
    var m = AudioMixer(origin: 10)
    m.add(.mic, tone(1, 0.5), at: 9.5)                                 // 一半在起点之前
    let out = m.drain(until: 11.3, latency: 0.3)
    #expect(out.count == AudioMixer.rate && out[Int(0.4 * rate)] == 0.5 && out[Int(0.6 * rate)] == 0)
}

@Test func finishFlushesEverythingThatIsLeft() {
    var m = AudioMixer(origin: 0)
    m.add(.mic, tone(1, 0.2), at: 0)
    m.add(.system, tone(0.5, 0.1), at: 0)
    _ = m.drain(until: 0.8, latency: 0.3)                              // 先写出 0.5 秒
    let rest = m.finish()
    #expect(rest.count == AudioMixer.rate / 2)
    #expect(abs(rest[0] - 0.2) < 1e-6)                                 // 剩下的只有麦克风
}

@Test func finishCutsOffAtTheStopTime() {
    // 停止时系统声音会话要花一两秒才真停，这期间麦克风还在送数据；这些在「停止」之后的不该进文件
    var m = AudioMixer(origin: 0)
    m.add(.mic, tone(4, 0.2), at: 0)                                   // 麦克风一直录到 4 秒
    m.add(.system, tone(2.5, 0.1), at: 0)
    let out = m.finish(at: 2.5)                                        // 但用户在 2.5 秒点的停止
    #expect(out.count == Int(2.5 * rate))
    #expect(abs(out[Int(1 * rate)] - 0.3) < 1e-6)
    // 停止时间之前数据还没到齐：有多少写多少，不补静音到停止时间
    var short = AudioMixer(origin: 0)
    short.add(.mic, tone(1, 0.2), at: 0)
    #expect(short.finish(at: 5).count == AudioMixer.rate)
}

@Test func levelInDecibels() {
    #expect(AudioLevel.db([]) == -160)
    #expect(abs(AudioLevel.db([Float](repeating: 0.1, count: 480)) - (-20)) < 0.01)
    #expect(abs(AudioLevel.db([Float](repeating: 1, count: 480))) < 0.01)
}

private let wave = (0..<AudioMixer.rate).map { Float(sin(Double($0) * 2 * .pi * 440 / rate)) * 0.3 }   // 1 秒

private func seconds(_ url: URL) throws -> Double {
    let f = try AVAudioFile(forReading: url)
    return Double(f.length) / f.processingFormat.sampleRate
}

@Test func liveFileIsFinalizedIntoAnM4aOfTheRightLength() throws {
    let url = try tempDir().appendingPathComponent("w.m4a")
    let w = try LiveAudioFile(finalURL: url)
    try w.write(wave)
    try w.write(wave)
    w.close()
    #expect(FileManager.default.fileExists(atPath: url.deletingPathExtension().appendingPathExtension("aac").path))
    let out = try LiveAudioFile.finalize(url)
    #expect(out == url)
    #expect(abs(try seconds(url) - 2.0) < 0.15)
    #expect(LiveAudioFile.segments(for: url).isEmpty)                  // .aac 转好后删掉
}

/// 11-09 #8 的教训：没关上的 m4a 整个打不开。边录边写的 .aac 在进程没收尾时也能救回来。
@Test func audioWrittenBeforeACrashSurvives() throws {
    let url = try tempDir().appendingPathComponent("crash.m4a")
    var w: LiveAudioFile? = try LiveAudioFile(finalURL: url)
    for _ in 0..<5 { try w!.write(wave) }
    let leaked = Unmanaged.passRetained(w!)                            // 模拟崩溃：写入对象永远不释放、不收尾
    w = nil
    _ = leaked
    try LiveAudioFile.finalize(url)
    #expect(try seconds(url) > 4.5)
}

@Test func segmentsAreJoinedInOrder() throws {
    let url = try tempDir().appendingPathComponent("seg.m4a")
    for n in 1...3 {
        let f = try AVAudioFile(forWriting: LiveAudioFile.segmentURL(url, n), settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: AudioMixer.rate, AVNumberOfChannelsKey: 1])
        let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(wave.count))!
        buf.frameLength = buf.frameCapacity
        wave.withUnsafeBufferPointer { buf.floatChannelData![0].update(from: $0.baseAddress!, count: wave.count) }
        try f.write(from: buf)
    }
    #expect(LiveAudioFile.segments(for: url).count == 3)
    try LiveAudioFile.finalize(url)
    #expect(abs(try seconds(url) - 3.0) < 0.2)
    #expect(LiveAudioFile.segments(for: url).isEmpty)
}

@Test func finalizeWithNothingRecordedFails() throws {
    let url = try tempDir().appendingPathComponent("none.m4a")
    #expect(throws: LiveAudioFile.FinalizeError.self) { try LiveAudioFile.finalize(url) }
}

@Test func watchdogRestartsAStalledMicAndReportsTheGap() {
    var d = CaptureWatchdog(now: 0)
    #expect(d.sampleArrived(at: 1) == .none)
    #expect(d.check(now: 3.5).restart == false)                        // 2.5 秒没数据：还不算断
    let first = d.check(now: 4.5)
    #expect(first.restart && first.event == .stalled(since: 1))       // 超过 3 秒：断了，马上重连
    #expect(d.check(now: 6).restart == false)                          // 5 秒内不重复重连
    #expect(d.check(now: 9.6) == (true, .none))                        // 还没好：再试
    #expect(d.sampleArrived(at: 10) == .recovered(gap: 9))
    #expect(d.check(now: 11).restart == false)
}

@Test func runtimeErrorCountsAsAStallRightAway() {
    var d = CaptureWatchdog(now: 100)
    d.forceStall(now: 100)
    #expect(d.check(now: 100.25).restart)
}
