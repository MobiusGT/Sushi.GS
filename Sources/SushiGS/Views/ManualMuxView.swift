import AppKit
import Observation
import SwiftUI
import SushiGSKit
import UniformTypeIdentifiers

// MARK: - Internal Drag Payload & Isolated Local Drag Coordinator for Manual Mux

private nonisolated struct ManualMuxDragTransfer: Codable, Sendable {
    var sushiManualMuxTransfer: Bool = true
    var filePaths: [String]
    var itemKind: FileBrowserItemKind?
}

@Observable
final class ManualMuxDragCoordinator {
    var browserDragKind: FileBrowserItemKind?
    @ObservationIgnored var browserDragURLs: [URL] = []

    var reorderColumn: ManualMuxColumnID?
    var reorderCellIDs: Set<UUID> = []
    var reorderOriginIndex: Int?

    var dropTargetColumn: ManualMuxColumnID?
    var dropInsertIndex: Int?

    @ObservationIgnored private var localMonitor: Any?
    @ObservationIgnored private var globalMonitor: Any?
    @ObservationIgnored private var resignObserver: NSObjectProtocol?
    @ObservationIgnored private var cleanupTask: Task<Void, Never>?

    var isAnyDragActive: Bool {
        browserDragKind != nil || reorderColumn != nil
    }

    var isDraggingAttachmentsFromBrowser: Bool {
        browserDragKind == .attachment
    }

    var isAttachmentsDropIncompatible: Bool {
        if let kind = browserDragKind {
            return !kind.acceptsAttachmentsDrop
        }
        return reorderColumn != nil
    }

    func isColumnIncompatible(_ column: ManualMuxColumnID) -> Bool {
        if let kind = browserDragKind {
            return !kind.acceptsMuxColumn(column)
        }
        if let activeReorder = reorderColumn {
            return activeReorder != column
        }
        return false
    }

    func isCellBeingReordered(column: ManualMuxColumnID, cellID: UUID) -> Bool {
        reorderColumn == column && reorderCellIDs.contains(cellID)
    }

    func beginBrowserDrag(urls: [URL], kind: FileBrowserItemKind?) {
        cleanupTask?.cancel()
        browserDragURLs = urls
        browserDragKind = kind
        dropTargetColumn = nil
        dropInsertIndex = nil
        installDragEndMonitors()
    }

    func updateDropTarget(column: ManualMuxColumnID?, index: Int?) {
        if dropTargetColumn != column {
            dropTargetColumn = column
        }
        if dropInsertIndex != index {
            dropInsertIndex = index
        }
    }

    func updatePointerReorder(
        column: ManualMuxColumnID,
        cellIDs: Set<UUID>,
        originIndex: Int,
        locationY: CGFloat,
        columnCount: Int,
        rowHeight: CGFloat
    ) {
        if reorderColumn != column {
            reorderColumn = column
            installEscapeMonitorForReorder()
        }
        if reorderCellIDs != cellIDs {
            reorderCellIDs = cellIDs
        }
        if reorderOriginIndex != originIndex {
            reorderOriginIndex = originIndex
        }
        let rawSlot = Int((locationY / rowHeight).rounded())
        let clampedSlot = max(0, min(rawSlot, columnCount))
        updateDropTarget(column: column, index: clampedSlot)
    }

    func consumeBrowserDragURLs() -> [URL]? {
        guard !browserDragURLs.isEmpty else { return nil }
        let urls = browserDragURLs
        endAllDrags()
        return urls
    }

    func endAllDrags() {
        cleanupTask?.cancel()
        cleanupTask = nil
        removeDragEndMonitors()
        if browserDragKind != nil { browserDragKind = nil }
        if !browserDragURLs.isEmpty { browserDragURLs = [] }
        if reorderColumn != nil { reorderColumn = nil }
        if !reorderCellIDs.isEmpty { reorderCellIDs = [] }
        if reorderOriginIndex != nil { reorderOriginIndex = nil }
        if dropTargetColumn != nil { dropTargetColumn = nil }
        if dropInsertIndex != nil { dropInsertIndex = nil }
    }

    private func scheduleCleanupAfterPointerRelease() {
        cleanupTask?.cancel()
        cleanupTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(80))
            guard !Task.isCancelled, let self else { return }
            if (NSEvent.pressedMouseButtons & 1) == 0 {
                self.endAllDrags()
            }
        }
    }

    private func installDragEndMonitors() {
        removeDragEndMonitors()

        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp, .keyDown, .mouseMoved]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.browserDragKind != nil else { return }
                if event.type == .keyDown && event.keyCode == 53 {
                    self.endAllDrags()
                } else if event.type == .leftMouseUp {
                    self.scheduleCleanupAfterPointerRelease()
                } else if event.type == .mouseMoved && (NSEvent.pressedMouseButtons & 1) == 0 {
                    self.endAllDrags()
                }
            }
            return event
        }

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.browserDragKind != nil else { return }
                self.scheduleCleanupAfterPointerRelease()
            }
        }

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.browserDragKind != nil else { return }
                if (NSEvent.pressedMouseButtons & 1) == 0 {
                    self.endAllDrags()
                }
            }
        }
    }

    private func installEscapeMonitorForReorder() {
        guard localMonitor == nil else { return }
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            MainActor.assumeIsolated {
                if event.keyCode == 53 {
                    self?.endAllDrags()
                }
            }
            return event
        }
    }

    func removeDragEndMonitors() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
        if let resignObserver {
            NotificationCenter.default.removeObserver(resignObserver)
            self.resignObserver = nil
        }
    }
}

// MARK: - Manual Mux Workspace (Inverted-L File Browser + Synchronized Resizable Columns)

