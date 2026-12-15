import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import UniformTypeIdentifiers

/// Grid thumbnails for file-backed captures, as JPEG bytes so the app's
/// decode path is the same as for device thumbnails. Synchronous: the video
/// leg blocks on a semaphore, so call it from the service's own executor
/// queue, never from the main thread or the cooperative pool.
enum VolumeThumbnailer {
    /// Matches the app's grid request so a file thumbnail is decoded once at
    /// the size the cell draws, never upscaled from a smaller JPEG.
    static let maxPixelSize = 480
    static let videoTimeout: TimeInterval = 10
    /// Where a frame is taken from: the first frame of a console clip is
    /// often black, and the generator's default tolerance picks the nearest
    /// keyframe anyway.
    private static let videoFrameTime = CMTime(seconds: 1, preferredTimescale: 600)

    /// A camera may pad a 3:2 JPEG's embedded preview with black bars to fit
    /// 4:3. Downsample the original JPEG and keep embedded previews for RAW
    /// and other formats where decoding the original can be expensive.
    static func jpegThumbnail(forImageAt url: URL) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let isJPEG = CGImageSourceGetType(source) as String? == UTType.jpeg.identifier
        let creationPolicy = isJPEG ? kCGImageSourceCreateThumbnailFromImageAlways : kCGImageSourceCreateThumbnailFromImageIfAbsent
        let options: [CFString: Any] = [
            creationPolicy: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            TethersnapLog.debug(.volume, "no image thumbnail", private: url.path)
            return nil
        }
        return jpegData(image)
    }

    private enum VideoThumbnailError: Error {
        case matroskaFallbackFailed(Error, native: Error?)
    }

    /// Only the caller knows whether the fallback recovered a missing frame.
    /// Keep diagnostics here so a late AVFoundation callback cannot log after a timeout.
    static func jpegThumbnail(forVideoAt url: URL, timeout: TimeInterval = videoTimeout, fallback: () throws -> Data? = { nil }) -> Data? {
        guard !Task.isCancelled else { return nil }
        let result = Mutex<(jpeg: Data?, error: Error?)>((nil, nil))
        let done = DispatchSemaphore(value: 0)
        let task = Task.detached(priority: .utility) {
            defer { done.signal() }
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
            do {
                let (image, _) = try await generator.image(at: videoFrameTime)
                let jpeg = jpegData(image)
                result.withLock { $0.jpeg = jpeg }
            } catch {
                result.withLock { $0.error = error }
            }
        }
        let timedOut = done.wait(timeout: .now() + timeout) == .timedOut
        if timedOut { task.cancel() }
        guard !Task.isCancelled else { return nil }
        let native = result.withLock { $0 }
        if !timedOut, let jpeg = native.jpeg { return jpeg }

        var failure = timedOut ? nil : native.error
        do {
            if let jpeg = try fallback() { return jpeg }
        } catch is CancellationError {
            return nil
        } catch {
            failure = VideoThumbnailError.matroskaFallbackFailed(error, native: failure)
        }
        guard !Task.isCancelled else { return nil }
        TethersnapLog.log(timedOut ? .warning : .debug, .volume, timedOut ? "video thumbnail timed out" : "no video thumbnail", private: url.path, error: failure)
        return nil
    }

    /// Read just the first frame so even sub-second clips have a thumbnail.
    /// No temporary files, conversion, or ffprobe installation needed.
    static func matroskaThumbnail(at url: URL, ffmpeg: URL? = WebMTools.executable("ffmpeg"), timeout: Duration = .seconds(3)) throws -> Data? {
        guard let ffmpeg else { return nil }
        let scale = "scale='min(iw,\(maxPixelSize))':'min(ih,\(maxPixelSize))':force_original_aspect_ratio=decrease"
        let arguments = ["-nostdin", "-v", "error"] + WebMTools.inputOptions
            + ["-i", url.path, "-map", "0:V:0", "-frames:v", "1", "-vf", scale, "-c:v", "mjpeg", "-q:v", "4", "-f", "image2pipe", "pipe:1"]
        let jpeg = try WebMTools.run(ffmpeg, arguments: arguments, job: .thumbnail(deadline: .now + timeout))
        return jpeg.isEmpty ? nil : jpeg
    }

    /// Encode through an opaque redraw: ImageIO thumbnails are premultiplied
    /// RGBA even from opaque sources, and the JPEG encoder warns
    /// (`AlphaPremulLast`) and wastes a channel unless the alpha is dropped first.
    static func jpegData(_ image: CGImage, quality: CGFloat = 0.8) -> Data? {
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              ) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let opaque = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, opaque, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
