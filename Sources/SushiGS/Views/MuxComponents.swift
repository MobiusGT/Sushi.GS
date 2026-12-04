import AppKit
import SwiftUI
import SushiGSKit
import UniformTypeIdentifiers

// MARK: - Per-Subtitle-Track Metadata Popover (Manual Mux Headers & Auto Mux Stage 2)

struct MuxTrackMetadataPopover: View {
    let trackTitle: String
    @Binding var config: MuxSubtitleTrackConfig
    var canRemoveTrack: Bool = false
    var onRemoveTrack: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var useCustomLanguage = false

    private let customTag = "__custom__"

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            HStack(alignment: .firstTextBaseline) {
                Label("\(trackTitle) Metadata", systemImage: "captions.bubble")
                    .font(.headline)
                Spacer(minLength: Space.sm)
                Text(config.summaryBadge)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Space.md, verticalSpacing: Space.sm) {
                GridRow {
                    Text("Language")
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)

                    VStack(alignment: .leading, spacing: Space.xs) {
                        Picker("Language", selection: languagePickerBinding) {
                            ForEach(MuxLanguageCatalog.common) { opt in
                                Text(opt.label).tag(opt.code)
                            }
                            Divider()
                            Text("Custom Code…").tag(customTag)
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .hoverDescription(SushiHelpText.muxTrackLanguage)

                        if useCustomLanguage || !MuxLanguageCatalog.isCommon(config.language) {
                            TextField("ISO 639-2 / BCP-47 (e.g. ita, en-US)", text: $config.language)
                                .textFieldStyle(.roundedBorder)
                                .controlSize(.small)
                                .hoverDescription(SushiHelpText.muxTrackLanguage)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                GridRow {
                    Text("Track Name")
                        .foregroundStyle(.secondary)

                    TextField("Optional (e.g. Dialogue, Signs & Songs)", text: $config.trackName)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .hoverDescription(SushiHelpText.muxTrackName)
                }

                GridRow {
                    Text("Flags")
                        .foregroundStyle(.secondary)

                    HStack(spacing: Space.lg) {
                        Toggle("Default", isOn: $config.isDefault)
                            .toggleStyle(.checkbox)
                            .controlSize(.small)
                            .hoverDescription(SushiHelpText.muxTrackDefault)

                        Toggle("Forced", isOn: $config.isForced)
                            .toggleStyle(.checkbox)
                            .controlSize(.small)
                            .hoverDescription(SushiHelpText.muxTrackForced)
                    }
                }
            }

            Divider()

            HStack(spacing: Space.sm) {
                if canRemoveTrack, let onRemoveTrack {
                    Button("Remove Track", role: .destructive) {
                        onRemoveTrack()
                        dismiss()
                    }
                    .controlSize(.small)
                    .hoverDescription("Remove this optional subtitle track from the mux workspace")
                }

                Spacer()

                Button("Done") {
                    config.language = MuxLanguageCatalog.normalizedCode(config.language)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(Space.lg)
        .frame(width: 360)
        .onAppear {
            useCustomLanguage = !MuxLanguageCatalog.isCommon(config.language)
        }
    }

    private var languagePickerBinding: Binding<String> {
        Binding(
            get: {
                if useCustomLanguage || !MuxLanguageCatalog.isCommon(config.language) {
                    return customTag
                }
                return MuxLanguageCatalog.normalizedCode(config.language)
            },
            set: { selected in
                if selected == customTag {
                    useCustomLanguage = true
                } else {
                    useCustomLanguage = false
                    config.language = selected
                }
            }
        )
    }
}

// MARK: - Compact Inline Subtitle Track Metadata Controls (Auto Mux Stage 1 Cards)

struct MuxTrackMetadataInlineControls: View {
    @Binding var config: MuxSubtitleTrackConfig
    @State private var useCustomLanguage = false

    private let customTag = "__custom__"

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.sm) {
                Picker("Language", selection: languagePickerBinding) {
                    ForEach(MuxLanguageCatalog.common) { opt in
                        Text(opt.code).tag(opt.code)
                    }
                    Divider()
                    Text("Custom…").tag(customTag)
                }
                .labelsHidden()
                .controlSize(.small)
                .frame(width: 84)
                .hoverDescription(SushiHelpText.muxTrackLanguage)

                if useCustomLanguage || !MuxLanguageCatalog.isCommon(config.language) {
                    TextField("Code", text: $config.language)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .frame(width: 64)
                        .hoverDescription(SushiHelpText.muxTrackLanguage)
                }

                Toggle("Default", isOn: $config.isDefault)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .hoverDescription(SushiHelpText.muxTrackDefault)

                Toggle("Forced", isOn: $config.isForced)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .hoverDescription(SushiHelpText.muxTrackForced)

                Spacer(minLength: 0)
            }

            TextField("Track Name (optional, e.g. Dialogue or Signs)", text: $config.trackName)
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .hoverDescription(SushiHelpText.muxTrackName)
        }
        .onAppear {
            useCustomLanguage = !MuxLanguageCatalog.isCommon(config.language)
        }
    }

    private var languagePickerBinding: Binding<String> {
        Binding(
            get: {
                if useCustomLanguage || !MuxLanguageCatalog.isCommon(config.language) {
                    return customTag
                }
                return MuxLanguageCatalog.normalizedCode(config.language)
            },
            set: { selected in
                if selected == customTag {
                    useCustomLanguage = true
                } else {
                    useCustomLanguage = false
                    config.language = selected
                }
            }
        )
    }
}

// MARK: - Batch Attachments Drop Card (Auto Mux Stage 1)

struct BatchAttachmentsCard: View {
    let attachments: [URL]
    let isDisabled: Bool
    let onAddFiles: () -> Void
    let onAddFolder: () -> Void
    let onDropURLs: @MainActor ([URL]) -> Void
    let onRemove: (URL) -> Void
    let onClear: () -> Void

    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.md) {
            HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                Label("Batch Attachments", systemImage: "paperclip")
                    .font(.headline)

                Text("\(attachments.count)")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(attachments.isEmpty ? .secondary : Palette.accentText)
                    .padding(.horizontal, Space.sm)
                    .padding(.vertical, 2)
                    .background(
                        attachments.isEmpty ? Surfaces.cardHover : Palette.accent.opacity(0.14),
                        in: Capsule()
                    )

                Text("Applied to every muxed MKV · Folders scan top-level files only")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: Space.sm)

