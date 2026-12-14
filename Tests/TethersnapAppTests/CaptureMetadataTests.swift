import CoreGraphics
import Foundation
import ImageIO
import Testing
import TethersnapKit
import UniformTypeIdentifiers
@testable import TethersnapApp

@Suite("Capture metadata")
struct CaptureMetadataTests {
    @Test
    func `Short exposures use shutter fractions only for reciprocal values`() {
        #expect(CaptureInfoFormat.exposure(1.0 / 125).hasPrefix("1/125"))
        #expect(!CaptureInfoFormat.exposure(0.4).contains("/"))
    }

    @Test
    func `A rotated JPEG reports display dimensions and camera settings without changing the file`() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        try Self.writePhoto(at: url)
        let original = try Data(contentsOf: url)

        let metadata = await CaptureMetadata.read(for: Self.item(at: url))

        #expect(metadata.pixelWidth == 32)
        #expect(metadata.pixelHeight == 48)
        #expect(metadata.camera == "Example Camera")
        #expect(metadata.lens == "Prime 50")
        #expect(metadata.focalLength == 50)
        #expect(metadata.aperture == 4)
        #expect(metadata.exposureTime == 1.0 / 125)
        #expect(metadata.iso == 200)
        #expect(metadata.dateTaken == ISO8601DateFormatter().date(from: "2026-08-30T04:34:56Z"))
        #expect(metadata.duration == nil)
        #expect(try Data(contentsOf: url) == original)
    }

    @Test
    func `USB and remote items leave file metadata empty`() async throws {
        let camera = CaptureItem(handle: 1, storageID: 1, filename: "photo.jpg", kind: .image, sizeInBytes: 42, date: Date())
        let remote = try #require(URL(string: "https://example.invalid/photo.jpg"))
        #expect(await CaptureMetadata.read(for: camera) == CaptureMetadata())
        #expect(await CaptureMetadata.read(for: Self.item(at: remote)) == CaptureMetadata())
    }

    @Test(arguments: [CaptureItem.Kind.image, .video])
    func `Missing and damaged files have no readable metadata`(kind: CaptureItem.Kind) async throws {
        let ext = kind == .image ? "jpg" : "mov"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(ext)")
        let item = Self.item(at: url, kind: kind)
        #expect(await CaptureMetadata.read(for: item) == CaptureMetadata())

        try Data("unreadable".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(await CaptureMetadata.read(for: item) == CaptureMetadata())
    }

    private static func item(at url: URL, kind: CaptureItem.Kind = .image) -> CaptureItem {
        CaptureItem(origin: .file(url), filename: url.lastPathComponent, kind: kind, sizeInBytes: 42, date: nil)
    }

    private static func writePhoto(at url: URL) throws {
        let context = try #require(CGContext(
            data: nil, width: 48, height: 32, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: CGImagePropertyOrientation.right.rawValue,
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Example",
                kCGImagePropertyTIFFModel: "Example Camera",
            ],
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifLensModel: "Prime 50",
                kCGImagePropertyExifFocalLength: 50,
                kCGImagePropertyExifFNumber: 4,
                kCGImagePropertyExifExposureTime: 1.0 / 125,
                kCGImagePropertyExifISOSpeedRatings: [200],
                kCGImagePropertyExifDateTimeOriginal: "2026:08:30 12:34:56",
                kCGImagePropertyExifOffsetTimeOriginal: "+08:00",
            ] as [CFString: Any],
        ]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
    }
}
