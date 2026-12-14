import Foundation

/// Where one item lands in an export: the directory it is written into, under
/// its `exportFilename`.
public struct ExportDestination: Sendable, Equatable {
    public let item: CaptureItem
    public let directory: URL

    public init(item: CaptureItem, directory: URL) {
        self.item = item
        self.directory = directory
    }
}

public extension [CaptureItem] {
    /// Destinations under `root`. Flat: everything straight into `root` under
    /// the globally unique `exportFilename`. Grouped: one subfolder per source
    /// folder (`exportFolderName`; items without one stay in `root`), with
    /// names made unique within each subfolder instead, so `100CANON/IMG_0001.JPG`
    /// and `101CANON/IMG_0001.JPG` both keep their own name.
    func exportDestinations(under root: URL, groupedByFolder: Bool) -> [ExportDestination] {
        if groupedByFolder {
            return GroupedExportNames(self).destinations(for: self, under: root)
        }
        return map { ExportDestination(item: $0, directory: root) }
    }
}

/// Resolve names against the entire listing before selection, filtering or UI
/// sorting. Only duplicates need to keep an override of their original name.
package struct GroupedExportNames: Sendable {
    private var overrides: [CaptureItem.ID: String] = [:]

    package init(_ items: [CaptureItem]) {
        // Finder's default filesystem is case insensitive. Group after sanitizing
        // the folder component, since "A:B" and "A/B" also share a destination.
        let groups = Dictionary(grouping: items) { $0.exportFolderName?.lowercased() }
        for group in groups.values where group.count > 1 {
            let originals = group.sorted(by: Self.precedes).map { item in
                var original = item
                original.exportFilename = original.filename
                return original
            }
            for item in originals.resolvingFilenameCollisions() where item.exportFilename != item.filename {
                overrides[item.id] = item.exportFilename
            }
        }
    }

    package func destinations(for selection: [CaptureItem], under root: URL) -> [ExportDestination] {
        selection.map { item in
            var resolved = item
            resolved.exportFilename = overrides[item.id] ?? item.filename
            let directory = item.exportFolderName.map { root.appendingPathComponent($0, isDirectory: true) } ?? root
            return ExportDestination(item: resolved, directory: directory)
        }
    }

    private static func precedes(_ left: CaptureItem, _ right: CaptureItem) -> Bool {
        switch (left.origin, right.origin) {
        case let (.file(lhs), .file(rhs)): lhs.absoluteString < rhs.absoluteString
        case let (.ptp(lh, ls), .ptp(rh, rs)): (ls, lh) < (rs, rh)
        case (.file, .ptp): true
        case (.ptp, .file): false
        }
    }
}
