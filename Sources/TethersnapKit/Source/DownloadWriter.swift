import Darwin
import Foundation

/// Shared disk side of every download: skip-by-size, a Finder-invisible
/// partial file, an atomic replace into place, and the capture date stamped as
/// the modification date. The source supplies the bytes through `producer`.
enum DownloadWriter {
    struct SizeMismatch: LocalizedError {
        let filename: String
        let expected: Int64
        let received: Int64

        var errorDescription: String? {
            String(format: KitStrings.localized("error.download_size_mismatch"), filename, expected, received)
        }
    }

    /// `producer` receives a sink and streams the object's bytes into it. The
    /// sink checks `cancelToken` before each chunk (throwing `CancellationError`)
    /// and reports progress; any error thrown through it removes the partial file.
    /// `category` is the log category of the calling source (`.library` for
    /// PTP, `.volume` for files).
    static func write(_ item: CaptureItem,
                      to directory: URL,
                      skipExisting: Bool,
                      cancelToken: CancelToken?,
                      progress: ((Int64, Int64) -> Void)?,
                      category: TethersnapLog.Category = .library,
                      producer: (_ sink: (Data) throws -> Void) throws -> Void) throws -> DownloadResult {
        let destination = directory.appendingPathComponent(item.exportFilename, isDirectory: false)
        // A degenerate name ("", ".", "..", or one with a slash) would resolve
        // the destination to the export folder itself or outside it.
        guard isUsableFilename(item.exportFilename),
              destination.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path else {
            TethersnapLog.error(category, "refusing to export an unusable filename", private: "\(item.origin) as \(item.exportFilename)")
            throw CaptureSourceError.invalidFilename(item.filename)
        }
        let fileManager = FileManager.default
        // Zero and 0xFFFFFFFF can mean unknown on a PTP device. Local file
        // sizes, including zero, are exact.
        let unknownSize = item.handle != nil && (item.sizeInBytes == 0 || item.sizeInBytes == Int64(UInt32.max))
        if let existing = try regularFileSize(at: destination), skipExisting, unknownSize || existing == item.sizeInBytes {
            TethersnapLog.debug(category, "skipping an existing export", private: destination.path)
            return DownloadResult(url: destination, skippedExisting: true)
        }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            TethersnapLog.error(category, "could not create the export folder", private: directory.path, error: error)
            throw error
        }

        TethersnapLog.debug(category, "downloading \(item.sizeInBytes) bytes", private: "\(item.origin) to \(destination.path)")
        let temporary = TemporaryFiles.partialURL(for: destination)
        let descriptor = Darwin.open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o666)
        guard descriptor >= 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            TethersnapLog.error(category, "could not create the partial file", private: destination.path, error: error)
            throw error
        }
        let fileHandle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)

        // Everything through the final replace is guarded: any failure removes
        // the (Finder-invisible) dot-prefixed partial file instead of leaking it.
        var written: Int64 = 0
        do {
            try producer { chunk in
                if let cancelToken, cancelToken.isCancelled { throw CancellationError() }
                try fileHandle.write(contentsOf: chunk)
                written += Int64(chunk.count)
                progress?(written, item.sizeInBytes)
            }
            try fileHandle.close()
            if cancelToken?.isCancelled == true { throw CancellationError() }
            if !unknownSize, written != item.sizeInBytes {
                throw SizeMismatch(filename: item.exportFilename, expected: item.sizeInBytes, received: written)
            }
            // Recheck for a link or special file that appeared during the
            // transfer. POSIX rename also refuses file-over-directory swaps
            // atomically, even if the directory appears after this check.
            _ = try regularFileSize(at: destination)
            guard Darwin.rename(temporary.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } catch {
            try? fileHandle.close()
            try? TemporaryFiles.remove(temporary)
            if error is CancellationError {
                TethersnapLog.notice(category, "download cancelled after \(written)/\(item.sizeInBytes) bytes", private: destination.path)
            } else {
                TethersnapLog.error(category, "download failed after \(written)/\(item.sizeInBytes) bytes", private: destination.path, error: error)
            }
            throw error
        }

        if let date = item.date {
            do {
                try fileManager.setAttributes([.modificationDate: date], ofItemAtPath: destination.path)
            } catch {
                TethersnapLog.warning(category, "could not set the capture date", private: destination.path, error: error)
            }
        }
        TethersnapLog.info(category, "downloaded \(written) bytes", private: destination.path)
        return DownloadResult(url: destination, skippedExisting: false)
    }

    /// A name that can be a single path component inside the export folder.
    static func isUsableFilename(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }

    /// Only an absent path or a regular file is a valid export target.
    private static func regularFileSize(at destination: URL) throws -> Int64? {
        var info = stat()
        guard Darwin.lstat(destination.path, &info) == 0 else {
            if errno == ENOENT { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard info.st_mode & S_IFMT == S_IFREG else {
            throw CocoaError(.fileWriteFileExists, userInfo: [NSFilePathErrorKey: destination.path])
        }
        return info.st_size
    }
}
