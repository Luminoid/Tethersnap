import AVFoundation
import Foundation
import ImageIO
import TethersnapKit

/// Read only the selected file's properties. USB items use the listing and
/// never trigger a transfer just to open the inspector.
struct CaptureMetadata: Sendable, Equatable {
    var pixelWidth: Int?
    var pixelHeight: Int?
    var camera: String?
    var lens: String?
    var focalLength: Double?
    var aperture: Double?
    var exposureTime: Double?
    var iso: Int?
    var duration: Double?
    var dateTaken: Date?

    @concurrent
    static func read(for item: CaptureItem) async -> Self {
        guard !Task.isCancelled, let url = item.fileURL, url.isFileURL,
              url.host?.isEmpty != false || url.host == "localhost",
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { return Self() }
        let result = switch item.kind {
        case .image: image(at: url)
        case .video: await video(at: url)
        }
        return Task.isCancelled ? Self() : result
    }

    private static func image(at url: URL) -> Self {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [CFString: Any],
              !Task.isCancelled else { return Self() }

        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any]
        let width = properties[kCGImagePropertyPixelWidth] as? Int
        let height = properties[kCGImagePropertyPixelHeight] as? Int
        // EXIF orientations 5 through 8 rotate the image a quarter turn.
        let rotated = (5 ... 8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
        let make = text(tiff?[kCGImagePropertyTIFFMake])
        let model = text(tiff?[kCGImagePropertyTIFFModel])
        let sensitivity = (exif?[kCGImagePropertyExifISOSpeedRatings] as? [Int])?.first
        var result = Self()
        result.pixelWidth = rotated ? height : width
        result.pixelHeight = rotated ? width : height
        if let make, let model, !model.localizedCaseInsensitiveContains(make) {
            result.camera = "\(make) \(model)"
        } else {
            result.camera = model ?? make
        }
        result.lens = text(exif?[kCGImagePropertyExifLensModel])
        result.focalLength = positive(exif?[kCGImagePropertyExifFocalLength])
        result.aperture = positive(exif?[kCGImagePropertyExifFNumber])
        result.exposureTime = positive(exif?[kCGImagePropertyExifExposureTime])
        if let sensitivity, sensitivity > 0 { result.iso = sensitivity }
        result.dateTaken = ImageDateWriter.embeddedDate(in: source)
        return result
    }

    private static func video(at url: URL) async -> Self {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first, !Task.isCancelled else { return Self() }
        var result = Self()
        if let (size, transform) = try? await track.load(.naturalSize, .preferredTransform) {
            let bounds = CGRect(origin: .zero, size: size).applying(transform)
            if let width = Int(exactly: bounds.width.rounded()), let height = Int(exactly: bounds.height.rounded()), width > 0, height > 0 {
                result.pixelWidth = width
                result.pixelHeight = height
            }
        }
        guard !Task.isCancelled else { return Self() }
        if let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0 {
            result.duration = duration
        }
        guard !Task.isCancelled else { return Self() }
        result.dateTaken = try? await VideoDateWriter.embeddedDate(in: asset)
        return result
    }

    private static func text(_ value: Any?) -> String? {
        guard let trimmed = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    private static func positive(_ value: Any?) -> Double? {
        guard let number = (value as? NSNumber)?.doubleValue, number.isFinite, number > 0 else { return nil }
        return number
    }
}
