import Foundation

// MARK: - Subtitle Language Catalog & Track Metadata

public struct MuxLanguageOption: Identifiable, Hashable, Sendable {
    public let code: String
    public let label: String

    public var id: String { code }

    public init(code: String, label: String) {
        self.code = code
        self.label = label
    }
}

public enum MuxLanguageCatalog {
    public static let common: [MuxLanguageOption] = [
        MuxLanguageOption(code: "eng", label: "English (eng)"),
        MuxLanguageOption(code: "jpn", label: "Japanese (jpn)"),
        MuxLanguageOption(code: "spa", label: "Spanish (spa)"),
        MuxLanguageOption(code: "fre", label: "French (fre)"),
        MuxLanguageOption(code: "ger", label: "German (ger)"),
        MuxLanguageOption(code: "chi", label: "Chinese (chi)"),
        MuxLanguageOption(code: "kor", label: "Korean (kor)"),
        MuxLanguageOption(code: "por", label: "Portuguese (por)"),
        MuxLanguageOption(code: "rus", label: "Russian (rus)"),
        MuxLanguageOption(code: "und", label: "Undetermined (und)"),
    ]

    public static let commonCodes: Set<String> = Set(common.map(\.code))

    public static func normalizedCode(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? "und" : trimmed
    }

    public static func isCommon(_ raw: String) -> Bool {
        commonCodes.contains(normalizedCode(raw))
    }
}

