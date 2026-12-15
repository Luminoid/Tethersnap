import Darwin
import Foundation

/// Shared local-only WebM and MKV input and subprocess handling for conversion and thumbnails.
enum WebMTools {
    static let inputOptions = ["-protocol_whitelist", "file", "-f", "matroska"]

    enum Job {
        case conversion(String, CancelToken?)
        case thumbnail(deadline: ContinuousClock.Instant)
        case probe(CancelToken)
        case subtitles(CancelToken)

        func checkCancellation() throws {
            switch self {
            case let .conversion(_, token):
                if token?.isCancelled == true { throw CancellationError() }
            case let .probe(token), let .subtitles(token):
                if token.isCancelled { throw CancellationError() }
            case let .thumbnail(deadline):
                try Task.checkCancellation()
                if deadline <= .now { throw ToolError.timedOut }
            }
        }
    }

    private enum ToolError: Error {
        case failed
        case oversized
        case timedOut
    }

    static func executable(_ name: String) -> URL? {
        let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let directories = path.split(separator: ":").filter { $0.hasPrefix("/") }.map(String.init)
            + ["/opt/homebrew/bin", "/usr/local/bin"]
        return directories.lazy.map { URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Read progress and diagnostics while the child runs. Polling also lets
    /// cancellation stop an encoder that is between progress updates.
    static func run(_ executable: URL, arguments: [String], job: Job,
                    onLine: ((Substring) -> Void)? = nil) throws -> Data {
        try job.checkCancellation()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        // Never mix diagnostics with a JPEG, JSON document, or subtitle track.
        let outputLimit: Int
        switch job {
        case .thumbnail, .probe:
            process.standardError = FileHandle.nullDevice
            outputLimit = 1 << 20
        case .subtitles:
            process.standardError = FileHandle.nullDevice
            outputLimit = 8 << 20
        case .conversion:
            process.standardError = pipe
            outputLimit = 32768
        }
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
        var output = Data()
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            try job.checkCancellation()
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
            if output.count > outputLimit {
                guard case .conversion = job else { throw ToolError.oversized }
                output.removeFirst(output.count - outputLimit)
            }
            if let onLine {
                pending.append(contentsOf: chunk)
                while let newline = pending.firstIndex(of: 0x0A) {
                    if let line = String(data: pending[..<newline], encoding: .utf8) { onLine(line[...]) }
                    pending.removeSubrange(...newline)
                }
                if pending.count > outputLimit { pending.removeAll() }
            }
        }
        // A child can close stdout before it exits. Keep the thumbnail deadline
        // and export cancellation in force until the process actually stops.
        while process.isRunning {
            try job.checkCancellation()
            Thread.sleep(forTimeInterval: 0.01)
        }
        try job.checkCancellation()
        guard process.terminationStatus == 0 else {
            guard case let .conversion(filename, _) = job else { throw ToolError.failed }
            TethersnapLog.error(.volume, "Matroska conversion tool exited with status \(process.terminationStatus)", private: String(data: output, encoding: .utf8))
            throw MatroskaPhotosExporter.ConversionError.failed(filename)
        }
        return output
    }
}
