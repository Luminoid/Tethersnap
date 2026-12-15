import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import os
import Testing
import UniformTypeIdentifiers
@testable import TethersnapKit

@Suite("Volume capture source")
struct VolumeCaptureSourceTests {
    @Test
    func `Folder and volume names and failed reads stay in private log fields`() throws {
        let marker = "private-volume-sentinel"
        let root = try VolumeFixtures.makeRoot(marker)
        defer { try? FileManager.default.removeItem(at: root) }
        let filename = "\(marker).jpg"
        let file = root.appendingPathComponent(filename)
        let item = CaptureItem(origin: .file(file), filename: filename, kind: .image, sizeInBytes: 1, date: nil)
        let entries = OSAllocatedUnfairLock<[TethersnapLogEntry]>(initialState: [])
        let capture: @Sendable (TethersnapLogEntry) -> Void = { entry in entries.withLock { $0.append(entry) } }

        try TethersnapLog.withScopedConfiguration(minimumLevel: .debug, handler: capture) {
            for descriptor in [CaptureSourceDescriptor.folder(root), .volume(root, name: marker, uuid: nil)] {
                let source = try VolumeCaptureSource(root: root, descriptor: descriptor)
                _ = try source.loadItems()
                #expect(throws: CaptureSourceError.self) { try source.imageData(for: item) }
                source.close()
            }
            _ = [item, item].resolvingFilenameCollisions()
        }

        let logs = entries.withLock { $0 }
        #expect(logs.contains { $0.privateDetail?.contains(filename) == true })
        #expect(!logs.contains { $0.message.contains(marker) })
    }

    @Test
    func `A PS5 drive lists its captures by game and ignores everything else`() throws {
        let root = try VolumeFixtures.makeRoot("ps5")
        defer { try? FileManager.default.removeItem(at: root) }
        try VolumeFixtures.populate(root, [
            "PS5/CREATE/Screenshots/Astro/Astro_20260830123456.jpg",
            "PS5/CREATE/Screenshots/Astro/notes.txt",
            "PS5/CREATE/Screenshots/Astro/.hidden.jpg",
            "PS5/CREATE/Video Clips/Astro/Astro_20260830123500.webm",
            "PS5/CREATE/Video Clips/Returnal/Returnal_20260901080000.mp4",
            "System Volume Information/stray.jpg",
            "stray.png",
        ])

        let source = try VolumeCaptureSource(root: root)
        // Enumeration order is the filesystem's (callers sort); compare by name.
        let items = try source.loadItems().sorted { $0.filename < $1.filename }

        #expect(source.layout == .ps5)
        #expect(source.descriptor.kind == .folder)
        #expect(items.map(\.filename) == ["Astro_20260830123456.jpg", "Astro_20260830123500.webm", "Returnal_20260901080000.mp4"])
        #expect(items.map(\.folderName) == ["Astro", "Astro", "Returnal"])
        #expect(items.map(\.kind) == [.image, .video, .video])
        #expect(items[0].sizeInBytes == Int64("PS5/CREATE/Screenshots/Astro/Astro_20260830123456.jpg".utf8.count))
        #expect(items[0].fileURL?.lastPathComponent == "Astro_20260830123456.jpg")
    }

