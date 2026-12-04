import AppKit
import Foundation
import SushiGSKit
import UniformTypeIdentifiers

extension AppModel {
    // MARK: - Window Subtitles for Auto Mux & Manual Mux

    var autoMuxWindowSubtitle: String {
        if isRunning && autoMuxJobs.contains(where: { $0.id == activeJobID }) {
            let runnable = autoMuxJobs.filter { $0.isRunnable(hasBatchAttachments: !autoMuxAttachments.isEmpty) }.count
            let done = autoMuxJobs.filter { $0.status == .succeeded || $0.status == .warned }.count
            return isPaused ? "Auto Mux Paused · \(done)/\(max(runnable, 1))" : "Muxing \(done + 1) of \(max(runnable, 1))…"
        }
        if !isAutoMuxInQueueStage {
            let ready = (hasStagedAutoMuxVideos ? 1 : 0) + autoMuxSubtitleSlots.filter(\.isReady).count
            let total = 1 + autoMuxSubtitleSlots.count
            if ready > 0 && ready < total {
                return "Auto Mux Setup · \(ready)/\(total) Folders Ready"
            }
            return "Auto Mux"
        }
        let count = autoMuxJobs.count
        if count == 0 { return "Auto Mux" }
        let attSuffix = autoMuxAttachments.isEmpty ? "" : " · \(autoMuxAttachments.count) \(autoMuxAttachments.count == 1 ? "Attachment" : "Attachments")"
        return "\(count) \(count == 1 ? "Video" : "Videos") Queued\(attSuffix)"
    }

    var manualMuxWindowSubtitle: String {
        let hasAtt = !manualMuxAttachments.isEmpty
        if isRunning && manualMuxJobs.contains(where: { $0.id == activeJobID }) {
            let total = manualMuxJobs.filter { $0.isRunnable(hasBatchAttachments: hasAtt) }.count
            let done = manualMuxJobs.filter { $0.status == .succeeded || $0.status == .warned }.count
            return isPaused ? "Manual Mux Paused · \(done)/\(max(total, 1))" : "Muxing \(done + 1) of \(max(total, 1))…"
        }
        let totalRows = manualMuxColumns.rowCount
        if totalRows == 0 {
            let trackCount = manualMuxColumns.subtitleColumns.count
            return trackCount == 1 ? "Manual Mux" : "Manual Mux · \(trackCount) Subtitle Tracks"
        }
        let ready = manualMuxColumns.readyRowCount(hasBatchAttachments: hasAtt)
        if ready == totalRows {
            return "\(ready) \(ready == 1 ? "Video" : "Videos") Ready"
        }
        return "\(totalRows) Rows · \(ready) Ready"
    }

    // MARK: - Auto Mux Computed Helpers

    var hasStagedAutoMuxVideos: Bool {
        autoMuxVideoFolder != nil || !autoMuxStagedVideos.isEmpty
    }

    var hasAnyStagedAutoMuxInput: Bool {
        hasStagedAutoMuxVideos
            || autoMuxSubtitleSlots.contains(where: \.isReady)
            || !autoMuxAttachments.isEmpty
    }

    var autoMuxAutoTransitionReady: Bool {
        guard !autoMuxStagedVideos.isEmpty else { return false }
        return !autoMuxSubtitleSlots.isEmpty && autoMuxSubtitleSlots.allSatisfy { !$0.stagedFiles.isEmpty }
    }

    var autoMuxActiveSubtitleTrackIndices: [Int] {
        autoMuxSubtitleSlots.indices.filter { idx in
            !autoMuxSubtitleSlots[idx].stagedFiles.isEmpty
                || autoMuxJobs.contains(where: { $0.subtitleURL(at: idx) != nil })
        }
    }

    var effectiveAutoMuxVideoDirectory: URL? {
        if let folder = autoMuxVideoFolder { return folder }
        if let staged = autoMuxStagedVideos.first { return staged.deletingLastPathComponent() }
        if let jobVid = autoMuxJobs.compactMap(\.videoURL).first { return jobVid.deletingLastPathComponent() }
        return nil
    }

    func effectiveAutoMuxSubtitleDirectory(at trackIndex: Int) -> URL? {
        if autoMuxSubtitleSlots.indices.contains(trackIndex) {
            if let folder = autoMuxSubtitleSlots[trackIndex].folderURL { return folder }
            if let staged = autoMuxSubtitleSlots[trackIndex].stagedFiles.first { return staged.deletingLastPathComponent() }
        }
        if let jobSub = autoMuxJobs.compactMap({ $0.subtitleURL(at: trackIndex) }).first {
            return jobSub.deletingLastPathComponent()
        }
        return effectiveAutoMuxVideoDirectory
    }

    var unverifiedAutoMuxCount: Int {
        autoMuxJobs.filter { !$0.isVerified && $0.videoURL != nil && $0.hasAnySubtitle }.count
    }

    var autoMuxNeedsClearConfirmation: Bool {
        isRunning || autoMuxJobs.contains(where: { $0.status == .pending || $0.status == .running })
    }

    // MARK: - Auto Mux Intake, Track Management & Attachments

    private func scanMuxVideoURLs(_ urls: [URL]) -> (videos: [URL], pickedFolder: URL?) {
        var videos: [URL] = []
        var pickedFolder: URL?
        let fm = FileManager.default

        for rawURL in urls {
            let normalized = ((rawURL as NSURL).filePathURL ?? rawURL).standardizedFileURL
            let resolved = normalized.resolvingSymlinksInPath()
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue {
                pickedFolder = normalized
                let scanned = EpisodePairing.scanMediaFiles(in: resolved)
                let onlyVideos = scanned.media.filter { EpisodePairing.videoExtensions.contains($0.pathExtension.lowercased()) }
                videos.append(contentsOf: onlyVideos)
            } else {
                let ext = normalized.pathExtension.lowercased()
                if EpisodePairing.videoExtensions.contains(ext) {
                    videos.append(normalized)
                }
            }
        }
        return (uniqueURLs(videos), pickedFolder)
    }

    private func scanMuxSubtitleURLs(_ urls: [URL]) -> (subtitles: [URL], pickedFolder: URL?) {
        var subs: [URL] = []
        var pickedFolder: URL?
        let fm = FileManager.default

        for rawURL in urls {
            let normalized = ((rawURL as NSURL).filePathURL ?? rawURL).standardizedFileURL
            let resolved = normalized.resolvingSymlinksInPath()
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue {
                pickedFolder = normalized
                let scanned = EpisodePairing.scanMediaFiles(in: resolved)
                subs.append(contentsOf: scanned.subtitles)
            } else {
                let ext = normalized.pathExtension.lowercased()
                if EpisodePairing.subtitleExtensions.contains(ext),
                   !normalized.lastPathComponent.localizedCaseInsensitiveContains(".sushi.") {
                    subs.append(normalized)
                }
            }
        }
        return (uniqueURLs(subs), pickedFolder)
    }

