import Foundation
import Testing
@testable import SushiGSKit

@Suite("MKV Muxing, 1-Layer Attachments, Auto Mux Pairing & Manual Mux Columns")
struct MuxTests {
    @Test("1-layer-deep attachment folder scan collects immediate top-level files and strictly excludes nested subfolders and .DS_Store")
    func oneLayerDeepAttachmentFolderScan() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("sushigs-attach-test-\(UUID().uuidString)")
        let nestedDir = root.appendingPathComponent("NestedSubfolder")
        let deeperDir = nestedDir.appendingPathComponent("EvenDeeper")
        try fm.createDirectory(at: deeperDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // Top-level files (immediate children)
        let topFiles = [
            "MainDialogue.ttf",
            "SignsFont.otf",
            "Credits.woff2",
            ".DS_Store",
            ".hidden.ttf",
            "OFL.txt",
        ]
        for name in topFiles {
            fm.createFile(atPath: root.appendingPathComponent(name).path, contents: Data("font".utf8))
        }

        // Nested subfolder files — MUST be strictly ignored!
        fm.createFile(atPath: nestedDir.appendingPathComponent("NestedFont.ttf").path, contents: Data("nested".utf8))
        fm.createFile(atPath: deeperDir.appendingPathComponent("DeepFont.otf").path, contents: Data("deep".utf8))

        let scanned = BatchAttachmentScanner.scanFolderTopLevel(root)
        let names = scanned.map(\.lastPathComponent)
        #expect(names == ["Credits.woff2", "MainDialogue.ttf", "SignsFont.otf"])
        #expect(!names.contains(".DS_Store"))
        #expect(!names.contains(".hidden.ttf"))
        #expect(!names.contains("NestedFont.ttf"))
        #expect(!names.contains("DeepFont.otf"))
        #expect(!names.contains("OFL.txt"))

        // Explicitly selected individual files of ANY non-directory type are accepted alongside folder drops
        let customFile = root.appendingPathComponent("cover_art.png")
        fm.createFile(atPath: customFile.path, contents: Data([0x89, 0x50, 0x4E, 0x47]))
        let collected = BatchAttachmentScanner.collectAttachments(from: [root, customFile])
        let collectedNames = collected.map(\.lastPathComponent)
        #expect(collectedNames == ["Credits.woff2", "MainDialogue.ttf", "SignsFont.otf", "cover_art.png"])
        #expect(!collectedNames.contains("NestedFont.ttf"))
    }

