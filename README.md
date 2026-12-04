<div align="center">
  <h1>Sushi.GS (Gas Station Sushi)</h1>
  <img src="Icon/AppIcon.icon/Assets/tamago.png" width="160" alt="Sushi.GS macOS app icon">
  <p><strong>Native macOS GUI for audio-based subtitle retiming (Sushi) and batch MKV muxing</strong></p>
  <p>
    <a href="https://github.com/MobiusGT/Sushi.GS/releases"><img src="https://img.shields.io/github/v/release/MobiusGT/Sushi.GS?style=flat-square&color=blue" alt="Latest Release"></a>
    <img src="https://img.shields.io/badge/license-MIT-blue?style=flat-square" alt="MIT License">
    <img src="https://img.shields.io/badge/platform-macOS%2026%2B%20(Apple%20Silicon)-lightgrey?style=flat-square" alt="Platform: macOS 26+ Apple Silicon">
  </p>
</div>

**Sushi.GS** ("Gas Station Sushi") is a native Apple Silicon (`arm64`) SwiftUI app for macOS that wraps [`C1fer/sushi-batch`](https://github.com/C1fer/sushi-batch) and [`C1fer/sushi-next`](https://github.com/C1fer/sushi-next) (`sushi-sub-next`) for automatic audio-based subtitle synchronization, alongside direct `mkvmerge` batch muxing. It syncs embedded or external `.ass`, `.srt`, `.ssa`, `.sub`, and `.vtt` subtitles—such as WEB-DL or fansub tracks—to Blu-ray (BD Remux) video without breaking ASS typesetting, and provisions all required tools inside the app with no Terminal setup.

## Screenshots

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/single-episode.png" alt="Sushi.GS Single Episode subtitle sync workspace and Live Log Inspector on macOS">
      <br><strong>Single Episode &amp; Live Log Inspector</strong>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/batch-intake.png" alt="Sushi.GS Auto Batch folder intake for embedded and external subtitles">
      <br><strong>Auto Batch Intake</strong>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/batch-queue.png" alt="Sushi.GS Auto Batch episode pairing queue and track selector">
      <br><strong>Auto Batch Queue</strong>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/manual-batch.png" alt="Sushi.GS Manual Batch file browser and side-by-side episode pairing">
      <br><strong>Manual Batch</strong>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/screenshots/auto-mux.png" alt="Sushi.GS Auto Mux multi-track MKV subtitle queue and Batch Attachments">
      <br><strong>Auto Mux &amp; Batch Attachments</strong>
    </td>
    <td width="50%" align="center">
      <img src="docs/screenshots/manual-mux.png" alt="Sushi.GS Manual Mux file browser, subtitle track metadata, and Batch Attachments">
      <br><strong>Manual Mux</strong>
    </td>
  </tr>
  <tr>
    <td colspan="2" align="center">
      <img src="docs/screenshots/dependencies.png" width="50%" alt="Sushi.GS in-app Dependency Manager for uv, sushi-batch, ffmpeg, and mkvmerge">
      <br><strong>In-App Dependency Manager</strong>
    </td>
  </tr>
</table>

## Workspaces

| Workspace | Purpose | Input |
| :--- | :--- | :--- |
| **Single Episode** | Retime one episode via Sushi audio matching | Source video, target video, and embedded or external subtitles |
| **Auto Batch** | Automatically pair and retime full seasons | 2 folders (embedded subtitles) or 3 folders (external subtitles) |
| **Manual Batch** | Row-by-row episode pairing without auto-matching | Built-in file browser with side-by-side video and subtitle columns |
| **Auto Mux** | Batch-add subtitles and fonts to MKVs via `mkvmerge` (no retiming) | Matched video/subtitle folders plus optional shared attachments |
| **Manual Mux** | Manually pair videos, multi-track subtitles, and attachments for `mkvmerge` | Built-in file browser with per-track metadata and shared attachments |

## Features

- **Season-Safe Episode Pairing:** Strips release-group brackets and codec/resolution noise (`1080p`, `x265`, `BD Remux`, CRC hashes), normalizes `S##E##`, zero-padded BDMV numbering (`00001`), revisions (`01v2`), specials (`01.5`), and extras (`OVA`, `NCOP`/`NCED`), prevents cross-season mismatches, auto-verifies exact filename stems, and flags heuristic matches for review.
- **Track Matching & Sushi Controls:** Inspects streams via `ffprobe` and `mkvmerge -J` to match any source/target audio tracks and pick embedded or external subtitles. Exposes key Sushi flags (**24 kHz HQ**, **Window**, **Max Window**, **Keyframe Snapping**, **Chapters**), lossless audio re-encoding (**Opus**, **AAC**, **EAC-3**), optional `aegisub-cli` subtitle resolution resampling, and reusable presets.
- **Additive MKV Muxing & Batch Attachments:** Preserves all existing video, audio, subtitle, chapter, and attachment streams while writing output non-destructively to `Merged Files/`. Supports multiple subtitle tracks per episode (ISO 639-2 / BCP-47 language, Default, Forced, and track name metadata) and shared font/file attachments (individual files or 1-level folder scans) that skip duplicate filenames already in the MKV.
- **Live Log & Audio-Sync Warnings:** Real-time filterable Log Inspector that flags max-window fallbacks, broken segments, high audio diff scores, and sudden shift jumps with one-click jump-to-warning.
- **Zero-Terminal Dependency Manager:** Installs and updates `uv`, isolated Python 3.13, `sushi-batch` + `sushi-sub-next`, standalone Apple Silicon `ffmpeg`/`ffprobe`, and optional `mkvmerge` and `opusenc` inside `~/Library/Application Support/Sushi.GS/`.

## Installation

**Requirements:** Apple Silicon Mac (`arm64`), macOS 26+.

1. Download the latest `.dmg` from [GitHub Releases](https://github.com/MobiusGT/Sushi.GS/releases) and drag `Sushi.GS.app` into `Applications`.
2. Open **Dependencies** inside the app to install the Sync toolchain (`uv`, Python 3.13, `sushi-batch`, `ffmpeg`/`ffprobe`) or just `mkvmerge` for mux-only workflows.

**Gatekeeper (ad-hoc signed builds):** If macOS blocks the first launch, click **Open Anyway** in **System Settings → Privacy & Security**, or run:

```bash
xattr -cr /Applications/Sushi.GS.app
```

## FAQ

### How does Sushi.GS sync subtitles without breaking ASS typesetting?
Sushi.GS runs [`C1fer/sushi-batch`](https://github.com/C1fer/sushi-batch) and [`C1fer/sushi-next`](https://github.com/C1fer/sushi-next) (`sushi-sub-next`), which compare audio fingerprints between the source and target videos to calculate per-segment shifts while leaving ASS styles and typesetting intact.

### Does Sushi.GS bundle GPL binaries, fork `sushi-batch`, or modify system Python?
No. The app bundles only the SwiftUI frontend and a thin Python bridge (`worker.py`); no third-party GPL/LGPL binaries (`ffmpeg`, `mkvmerge`) ship inside the `.dmg`. All runtime tools, managed Python 3.13 (`uv`), presets, and logs stay isolated in `~/Library/Application Support/Sushi.GS/`, and upstream `sushi-batch` updates install in one click from **Dependencies**.

### Can I batch-mux subtitles and fonts into MKVs without running Sushi?
Yes. Install `mkvmerge` in **Dependencies** and use **Auto Mux** or **Manual Mux** to add multiple subtitle tracks and shared font/file attachments—or mux video and attachments alone—directly into new MKVs without retiming.

## Building from Source

Requires an Apple Silicon Mac running **macOS 26+** and **Xcode 26+** (Swift 6.2+).

```bash
git clone https://github.com/MobiusGT/Sushi.GS.git
cd Sushi.GS

swift test                  # Run unit tests
./build.sh --open           # Build Release arm64 app to ~/Applications/Sushi.GS.app
scripts/build_dmg.sh        # Package dist/Sushi.GS-<version>-arm64.dmg + .sha256
```

To sign and notarize a release `.dmg` instead of ad-hoc signing (`-`):

```bash
CODESIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="your-notarytool-profile" \
scripts/build_dmg.sh
```

*(Also supports `APPLE_ID`, `APPLE_TEAM_ID`, and `APPLE_APP_SPECIFIC_PASSWORD` instead of `NOTARY_PROFILE`.)*

## Credits

- **Sushi ecosystem:** [`C1fer/sushi-batch`](https://github.com/C1fer/sushi-batch) · [`C1fer/sushi-next`](https://github.com/C1fer/sushi-next) (`sushi-sub-next`) · [`FichteFoll/Sushi`](https://github.com/FichteFoll/Sushi) (`sushi-sub`) · [`tp7/Sushi`](https://github.com/tp7/Sushi) (original script)
- **Runtime & optional tools:** [`uv`](https://github.com/astral-sh/uv) · [`FFmpeg` / `FFprobe`](https://ffmpeg.org/) · [`MKVToolNix`](https://mkvtoolnix.download/) (`mkvmerge`) · [`opus-tools`](https://opus-codec.org/) (`opusenc`) · [`Aegisub-CLI`](https://github.com/TypesettingTools/Aegisub)
- **User Interface inspiration:** [`machinewu/SubtitleSynchroLauncher`](https://github.com/machinewu/SubtitleSynchroLauncher)

## AI Disclosure

This frontend was fully made by **Gemini 4 Neon Extra High**.

## License

MIT License — see [LICENSE](LICENSE).