    func stageAutoMuxVideos(_ urls: [URL], replaceExisting: Bool = false) {
        let scanned = scanMuxVideoURLs(urls)
        let inferredFolder = scanned.pickedFolder ?? scanned.videos.first?.deletingLastPathComponent()
        if replaceExisting || !isAutoMuxInQueueStage {
            autoMuxVideoFolder = inferredFolder ?? autoMuxVideoFolder
            autoMuxStagedVideos = uniqueURLs(replaceExisting ? scanned.videos : (isAutoMuxInQueueStage ? autoMuxStagedVideos + scanned.videos : scanned.videos))
        } else {
            if let inferredFolder { autoMuxVideoFolder = inferredFolder }
            autoMuxStagedVideos = uniqueURLs(autoMuxStagedVideos + scanned.videos)
        }

        if isAutoMuxInQueueStage || autoMuxAutoTransitionReady {
            rebuildAutoMuxPairsPreservingVerification()
            isAutoMuxInQueueStage = true
        }
        syncMenuState()
    }

    func stageAutoMuxSubtitles(_ urls: [URL], trackIndex: Int, replaceExisting: Bool = false) {
        while autoMuxSubtitleSlots.count <= trackIndex {
            autoMuxSubtitleSlots.append(
                AutoMuxSubtitleSlot(
                    config: MuxSubtitleTrackConfig(
                        language: "eng",
                        isDefault: autoMuxSubtitleSlots.isEmpty,
                        isForced: false,
                        trackName: ""
                    )
                )
            )
        }

        let scanned = scanMuxSubtitleURLs(urls)
        let inferredFolder = scanned.pickedFolder ?? scanned.subtitles.first?.deletingLastPathComponent()
        if replaceExisting || !isAutoMuxInQueueStage {
            autoMuxSubtitleSlots[trackIndex].folderURL = inferredFolder ?? autoMuxSubtitleSlots[trackIndex].folderURL
            autoMuxSubtitleSlots[trackIndex].stagedFiles = uniqueURLs(
                replaceExisting
                    ? scanned.subtitles
                    : (isAutoMuxInQueueStage ? autoMuxSubtitleSlots[trackIndex].stagedFiles + scanned.subtitles : scanned.subtitles)
            )
        } else {
            if let inferredFolder { autoMuxSubtitleSlots[trackIndex].folderURL = inferredFolder }
            autoMuxSubtitleSlots[trackIndex].stagedFiles = uniqueURLs(autoMuxSubtitleSlots[trackIndex].stagedFiles + scanned.subtitles)
        }

        if isAutoMuxInQueueStage || autoMuxAutoTransitionReady {
            rebuildAutoMuxPairsPreservingVerification()
            isAutoMuxInQueueStage = true
        }
        syncMenuState()
    }

    @discardableResult
    func addAutoMuxSubtitleTrack() -> Int {
        let newSlot = AutoMuxSubtitleSlot(
            config: MuxSubtitleTrackConfig(
                language: "eng",
                isDefault: false,
                isForced: false,
                trackName: ""
            )
        )
        autoMuxSubtitleSlots.append(newSlot)
        for job in autoMuxJobs {
            while job.subtitleURLs.count < autoMuxSubtitleSlots.count {
                job.subtitleURLs.append(nil)
            }
        }
        syncMenuState()
        return autoMuxSubtitleSlots.count - 1
    }

    func removeAutoMuxSubtitleTrack(at index: Int) {
        guard index > 0, autoMuxSubtitleSlots.indices.contains(index), !isRunning else { return }
        autoMuxSubtitleSlots.remove(at: index)
        for job in autoMuxJobs {
            if job.subtitleURLs.indices.contains(index) {
                job.subtitleURLs.remove(at: index)
            }
        }
        if isAutoMuxInQueueStage {
            rebuildAutoMuxPairsPreservingVerification()
        }
        syncMenuState()
    }

    func clearAutoMuxVideoIntake() {
        autoMuxVideoFolder = nil
        autoMuxStagedVideos = []
        syncMenuState()
    }

    func clearAutoMuxSubtitleIntake(at trackIndex: Int) {
        guard autoMuxSubtitleSlots.indices.contains(trackIndex) else { return }
        autoMuxSubtitleSlots[trackIndex].folderURL = nil
        autoMuxSubtitleSlots[trackIndex].stagedFiles = []
        syncMenuState()
    }

    func addAutoMuxAttachments(_ urls: [URL]) {
        guard !isRunning else { return }
        autoMuxAttachments = BatchAttachmentScanner.collectAttachments(from: urls, existing: autoMuxAttachments)
        syncMenuState()
    }

    func removeAutoMuxAttachment(_ url: URL) {
        guard !isRunning else { return }
        autoMuxAttachments.removeAll { $0.standardizedFileURL.path == url.standardizedFileURL.path }
        syncMenuState()
    }

    func clearAutoMuxAttachments() {
        guard !isRunning else { return }
        autoMuxAttachments.removeAll()
        syncMenuState()
    }

    func pickAutoMuxVideoFolder(replaceExisting: Bool = false) {
        let urls = pickMultipleFiles(
            title: "Select Video Media Folder or Files",
            allowedExtensions: Array(EpisodePairing.videoExtensions),
            initialDirectory: effectiveAutoMuxVideoDirectory
        )
        guard !urls.isEmpty else { return }
        sidebar = .autoMux
        stageAutoMuxVideos(urls, replaceExisting: replaceExisting)
    }

    func pickAutoMuxSubtitleFolder(trackIndex: Int = 0, replaceExisting: Bool = false) {
        let urls = pickMultipleFiles(
            title: "Select Subtitle Track \(trackIndex + 1) Folder or Files",
            allowedExtensions: Array(EpisodePairing.subtitleExtensions),
            initialDirectory: effectiveAutoMuxSubtitleDirectory(at: trackIndex)
        )
        guard !urls.isEmpty else { return }
        sidebar = .autoMux
        stageAutoMuxSubtitles(urls, trackIndex: trackIndex, replaceExisting: replaceExisting)
    }

    func pickAutoMuxAttachmentFiles() {
        let urls = pickAttachmentFiles(title: "Add Batch Attachment Files (Fonts or Auxiliary Files)")
        guard !urls.isEmpty else { return }
        sidebar = .autoMux
        addAutoMuxAttachments(urls)
    }

    func pickAutoMuxAttachmentFolder() {
        guard let folder = pickFolder(title: "Add Attachment Folder (Top-Level Files Only)") else { return }
        sidebar = .autoMux
        addAutoMuxAttachments([folder])
    }

