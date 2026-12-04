import AppKit
import SwiftUI
import SushiGSKit
import UniformTypeIdentifiers

struct AutoMuxView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.undoManager) private var undoManager

    @State private var isDropVideoTargeted = false
    @State private var isStage2DropTargeted = false
    @State private var editingTrackPopoverID: UUID?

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

            if !model.isAutoMuxInQueueStage {
                autoMuxIntakeView
                    .gridArea("automux-intake", inset: Space.margin)
            } else {
                VStack(alignment: .leading, spacing: Space.md) {
                    VStack(alignment: .leading, spacing: Space.sm) {
                        autoMuxActionBar
                            .gridProbe("automuxHeader", area: "automux")

                        autoMuxTransportBar
                            .gridProbe("automuxTransport", area: "automux")

                        BatchAttachmentsStrip(
                            attachments: model.autoMuxAttachments,
                            isDisabled: model.isRunning,
                            onAddFiles: { model.pickAutoMuxAttachmentFiles() },
                            onAddFolder: { model.pickAutoMuxAttachmentFolder() },
                            onDropURLs: { urls in model.addAutoMuxAttachments(urls) },
                            onRemove: { url in model.removeAutoMuxAttachment(url) },
                            onClear: { model.clearAutoMuxAttachments() }
                        )
                        .gridProbe("automuxAttachments", area: "automux")
                    }
                    .padding(.horizontal, Space.margin)
                    .padding(.top, model.dependencies.shouldShowMissingMKVMergeWarning ? 0 : Space.md)

                    VStack(spacing: 0) {
                        queueListSection
                            .frame(minHeight: 168, maxHeight: 256)
                        Divider()
                        selectedJobEditor
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
                .overlay {
                    if isStage2DropTargeted {
                        RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                            .strokeBorder(Palette.accent, lineWidth: 2)
                            .padding(Space.xs)
                            .allowsHitTesting(false)
                    }
                }
                .onDrop(of: [.fileURL], isTargeted: $isStage2DropTargeted) { providers in
                    DroppedFileURLLoader.load(from: providers) { urls in
                        model.handleAutoMuxStage2Drop(urls)
                    }
                }
                .gridArea("automux", inset: Space.margin)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
        .confirmationDialog(
            "Clear Auto Mux?",
            isPresented: $model.showClearAutoMuxConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear Queue", role: .destructive) {
                model.clearAutoMuxQueue()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Queued videos, paired subtitles, and Batch Attachments will be cleared, returning to intake. Your files on disk will not be modified.")
        }
    }

    // MARK: - Stage 1: Intake View

    private var autoMuxIntakeView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xl) {
                HStack(alignment: .top, spacing: Space.lg) {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                            Image(systemName: "film.stack")
                                .font(.title2)
                                .foregroundStyle(Palette.accent)
                            Text(intakeHeadline)
                                .font(.title2.weight(.semibold))
                        }
                        Text("Additively mux subtitles and batch font attachments into new MKVs without retiming or replacing existing tracks.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: Space.sm)

                    Button {
                        model.addAutoMuxSubtitleTrack()
                    } label: {
                        Label("Add Subtitle Track", systemImage: "plus.circle")
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(model.isRunning)
                    .hoverDescription("Add an optional additional subtitle track slot (e.g. Signs & Songs or a second language)")
                }
                .gridProbe("muxIntakeTitle", area: "automux-intake")

                // Row of primary cards (Video Media Folder + Subtitle Track 1 Folder) and any added Track 2+ cards
                VStack(alignment: .leading, spacing: Space.lg) {
                    HStack(alignment: .top, spacing: Space.lg) {
                        AutoMuxVideoIntakeCard(
                            isReady: model.hasStagedAutoMuxVideos,
                            folderURL: model.autoMuxVideoFolder,
                            itemCount: model.autoMuxStagedVideos.count,
                            isTargeted: $isDropVideoTargeted,
                            onChoose: { model.pickAutoMuxVideoFolder(replaceExisting: true) },
                            onDrop: { urls in model.stageAutoMuxVideos(urls, replaceExisting: true) },
                            onClear: { model.clearAutoMuxVideoIntake() }
                        )

                        if !model.autoMuxSubtitleSlots.isEmpty {
                            AutoMuxSubtitleIntakeCard(
                                trackNumber: 1,
                                slot: subtitleSlotBinding(at: 0),
                                canRemoveTrack: false,
                                onChoose: { model.pickAutoMuxSubtitleFolder(trackIndex: 0, replaceExisting: true) },
                                onDrop: { urls in model.stageAutoMuxSubtitles(urls, trackIndex: 0, replaceExisting: true) },
                                onClear: { model.clearAutoMuxSubtitleIntake(at: 0) },
                                onRemoveTrack: {}
                            )
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)

                    if model.autoMuxSubtitleSlots.count > 1 {
                        let extraIndices = Array(1..<model.autoMuxSubtitleSlots.count)
                        let columns = [
                            GridItem(.flexible(), spacing: Space.lg, alignment: .top),
                            GridItem(.flexible(), spacing: Space.lg, alignment: .top),
                        ]
                        LazyVGrid(columns: columns, alignment: .leading, spacing: Space.lg) {
                            ForEach(extraIndices, id: \.self) { idx in
                                AutoMuxSubtitleIntakeCard(
                                    trackNumber: idx + 1,
                                    slot: subtitleSlotBinding(at: idx),
                                    canRemoveTrack: true,
                                    onChoose: { model.pickAutoMuxSubtitleFolder(trackIndex: idx, replaceExisting: true) },
                                    onDrop: { urls in model.stageAutoMuxSubtitles(urls, trackIndex: idx, replaceExisting: true) },
                                    onClear: { model.clearAutoMuxSubtitleIntake(at: idx) },
                                    onRemoveTrack: { model.removeAutoMuxSubtitleTrack(at: idx) }
                                )
                            }
                        }
                    }
                }
                .gridProbe("muxIntakeCards", area: "automux-intake")

                BatchAttachmentsCard(
                    attachments: model.autoMuxAttachments,
                    isDisabled: model.isRunning,
                    onAddFiles: { model.pickAutoMuxAttachmentFiles() },
                    onAddFolder: { model.pickAutoMuxAttachmentFolder() },
                    onDropURLs: { urls in model.addAutoMuxAttachments(urls) },
                    onRemove: { url in model.removeAutoMuxAttachment(url) },
                    onClear: { model.clearAutoMuxAttachments() }
                )
                .gridProbe("muxIntakeAttachments", area: "automux-intake")

                HStack(spacing: Space.md) {
                    if model.hasAnyStagedAutoMuxInput {
                        Button {
                            model.continueToAutoMuxQueue()
                        } label: {
                            Label("Continue to Queue", systemImage: "arrow.right.circle")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .hoverDescription("Open the Auto Mux pairing queue now (supports Video + Attachments-only or partial selections)")
                    } else {
                        Button("Continue to Queue", systemImage: "arrow.right.circle") {
                            model.continueToAutoMuxQueue()
                        }
                        .controlSize(.small)
                        .hoverDescription("Open the Auto Mux queue with a blank editable row, or populate from staged folders")
                    }

                    if model.hasAnyStagedAutoMuxInput {
                        Button("Start Over", systemImage: "arrow.counterclockwise") {
                            model.clearAutoMuxQueue()
                        }
                        .controlSize(.small)
                        .hoverDescription("Clear staged folders, extra subtitle tracks, and Batch Attachments")
                    }

                    Spacer()

                    if let waiting = intakeWaitingStatus {
                        Label(waiting, systemImage: "clock")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .gridProbe("muxIntakeFooter", area: "automux-intake")
            }
            .padding(Space.margin)
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
    }

    private func subtitleSlotBinding(at index: Int) -> Binding<AutoMuxSubtitleSlot> {
        Binding(
            get: {
                guard model.autoMuxSubtitleSlots.indices.contains(index) else {
                    return AutoMuxSubtitleSlot()
                }
                return model.autoMuxSubtitleSlots[index]
            },
            set: { newValue in
                guard model.autoMuxSubtitleSlots.indices.contains(index) else { return }
                model.autoMuxSubtitleSlots[index] = newValue
            }
        )
    }

    private var intakeHeadline: String {
        if model.hasStagedAutoMuxVideos && !model.autoMuxAttachments.isEmpty && model.autoMuxSubtitleSlots.allSatisfy({ !$0.isReady }) {
            return "Videos & Batch Attachments Ready"
        }
        let readyCount = (model.hasStagedAutoMuxVideos ? 1 : 0) + model.autoMuxSubtitleSlots.filter(\.isReady).count
        let totalCount = 1 + model.autoMuxSubtitleSlots.count
        if readyCount == 0 {
            return "Drop Video & Subtitle Folders"
        }
        if !model.hasStagedAutoMuxVideos {
            return "\(readyCount) of \(totalCount) Ready — Add Video Media Folder"
        }
        if let missingIdx = model.autoMuxSubtitleSlots.firstIndex(where: { !$0.isReady }) {
            return "\(readyCount) of \(totalCount) Ready — Add Subtitle Track \(missingIdx + 1) Folder"
        }
        return "Ready to Mux"
    }

    private var intakeWaitingStatus: String? {
        if model.hasStagedAutoMuxVideos && !model.autoMuxAttachments.isEmpty && model.autoMuxSubtitleSlots.allSatisfy({ !$0.isReady }) {
            return "Click Continue to Queue for Attachments-only muxing, or add a Subtitle folder…"
        }
        let readyCount = (model.hasStagedAutoMuxVideos ? 1 : 0) + model.autoMuxSubtitleSlots.filter(\.isReady).count
        let totalCount = 1 + model.autoMuxSubtitleSlots.count
        guard readyCount > 0, readyCount < totalCount else { return nil }
        if !model.hasStagedAutoMuxVideos {
            return "Waiting for Video Media Folder…"
        }
        if let missingIdx = model.autoMuxSubtitleSlots.firstIndex(where: { !$0.isReady }) {
            return "Waiting for Subtitle Track \(missingIdx + 1) Folder…"
        }
        return nil
    }

    // MARK: - Stage 2: Header Bars

    private var autoMuxActionBar: some View {
        HStack(spacing: Space.sm) {
            Button("Add Video Folder", systemImage: "folder.badge.plus") {
                model.pickAutoMuxVideoFolder(replaceExisting: false)
            }
            .controlSize(.small)
            .fixedSize()
            .disabled(model.isRunning)
            .hoverDescription("Choose a Video Media Folder to append and re-pair episodes")

            if model.autoMuxSubtitleSlots.count == 1 {
                Button("Add Subtitle Folder", systemImage: "captions.bubble") {
                    model.pickAutoMuxSubtitleFolder(trackIndex: 0, replaceExisting: false)
                }
                .controlSize(.small)
                .fixedSize()
                .disabled(model.isRunning)
                .hoverDescription("Choose a Subtitle Folder for Subtitle Track 1")
            } else {
                Menu {
                    ForEach(Array(model.autoMuxSubtitleSlots.enumerated()), id: \.element.id) { idx, slot in
                        Button("Subtitle Track \(idx + 1) (\(slot.config.summaryBadge))…") {
                            model.pickAutoMuxSubtitleFolder(trackIndex: idx, replaceExisting: false)
                        }
                    }
                    Divider()
                    Button("Add New Subtitle Track…") {
                        let newIdx = model.addAutoMuxSubtitleTrack()
                        model.pickAutoMuxSubtitleFolder(trackIndex: newIdx, replaceExisting: true)
                    }
                } label: {
                    Label("Add Subtitle Folder", systemImage: "captions.bubble")
                }
                .controlSize(.small)
                .fixedSize()
                .disabled(model.isRunning)
                .hoverDescription("Choose a subtitle folder for an existing or new subtitle track")
            }

            Button {
                model.addAutoMuxSubtitleTrack()
            } label: {
                Label("Add Subtitle Track", systemImage: "plus.circle")
            }
            .controlSize(.small)
            .fixedSize()
            .disabled(model.isRunning)
            .hoverDescription("Append an optional additional subtitle track (e.g. Signs & Songs)")

            Spacer(minLength: Space.sm)

            // Compact per-track metadata editor chips — trailing-aligned when they fit, scrollable when many tracks exist.
            ViewThatFits(in: .horizontal) {
                trackMetadataChipsRow
                    .fixedSize(horizontal: true, vertical: false)
                ScrollView(.horizontal, showsIndicators: false) {
                    trackMetadataChipsRow
                }
            }
        }
    }

    private var trackMetadataChipsRow: some View {
        HStack(spacing: Space.xs) {
            ForEach(Array(model.autoMuxSubtitleSlots.enumerated()), id: \.element.id) { idx, slot in
                Button {
                    editingTrackPopoverID = slot.id
                } label: {
                    Label("T\(idx + 1): \(slot.config.summaryBadge)", systemImage: "tag")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .padding(.horizontal, Space.sm)
                        .padding(.vertical, Space.xs)
                        .background(Surfaces.card, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(Surfaces.hairline, lineWidth: 1)
                        )
                }
                .buttonStyle(.plain)
                .popover(
                    isPresented: Binding(
                        get: { editingTrackPopoverID == slot.id },
                        set: { if !$0 { editingTrackPopoverID = nil } }
                    ),
                    arrowEdge: .bottom
                ) {
                    MuxTrackMetadataPopover(
                        trackTitle: "Subtitle Track \(idx + 1)",
                        config: Binding(
                            get: {
                                model.autoMuxSubtitleSlots.indices.contains(idx)
                                    ? model.autoMuxSubtitleSlots[idx].config
                                    : slot.config
                            },
                            set: { updated in
                                guard model.autoMuxSubtitleSlots.indices.contains(idx) else { return }
                                model.autoMuxSubtitleSlots[idx].config = updated
                            }
                        ),
                        canRemoveTrack: idx > 0 && !model.isRunning,
                        onRemoveTrack: { model.removeAutoMuxSubtitleTrack(at: idx) }
                    )
                }
                .hoverDescription("Edit Language, Default, Forced, and Track Name for Subtitle Track \(idx + 1)")
            }
        }
    }

    private var autoMuxTransportBar: some View {
        let hasAtt = !model.autoMuxAttachments.isEmpty
        let hasRunnable = model.autoMuxJobs.contains { $0.isRunnable(hasBatchAttachments: hasAtt) }
        let hasFlagged = model.autoMuxJobs.contains {
            $0.isRunnable(hasBatchAttachments: hasAtt) && ($0.status == .failed || $0.status == .warned || $0.status == .cancelled)
        }

        return HStack(spacing: Space.sm) {
            if model.unverifiedAutoMuxCount > 0 {
                Button {
                    model.verifyAllAutoMuxPairs()
                } label: {
                    Label("Verify All (\(model.unverifiedAutoMuxCount))", systemImage: "checkmark.circle")
                }
                .controlSize(.small)
                .fixedSize()
                .hoverDescription("Confirm all \(model.unverifiedAutoMuxCount) remaining unverified mux pairs")
            } else if !model.autoMuxJobs.isEmpty && hasRunnable {
                let isAttachOnly = hasAtt && model.autoMuxJobs.allSatisfy { !$0.hasAnySubtitle }
                Label(
                    isAttachOnly ? "Attachments-Only Mode Ready" : "All Pairs Verified",
                    systemImage: "checkmark.circle.fill"
                )
                .font(.caption.weight(.medium))
                .foregroundStyle(Surfaces.statusSuccess)
                .hoverDescription(
                    isAttachOnly
                        ? "Videos will be muxed with Batch Attachments only (existing tracks preserved)"
                        : "Every paired video in this Auto Mux queue has been verified"
                )
            }

            Spacer(minLength: Space.sm)

            Menu {
                Button("Add Empty Row") { model.addEmptyAutoMuxRow() }
                    .disabled(model.isRunning)
                if hasFlagged {
                    Button("Retry Failed") { model.retryAutoMuxFailedOrWarned() }
                        .disabled(model.isRunning)
                }
                Divider()
                Button("Back to Intake Setup") { model.isAutoMuxInQueueStage = false }
                    .disabled(model.isRunning)
            } label: {
                Label("Actions", systemImage: "ellipsis.circle")
            }
            .controlSize(.small)
            .fixedSize()
            .hoverDescription("Add empty row, retry failed jobs, or return to Stage 1 intake")

            if model.isRunning {
                Button(model.isPaused ? "Resume" : "Pause", systemImage: model.isPaused ? "play.fill" : "pause.fill") {
                    model.togglePauseQueue()
                }
                .controlSize(.small)
                .fixedSize()
                .hoverDescription("Pause or resume Auto Mux after the current file finishes (Option-Command-P)")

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
                        model.retryAutoMuxFailedOrWarned()
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .hoverDescription("Retry failed, warned, or cancelled Auto Mux rows (Shift-Command-R)")
                }

                Button("Clear Queue") {
                    model.requestClearAutoMuxQueue()
                }
                .controlSize(.small)
                .fixedSize()
                .hoverDescription("Clear all Auto Mux jobs and return to intake")

                Button {
                    model.startAutoMuxQueue()
                } label: {
                    Label("Start Mux", systemImage: "play.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .fixedSize()
                .disabled(!model.dependencies.isMKVMergeReady || !hasRunnable)
                .hoverDescription("Start additive MKV muxing for all ready rows (Command-R)")
            }
        }
    }

    // MARK: - Stage 2: Queue List & Selected Editor

    private var queueListSection: some View {
        @Bindable var model = model
        let hasAtt = !model.autoMuxAttachments.isEmpty
        let attCount = model.autoMuxAttachments.count
        let trackCount = model.autoMuxSubtitleSlots.count
        let activeTracks = model.autoMuxActiveSubtitleTrackIndices

        return List(selection: $model.selectedAutoMuxJobIDs) {
            ForEach(model.autoMuxJobs) { job in
                AutoMuxJobRow(
                    job: job,
                    trackCount: trackCount,
                    activeTrackIndices: activeTracks,
                    attachmentCount: attCount,
                    onToggleVerify: { model.toggleAutoMuxVerification(for: job) },
                    onReselectVideo: { model.reselectAutoMuxVideo(for: job) },
                    onRemoveVideo: { model.removeAutoMuxVideo(for: job) },
                    onReselectSubtitle: { idx in model.reselectAutoMuxSubtitle(for: job, trackIndex: idx) },
                    onRemoveSubtitle: { idx in model.removeAutoMuxSubtitle(for: job, trackIndex: idx) },
                    onRemoveRow: { model.removeAutoMuxJob(job, undoManager: undoManager) }
                )
                .tag(job.id)
                .contextMenu {
                    if job.videoURL != nil && job.hasAnySubtitle {
                        Button(job.isVerified ? "Mark Pair Unverified" : "Verify Pair") {
                            model.toggleAutoMuxVerification(for: job)
                        }
                        Divider()
                    }
                    Button(job.videoURL == nil ? "Choose Video File…" : "Reselect Video File…") {
                        model.reselectAutoMuxVideo(for: job)
                    }
                    .disabled(job.status == .running)
                    ForEach(0..<trackCount, id: \.self) { idx in
                        Button(job.subtitleURL(at: idx) == nil ? "Choose Track \(idx + 1) Subtitle…" : "Reselect Track \(idx + 1) Subtitle…") {
                            model.reselectAutoMuxSubtitle(for: job, trackIndex: idx)
                        }
                        .disabled(job.status == .running)
                    }
                    if job.videoURL != nil {
                        Button("Remove Video File") { model.removeAutoMuxVideo(for: job) }
                            .disabled(job.status == .running)
                    }
                    ForEach(0..<trackCount, id: \.self) { idx in
                        if job.subtitleURL(at: idx) != nil {
                            Button("Remove Track \(idx + 1) Subtitle") {
                                model.removeAutoMuxSubtitle(for: job, trackIndex: idx)
                            }
                            .disabled(job.status == .running)
                        }
                    }
                    Divider()
                    if job.isRunnable(hasBatchAttachments: hasAtt) && (job.status == .failed || job.status == .warned || job.status == .cancelled) {
                        Button("Retry Mux") {
                            job.resetForRetry()
                            model.startAutoMuxQueue()
                        }
                    }
                    if let firstWarn = job.warnings.first {
                        Button("Jump to Warning in Log") {
                            model.selectedAutoMuxJobIDs = [job.id]
                            model.jumpToMuxWarning(firstWarn, in: job)
                        }
                    }
                    if let output = job.mergedFilepath {
                        Button("Reveal Muxed MKV in Finder") {
                            model.revealInFinder(output)
                        }
                    }
                    Divider()
                    Button("Remove Row", role: .destructive) {
                        let targets = model.selectedAutoMuxJobIDs.contains(job.id)
                            ? model.selectedAutoMuxJobIDs
                            : [job.id]
                        model.removeAutoMuxJobs(ids: targets, undoManager: undoManager)
                    }
                    .disabled(job.status == .running)
                }
            }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
        .onDeleteCommand {
            guard !model.selectedAutoMuxJobIDs.isEmpty else { return }
            model.removeAutoMuxJobs(ids: model.selectedAutoMuxJobIDs, undoManager: undoManager)
        }
    }

    @ViewBuilder
    private var selectedJobEditor: some View {
        if let job = selectedAutoMuxJob {
            let hasAtt = !model.autoMuxAttachments.isEmpty
            let isRunnable = job.isRunnable(hasBatchAttachments: hasAtt)

            ScrollView {
                VStack(alignment: .leading, spacing: Space.lg) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                        Text("\(job.episodeBadge) · Mux Files & Track Metadata")
                            .font(.headline)

                        if job.videoURL != nil && job.hasAnySubtitle {
                            if job.isVerified {
                                Button {
                                    model.toggleAutoMuxVerification(for: job)
                                } label: {
                                    Label(
                                        job.isAutoVerifiedExactMatch ? "Verified (Exact)" : "Verified",
                                        systemImage: "checkmark.circle.fill"
                                    )
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Surfaces.statusSuccess)
                                }
                                .buttonStyle(.plain)
                                .hoverDescription("Verified mux pairing — click to mark unverified")
                            } else {
                                Label("Unverified Pair", systemImage: "exclamationmark.circle")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(Surfaces.statusWarning)
                                Button("Verify Pair") {
                                    model.markAutoMuxVerified(job)
                                }
                                .controlSize(.small)
                                .hoverDescription("Confirm this video and subtitle pairing is correct")
                            }
                        }

                        Spacer()
                        if !isRunnable && job.status == .pending {
                            Label("Incomplete", systemImage: "exclamationmark.circle")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Surfaces.statusWarning)
                                .padding(.horizontal, Space.sm)
                                .padding(.vertical, Space.xs)
                                .background(Surfaces.statusWarning.opacity(0.14), in: Capsule())
                        } else {
                            JobStatusBadge(status: job.status, successLabel: "Success")
                        }
                    }

                    MuxWarningBannerView(job: job) { warning in
                        model.jumpToMuxWarning(warning, in: job)
                    }

                    if let err = job.errorMessage {
                        ErrorBannerView(message: err) {
                            model.showInspector = true
                            model.logScope = .selectedJob
                        }
                    }

                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Space.md, verticalSpacing: Space.sm) {
                        GridRow {
                            Text("Video File").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                            HStack(spacing: Space.sm) {
                                Text(job.videoURL?.lastPathComponent ?? "No match found")
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .foregroundStyle(job.videoURL == nil ? Surfaces.statusWarning : .primary)
                                    .help(job.videoURL?.path ?? "No matching video file found")
                                Spacer()
                                if job.videoURL != nil {
                                    Button("Remove") { model.removeAutoMuxVideo(for: job) }
                                        .controlSize(.small)
                                        .disabled(job.status == .running)
                                        .hoverDescription("Clear the video file from this row")
                                }
                                Button(job.videoURL == nil ? "Choose File…" : "Reselect…") {
                                    model.reselectAutoMuxVideo(for: job)
                                }
                                .controlSize(.small)
                                .disabled(job.status == .running)
                                .hoverDescription("Choose a video file starting in the selected Video Media Folder")
                            }
                        }

                        ForEach(Array(model.autoMuxSubtitleSlots.enumerated()), id: \.element.id) { idx, slot in
                            let subURL = job.subtitleURL(at: idx)
                            let expectMatch = !slot.stagedFiles.isEmpty
                            GridRow {
                                Text("Subtitle Track \(idx + 1)")
                                    .foregroundStyle(.secondary)
                                HStack(spacing: Space.sm) {
                                    Text(subURL?.lastPathComponent ?? (expectMatch ? "No match found" : "None (optional)"))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .foregroundStyle(subURL == nil ? (expectMatch ? Surfaces.statusWarning : .secondary) : .primary)
                                        .help(subURL?.path ?? "No subtitle assigned to Track \(idx + 1)")

                                    Text(slot.config.summaryBadge)
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, Space.xs)
                                        .padding(.vertical, 2)
                                        .background(Surfaces.cardHover, in: Capsule())

                                    Spacer()
                                    if subURL != nil {
                                        Button("Remove") { model.removeAutoMuxSubtitle(for: job, trackIndex: idx) }
                                            .controlSize(.small)
                                            .disabled(job.status == .running)
                                            .hoverDescription("Remove Subtitle Track \(idx + 1) from this row")
                                    }
                                    Button(subURL == nil ? "Choose File…" : "Reselect…") {
                                        model.reselectAutoMuxSubtitle(for: job, trackIndex: idx)
                                    }
                                    .controlSize(.small)
                                    .disabled(job.status == .running)
                                    .hoverDescription("Choose a subtitle file starting in Subtitle Track \(idx + 1)'s folder")
                                }
                            }
                        }

                        if !model.autoMuxAttachments.isEmpty {
                            GridRow {
                                Text("Batch Attachments")
                                    .foregroundStyle(.secondary)
                                Text("\(model.autoMuxAttachments.count) shared \(model.autoMuxAttachments.count == 1 ? "file" : "files") will be attached (existing duplicates auto-skipped)")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(Space.md)
                    .background(Surfaces.card, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                            .strokeBorder(Surfaces.hairline, lineWidth: 1)
                    )

                    if job.status == .running {
                        VStack(alignment: .leading, spacing: Space.xs) {
                            ProgressView(value: job.progress)
                                .progressViewStyle(.linear)
                            HStack {
                                Text(job.stageDetail.isEmpty ? "Muxing…" : job.stageDetail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Text("\(Int((job.progress * 100).rounded()))%")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }

                    if !job.skippedAttachments.isEmpty {
                        Label(
                            "Skipped \(job.skippedAttachments.count) duplicate attachment(s): \(job.skippedAttachments.joined(separator: ", "))",
                            systemImage: "info.circle"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }

                    if let mkv = job.mergedFilepath {
                        HStack(spacing: Space.md) {
                            Button("Reveal Muxed MKV", systemImage: "film.stack") {
                                model.revealInFinder(mkv)
                            }
                            .controlSize(.small)
                            .hoverDescription("Reveal the newly muxed MKV file in Finder")

                            Text(URL(fileURLWithPath: mkv).lastPathComponent)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(mkv)

                            Spacer()
                        }
                    }
                }
                .padding(Space.margin)
            }
        } else {
            ContentUnavailableView(
                "Select a Video Row",
                systemImage: "film.stack",
                description: Text("Select a row above to inspect paired subtitles, adjust file selections, or reveal muxed MKV outputs.")
            )
        }
    }

    private var selectedAutoMuxJob: MuxJob? {
        guard let first = model.selectedAutoMuxJobIDs.first else { return nil }
        return model.autoMuxJobs.first(where: { $0.id == first })
    }
}

// MARK: - Stage 1 Video & Subtitle Intake Cards

private struct AutoMuxVideoIntakeCard: View {
    let isReady: Bool
    let folderURL: URL?
    let itemCount: Int
    @Binding var isTargeted: Bool
    let onChoose: () -> Void
    let onDrop: @MainActor ([URL]) -> Void
    let onClear: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                Label("Video Media Folder", systemImage: "folder.badge.plus")
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: Space.xs)
                if isReady {
                    readyBadge
                }
            }

            if isReady {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(folderURL?.lastPathComponent ?? "Selected Videos")
                        .font(.title3.weight(.medium))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .help(folderURL?.path ?? "")

                    Label(
                        "\(itemCount) \(itemCount == 1 ? "video file" : "video files")",
                        systemImage: "film"
                    )
                    .font(.callout)
                    .foregroundStyle(itemCount > 0 ? .secondary : Surfaces.statusWarning)

                    if let parent = folderURL?.deletingLastPathComponent().path {
                        Text(parent)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(folderURL?.path ?? "")
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 88, alignment: .topLeading)

                Spacer(minLength: 0)

                HStack(spacing: Space.sm) {
                    Button("Replace…", action: onChoose)
                        .controlSize(.small)
                        .hoverDescription("Choose a different Video Media Folder")
                    Button("Clear", action: onClear)
                        .controlSize(.small)
                        .hoverDescription("Clear the staged Video Media Folder")
                    Spacer(minLength: 0)
                }
            } else {
                VStack(spacing: Space.sm) {
                    Image(systemName: "film")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("Drop a folder or video files (.mkv, .mp4, .webm). Existing tracks and attachments are always preserved.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Choose Folder…", action: onChoose)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .hoverDescription("Choose a Video Media Folder or video files")
                }
                .frame(maxWidth: .infinity, minHeight: 124, maxHeight: .infinity)
            }
        }
        .padding(Space.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(cardFill, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                .strokeBorder(
                    cardBorder,
                    style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: isReady ? [] : [6, 4])
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            DroppedFileURLLoader.load(from: providers, completion: onDrop)
        }
    }

    private var readyBadge: some View {
        Label("Ready", systemImage: "checkmark.circle.fill")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(Surfaces.statusSuccess)
            .padding(.horizontal, Space.xs)
            .padding(.vertical, 2)
            .background(Surfaces.statusSuccess.opacity(0.14), in: Capsule())
            .fixedSize()
    }

    private var cardFill: Color {
        if isTargeted { return Palette.accent.opacity(0.10) }
        if isReady { return Surfaces.statusSuccess.opacity(0.05) }
        return Surfaces.dropZone
    }

    private var cardBorder: Color {
        if isTargeted { return Palette.accent }
        if isReady { return Surfaces.statusSuccess.opacity(0.45) }
        return Surfaces.hairline
    }
}

private struct AutoMuxSubtitleIntakeCard: View {
    let trackNumber: Int
    @Binding var slot: AutoMuxSubtitleSlot
    let canRemoveTrack: Bool
    let onChoose: () -> Void
    let onDrop: @MainActor ([URL]) -> Void
    let onClear: () -> Void
    let onRemoveTrack: () -> Void

    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                Label("Subtitle Track \(trackNumber) Folder", systemImage: "captions.bubble")
                    .font(.headline)
                    .lineLimit(1)
                Spacer(minLength: Space.xs)
                if slot.isReady {
                    Label("Ready", systemImage: "checkmark.circle.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Surfaces.statusSuccess)
                        .padding(.horizontal, Space.xs)
                        .padding(.vertical, 2)
                        .background(Surfaces.statusSuccess.opacity(0.14), in: Capsule())
                        .fixedSize()
                }
                if canRemoveTrack {
                    Button {
                        onRemoveTrack()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .hoverDescription("Remove optional Subtitle Track \(trackNumber)")
                }
            }

            if slot.isReady {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Text(slot.folderURL?.lastPathComponent ?? "Selected Subtitles")
                        .font(.title3.weight(.medium))
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .help(slot.folderURL?.path ?? "")

                    Label(
                        "\(slot.stagedFiles.count) \(slot.stagedFiles.count == 1 ? "subtitle file" : "subtitle files")",
                        systemImage: "captions.bubble"
                    )
                    .font(.callout)
                    .foregroundStyle(slot.stagedFiles.isEmpty ? Surfaces.statusWarning : .secondary)

                    HStack(spacing: Space.sm) {
                        Button("Replace…", action: onChoose)
                            .controlSize(.small)
                            .hoverDescription("Choose a different folder for Subtitle Track \(trackNumber)")
                        Button("Clear", action: onClear)
                            .controlSize(.small)
                            .hoverDescription("Clear Subtitle Track \(trackNumber) files")
                        Spacer(minLength: 0)
                    }
                    .padding(.top, Space.xs)
                }
            } else {
                VStack(spacing: Space.sm) {
                    Image(systemName: "captions.bubble")
                        .font(.title)
                        .foregroundStyle(.secondary)
                    Text("Drop a folder or .ass, .srt, .ssa, .sub, .vtt files")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Choose Folder…", action: onChoose)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .hoverDescription("Choose a Subtitle Folder for Track \(trackNumber)")
                }
                .frame(maxWidth: .infinity, minHeight: 80)
            }

            Divider()

            MuxTrackMetadataInlineControls(config: $slot.config)
        }
        .padding(Space.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(cardFill, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                .strokeBorder(
                    cardBorder,
                    style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: slot.isReady ? [] : [6, 4])
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            DroppedFileURLLoader.load(from: providers, completion: onDrop)
        }
    }

    private var cardFill: Color {
        if isTargeted { return Palette.accent.opacity(0.10) }
        if slot.isReady { return Surfaces.statusSuccess.opacity(0.05) }
        return Surfaces.dropZone
    }

    private var cardBorder: Color {
        if isTargeted { return Palette.accent }
        if slot.isReady { return Surfaces.statusSuccess.opacity(0.45) }
        return Surfaces.hairline
    }
}

// MARK: - Stage 2 Queue Row

private struct AutoMuxJobRow: View {
    let job: MuxJob
    let trackCount: Int
    let activeTrackIndices: [Int]
    let attachmentCount: Int
    let onToggleVerify: () -> Void
    let onReselectVideo: () -> Void
    let onRemoveVideo: () -> Void
    let onReselectSubtitle: (Int) -> Void
    let onRemoveSubtitle: (Int) -> Void
    let onRemoveRow: () -> Void

    private var isRunnable: Bool {
        job.isRunnable(hasBatchAttachments: attachmentCount > 0)
    }

    var body: some View {
        HStack(spacing: Space.sm) {
            Text(job.episodeBadge)
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(.secondary)
                .frame(width: 52, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.xs) {
                    if let video = job.videoURL {
                        Text(video.lastPathComponent)
                            .font(.body)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.primary)
                            .help(video.path)
                    } else {
                        HStack(spacing: Space.xs) {
                            Text("No match found")
                                .font(.body)
                                .foregroundStyle(Surfaces.statusWarning)
                                .lineLimit(1)
                            Button("Choose File…", action: onReselectVideo)
                                .controlSize(.mini)
                                .disabled(job.status == .running)
                                .hoverDescription("Choose a Video file from the Video Media Folder")
                        }
                    }
                }

                HStack(spacing: Space.md) {
                    if activeTrackIndices.isEmpty {
                        if attachmentCount > 0 {
                            Label("Attachments only (\(attachmentCount))", systemImage: "paperclip")
                                .foregroundStyle(Palette.accentText)
                        } else {
                            Text("No subtitles or attachments assigned")
                                .foregroundStyle(Surfaces.statusWarning)
                        }
                    } else {
                        ForEach(activeTrackIndices, id: \.self) { idx in
                            if let sub = job.subtitleURL(at: idx) {
                                Label(
                                    trackCount > 1 ? "T\(idx + 1): \(sub.lastPathComponent)" : sub.lastPathComponent,
                                    systemImage: "captions.bubble"
                                )
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(sub.path)
                            } else {
                                HStack(spacing: Space.xs) {
                                    Text(trackCount > 1 ? "T\(idx + 1): No match found" : "No match found")
                                        .foregroundStyle(Surfaces.statusWarning)
                                    Button("Choose File…") { onReselectSubtitle(idx) }
                                        .controlSize(.mini)
                                        .disabled(job.status == .running)
                                        .hoverDescription("Choose a subtitle for Track \(idx + 1)")
                                }
                            }
                        }
                    }

                    if job.videoURL != nil && job.hasAnySubtitle {
                        if job.isAutoVerifiedExactMatch && job.isVerified {
                            Text("Exact Name")
                                .foregroundStyle(Surfaces.statusSuccess)
                        } else if !job.isVerified {
                            Text(job.matchKind == .titleSimilarity ? "Title Match · Unverified" : "Unverified")
                                .foregroundStyle(Surfaces.statusWarning)
                        }
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }

            Spacer(minLength: Space.sm)

            if job.videoURL != nil && job.hasAnySubtitle {
                verificationControl
            }

            if job.status == .running {
                ProgressView(value: job.progress)
                    .frame(width: 80)
            }

            if job.mergedFilepath != nil {
                Label("MKV", systemImage: "film.stack")
                    .font(.caption)
                    .foregroundStyle(Surfaces.statusSuccess)
            }

            if !isRunnable && job.status == .pending {
                Label("Incomplete", systemImage: "exclamationmark.circle")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Surfaces.statusWarning)
                    .padding(.horizontal, Space.sm)
                    .padding(.vertical, Space.xs)
                    .background(Surfaces.statusWarning.opacity(0.14), in: Capsule())
            } else {
                JobStatusBadge(status: job.status, successLabel: "Success")
            }

            rowActionMenu

            Button(action: onRemoveRow) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(job.status == .running)
            .hoverDescription("Remove this row from Auto Mux")
        }
        .padding(.vertical, Space.xs)
    }

    private var rowActionMenu: some View {
        Menu {
            Button(job.videoURL == nil ? "Choose Video File…" : "Reselect Video File…", action: onReselectVideo)
            ForEach(0..<trackCount, id: \.self) { idx in
                Button(job.subtitleURL(at: idx) == nil ? "Choose Track \(idx + 1) Subtitle…" : "Reselect Track \(idx + 1) Subtitle…") {
                    onReselectSubtitle(idx)
                }
            }
            Divider()
            Button("Remove Video File", action: onRemoveVideo)
                .disabled(job.videoURL == nil)
            ForEach(0..<trackCount, id: \.self) { idx in
                Button("Remove Track \(idx + 1) Subtitle") { onRemoveSubtitle(idx) }
                    .disabled(job.subtitleURL(at: idx) == nil)
            }
            Divider()
            Button("Remove Row", role: .destructive, action: onRemoveRow)
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(job.status == .running)
        .hoverDescription("Reselect or remove video or subtitle files, or remove this row")
    }

    @ViewBuilder
    private var verificationControl: some View {
        if job.isVerified {
            Button(action: onToggleVerify) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(Surfaces.statusSuccess)
            }
            .buttonStyle(.plain)
            .hoverDescription(
                job.isAutoVerifiedExactMatch
                    ? "Verified automatically (exact filename match) — click to mark unverified"
                    : "Verified pair — click to mark unverified"
            )
        } else {
            Button(action: onToggleVerify) {
                Label("Verify", systemImage: "checkmark.circle")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Surfaces.statusWarning)
                    .padding(.horizontal, Space.sm)
                    .padding(.vertical, 2)
                    .background(Surfaces.statusWarning.opacity(0.14), in: Capsule())
            }
            .buttonStyle(.plain)
            .hoverDescription("Unverified pairing — click to confirm this match")
        }
    }
}