                Button("Add Files…", systemImage: "doc.badge.plus", action: onAddFiles)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(isDisabled)
                    .hoverDescription("Select one or more font or auxiliary files to attach to every muxed MKV")

                Button("Add Folder…", systemImage: "folder.badge.plus", action: onAddFolder)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(isDisabled)
                    .hoverDescription("Add immediate top-level files from a folder (1 layer deep; nested subfolders are ignored)")

                if !attachments.isEmpty {
                    Button("Clear Attachments", action: onClear)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(isDisabled)
                        .hoverDescription("Remove all files from Batch Attachments")
                }
            }

            if attachments.isEmpty {
                HStack(spacing: Space.sm) {
                    Image(systemName: "textformat")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Text("Optional — drop fonts (.ttf, .otf, .ttc, .woff2), individual files, or a fonts folder (1 layer deep). Video + Attachments-only muxing is supported.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, Space.xs)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.sm) {
                        ForEach(attachments, id: \.path) { url in
                            AttachmentFileChip(
                                url: url,
                                isDisabled: isDisabled,
                                onRemove: { onRemove(url) }
                            )
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .padding(Space.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            isTargeted ? Palette.accent.opacity(0.10) : (attachments.isEmpty ? Surfaces.dropZone : Surfaces.card),
            in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                .strokeBorder(
                    isTargeted ? Palette.accent : Surfaces.hairline,
                    style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: attachments.isEmpty ? [6, 4] : [])
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
            guard !isDisabled else { return false }
            return DroppedFileURLLoader.load(from: providers, completion: onDropURLs)
        }
        .hoverDescription(SushiHelpText.batchAttachments)
    }
}

// MARK: - Compact Collapsible Batch Attachments Strip (Auto Mux Stage 2 & Manual Mux)

struct BatchAttachmentsStrip: View {
    let attachments: [URL]
    let isDisabled: Bool
    var isExternalDragHighlighted: Bool = false
    var isExternalDragDimmed: Bool = false
    let onAddFiles: () -> Void
    let onAddFolder: () -> Void
    let onDropURLs: @MainActor ([URL]) -> Void
    var onCommitBrowserAttachmentDrop: (@MainActor () -> Bool)?
    let onRemove: (URL) -> Void
    let onClear: () -> Void

    @State private var isExpanded = false
    @State private var isDropTargeted = false

    private var highlightActive: Bool {
        isDropTargeted || isExternalDragHighlighted
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            HStack(spacing: Space.sm) {
                Button {
                    isExpanded.toggle()
                } label: {
                    HStack(spacing: Space.xs) {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 12)
                        Label("Batch Attachments", systemImage: "paperclip")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.primary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverDescription("Expand or collapse the Batch Attachments tray")

                Text(countLabel)
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(attachments.isEmpty ? .secondary : Palette.accentText)
                    .padding(.horizontal, Space.sm)
                    .padding(.vertical, 2)
                    .background(
                        attachments.isEmpty ? Surfaces.cardHover : Palette.accent.opacity(0.14),
                        in: Capsule()
                    )

                if isExternalDragHighlighted {
                    Text("Drop here to attach to every MKV")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Palette.accentText)
                        .lineLimit(1)
                } else if attachments.isEmpty {
                    Text("Drop fonts, files, or a folder (1 layer deep)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else if !isExpanded {
                    Text(collapsedPreviewText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: Space.sm)

                Button("Add Files…", systemImage: "doc.badge.plus", action: onAddFiles)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(isDisabled)
                    .hoverDescription("Add individual font or auxiliary attachment files")

                Button("Add Folder…", systemImage: "folder.badge.plus", action: onAddFolder)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(isDisabled)
                    .hoverDescription("Add immediate top-level files from a folder (1 layer deep; skips nested subfolders)")

                if !attachments.isEmpty {
                    Button("Clear", action: onClear)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(isDisabled)
                        .hoverDescription("Clear all Batch Attachments")
                }
            }

            if isExpanded {
                if attachments.isEmpty {
                    Text("No files attached yet. Drop individual files, groups of files, or a folder (scanned 1 layer deep only) — attached to every muxed MKV with duplicate filename protection.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: Space.sm) {
                            ForEach(attachments, id: \.path) { url in
                                AttachmentFileChip(
                                    url: url,
                                    isDisabled: isDisabled,
                                    onRemove: { onRemove(url) }
                                )
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .padding(.horizontal, Space.md)
        .padding(.vertical, Space.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            highlightActive ? Palette.accent.opacity(0.10) : Surfaces.card,
            in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                .strokeBorder(
                    highlightActive ? Palette.accent : Surfaces.hairline,
                    lineWidth: highlightActive ? 2 : 1
                )
        )
        .opacity(isExternalDragDimmed ? 0.45 : 1.0)
        .contentShape(RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
        .onDrop(of: [.json, .fileURL], isTargeted: $isDropTargeted) { providers in
            guard !isDisabled else { return false }
            if let commitLocal = onCommitBrowserAttachmentDrop, commitLocal() {
                return true
            }
            return DroppedFileURLLoader.load(from: providers, completion: onDropURLs)
        }
    }

    private var countLabel: String {
        attachments.isEmpty ? "0" : "\(attachments.count) \(attachments.count == 1 ? "file" : "files")"
    }

    private var collapsedPreviewText: String {
        let names = attachments.prefix(3).map(\.lastPathComponent)
        let extra = attachments.count - names.count
        return extra > 0 ? "\(names.joined(separator: ", ")) +\(extra) more" : names.joined(separator: ", ")
    }
}

struct AttachmentFileChip: View {
    let url: URL
    let isDisabled: Bool
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: BatchAttachmentScanner.isFontFile(url) ? "textformat" : "paperclip")
                .font(.caption2)
                .foregroundStyle(Palette.accentText)

            Text(url.lastPathComponent)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 180, alignment: .leading)

            Button {
                onRemove()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)
            .hoverDescription("Remove \(url.lastPathComponent) from Batch Attachments")
        }
        .padding(.horizontal, Space.sm)
        .padding(.vertical, Space.xs)
        .background(.background, in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.xs, style: .continuous)
                .strokeBorder(Surfaces.hairline, lineWidth: 1)
        )
        .help(url.path)
    }
}

// MARK: - Mux Warning Banner (Mirrors WarningBannerView for MuxJob)

struct MuxWarningBannerView: View {
    let job: MuxJob
    let onJumpToWarning: (SyncWarning) -> Void

    var body: some View {
        if let summary = job.warningBannerSummary {
            VStack(alignment: .leading, spacing: Space.sm) {
                HStack(alignment: .firstTextBaseline, spacing: Space.sm) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Surfaces.statusWarning)
                    Text("MKVMerge Warning")
                        .font(.headline)
                    Spacer()
                    if let first = job.warnings.first {
                        Button("Jump to Warning") {
                            onJumpToWarning(first)
                        }
                        .controlSize(.small)
                        .help("Scroll the Log Inspector to the first flagged line")
                    }
                }
                Text(summary)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(Space.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Surfaces.warningBannerFill, in: RoundedRectangle(cornerRadius: Radius.md, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.md, style: .continuous)
                    .strokeBorder(Surfaces.warningBannerBorder.opacity(0.45), lineWidth: 1)
            )
        }
    }
}