struct ManualMuxView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager

    @AppStorage("manualMux.browserWidth") private var storedBrowserWidth: Double = 224
    @State private var columnWeights: [Double] = [0.50, 0.50]
    @State private var dragCoordinator = ManualMuxDragCoordinator()
    @State private var isBrowserDropTargeted = false
    @State private var dragStartBrowserWidth: CGFloat?
    @State private var dragStartWeights: [Double]?
    @State private var editingTrackPopoverID: UUID?

    private let rowHeight: CGFloat = 32
    private let browserNavBarHeight: CGFloat = 40
    private let columnHeaderHeight: CGFloat = 56
    private let indexGutterWidth: CGFloat = 32
    private let statusColWidth: CGFloat = 88

    var body: some View {
        @Bindable var model = model

        VStack(alignment: .leading, spacing: Space.md) {
            if model.dependencies.shouldShowMissingMKVMergeWarning {
                MissingMKVMergeBanner(
                    isInstalling: model.dependencies.isBusy,
                    onInstall: { Task { await model.dependencies.installOrUpdate(.mkvmerge, config: model.config) } },
                    onOpenDependencies: { model.sidebar = .dependencies }
                )
                .padding(.horizontal, Space.margin)
                .padding(.top, Space.md)
            }

            VStack(alignment: .leading, spacing: Space.sm) {
                manualMuxPrimaryHeaderBar
                    .gridProbe("manualMuxHeader", area: "manualmux")

                BatchAttachmentsStrip(
                    attachments: model.manualMuxAttachments,
                    isDisabled: model.isRunning,
                    isExternalDragHighlighted: dragCoordinator.isDraggingAttachmentsFromBrowser,
                    isExternalDragDimmed: dragCoordinator.isAttachmentsDropIncompatible,
                    onAddFiles: { model.pickManualMuxAttachmentFiles() },
                    onAddFolder: { model.pickManualMuxAttachmentFolder() },
                    onDropURLs: { urls in model.addManualMuxAttachments(urls) },
                    onCommitBrowserAttachmentDrop: {
                        guard !dragCoordinator.isAttachmentsDropIncompatible,
                              let localURLs = dragCoordinator.consumeBrowserDragURLs() else {
                            return false
                        }
                        model.addManualMuxAttachments(localURLs)
                        return true
                    },
                    onRemove: { url in model.removeManualMuxAttachment(url) },
                    onClear: { model.clearManualMuxAttachments() }
                )
                .gridProbe("manualMuxAttachments", area: "manualmux")
            }
            .padding(.horizontal, Space.margin)
            .padding(.top, model.dependencies.shouldShowMissingMKVMergeWarning ? 0 : Space.md)

            VStack(spacing: 0) {
                Divider()

                // Inverted-L (Γ) Top Horizontal File Browser Navigation Bar
                ManualMuxFileBrowserNavBar(
                    height: browserNavBarHeight,
                    isDropTargeted: $isBrowserDropTargeted
                )

                // Inverted-L (Γ) Body: Left File List + Right Resizable Pairing Columns
                resizableColumnWorkspace
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .clipped()
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)

            if let selectedJob = selectedManualMuxJob, shouldShowSelectedDetailStrip(selectedJob) {
                Divider()
                selectedRowDetailStrip(job: selectedJob)
                    .padding(.horizontal, Space.margin)
                    .padding(.vertical, Space.sm)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .gridArea("manualmux", inset: Space.margin)
        .onDisappear {
            dragCoordinator.endAllDrags()
        }
        .onChange(of: model.manualMuxColumns.subtitleColumns.count) { _, newCount in
            resetWeights(forDataColumnCount: 1 + newCount)
        }
        .onAppear {
            let expected = 1 + model.manualMuxColumns.subtitleColumns.count
            if columnWeights.count != expected {
                resetWeights(forDataColumnCount: expected)
            }
        }
        .confirmationDialog(
            "Clear Manual Mux?",
            isPresented: $model.showClearManualMuxConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear All", role: .destructive) {
                model.clearManualMux()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All items in Video, Subtitle columns, and Batch Attachments will be cleared. Your files on disk will not be modified.")
        }
    }

    // MARK: - Header Bar

    private var manualMuxPrimaryHeaderBar: some View {
        let hasAtt = !model.manualMuxAttachments.isEmpty
        let hasRunnable = model.manualMuxJobs.contains { $0.isRunnable(hasBatchAttachments: hasAtt) }
        let hasFlagged = model.manualMuxJobs.contains {
            $0.isRunnable(hasBatchAttachments: hasAtt) && ($0.status == .failed || $0.status == .warned || $0.status == .cancelled)
        }

        return HStack(spacing: Space.sm) {
            Button {
                model.manualMuxAddSubtitleColumn(undoManager: undoManager)
            } label: {
                Label("Add Subtitle Track", systemImage: "plus.circle")
            }
            .controlSize(.small)
            .fixedSize()
            .disabled(model.isRunning)
            .hoverDescription("Append an optional additional subtitle column with its own Language, Default, Forced, and Track Name settings")

            readinessPill

            Spacer(minLength: Space.sm)

            if model.isRunning {
                Button(model.isPaused ? "Resume" : "Pause", systemImage: model.isPaused ? "play.fill" : "pause.fill") {
                    model.togglePauseQueue()
                }
                .controlSize(.small)
                .fixedSize()
                .hoverDescription("Pause or resume Manual Mux after the current file finishes (Option-Command-P)")

                Button(model.isCancelling ? "Cancelling…" : "Cancel", role: .destructive) {
                    model.cancelActiveJob()
                }
                .controlSize(.small)
                .fixedSize()
                .disabled(model.isCancelling)
                .hoverDescription("Cancel the active mux job and delete its partial MKV output (Command-Period)")
            } else {
                if hasFlagged {
                    Button("Retry Failed", systemImage: "arrow.counterclockwise") {
                        model.retryManualMuxFailedOrWarned()
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .hoverDescription("Re-run failed, warned, or cancelled Manual Mux rows (Shift-Command-R)")
                }

                Button("Clear All") {
                    model.requestClearManualMux()
                }
                .controlSize(.small)
                .fixedSize()
                .disabled(model.manualMuxColumns.isEmpty && model.manualMuxAttachments.isEmpty)
                .hoverDescription("Clear every column and Batch Attachments in Manual Mux")

                Button {
                    model.startManualMuxQueue()
                } label: {
                    Label("Start Mux", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize()
                .disabled(!model.dependencies.isMKVMergeReady || !hasRunnable)
                .hoverDescription("Start additive MKV muxing for all ready Manual Mux rows (Command-R)")
            }
        }
    }

    @ViewBuilder
    private var readinessPill: some View {
        let hasAtt = !model.manualMuxAttachments.isEmpty
        let total = model.manualMuxColumns.rowCount
        let ready = model.manualMuxColumns.readyRowCount(hasBatchAttachments: hasAtt)
        let incomplete = model.manualMuxColumns.incompleteRowCount(hasBatchAttachments: hasAtt)

        if total > 0 {
            if incomplete == 0 {
                Label("\(ready) \(ready == 1 ? "Row" : "Rows") Ready", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Surfaces.statusSuccess)
                    .lineLimit(1)
                    .hoverDescription("Every row has a Video and at least one Subtitle or Batch Attachment")
            } else {
                Label("\(ready) Ready · \(incomplete) Incomplete", systemImage: "exclamationmark.circle")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Surfaces.statusWarning)
                    .lineLimit(1)
                    .hoverDescription("Incomplete rows are missing a Video or anything to mux and will be skipped when running")
            }
        }
    }

    // MARK: - Dynamic Column Layout & Widths

    private var orderedDataColumns: [ManualMuxColumnID] {
        [.video] + model.manualMuxColumns.subtitleColumns.map { .subtitle($0.id) }
    }

    private func resetWeights(forDataColumnCount count: Int) {
        let safe = max(count, 2)
        columnWeights = Array(repeating: 1.0 / Double(safe), count: safe)
    }

    private func computeWidths(dataColsWidth: CGFloat, count: Int) -> [CGFloat] {
        let safeCount = max(count, 2)
        let weights = columnWeights.count == safeCount
            ? columnWeights
            : Array(repeating: 1.0 / Double(safeCount), count: safeCount)
        let minCol: CGFloat = safeCount > 2 ? 104 : 120
        let sum = max(weights.reduce(0, +), 0.001)
        var raw = weights.map { max(minCol, dataColsWidth * CGFloat($0 / sum)) }
        let rawSum = raw.reduce(0, +)
        if rawSum > 0 {
            let scale = dataColsWidth / rawSum
            raw = raw.map { max(88, $0 * scale) }
        }
        return raw
    }

    private func resizeBoundary(
        boundaryIndex: Int,
        delta: CGFloat,
        dataColsWidth: CGFloat,
        currentWidths: [CGFloat]
    ) {
        guard dataColsWidth > 0,
              boundaryIndex >= 0,
              boundaryIndex + 1 < currentWidths.count else { return }

        if dragStartWeights == nil {
            dragStartWeights = currentWidths.map { Double($0 / dataColsWidth) }
        }
        guard let base = dragStartWeights, boundaryIndex + 1 < base.count else { return }

        let minRatio = Double((currentWidths.count > 2 ? 104 : 120) / dataColsWidth)
        let leftBase = base[boundaryIndex]
        let rightBase = base[boundaryIndex + 1]
        let pairSum = leftBase + rightBase
        let deltaRatio = Double(delta / dataColsWidth)
        let nextLeft = min(max(leftBase + deltaRatio, minRatio), max(minRatio, pairSum - minRatio))
        let nextRight = max(minRatio, pairSum - nextLeft)

        var updated = base
        updated[boundaryIndex] = nextLeft
        updated[boundaryIndex + 1] = nextRight
        columnWeights = updated
    }

    // MARK: - Resizable Multi-Column Split Layout

    private var resizableColumnWorkspace: some View {
        let dataColumns = orderedDataColumns
        let subCols = model.manualMuxColumns.subtitleColumns

        return GeometryReader { geo in
            let totalWidth = max(geo.size.width, 520)
            let totalHeight = max(geo.size.height, 160)
            let scrollViewportHeight = max(totalHeight - columnHeaderHeight - 2, 100)
            let minBrowser: CGFloat = 172
            let maxBrowser: CGFloat = min(420, totalWidth * 0.42)
            let browserWidth = min(max(CGFloat(storedBrowserWidth), minBrowser), maxBrowser)
            let pairingAreaWidth = max(totalWidth - browserWidth - 1, 320)
            let dividerCount = CGFloat(max(dataColumns.count - 1, 0))
            let dataColsWidth = max(pairingAreaWidth - indexGutterWidth - statusColWidth - dividerCount, 200)
            let colWidths = computeWidths(dataColsWidth: dataColsWidth, count: dataColumns.count)

            HStack(spacing: 0) {
                ManualMuxFileBrowserListPane(
                    dragCoordinator: dragCoordinator,
                    isDropTargeted: $isBrowserDropTargeted,
                    onAddFilesToColumn: { urls, col in
                        model.manualMuxInsert(urls: urls, into: col, at: nil, expandDirectories: true, undoManager: undoManager)
                    },
                    onAddAttachments: { urls in
                        model.addManualMuxAttachments(urls)
                    }
                )
                .frame(width: browserWidth, height: totalHeight, alignment: .topLeading)

                ColumnResizeDivider(
                    height: totalHeight,
                    coordinateSpaceName: "manualMuxColumns",
                    onDragChanged: { delta in
                        if dragStartBrowserWidth == nil {
                            dragStartBrowserWidth = browserWidth
                        }
                        let next = (dragStartBrowserWidth ?? browserWidth) + delta
                        storedBrowserWidth = Double(min(max(next, minBrowser), maxBrowser))
                    },
                    onDragEnded: {
                        dragStartBrowserWidth = nil
                    },
                    onDoubleClickReset: {
                        storedBrowserWidth = 224
                    }
                )

                ZStack(alignment: .topLeading) {
                    VStack(spacing: 0) {
                        Rectangle()
                            .fill(Surfaces.hairline)
                            .frame(width: pairingAreaWidth, height: 1)

                        pairingHeadersRow(dataColumns: dataColumns, colWidths: colWidths, subtitleColumns: subCols)
                            .frame(width: pairingAreaWidth, height: columnHeaderHeight)
                            .background(Surfaces.dropZone)

                        Divider()

                        pairingScrollBody(
                            dataColumns: dataColumns,
                            colWidths: colWidths,
                            viewportHeight: scrollViewportHeight
                        )
                        .frame(width: pairingAreaWidth, height: scrollViewportHeight)
                    }
                    .frame(width: pairingAreaWidth, height: totalHeight, alignment: .topLeading)

                    // Full-height interactive resize dividers between adjacent pairing columns
                    HStack(spacing: 0) {
                        Color.clear
                            .frame(width: indexGutterWidth, height: totalHeight)
                            .allowsHitTesting(false)

                        ForEach(Array(colWidths.enumerated()), id: \.offset) { idx, width in
                            Color.clear
                                .frame(width: width, height: totalHeight)
                                .allowsHitTesting(false)

                            if idx < colWidths.count - 1 {
                                ColumnResizeDivider(
                                    height: totalHeight,
                                    coordinateSpaceName: "manualMuxColumns",
                                    onDragChanged: { delta in
                                        resizeBoundary(
                                            boundaryIndex: idx,
                                            delta: delta,
                                            dataColsWidth: dataColsWidth,
                                            currentWidths: colWidths
                                        )
                                    },
                                    onDragEnded: {
                                        dragStartWeights = nil
                                    },
                                    onDoubleClickReset: {
                                        resetWeights(forDataColumnCount: dataColumns.count)
                                    }
                                )
                            }
                        }

                        Spacer(minLength: 0)
                            .allowsHitTesting(false)
                    }
                    .frame(width: pairingAreaWidth, height: totalHeight, alignment: .topLeading)
                }
                .frame(width: pairingAreaWidth, height: totalHeight, alignment: .topLeading)
                .onDeleteCommand {
                    model.manualMuxRemoveSelectedCells(undoManager: undoManager)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .coordinateSpace(name: "manualMuxColumns")
        }
    }

    // MARK: - Pairing Column Headers

    private func pairingHeadersRow(
        dataColumns: [ManualMuxColumnID],
        colWidths: [CGFloat],
        subtitleColumns: [ManualMuxSubtitleColumn]
    ) -> some View {
        HStack(spacing: 0) {
            Text("#")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: indexGutterWidth, alignment: .center)
                .hoverDescription("Row number — files on the same row are muxed together")

            ForEach(Array(dataColumns.enumerated()), id: \.offset) { idx, column in
                let width = colWidths.indices.contains(idx) ? colWidths[idx] : 160
                pairingColumnHeader(column: column, subtitleColumns: subtitleColumns)
                    .frame(width: width, height: columnHeaderHeight)
                    .overlay {
                        ManualMuxColumnHeaderDimOverlay(column: column, coordinator: dragCoordinator)
                    }

                if idx < dataColumns.count - 1 {
                    Rectangle()
                        .fill(Surfaces.hairline)
                        .frame(width: 1, height: columnHeaderHeight)
                }
            }

            Text("Status")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: statusColWidth, alignment: .center)
                .hoverDescription("Mux readiness and run status for each row")
        }
    }

    private func pairingColumnHeader(
        column: ManualMuxColumnID,
        subtitleColumns: [ManualMuxSubtitleColumn]
    ) -> some View {
        let title = model.manualMuxColumns.title(for: column)
        let count = model.manualMuxColumns.fileCount(in: column)
        let hasItems = !model.manualMuxColumns.cells(in: column).isEmpty

        let subColInfo: (index: Int, col: ManualMuxSubtitleColumn)? = {
            if case let .subtitle(id) = column,
               let idx = subtitleColumns.firstIndex(where: { $0.id == id }) {
                return (idx, subtitleColumns[idx])
            }
            return nil
        }()

        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.xs) {
                Text(title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let info = subColInfo {
                    Button {
                        editingTrackPopoverID = info.col.id
                    } label: {
                        Text(info.col.config.summaryBadge)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Palette.accentText)
                            .lineLimit(1)
                            .padding(.horizontal, Space.xs)
                            .padding(.vertical, 1)
                            .background(Palette.accent.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .popover(
                        isPresented: Binding(
                            get: { editingTrackPopoverID == info.col.id },
                            set: { if !$0 { editingTrackPopoverID = nil } }
                        ),
                        arrowEdge: .bottom
                    ) {
                        MuxTrackMetadataPopover(
                            trackTitle: title,
                            config: Binding(
                                get: {
                                    model.manualMuxColumns.subtitleColumns.first(where: { $0.id == info.col.id })?.config ?? info.col.config
                                },
                                set: { updated in
                                    model.manualMuxUpdateSubtitleConfig(updated)
                                }
                            ),
                            canRemoveTrack: info.index > 0 && !model.isRunning,
                            onRemoveTrack: {
                                model.manualMuxRemoveSubtitleColumn(id: info.col.id, undoManager: undoManager)
                            }
                        )
                    }
                    .hoverDescription("Edit Language, Default, Forced, and Track Name for \(title)")
                }

                Spacer(minLength: Space.xs)

                Text("\(count)")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(count > 0 ? .primary : .secondary)
                    .padding(.horizontal, Space.xs)
                    .padding(.vertical, 1)
                    .background(Surfaces.cardHover, in: Capsule())
                    .hoverDescription("\(count) \(count == 1 ? "file" : "files") in \(title)")
            }

            HStack(spacing: Space.sm) {
                Button {
                    model.manualMuxPickFiles(for: column, undoManager: undoManager)
                } label: {
                    Image(systemName: "plus")
                        .font(.caption2.weight(.semibold))
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .disabled(model.isRunning)
                .hoverDescription("Add files or folders to \(title)")

                Button {
                    model.manualMuxSortColumn(column, undoManager: undoManager)
                } label: {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.caption2)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .foregroundStyle(hasItems ? .secondary : .tertiary)
                .disabled(model.isRunning || count < 2)
                .hoverDescription("Sort \(title) A–Z in natural Finder order")

                Button {
                    model.manualMuxReverseColumn(column, undoManager: undoManager)
                } label: {
                    Image(systemName: "arrow.uturn.down")
                        .font(.caption2)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .foregroundStyle(hasItems ? .secondary : .tertiary)
                .disabled(model.isRunning || model.manualMuxColumns.cells(in: column).count < 2)
                .hoverDescription("Reverse the item order in \(title)")

                Spacer(minLength: 0)

                if let info = subColInfo, info.index > 0 {
                    Button {
                        model.manualMuxRemoveSubtitleColumn(id: info.col.id, undoManager: undoManager)
                    } label: {
                        Image(systemName: "minus.circle")
                            .font(.caption2)
                            .frame(width: 16, height: 16)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .disabled(model.isRunning)
                    .hoverDescription("Remove optional \(title) column")
                }

                Button {
                    model.manualMuxClearColumn(column, undoManager: undoManager)
                } label: {
                    Image(systemName: "trash")
                        .font(.caption2)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .foregroundStyle(hasItems ? .secondary : .tertiary)
                .disabled(model.isRunning || !hasItems)
                .hoverDescription("Clear all items from \(title)")
            }
        }
        .padding(.horizontal, Space.sm)
        .padding(.vertical, Space.xs)
    }

    // MARK: - Synchronized Scrollable Pairing Rows

    private func pairingScrollBody(
        dataColumns: [ManualMuxColumnID],
        colWidths: [CGFloat],
        viewportHeight: CGFloat
    ) -> some View {
        let hasAtt = !model.manualMuxAttachments.isEmpty
        let rows = model.manualMuxColumns.rows(hasBatchAttachments: hasAtt)
        let contentHeight = rows.isEmpty
            ? max(viewportHeight, 160)
            : max(viewportHeight, CGFloat(rows.count) * rowHeight + 64)
        let tailHeight = max(64, contentHeight - CGFloat(rows.count) * rowHeight)

        return ScrollView {
            ZStack(alignment: .topLeading) {
                // Layer 1 (Bottom): Single column-level DropDelegate target per column
                HStack(spacing: 0) {
                    Color.clear
                        .frame(width: indexGutterWidth, height: contentHeight)

                    ForEach(Array(dataColumns.enumerated()), id: \.offset) { idx, column in
                        let width = colWidths.indices.contains(idx) ? colWidths[idx] : 160
                        ManualMuxColumnDropHitTarget(
                            column: column,
                            width: width,
                            height: contentHeight,
                            rowHeight: rowHeight,
                            itemCount: model.manualMuxColumns.cells(in: column).count,
                            coordinator: dragCoordinator,
                            onCommitDrop: { urls, insertIdx, expand in
                                model.manualMuxInsert(urls: urls, into: column, at: insertIdx, expandDirectories: expand, undoManager: undoManager)
                            }
                        )

                        if idx < dataColumns.count - 1 {
                            Color.clear
                                .frame(width: 1, height: contentHeight)
                        }
                    }

                    Color.clear
                        .frame(width: statusColWidth, height: contentHeight)
                }
                .frame(height: contentHeight)

                // Layer 2 (Middle): Interactive rows + direct pointer reordering
                VStack(spacing: 0) {
                    if rows.isEmpty {
                        emptyColumnsCanvas(
                            dataColumns: dataColumns,
                            colWidths: colWidths,
                            canvasHeight: contentHeight
                        )
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(rows, id: \.index) { row in
                                ManualMuxPairedRowView(
                                    row: row,
                                    job: model.manualMuxJobs.indices.contains(row.index) ? model.manualMuxJobs[row.index] : nil,
                                    dataColumns: dataColumns,
                                    colWidths: colWidths,
                                    indexGutterWidth: indexGutterWidth,
                                    statusColWidth: statusColWidth,
                                    rowHeight: rowHeight,
                                    dragCoordinator: dragCoordinator,
                                    onSelectCell: { col, cell in
                                        handleCellClick(column: col, rowIndex: row.index, cell: cell)
                                    },
                                    onSelectRow: {
                                        model.selectedManualMuxRowIndex = row.index
                                        model.selectedManualMuxColumn = nil
                                        model.selectedManualMuxCellIDs.removeAll()
                                    },
                                    onPointerReorderChanged: { col, cell, y in
                                        handlePointerReorderChanged(column: col, rowIndex: row.index, cell: cell, locationY: y)
                                    },
                                    onPointerReorderEnded: { col in
                                        handlePointerReorderEnded(column: col)
                                    }
                                )
                            }
                        }

                        // Continuous column hairlines below rows
                        HStack(spacing: 0) {
                            Color.clear.frame(width: indexGutterWidth, height: tailHeight)
                            ForEach(Array(colWidths.enumerated()), id: \.offset) { idx, width in
                                Color.clear.frame(width: width, height: tailHeight)
                                if idx < colWidths.count - 1 {
                                    Rectangle().fill(Surfaces.hairline).frame(width: 1, height: tailHeight)
                                }
                            }
                            Color.clear.frame(width: statusColWidth, height: tailHeight)
                        }
                        .frame(height: tailHeight)
                        .allowsHitTesting(false)
                    }
                }

                // Layer 3 (Top, non-hit-testing): Incompatible dim overlay + 2 pt insertion line
                HStack(spacing: 0) {
                    Color.clear
                        .frame(width: indexGutterWidth, height: contentHeight)

                    ForEach(Array(dataColumns.enumerated()), id: \.offset) { idx, column in
                        let width = colWidths.indices.contains(idx) ? colWidths[idx] : 160
                        ManualMuxColumnVisualOverlay(
                            column: column,
                            width: width,
                            height: contentHeight,
                            rowHeight: rowHeight,
                            coordinator: dragCoordinator
                        )

                        if idx < dataColumns.count - 1 {
                            Color.clear
                                .frame(width: 1, height: contentHeight)
                        }
                    }

                    Color.clear
                        .frame(width: statusColWidth, height: contentHeight)
                }
                .frame(height: contentHeight)
                .allowsHitTesting(false)
            }
            .coordinateSpace(name: "muxPairingRowsScroll")
        }
    }

    private func emptyColumnsCanvas(
        dataColumns: [ManualMuxColumnID],
        colWidths: [CGFloat],
        canvasHeight: CGFloat
    ) -> some View {
        HStack(spacing: 0) {
            Color.clear
                .frame(width: indexGutterWidth, height: canvasHeight)

            ForEach(Array(dataColumns.enumerated()), id: \.offset) { idx, column in
                let width = colWidths.indices.contains(idx) ? colWidths[idx] : 160
                let isVideo: Bool = {
                    if case .video = column { return true }
                    return false
                }()
                ManualMuxEmptyColumnPlaceholder(
                    title: model.manualMuxColumns.title(for: column),
                    symbol: isVideo ? "film" : "captions.bubble",
                    prompt: isVideo
                        ? "Drop videos or folders here"
                        : "Drop .ass, .srt, .ssa files or folders",
                    onAdd: { model.manualMuxPickFiles(for: column, undoManager: undoManager) }
                )
                .frame(width: width, height: canvasHeight)

                if idx < dataColumns.count - 1 {
                    Rectangle()
                        .fill(Surfaces.hairline)
                        .frame(width: 1, height: canvasHeight)
                }
            }

            Color.clear
                .frame(width: statusColWidth, height: canvasHeight)
        }
        .frame(height: canvasHeight)
    }

    // MARK: - Selected Row Detail Strip

    private var selectedManualMuxJob: MuxJob? {
        guard let idx = model.selectedManualMuxRowIndex, model.manualMuxJobs.indices.contains(idx) else { return nil }
        return model.manualMuxJobs[idx]
    }

    private func shouldShowSelectedDetailStrip(_ job: MuxJob) -> Bool {
        !job.warnings.isEmpty
            || job.errorMessage != nil
            || job.status == .running
            || job.mergedFilepath != nil
            || !job.skippedAttachments.isEmpty
    }

    private func selectedRowDetailStrip(job: MuxJob) -> some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            if !job.warnings.isEmpty {
                MuxWarningBannerView(job: job) { warning in
                    model.jumpToMuxWarning(warning, in: job)
                }
            }

            if let error = job.errorMessage {
                ErrorBannerView(message: error) {
                    model.showInspector = true
                    model.logScope = .selectedJob
                }
            }

            if job.status == .running {
                HStack(spacing: Space.sm) {
                    ProgressView(value: job.progress)
                        .progressViewStyle(.linear)
                    Text(job.stageDetail.isEmpty ? "Muxing \(job.episodeBadge)…" : job.stageDetail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            if let mkv = job.mergedFilepath {
                HStack(spacing: Space.sm) {
                    Text("Row \(job.episodeBadge) Output")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Button("Reveal Muxed MKV", systemImage: "film.stack") {
                        model.revealInFinder(mkv)
                    }
                    .controlSize(.small)
                    .hoverDescription("Reveal the newly muxed MKV file in Finder")
                    if !job.skippedAttachments.isEmpty {
                        Text("Skipped \(job.skippedAttachments.count) duplicate attachment(s)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
        }
    }

    // MARK: - Selection & Direct Pointer Intra-Column Reorder

    private func handleCellClick(column: ManualMuxColumnID, rowIndex: Int, cell: ManualBatchCell?) {
        model.selectedManualMuxRowIndex = rowIndex
        guard let cell else {
            model.selectedManualMuxColumn = column
            model.selectedManualMuxCellIDs.removeAll()
            return
        }

        let flags = NSEvent.modifierFlags
        let cells = model.manualMuxColumns.cells(in: column)

        if flags.contains(.command), model.selectedManualMuxColumn == column {
            if model.selectedManualMuxCellIDs.contains(cell.id) {
                model.selectedManualMuxCellIDs.remove(cell.id)
            } else {
                model.selectedManualMuxCellIDs.insert(cell.id)
            }
        } else if flags.contains(.shift),
                  model.selectedManualMuxColumn == column,
                  let firstSelectedIdx = cells.firstIndex(where: { model.selectedManualMuxCellIDs.contains($0.id) }) {
            let range = min(firstSelectedIdx, rowIndex)...max(firstSelectedIdx, rowIndex)
            model.selectedManualMuxCellIDs = Set(range.map { cells[$0].id })
        } else {
            model.selectedManualMuxColumn = column
            model.selectedManualMuxCellIDs = [cell.id]
        }
    }

    private func handlePointerReorderChanged(
        column: ManualMuxColumnID,
        rowIndex: Int,
        cell: ManualBatchCell,
        locationY: CGFloat
    ) {
        guard !model.isRunning else { return }
        let ids: Set<UUID>
        if model.selectedManualMuxColumn == column, model.selectedManualMuxCellIDs.contains(cell.id) {
            ids = model.selectedManualMuxCellIDs
        } else {
            ids = [cell.id]
        }
        let colCount = model.manualMuxColumns.cells(in: column).count
        dragCoordinator.updatePointerReorder(
            column: column,
            cellIDs: ids,
            originIndex: rowIndex,
            locationY: locationY,
            columnCount: colCount,
            rowHeight: rowHeight
        )
    }

    private func handlePointerReorderEnded(column: ManualMuxColumnID) {
        guard dragCoordinator.reorderColumn == column else {
            dragCoordinator.endAllDrags()
            return
        }
        let ids = dragCoordinator.reorderCellIDs
        let targetSlot = dragCoordinator.dropInsertIndex
        let origin = dragCoordinator.reorderOriginIndex
        dragCoordinator.endAllDrags()

        guard !ids.isEmpty, let dest = targetSlot else { return }
        if ids.count == 1, let origin, (dest == origin || dest == origin + 1) {
            return
        }
        model.manualMuxMoveCells(in: column, ids: ids, to: dest, undoManager: undoManager)
    }
}

// MARK: - Inverted-L (Γ) Top Navigation Bar for Manual Mux

private struct ManualMuxFileBrowserNavBar: View {
    @Environment(AppModel.self) private var model
    let height: CGFloat
    @Binding var isDropTargeted: Bool

    var body: some View {
        @Bindable var model = model

        HStack(spacing: Space.sm) {
            HStack(spacing: Space.xs) {
                Button {
                    model.navigateManualMuxBrowserBack()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.callout.weight(.medium))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .foregroundStyle(model.manualMuxBrowserHistory.canGoBack ? .primary : .tertiary)
                .disabled(!model.manualMuxBrowserHistory.canGoBack)
                .hoverDescription("Go back to the previous folder")

                Button {
                    model.navigateManualMuxBrowserForward()
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.callout.weight(.medium))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .foregroundStyle(model.manualMuxBrowserHistory.canGoForward ? .primary : .tertiary)
                .disabled(!model.manualMuxBrowserHistory.canGoForward)
                .hoverDescription("Go forward to the next folder")

                Button {
                    model.navigateManualMuxBrowserUp()
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.callout.weight(.medium))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .foregroundStyle(model.manualMuxBrowserHistory.canGoUp ? .primary : .tertiary)
                .disabled(!model.manualMuxBrowserHistory.canGoUp)
                .hoverDescription("Open the parent folder")
            }

            Rectangle()
                .fill(Surfaces.hairline)
                .frame(width: 1, height: 16)

            breadcrumbPathView
                .frame(maxWidth: .infinity, alignment: .leading)

            Button("Choose…", systemImage: "folder.badge.plus") {
                model.chooseManualMuxBrowserFolder()
            }
            .controlSize(.small)
            .fixedSize()
            .hoverDescription("Choose a folder to open in the Manual Mux File Browser")

            Button {
                model.refreshManualMuxBrowser()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.callout)
                    .frame(width: 24, height: 24)
            }
            .buttonStyle(.plain)
            .foregroundStyle(model.manualMuxBrowserRootURL == nil ? .tertiary : .secondary)
            .disabled(model.manualMuxBrowserRootURL == nil)
            .hoverDescription("Refresh the current folder listing")

            HStack(spacing: Space.xs) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Filter files…", text: $model.manualMuxBrowserSearch)
                    .textFieldStyle(.plain)
                    .font(.callout)
                if !model.manualMuxBrowserSearch.isEmpty {
                    Button {
                        model.manualMuxBrowserSearch = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .hoverDescription("Clear file filter text")
                }
            }
            .padding(.horizontal, Space.sm)
            .padding(.vertical, Space.xs)
            .frame(width: 132)
            .background(.background, in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.xs, style: .continuous)
                    .strokeBorder(Surfaces.hairline, lineWidth: 1)
            )
            .hoverDescription("Filter visible files in the File Browser by name")

            // All / Video / Subtitles / Attachments filter pills
            HStack(spacing: Space.xs) {
                ForEach(FileBrowserFilter.allCases) { filter in
                    let selected = model.manualMuxBrowserFilter == filter
                    Button(filter.displayName) {
                        model.manualMuxBrowserFilter = filter
                    }
                    .buttonStyle(.plain)
                    .font(.caption.weight(selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Palette.onAccent : .primary)
                    .padding(.horizontal, Space.sm)
                    .padding(.vertical, Space.xs)
                    .background(selected ? Palette.accent : Surfaces.cardHover, in: Capsule())
                    .hoverDescription(filterHelpText(for: filter))
                }
            }
            .fixedSize()
        }
        .padding(.horizontal, Space.md)
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .background(isDropTargeted ? Palette.accent.opacity(0.10) : Surfaces.card)
        .overlay {
            if isDropTargeted {
                Rectangle()
                    .strokeBorder(Palette.accent, lineWidth: 2)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            let onRoot: @MainActor (URL) -> Void = { droppedURL in
                model.setManualMuxBrowserRoot(droppedURL)
            }
            return DroppedFileURLLoader.load(from: providers) { urls in
                guard let first = urls.first else { return }
                onRoot(first)
            }
        }
    }

    private func filterHelpText(for filter: FileBrowserFilter) -> String {
        switch filter {
        case .all: "Show all files and folders in the File Browser"
        case .video: "Show only supported video files"
        case .subtitles: "Show only .ass, .srt, .ssa, .sub, and .vtt subtitle files"
        case .attachments: "Show only font and attachment files (.ttf, .otf, .ttc, .woff2)"
        }
    }

    @ViewBuilder
    private var breadcrumbPathView: some View {
        if let root = model.manualMuxBrowserRootURL {
            let segments = breadcrumbSegments(for: root)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Space.xs) {
                    Image(systemName: "folder.fill")
                        .font(.caption)
                        .foregroundStyle(Palette.accentText)

                    ForEach(Array(segments.enumerated()), id: \.offset) { idx, seg in
                        if idx > 0 {
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        Button(seg.name) {
                            model.setManualMuxBrowserRoot(seg.url)
                        }
                        .buttonStyle(.plain)
                        .font(.callout.weight(idx == segments.count - 1 ? .semibold : .regular))
                        .foregroundStyle(idx == segments.count - 1 ? .primary : .secondary)
                        .lineLimit(1)
                        .hoverDescription("Open \(seg.url.path)")
                    }
                }
            }
        } else {
            HStack(spacing: Space.xs) {
                Image(systemName: "folder")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                Text("Drop a folder here or click Choose… to browse files")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }

    private func breadcrumbSegments(for url: URL) -> [(name: String, url: URL)] {
        var list: [(String, URL)] = []
        var cursor = url.standardizedFileURL
        for _ in 0..<6 {
            let name = cursor.lastPathComponent
            if name == "/" || name.isEmpty {
                if list.isEmpty {
                    list.append(("/", cursor))
                }
                break
            }
            list.append((name, cursor))
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            cursor = parent
        }
        return list.reversed()
    }
}

// MARK: - Inverted-L (Γ) Left Vertical File List for Manual Mux

private struct ManualMuxFileBrowserListPane: View {
    @Environment(AppModel.self) private var model
    let dragCoordinator: ManualMuxDragCoordinator
    @Binding var isDropTargeted: Bool
    let onAddFilesToColumn: ([URL], ManualMuxColumnID) -> Void
    let onAddAttachments: ([URL]) -> Void

    private struct FlattenedNode: Identifiable {
        let entry: FileBrowserEntry
        let depth: Int
        var id: String { entry.id }
    }

    var body: some View {
        let visibleNodes = flattenedVisibleNodes()
        let visibleEntries = visibleNodes.map(\.entry)

        Group {
            if model.manualMuxBrowserRootURL == nil {
                VStack(spacing: Space.sm) {
                    Image(systemName: "folder.badge.plus")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("Drop a folder here or choose one above")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Choose Folder…") {
                        model.chooseManualMuxBrowserFolder()
                    }
                    .controlSize(.small)
                    .hoverDescription("Choose a folder to browse in Manual Mux")
                }
                .padding(Space.md)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleNodes.isEmpty {
                VStack(spacing: Space.xs) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Text(model.manualMuxBrowserSearch.isEmpty ? "No matching files" : "No results for \"\(model.manualMuxBrowserSearch)\"")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(Space.md)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(visibleNodes) { node in
                            browserRow(node: node, visibleEntries: visibleEntries)
                        }
                    }
                    .padding(.vertical, Space.xs)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onKeyPress(characters: CharacterSet(charactersIn: "aA"), phases: .down) { press in
                    guard press.modifiers.contains(.command) else { return .ignored }
                    model.manualMuxBrowserSelection.selectAll(
                        visibleEntries: visibleEntries,
                        activeFilter: model.manualMuxBrowserFilter
                    )
                    return .handled
                }
            }
        }
        .background(isDropTargeted ? Palette.accent.opacity(0.10) : Surfaces.card)
        .overlay {
            if isDropTargeted {
                Rectangle()
                    .strokeBorder(Palette.accent, lineWidth: 2)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            let onRoot: @MainActor (URL) -> Void = { droppedURL in
                model.setManualMuxBrowserRoot(droppedURL)
            }
            return DroppedFileURLLoader.load(from: providers) { urls in
                guard let first = urls.first else { return }
                onRoot(first)
            }
        }
    }

    private func flattenedVisibleNodes() -> [FlattenedNode] {
        guard let root = model.manualMuxBrowserRootURL else { return [] }
        var result: [FlattenedNode] = []

        func walk(_ dirURL: URL, depth: Int) {
            let children = model.manualMuxBrowserChildren(of: dirURL)
            for entry in children {
                result.append(FlattenedNode(entry: entry, depth: depth))
                if entry.isDirectory && model.manualMuxBrowserExpandedPaths.contains(entry.id) && depth < 6 {
                    walk(entry.url, depth: depth + 1)
                }
            }
        }

        walk(root, depth: 0)
        return result
    }

    private func browserRow(node: FlattenedNode, visibleEntries: [FileBrowserEntry]) -> some View {
        let entry = node.entry
        let isSelected = model.manualMuxBrowserSelection.selectedPaths.contains(entry.id)
        let isExpanded = model.manualMuxBrowserExpandedPaths.contains(entry.id)
        let indent = CGFloat(node.depth) * Space.md

        return HStack(spacing: Space.xs) {
            if entry.isDirectory {
                Button {
                    model.toggleManualMuxBrowserExpanded(entry.id)
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(isSelected ? AnyShapeStyle(Palette.onAccent) : AnyShapeStyle(.secondary))
                        .frame(width: 12, height: 16)
                }
                .buttonStyle(.plain)
                .hoverDescription(isExpanded ? "Collapse folder" : "Expand folder")
            } else {
                Color.clear.frame(width: 12, height: 16)
            }

            Image(systemName: entry.symbolName)
                .font(.caption)
                .foregroundStyle(iconColor(for: entry, isSelected: isSelected))
                .frame(width: 16)

            Text(entry.name)
                .font(.callout)
                .foregroundStyle(isSelected ? Palette.onAccent : .primary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: Space.xs)

            if let hint = entry.subtleDetailHint {
                Text(hint)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(isSelected ? AnyShapeStyle(Palette.onAccent.opacity(0.85)) : AnyShapeStyle(.tertiary))
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .padding(.leading, Space.xs + indent)
        .padding(.trailing, Space.sm)
        .frame(height: 24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isSelected ? Palette.accent : Color.clear, in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous))
        .padding(.horizontal, Space.xs)
        .contentShape(Rectangle())
        .help(entry.name)
        .onTapGesture(count: 2) {
            if entry.isDirectory {
                model.setManualMuxBrowserRoot(entry.url)
            }
        }
        .onTapGesture(count: 1) {
            handleBrowserSelection(entry: entry, visibleEntries: visibleEntries)
        }
        .onDrag {
            makeBrowserDragProvider(for: entry, visibleEntries: visibleEntries)
        } preview: {
            let payload = model.manualMuxBrowserSelection.dragPayload(for: entry, visibleEntries: visibleEntries)
            DragBadgePreview(count: payload.urls.count, title: entry.name)
        }
        .contextMenu {
            let payload = model.manualMuxBrowserSelection.dragPayload(for: entry, visibleEntries: visibleEntries)
            let urls = payload.urls
            let suffix = urls.count > 1 ? " (\(urls.count))" : ""

            if payload.kind == nil || payload.kind == .media || entry.isDirectory {
                Button("Add to Video\(suffix)") {
                    onAddFilesToColumn(urls, .video)
                }
                .disabled(model.isRunning)
            }

            if payload.kind == nil || payload.kind == .subtitle || entry.isDirectory {
                ForEach(model.manualMuxColumns.subtitleColumns) { col in
                    let colTitle = model.manualMuxColumns.title(for: .subtitle(col.id))
                    Button("Add to \(colTitle)\(suffix)") {
                        onAddFilesToColumn(urls, .subtitle(col.id))
                    }
                    .disabled(model.isRunning)
                }
            }

            if payload.kind == nil || payload.kind == .attachment || entry.isDirectory || entry.kind == .other {
                Button("Add to Batch Attachments\(suffix)") {
                    onAddAttachments(urls)
                }
                .disabled(model.isRunning)
            }

            Divider()

            if entry.isDirectory {
                Button("Open Folder") {
                    model.setManualMuxBrowserRoot(entry.url)
                }
            }

            Button("Select All Matching Files") {
                model.manualMuxBrowserSelection.selectAll(
                    visibleEntries: visibleEntries,
                    activeFilter: model.manualMuxBrowserFilter
                )
            }

            Button("Reveal in Finder") {
                model.revealInFinder(entry.url.path)
            }
        }
    }

    private func iconColor(for entry: FileBrowserEntry, isSelected: Bool) -> AnyShapeStyle {
        if isSelected { return AnyShapeStyle(Palette.onAccent) }
        switch entry.kind {
        case .folder: return AnyShapeStyle(Palette.accentText)
        case .subtitle: return AnyShapeStyle(Surfaces.statusRunning)
        case .attachment: return AnyShapeStyle(Surfaces.statusWarning)
        case .media: return AnyShapeStyle(.secondary)
        case .other: return AnyShapeStyle(.tertiary)
        }
    }

    private func handleBrowserSelection(entry: FileBrowserEntry, visibleEntries: [FileBrowserEntry]) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift) {
            model.manualMuxBrowserSelection.shiftClick(entry, visibleEntries: visibleEntries)
        } else if flags.contains(.command) {
            model.manualMuxBrowserSelection.commandClick(entry)
        } else {
            model.manualMuxBrowserSelection.plainClick(entry)
        }
    }

    private func makeBrowserDragProvider(for entry: FileBrowserEntry, visibleEntries: [FileBrowserEntry]) -> NSItemProvider {
        let payload = model.manualMuxBrowserSelection.dragPayload(for: entry, visibleEntries: visibleEntries)
        dragCoordinator.beginBrowserDrag(urls: payload.urls, kind: payload.kind)

        let transfer = ManualMuxDragTransfer(
            filePaths: payload.urls.map(\.path),
            itemKind: payload.kind
        )
        let provider = NSItemProvider()
        if let data = try? JSONEncoder().encode(transfer) {
            provider.registerDataRepresentation(forTypeIdentifier: UTType.json.identifier, visibility: .all) { completion in
                completion(data, nil)
                return nil
            }
        }
        return provider
    }
}

// MARK: - Paired Row & Cells for Manual Mux

private struct ManualMuxPairedRowView: View {
    @Environment(AppModel.self) private var model

    let row: ManualMuxPairRow
    let job: MuxJob?
    let dataColumns: [ManualMuxColumnID]
    let colWidths: [CGFloat]
    let indexGutterWidth: CGFloat
    let statusColWidth: CGFloat
    let rowHeight: CGFloat
    let dragCoordinator: ManualMuxDragCoordinator
    let onSelectCell: (ManualMuxColumnID, ManualBatchCell?) -> Void
    let onSelectRow: () -> Void
    let onPointerReorderChanged: (ManualMuxColumnID, ManualBatchCell, CGFloat) -> Void
    let onPointerReorderEnded: (ManualMuxColumnID) -> Void

    @State private var isHovered = false

    var body: some View {
        let isSelectedRow = model.selectedManualMuxRowIndex == row.index

        HStack(spacing: 0) {
            Text("#\(row.index + 1)")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(isSelectedRow ? Palette.accentText : .secondary)
                .frame(width: indexGutterWidth, height: rowHeight, alignment: .center)
                .contentShape(Rectangle())
                .onTapGesture(perform: onSelectRow)
                .help("Mux Row #\(row.index + 1)")

            ForEach(Array(dataColumns.enumerated()), id: \.offset) { idx, column in
                let width = colWidths.indices.contains(idx) ? colWidths[idx] : 160
                let cell = cellFor(column: column)

                ManualMuxPairingCellView(
                    column: column,
                    rowIndex: row.index,
                    cell: cell,
                    job: job,
                    rowHeight: rowHeight,
                    isSelectedCell: isCellSelected(column: column, cell: cell),
                    dragCoordinator: dragCoordinator,
                    onSelectCell: { onSelectCell(column, cell) },
                    onPointerReorderChanged: { c, y in onPointerReorderChanged(column, c, y) },
                    onPointerReorderEnded: { onPointerReorderEnded(column) }
                )
                .frame(width: width, height: rowHeight)

                if idx < dataColumns.count - 1 {
                    Rectangle()
                        .fill(Surfaces.hairline)
                        .frame(width: 1, height: rowHeight)
                }
            }

            ManualMuxRowStatusCell(row: row, job: job)
                .frame(width: statusColWidth, height: rowHeight, alignment: .center)
                .contentShape(Rectangle())
                .onTapGesture(perform: onSelectRow)
        }
        .background(rowBackground(isSelected: isSelectedRow, isHovered: isHovered))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Surfaces.hairline.opacity(0.45))
                .frame(height: 1)
        }
        .onHover { hovering in
            if isHovered != hovering {
                isHovered = hovering
            }
        }
    }

    private func cellFor(column: ManualMuxColumnID) -> ManualBatchCell? {
        switch column {
        case .video: row.videoCell
        case let .subtitle(id): row.subtitleCell(for: id)
        }
    }

    private func isCellSelected(column: ManualMuxColumnID, cell: ManualBatchCell?) -> Bool {
        guard let cell, model.selectedManualMuxColumn == column else { return false }
        return model.selectedManualMuxCellIDs.contains(cell.id)
    }

    private func rowBackground(isSelected: Bool, isHovered: Bool) -> Color {
        if isSelected {
            return Palette.accent.opacity(0.14)
        }
        if isHovered {
            return Surfaces.cardHover
        }
        return row.index.isMultiple(of: 2) ? Color.clear : Surfaces.card
    }
}

private struct ManualMuxPairingCellView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager

    let column: ManualMuxColumnID
    let rowIndex: Int
    let cell: ManualBatchCell?
    let job: MuxJob?
    let rowHeight: CGFloat
    let isSelectedCell: Bool
    let dragCoordinator: ManualMuxDragCoordinator
    let onSelectCell: () -> Void
    let onPointerReorderChanged: (ManualBatchCell, CGFloat) -> Void
    let onPointerReorderEnded: () -> Void

    @State private var isHovered = false

    private var columnTitle: String {
        model.manualMuxColumns.title(for: column)
    }

    var body: some View {
        Group {
            if let cell, let url = cell.url {
                filledCellView(cell: cell, url: url)
            } else if let cell, cell.isBlankSlot {
                blankSlotView(cell: cell)
            } else {
                missingTrailingSlotView
            }
        }
        .frame(maxWidth: .infinity, minHeight: rowHeight, maxHeight: rowHeight, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture(perform: onSelectCell)
        .onHover { hovering in
            if isHovered != hovering {
                isHovered = hovering
            }
        }
    }

    private func filledCellView(cell: ManualBatchCell, url: URL) -> some View {
        let colCount = model.manualMuxColumns.cells(in: column).count
        let isDraggingThis = dragCoordinator.isCellBeingReordered(column: column, cellID: cell.id)

        return HStack(spacing: Space.xs) {
            Image(systemName: "line.3.horizontal")
                .font(.caption2)
                .foregroundStyle(isHovered || isDraggingThis ? .secondary : .tertiary)
                .frame(width: 12)

            Text(url.lastPathComponent)
                .font(.callout)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 2)

            if isHovered && !model.isRunning && !dragCoordinator.isAnyDragActive {
                Button {
                    model.manualMuxRemoveCell(in: column, at: rowIndex, undoManager: undoManager)
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .hoverDescription("Remove this item from \(columnTitle)")
            }
        }
        .padding(.horizontal, Space.sm)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(isDraggingThis ? 0.45 : 1.0)
        .overlay {
            if isSelectedCell {
                RoundedRectangle(cornerRadius: Radius.xs, style: .continuous)
                    .strokeBorder(Palette.accent, lineWidth: 1)
                    .padding(2)
            }
        }
        .contentShape(Rectangle())
        .help(url.lastPathComponent)
        .gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .named("muxPairingRowsScroll"))
                .onChanged { value in
                    onPointerReorderChanged(cell, value.location.y)
                }
                .onEnded { _ in
                    onPointerReorderEnded()
                }
        )
        .contextMenu {
            Button("Move Up") {
                model.manualMuxMoveUp(in: column, at: rowIndex, undoManager: undoManager)
            }
            .disabled(model.isRunning || rowIndex == 0)

            Button("Move Down") {
                model.manualMuxMoveDown(in: column, at: rowIndex, undoManager: undoManager)
            }
            .disabled(model.isRunning || rowIndex + 1 >= colCount)

            Button("Insert Blank Slot Above") {
                model.manualMuxInsertBlankSlot(in: column, at: rowIndex, undoManager: undoManager)
            }
            .disabled(model.isRunning)

            Button("Insert Blank Slot Below") {
                model.manualMuxInsertBlankSlot(in: column, at: rowIndex + 1, undoManager: undoManager)
            }
            .disabled(model.isRunning)

            Divider()

            Button("Replace File…") {
                model.manualMuxChooseFileForCell(in: column, at: rowIndex, undoManager: undoManager)
            }
            .disabled(model.isRunning)

            Button("Remove from \(columnTitle)", role: .destructive) {
                if isSelectedCell && model.selectedManualMuxCellIDs.count > 1 {
                    model.manualMuxRemoveSelectedCells(undoManager: undoManager)
                } else {
                    model.manualMuxRemoveCell(in: column, at: rowIndex, undoManager: undoManager)
                }
            }
            .disabled(model.isRunning)

            Divider()

            Button("Reveal in Finder") {
                model.revealInFinder(url.path)
            }

            if let job, let firstWarn = job.warnings.first {
                Button("Jump to Warning in Log") {
                    model.selectedManualMuxRowIndex = rowIndex
                    model.jumpToMuxWarning(firstWarn, in: job)
                }
            }

            if let job, job.isRunnable(hasBatchAttachments: !model.manualMuxAttachments.isEmpty) && (job.status == .failed || job.status == .warned || job.status == .cancelled) {
                Button("Retry Row #\(rowIndex + 1)") {
                    job.resetForRetry()
                    model.startManualMuxQueue()
                }
            }

            if let job, let mkv = job.mergedFilepath {
                Button("Reveal Muxed MKV in Finder") {
                    model.revealInFinder(mkv)
                }
            }
        }
    }

    private func blankSlotView(cell: ManualBatchCell) -> some View {
        let colCount = model.manualMuxColumns.cells(in: column).count
        let isDraggingThis = dragCoordinator.isCellBeingReordered(column: column, cellID: cell.id)

        return HStack(spacing: Space.xs) {
            Image(systemName: "rectangle.dashed")
                .font(.caption2)
                .foregroundStyle(Surfaces.statusWarning)
            Text("Blank Slot")
                .font(.caption)
                .foregroundStyle(Surfaces.statusWarning)
                .lineLimit(1)
            Spacer(minLength: 0)
            if isHovered && !model.isRunning && !dragCoordinator.isAnyDragActive {
                Button {
                    model.manualMuxRemoveCell(in: column, at: rowIndex, undoManager: undoManager)
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                }
                .buttonStyle(.plain)
                .hoverDescription("Remove blank alignment slot")
            }
        }
        .padding(.horizontal, Space.sm)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(isDraggingThis ? 0.45 : 1.0)
        .background(
            Surfaces.statusWarning.opacity(0.06),
            in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Radius.xs, style: .continuous)
                .strokeBorder(
                    isSelectedCell ? Palette.accent : Surfaces.statusWarning.opacity(0.45),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                )
        )
        .padding(.horizontal, Space.xs)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .help("Blank alignment slot — drop a file here or right-click to choose or remove")
        .gesture(
            DragGesture(minimumDistance: 4, coordinateSpace: .named("muxPairingRowsScroll"))
                .onChanged { value in
                    onPointerReorderChanged(cell, value.location.y)
                }
                .onEnded { _ in
                    onPointerReorderEnded()
                }
        )
        .contextMenu {
            Button("Choose File…") {
                model.manualMuxChooseFileForCell(in: column, at: rowIndex, undoManager: undoManager)
            }
            .disabled(model.isRunning)

            Button("Move Up") {
                model.manualMuxMoveUp(in: column, at: rowIndex, undoManager: undoManager)
            }
            .disabled(model.isRunning || rowIndex == 0)

            Button("Move Down") {
                model.manualMuxMoveDown(in: column, at: rowIndex, undoManager: undoManager)
            }
            .disabled(model.isRunning || rowIndex + 1 >= colCount)

            Divider()

            Button("Remove Blank Slot", role: .destructive) {
                model.manualMuxRemoveCell(in: column, at: rowIndex, undoManager: undoManager)
            }
            .disabled(model.isRunning)
        }
    }

    private var missingTrailingSlotView: some View {
        HStack(spacing: Space.xs) {
            Text("Empty Slot")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.sm)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(
            RoundedRectangle(cornerRadius: Radius.xs, style: .continuous)
                .strokeBorder(
                    Surfaces.statusWarning.opacity(0.35),
                    style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                )
        )
        .padding(.horizontal, Space.xs)
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .help("Empty slot in \(columnTitle) — drop a file here or right-click to choose")
        .contextMenu {
            Button("Choose File…") {
                model.manualMuxChooseFileForCell(in: column, at: rowIndex, undoManager: undoManager)
            }
            .disabled(model.isRunning)

            Button("Insert Blank Slot Here") {
                model.manualMuxInsertBlankSlot(in: column, at: rowIndex, undoManager: undoManager)
            }
            .disabled(model.isRunning)
        }
    }
}

// MARK: - Isolated Column-Level Drop Targets, Incompatible Dimming & Insertion Line

private struct ManualMuxColumnHeaderDimOverlay: View {
    let column: ManualMuxColumnID
    let coordinator: ManualMuxDragCoordinator

    var body: some View {
        if coordinator.isColumnIncompatible(column) {
            Rectangle()
                .fill(.windowBackground.opacity(0.58))
                .allowsHitTesting(false)
        }
    }
}

private struct ManualMuxColumnDropHitTarget: View {
    let column: ManualMuxColumnID
    let width: CGFloat
    let height: CGFloat
    let rowHeight: CGFloat
    let itemCount: Int
    let coordinator: ManualMuxDragCoordinator
    let onCommitDrop: @MainActor ([URL], Int?, Bool) -> Void

    var body: some View {
        Color.clear
            .frame(width: width, height: height)
            .contentShape(Rectangle())
            .onDrop(
                of: [.json, .fileURL],
                delegate: ManualMuxColumnDropDelegate(
                    column: column,
                    rowHeight: rowHeight,
                    itemCount: itemCount,
                    coordinator: coordinator,
                    onCommitDrop: onCommitDrop
                )
            )
    }
}

private struct ManualMuxColumnVisualOverlay: View {
    let column: ManualMuxColumnID
    let width: CGFloat
    let height: CGFloat
    let rowHeight: CGFloat
    let coordinator: ManualMuxDragCoordinator

    var body: some View {
        let isIncompatible = coordinator.isColumnIncompatible(column)
        let isActiveTarget = !isIncompatible && coordinator.dropTargetColumn == column
        let insertSlot = isActiveTarget ? coordinator.dropInsertIndex : nil

        ZStack(alignment: .topLeading) {
            if isActiveTarget && coordinator.reorderColumn == nil {
                Rectangle()
                    .fill(Palette.accent.opacity(0.06))
                    .overlay(
                        Rectangle()
                            .strokeBorder(Palette.accent.opacity(0.55), lineWidth: 1)
                    )
            }

            if isIncompatible {
                Rectangle()
                    .fill(.windowBackground.opacity(0.58))
                    .overlay(
                        Rectangle()
                            .fill(Surfaces.hairline.opacity(0.25))
                    )
            }

            if let slot = insertSlot {
                let lineY = max(0, min(CGFloat(slot) * rowHeight, height - 2))
                VStack(spacing: 0) {
                    if lineY > 0 {
                        Color.clear.frame(height: lineY)
                    }
                    HStack(spacing: 0) {
                        Circle()
                            .fill(Palette.accent)
                            .frame(width: 8, height: 8)
                        Rectangle()
                            .fill(Palette.accent)
                            .frame(height: 2)
                    }
                    .padding(.horizontal, Space.xs)
                    Spacer(minLength: 0)
                }
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .allowsHitTesting(false)
    }
}

private struct ManualMuxColumnDropDelegate: DropDelegate {
    let column: ManualMuxColumnID
    let rowHeight: CGFloat
    let itemCount: Int
    let coordinator: ManualMuxDragCoordinator
    let onCommitDrop: @MainActor ([URL], Int?, Bool) -> Void

    private func computeSlotIndex(for location: CGPoint) -> Int {
        let raw = Int((location.y / rowHeight).rounded())
        return max(0, min(raw, itemCount))
    }

    func validateDrop(info: DropInfo) -> Bool {
        if coordinator.isColumnIncompatible(column) {
            return false
        }
        return info.hasItemsConforming(to: [.json, .fileURL])
    }

    func dropEntered(info: DropInfo) {
        guard !coordinator.isColumnIncompatible(column) else { return }
        coordinator.updateDropTarget(column: column, index: computeSlotIndex(for: info.location))
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if coordinator.isColumnIncompatible(column) {
            if coordinator.dropTargetColumn == column {
                coordinator.updateDropTarget(column: nil, index: nil)
            }
            return DropProposal(operation: .forbidden)
        }
        coordinator.updateDropTarget(column: column, index: computeSlotIndex(for: info.location))
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        if coordinator.dropTargetColumn == column {
            coordinator.updateDropTarget(column: nil, index: nil)
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        if coordinator.isColumnIncompatible(column) {
            coordinator.endAllDrags()
            return false
        }

        let targetSlot = computeSlotIndex(for: info.location)
        let insertionIndex: Int? = targetSlot >= itemCount ? nil : targetSlot

        if let localURLs = coordinator.consumeBrowserDragURLs() {
            onCommitDrop(localURLs, insertionIndex, true)
            return true
        }

        coordinator.endAllDrags()

        let jsonProviders = info.itemProviders(for: [.json])
        if let jsonProvider = jsonProviders.first {
            let commit = onCommitDrop
            let targetColumn = column
            jsonProvider.loadDataRepresentation(forTypeIdentifier: UTType.json.identifier) { data, _ in
                guard let data,
                      let transfer = try? JSONDecoder().decode(ManualMuxDragTransfer.self, from: data),
                      transfer.sushiManualMuxTransfer else { return }
                if let kind = transfer.itemKind, !kind.acceptsMuxColumn(targetColumn) {
                    return
                }
                let urls = transfer.filePaths.map { URL(fileURLWithPath: $0) }
                Task { @MainActor in
                    commit(urls, insertionIndex, true)
                }
            }
            return true
        }

        let urlProviders = info.itemProviders(for: [.fileURL])
        let commit = onCommitDrop
        return DroppedFileURLLoader.load(from: urlProviders) { urls in
            commit(urls, insertionIndex, true)
        }
    }
}

// MARK: - Per-Row Status Badge & Empty Column Placeholder

private struct ManualMuxRowStatusCell: View {
    let row: ManualMuxPairRow
    let job: MuxJob?

    var body: some View {
        let info = statusInfo
        Label(info.label, systemImage: info.symbol)
            .font(.caption2.weight(.medium))
            .foregroundStyle(info.color)
            .lineLimit(1)
            .padding(.horizontal, Space.xs)
            .padding(.vertical, 2)
            .background(info.color.opacity(0.14), in: Capsule())
            .hoverDescription(info.help)
    }

    private var statusInfo: (label: String, symbol: String, color: Color, help: String) {
        if !row.isReady {
            return (
                "Incomplete",
                "exclamationmark.circle",
                Surfaces.statusWarning,
                "Add a Video and at least one Subtitle or Batch Attachment — incomplete rows are skipped"
            )
        }
        guard let job else {
            return ("Ready", "circle", .secondary, "Row is ready for additive MKV muxing")
        }
        switch job.status {
        case .pending:
            return ("Ready", "circle", .secondary, "Row is ready for additive MKV muxing")
        case .running:
            return ("Running", "arrow.trianglehead.2.clockwise", Surfaces.statusRunning, job.stageDetail.isEmpty ? "Muxing…" : job.stageDetail)
        case .succeeded:
            return ("Success", "checkmark.circle.fill", Surfaces.statusSuccess, "Muxed cleanly into Merged Files")
        case .warned:
            return ("Warning", "exclamationmark.triangle.fill", Surfaces.statusWarning, job.warningBannerSummary ?? "Completed with warnings")
        case .failed:
            return ("Failed", "xmark.octagon.fill", Surfaces.statusError, job.errorMessage ?? "Mux failed")
        case .cancelled:
            return ("Cancelled", "slash.circle", .secondary, "Cancelled")
        }
    }
}

private struct ManualMuxEmptyColumnPlaceholder: View {
    let title: String
    let symbol: String
    let prompt: String
    let onAdd: () -> Void

    var body: some View {
        VStack(spacing: Space.sm) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.secondary)
            Text(prompt)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button("Add Files…", action: onAdd)
                .controlSize(.mini)
                .hoverDescription("Choose files or folders to add to \(title)")
        }
        .padding(Space.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Surfaces.dropZone)
        .overlay(
            RoundedRectangle(cornerRadius: Radius.sm, style: .continuous)
                .strokeBorder(
                    Surfaces.hairline,
                    style: StrokeStyle(lineWidth: 1, dash: [6, 4])
                )
                .padding(Space.sm)
        )
    }
}
