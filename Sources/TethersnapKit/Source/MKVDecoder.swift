import Darwin
import Foundation

/// Square-pixel output dimensions and the clocks used by both the decoder and the player.
package struct MKVInfo: Sendable {
    package let width: Int
    package let height: Int
    package let frameRate: Double
    package let duration: Double
    package let hasAudio: Bool
    package let subtitles: [MKVSubtitleTrack]

    package static func read(_ url: URL) async throws -> Self {
        try await MKVDecoder.perform(url) { token in
            guard let probe = WebMTools.executable("ffprobe"), WebMTools.executable("ffmpeg") != nil else { throw MKVDecoder.Failure.missingTools }
            let fields = "stream=index,codec_type,codec_name,width,height,sample_aspect_ratio,avg_frame_rate,r_frame_rate:"
                + "stream_disposition=attached_pic,timed_thumbnails,default:stream_tags=language,title:stream_side_data=rotation:format=duration"
            let arguments = ["-v", "error", "-show_entries", fields, "-of", "json=compact=1"] + WebMTools.inputOptions + [url.path]
            return try Self(probe: WebMTools.run(probe, arguments: arguments, job: .probe(token)))
        }
    }

    init(probe data: Data) throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let probe = try? decoder.decode(MKVProbe.self, from: data),
              let video = probe.streams.first(where: { $0.codecType == "video" && $0.disposition?.attachedPic != 1 && $0.disposition?.timedThumbnails != 1 }),
              let width = video.width, let height = video.height, width > 0, height > 0 else { throw MKVDecoder.Failure.failed }

        // FFmpeg autorotates before applying the scale filter. Preserve the source
        // display aspect, then round to the even dimensions required by NV12.
        let aspect = Self.ratio(video.sampleAspectRatio, separator: ":") ?? 1
        var x = Double(width) * aspect
        var y = Double(height)
        let rotation = video.sideDataList?.compactMap(\.rotation).first ?? 0
        if abs(rotation % 180) == 90 { swap(&x, &y) }
        let scale = min(1, 1920 / max(x, y), 1080 / min(x, y))
        self.width = max(2, Int((x * scale / 2).rounded()) * 2)
        self.height = max(2, Int((y * scale / 2).rounded()) * 2)
        let fps = Self.ratio(video.avgFrameRate) ?? Self.ratio(video.rFrameRate) ?? 30
        frameRate = min(60, max(1, fps))
        let length = probe.format?.duration.flatMap(Double.init) ?? 0
        duration = length.isFinite && length > 0 ? length : 0
        hasAudio = probe.streams.contains { $0.codecType == "audio" }
        subtitles = probe.streams.compactMap { stream in
            guard stream.codecType == "subtitle", let codec = stream.codecName, MKVSubtitleTrack.supports(codec: codec) else { return nil }
            return MKVSubtitleTrack(id: .embedded(stream.index), title: stream.tags?.title, language: stream.tags?.language, isDefault: stream.disposition?.default == 1)
        }
    }

    private static func ratio(_ value: String?, separator: Character = "/") -> Double? {
        guard let parts = value?.split(separator: separator), parts.count == 2,
              let n = Int(parts[0]), let d = Int(parts[1]), n > 0, d > 0 else { return nil }
        return Double(n) / Double(d)
    }
}

private struct MKVProbe: Decodable {
    let streams: [Stream]
    let format: Format?

    struct Format: Decodable { let duration: String? }

    struct Stream: Decodable {
        let index: Int
        let codecType: String?
        let codecName: String?
        let width: Int?
        let height: Int?
        let sampleAspectRatio: String?
        let avgFrameRate: String?
        let rFrameRate: String?
        let disposition: Disposition?
        let tags: Tags?
        let sideDataList: [SideData]?
    }

    struct Disposition: Decodable {
        let attachedPic: Int?
        let timedThumbnails: Int?
        let `default`: Int?
    }

    struct Tags: Decodable {
        let title: String?
        let language: String?
    }

    struct SideData: Decodable { let rotation: Int? }
}

