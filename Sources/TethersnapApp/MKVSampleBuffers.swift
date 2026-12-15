import AVFoundation
import TethersnapKit

/// The decoder supplies constant-rate NV12 and interleaved stereo PCM. Both
/// timelines restart at zero for each seek, with no accumulated rounding.
struct MKVSampleBuffers {
    private let pool: CVPixelBufferPool
    private let width: Int
    private let height: Int
    private let frameRate: Double
    private let audioFormat: CMAudioFormatDescription
    private var videoIndex = 0
    private var sampleIndex: Int64 = 0

    var videoEnd: Double { Double(videoIndex) / frameRate }
    var audioEnd: Double { Double(sampleIndex) / Double(MKVDecoder.sampleRate) }

    init(info: MKVInfo) throws {
        width = info.width
        height = info.height
        frameRate = info.frameRate
        let attributes: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any],
        ]
        var pixels: CVPixelBufferPool?
        guard CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pixels) == kCVReturnSuccess, let pixels else { throw MKVDecoder.Failure.failed }
        pool = pixels

        let stride = UInt32(MKVDecoder.audioBytesPerFrame)
        var stream = AudioStreamBasicDescription(
            mSampleRate: Double(MKVDecoder.sampleRate), mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
            mBytesPerPacket: stride, mFramesPerPacket: 1, mBytesPerFrame: stride,
            mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        guard CMAudioFormatDescriptionCreate(allocator: nil, asbd: &stream, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil,
                                             extensions: nil, formatDescriptionOut: &format) == noErr, let format else { throw MKVDecoder.Failure.failed }
        audioFormat = format
    }

    mutating func video(_ bytes: Data) throws -> CMSampleBuffer {
        var buffer: CVPixelBuffer?
        guard bytes.count == width * height * 3 / 2,
              CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) == kCVReturnSuccess, let buffer else { throw MKVDecoder.Failure.failed }
        try copyPlanes(bytes, to: buffer)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: buffer, formatDescriptionOut: &format) == noErr, let format else {
            throw MKVDecoder.Failure.failed
        }

        let pts = CMTime(seconds: videoEnd, preferredTimescale: 60000)
        videoIndex += 1
        let next = CMTime(seconds: videoEnd, preferredTimescale: 60000)
        var timing = CMSampleTimingInfo(duration: next - pts, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: buffer, formatDescription: format,
                                                       sampleTiming: &timing, sampleBufferOut: &sample) == noErr, let sample else { throw MKVDecoder.Failure.failed }
        return sample
    }

    /// A Core Video pool can pad rows, especially for portrait or odd-aspect clips.
    private func copyPlanes(_ data: Data, to pixel: CVPixelBuffer) throws {
        guard CVPixelBufferLockBaseAddress(pixel, []) == kCVReturnSuccess else { throw MKVDecoder.Failure.failed }
        defer { CVPixelBufferUnlockBaseAddress(pixel, []) }
        try data.withUnsafeBytes { bytes in
            guard var source = bytes.baseAddress else { throw MKVDecoder.Failure.failed }
            for plane in 0 ... 1 {
                let stride = CVPixelBufferGetBytesPerRowOfPlane(pixel, plane)
                let rows = plane == 0 ? height : height / 2
                guard let destination = CVPixelBufferGetBaseAddressOfPlane(pixel, plane), stride >= width,
                      CVPixelBufferGetHeightOfPlane(pixel, plane) == rows else { throw MKVDecoder.Failure.failed }
                if stride == width {
                    destination.copyMemory(from: source, byteCount: width * rows)
                } else {
                    for row in 0 ..< rows {
                        destination.advanced(by: row * stride).copyMemory(from: source.advanced(by: row * width), byteCount: width)
                    }
                }
                source = source.advanced(by: width * rows)
            }
        }
    }

    mutating func audio(_ bytes: Data) throws -> CMSampleBuffer {
        let frames = bytes.count / MKVDecoder.audioBytesPerFrame
        var block: CMBlockBuffer?
        guard frames > 0, frames * MKVDecoder.audioBytesPerFrame == bytes.count,
              CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes.count, blockAllocator: nil, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: bytes.count, flags: 0, blockBufferOut: &block) == noErr, let block else { throw MKVDecoder.Failure.failed }
        try bytes.withUnsafeBytes { source in
            guard let base = source.baseAddress, CMBlockBufferReplaceDataBytes(with: base, blockBuffer: block, offsetIntoDestination: 0,
                                                                               dataLength: bytes.count) == noErr else { throw MKVDecoder.Failure.failed }
        }
        let time = CMTime(value: sampleIndex, timescale: CMTimeScale(MKVDecoder.sampleRate))
        var sample: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: block, formatDescription: audioFormat, sampleCount: frames,
                                                                   presentationTimeStamp: time, packetDescriptions: nil, sampleBufferOut: &sample) == noErr, let sample else {
            throw MKVDecoder.Failure.failed
        }
        sampleIndex += Int64(frames)
        return sample
    }
}