    @Test
    func `DJI camera storage lists originals and exports panoramic video intact`() throws {
        let root = try VolumeFixtures.makeRoot("dji-camera")
        let destination = try VolumeFixtures.makeRoot("dji-export")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: destination)
        }
        let panoramicFilename = "DJI_20261114123611_0003_D.OSV"
        let originals = ["DJI_20261114123456_0001_D.JPG", "DJI_20261114123507_0002_D.MP4", panoramicFilename]
        let paths = originals.map { "DCIM/DJI_001/\($0)" }
        try VolumeFixtures.populate(root, paths + [
            "DCIM/DJI_001/DJI_20261114123507_0002_D.LRF",
            "DCIM/DJI_001/DJI_20261114123611_0003_D.LRF",
            "MISC/OW001.db",
            "MISC/THM/DJI_001/DJI_20261114123507_0002_D.THM",
            "MISC/THM/DJI_001/DJI_20261114123507_0002_D.SCR",
            "MISC/THM/DJI_001/thumbnail.JPG",
            "LOST+FOUND/stray.JPG",
        ])

        let source = try VolumeCaptureSource(root: root)
        let items = try source.loadItems().sorted { $0.filename < $1.filename }

        #expect(source.layout == .dcim)
        #expect(items.map(\.filename) == originals)
        #expect(items.map(\.kind) == [.image, .video, .video])
        #expect(items.map(\.folderName) == ["DJI_001", "DJI_001", "DJI_001"])
        let expectedURLs = paths.map { root.appendingPathComponent($0).resolvingSymlinksInPath() }
        #expect(items.map { $0.fileURL?.resolvingSymlinksInPath() } == expectedURLs)

        let panorama = try #require(items.first { $0.filename == panoramicFilename })
        let originalURL = try #require(panorama.fileURL)
        let result = try source.download(panorama, to: destination, skipExisting: false, cancelToken: nil, progress: nil)
        #expect(result.url.lastPathComponent == panoramicFilename)
        #expect(try Data(contentsOf: result.url) == Data(contentsOf: originalURL))
    }

    @Test
    func `A DJI drone card lists RAW photos, clips, and panorama frames`() throws {
        let root = try VolumeFixtures.makeRoot("dji-drone")
        defer { try? FileManager.default.removeItem(at: root) }
        try VolumeFixtures.populate(root, [
            "DCIM/100MEDIA/DJI_0001.DNG",
            "DCIM/100MEDIA/DJI_0002.MOV",
            "DCIM/100MEDIA/DJI_0002.SRT",
            "DCIM/PANORAMA/100_0003/DJI_0003.JPG",
            "MISC/thumbnail.JPG",
        ])

        let source = try VolumeCaptureSource(root: root)
        let items = try source.loadItems().sorted { $0.filename < $1.filename }

        #expect(source.layout == .dcim)
        #expect(items.map(\.filename) == ["DJI_0001.DNG", "DJI_0002.MOV", "DJI_0003.JPG"])
        #expect(items.map(\.kind) == [.image, .video, .image])
        #expect(items.map(\.isRawImage) == [true, false, false])
        #expect(items.map(\.folderName) == ["100MEDIA", "100MEDIA", "100_0003"])
    }

    @Test
    func `Dates come from the filename first, then the file`() throws {
        let root = try VolumeFixtures.makeRoot("dates")
        defer { try? FileManager.default.removeItem(at: root) }
        try VolumeFixtures.populate(root, ["2026082917051200-CAFE.jpg", "IMG_0001.JPG"])

        let items = try VolumeCaptureSource(root: root).loadItems()

        let named = try #require(items.first { $0.filename == "2026082917051200-CAFE.jpg" })
        var components = try Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: #require(named.date))
        components.calendar = nil
        #expect(components == DateComponents(year: 2026, month: 8, day: 29, hour: 17, minute: 5, second: 12))
        let unnamed = try #require(items.first { $0.filename == "IMG_0001.JPG" })
        #expect(try abs(#require(unnamed.date).timeIntervalSinceNow) < 60) // the file's own creation date
    }

    @Test
    func `A generic walk skips housekeeping folders and stops at the depth cap`() throws {
        let root = try VolumeFixtures.makeRoot("generic")
        defer { try? FileManager.default.removeItem(at: root) }
        try VolumeFixtures.populate(root, [
            "20260830123456_1.jpg",
            "exports/20260830123457_1.png",
            ".Trashes/old.jpg",
            "$RECYCLE.BIN/old.jpg",
            "a/b/c/d/e/f/ok.jpg",
            "a/b/c/d/e/f/g/deep.jpg",
        ])

        let items = try VolumeCaptureSource(root: root).loadItems()

        #expect(Set(items.map(\.filename)) == ["20260830123456_1.jpg", "20260830123457_1.png", "ok.jpg"])
        #expect(items.first { $0.filename == "20260830123456_1.jpg" }?.folderName == nil)
        #expect(items.first { $0.filename == "20260830123457_1.png" }?.folderName == "exports")
    }

    @Test
    func `Same-named files in two camera folders get numbered export names`() throws {
        let root = try VolumeFixtures.makeRoot("dcim")
        defer { try? FileManager.default.removeItem(at: root) }
        try VolumeFixtures.populate(root, ["DCIM/100CANON/IMG_0001.JPG", "DCIM/101CANON/IMG_0001.JPG"])

        let items = try VolumeCaptureSource(root: root).loadItems()

        #expect(items.map(\.exportFilename) == ["IMG_0001.JPG", "IMG_0001-2.JPG"])
        #expect(items.map(\.folderName) == ["100CANON", "101CANON"])
    }

    @Test(arguments: ["2026082917051200-CAFE.jpg", "Game_20260830123505.MKV"])
    func `Download copies the bytes, stamps the date, skips same-size files, and honors cancel`(filename: String) throws {
        let root = try VolumeFixtures.makeRoot("download")
        let destination = try VolumeFixtures.makeRoot("export")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: destination)
        }
        let body = Data((0 ..< 3_000_000).map { UInt8($0 % 251) }) // crosses the 1 MiB chunk size
        try VolumeFixtures.populate(root, [filename], contents: body)
        let source = try VolumeCaptureSource(root: root)
        let item = try #require(try source.loadItems().first)

        var reports: [Int64] = []
        let result = try source.download(item, to: destination, skipExisting: false, cancelToken: nil) { written, _ in reports.append(written) }
        #expect(!result.skippedExisting)
        #expect(result.url.lastPathComponent == filename)
        #expect(try Data(contentsOf: result.url) == body)
        #expect(reports.last == Int64(body.count))
        #expect(reports.count >= 3)
        let modification = try #require(FileManager.default.attributesOfItem(atPath: result.url.path)[.modificationDate] as? Date)
        #expect(try abs(modification.timeIntervalSince(#require(item.date))) < 1)

        let skipped = try source.download(item, to: destination, skipExisting: true, cancelToken: nil, progress: nil)
        #expect(skipped.skippedExisting)

        let token = CancelToken()
        token.cancel()
        try FileManager.default.removeItem(at: result.url)
        #expect(throws: CancellationError.self) {
            try source.download(item, to: destination, skipExisting: false, cancelToken: token, progress: nil)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
    }

    @Test
    func `imageData reads the file and a vanished file is an unreadable-file error`() throws {
        let root = try VolumeFixtures.makeRoot("read")
        defer { try? FileManager.default.removeItem(at: root) }
        let urls = try VolumeFixtures.populate(root, ["shot.png"], contents: Data([0x89, 0x50, 0x4E, 0x47]))
        let source = try VolumeCaptureSource(root: root)
        let item = try #require(try source.loadItems().first)

        #expect(try source.imageData(for: item) == Data([0x89, 0x50, 0x4E, 0x47]))

        try FileManager.default.removeItem(at: urls[0])
        #expect(throws: CaptureSourceError.self) { try source.imageData(for: item) }
    }

    @Test
    func `Foreign items are rejected and a removed root invalidates the source`() throws {
        let root = try VolumeFixtures.makeRoot("foreign")
        let source = try VolumeCaptureSource(root: root)
        let ptpItem = CaptureItem(handle: 1, storageID: 1, filename: "a.jpg", kind: .image, sizeInBytes: 1, date: nil)

        #expect(throws: CaptureSourceError.self) { try source.imageData(for: ptpItem) }
        #expect(source.isValid)

        try FileManager.default.removeItem(at: root)
        #expect(!source.isValid)
        #expect(throws: CaptureSourceError.self) { try source.loadItems() }
    }

    @Test
    func `A folder that does not exist cannot be opened`() {
        let missing = FileManager.default.temporaryDirectory.appendingPathComponent("tethersnap-missing-\(UUID().uuidString)")
        #expect(throws: CaptureSourceError.self) { try VolumeCaptureSource(root: missing) }
    }

    @Test
    func `Image thumbnails are bounded JPEGs and unreadable videos yield nil`() throws {
        let root = try VolumeFixtures.makeRoot("thumbs")
        defer { try? FileManager.default.removeItem(at: root) }
        let png = root.appendingPathComponent("20260830123456_1.png")
        try Self.writePNG(width: 1200, height: 800, to: png)
        try VolumeFixtures.populate(root, ["Game_20260830123500.webm"], contents: Data(repeating: 0x1A, count: 64))
        let source = try VolumeCaptureSource(root: root)
        let items = try source.loadItems()
        let image = try #require(items.first { $0.kind == .image })
        let video = try #require(items.first { $0.kind == .video })

        let payload = try #require(try source.thumbnailPayload(for: image))
        #expect(payload.isComplete)
        #expect(payload.data.prefix(2) == Data([0xFF, 0xD8]))
        let decoded = try #require(CGImageSourceCreateWithData(payload.data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        let bound = VolumeThumbnailer.maxPixelSize
        #expect(decoded.width <= bound && decoded.height <= bound)
        #expect(decoded.width == bound)

        #expect(try source.thumbnailPayload(for: video) == nil)
    }

    @Test(arguments: [CGImagePropertyOrientation.up, .right])
    func `JPEG thumbnails use the oriented original when the EXIF preview has black bars`(orientation: CGImagePropertyOrientation) throws {
        let root = try VolumeFixtures.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("camera.JPG")
        let jpeg = try Self.jpegWithPaddedPreview(orientation)
        try jpeg.write(to: url)

        // Ask for a grid-sized thumbnail without generating one from the original.
        let file = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: VolumeThumbnailer.maxPixelSize,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: false,
        ]
        let preview = try #require(CGImageSourceCreateThumbnailAtIndex(file, 0, options as CFDictionary))
        try #require(preview.width == 160 && preview.height == 120)
        try #require(try Self.darkestPixel(preview) < 20)

        let source = try VolumeCaptureSource(root: root)
        let item = try #require(try source.loadItems().first)
        let payload = try #require(try source.thumbnailPayload(for: item))
        let grid = try #require(CGImageSourceCreateWithData(payload.data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })

        let long = VolumeThumbnailer.maxPixelSize
        let short = long * 2 / 3
        #expect(grid.width == (orientation == .up ? long : short))
        #expect(grid.height == (orientation == .up ? short : long))
        #expect(try Self.darkestPixel(grid) > 230)
        #expect(try Data(contentsOf: url) == jpeg)
    }

    private static func darkestPixel(_ image: CGImage) throws -> UInt8 {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height)
        try pixels.withUnsafeMutableBytes { bytes in
            let context = try #require(CGContext(
                data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return try #require(pixels.min())
    }

    private static func jpegWithPaddedPreview(_ orientation: CGImagePropertyOrientation) throws -> Data {
        func whiteJPEG(width: Int, height: Int, padding: Int) throws -> Data {
            let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: padding, width: width, height: height - padding * 2))
            let image = try #require(context.makeImage())
            return try #require(VolumeThumbnailer.jpegData(image))
        }
        let original = try whiteJPEG(width: 960, height: 640, padding: 0)
        let preview = try whiteJPEG(width: 160, height: 120, padding: 7)
        // Little-endian TIFF inside EXIF. IFD0 gives orientation, IFD1 locates the JPEG.
        var exif = PTPDataWriter()
        exif.append(Data("Exif\0\0II".utf8))
        let fields: [UInt16] = [
            42, 8, 0, // TIFF header
            1, 0x0112, 3, 1, 0, UInt16(orientation.rawValue), 0, 26, 0, // IFD0
            3, 0x0103, 3, 1, 0, 6, 0, // IFD1, JPEG compression
            0x0201, 4, 1, 0, 68, 0, // JPEG offset
            0x0202, 4, 1, 0, UInt16(preview.count), 0, 0, 0, // JPEG length, end of IFD chain
        ]
        for field in fields {
            exif.appendU16(field)
        }
        exif.append(preview)
        var jpeg = Data([0xFF, 0xD8, 0xFF, 0xE1]) // SOI, APP1
        jpeg.append(contentsOf: withUnsafeBytes(of: UInt16(exif.data.count + 2).bigEndian, Array.init))
        return jpeg + exif.data + original.dropFirst(2)
    }

    @Test
    func `A short QuickTime clip gets a native grid frame`() async throws {
        let root = try VolumeFixtures.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        try await VideoDateWriterTests.writeMovie(at: root.appendingPathComponent("short.mov"), fileType: .mov, codec: .jpeg)

        let source = try VolumeCaptureSource(root: root)
        let item = try #require(try source.loadItems().first)
        let payload = try #require(try source.thumbnailPayload(for: item))

        #expect(payload.isComplete)
        #expect(payload.data.starts(with: [0xFF, 0xD8]))
    }

    @Test(.enabled(if: WebMTools.executable("ffmpeg") != nil), arguments: ["WEBM", "MKV"])
    func `A short portrait WebM or MKV gets a bounded JPEG without changing the original`(ext: String) throws {
        let root = try VolumeFixtures.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Test clip.\(ext)")
        try Self.writeMatroskaClip(to: url)
        let original = try Data(contentsOf: url)

        let source = try VolumeCaptureSource(root: root)
        let item = try #require(try source.loadItems().first)
        var thumbnail: ThumbnailPayload?
        let logs = try Self.thumbnailLogs {
            thumbnail = try source.thumbnailPayload(for: item)
        }
        let payload = try #require(thumbnail)
        let image = try #require(CGImageSourceCreateWithData(payload.data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })

        #expect(logs.isEmpty)
        #expect(payload.isComplete)
        #expect(payload.data.starts(with: [0xFF, 0xD8]))
        #expect(image.height == VolumeThumbnailer.maxPixelSize)
        #expect(image.width * 16 == image.height * 9)
        #expect(try Data(contentsOf: url) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == [url.lastPathComponent])
    }

    @Test(.enabled(if: WebMTools.executable("ffmpeg") != nil && WebMTools.executable("ffprobe") != nil))
    func `Photos conversion keeps separate MP4 copies of a WebM and MKV sharing a name`() throws {
        let root = try VolumeFixtures.makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("Output", isDirectory: true)
        try Self.writeMatroskaClip(to: root.appendingPathComponent("Test clip.webm"))
        try Self.writeMatroskaClip(to: root.appendingPathComponent("Test clip.mkv"))
        let items = try VolumeCaptureSource(root: root).loadItems().matching(.video)
        let converter = try MatroskaPhotosExporter()

        try #require(items.count == 2)
        for item in items {
            let target = ExportDestination(item: item, directory: destination)
            let source = try #require(item.fileURL)
            let original = try Data(contentsOf: source)
            let saved = try converter.export(target, skipExisting: true, cancelToken: nil)
            let repeated = try converter.export(target, skipExisting: true, cancelToken: nil)

            #expect(!saved.skippedExisting)
            #expect(repeated.skippedExisting)
            #expect(try Data(contentsOf: saved.url).dropFirst(4).starts(with: "ftyp".utf8))
            #expect(try Data(contentsOf: source) == original)
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).sorted() == ["Test clip-photos-mkv.mp4", "Test clip-photos.mp4"])
    }

    private static func writeMatroskaClip(to url: URL) throws {
        let generator = Process()
        let ffmpeg = try #require(WebMTools.executable("ffmpeg"))
        generator.executableURL = ffmpeg
        generator.arguments = ["-nostdin", "-v", "error", "-f", "lavfi", "-i", "testsrc2=size=360x640", "-frames:v", "1", "-c:v", "libvpx-vp9", url.path]
        try generator.run()
        generator.waitUntilExit()
        try #require(generator.terminationStatus == 0)
    }

    @Test
    func `Recovered and cancelled video thumbnails produce no failure log`() {
        let url = URL(fileURLWithPath: "/missing.webm")
        let fallbackFrame = Data([0xFF, 0xD8])
        let logs = Self.thumbnailLogs {
            let recovered = VolumeThumbnailer.jpegThumbnail(forVideoAt: url) { fallbackFrame }
            let afterTimeout = VolumeThumbnailer.jpegThumbnail(forVideoAt: url, timeout: 0) { fallbackFrame }
            let cancelled = VolumeThumbnailer.jpegThumbnail(forVideoAt: url) { throw CancellationError() }
            #expect(recovered == fallbackFrame)
            #expect(afterTimeout == fallbackFrame)
            #expect(cancelled == nil)
        }
        #expect(logs.isEmpty)
    }

    @Test
    func `A missing tool or expired deadline leaves a placeholder and logs the failure once`() throws {
        let url = URL(fileURLWithPath: "/missing.webm")
        for tool in [nil, URL(fileURLWithPath: "/usr/bin/true")] {
            let logs = Self.thumbnailLogs {
                let jpeg = VolumeThumbnailer.jpegThumbnail(forVideoAt: url) {
                    try VolumeThumbnailer.matroskaThumbnail(at: url, ffmpeg: tool, timeout: .zero)
                }
                #expect(jpeg == nil)
            }
            try #require(logs.count == 1)
            let entry = try #require(logs.first)
            #expect(entry.level == .debug)
            #expect(entry.message.contains("no video thumbnail"))
            #expect(entry.message.contains("timedOut") == (tool != nil))
            #expect(!entry.message.contains(url.lastPathComponent))
            #expect(entry.privateDetail?.contains(url.path) == true)
        }
    }

    private static func thumbnailLogs(_ body: () throws -> Void) rethrows -> [TethersnapLogEntry] {
        let entries = OSAllocatedUnfairLock<[TethersnapLogEntry]>(initialState: [])
        try TethersnapLog.withScopedConfiguration(minimumLevel: .debug, handler: { entry in
            entries.withLock { $0.append(entry) }
        }, body)
        return entries.withLock { $0 }
    }

    private static func writePNG(width: Int, height: Int, to url: URL) throws {
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
    }
}