    func handleAutoMuxStage2Drop(_ urls: [URL]) {
        guard !isRunning else { return }
        let scannedVideos = scanMuxVideoURLs(urls)
        let scannedSubs = scanMuxSubtitleURLs(urls)

        if !scannedVideos.videos.isEmpty {
            stageAutoMuxVideos(urls, replaceExisting: false)
        }
        if !scannedSubs.subtitles.isEmpty {
            let targetIdx = autoMuxSubtitleSlots.firstIndex(where: { $0.stagedFiles.isEmpty }) ?? 0
            stageAutoMuxSubtitles(urls, trackIndex: targetIdx, replaceExisting: false)
        }
        if scannedVideos.videos.isEmpty && scannedSubs.subtitles.isEmpty {
            addAutoMuxAttachments(urls)
        }
    }

    func continueToAutoMuxQueue() {
        let hasFiles = !autoMuxStagedVideos.isEmpty
            || autoMuxSubtitleSlots.contains(where: { !$0.stagedFiles.isEmpty })
        if hasFiles {
            rebuildAutoMuxPairsPreservingVerification()
            isAutoMuxInQueueStage = true
            syncMenuState()
        } else {
            addEmptyAutoMuxRow()
        }
    }

    func rebuildAutoMuxPairsPreservingVerification() {
        var existingByKey: [String: MuxJob] = [:]
        var existingByVideo: [String: MuxJob] = [:]
        for job in autoMuxJobs {
            let v = job.videoURL?.standardizedFileURL.path ?? ""
            let subKey = job.subtitleURLs.map { $0?.standardizedFileURL.path ?? "" }.joined(separator: ",")
            if !v.isEmpty || !subKey.isEmpty {
                existingByKey["\(v)|\(subKey)"] = job
            }
            if !v.isEmpty {
                existingByVideo[v] = job
            }
        }

        let allVideos = uniqueURLs(autoMuxStagedVideos + autoMuxJobs.compactMap(\.videoURL))
        let trackLists: [[URL]] = autoMuxSubtitleSlots.indices.map { idx in
            uniqueURLs(autoMuxSubtitleSlots[idx].stagedFiles + autoMuxJobs.compactMap { $0.subtitleURL(at: idx) })
        }

        let drafts = EpisodePairing.pairForMux(videos: allVideos, subtitleTrackLists: trackLists)

        let rebuilt: [MuxJob] = drafts.enumerated().map { idx, draft in
            let v = draft.videoFile?.standardizedFileURL.path ?? ""
            let subKey = draft.subtitleFiles.map { $0?.standardizedFileURL.path ?? "" }.joined(separator: ",")
            let badge = draft.episodeKey?.displayBadge ?? String(format: "#%02d", idx + 1)

            if let preserved = existingByKey["\(v)|\(subKey)"] {
                if let keyBadge = draft.episodeKey?.displayBadge {
                    preserved.episodeBadge = keyBadge
                }
                preserved.matchKind = draft.matchKind
                preserved.subtitleURLs = draft.subtitleFiles
                if draft.videoFile == nil {
                    preserved.isVerified = false
                }
                return preserved
            }

            if !v.isEmpty, let preserved = existingByVideo[v] {
                if let keyBadge = draft.episodeKey?.displayBadge {
                    preserved.episodeBadge = keyBadge
                }
                preserved.subtitleURLs = draft.subtitleFiles
                preserved.matchKind = draft.matchKind
                preserved.isVerified = draft.isVerified
                return preserved
            }

            return MuxJob(
                episodeBadge: badge,
                matchKind: draft.matchKind,
                isVerified: draft.isVerified,
                videoURL: draft.videoFile,
                subtitleURLs: draft.subtitleFiles
            )
        }

        autoMuxJobs = rebuilt
        let validIDs = Set(rebuilt.map(\.id))
        selectedAutoMuxJobIDs = selectedAutoMuxJobIDs.intersection(validIDs)
        if selectedAutoMuxJobIDs.isEmpty, let first = rebuilt.first {
            selectedAutoMuxJobIDs = [first.id]
        }
        syncMenuState()
    }

    func toggleAutoMuxVerification(for job: MuxJob) {
        job.isVerified.toggle()
        syncMenuState()
    }

    func markAutoMuxVerified(_ job: MuxJob) {
        job.isVerified = true
        if let video = job.videoURL {
            let assigned = job.subtitleURLs.compactMap { $0 }
            if assigned.isEmpty || assigned.allSatisfy({ EpisodePairing.isExactFilenameMatch(source: video, target: $0) }) {
                job.matchKind = .exactFilename
            } else {
                job.matchKind = .episodeRegex
            }
        }
        syncMenuState()
    }

    func verifyAllAutoMuxPairs() {
        var changed = 0
        for job in autoMuxJobs where !job.isVerified && job.videoURL != nil && job.hasAnySubtitle {
            job.isVerified = true
            changed += 1
        }
        if changed > 0 {
            statusNotice = "Verified \(changed) mux \(changed == 1 ? "pair" : "pairs")"
        }
        syncMenuState()
    }

    func reselectAutoMuxVideo(for job: MuxJob) {
        guard job.status != .running else { return }
        guard let url = pickSingleFile(
            title: "Choose Video File",
            allowedExtensions: Array(EpisodePairing.videoExtensions),
            initialDirectory: effectiveAutoMuxVideoDirectory
        ) else { return }

        if let previous = job.videoURL {
            autoMuxStagedVideos.removeAll { $0.path == previous.path }
        }
        job.videoURL = url
        if autoMuxVideoFolder == nil {
            autoMuxVideoFolder = url.deletingLastPathComponent()
        }
        autoMuxStagedVideos = uniqueURLs(autoMuxStagedVideos + [url])
        if let key = EpisodePairing.extractEpisodeKey(from: url.lastPathComponent),
           job.episodeBadge.isEmpty || job.episodeBadge.hasPrefix("#") {
            job.episodeBadge = key.displayBadge
        }
        if job.isRunnable(hasBatchAttachments: !autoMuxAttachments.isEmpty) {
            markAutoMuxVerified(job)
        } else {
            job.matchKind = .unmatched
            job.isVerified = false
            syncMenuState()
        }
    }

    func removeAutoMuxVideo(for job: MuxJob) {
        guard job.status != .running else { return }
        if let previous = job.videoURL {
            autoMuxStagedVideos.removeAll { $0.path == previous.path }
        }
        job.videoURL = nil
        job.matchKind = .unmatched
        job.isVerified = false
        job.resetForRetry()
        syncMenuState()
    }