/// Decode directly from a local Matroska file. Each output has one blocking
/// reader so the player's backpressure bounds memory even while paused.
package final class MKVDecoder: Sendable {
    package enum Failure: Error {
        case missingTools
        case failed
    }

    package static let sampleRate = 48000
    package static let audioBytesPerFrame = 4

    package init() {}

    /// Video receives one tightly packed NV12 frame. Audio receives interleaved
    /// signed 16-bit little-endian stereo samples. A consumer returning false
    /// stops both streams. Release any blocked consumers when cancelling.
    package func decode(_ url: URL, info: MKVInfo, from seconds: Double,
                        video: @escaping @Sendable (Data) -> Bool, audio: @escaping @Sendable (Data) -> Bool) async throws {
        guard seconds.isFinite, seconds >= 0 else { throw Failure.failed }
        try await Self.perform(url) { token in
            guard let ffmpeg = WebMTools.executable("ffmpeg") else { throw Failure.missingTools }
            let process = Process()
            process.executableURL = ffmpeg
            process.arguments = Self.arguments(url, info: info, from: seconds)
            process.standardInput = FileHandle.nullDevice
            let frames = Pipe()
            let samples = info.hasAudio ? Pipe() : nil
            process.standardOutput = frames
            if let samples {
                process.standardError = samples
            } else {
                process.standardError = FileHandle.nullDevice
            }

            let group = DispatchGroup()
            group.enter()
            process.terminationHandler = { _ in group.leave() }
            do {
                try process.run()
            } catch {
                group.leave()
                throw error
            }

            let failed = CancelToken()
            let frameSize = info.width * info.height * 3 / 2
            Self.drain(frames, size: frameSize, alignment: frameSize, group: group, token: token, failed: failed, consume: video)
            if let samples {
                Self.drain(samples, size: 1024 * Self.audioBytesPerFrame, alignment: Self.audioBytesPerFrame, group: group, token: token, failed: failed, consume: audio)
            }

            // Only this queue touches the child. Killing it also unblocks a
            // reader waiting for bytes when cancellation arrives between frames.
            while group.wait(timeout: .now() + .milliseconds(40)) == .timedOut {
                if token.isCancelled || failed.isCancelled {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                    group.wait()
                    break
                }
            }
            guard !token.isCancelled else { throw CancellationError() }
            guard !failed.isCancelled, process.terminationStatus == 0 else { throw Failure.failed }
        }
    }

    // MARK: - Subprocesses

    /// Both streams start on the same timeline at the requested position. The
    /// fps filter fills timestamp gaps and aresample inserts any leading silence.
    private static func arguments(_ url: URL, info: MKVInfo, from seconds: Double) -> [String] {
        // stderr is the audio pipe. Keep FFmpeg diagnostics out of the samples.
        var arguments = ["-nostdin", "-nostats", "-v", "quiet"] + WebMTools.inputOptions
        if seconds > 0 { arguments += ["-ss", String(seconds)] }
        let filters = "fps=\(info.frameRate):start_time=0:eof_action=pass,scale=\(info.width):\(info.height):out_range=tv:out_color_matrix=bt709,setsar=1"
        arguments += ["-i", url.path, "-map", "0:V:0", "-vf", filters, "-pix_fmt", "nv12", "-c:v", "rawvideo", "-threads:v", "1", "-f", "rawvideo", "pipe:1"]
        if info.hasAudio {
            arguments += ["-map", "0:a:0", "-af", "aresample=\(sampleRate):async=1:first_pts=0", "-ar", String(sampleRate), "-ac", "2", "-c:a", "pcm_s16le", "-f", "s16le", "pipe:2"]
        }
        return arguments
    }

    private static func drain(_ pipe: Pipe, size: Int, alignment: Int, group: DispatchGroup, token: CancelToken, failed: CancelToken,
                              consume: @escaping @Sendable (Data) -> Bool) {
        DispatchQueue.global(qos: .userInitiated).async(group: group) {
            let reader = pipe.fileHandleForReading
            var data = Data(count: size)
            var offset = 0
            while !token.isCancelled, !failed.isCancelled {
                let count = data.withUnsafeMutableBytes { buffer -> Int in
                    guard let base = buffer.baseAddress else { return -1 }
                    return Darwin.read(reader.fileDescriptor, base.advanced(by: offset), size - offset)
                }
                if count < 0, errno == EINTR { continue }
                if count < 0 {
                    failed.cancel()
                    return
                }
                offset += count
                if count == 0 {
                    if !offset.isMultiple(of: alignment) {
                        failed.cancel()
                    } else if offset > 0, !token.isCancelled, !consume(data.prefix(offset)) {
                        token.cancel()
                    }
                    return
                }
                if offset == size {
                    guard !token.isCancelled, consume(data) else {
                        token.cancel()
                        return
                    }
                    // The renderer can still own this chunk. Start an empty
                    // allocation instead of copying a full frame on mutation.
                    data = Data(count: size)
                    offset = 0
                }
            }
        }
    }

    /// Blocking pipe reads and process waits must not occupy a cooperative
    /// executor thread, the source actor or the main queue.
    fileprivate static func perform<T: Sendable>(_ url: URL, operation: @escaping @Sendable (CancelToken) throws -> T) async throws -> T {
        try Task.checkCancellation()
        guard url.isFileURL, url.host?.isEmpty != false || url.host == "localhost", !url.path.contains("\0") else { throw Failure.failed }
        let token = CancelToken()
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        guard !token.isCancelled else { throw CancellationError() }
                        do {
                            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { throw Failure.failed }
                            return try operation(token)
                        } catch {
                            if token.isCancelled { throw CancellationError() }
                            TethersnapLog.debug(.volume, "MKV playback failed", private: url.path, error: error)
                            throw error as? Failure ?? Failure.failed
                        }
                    })
                }
            }
        } onCancel: {
            token.cancel()
        }
        try Task.checkCancellation()
        return result
    }
}
