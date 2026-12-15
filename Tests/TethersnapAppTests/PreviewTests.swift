import AppKit
import Testing
import TethersnapKit
@testable import TethersnapApp

@MainActor
@Suite("Photo and video previews")
struct PreviewTests {
    @Test(arguments: ["photo.jpg", "photo.CR3", "clip.mp4", "clip.mov", "clip.WebM", "clip.MKV"])
    func `Local media opens in the shared preview with its own playback path`(name: String) throws {
        let url = URL(fileURLWithPath: "/captures").appendingPathComponent(name)
        let kind = try #require(CaptureItem.kind(forFilename: name))
        let item = CaptureItem(origin: .file(url), filename: name, kind: kind, sizeInBytes: 1, date: nil)
        let model = AppModel()

        model.preview(item)

        #expect(model.previewItem == item)
        switch name {
        case "clip.WebM": #expect(PreviewSource(item) == .webM(url))
        case "clip.MKV": #expect(PreviewSource(item) == .mkv(url))
        default: #expect(PreviewSource(item) == .quickLook(url))
        }
        let revision = model.previewRevision
        model.preview(item)
        #expect(model.previewRevision != revision)
    }

    @Test
    func `USB photos load from the source and videos still require export`() {
        let photo = CaptureItem(handle: 1, storageID: 1, filename: "shot.jpg", kind: .image, sizeInBytes: 1, date: nil)
        #expect(PreviewSource(photo) == .usbPhoto)
        for name in ["capture.mp4", "capture.webm", "capture.mkv"] {
            let clip = CaptureItem(handle: 2, storageID: 1, filename: name, kind: .video, sizeInBytes: 1, date: nil)
            #expect(PreviewSource(clip) == .exportRequired)
        }
    }

    @Test
    func `Escape exits full screen before closing the preview`() {
        _ = NSApplication.shared
        let window = RecordingWindow()
        let controls = PreviewControls()
        controls.window = window

        controls.toggleFullScreen()
        #expect(window.toggles == 1)
        controls.isFullScreen = true
        controls.escape()
        #expect(window.toggles == 2)
        #expect(!window.didClose)

        controls.isFullScreen = false
        controls.escape()
        #expect(window.didClose)
    }

    private final class RecordingWindow: NSWindow {
        var toggles = 0
        var didClose = false

        override func toggleFullScreen(_ sender: Any?) {
            toggles += 1
        }

        override func performClose(_ sender: Any?) {
            didClose = true
        }
    }
}
