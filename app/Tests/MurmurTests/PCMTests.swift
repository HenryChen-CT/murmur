import AVFoundation
import CoreMedia
import Foundation
import Testing
@testable import Murmur

/// 造一个 CMSampleBuffer：interleaved LPCM
private func sampleBuffer(frames: Int, channels: Int, float: Bool, pts: Double, fill: (Int, Int) -> Double) throws -> CMSampleBuffer {
    let bits = float ? 32 : 16
    var asbd = AudioStreamBasicDescription(
        mSampleRate: 48_000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: float ? (kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked) : (kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked),
        mBytesPerPacket: UInt32(channels * bits / 8), mFramesPerPacket: 1, mBytesPerFrame: UInt32(channels * bits / 8),
        mChannelsPerFrame: UInt32(channels), mBitsPerChannel: UInt32(bits), mReserved: 0)
    var data = Data()
    for f in 0..<frames {
        for c in 0..<channels {
            let v = fill(f, c)
            if float { var x = Float(v); data.append(Data(bytes: &x, count: 4)) }
            else { var x = Int16(v * 32767); data.append(Data(bytes: &x, count: 2)) }
        }
    }
    var fd: CMAudioFormatDescription?
    CMAudioFormatDescriptionCreate(allocator: nil, asbd: &asbd, layoutSize: 0, layout: nil, magicCookieSize: 0,
                                   magicCookie: nil, extensions: nil, formatDescriptionOut: &fd)
    var block: CMBlockBuffer?
    try data.withUnsafeBytes { raw in
        let st = CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: data.count,
                                                    blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                    dataLength: data.count, flags: 0, blockBufferOut: &block)
        guard st == noErr, let block else { throw DatabaseError(description: "block \(st)") }
        CMBlockBufferReplaceDataBytes(with: raw.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: data.count)
    }
    var sb: CMSampleBuffer?
    let st = CMAudioSampleBufferCreateReadyWithPacketDescriptions(
        allocator: nil, dataBuffer: block!, formatDescription: fd!, sampleCount: frames,
        presentationTimeStamp: CMTime(seconds: pts, preferredTimescale: 48_000), packetDescriptions: nil, sampleBufferOut: &sb)
    guard st == noErr, let sb else { throw DatabaseError(description: "sample buffer \(st)") }
    return sb
}

@Test func stereoFloatBuffersAreAveragedToMono() throws {
    let pts = PCM.hostNow() - 0.1
    let sb = try sampleBuffer(frames: 480, channels: 2, float: true, pts: pts) { _, c in c == 0 ? 0.2 : 0.6 }
    let (samples, time) = try #require(PCM.mono(sb))
    #expect(samples.count == 480 && samples.allSatisfy { abs($0 - 0.4) < 1e-6 })
    #expect(abs(time - pts) < 1e-3)               // 时间戳和主机时钟一致：原样使用
}

@Test func int16BuffersAreScaled() throws {
    let sb = try sampleBuffer(frames: 100, channels: 1, float: false, pts: 0) { _, _ in 0.5 }
    let (samples, _) = try #require(PCM.mono(sb))
    #expect(samples.count == 100 && samples.allSatisfy { abs($0 - 0.5) < 1e-3 })
}

@Test func timestampsFarFromTheHostClockFallBackToArrivalTime() {
    // 时间戳和主机时钟差太远（不是同一个时钟）：用到达时间往回推这一段的时长
    #expect(PCM.alignedTime(pts: 5, hostNow: 1000, duration: 0.5) == 999.5)
    #expect(PCM.alignedTime(pts: 999.8, hostNow: 1000, duration: 0.5) == 999.8)
}