    func reselectAutoMuxSubtitle(for job: MuxJob, trackIndex: Int) {
        guard job.status != .running, autoMuxSubtitleSlots.indices.contains(trackIndex) else { return }
        guard let url = pickSingleFile(
            title: "Choose Subtitle for Track \(trackIndex + 1)",
            allowedExtensions: Array(EpisodePairing.subtitleExtensions),
            initialDirectory: effectiveAutoMuxSubtitleDirectory(at: trackIndex)
        ) else { return }

        if let previous = job.subtitleURL(at: trackIndex) {
            autoMuxSubtitleSlots[trackIndex].stagedFiles.removeAll { $0.path == previous.path }
        }
        job.setSubtitleURL(url, at: trackIndex)
        if autoMuxSubtitleSlots[trackIndex].folderURL == nil {
            autoMuxSubtitleSlots[trackIndex].folderURL = url.deletingLastPathComponent()
        }
        autoMuxSubtitleSlots[trackIndex].stagedFiles = uniqueURLs(autoMuxSubtitleSlots[trackIndex].stagedFiles + [url])
        if job.videoURL != nil {
            markAutoMuxVerified(job)
        } else {
            job.matchKind = .unmatched
            job.isVerified = false
            syncMenuState()
        }
    }

    func removeAutoMuxSubtitle(for job: MuxJob, trackIndex: Int) {
        guard job.status != .running, autoMuxSubtitleSlots.indices.contains(trackIndex) else { return }
        if let previous = job.subtitleURL(at: trackIndex) {
            autoMuxSubtitleSlots[trackIndex].stagedFiles.removeAll { $0.path == previous.path }
        }
        job.setSubtitleURL(nil, at: trackIndex)
        if !job.isRunnable(hasBatchAttachments: !autoMuxAttachments.isEmpty) {
            job.matchKind = .unmatched
            job.isVerified = false
            job.resetForRetry()
        }
        syncMenuState()
    }

    func removeAutoMuxJob(_ job: MuxJob, undoManager: UndoManager?) {
        guard job.status != .running else { return }
        removeAutoMuxJobs(ids: [job.id], undoManager: undoManager)
    }

    func removeAutoMuxJobs(ids: Set<UUID>, undoManager: UndoManager?) {
        let removableIDs = ids.filter { id in
            autoMuxJobs.first(where: { $0.id == id })?.status != .running
        }
        guard !removableIDs.isEmpty else { return }

        let oldJobs = autoMuxJobs
        let oldSelection = selectedAutoMuxJobIDs
        let oldStage = isAutoMuxInQueueStage
        let oldVideos = autoMuxStagedVideos
        let oldVideoFolder = autoMuxVideoFolder
        let oldSlots = autoMuxSubtitleSlots

        let removedJobs = autoMuxJobs.filter { removableIDs.contains($0.id) }
        let removedVideoPaths = Set(removedJobs.compactMap { $0.videoURL?.path })
        let removedIndices = autoMuxJobs.enumerated().filter { removableIDs.contains($0.element.id) }.map(\.offset)

        autoMuxJobs.removeAll { removableIDs.contains($0.id) }
        autoMuxStagedVideos.removeAll { removedVideoPaths.contains($0.path) }
        for idx in autoMuxSubtitleSlots.indices {
            let removedSubPaths = Set(removedJobs.compactMap { $0.subtitleURL(at: idx)?.path })
            autoMuxSubtitleSlots[idx].stagedFiles.removeAll { removedSubPaths.contains($0.path) }
        }

        if let firstIdx = removedIndices.first, !autoMuxJobs.isEmpty {
            selectedAutoMuxJobIDs = [autoMuxJobs[min(firstIdx, autoMuxJobs.count - 1)].id]
        } else {
            selectedAutoMuxJobIDs = []
            if autoMuxJobs.isEmpty {
                isAutoMuxInQueueStage = false
                autoMuxVideoFolder = nil
                autoMuxStagedVideos = []
                for idx in autoMuxSubtitleSlots.indices {
                    autoMuxSubtitleSlots[idx].folderURL = nil
                    autoMuxSubtitleSlots[idx].stagedFiles = []
                }
            }
        }

        undoManager?.registerUndo(withTarget: self) { target in
            target.autoMuxJobs = oldJobs
            target.selectedAutoMuxJobIDs = oldSelection
            target.isAutoMuxInQueueStage = oldStage
            target.autoMuxStagedVideos = oldVideos
            target.autoMuxVideoFolder = oldVideoFolder
            target.autoMuxSubtitleSlots = oldSlots
        }
        undoManager?.setActionName("Remove Mux Rows")
        syncMenuState()
    }

    func addEmptyAutoMuxRow() {
        let row = MuxJob(
            episodeBadge: String(format: "#%02d", autoMuxJobs.count + 1),
            matchKind: .unmatched,
            isVerified: false,
            subtitleURLs: Array(repeating: nil, count: max(autoMuxSubtitleSlots.count, 1))
        )
        autoMuxJobs.append(row)
        isAutoMuxInQueueStage = true
        selectedAutoMuxJobIDs = [row.id]
    }

    func requestClearAutoMuxQueue() {
        guard !isRunning else { return }
        if autoMuxNeedsClearConfirmation {
            sidebar = .autoMux
            showClearAutoMuxConfirmation = true
        } else {
            clearAutoMuxQueue()
        }
    }

    func clearAutoMuxQueue() {
        guard !isRunning else { return }
        autoMuxJobs = []
        selectedAutoMuxJobIDs = []
        autoMuxVideoFolder = nil
        autoMuxStagedVideos = []
        autoMuxSubtitleSlots = [
            AutoMuxSubtitleSlot(config: MuxSubtitleTrackConfig(language: "eng", isDefault: true, isForced: false, trackName: ""))
        ]
        autoMuxAttachments = []
        isAutoMuxInQueueStage = false
        highlightedLogID = nil
        highlightedLineIndex = nil
        statusNotice = "Cleared Auto Mux queue"
        syncMenuState()
    }

    // MARK: - Manual Mux File Browser

    func chooseManualMuxBrowserFolder() {
        guard let folder = pickFolder(title: "Choose Folder for File Browser") else { return }
        sidebar = .manualMux
        setManualMuxBrowserRoot(folder)
    }