    @Test("Auto Mux pairs default 1 subtitle track, 2+ subtitle tracks, rejects season mismatches, and supports Video + Attachments-only")
    func autoMuxMultiTrackPairing() {
        // 1. Default single subtitle track (exact stem auto-verifies; heuristic starts unverified)
        let videos = [
            URL(fileURLWithPath: "/vid/Sample Series - 01.mkv"),
            URL(fileURLWithPath: "/vid/[Group] Sample Series S01E02 (BD 1080p).mkv"),
            URL(fileURLWithPath: "/vid/Sample.Series.S02E05.mkv"),
        ]
        let track1Subs = [
            URL(fileURLWithPath: "/sub1/Sample Series - 01.ass"),
            URL(fileURLWithPath: "/sub1/Sample_Series_00002.ass"),
            URL(fileURLWithPath: "/sub1/Sample.Series.S01E05.ass"), // Season conflict with S02E05!
        ]

        let singleTrackDrafts = EpisodePairing.pairForMux(videos: videos, subtitleTrackLists: [track1Subs])
        let ep1 = singleTrackDrafts.first { $0.videoFile?.lastPathComponent == "Sample Series - 01.mkv" }
        #expect(ep1 != nil)
        #expect(ep1?.subtitleFiles.first??.lastPathComponent == "Sample Series - 01.ass")
        #expect(ep1?.matchKind == .exactFilename)
        #expect(ep1?.isVerified == true)

        let ep2 = singleTrackDrafts.first { $0.videoFile?.lastPathComponent == "[Group] Sample Series S01E02 (BD 1080p).mkv" }
        #expect(ep2 != nil)
        #expect(ep2?.subtitleFiles.first??.lastPathComponent == "Sample_Series_00002.ass")
        #expect(ep2?.matchKind == .episodeRegex)
        #expect(ep2?.isVerified == false)

        // Season mismatch S02E05 vs S01E05 must NEVER cross-match!
        let s02Row = singleTrackDrafts.first { $0.videoFile?.lastPathComponent == "Sample.Series.S02E05.mkv" }
        #expect(s02Row != nil)
        #expect(s02Row?.subtitleFiles.first ?? nil == nil)
        let orphanS01Sub = singleTrackDrafts.first { $0.videoFile == nil && $0.subtitleFiles.first??.lastPathComponent == "Sample.Series.S01E05.ass" }
        #expect(orphanS01Sub != nil)

        // 2. Multi-subtitle track pairing (Track 1 Dialogue + Track 2 Signs & Songs)
        let track2Subs = [
            URL(fileURLWithPath: "/sub2/Sample Series - 01.srt"),
            URL(fileURLWithPath: "/sub2/Sample_Series_02_Signs.ass"),
        ]
        let multiTrackDrafts = EpisodePairing.pairForMux(
            videos: Array(videos.prefix(2)),
            subtitleTrackLists: [track1Subs.prefix(2).map { $0 }, track2Subs]
        )
        #expect(multiTrackDrafts.count == 2)
        #expect(multiTrackDrafts[0].subtitleFiles.count == 2)
        #expect(multiTrackDrafts[0].subtitleFiles[0]?.lastPathComponent == "Sample Series - 01.ass")
        #expect(multiTrackDrafts[0].subtitleFiles[1]?.lastPathComponent == "Sample Series - 01.srt")
        #expect(multiTrackDrafts[0].isVerified == true)
        #expect(multiTrackDrafts[1].subtitleFiles[0]?.lastPathComponent == "Sample_Series_00002.ass")
        #expect(multiTrackDrafts[1].subtitleFiles[1]?.lastPathComponent == "Sample_Series_02_Signs.ass")
        #expect(multiTrackDrafts[1].isVerified == false)

        // 3. Video + Attachments-only mode (empty subtitle track list)
        let attachOnlyDrafts = EpisodePairing.pairForMux(videos: Array(videos.prefix(2)), subtitleTrackLists: [[]])
        #expect(attachOnlyDrafts.count == 2)
        #expect(attachOnlyDrafts.allSatisfy { $0.videoFile != nil && $0.isVerified && $0.subtitleFiles[0] == nil })
    }

