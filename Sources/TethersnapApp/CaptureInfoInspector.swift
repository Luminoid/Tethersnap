import SwiftUI
import TethersnapKit

/// The inspector follows the visible selection. File metadata is read only
/// for a single selection while the inspector is on screen.
struct CaptureInfoInspector: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: Layout.spacingMedium) {
            HStack {
                Text(L10n.info)
                    .font(.headline)
                Spacer()
                Button(L10n.hideInfo, systemImage: "xmark.circle.fill") {
                    model.isInfoPresented = false
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(L10n.hideInfo)
            }
            .padding(.horizontal, Layout.spacingLarge)
            .padding(.top, Layout.spacingLarge)
            Divider()
            if model.selectedItems.isEmpty {
                Text(L10n.infoEmpty)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .padding(Layout.spacingLarge)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: Layout.spacingMedium) {
                        if model.selectedItems.count == 1, let item = model.selectedItems.first {
                            CaptureDetails(item: item)
                                .id(CaptureRequestID(id: item.id, generation: model.thumbnailGeneration))
                        } else {
                            selectionSummary
                        }
                        if let source = model.activeSource {
                            LabeledContent(L10n.infoSource, value: source.name)
                        }
                        if model.selectedItems.count == 1, let url = model.selectedItems.first?.fileURL {
                            Button(L10n.showItemInFinder, systemImage: "folder") {
                                model.revealInFinder(url)
                            }
                            .buttonStyle(.link)
                            .help(url.path)
                        }
                    }
                    .labeledContentStyle(InfoRowStyle())
                    .textSelection(.enabled)
                    .padding(.horizontal, Layout.spacingLarge)
                    .padding(.bottom, Layout.spacingLarge)
                }
            }
        }
    }

    private var selectionSummary: some View {
        let items = model.selectedItems
        let photos = items.count { $0.kind == .image }
        return Group {
            Label(L10n.capturesCount(items.count), systemImage: "square.stack")
                .font(.headline)
            LabeledContent(L10n.filterPhotos, value: photos.formatted())
            LabeledContent(L10n.filterVideos, value: (items.count - photos).formatted())
            LabeledContent(L10n.infoSize, value: CaptureInfoFormat.size(of: items))
        }
    }
}

/// Short values line up on the right. Long values wrap below their labels
/// instead of squeezing both columns in a narrow inspector.
private struct InfoRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        let label = configuration.label.foregroundStyle(.secondary)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Layout.spacingMedium) {
                label
                Spacer(minLength: Layout.spacingXS)
                configuration.content
            }
            VStack(alignment: .leading, spacing: Layout.spacingXS) {
                label
                configuration.content.fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

private struct CaptureDetails: View {
    let item: CaptureItem
    @State private var metadata = CaptureMetadata()

    var body: some View {
        VStack(alignment: .leading, spacing: Layout.spacingXS) {
            Text(item.filename)
                .font(.headline)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(item.filename)
            let format = (item.filename as NSString).pathExtension.uppercased()
            Text([L10n.kindName(item), format].filter { !$0.isEmpty }.joined(separator: " · "))
                .foregroundStyle(.secondary)
        }
        .task {
            let result = await CaptureMetadata.read(for: item)
            guard !Task.isCancelled else { return }
            metadata = result
        }

        LabeledContent(L10n.infoSize, value: CaptureInfoFormat.size(of: [item]))
        if let width = metadata.pixelWidth ?? item.pixelWidth, let height = metadata.pixelHeight ?? item.pixelHeight {
            LabeledContent(L10n.infoDimensions, value: "\(width) × \(height)")
        }
        if let seconds = metadata.duration {
            LabeledContent(L10n.infoDuration, value: Duration.seconds(seconds).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond)))
        }
        if let date = metadata.dateTaken ?? item.date {
            LabeledContent(metadata.dateTaken == nil ? L10n.infoDate : L10n.infoCaptured, value: date.formatted(date: .abbreviated, time: .standard))
        }
        if metadata.camera != nil || metadata.lens != nil { Divider() }
        if let camera = metadata.camera { LabeledContent(L10n.infoCamera, value: camera) }
        if let lens = metadata.lens { LabeledContent(L10n.infoLens, value: lens) }
        if let focalLength = metadata.focalLength {
            let length = Measurement(value: focalLength, unit: UnitLength.millimeters)
            LabeledContent(L10n.infoFocalLength, value: length.formatted(.measurement(width: .abbreviated, usage: .asProvided)))
        }
        if let aperture = metadata.aperture {
            LabeledContent(L10n.infoAperture, value: "ƒ/\(aperture.formatted(.number.precision(.fractionLength(0 ... 2))))")
        }
        if let exposure = metadata.exposureTime {
            LabeledContent(L10n.infoExposure, value: CaptureInfoFormat.exposure(exposure))
        }
        if let iso = metadata.iso { LabeledContent(L10n.infoSensitivity, value: String(iso)) }
        Divider()
        if let folder = item.folderName {
            LabeledContent(L10n.infoFolder, value: folder)
        }
    }
}

enum CaptureInfoFormat {
    static func size(of items: [CaptureItem]) -> String {
        var total: Int64 = 0
        for item in items {
            let bytes = item.sizeInBytes
            if item.handle != nil, bytes == 0 || bytes == Int64(UInt32.max) { return L10n.infoUnknown }
            guard bytes >= 0, bytes <= Int64.max - total else { return L10n.infoUnknown }
            total += bytes
        }
        return CaptureFormat.size(total)
    }

    static func exposure(_ seconds: Double) -> String {
        let reciprocal = 1 / seconds
        if seconds > 0, seconds <= 0.5, abs(reciprocal - reciprocal.rounded()) < 0.01 {
            return "1/\(reciprocal.rounded().formatted(.number.grouping(.never))) s"
        }
        return Measurement(value: seconds, unit: UnitDuration.seconds).formatted(.measurement(width: .abbreviated, usage: .asProvided))
    }
}