    func setManualMuxBrowserRoot(_ url: URL) {
        var resolved = url.standardizedFileURL
        if !isSeededSyntheticMuxBrowser {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: resolved.path, isDirectory: &isDir), !isDir.boolValue {
                resolved = resolved.deletingLastPathComponent()
            }
        }
        let staysSynthetic = isSeededSyntheticMuxBrowser && manualMuxBrowserDirectoryCache[resolved.path] != nil
        if !staysSynthetic {
            isSeededSyntheticMuxBrowser = false
            manualMuxBrowserDirectoryCache.removeAll()
        }
        manualMuxBrowserHistory.navigate(to: resolved)
        manualMuxBrowserExpandedPaths.removeAll()
        manualMuxBrowserSelection.clear()
        if !staysSynthetic {
            refreshManualMuxBrowserDirectory(resolved)
        }
    }

    func navigateManualMuxBrowserBack() {
        guard let target = manualMuxBrowserHistory.goBack() else { return }
        manualMuxBrowserExpandedPaths.removeAll()
        manualMuxBrowserSelection.clear()
        if !isSeededSyntheticMuxBrowser {
            refreshManualMuxBrowserDirectory(target)
        }
    }

    func navigateManualMuxBrowserForward() {
        guard let target = manualMuxBrowserHistory.goForward() else { return }
        manualMuxBrowserExpandedPaths.removeAll()
        manualMuxBrowserSelection.clear()
        if !isSeededSyntheticMuxBrowser {
            refreshManualMuxBrowserDirectory(target)
        }
    }

    func navigateManualMuxBrowserUp() {
        guard let target = manualMuxBrowserHistory.goUp() else { return }
        manualMuxBrowserExpandedPaths.removeAll()
        manualMuxBrowserSelection.clear()
        if !isSeededSyntheticMuxBrowser {
            refreshManualMuxBrowserDirectory(target)
        }
    }

    func refreshManualMuxBrowser() {
        guard !isSeededSyntheticMuxBrowser, let root = manualMuxBrowserRootURL else { return }
        manualMuxBrowserDirectoryCache.removeAll()
        refreshManualMuxBrowserDirectory(root)
        for expandedPath in manualMuxBrowserExpandedPaths {
            refreshManualMuxBrowserDirectory(URL(fileURLWithPath: expandedPath))
        }
    }

    func toggleManualMuxBrowserExpanded(_ path: String) {
        if manualMuxBrowserExpandedPaths.contains(path) {
            manualMuxBrowserExpandedPaths.remove(path)
        } else {
            manualMuxBrowserExpandedPaths.insert(path)
            if !isSeededSyntheticMuxBrowser, manualMuxBrowserDirectoryCache[path] == nil {
                refreshManualMuxBrowserDirectory(URL(fileURLWithPath: path))
            }
        }
    }

    func manualMuxBrowserChildren(of directoryURL: URL) -> [FileBrowserEntry] {
        let raw: [FileBrowserEntry]
        if let cached = manualMuxBrowserDirectoryCache[directoryURL.path] {
            raw = cached
        } else if isSeededSyntheticMuxBrowser {
            raw = []
        } else {
            let scanned = FileBrowserScanner.listDirectory(directoryURL)
            manualMuxBrowserDirectoryCache[directoryURL.path] = scanned
            raw = scanned
        }

        let trimmedQuery = manualMuxBrowserSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.filter { entry in
            if !entry.isDirectory {
                switch manualMuxBrowserFilter {
                case .all: break
                case .video: guard entry.isMedia else { return false }
                case .subtitles: guard entry.isSubtitle else { return false }
                case .attachments: guard entry.isAttachment else { return false }
                }
            }
            if !trimmedQuery.isEmpty && !entry.name.localizedCaseInsensitiveContains(trimmedQuery) {
                return false
            }
            return true
        }
    }

    private func refreshManualMuxBrowserDirectory(_ directoryURL: URL) {
        manualMuxBrowserDirectoryCache[directoryURL.path] = FileBrowserScanner.listDirectory(directoryURL)
    }

    // MARK: - Manual Mux Columns & Batch Attachments

    private func recordManualMuxMutation(
        actionName: String,
        undoManager: UndoManager?,
        mutate: () -> Void
    ) {
        let previousColumns = manualMuxColumns
        let previousRow = selectedManualMuxRowIndex
        let previousCol = selectedManualMuxColumn
        let previousCells = selectedManualMuxCellIDs
        mutate()
        syncManualMuxJobs()
        undoManager?.registerUndo(withTarget: self) { target in
            target.manualMuxColumns = previousColumns
            target.selectedManualMuxRowIndex = previousRow
            target.selectedManualMuxColumn = previousCol
            target.selectedManualMuxCellIDs = previousCells
            target.syncManualMuxJobs()
        }
        undoManager?.setActionName(actionName)
    }

    @discardableResult
    func manualMuxAddSubtitleColumn(undoManager: UndoManager? = nil) -> UUID {
        var addedID = UUID()
        recordManualMuxMutation(actionName: "Add Subtitle Track", undoManager: undoManager) {
            addedID = manualMuxColumns.addSubtitleColumn(language: "eng", isDefault: false, isForced: false, trackName: "")
        }
        return addedID
    }

    func manualMuxRemoveSubtitleColumn(id: UUID, undoManager: UndoManager? = nil) {
        guard !isRunning else { return }
        recordManualMuxMutation(actionName: "Remove Subtitle Track", undoManager: undoManager) {
            _ = manualMuxColumns.removeSubtitleColumn(id: id)
            if selectedManualMuxColumn == .subtitle(id) {
                selectedManualMuxColumn = nil
                selectedManualMuxCellIDs.removeAll()
            }
        }
    }

    func manualMuxUpdateSubtitleConfig(_ config: MuxSubtitleTrackConfig) {
        manualMuxColumns.updateSubtitleConfig(config)
        syncMenuState()
    }

    func manualMuxInsert(
        urls: [URL],
        into column: ManualMuxColumnID,
        at index: Int? = nil,
        expandDirectories: Bool = true,
        undoManager: UndoManager? = nil
    ) {
        guard !isRunning else { return }
        let title = manualMuxColumns.title(for: column)
        var insertedIDs: [UUID] = []
        recordManualMuxMutation(actionName: "Add to \(title)", undoManager: undoManager) {
            insertedIDs = manualMuxColumns.insert(
                urls: urls,
                into: column,
                at: index,
                expandDirectories: expandDirectories
            )
            if !insertedIDs.isEmpty {
                selectedManualMuxColumn = column
                selectedManualMuxCellIDs = Set(insertedIDs)
                if let firstID = insertedIDs.first,
                   let rowIdx = manualMuxColumns.cells(in: column).firstIndex(where: { $0.id == firstID }) {
                    selectedManualMuxRowIndex = rowIdx
                }
            }
        }
    }

    func manualMuxPickFiles(for column: ManualMuxColumnID, at index: Int? = nil, undoManager: UndoManager? = nil) {
        guard !isRunning else { return }
        let title = manualMuxColumns.title(for: column)
        let urls = pickMultipleFiles(
            title: "Add Files to \(title)",
            allowedExtensions: Array(manualMuxColumns.allowedExtensions(for: column)),
            initialDirectory: manualMuxBrowserRootURL
        )
        guard !urls.isEmpty else { return }
        manualMuxInsert(urls: urls, into: column, at: index, expandDirectories: true, undoManager: undoManager)
    }

    func manualMuxChooseFileForCell(in column: ManualMuxColumnID, at index: Int, undoManager: UndoManager? = nil) {
        guard !isRunning else { return }
        let title = manualMuxColumns.title(for: column)
        guard let url = pickSingleFile(
            title: "Choose File for \(title)",
            allowedExtensions: Array(manualMuxColumns.allowedExtensions(for: column)),
            initialDirectory: manualMuxBrowserRootURL
        ) else { return }
        recordManualMuxMutation(actionName: "Set \(title) File", undoManager: undoManager) {
            let cellID = manualMuxColumns.setFile(url, in: column, at: index)
            selectedManualMuxColumn = column
            selectedManualMuxCellIDs = [cellID]
            selectedManualMuxRowIndex = index
        }
    }

    func manualMuxInsertBlankSlot(in column: ManualMuxColumnID, at index: Int, undoManager: UndoManager? = nil) {
        guard !isRunning else { return }
        recordManualMuxMutation(actionName: "Insert Blank Slot", undoManager: undoManager) {
            let id = manualMuxColumns.insertBlankSlot(in: column, at: index)
            selectedManualMuxColumn = column
            selectedManualMuxCellIDs = [id]
            selectedManualMuxRowIndex = index
        }
    }

    func manualMuxMoveCells(in column: ManualMuxColumnID, ids: Set<UUID>, to destinationIndex: Int, undoManager: UndoManager? = nil) {
        guard !isRunning, !ids.isEmpty else { return }
        let title = manualMuxColumns.title(for: column)
        recordManualMuxMutation(actionName: "Reorder \(title)", undoManager: undoManager) {
            manualMuxColumns.moveCells(in: column, ids: ids, to: destinationIndex)
            selectedManualMuxColumn = column
            selectedManualMuxCellIDs = ids
            if let firstIdx = manualMuxColumns.cells(in: column).firstIndex(where: { ids.contains($0.id) }) {
                selectedManualMuxRowIndex = firstIdx
            }
        }
    }

    func manualMuxMoveUp(in column: ManualMuxColumnID, at index: Int, undoManager: UndoManager? = nil) {
        guard !isRunning, index > 0 else { return }
        recordManualMuxMutation(actionName: "Move Up", undoManager: undoManager) {
            if manualMuxColumns.moveUp(in: column, at: index) {
                selectedManualMuxColumn = column
                selectedManualMuxRowIndex = index - 1
                if let cell = manualMuxColumns.cell(in: column, at: index - 1) {
                    selectedManualMuxCellIDs = [cell.id]
                }
            }
        }
    }

    func manualMuxMoveDown(in column: ManualMuxColumnID, at index: Int, undoManager: UndoManager? = nil) {
        guard !isRunning, index + 1 < manualMuxColumns.cells(in: column).count else { return }
        recordManualMuxMutation(actionName: "Move Down", undoManager: undoManager) {
            if manualMuxColumns.moveDown(in: column, at: index) {
                selectedManualMuxColumn = column
                selectedManualMuxRowIndex = index + 1
                if let cell = manualMuxColumns.cell(in: column, at: index + 1) {
                    selectedManualMuxCellIDs = [cell.id]
                }
            }
        }
    }

    func manualMuxRemoveCell(in column: ManualMuxColumnID, at index: Int, undoManager: UndoManager? = nil) {
        guard !isRunning, manualMuxColumns.cells(in: column).indices.contains(index) else { return }
        let title = manualMuxColumns.title(for: column)
        let removedID = manualMuxColumns.cells(in: column)[index].id
        recordManualMuxMutation(actionName: "Remove from \(title)", undoManager: undoManager) {
            manualMuxColumns.removeCell(in: column, at: index)
            selectedManualMuxCellIDs.remove(removedID)
            let remaining = manualMuxColumns.cells(in: column)
            if remaining.isEmpty {
                selectedManualMuxCellIDs.removeAll()
                selectedManualMuxRowIndex = manualMuxColumns.rowCount > 0 ? min(index, manualMuxColumns.rowCount - 1) : nil
            } else {
                let nextIdx = min(index, remaining.count - 1)
                selectedManualMuxColumn = column
                selectedManualMuxCellIDs = [remaining[nextIdx].id]
                selectedManualMuxRowIndex = nextIdx
            }
        }
    }

    func manualMuxRemoveSelectedCells(undoManager: UndoManager? = nil) {
        guard !isRunning, let col = selectedManualMuxColumn, !selectedManualMuxCellIDs.isEmpty else { return }
        let cells = manualMuxColumns.cells(in: col)
        let firstRemovedIdx = cells.firstIndex(where: { selectedManualMuxCellIDs.contains($0.id) }) ?? 0
        let idsToRemove = selectedManualMuxCellIDs
        let title = manualMuxColumns.title(for: col)
        recordManualMuxMutation(actionName: "Remove Items from \(title)", undoManager: undoManager) {
            manualMuxColumns.removeCells(in: col, ids: idsToRemove)
            let remaining = manualMuxColumns.cells(in: col)
            if remaining.isEmpty {
                selectedManualMuxCellIDs.removeAll()
                selectedManualMuxRowIndex = manualMuxColumns.rowCount > 0 ? min(firstRemovedIdx, manualMuxColumns.rowCount - 1) : nil
            } else {
                let nextIdx = min(firstRemovedIdx, remaining.count - 1)
                selectedManualMuxCellIDs = [remaining[nextIdx].id]
                selectedManualMuxRowIndex = nextIdx
            }
        }
    }

    func manualMuxSortColumn(_ column: ManualMuxColumnID, undoManager: UndoManager? = nil) {
        guard !isRunning else { return }
        recordManualMuxMutation(actionName: "Sort \(manualMuxColumns.title(for: column))", undoManager: undoManager) {
            manualMuxColumns.sortNaturally(in: column)
        }
    }

    func manualMuxReverseColumn(_ column: ManualMuxColumnID, undoManager: UndoManager? = nil) {
        guard !isRunning else { return }
        recordManualMuxMutation(actionName: "Reverse \(manualMuxColumns.title(for: column))", undoManager: undoManager) {
            manualMuxColumns.reverse(in: column)
        }
    }

    func manualMuxClearColumn(_ column: ManualMuxColumnID, undoManager: UndoManager? = nil) {
        guard !isRunning, !manualMuxColumns.cells(in: column).isEmpty else { return }
        recordManualMuxMutation(actionName: "Clear \(manualMuxColumns.title(for: column))", undoManager: undoManager) {
            manualMuxColumns.clear(column: column)
            if selectedManualMuxColumn == column {
                selectedManualMuxCellIDs.removeAll()
            }
            if manualMuxColumns.isEmpty {
                selectedManualMuxRowIndex = nil
            }
        }
    }

    func addManualMuxAttachments(_ urls: [URL]) {
        guard !isRunning else { return }
        manualMuxAttachments = BatchAttachmentScanner.collectAttachments(from: urls, existing: manualMuxAttachments)
        syncMenuState()
    }

    func removeManualMuxAttachment(_ url: URL) {
        guard !isRunning else { return }
        manualMuxAttachments.removeAll { $0.standardizedFileURL.path == url.standardizedFileURL.path }
        syncMenuState()
    }

    func clearManualMuxAttachments() {
        guard !isRunning else { return }
        manualMuxAttachments.removeAll()
        syncMenuState()
    }

    func pickManualMuxAttachmentFiles() {
        let urls = pickAttachmentFiles(
            title: "Add Batch Attachment Files (Fonts or Auxiliary Files)",
            initialDirectory: manualMuxBrowserRootURL
        )
        guard !urls.isEmpty else { return }
        sidebar = .manualMux
        addManualMuxAttachments(urls)
    }

    func pickManualMuxAttachmentFolder() {
        guard let folder = pickFolder(title: "Add Attachment Folder (Top-Level Files Only)") else { return }
        sidebar = .manualMux
        addManualMuxAttachments([folder])
    }

    var manualMuxNeedsClearConfirmation: Bool {
        let hasAtt = !manualMuxAttachments.isEmpty
        return isRunning || manualMuxJobs.contains(where: { $0.status == .running || ($0.isRunnable(hasBatchAttachments: hasAtt) && $0.status == .pending) })
    }

    func requestClearManualMux() {
        guard !isRunning else { return }
        if manualMuxNeedsClearConfirmation && !manualMuxColumns.isEmpty {
            sidebar = .manualMux
            showClearManualMuxConfirmation = true
        } else {
            clearManualMux()
        }
    }

    func clearManualMux() {
        guard !isRunning else { return }
        manualMuxColumns = ManualMuxColumns()
        manualMuxAttachments = []
        manualMuxJobs = []
        selectedManualMuxRowIndex = nil
        selectedManualMuxColumn = nil
        selectedManualMuxCellIDs = []
        highlightedLogID = nil
        highlightedLineIndex = nil
        statusNotice = "Cleared Manual Mux workspace"
        syncMenuState()
    }

    func syncManualMuxJobs() {
        let hasAtt = !manualMuxAttachments.isEmpty
        var pool: [String: [MuxJob]] = [:]
        for job in manualMuxJobs {
            let key = manualMuxJobKey(video: job.videoURL, subs: job.subtitleURLs)
            pool[key, default: []].append(job)
        }

        let rows = manualMuxColumns.rows(hasBatchAttachments: hasAtt)
        var nextJobs: [MuxJob] = []
        nextJobs.reserveCapacity(rows.count)

        for row in rows {
            let orderedSubs: [URL?] = manualMuxColumns.subtitleColumns.map { col in
                row.subtitleURL(for: col.id)
            }
            let key = manualMuxJobKey(video: row.videoURL, subs: orderedSubs)
            let badge = "#\(row.index + 1)"

            if var list = pool[key], !list.isEmpty {
                let reused = list.removeFirst()
                pool[key] = list
                reused.episodeBadge = badge
                reused.subtitleURLs = orderedSubs
                nextJobs.append(reused)
            } else {
                nextJobs.append(
                    MuxJob(
                        episodeBadge: badge,
                        matchKind: .exactFilename,
                        isVerified: true,
                        videoURL: row.videoURL,
                        subtitleURLs: orderedSubs
                    )
                )
            }
        }

        manualMuxJobs = nextJobs
        if let selected = selectedManualMuxRowIndex, !nextJobs.indices.contains(selected) {
            selectedManualMuxRowIndex = nextJobs.isEmpty ? nil : nextJobs.count - 1
        }
        syncMenuState()
    }

    private func manualMuxJobKey(video: URL?, subs: [URL?]) -> String {
        let subPart = subs.map { $0?.path ?? "" }.joined(separator: ",")
        return "\(video?.path ?? "")|\(subPart)"
    }

    // MARK: - Attachment File Picker Helper (Any Non-Directory Type Allowed)

    func pickAttachmentFiles(title: String, initialDirectory: URL? = nil) -> [URL] {
        let panel = NSOpenPanel()
        panel.title = title
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = initialDirectory
        return panel.runModal() == .OK ? panel.urls : []
    }

    // MARK: - Mux Queue Execution (Auto Mux & Manual Mux)

    func startAutoMuxQueue() {
        guard !isRunning else {
            if isPaused { isPaused = false }
            return
        }
        guard dependencies.isMKVMergeReady else {
            sidebar = .dependencies
            statusNotice = "Install MKVMerge in Dependencies to run Auto Mux."
            return
        }
        let attachmentsSnapshot = autoMuxAttachments
        let hasAtt = !attachmentsSnapshot.isEmpty
        let runnable = autoMuxJobs.filter { $0.isRunnable(hasBatchAttachments: hasAtt) && ($0.status == .pending || $0.status == .cancelled) }
        guard !runnable.isEmpty else {
            statusNotice = "No ready videos to mux. Add subtitles or Batch Attachments, or use Retry Failed."
            return
        }

        let skipped = autoMuxJobs.filter { !$0.isRunnable(hasBatchAttachments: hasAtt) }.count
        if skipped > 0 {
            statusNotice = "Starting \(runnable.count) ready mux \(runnable.count == 1 ? "job" : "jobs") (\(skipped) incomplete skipped)"
        }

        let trackConfigs = autoMuxSubtitleSlots.map(\.config)

        isRunning = true
        isPaused = false
        isCancelling = false
        cancelRequested = false
        runningTask = Task {
            defer {
                isRunning = false
                isPaused = false
                isCancelling = false
                cancelRequested = false
                activeJobID = nil
                syncMenuState()
            }
            for (idx, job) in autoMuxJobs.enumerated() {
                if cancelRequested || Task.isCancelled { break }
                while isPaused && !cancelRequested && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(150))
                }
                if cancelRequested || Task.isCancelled { break }
                guard job.isRunnable(hasBatchAttachments: hasAtt), job.status == .pending || job.status == .cancelled else { continue }
                await executeMux(
                    job: job,
                    index: idx + 1,
                    trackConfigs: trackConfigs,
                    attachments: attachmentsSnapshot
                )
                if cancelRequested { break }
            }
        }
    }

    func startManualMuxQueue() {
        guard !isRunning else {
            if isPaused { isPaused = false }
            return
        }
        guard dependencies.isMKVMergeReady else {
            sidebar = .dependencies
            statusNotice = "Install MKVMerge in Dependencies to run Manual Mux."
            return
        }
        let attachmentsSnapshot = manualMuxAttachments
        let hasAtt = !attachmentsSnapshot.isEmpty
        let runnable = manualMuxJobs.filter { $0.isRunnable(hasBatchAttachments: hasAtt) && ($0.status == .pending || $0.status == .cancelled) }
        guard !runnable.isEmpty else {
            let incomplete = manualMuxColumns.incompleteRowCount(hasBatchAttachments: hasAtt)
            if incomplete > 0 {
                statusNotice = "All \(incomplete) row(s) are incomplete. Add a Video and at least one Subtitle or Batch Attachment."
            } else {
                statusNotice = "No ready rows in Manual Mux. Use Retry Failed to re-run flagged rows."
            }
            return
        }

        let skipped = manualMuxColumns.incompleteRowCount(hasBatchAttachments: hasAtt)
        if skipped > 0 {
            statusNotice = "Starting \(runnable.count) ready mux \(runnable.count == 1 ? "row" : "rows") (\(skipped) incomplete skipped)"
        }

        let trackConfigs = manualMuxColumns.subtitleColumns.map(\.config)

        isRunning = true
        isPaused = false
        isCancelling = false
        cancelRequested = false
        runningTask = Task {
            defer {
                isRunning = false
                isPaused = false
                isCancelling = false
                cancelRequested = false
                activeJobID = nil
                syncMenuState()
            }
            for (idx, job) in manualMuxJobs.enumerated() {
                if cancelRequested || Task.isCancelled { break }
                while isPaused && !cancelRequested && !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(150))
                }
                if cancelRequested || Task.isCancelled { break }
                guard job.isRunnable(hasBatchAttachments: hasAtt), job.status == .pending || job.status == .cancelled else { continue }
                await executeMux(
                    job: job,
                    index: idx + 1,
                    trackConfigs: trackConfigs,
                    attachments: attachmentsSnapshot
                )
                if cancelRequested { break }
            }
        }
    }

    func retryAutoMuxFailedOrWarned() {
        let hasAtt = !autoMuxAttachments.isEmpty
        var count = 0
        for job in autoMuxJobs where job.isRunnable(hasBatchAttachments: hasAtt) && (job.status == .failed || job.status == .warned || job.status == .cancelled) {
            job.resetForRetry()
            count += 1
        }
        if count > 0 {
            startAutoMuxQueue()
        }
    }

    func retryManualMuxFailedOrWarned() {
        let hasAtt = !manualMuxAttachments.isEmpty
        var count = 0
        for job in manualMuxJobs where job.isRunnable(hasBatchAttachments: hasAtt) && (job.status == .failed || job.status == .warned || job.status == .cancelled) {
            job.resetForRetry()
            count += 1
        }
        if count > 0 {
            startManualMuxQueue()
        }
    }

    private func executeMux(
        job: MuxJob,
        index: Int,
        trackConfigs: [MuxSubtitleTrackConfig],
        attachments: [URL]
    ) async {
        guard let videoURL = job.videoURL else { return }

        activeJobID = job.id
        job.status = .running
        job.progress = 0.02
        job.stageDetail = "Starting MKVMerge…"
        job.errorMessage = nil
        job.logs.removeAll()
        job.warnings.removeAll()
        job.mergedFilepath = nil
        job.skippedAttachments.removeAll()
        job.attachedCount = 0

        let payload = WorkerMuxPayload(
            jobIndex: index,
            videoFilepath: videoURL.path,
            subtitles: job.buildSubtitleInputs(using: trackConfigs),
            attachments: attachments.map(\.path),
            outputDir: config.effectiveOutputDirectory,
            paths: paths,
            config: config
        )

        var receivedResult: WorkerJobResult?
        var receivedError: String?

        do {
            let exitCode = try await workerClient.runMux(payload: payload) { [weak self, weak job] event in
                guard let self, let job else { return }
                switch event {
                case let .stage(_, detail, _):
                    if !self.cancelRequested {
                        job.stageDetail = detail
                    }
                case let .progress(fraction, _, _):
                    if !self.cancelRequested {
                        job.progress = fraction
                    }
                case let .log(source, severity, line, lineIndex, timestamp):
                    let entry = LogEntry(
                        lineIndex: lineIndex,
                        timestamp: timestamp,
                        source: source,
                        severity: severity,
                        line: line,
                        jobID: job.id
                    )
                    job.logs.append(entry)
                    self.appendGlobalLog(source: source, severity: severity, line: "[\(job.episodeBadge)] \(line)", jobID: job.id)
                case let .warning(code, summary, lineIndex, _):
                    if !job.warnings.contains(where: { $0.code == code && $0.lineIndex == lineIndex }) {
                        job.warnings.append(SyncWarning(code: code, summary: summary, lineIndex: lineIndex))
                    }
                case let .jobResult(result):
                    receivedResult = result
                case let .error(code, message, _):
                    if code != "cancelled" {
                        receivedError = message
                        self.appendGlobalLog(source: "mkvmerge", severity: .error, line: "[\(job.episodeBadge)] \(message)", jobID: job.id)
                    }
                default:
                    break
                }
            }

            if cancelRequested || Task.isCancelled || exitCode == 130 || exitCode == 143 {
                job.status = .cancelled
                job.progress = 0
                job.stageDetail = "Cancelled · partial MKV cleaned"
                job.errorMessage = nil
                return
            }

            if let res = receivedResult, res.ok, exitCode == 0 {
                job.mergedFilepath = res.mergedFilepath
                job.skippedAttachments = res.skippedAttachments
                job.attachedCount = res.attachedCount
                job.mergeLogPath = res.mergeLogPath ?? job.mergeLogPath
                job.progress = 1.0
                job.status = (res.hasWarnings || !job.warnings.isEmpty) ? .warned : .succeeded
                job.stageDetail = job.status == .warned ? "Completed with warnings" : "Muxed"
            } else {
                job.status = .failed
                job.errorMessage = receivedError ?? "MKVMerge exited with code \(exitCode)."
                job.stageDetail = "Failed"
            }
        } catch {
            if cancelRequested {
                job.status = .cancelled
                job.progress = 0
                job.stageDetail = "Cancelled"
            } else {
                job.status = .failed
                job.errorMessage = error.localizedDescription
                job.stageDetail = "Failed"
                appendGlobalLog(source: "app", severity: .error, line: "[\(job.episodeBadge)] \(error.localizedDescription)", jobID: job.id)
            }
        }
    }
}