/// Per-subtitle-track metadata attached to each subtitle slot/column in Auto Mux and Manual Mux.
public struct MuxSubtitleTrackConfig: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var language: String
    public var isDefault: Bool
    public var isForced: Bool
    public var trackName: String

    public init(
        id: UUID = UUID(),
        language: String = "eng",
        isDefault: Bool = true,
        isForced: Bool = false,
        trackName: String = ""
    ) {
        self.id = id
        self.language = language
        self.isDefault = isDefault
        self.isForced = isForced
        self.trackName = trackName
    }

    /// Compact pill summary shown in column headers and track metadata chips (e.g. "eng · Default").
    public var summaryBadge: String {
        var parts: [String] = [MuxLanguageCatalog.normalizedCode(language)]
        let trimmedName = trackName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            parts.append(trimmedName)
        }
        if isDefault {
            parts.append("Default")
        }
        if isForced {
            parts.append("Forced")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Worker Mux Payload & Pure MKVMerge Command Builder

public struct MuxSubtitleInput: Codable, Hashable, Sendable {
    public var filepath: String
    public var language: String
    public var trackName: String
    public var isDefault: Bool
    public var isForced: Bool

    public init(
        filepath: String,
        language: String = "eng",
        trackName: String = "",
        isDefault: Bool = true,
        isForced: Bool = false
    ) {
        self.filepath = filepath
        self.language = language
        self.trackName = trackName
        self.isDefault = isDefault
        self.isForced = isForced
    }

    public init(url: URL, config: MuxSubtitleTrackConfig) {
        self.filepath = url.path
        self.language = MuxLanguageCatalog.normalizedCode(config.language)
        self.trackName = config.trackName.trimmingCharacters(in: .whitespacesAndNewlines)
        self.isDefault = config.isDefault
        self.isForced = config.isForced
    }
}

/// JSON payload written to `worker.py mux` stdin.
public struct WorkerMuxPayload: Codable, Sendable {
    public var jobIndex: Int
    public var videoFilepath: String
    public var subtitles: [MuxSubtitleInput]
    public var attachments: [String]
    public var outputDir: String?
    public var binDirs: [String]
    public var toolOverrides: [String: String]
    public var logsDir: String
    public var saveMergeLogs: Bool

    public init(
        jobIndex: Int = 1,
        videoFilepath: String,
        subtitles: [MuxSubtitleInput],
        attachments: [String],
        outputDir: String?,
        paths: AppPaths,
        config: AppConfiguration
    ) {
        let resolver = BinaryResolver(paths: paths, overrides: config.binaryOverrides)
        self.jobIndex = jobIndex
        self.videoFilepath = videoFilepath
        self.subtitles = subtitles
        self.attachments = attachments
        self.outputDir = outputDir
        self.binDirs = resolver.resolvedBinDirectories()
        self.toolOverrides = config.binaryOverrides
        self.logsDir = paths.logsDir.path
        self.saveMergeLogs = config.general.saveMergeLogs
    }
}

public struct MKVMergeCommandPlan: Equatable, Hashable, Sendable {
    public var arguments: [String]
    public var attachedPaths: [String]
    public var skippedDuplicates: [String]

    public init(arguments: [String], attachedPaths: [String], skippedDuplicates: [String]) {
        self.arguments = arguments
        self.attachedPaths = attachedPaths
        self.skippedDuplicates = skippedDuplicates
    }
}

/// Pure, deterministic `mkvmerge` argument builder for strictly additive MKV muxing.
/// Mirrors `Resources/worker.py`'s `cmd_mux` argument generation so command generation is unit-tested directly.
public enum MKVMergeCommandBuilder {
    public static func buildArguments(
        outputPath: String,
        videoPath: String,
        subtitles: [MuxSubtitleInput],
        attachments: [String],
        existingAttachmentNames: Set<String> = []
    ) -> MKVMergeCommandPlan {
        // Strictly additive: pass `-o <output>` and `<video>` with zero stripping flags
        // so all existing video, audio, subtitle, chapter, tag, and attachment streams stay intact.
        var args: [String] = ["-o", outputPath, videoPath]

        for sub in subtitles {
            let lang = MuxLanguageCatalog.normalizedCode(sub.language)
            let name = sub.trackName.trimmingCharacters(in: .whitespacesAndNewlines)
            args.append(contentsOf: ["--language", "0:\(lang)"])
            if !name.isEmpty {
                args.append(contentsOf: ["--track-name", "0:\(name)"])
            }
            args.append(contentsOf: ["--default-track-flag", sub.isDefault ? "0:1" : "0:0"])
            args.append(contentsOf: ["--forced-display-flag", sub.isForced ? "0:1" : "0:0"])
            args.append(sub.filepath)
        }

        let existingLower = Set(existingAttachmentNames.map { $0.lowercased() })
        var seenNames = existingLower
        var attachedPaths: [String] = []
        var skippedDuplicates: [String] = []

        for rawPath in attachments {
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let filename = URL(fileURLWithPath: trimmed).lastPathComponent
            let lowerName = filename.lowercased()
            if seenNames.contains(lowerName) {
                skippedDuplicates.append(filename)
                continue
            }
            seenNames.insert(lowerName)
            args.append(contentsOf: ["--attach-file", trimmed])
            attachedPaths.append(trimmed)
        }

        return MKVMergeCommandPlan(
            arguments: args,
            attachedPaths: attachedPaths,
            skippedDuplicates: skippedDuplicates
        )
    }
}

// MARK: - Strict 1-Layer-Deep Batch Attachment Scanner

public enum BatchAttachmentScanner {
    /// Common font extensions recognized first during folder scanning and File Browser filtering.
    public static let fontExtensions: Set<String> = [
        "ttf", "otf", "ttc", "woff", "woff2", "eot", "pfb", "pfm",
    ]

    private static let ignoredSystemFilenames: Set<String> = [
        ".ds_store", "thumbs.db", "desktop.ini",
    ]

    public static func isFontFile(_ url: URL) -> Bool {
        fontExtensions.contains(url.pathExtension.lowercased())
    }

    /// Scans ONLY immediate top-level child files of `directory` (strictly 1 layer deep — NEVER recurses
    /// into nested subfolders). Hidden dotfiles (`.DS_Store`) and subdirectories are always excluded.
    /// Recognizes and prioritizes font files (`.ttf`, `.otf`, `.ttc`, `.woff`, `.woff2`, `.eot`, `.pfb`, `.pfm`);
    /// if no font files exist at the top level, falls back to non-media, non-subtitle regular files.
    public static func scanFolderTopLevel(_ directory: URL) -> [URL] {
        let fm = FileManager.default
        let resolvedDir = ((directory as NSURL).filePathURL ?? directory).standardizedFileURL.resolvingSymlinksInPath()
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isHiddenKey]

        guard let children = try? fm.contentsOfDirectory(
            at: resolvedDir,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var fonts: [URL] = []
        var otherRegular: [URL] = []

        for child in children {
            let name = child.lastPathComponent
            let lowerName = name.lowercased()
            if name.hasPrefix(".") || ignoredSystemFilenames.contains(lowerName) {
                continue
            }

            let resolvedChild = child.resolvingSymlinksInPath()
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: resolvedChild.path, isDirectory: &isDir), !isDir.boolValue else {
                // Strictly 1 layer deep: skip all subdirectories and never descend.
                continue
            }

            let values = try? child.resourceValues(forKeys: Set(keys))
            if values?.isHidden == true || values?.isPackage == true {
                continue
            }

            let normalized = child.standardizedFileURL
            let ext = normalized.pathExtension.lowercased()
            if fontExtensions.contains(ext) {
                fonts.append(normalized)
            } else if !EpisodePairing.mediaExtensions.contains(ext) && !EpisodePairing.subtitleExtensions.contains(ext) {
                otherRegular.append(normalized)
            }
        }

        let chosen = fonts.isEmpty ? otherRegular : fonts
        return chosen.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
    }

    /// Collects attachment file URLs from individual files, multi-file selections, or folders
    /// (folders are strictly scanned 1 layer deep only; individual non-directory files of any type are accepted).
    public static func collectAttachments(from urls: [URL], existing: [URL] = []) -> [URL] {
        let fm = FileManager.default
        var result: [URL] = []
        var seenPaths: Set<String> = []

        for item in existing {
            let norm = ((item as NSURL).filePathURL ?? item).standardizedFileURL
            if seenPaths.insert(norm.path).inserted {
                result.append(norm)
            }
        }

        for rawURL in urls {
            let normalized = ((rawURL as NSURL).filePathURL ?? rawURL).standardizedFileURL
            let resolved = normalized.resolvingSymlinksInPath()
            let name = normalized.lastPathComponent
            let lowerName = name.lowercased()
            if name.hasPrefix(".") || ignoredSystemFilenames.contains(lowerName) {
                continue
            }

            var isDir: ObjCBool = false
            if fm.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue {
                let topLevel = scanFolderTopLevel(resolved)
                for file in topLevel {
                    if seenPaths.insert(file.path).inserted {
                        result.append(file)
                    }
                }
            } else {
                // Explicitly selected individual non-directory file: accept any non-hidden type.
                if seenPaths.insert(normalized.path).inserted {
                    result.append(normalized)
                }
            }
        }

        return result
    }
}

