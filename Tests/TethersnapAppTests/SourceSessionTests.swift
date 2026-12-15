import AppKit
import Foundation
import Testing
import TethersnapKit
@testable import TethersnapApp

/// Cameras deliberately reuse the same handles and storage, with different bytes.
private final class TestCamera: CaptureSource {
    let descriptor: CaptureSourceDescriptor
    var isValid = true
    private var loads = 0
    private let onReload: () throws -> Void

    init(_ descriptor: CaptureSourceDescriptor, onReload: @escaping () throws -> Void = {}) {
        self.descriptor = descriptor
        self.onReload = onReload
    }

    func loadItems() throws -> [CaptureItem] {
        loads += 1
        if loads > 1 { try onReload() }
        return [UInt32(1), 2].map { handle in
            CaptureItem(handle: handle, storageID: 1, filename: "\(descriptor.name)-\(handle).jpg", kind: .image, sizeInBytes: 1, date: nil)
        }
    }

    func thumbnailPayload(for item: CaptureItem) throws -> ThumbnailPayload? {
        ThumbnailPayload(data: imageData(for: item), isComplete: true)
    }

    func imageData(for item: CaptureItem) -> Data {
        Data([descriptor.name == "A" ? UInt8(loads) : 10])
    }

    func download(_ item: CaptureItem, to directory: URL, skipExisting: Bool, cancelToken: CancelToken?, progress: ((Int64, Int64) -> Void)?) throws -> DownloadResult {
        Issue.record("A stale request reached the new camera")
        throw CaptureSourceError.foreignItem
    }

    func close() {
        isValid = false
    }
}

@MainActor
@Suite("Capture sessions")
struct SourceSessionTests {
    private let first = CaptureSourceDescriptor(id: "a", name: "A", kind: .camera, detail: nil, location: .usb(.switch1))
    private let second = CaptureSourceDescriptor(id: "b", name: "B", kind: .camera, detail: nil, location: .usb(.switch2))

    @Test(arguments: [false, true])
    func `A superseded refresh cannot replace or close the next camera`(fail: Bool) async throws {
        let started = AsyncStream.makeStream(of: Void.self)
        let release = DispatchSemaphore(value: 0)
        let service = SourceService { descriptor in
            TestCamera(descriptor) {
                started.continuation.yield()
                guard release.wait(timeout: .now() + 5) == .success else {
                    Issue.record("Refresh gate timed out")
                    throw CancellationError()
                }
                if fail { throw CaptureSourceError.noOpenSource }
            }
        }
        let model = AppModel(service: service)
        await model.open(first)
        try #require(model.phase == .ready)
        let refresh = Task { await model.refresh() }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()

        // The new open sets its generation before yielding the main actor to unblock.
        let unblock = Task { @MainActor in release.signal() }
        await model.open(second)
        _ = await unblock.value
        await refresh.value

        #expect(model.phase == .ready)
        #expect(model.activeSource == second)
        #expect(model.items.first?.filename == "B-1.jpg")
        #expect(await service.isValid())
    }

    @Test(arguments: [false, true])
    func `An old decode cannot refill a new camera's cache`(preview: Bool) async throws {
        let started = AsyncStream.makeStream(of: Void.self)
        let release = AsyncStream.makeStream(of: Void.self)
        let model = AppModel(service: SourceService { TestCamera($0) }) { bytes, _ in
            if bytes.first == 1 {
                started.continuation.yield()
                var iterator = release.stream.makeAsyncIterator()
                _ = await iterator.next()
            }
            return NSImage(size: NSSize(width: Int(bytes.first ?? 0), height: 1))
        }
        await model.open(first)
        let oldItem = try #require(model.items.first)
        let pending = Task { @MainActor in
            if preview { return try? await model.fullImage(for: oldItem) }
            return await model.thumbnail(for: oldItem)
        }
        var iterator = started.stream.makeAsyncIterator()
        _ = await iterator.next()
        await model.open(second)
        release.continuation.yield()

        #expect(await pending.value == nil)
        let newItem = try #require(model.items.first)
        #expect(newItem.id == oldItem.id)
        let image = try await (preview ? model.fullImage(for: newItem) : model.thumbnail(for: newItem))
        #expect(image?.size.width == 10)
    }

    @Test
    func `Refreshing an unchanged item renews both image caches and cell requests`() async throws {
        let model = AppModel(service: SourceService { TestCamera($0) }) { bytes, _ in
            NSImage(size: NSSize(width: Int(bytes.first ?? 0), height: 1))
        }
        await model.open(first)
        let item = try #require(model.items.first)
        let revision = model.thumbnailGeneration
        #expect(await model.thumbnail(for: item)?.size.width == 1)
        #expect(try await model.fullImage(for: item).size.width == 1)

        await model.refresh()

        #expect(model.thumbnailGeneration != revision)
        #expect(await model.thumbnail(for: item)?.size.width == 2)
        #expect(try await model.fullImage(for: item).size.width == 2)
    }

