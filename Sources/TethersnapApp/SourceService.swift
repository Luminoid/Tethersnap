import Foundation
import TethersnapKit

/// Owns the (non-Sendable) open capture source and serializes every operation
/// on it. Blocking USB and disk I/O runs inside the actor on its own dispatch
/// queue (not the cooperative pool, which multi-second synchronous transfers
/// would starve), which keeps callers responsive and makes concurrent UI
/// requests (thumbnails vs. export) queue up safely.
actor SourceService {
    private let makeSource: @Sendable (CaptureSourceDescriptor) throws -> any CaptureSource
    private var source: (any CaptureSource)?
    private var generation = 0
    private var listing: [CaptureItem] = [] {
        didSet { groupedNames = nil }
    }

    private var groupedNames: GroupedExportNames?

    init(makeSource: @escaping @Sendable (CaptureSourceDescriptor) throws -> any CaptureSource = { try CaptureSources.open($0) }) {
        self.makeSource = makeSource
    }

    private nonisolated let executorQueue = DispatchSerialQueue(label: "dev.luminoid.Tethersnap.SourceService")

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        executorQueue.asUnownedSerialExecutor()
    }

    struct OpenedSource {
        /// The post-open descriptor: a PTP device reports its model and firmware.
        let descriptor: CaptureSourceDescriptor
        let items: [CaptureItem]
    }

    /// Captured before the destination panel, folder probe or drag can suspend.
    struct ExportRequest: Sendable {
        let items: [CaptureItem]
        let generation: Int
        let groupedByFolder: Bool
    }

    /// Outcome of one export run; `cancelled` means it stopped early.
    struct ExportOutcome {
        var saved = 0
        var skipped = 0
        var cancelled = false
    }

    private static let dragFolderPrefix = "tethersnap-drag-"
    /// A drag folder untouched this long is one Finder finished copying from.
    private static let dragFolderGrace: TimeInterval = 300

    /// Everything attached right now: USB devices (consoles first), then
    /// mounted external volumes. IOKit and mount-table lookups stay off main.
    func attachedSources() -> [CaptureSourceDescriptor] {
        CaptureSources.attached()
    }

    /// False once the open source desynchronized (PTP) or vanished (volume),
    /// or when nothing is open.
    func isValid() -> Bool {
        source?.isValid ?? false
    }

    /// Open `descriptor`, closing whatever was open, and enumerate its captures.
    func open(_ descriptor: CaptureSourceDescriptor, generation: Int) throws -> OpenedSource {
        guard generation > self.generation else { throw CancellationError() }
        close(through: generation)
        let opened = try makeSource(descriptor)
        do {
            listing = try opened.loadItems()
        } catch {
            opened.close()
            throw error
        }
        source = opened
        return OpenedSource(descriptor: opened.descriptor, items: listing)
    }

    func reloadItems(generation: Int) throws -> [CaptureItem] {
        listing = try openSource(generation: generation).loadItems()
        return listing
    }

    func thumbnailPayload(for item: CaptureItem, generation: Int) throws -> ThumbnailPayload? {
        try Task.checkCancellation()
        return try openSource(generation: generation).thumbnailPayload(for: item)
    }

    func fullImageData(for item: CaptureItem, generation: Int) throws -> Data {
        try Task.checkCancellation()
        return try openSource(generation: generation).imageData(for: item)
    }

    /// A refresh within the same session can remove a file or reuse its
    /// handle. Check the snapshot just before handing the request to the source.
    private func exportSource(for request: ExportRequest) throws -> any CaptureSource {
        try Task.checkCancellation()
        let source = try openSource(generation: request.generation)
        let current = Dictionary(listing.lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        guard !request.items.isEmpty, request.items.allSatisfy({ current[$0.id] == $0 }) else {
            TethersnapLog.notice(.app, "discarding an export for a changed listing")
            throw CancellationError()
        }
        return source
    }

    private func destinations(for request: ExportRequest, under directory: URL) -> [ExportDestination] {
        guard request.groupedByFolder else {
            return request.items.exportDestinations(under: directory, groupedByFolder: false)
        }
        let names = groupedNames ?? GroupedExportNames(listing)
        groupedNames = names
        return names.destinations(for: request.items, under: directory)
    }

    /// Download each destination's item into its directory (one folder, or a
    /// subfolder per source folder; the model decides from the view mode).
    /// `progress` reports (items completed, fraction of the current file); the
    /// fraction resets to 0 as each item starts, so a skipped file cannot leave
    /// a stale bar. Cancellation is an outcome, not an error, so partial save
    /// counts survive.
    func download(_ request: ExportRequest, to directory: URL,
                  forPhotos: Bool,
                  cancelToken: CancelToken?,
                  progress: @escaping @Sendable (Int, Double) -> Void) throws -> ExportOutcome {
        let source = try exportSource(for: request)
        let destinations = destinations(for: request, under: directory)
        let converter = forPhotos ? try WebMPhotosExporter() : nil
        // Reclaim stale UUID partials after an interrupted export, listing
        // each existing destination folder once, off main.
        for directory in Set(destinations.map(\.directory)) where FileSystem.isDirectory(directory) {
            TemporaryFiles.reapStale(in: directory)
        }
        var outcome = ExportOutcome()
        for (index, destination) in destinations.enumerated() {
            if let cancelToken, cancelToken.isCancelled {
                outcome.cancelled = true
                break
            }
            progress(index, 0)
            do {
                let result: DownloadResult = if let converter {
                    try converter.export(destination, skipExisting: true, cancelToken: cancelToken) { progress(index, $0) }
                } else {
                    try source.download(destination.item, to: destination.directory, skipExisting: true, cancelToken: cancelToken) { received, total in
                        progress(index, total > 0 ? Double(received) / Double(total) : 0)
                    }
                }
                if result.skippedExisting {
                    outcome.skipped += 1
                } else {
                    outcome.saved += 1
                }
            } catch is CancellationError {
                outcome.cancelled = true
                break
            }
            progress(index + 1, 0)
        }
        return outcome
    }

    /// Export the dragged captures into a fresh temporary folder. A single
    /// item hands back its file URL (a file-backed one needs no copy at all);
    /// several hand back a named folder (a SwiftUI drag carries one file
    /// promise), with a subfolder per source folder when `groupedByFolder`.
    func exportToTemporary(_ request: ExportRequest) throws -> URL {
        let source = try exportSource(for: request)
        let items = request.items
        if items.count == 1, let url = items[0].fileURL {
            return url
        }
        // Earlier drags of this run that Finder is done with go first.
        Self.reapDragTemporaries(olderThan: Self.dragFolderGrace)
        let container = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(Self.dragFolderPrefix)\(UUID().uuidString)")
        let directory = items.count > 1
            ? container.appendingPathComponent(L10n.dragFolderName)
            : container
        var lastFile: URL?
        for destination in destinations(for: request, under: directory) {
            try Task.checkCancellation()
            lastFile = try source.download(destination.item, to: destination.directory).url
        }
        guard items.count == 1, let lastFile else { return directory }
        return lastFile
    }

    /// Remove leftover drag-export folders (each drag mints one and Finder
    /// copies out of it; nothing else ever deletes them). At launch everything
    /// goes; mid-run and at quit only folders not written to for `age`, since
    /// a drop that just landed may still be copying.
    nonisolated static func reapDragTemporaries(olderThan age: TimeInterval = 0) {
        let fileManager = FileManager.default
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        guard let entries = try? fileManager.contentsOfDirectory(
            at: fileManager.temporaryDirectory, includingPropertiesForKeys: Array(keys)
        ) else { return }
        let cutoff = Date().addingTimeInterval(-age)
        for url in entries where url.lastPathComponent.hasPrefix(dragFolderPrefix) {
            let suffix = String(url.lastPathComponent.dropFirst(dragFolderPrefix.count))
            guard UUID(uuidString: suffix) != nil, (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            if age > 0 {
                let modified = (try? url.resourceValues(forKeys: keys))?.contentModificationDate ?? .distantPast
                guard modified < cutoff else { continue }
            }
            try? fileManager.removeItem(at: url)
        }
    }

    /// Which of `urls` are directories right now, by path. Runs off the main
    /// actor on purpose: a path on an unmounted autofs or SMB share blocks for
    /// the mount timeout, and the actor queue may be inside a long transfer.
    @concurrent
    nonisolated static func existingDirectories(among urls: [URL]) async -> Set<String> {
        Set(urls.filter { FileSystem.isDirectory($0) }.map(\.path))
    }

    /// `detached`: the source is already gone (a USB unplug, an ejected
    /// volume), so it is abandoned without a round trip to the device.
    func close(through generation: Int? = nil, detached: Bool = false) {
        // An old refresh must never close a newer session, even if its close
        // reaches the actor after the next open. Only termination is unconditional.
        if let generation {
            guard generation >= self.generation else { return }
            self.generation = generation
        }
        if detached {
            source?.abandon()
        } else {
            source?.close()
        }
        source = nil
        listing = []
    }

    private func openSource(generation: Int) throws -> any CaptureSource {
        guard generation == self.generation else { throw CancellationError() }
        guard let source else { throw CaptureSourceError.noOpenSource }
        return source
    }
}
