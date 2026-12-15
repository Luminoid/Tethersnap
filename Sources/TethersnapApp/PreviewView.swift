import AppKit
import Quartz
import SwiftUI
import TethersnapKit

enum PreviewSource: Equatable {
    case quickLook(URL)
    case webM(URL)
    case mkv(URL)
    case usbPhoto
    case exportRequired

    init(_ item: CaptureItem) {
        if let url = item.fileURL {
            if item.isLocalWebM {
                self = .webM(url)
            } else if item.isLocalMKV {
                self = .mkv(url)
            } else {
                self = .quickLook(url)
            }
        } else {
            self = item.kind == .image ? .usbPhoto : .exportRequired
        }
    }
}

struct PreviewView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    let item: CaptureItem
    let controls: PreviewControls

    private enum LoadState {
        case loading
        case image(NSImage)
        case failed(String)
    }

    @State private var state: LoadState = .loading
    @State private var attempt = 0
    @State private var webMFailed = false

    private var source: PreviewSource { PreviewSource(item) }

    var body: some View {
        VStack(spacing: Layout.spacingMedium) {
            media
                .frame(minWidth: Layout.previewMinWidth, maxWidth: .infinity, minHeight: Layout.previewMinHeight, maxHeight: .infinity)
                .clipShape(.rect(cornerRadius: controls.isFullScreen ? 0 : Layout.cornerRadius))
            if !controls.isFullScreen {
                footer
            }
        }
        .padding(controls.isFullScreen ? 0 : Layout.spacingLarge)
        .background {
            if controls.isFullScreen { Layout.previewBackdrop.ignoresSafeArea() }
        }
        .overlay(alignment: .topTrailing) {
            if controls.isFullScreen {
                Button(action: controls.toggleFullScreen) {
                    Label(L10n.exitFullScreen, systemImage: "arrow.down.right.and.arrow.up.left")
                        .labelStyle(.iconOnly)
                        .font(.system(size: Layout.iconSmall))
                        .frame(width: Layout.previewControlSize, height: Layout.previewControlSize)
                        .background(.regularMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .help(L10n.exitFullScreen)
                .padding(Layout.spacingLarge)
            }
        }
        .environment(\.colorScheme, controls.isFullScreen ? .dark : colorScheme)
        .task(id: attempt) { await load() }
    }

    private var footer: some View {
        HStack(spacing: Layout.spacingMedium) {
            Image(systemName: item.kind == .image ? "photo" : "film")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(item.filename)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(item.filename)
            Spacer()
            if source != .exportRequired {
                Button(L10n.enterFullScreen, systemImage: "arrow.up.left.and.arrow.down.right", action: controls.toggleFullScreen)
                    .labelStyle(.titleAndIcon)
            }
            Button(L10n.close) { controls.window?.performClose(nil) }
        }
    }

    @ViewBuilder
    private var media: some View {
        switch source {
        case let .quickLook(url):
            QuickLookPreview(url: url)
                .accessibilityLabel(item.filename)
        case let .mkv(url):
            MKVPlayerView(url: url)
        case let .webM(url):
            if webMFailed {
                previewError(L10n.previewWebMFailed)
            } else {
                WebMPlayer(url: url) { webMFailed = true }
                    .accessibilityLabel(item.filename)
            }
        case .exportRequired:
            VStack(spacing: Layout.spacingSmall) {
                Image(systemName: "film")
                    .font(.system(size: Layout.iconLarge))
                    .accessibilityHidden(true)
                Text(L10n.previewVideoHint)
            }
            .foregroundStyle(.secondary)
        case .usbPhoto:
            switch state {
            case .loading:
                ProgressView()
            case let .image(image):
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .accessibilityLabel(item.filename)
            case let .failed(message):
                previewError(message) {
                    Button(L10n.retry) { attempt += 1 }
                }
            }
        }
    }

    private func previewError(_ message: String, @ViewBuilder action: () -> some View = { EmptyView() }) -> some View {
        VStack(spacing: Layout.spacingSmall) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: Layout.iconLarge))
                .foregroundStyle(Layout.warningColor)
                .accessibilityHidden(true)
            Text(message)
                .foregroundStyle(.secondary)
                .frame(maxWidth: Layout.textColumnWidth)
            action()
        }
    }

    private func load() async {
        guard source == .usbPhoto else { return }
        state = .loading
        do {
            let image = try await model.fullImage(for: item)
            try Task.checkCancellation()
            state = .image(image)
        } catch is CancellationError {
            // The window closed or its item changed.
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}

/// Embed the native photo and movie preview so the same full-screen controls
/// are available for every format. Each item gets its own hosting view.
private struct QuickLookPreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> NSView {
        guard let view = QLPreviewView(frame: .zero, style: .normal) else {
            return NSTextField(wrappingLabelWithString: L10n.previewUnavailable)
        }
        view.shouldCloseWithWindow = false
        view.autostarts = true
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    static func dismantleNSView(_ view: NSView, coordinator: ()) {
        (view as? QLPreviewView)?.close()
    }
}