// MARK: - Manual Mux Dynamic Column Model (Video + 1..N Subtitle Tracks)

public enum ManualMuxColumnID: Hashable, Sendable {
    case video
    case subtitle(UUID)
}

public struct ManualMuxSubtitleColumn: Identifiable, Hashable, Sendable {
    public var config: MuxSubtitleTrackConfig
    public var cells: [ManualBatchCell]

    public var id: UUID { config.id }

    public init(config: MuxSubtitleTrackConfig = MuxSubtitleTrackConfig(), cells: [ManualBatchCell] = []) {
        self.config = config
        self.cells = cells
    }
}

/// Snapshot of one strict row-index alignment across Video + all configured Subtitle columns in Manual Mux.
public struct ManualMuxPairRow: Hashable, Sendable {
    public var index: Int
    public var videoCell: ManualBatchCell?
    public var subtitleCells: [UUID: ManualBatchCell]
    public var orderedSubtitleColumns: [MuxSubtitleTrackConfig]
    public var hasBatchAttachments: Bool

    public init(
        index: Int,
        videoCell: ManualBatchCell?,
        subtitleCells: [UUID: ManualBatchCell],
        orderedSubtitleColumns: [MuxSubtitleTrackConfig],
        hasBatchAttachments: Bool
    ) {
        self.index = index
        self.videoCell = videoCell
        self.subtitleCells = subtitleCells
        self.orderedSubtitleColumns = orderedSubtitleColumns
        self.hasBatchAttachments = hasBatchAttachments
    }

