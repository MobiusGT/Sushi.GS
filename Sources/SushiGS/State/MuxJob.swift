import Foundation
import Observation
import SushiGSKit

/// Staged subtitle track slot used in Auto Mux Stage 1 & Stage 2.
struct AutoMuxSubtitleSlot: Identifiable, Hashable {
    var config: MuxSubtitleTrackConfig
    var folderURL: URL?
    var stagedFiles: [URL]

    var id: UUID { config.id }

    init(
        config: MuxSubtitleTrackConfig = MuxSubtitleTrackConfig(),
        folderURL: URL? = nil,
        stagedFiles: [URL] = []
    ) {
        self.config = config
        self.folderURL = folderURL
        self.stagedFiles = stagedFiles
    }

    var isReady: Bool {
        folderURL != nil || !stagedFiles.isEmpty
    }
}

/// Observable model for a single additive MKV mux job in Auto Mux or Manual Mux.
@Observable
final class MuxJob: Identifiable {
    let id: UUID
    var episodeBadge: String
    var matchKind: PairMatchKind
    var isVerified: Bool

    var videoURL: URL?
    /// Ordered optional subtitle URLs parallel to the workspace's subtitle track list.
    var subtitleURLs: [URL?]

    // Runtime execution state
    var status: JobStatus = .pending
    var stageDetail: String = ""
    var progress: Double = 0
    var logs: [LogEntry] = []
    var warnings: [SyncWarning] = []
    var mergedFilepath: String?
    var skippedAttachments: [String] = []
    var attachedCount: Int = 0
    var errorMessage: String?
    var mergeLogPath: String?

    init(
        id: UUID = UUID(),
        episodeBadge: String = "",
        matchKind: PairMatchKind = .episodeRegex,
        isVerified: Bool = false,
        videoURL: URL? = nil,
        subtitleURLs: [URL?] = [nil]
    ) {
        self.id = id
        self.episodeBadge = episodeBadge
        self.matchKind = matchKind
        self.isVerified = isVerified
        self.videoURL = videoURL
        self.subtitleURLs = subtitleURLs
    }

    var isAutoVerifiedExactMatch: Bool {
        matchKind == .exactFilename
    }

    var displayTitle: String {
        videoURL?.deletingPathExtension().lastPathComponent ?? "Untitled Video"
    }

    var hasAnySubtitle: Bool {
        subtitleURLs.contains(where: { $0 != nil })
    }

    /// Runnable when a video is present AND (at least one subtitle track is paired OR batch attachments exist).
    func isRunnable(hasBatchAttachments: Bool) -> Bool {
        guard videoURL != nil else { return false }
        return hasAnySubtitle || hasBatchAttachments
    }

    var warningBannerSummary: String? {
        guard !warnings.isEmpty else { return nil }
        if warnings.count == 1 {
            return warnings[0].summary
        }
        return "\(warnings.count) MKVMerge warnings — \(warnings[0].summary)"
    }

    func subtitleURL(at trackIndex: Int) -> URL? {
        subtitleURLs.indices.contains(trackIndex) ? subtitleURLs[trackIndex] : nil
    }

    func setSubtitleURL(_ url: URL?, at trackIndex: Int) {
        while subtitleURLs.count <= trackIndex {
            subtitleURLs.append(nil)
        }
        subtitleURLs[trackIndex] = url
    }

    func buildSubtitleInputs(using configs: [MuxSubtitleTrackConfig]) -> [MuxSubtitleInput] {
        var result: [MuxSubtitleInput] = []
        for (idx, cfg) in configs.enumerated() {
            if let url = subtitleURL(at: idx) {
                result.append(MuxSubtitleInput(url: url, config: cfg))
            }
        }
        return result
    }

    func resetForRetry() {
        status = .pending
        stageDetail = ""
        progress = 0
        warnings.removeAll()
        errorMessage = nil
        skippedAttachments.removeAll()
        attachedCount = 0
    }
}
