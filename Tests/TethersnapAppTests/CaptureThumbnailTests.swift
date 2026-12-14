import AppKit
import SwiftUI
import Testing
@testable import TethersnapApp

@MainActor
@Suite("Grid preview")
struct CaptureThumbnailTests {
    @Test(arguments: [false, true], [ContentMode.fit, .fill])
    func `Loading a thumbnail preserves the placeholder size at every aspect ratio`(isVideo: Bool, mode: ContentMode) throws {
        func renderedSize(_ image: NSImage?) throws -> CGSize {
            let view = CaptureThumbnail(thumbnail: image, isVideo: isVideo, contentMode: mode).frame(width: 320)
            return try #require(ImageRenderer(content: view).nsImage).size
        }

        let placeholder = try renderedSize(nil)
        #expect(placeholder == CGSize(width: 320, height: 180))
        for (width, height) in [(160, 90), (90, 160), (100, 100), (160, 10), (10, 160)] {
            let image = NSImage(size: CGSize(width: width, height: height), flipped: false) { _ in true }
            #expect(try renderedSize(image) == placeholder)
        }
    }

    @Test(arguments: [false, true])
    func `Fit leaves transparent margins and Fill centers the crop without spilling outside the cell`(isVideo: Bool) throws {
        // Only the middle half of this portrait is opaque. It covers the
        // whole frame in a centered fill, and would overflow without clipping.
        let portrait = NSImage(size: CGSize(width: 90, height: 160), flipped: false) { bounds in
            NSColor.labelColor.withAlphaComponent(1).setFill()
            NSBezierPath.fill(bounds.insetBy(dx: 0, dy: bounds.height / 4))
            return true
        }
        func render(_ image: NSImage?, _ mode: ContentMode) throws -> NSBitmapImageRep {
            let view = CaptureThumbnail(thumbnail: image, isVideo: isVideo, contentMode: mode)
                .frame(width: 320)
                .frame(width: 360, height: 220)
            return try NSBitmapImageRep(cgImage: #require(ImageRenderer(content: view).cgImage))
        }

        let placeholder = try render(nil, .fit)
        let fit = try render(portrait, .fit)
        let fill = try render(portrait, .fill)

        #expect(placeholder.colorAt(x: 44, y: 110)?.alphaComponent == 0)
        #expect(fit.colorAt(x: 44, y: 110)?.alphaComponent == 0)
        #expect(fit.colorAt(x: 150, y: 110)?.alphaComponent == 1)
        #expect(fill.colorAt(x: 44, y: 110)?.alphaComponent == 1)
        #expect(fill.colorAt(x: 180, y: 35)?.alphaComponent == 1)
        #expect(fill.colorAt(x: 180, y: 185)?.alphaComponent == 1)
        #expect(fill.colorAt(x: 180, y: 5)?.alphaComponent == 0)
        #expect(fill.colorAt(x: 180, y: 215)?.alphaComponent == 0)
    }
}