    @Test("Manual Mux supports adding/removing subtitle columns, track metadata, strict row pairing, blank slots, and drag compatibility")
    func manualMuxColumnsAndDragCompatibility() {
        var columns = ManualMuxColumns()
        #expect(columns.subtitleColumns.count == 1)
        #expect(columns.subtitleColumns[0].config.language == "eng")
        #expect(columns.subtitleColumns[0].config.isDefault == true)
        #expect(columns.subtitleColumns[0].config.isForced == false)

        let track1ID = columns.subtitleColumns[0].id
        // Cannot remove Track 1 (default column)
        #expect(columns.removeSubtitleColumn(id: track1ID) == false)

        // Add optional Track 2 (Signs & Songs)
        let track2ID = columns.addSubtitleColumn(language: "jpn", isDefault: false, isForced: true, trackName: "Signs & Songs")
        #expect(columns.subtitleColumns.count == 2)
        #expect(columns.title(for: .subtitle(track1ID)) == "Subtitles 1")
        #expect(columns.title(for: .subtitle(track2ID)) == "Subtitles 2")
        #expect(columns.subtitleColumns[1].config.summaryBadge == "jpn · Signs & Songs · Forced")

        // Strict row-index pairing (zero auto-match) + blank alignment slot
        columns.insert(
            urls: [URL(fileURLWithPath: "/v/Ep12.mkv"), URL(fileURLWithPath: "/v/Ep01.mkv")],
            into: .video,
            expandDirectories: false
        )
        columns.insert(
            urls: [URL(fileURLWithPath: "/s1/Unrelated.ass")],
            into: .subtitle(track1ID),
            expandDirectories: false
        )
        columns.insertBlankSlot(in: .subtitle(track1ID), at: 0)

        // Without attachments: Row 0 has video + blank sub -> incomplete; Row 1 has video + Unrelated.ass -> ready
        #expect(columns.rowCount == 2)
        #expect(columns.row(at: 0, hasBatchAttachments: false).isReady == false)
        #expect(columns.row(at: 1, hasBatchAttachments: false).isReady == true)
        #expect(columns.row(at: 1, hasBatchAttachments: false).videoURL?.lastPathComponent == "Ep01.mkv")
        #expect(columns.row(at: 1, hasBatchAttachments: false).subtitleURL(for: track1ID)?.lastPathComponent == "Unrelated.ass")

        // With Batch Attachments present: Row 0 (Video + Attachments only) becomes ready!
        #expect(columns.row(at: 0, hasBatchAttachments: true).isReady == true)
        #expect(columns.readyRowCount(hasBatchAttachments: true) == 2)

        // Removing Track 2 succeeds and reverts Track 1 title back to "Subtitles"
        #expect(columns.removeSubtitleColumn(id: track2ID) == true)
        #expect(columns.subtitleColumns.count == 1)
        #expect(columns.title(for: .subtitle(track1ID)) == "Subtitles")

        // Drag compatibility across .media, .subtitle, and .attachment
        #expect(FileBrowserItemKind.media.acceptsMuxColumn(.video) == true)
        #expect(FileBrowserItemKind.media.acceptsMuxColumn(.subtitle(track1ID)) == false)
        #expect(FileBrowserItemKind.media.acceptsAttachmentsDrop == false)

        #expect(FileBrowserItemKind.subtitle.acceptsMuxColumn(.subtitle(track1ID)) == true)
        #expect(FileBrowserItemKind.subtitle.acceptsMuxColumn(.video) == false)
        #expect(FileBrowserItemKind.subtitle.acceptsAttachmentsDrop == false)

        #expect(FileBrowserItemKind.attachment.acceptsMuxColumn(.video) == false)
        #expect(FileBrowserItemKind.attachment.acceptsMuxColumn(.subtitle(track1ID)) == false)
        #expect(FileBrowserItemKind.attachment.acceptsAttachmentsDrop == true)

        // FileBrowserEntry identifies fonts as .attachment and respects .attachments filter
        let fontEntry = FileBrowserEntry(url: URL(fileURLWithPath: "/fonts/Main.otf"), isDirectory: false)
        #expect(fontEntry.kind == .attachment)
        #expect(fontEntry.isAttachment == true)
    }

    @Test("MKVMergeCommandBuilder emits strictly additive args, track metadata flags, attachments, and skips duplicate attachments")
    func mkvMergeCommandArgumentGeneration() {
        let plan = MKVMergeCommandBuilder.buildArguments(
            outputPath: "/out/Merged Files/Ep01.mkv",
            videoPath: "/vid/Ep01.mkv",
            subtitles: [
                MuxSubtitleInput(filepath: "/sub/Ep01_EN.ass", language: "eng", trackName: "English Dialogue", isDefault: true, isForced: false),
                MuxSubtitleInput(filepath: "/sub/Ep01_Signs.ass", language: "jpn", trackName: "", isDefault: false, isForced: true),
            ],
            attachments: [
                "/fonts/AlreadyEmbedded.ttf",
                "/fonts/NewFont.otf",
                "/fonts/newfont.otf", // duplicate in input list (case-insensitive)
            ],
            existingAttachmentNames: ["alreadyembedded.ttf"]
        )

        // Strictly additive: NEVER passes -S / --no-subtitles / -M / --no-attachments
        #expect(!plan.arguments.contains("-S"))
        #expect(!plan.arguments.contains("--no-subtitles"))
        #expect(!plan.arguments.contains("-M"))
        #expect(!plan.arguments.contains("--no-attachments"))

        #expect(plan.arguments == [
            "-o", "/out/Merged Files/Ep01.mkv",
            "/vid/Ep01.mkv",
            "--language", "0:eng",
            "--track-name", "0:English Dialogue",
            "--default-track-flag", "0:1",
            "--forced-display-flag", "0:0",
            "/sub/Ep01_EN.ass",
            "--language", "0:jpn",
            "--default-track-flag", "0:0",
            "--forced-display-flag", "0:1",
            "/sub/Ep01_Signs.ass",
            "--attach-file", "/fonts/NewFont.otf",
        ])
        #expect(plan.attachedPaths == ["/fonts/NewFont.otf"])
        #expect(plan.skippedDuplicates == ["AlreadyEmbedded.ttf", "newfont.otf"])
    }
}
