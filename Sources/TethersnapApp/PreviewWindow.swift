import AppKit
import SwiftUI
import TethersnapKit

/// A sheet cannot enter a Space of its own. Keep one player in one window
/// while AppKit changes its size, including when the green button is used.
final class PreviewWindow: NSWindow, NSWindowDelegate {
    private let controls = PreviewControls()
    private weak var model: AppModel?
    private var item: CaptureItem?

    init() {
        super.init(contentRect: NSRect(origin: .zero, size: Layout.previewDefaultSize),
                   styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isRestorable = false
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        collectionBehavior = [.fullScreenPrimary]
        delegate = self
        controls.window = self
        center()
    }

    func show(_ item: CaptureItem, model: AppModel) {
        self.model = model
        if self.item != item {
            self.item = item
            title = item.filename
            let host = NSHostingView(rootView: PreviewView(item: item, controls: controls).environment(model))
            host.sizingOptions = [.minSize]
            contentView = host
        }
        makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        // Dismantle the player and cancel pending loads on every dismissal,
        // including source removal while in full screen.
        contentView = nil
        if model?.previewItem == item { model?.previewItem = nil }
        item = nil
        model = nil
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        controls.isFullScreen = true
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        controls.isFullScreen = false
    }

    /// Quick Look and WebKit can both have keyboard focus.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.charactersIgnoringModifiers == "\u{1B}", event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]) {
            if !event.isARepeat { controls.escape() }
            return
        }
        super.sendEvent(event)
    }
}

@MainActor
@Observable
final class PreviewControls {
    weak var window: NSWindow?
    var isFullScreen = false

    func toggleFullScreen() {
        window?.toggleFullScreen(nil)
    }

    func escape() {
        if isFullScreen {
            toggleFullScreen()
        } else {
            window?.performClose(nil)
        }
    }
}