    @Test
    func `A deferred export cannot use a reused handle after a source change`() async throws {
        let model = AppModel(service: SourceService { TestCamera($0) })
        await model.open(first)
        let item = try #require(model.items.first)
        let request = SourceService.ExportRequest(items: [item], generation: model.openGeneration, groupedByFolder: false)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }

        await model.open(second)
        #expect(model.items.first?.id == item.id)
        await model.export(request, to: folder, forPhotos: false)
        #expect(model.exportSummary == nil)
        await #expect(throws: CancellationError.self) {
            try await model.service.download(request, to: folder, forPhotos: false, cancelToken: nil) { _, _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test
    func `A changed file at the same path invalidates pending exports after refresh`() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let file = scratch.appendingPathComponent("shot.jpg")
        let output = scratch.appendingPathComponent("out")
        try Data([1]).write(to: file)
        let model = AppModel()
        await model.open(.folder(scratch))
        let item = try #require(model.items.first)
        let request = SourceService.ExportRequest(items: [item], generation: model.openGeneration, groupedByFolder: false)

        try Data([2, 3]).write(to: file)
        await model.refresh()

        #expect(model.items.first?.id == item.id)
        #expect(model.items.first?.sizeInBytes == 2)
        await model.export(request, to: output, forPhotos: false)
        #expect(model.exportSummary == nil)
        #expect(!FileManager.default.fileExists(atPath: output.path))
        await #expect(throws: CancellationError.self) {
            try await model.service.download(request, to: output, forPhotos: false, cancelToken: nil) { _, _ in }
        }
    }

    @Test
    func `Separate grouped downloads keep both equal-size photos regardless of selection order`() async throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = scratch.appendingPathComponent("source")
        let output = scratch.appendingPathComponent("export")
        defer { try? FileManager.default.removeItem(at: scratch) }
        for name in ["A", "B"] {
            let folder = source.appendingPathComponent("\(name)/Game")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(name.utf8).write(to: folder.appendingPathComponent("shot.jpg"))
        }
        let service = SourceService()
        let opened = try await service.open(.folder(source), generation: 1)
        try #require(opened.items.count == 2)
        let reversed = opened.items.sorted { ($0.fileURL?.path ?? "") > ($1.fileURL?.path ?? "") }

        for item in reversed {
            let request = SourceService.ExportRequest(items: [item], generation: 1, groupedByFolder: true)
            let outcome = try await service.download(request, to: output, forPhotos: false, cancelToken: nil) { _, _ in }
            #expect(outcome.saved == 1)
        }

        #expect(try Data(contentsOf: output.appendingPathComponent("Game/shot.jpg")) == Data("A".utf8))
        #expect(try Data(contentsOf: output.appendingPathComponent("Game/shot-2.jpg")) == Data("B".utf8))
    }

    @Test
    func `A refresh or source switch closes the active preview even when a handle is reused`() async throws {
        let model = AppModel(service: SourceService { TestCamera($0) })
        await model.open(first)
        let item = try #require(model.items.first)
        model.preview(item)

        await model.refresh()
        #expect(model.previewItem == nil)

        model.preview(item)
        await model.open(second)
        #expect(model.items.first?.id == item.id)
        #expect(model.previewItem == nil)
    }

    @Test
    func `Preview follows the selection even when the range anchor is elsewhere`() async throws {
        let model = AppModel(service: SourceService { TestCamera($0) })
        await model.open(first)
        let firstItem = try #require(model.filteredItems.first)
        let lastItem = try #require(model.filteredItems.last)
        model.select(firstItem, modifiers: [])
        model.clearSelection()
        model.previewSelected()
        #expect(model.previewTarget == nil)
        #expect(model.previewItem == nil)

        model.selection = [lastItem.id]
        model.previewSelected()
        #expect(model.previewItem == lastItem)
        model.selectAll()
        #expect(model.previewTarget == firstItem)
        model.select(firstItem, modifiers: .command)
        #expect(model.previewTarget == lastItem)
    }

    @Test
    func `Dragging from a thumbnail selects in either direction and updates the export targets`() async throws {
        let model = AppModel(service: SourceService { TestCamera($0) })
        await model.open(first)
        let left = try #require(model.filteredItems.first)
        let right = try #require(model.filteredItems.last)
        let frames = [left.id: CGRect(x: 0, y: 0, width: 100, height: 80), right.id: CGRect(x: 112, y: 0, width: 100, height: 80)]
        let start = CGPoint(x: 160, y: 40)
        var drag = GridSelectionDrag(start: start, selection: [left.id], modifiers: [])

        drag.move(to: CGPoint(x: 20, y: 40))
        model.selection = drag.selection(in: frames)
        #expect(model.selectedItems == [left, right])
        #expect(model.exportTargets == [left, right])

        drag.move(to: CGPoint(x: 130, y: 15))
        model.selection = drag.selection(in: frames)
        #expect(model.selectedItems == [right])
        #expect(model.exportTargets == [right])
        drag.move(to: CGPoint(x: 205, y: 75))
        model.selection = drag.selection(in: frames)
        #expect(model.selectedItems == [right])
    }

    @Test
    func `A stationary rectangle picks up late cells and their final positions during first layout`() {
        let first = CaptureItem.ID.ptp(handle: 1, storageID: 1)
        let second = CaptureItem.ID.ptp(handle: 2, storageID: 1)
        let third = CaptureItem.ID.ptp(handle: 3, storageID: 1)
        var drag = GridSelectionDrag(start: .zero, selection: [], modifiers: [])
        drag.move(to: CGPoint(x: 180, y: 130))
        var frames = [first: CGRect(x: 10, y: 10, width: 100, height: 80), second: CGRect(x: 120, y: 900, width: 100, height: 80)]
        #expect(drag.selection(in: frames) == [first])

        frames[second] = CGRect(x: 120, y: 10, width: 100, height: 80)
        frames[third] = CGRect(x: 10, y: 100, width: 100, height: 80)
        #expect(drag.selection(in: frames) == [first, second, third])

        frames[first] = nil
        #expect(drag.selection(in: frames) == [second, third])
    }

    @Test(arguments: [NSEvent.ModifierFlags.shift, .command])
    func `Dragging from a gap adds intersecting rows to the initial selection`(modifier: NSEvent.ModifierFlags) {
        let top = CaptureItem.ID.ptp(handle: 1, storageID: 1)
        let bottom = CaptureItem.ID.ptp(handle: 2, storageID: 1)
        let previous = CaptureItem.ID.ptp(handle: 3, storageID: 1)
        let frames = [top: CGRect(x: 10, y: 10, width: 100, height: 80), bottom: CGRect(x: 10, y: 100, width: 100, height: 80)]
        var drag = GridSelectionDrag(start: CGPoint(x: 5, y: 5), selection: [previous], modifiers: modifier)

        drag.move(to: CGPoint(x: 50, y: 110))
        let expanded = drag.selection(in: frames)
        drag.move(to: CGPoint(x: 50, y: 95))
        let shrunk = drag.selection(in: frames)
        drag.move(to: CGPoint(x: 5, y: 30))
        let empty = drag.selection(in: frames)

        #expect(expanded == [previous, top, bottom])
        #expect(shrunk == [previous, top])
        #expect(empty == [previous])
    }

    @Test
    func `Get Info follows the clicked item and preserves an existing group selection`() async throws {
        let model = AppModel(service: SourceService { TestCamera($0) })
        await model.open(first)
        let one = try #require(model.filteredItems.first)
        let two = try #require(model.filteredItems.last)
        model.select(one, modifiers: [])
        model.showInfo(for: two)
        #expect(model.isInfoPresented)
        #expect(model.selectedItems == [two])
        #expect(model.selectionAnchor == two.id)

        model.selectAll()
        model.showInfo(for: one)
        #expect(model.selectedItems == model.filteredItems)
        model.filter = .videos
        #expect(model.selectedItems.isEmpty)
        model.showInfo(for: one)
        #expect(model.selection.isEmpty)

        model.filter = .all
        await model.open(second)
        #expect(!model.isInfoPresented)
        model.showInfo(for: one)
        #expect(!model.isInfoPresented)
        #expect(model.selection.isEmpty)
    }

    @Test
    func `Inspector sizes distinguish unknown device sizes from empty local files`() {
        let empty = CaptureItem(origin: .file(URL(fileURLWithPath: "/empty.jpg")), filename: "empty.jpg", kind: .image, sizeInBytes: 0, date: nil)
        let photo = CaptureItem(handle: 1, storageID: 1, filename: "a.jpg", kind: .image, sizeInBytes: 1234, date: nil)
        #expect(CaptureInfoFormat.size(of: [empty]) == CaptureFormat.size(0))
        #expect(CaptureInfoFormat.size(of: [empty, photo]) == CaptureFormat.size(1234))
        for size in [Int64(0), Int64(UInt32.max)] {
            let unknown = CaptureItem(handle: 2, storageID: 1, filename: "b.jpg", kind: .image, sizeInBytes: size, date: nil)
            #expect(CaptureInfoFormat.size(of: [photo, unknown]) == L10n.infoUnknown)
        }
    }
}
