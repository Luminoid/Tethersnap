import Darwin
import Foundation

/// Naming and cleanup of the Finder-invisible temp files Tethersnap writes
/// beside its outputs: download partials and date-rewrite scratch copies.
/// Every in-process failure removes its own temp file; this reaper is for
/// the ones a killed process left behind.
public enum TemporaryFiles {
    private static let partialPrefix = ".tethersnap-partial-"
    private static let dateRewritePrefix = ".tethersnap-dates-"

    /// Independent writers never share a partial, even for the same destination.
    static func partialURL(for destination: URL) -> URL {
        destination.deletingLastPathComponent().appendingPathComponent(partialPrefix + UUID().uuidString, isDirectory: false)
    }

    static func dateRewriteURL(for original: URL) -> URL {
        original.deletingLastPathComponent().appendingPathComponent(dateRewritePrefix + UUID().uuidString, isDirectory: false)
    }

    /// Legacy names based on a source filename can also name user files.
    /// Only reclaim names in the exact form this module generates.
    private static func isTemporary(_ filename: String) -> Bool {
        for prefix in [partialPrefix, dateRewritePrefix] where filename.hasPrefix(prefix) {
            let suffix = String(filename.dropFirst(prefix.count))
            return UUID(uuidString: suffix)?.uuidString == suffix
        }
        return false
    }

    /// A path that became a directory must never be recursively removed.
    static func remove(_ url: URL) throws {
        guard Darwin.unlink(url.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    /// Delete temp files in `directory` that have not been written to for
    /// `age` seconds (an active download keeps touching its partial). Returns
    /// the number removed; failures are logged, never thrown.
    @discardableResult
    public static func reapStale(in directory: URL,
                                 recursive: Bool = false,
                                 olderThan age: TimeInterval = 600,
                                 fileManager: FileManager = .default) -> Int {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .contentModificationDateKey, .nameKey]
        var options: FileManager.DirectoryEnumerationOptions = [.skipsPackageDescendants]
        if !recursive { options.insert(.skipsSubdirectoryDescendants) }
        guard let enumerator = fileManager.enumerator(at: directory, includingPropertiesForKeys: Array(keys), options: options) else {
            return 0
        }
        let cutoff = Date().addingTimeInterval(-age)
        var removed = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true,
                  let name = values.name, isTemporary(name),
                  let modified = values.contentModificationDate, modified < cutoff else { continue }
            do {
                try remove(url)
                removed += 1
                TethersnapLog.notice(.library, "removed a stale temp file left by an earlier run", private: url.path)
            } catch {
                TethersnapLog.warning(.library, "could not remove a stale temp file", private: url.path, error: error)
            }
        }
        return removed
    }
}
