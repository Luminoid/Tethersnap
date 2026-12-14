import AppKit
import SwiftUI
import TethersnapKit

/// One grid cell: thumbnail, date line, kind and size; click selects,
/// double-click previews, drag exports.
struct CaptureCell: View {
    @Environment(AppModel.self) private var model
    let item: CaptureItem
    let isSelected: Bool
    let onExport: () -> Void
    @State private var thumbnail: NSImage?
    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: Layout.spacingSmall) {
            CaptureThumbnail(thumbnail: thumbnail, isVideo: item.kind == .video, contentMode: model.fillThumbnails ? .fill : .fit)
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: Layout.cornerRadius)
                            .strokeBorder(Color.accentColor, lineWidth: Layout.selectionLineWidth)
                    } else if isHovering {
                        RoundedRectangle(cornerRadius: Layout.cornerRadius)
                            .strokeBorder(.tertiary, lineWidth: Layout.hoverLineWidth)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: Layout.iconSmall))
                            .foregroundStyle(Layout.overlayGlyphColor, Color.accentColor)
                            .padding(Layout.spacingXS)
                            .accessibilityHidden(true)
                    }
                }
            VStack(alignment: .leading, spacing: Layout.spacingXXS) {
                Text(item.date.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? item.filename)
                    .font(.caption)
                    .lineLimit(1)
                Text("\(L10n.kindName(item)) · \(CaptureFormat.size(item.sizeInBytes))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .contentShape(Rectangle())
        .background {
            GeometryReader { geo in
                Color.clear.preference(key: CellFramesKey.self, value: [item.id: geo.frame(in: .named(GridSpace.name))])
            }
        }
        .onHover { isHovering = $0 }
        .gesture(TapGesture(count: 2).onEnded {
            model.preview(item)
        })
        .simultaneousGesture(TapGesture().onEnded {
            model.select(item, modifiers: NSEvent.modifierFlags)
        })
        .draggable(model.makeDragPayload(for: item))
        .contextMenu {
            Button(L10n.preview, systemImage: "eye") { model.preview(item) }
            Button(L10n.getInfo, systemImage: "info.circle") { model.showInfo(for: item) }
            Divider()
            Button(L10n.menuExport, systemImage: "square.and.arrow.down") { onExport() }
            if item.isLocalWebM {
                Button(L10n.exportWebMForPhotos) { model.chooseExportFolder(for: [item], forPhotos: true) }
                    .disabled(model.phase != .ready || model.isExporting || model.isPickingFolder)
            }
            if let url = item.fileURL {
                Divider()
                Button(L10n.showItemInFinder, systemImage: "folder") { model.revealInFinder(url) }
            }
        }
        .task(id: CaptureRequestID(id: item.id, generation: model.thumbnailGeneration)) {
            thumbnail = nil
            let image = await model.thumbnail(for: item)
            guard !Task.isCancelled else { return }
            thumbnail = image
        }
        .help(item.filename)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(L10n.kindName(item)), \(item.filename)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityAction(named: Text(L10n.preview)) { model.preview(item) }
        .accessibilityAction(named: Text(L10n.getInfo)) { model.showInfo(for: item) }
        .accessibilityAction(named: Text(L10n.menuExport)) { onExport() }
    }
}

/// The frame sets the row height. Loading a portrait image must not resize the grid.
struct CaptureThumbnail: View {
    let thumbnail: NSImage?
    let isVideo: Bool
    let contentMode: ContentMode

    var body: some View {
        Color.clear
            .aspectRatio(Layout.thumbnailAspectRatio, contentMode: .fit)
            .overlay {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: contentMode)
                } else {
                    Image(systemName: isVideo ? "film" : "photo")
                        .font(.system(size: Layout.iconPlaceholder))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Layout.cornerRadius))
            .overlay {
                if isVideo, thumbnail != nil {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: Layout.iconMedium))
                        .foregroundStyle(Layout.overlayGlyphColor.opacity(Layout.badgeOpacity))
                        .shadow(radius: Layout.badgeShadowRadius)
                        .accessibilityHidden(true)
                }
            }
    }
}
