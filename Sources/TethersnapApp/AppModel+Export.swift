import AppKit
import Foundation
import TethersnapKit

// MARK: - Export

extension AppModel {
    func makeDragPayload(for item: CaptureItem) -> DraggedCapture {
        let dragged = selection.contains(item.id) && selectedItems.count > 1
            ? selectedItems
            : [item]
        let request = SourceService.ExportRequest(items: dragged, generation: openGeneration, groupedByFolder: dragged.count > 1 && viewMode == .byFolder)
        return DraggedCapture(request: request, service: service)
    }

    /// ⌘⇧E / File-menu / toolbar primary action: straight to the remembered
    /// folder when it still exists, otherwise the folder panel (the shortcut
    /// must not be dead on first run, nor fail after the drive was ejected).
    func exportCommand() {
        let targets = exportTargets
        guard phase == .ready, !isExporting, !isPickingFolder, !targets.isEmpty else { return }
        let request = SourceService.ExportRequest(items: targets, generation: openGeneration, groupedByFolder: viewMode == .byFolder)
        runUIAction { model in
            if let folder = model.rememberedExportFolder {
                let exists = await SourceService.existingDirectories(among: [folder]).contains(folder.path)
                guard model.canExport(request) else { return }
                if exists {
                    model.beginExport(request, to: folder)
                    return
                }
                TethersnapLog.notice(.app, "the remembered export folder is gone; asking for one")
                model.clearRememberedFolder()
            }
            await model.pickExportFolder(for: request)
        }
    }

    /// Explicit folder and format actions always ask for a destination.
    func chooseExportFolder(for targets: [CaptureItem], forPhotos: Bool = false) {
        let targets = forPhotos ? targets.filter(\.isLocalWebM) : targets
        guard phase == .ready, !isExporting, !isPickingFolder, !targets.isEmpty else { return }
        let request = SourceService.ExportRequest(items: targets, generation: openGeneration, groupedByFolder: viewMode == .byFolder)
        runUIAction { await $0.pickExportFolder(for: request, forPhotos: forPhotos) }
    }

    private func canExport(_ request: SourceService.ExportRequest) -> Bool {
        !Task.isCancelled && phase == .ready && !isExporting && request.generation == openGeneration
    }

    private func pickExportFolder(for request: SourceService.ExportRequest, forPhotos: Bool = false) async {
        guard canExport(request) else { return }
        let initial = rememberedExportFolder ?? TethersnapDefaults.exportFolder
        let message = request.groupedByFolder ? L10n.exportPanelMessageByFolder : L10n.exportPanelMessage
        guard let url = await pickFolder(
            initial: initial, message: message, prompt: L10n.exportPanelPrompt, canCreateDirectories: true
        ) else { return }
        beginExport(request, to: url, forPhotos: forPhotos)
    }

    private func beginExport(_ request: SourceService.ExportRequest, to directory: URL, forPhotos: Bool = false) {
        guard canExport(request) else { return }
        exportTask = Task { [weak self] in
            await self?.export(request, to: directory, forPhotos: forPhotos)
        }
    }

    func export(_ request: SourceService.ExportRequest, to directory: URL, forPhotos: Bool) async {
        guard canExport(request) else { return }
        let itemsToExport = request.items
        let groupedByFolder = request.groupedByFolder
        TethersnapLog.notice(.app, "exporting \(itemsToExport.count) items\(groupedByFolder ? " into one subfolder per source folder" : "")", private: directory.path)
        exportProgress = ExportProgress(completed: 0, total: itemsToExport.count, currentFraction: 0)
        exportSummary = nil
        let token = CancelToken()
        exportCancelToken = token
        // Unsandboxed app: the folder is a plain path, so there is no
        // security-scoped access to start (it would be a no-op).
        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Exporting captures"
        )
        // Chunk callbacks arrive far faster than a progress bar needs; the
        // latest-wins stream coalesces them into one stored consumer task
        // instead of one MainActor task per 512 KB chunk.
        let (progressStream, progressContinuation) = AsyncStream.makeStream(
            of: (Int, Double).self, bufferingPolicy: .bufferingNewest(1)
        )
        exportProgressTask = Task { [weak self] in
            for await (completed, fraction) in progressStream {
                self?.exportProgress?.completed = completed
                self?.exportProgress?.currentFraction = fraction
            }
        }
        defer {
            ProcessInfo.processInfo.endActivity(activity)
            progressContinuation.finish()
            exportProgressTask = nil
            exportProgress = nil
            exportCancelToken = nil
            // Cells refused a thumbnail during the export re-request now.
            thumbnailGeneration += 1
        }

