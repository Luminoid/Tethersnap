import Foundation

/// Original name retained for callers that export WebM clips.
public typealias WebMPhotosExporter = MatroskaPhotosExporter

/// Converts local WebM and MKV clips into MP4 files for Apple Photos using FFmpeg.
/// Call off the main thread. Only a complete conversion is moved into place.
public struct MatroskaPhotosExporter: Sendable {
    private let ffmpeg: URL
    private let ffprobe: URL

    public init() throws {
        guard let ffmpeg = WebMTools.executable("ffmpeg"), let ffprobe = WebMTools.executable("ffprobe") else {
            throw ConversionError.missingTools
        }
        self.ffmpeg = ffmpeg
        self.ffprobe = ffprobe
    }

    public func export(_ destination: ExportDestination, skipExisting: Bool, cancelToken: CancelToken?,
                       progress: ((Double) -> Void)? = nil) throws -> DownloadResult {
        let item = destination.item
        guard item.canConvertForPhotos, let input = item.fileURL else { throw CaptureSourceError.foreignItem }
        guard DownloadWriter.isUsableFilename(item.exportFilename) else { throw CaptureSourceError.invalidFilename(item.filename) }
        let job = WebMTools.Job.conversion(item.filename, cancelToken)
        try job.checkCancellation()

        let stem = (item.exportFilename as NSString).deletingPathExtension
        // Keep existing WebM names and make the two suffixes disjoint, even
        // for conversions made in separate selections with skipExisting on.
        let suffix = item.isLocalMKV ? "-photos-mkv.mp4" : "-photos.mp4"
        let output = destination.directory.appendingPathComponent(stem + suffix, isDirectory: false)
        let fileManager = FileManager.default
        let existing = try? output.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        if skipExisting, existing?.isRegularFile == true, existing?.isSymbolicLink != true, (existing?.fileSize ?? 0) > 0 {
            return DownloadResult(url: output, skippedExisting: true)
        }
        if fileManager.fileExists(atPath: output.path) {
            throw ConversionError.outputExists(output.lastPathComponent)
        }

        let inputOptions = WebMTools.inputOptions
        // Uppercase V excludes cover art attached to the container.
        let probeOptions = ["-v", "error", "-select_streams", "V:0", "-show_entries", "stream=pix_fmt,color_transfer:format=duration", "-of", "json"]
        let probe = try WebMTools.run(ffprobe, arguments: probeOptions + inputOptions + [input.path], job: job)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let metadata = try? decoder.decode(Probe.self, from: probe), let video = metadata.streams.first else {
            throw ConversionError.failed(item.filename)
        }

        try fileManager.createDirectory(at: destination.directory, withIntermediateDirectories: true)
        let temporary = TemporaryFiles.partialURL(for: output)
        defer { try? TemporaryFiles.remove(temporary) }

        let videoOptions = video.requiresTenBitOutput
            ? ["-c:v", "libx265", "-pix_fmt", "yuv420p10le", "-tag:v", "hvc1"]
            : ["-c:v", "libx264", "-pix_fmt", "yuv420p"]
        let duration = metadata.format.duration.flatMap(Double.init) ?? 0
        let dateOptions = item.date.map { ["-metadata", "creation_time=\($0.ISO8601Format())"] } ?? []
        let encode = ["-v", "error", "-xerror", "-abort_on", "empty_output_stream", "-nostdin", "-n", "-nostats", "-progress", "pipe:1"] + inputOptions + ["-i", input.path]
            + ["-map", "0:V:0", "-map", "0:a?", "-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2"] + videoOptions
            + ["-preset", "fast", "-crf", "18", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart"]
            + dateOptions + ["-f", "mp4", temporary.path]
        _ = try WebMTools.run(ffmpeg, arguments: encode, job: job) { line in
            let field = "out_time_us="
            guard duration.isFinite, duration > 0, let progress, line.hasPrefix(field), let microseconds = Double(line.dropFirst(field.count)) else { return }
            progress(min(1, max(0, microseconds / 1_000_000 / duration)))
        }

        guard try (temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0 else { throw ConversionError.failed(item.filename) }
        try job.checkCancellation()
        if let date = item.date {
            do {
                try FileDates.set(date, at: temporary)
            } catch {
                TethersnapLog.warning(.volume, "could not set the converted clip's Finder dates", private: output.path, error: error)
            }
        }
        try job.checkCancellation()
        try fileManager.moveItem(at: temporary, to: output)
        return DownloadResult(url: output, skippedExisting: false)
    }

    private struct Probe: Decodable {
        let streams: [VideoStream]
        let format: ContainerFormat
    }

    private struct VideoStream: Decodable {
        let pixFmt: String?
        let colorTransfer: String?

        var requiresTenBitOutput: Bool {
            colorTransfer == "smpte2084" || colorTransfer == "arib-std-b67" || pixFmt == "yuv420p10le"
        }
    }

    private struct ContainerFormat: Decodable {
        let duration: String?
    }

    enum ConversionError: LocalizedError {
        case missingTools
        case outputExists(String)
        case failed(String)

        var errorDescription: String? {
            switch self {
            case .missingTools: KitStrings.localized("error.webm.missing_tools")
            case let .outputExists(name): String(format: KitStrings.localized("error.webm.output_exists"), name)
            case let .failed(name): String(format: KitStrings.localized("error.webm.failed"), name)
            }
        }
    }
}
