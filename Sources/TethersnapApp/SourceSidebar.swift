import SwiftUI
import TethersnapKit

/// Devices, drives, and opened folders; selecting a row opens it.
struct SourceSidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        return List(selection: $model.activeSourceID) {
            if !model.deviceSources.isEmpty {
                Section(L10n.sidebarDevices) {
                    ForEach(model.deviceSources) { row($0) }
                }
            }
            if !model.volumeSources.isEmpty {
                Section(L10n.sidebarDrives) {
                    ForEach(model.volumeSources) { row($0) }
                }
            }
            if !model.folderSources.isEmpty {
                Section(L10n.sidebarFolders) {
                    ForEach(model.folderSources) { descriptor in
                        row(descriptor)
                            .contextMenu {
                                Button(L10n.sidebarRemoveFolder) { model.removeFolder(descriptor) }
                            }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .overlay {
            if model.sources.isEmpty {
                Text(L10n.sidebarEmpty)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(Layout.spacingLarge)
            }
        }
        .safeAreaInset(edge: .bottom) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: Layout.spacingSmall) { folderActions }
                VStack(spacing: 0) { folderActions }
            }
            .buttonStyle(.borderless)
            .controlSize(.large)
            .labelStyle(SidebarActionLabelStyle())
            .padding(Layout.spacingSmall)
        }
    }

    @ViewBuilder
    private var folderActions: some View {
        Button(L10n.menuOpenFolder, systemImage: "folder.badge.plus") {
            model.openFolderCommand()
        }
        .help(L10n.menuOpenFolder)
        .disabled(model.isExporting || model.isPickingFolder)

        Button(L10n.sidebarFixDates, systemImage: "calendar.badge.clock") {
            model.chooseDateFixFolder()
        }
        .help(L10n.helpFixDates)
        .disabled(model.isFixingDates || model.isPickingFolder)
    }

    private func row(_ descriptor: CaptureSourceDescriptor) -> some View {
        Label(descriptor.name, systemImage: descriptor.kind.symbolName)
            .lineLimit(1)
            .help(descriptor.detail ?? descriptor.name)
    }
}

private struct SidebarActionLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: Layout.spacingSmall) {
            configuration.icon.frame(width: Layout.iconMedium)
            configuration.title
        }
        .font(.title3)
        .padding(.horizontal, Layout.spacingSmall)
        .frame(maxWidth: .infinity, minHeight: Layout.sidebarActionMinHeight, alignment: .leading)
        .contentShape(.rect)
    }
}

// MARK: - Symbols

extension CaptureSourceDescriptor.Kind {
    var symbolName: String {
        switch self {
        case .console: "gamecontroller"
        case .camera: "camera"
        case .ptpDevice: "iphone"
        case .volume: "externaldrive"
        case .folder: "folder"
        }
    }
}

extension AppModel.ViewMode {
    var symbolName: String {
        switch self {
        case .all: "square.grid.2x2"
        case .byFolder: "folder"
        }
    }
}