    public var videoURL: URL? { videoCell?.url }

    public func subtitleCell(for trackID: UUID) -> ManualBatchCell? {
        subtitleCells[trackID]
    }

    public func subtitleURL(for trackID: UUID) -> URL? {
        subtitleCells[trackID]?.url
    }

    public var assignedSubtitles: [(config: MuxSubtitleTrackConfig, url: URL)] {
        orderedSubtitleColumns.compactMap { cfg in
            guard let url = subtitleCells[cfg.id]?.url else { return nil }
            return (cfg, url)
        }
    }

    /// A Manual Mux row is runnable when it has a video AND (at least one subtitle on that row OR shared batch attachments).
    public var isReady: Bool {
        guard videoURL != nil else { return false }
        return !assignedSubtitles.isEmpty || hasBatchAttachments
    }
}

/// Pure, deterministic column-and-row pairing model for Manual Mux.
/// Strictly pairs by row index (#1, #2, #3...) with zero auto-matching.
/// Defaults to 1 Video column + 1 Subtitle column, with optional extra Subtitle columns.
public struct ManualMuxColumns: Equatable, Hashable, Sendable {
    public var videos: [ManualBatchCell]
    public var subtitleColumns: [ManualMuxSubtitleColumn]

    public init(
        videos: [ManualBatchCell] = [],
        subtitleColumns: [ManualMuxSubtitleColumn] = [
            ManualMuxSubtitleColumn(config: MuxSubtitleTrackConfig(language: "eng", isDefault: true, isForced: false, trackName: ""))
        ]
    ) {
        self.videos = videos
        self.subtitleColumns = subtitleColumns.isEmpty
            ? [ManualMuxSubtitleColumn(config: MuxSubtitleTrackConfig(language: "eng", isDefault: true, isForced: false, trackName: ""))]
            : subtitleColumns
    }

    public var rowCount: Int {
        let maxSub = subtitleColumns.map { $0.cells.count }.max() ?? 0
        return max(videos.count, maxSub)
    }

    public var isEmpty: Bool {
        rowCount == 0
    }

    public func rows(hasBatchAttachments: Bool) -> [ManualMuxPairRow] {
        (0..<rowCount).map { row(at: $0, hasBatchAttachments: hasBatchAttachments) }
    }

    public func row(at index: Int, hasBatchAttachments: Bool) -> ManualMuxPairRow {
        var subMap: [UUID: ManualBatchCell] = [:]
        for col in subtitleColumns where col.cells.indices.contains(index) {
            subMap[col.id] = col.cells[index]
        }
        return ManualMuxPairRow(
            index: index,
            videoCell: videos.indices.contains(index) ? videos[index] : nil,
            subtitleCells: subMap,
            orderedSubtitleColumns: subtitleColumns.map(\.config),
            hasBatchAttachments: hasBatchAttachments
        )
    }

    public func readyRowCount(hasBatchAttachments: Bool) -> Int {
        rows(hasBatchAttachments: hasBatchAttachments).filter(\.isReady).count
    }

    public func incompleteRowCount(hasBatchAttachments: Bool) -> Int {
        rowCount - readyRowCount(hasBatchAttachments: hasBatchAttachments)
    }

    public func title(for column: ManualMuxColumnID) -> String {
        switch column {
        case .video:
            return "Video"
        case let .subtitle(id):
            guard let idx = subtitleColumns.firstIndex(where: { $0.id == id }) else {
                return "Subtitles"
            }
            return subtitleColumns.count == 1 ? "Subtitles" : "Subtitles \(idx + 1)"
        }
    }

    public func allowedExtensions(for column: ManualMuxColumnID) -> Set<String> {
        switch column {
        case .video: EpisodePairing.videoExtensions
        case .subtitle: EpisodePairing.subtitleExtensions
        }
    }

    public func cells(in column: ManualMuxColumnID) -> [ManualBatchCell] {
        switch column {
        case .video:
            return videos
        case let .subtitle(id):
            return subtitleColumns.first(where: { $0.id == id })?.cells ?? []
        }
    }