        let usbSource = activeSource.flatMap { $0.kind.isUSB ? $0 : nil }
        do {
            let outcome = try await service.download(request, to: directory, forPhotos: forPhotos, cancelToken: token) { completed, fraction in
                progressContinuation.yield((completed, fraction))
            }
            guard request.generation == openGeneration else { return }
            TethersnapLog.notice(
                .app,
                "export \(outcome.cancelled ? "cancelled" : "finished"): \(outcome.saved) saved, \(outcome.skipped) skipped of \(itemsToExport.count)"
            )
            if outcome.cancelled {
                let summary = ExportSummary(
                    message: L10n.exportCancelled(outcome.saved),
                    folder: outcome.saved > 0 ? directory : nil
                )
                // A cancel mid-file abandons the PTP data phase; reopen for a
                // clean session. A file source has nothing to resync. The
                // reopen clears the summaries, so this one is set after it.
                if let usbSource {
                    await open(usbSource)
                    guard openGeneration == request.generation + 1 else { return }
                }
                exportSummary = summary
            } else {
                rememberFolder(directory)
                exportSummary = ExportSummary(
                    message: Self.summaryMessage(outcome, folderName: directory.lastPathComponent),
                    folder: directory
                )
            }
        } catch is CancellationError {
            // A superseded request never started a transfer.
            return
        } catch {
            guard request.generation == openGeneration else { return }
            TethersnapLog.error(.app, "export failed", error: error)
            let summary = ExportSummary(message: L10n.exportFailed(error.localizedDescription), folder: nil)
            // A transfer failure mid-object desynchronizes exactly like a
            // cancel; only a clean device response leaves the session usable.
            if let usbSource {
                if case MTPError.deviceResponse = error {} else {
                    await open(usbSource)
                    guard openGeneration == request.generation + 1 else { return }
                }
            }
            exportSummary = summary
        }
    }

    private static func summaryMessage(_ outcome: SourceService.ExportOutcome, folderName: String) -> String {
        if outcome.skipped == 0 {
            L10n.exportSaved(outcome.saved, folder: folderName)
        } else if outcome.saved == 0 {
            L10n.exportAllExisted(outcome.skipped, folder: folderName)
        } else {
            L10n.exportSavedSkipped(saved: outcome.saved, skipped: outcome.skipped, folder: folderName)
        }
    }

    func cancelExport() {
        TethersnapLog.notice(.app, "export cancel requested")
        exportCancelToken?.cancel()
    }

    func dismissExportSummary() {
        exportSummary = nil
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func revealLastExportInFinder() {
        guard let folder = rememberedExportFolder else { return }
        revealInFinder(folder)
    }

    func revealLogInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([TethersnapLog.defaultLogFileURL])
    }

    // MARK: - Remembered folder

    /// Settings › Choose Folder…: pick the folder ⌘⇧E exports into.
    func chooseRememberedFolder() {
        guard !isPickingFolder else { return }
        runUIAction { model in
            let initial = model.rememberedExportFolder ?? TethersnapDefaults.exportFolder
            guard let url = await model.pickFolder(
                initial: initial, message: L10n.settingsPanelMessage, prompt: L10n.settingsPanelPrompt, canCreateDirectories: true
            ) else { return }
            model.rememberFolder(url)
        }
    }
}
