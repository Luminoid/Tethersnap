import Darwin
import Foundation

/// Converts local WebM clips into MP4 files for Apple Photos using FFmpeg.
/// Call off the main thread. Only a complete conversion is moved into place.
public struct WebMPhotosExporter: Sendable {
    private let ffmpeg: URL
    private let ffprobe: URL

    public init() throws {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let directories = path.split(separator: ":").filter { $0.hasPrefix("/") }.map(String.init)
            + ["/opt/homebrew/bin", "/usr/local/bin"]
        guard let ffmpeg = Self.executable("ffmpeg", in: directories), let ffprobe = Self.executable("ffprobe", in: directories) else {
            throw ConversionError.missingTools
        }
        self.ffmpeg = ffmpeg
        self.ffprobe = ffprobe
    }

    public func export(_ destination: ExportDestination, skipExisting: Bool, cancelToken: CancelToken?,
                       progress: ((Double) -> Void)? = nil) throws -> DownloadResult {
        let item = destination.item
        guard item.isLocalWebM, let input = item.fileURL else { throw CaptureSourceError.foreignItem }
        guard DownloadWriter.isUsableFilename(item.exportFilename) else { throw CaptureSourceError.invalidFilename(item.filename) }
        try Self.checkCancellation(cancelToken)

        let stem = (item.exportFilename as NSString).deletingPathExtension
        let output = destination.directory.appendingPathComponent("\(stem)-photos.mp4", isDirectory: false)
        let fileManager = FileManager.default
        let existing = try? output.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        if skipExisting, existing?.isRegularFile == true, existing?.isSymbolicLink != true, (existing?.fileSize ?? 0) > 0 {
            return DownloadResult(url: output, skippedExisting: true)
        }
        if fileManager.fileExists(atPath: output.path) {
            throw ConversionError.outputExists(output.lastPathComponent)
        }

        let inputOptions = ["-protocol_whitelist", "file", "-f", "matroska"]
        let probeOptions = ["-v", "error", "-select_streams", "v:0", "-show_entries", "stream=pix_fmt,color_transfer:format=duration", "-of", "json"]
        let probe = try Self.run(ffprobe, arguments: probeOptions + inputOptions + [input.path], item: item, cancelToken: cancelToken)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let metadata = try? decoder.decode(Probe.self, from: probe), let video = metadata.streams.first else {
            throw ConversionError.failed(item.filename)
        }

        try fileManager.createDirectory(at: destination.directory, withIntermediateDirectories: true)
        // Unique sibling file for an atomic move. The regular export reaper
        // also recognizes this suffix if the app is killed mid-conversion.
        let temporary = TemporaryFiles.partialURL(for: destination.directory.appendingPathComponent(UUID().uuidString))
        defer { try? fileManager.removeItem(at: temporary) }

        let videoOptions = video.requiresTenBitOutput
            ? ["-c:v", "libx265", "-pix_fmt", "yuv420p10le", "-tag:v", "hvc1"]
            : ["-c:v", "libx264", "-pix_fmt", "yuv420p"]
        let duration = metadata.format.duration.flatMap(Double.init) ?? 0
        let dateOptions = item.date.map { ["-metadata", "creation_time=\($0.ISO8601Format())"] } ?? []
        let encode = ["-v", "error", "-xerror", "-abort_on", "empty_output_stream", "-nostdin", "-n", "-nostats", "-progress", "pipe:1"] + inputOptions + ["-i", input.path]
            + ["-map", "0:v:0", "-map", "0:a?", "-vf", "pad=ceil(iw/2)*2:ceil(ih/2)*2"] + videoOptions
            + ["-preset", "fast", "-crf", "18", "-c:a", "aac", "-b:a", "192k", "-movflags", "+faststart"]
            + dateOptions + ["-f", "mp4", temporary.path]
        _ = try Self.run(ffmpeg, arguments: encode, item: item, cancelToken: cancelToken) { line in
            let field = "out_time_us="
            guard duration.isFinite, duration > 0, let progress, line.hasPrefix(field), let microseconds = Double(line.dropFirst(field.count)) else { return }
            progress(min(1, max(0, microseconds / 1_000_000 / duration)))
        }

        guard try (temporary.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0) > 0 else { throw ConversionError.failed(item.filename) }
        try Self.checkCancellation(cancelToken)
        if let date = item.date {
            do {
                try FileDates.set(date, at: temporary)
            } catch {
                TethersnapLog.warning(.volume, "could not set the converted clip's Finder dates", private: output.path, error: error)
            }
        }
        try Self.checkCancellation(cancelToken)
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

    private enum ConversionError: LocalizedError {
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

    private static func executable(_ name: String, in directories: [String]) -> URL? {
        directories.lazy.map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private static func checkCancellation(_ token: CancelToken?) throws {
        if token?.isCancelled == true { throw CancellationError() }
    }

    /// Read progress and diagnostics while the child runs. Polling also lets
    /// cancellation stop an encoder that is between progress updates.
    private static func run(_ executable: URL, arguments: [String], item: CaptureItem, cancelToken: CancelToken?,
                            onLine: ((Substring) -> Void)? = nil) throws -> Data {
        try checkCancellation(cancelToken)
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        defer {
            if process.isRunning {
                // A cancelled encode has no output to finalize.
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
        }

        let reader = pipe.fileHandleForReading
        var descriptor = pollfd(fd: reader.fileDescriptor, events: Int16(POLLIN), revents: 0)
        let outputLimit = 32768
        var output = Data()
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            try checkCancellation(cancelToken)
            let ready = poll(&descriptor, 1, 100)
            if ready < 0, errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard ready > 0 else { continue }
            // One read returns the available bytes. Filling the buffer could
            // wait through several progress updates and delay cancellation.
            let count = read(descriptor.fd, &buffer, buffer.count)
            if count < 0, errno == EINTR { continue }
            if count < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard count > 0 else { break }
            let chunk = buffer.prefix(count)
            output.append(contentsOf: chunk)
            if output.count > outputLimit { output.removeFirst(output.count - outputLimit) }
            if let onLine {
                pending.append(contentsOf: chunk)
                while let newline = pending.firstIndex(of: 0x0A) {
                    if let line = String(data: pending[..<newline], encoding: .utf8) { onLine(line[...]) }
                    pending.removeSubrange(...newline)
                }
                if pending.count > outputLimit { pending.removeAll() }
            }
        }
        process.waitUntilExit()
        try checkCancellation(cancelToken)
        guard process.terminationStatus == 0 else {
            TethersnapLog.error(.volume, "WebM conversion tool exited with status \(process.terminationStatus)", private: String(data: output, encoding: .utf8))
            throw ConversionError.failed(item.filename)
        }
        return output
    }
}