    public func cell(in column: ManualMuxColumnID, at index: Int) -> ManualBatchCell? {
        let list = cells(in: column)
        return list.indices.contains(index) ? list[index] : nil
    }

    public func fileCount(in column: ManualMuxColumnID) -> Int {
        cells(in: column).filter { !$0.isBlankSlot }.count
    }

    @discardableResult
    public mutating func addSubtitleColumn(
        language: String = "eng",
        isDefault: Bool = false,
        isForced: Bool = false,
        trackName: String = ""
    ) -> UUID {
        let config = MuxSubtitleTrackConfig(
            language: language,
            isDefault: isDefault,
            isForced: isForced,
            trackName: trackName
        )
        subtitleColumns.append(ManualMuxSubtitleColumn(config: config))
        return config.id
    }

    /// Removes an optional subtitle column (Track 1 is always preserved as the default column).
    @discardableResult
    public mutating func removeSubtitleColumn(id: UUID) -> Bool {
        guard subtitleColumns.count > 1,
              let idx = subtitleColumns.firstIndex(where: { $0.id == id }),
              idx > 0 else {
            return false
        }
        subtitleColumns.remove(at: idx)
        return true
    }

    public mutating func updateSubtitleConfig(_ config: MuxSubtitleTrackConfig) {
        guard let idx = subtitleColumns.firstIndex(where: { $0.id == config.id }) else { return }
        subtitleColumns[idx].config = config
    }

    private mutating func modifyColumn(_ column: ManualMuxColumnID, _ transform: (inout [ManualBatchCell]) -> Void) {
        switch column {
        case .video:
            transform(&videos)
        case let .subtitle(id):
            guard let idx = subtitleColumns.firstIndex(where: { $0.id == id }) else { return }
            transform(&subtitleColumns[idx].cells)
        }
    }

    /// Expands dropped files/folders for a Manual Mux Video or Subtitle column in natural Finder order.
    public static func expandDroppedURLs(_ urls: [URL], for column: ManualMuxColumnID) -> [URL] {
        let fm = FileManager.default
        let isVideo: Bool = {
            if case .video = column { return true }
            return false
        }()
        let allowed = isVideo ? EpisodePairing.videoExtensions : EpisodePairing.subtitleExtensions
        var collected: [URL] = []

        for rawURL in urls {
            let url = ((rawURL as NSURL).filePathURL ?? rawURL).standardizedFileURL
            let resolved = url.resolvingSymlinksInPath()
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: resolved.path, isDirectory: &isDir), isDir.boolValue {
                let scanned = EpisodePairing.scanMediaFiles(in: resolved)
                let candidates = isVideo
                    ? scanned.media.filter { EpisodePairing.videoExtensions.contains($0.pathExtension.lowercased()) }
                    : scanned.subtitles
                let sorted = candidates.sorted {
                    $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
                }
                collected.append(contentsOf: sorted)
            } else {
                let ext = url.pathExtension.lowercased()
                guard allowed.contains(ext) else { continue }
                if !isVideo && url.lastPathComponent.localizedCaseInsensitiveContains(".sushi.") {
                    continue
                }
                collected.append(url)
            }
        }
        return collected
    }

    @discardableResult
    public mutating func insert(
        urls: [URL],
        into column: ManualMuxColumnID,
        at index: Int? = nil,
        expandDirectories: Bool = true
    ) -> [UUID] {
        let resolved: [URL]
        if expandDirectories {
            resolved = Self.expandDroppedURLs(urls, for: column)
        } else {
            let allowed = allowedExtensions(for: column)
            resolved = urls.filter { allowed.contains($0.pathExtension.lowercased()) }
        }
        guard !resolved.isEmpty else { return [] }

        let newCells = resolved.map { ManualBatchCell(url: $0) }
        modifyColumn(column) { list in
            if let index, list.indices.contains(index), list[index].isBlankSlot {
                list.replaceSubrange(index...index, with: newCells)
            } else if let index, index >= 0, index <= list.count {
                list.insert(contentsOf: newCells, at: index)
            } else {
                list.append(contentsOf: newCells)
            }
        }
        return newCells.map(\.id)
    }

    @discardableResult
    public mutating func setFile(_ url: URL, in column: ManualMuxColumnID, at index: Int) -> UUID {
        let safeIndex = max(0, index)
        var assignedID = UUID()
        modifyColumn(column) { list in
            while list.count < safeIndex {
                list.append(ManualBatchCell(url: nil))
            }
            if safeIndex < list.count {
                list[safeIndex].url = url
                assignedID = list[safeIndex].id
            } else {
                let cell = ManualBatchCell(id: assignedID, url: url)
                list.append(cell)
            }
        }
        return assignedID
    }

    @discardableResult
    public mutating func insertBlankSlot(in column: ManualMuxColumnID, at index: Int) -> UUID {
        let safeIndex = max(0, index)
        let slot = ManualBatchCell(url: nil)
        modifyColumn(column) { list in
            while list.count < safeIndex {
                list.append(ManualBatchCell(url: nil))
            }
            list.insert(slot, at: safeIndex)
        }
        return slot.id
    }

    public mutating func moveCell(in column: ManualMuxColumnID, from sourceIndex: Int, to destinationIndex: Int) {
        modifyColumn(column) { list in
            guard list.indices.contains(sourceIndex) else { return }
            let clampedDest = max(0, min(destinationIndex, list.count))
            guard sourceIndex != clampedDest else { return }
            let item = list.remove(at: sourceIndex)
            let adjustedDest = sourceIndex < clampedDest ? clampedDest - 1 : clampedDest
            let finalIndex = max(0, min(adjustedDest, list.count))
            list.insert(item, at: finalIndex)
        }
    }

    public mutating func moveCells(in column: ManualMuxColumnID, ids: Set<UUID>, to destinationIndex: Int) {
        guard !ids.isEmpty else { return }
        modifyColumn(column) { list in
            let clampedDest = max(0, min(destinationIndex, list.count))
            let moving = list.filter { ids.contains($0.id) }
            guard !moving.isEmpty else { return }
            let removedBeforeDest = list.prefix(clampedDest).filter { ids.contains($0.id) }.count
            list.removeAll { ids.contains($0.id) }
            let insertionIndex = max(0, min(clampedDest - removedBeforeDest, list.count))
            list.insert(contentsOf: moving, at: insertionIndex)
        }
    }

    @discardableResult
    public mutating func moveUp(in column: ManualMuxColumnID, at index: Int) -> Bool {
        var moved = false
        modifyColumn(column) { list in
            guard index > 0, index < list.count else { return }
            list.swapAt(index, index - 1)
            moved = true
        }
        return moved
    }

    @discardableResult
    public mutating func moveDown(in column: ManualMuxColumnID, at index: Int) -> Bool {
        var moved = false
        modifyColumn(column) { list in
            guard index >= 0, index + 1 < list.count else { return }
            list.swapAt(index, index + 1)
            moved = true
        }
        return moved
    }

    public mutating func removeCell(in column: ManualMuxColumnID, at index: Int) {
        modifyColumn(column) { list in
            guard list.indices.contains(index) else { return }
            list.remove(at: index)
        }
    }

    public mutating func removeCells(in column: ManualMuxColumnID, ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        modifyColumn(column) { list in
            list.removeAll { ids.contains($0.id) }
        }
    }

    public mutating func sortNaturally(in column: ManualMuxColumnID) {
        modifyColumn(column) { list in
            list = list.filter { !$0.isBlankSlot }.sorted { lhs, rhs in
                let lName = lhs.url?.lastPathComponent ?? ""
                let rName = rhs.url?.lastPathComponent ?? ""
                return lName.localizedStandardCompare(rName) == .orderedAscending
            }
        }
    }

    public mutating func reverse(in column: ManualMuxColumnID) {
        modifyColumn(column) { list in
            list.reverse()
        }
    }

    public mutating func clear(column: ManualMuxColumnID) {
        modifyColumn(column) { list in
            list.removeAll()
        }
    }

    public mutating func clearAll() {
        videos.removeAll()
        for idx in subtitleColumns.indices {
            subtitleColumns[idx].cells.removeAll()
        }
    }
}
