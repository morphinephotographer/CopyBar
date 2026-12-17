<p align="center"><img src="assets/AppIcon.png" width="160" alt="CopyBar app icon"></p>
<h1 align="center">CopyBar</h1>
<p align="center">Grab text anywhere. Keep it local.</p>
<p align="center">macOS 14+ · Apple silicon · Swift · MIT</p>

**English** · [Українська](docs/README.uk.md) · [Русский](docs/README.ru.md)

## Smart Toolkit preview - 0.8.5

This branch extends CopyBar with private clipboard classification, contextual
actions, drag/drop, persistent tasks, native processing, Post and local Whisper
adapters. Optional tools/models install on demand. The current implementation
and actual Mac tests are documented in [TEST_REPORT.md](TEST_REPORT.md). This
preview does not complete every item in the full specification. Stable 0.6.3
instructions below refer to the existing release. Build with `zsh scripts/build.sh`.

Click a suggested action to queue it with the displayed defaults, or use its adjacent settings control to customize the job. Direct media file URLs are downloaded natively before processing. Mixed file batches expose only compatible actions.

The signed Whisper engine ships with CopyBar; the first transcription downloads only the selected model. Model downloads can resume and are checked against the publisher's pinned SHA-256. Recognition is performed locally. On Apple silicon the job settings offer an opt-in Turbo Q5 + Metal configuration. For Ukrainian and Russian, selecting the known language explicitly is recommended; automatic detection may misidentify short clips. A completion popup opens the transcript editor with search, synchronized timestamps, full-text view, copy and export. Cancelled or failed recognition removes temporary PCM and unpublished transcript files; the five primary exports are published together. Saved edits update the JSON source; export regenerates TXT, subtitles and documents from the current text.

Media actions install missing yt-dlp/FFmpeg/FFprobe components on demand after
an explicit user action; YouTube metadata additionally installs Deno if needed.
Video selections retain an audio track and automatic selection respects the height
limit, with a final FFprobe check. Audio extraction forwards bitrate, sample rate,
channel count and metadata preferences. See TEST_REPORT.md for source-specific
coverage: a public W3C clip passed video/MP3 checks; the official Sintel YouTube
source passed video-with-audio, audio-only and English subtitle downloads.
Available subtitle languages combine manual and automatic captions.
Playlist mode accepts a first/last item range within positions 1–100 and prefixes
filenames with their original playlist index. Single-video format IDs are not
reused across a playlist.

Select or drop several local files/folders and choose **Create Archive** to make
one ZIP, TAR or TAR.GZ. Conflicting filenames receive a numeric suffix. ZIP, TAR,
GZIP and TAR.GZ extraction checks paths, links and expansion limits before publishing
a result. Plain GZIP extracts a single file; TAR archives currently use the USTAR
subset (regular files and directories, without links or extended PAX headers).


## Copy text from anywhere on your screen

Hold **Option**, drag over an area and release: CopyBar recognizes the text and copies it to your clipboard. Paste it with **Command+V**. Read text from images, videos, presentations and interfaces where ordinary selection is unavailable.

## Features

- On-device OCR using Apple Vision, with interactive Live Text selection.
- Option-drag capture and global keyboard shortcuts.
- Recent Copies: the latest 50 texts, with copy, delete and clear controls.
- Compact native interface with light, dark and system themes.
- English, Ukrainian and Russian interface, including automatic system language selection.
- Minimalist menu bar capybara that animates when text is copied; respects Reduce Motion.
- Launch at login and configurable capture behavior.

## Install

Download **CopyBar-0.6.3.dmg** from [Releases](https://github.com/morphinephotographer/CopyBar/releases), open it and drag **CopyBar.app** into **Applications**. A ZIP with the application and source is also provided with the release.

Requires **macOS 14 or later**. The distributed 0.6.3 build is for **Apple silicon**. It is ad hoc signed and is not notarized with an Apple Developer ID. macOS may require approval in **System Settings → Privacy & Security** before the first launch. Only approve a build whose source you trust.

Allow **Screen Recording** to read the selected screen area and **Accessibility** to detect the Option-drag gesture. After replacing an ad hoc build, macOS may require granting these permissions again. Run one version at a time.

## Shortcuts

| Action | Shortcut |
| --- | --- |
| Recognize and copy an area | Hold Option + drag |
| Interactive text selection | Shift + Command + 2 |
| Copy an area | Option + Command + 2 |
| Cancel capture | Escape |
| Paste copied text | Command + V |
| Quit | Command + Q, or right-click the menu bar icon |

## Privacy

OCR runs locally. Screen images stay in memory and are neither saved to disk nor uploaded. The latest 50 copied texts are stored locally in app preferences, up to 20,000 characters per entry. Clear Recent Copies to remove this history. Recognition quality depends on text size, contrast and language; unusual names such as “CopyBar” may be recognized incorrectly.

## Build from source

Install Xcode Command Line Tools, then run from the repository root:

```sh
zsh scripts/build.sh
```

The script builds `dist/CopyBar.app`, creates its icon, applies an ad hoc signature and runs regression checks. It targets the current Mac architecture. The shipped binary was tested on Apple silicon; Intel support has not been verified. History checks can be run separately:

```sh
mkdir -p .build
swiftc -module-cache-path .build/modules -parse-as-library Sources/Grab/History.swift Tests/HistoryValidation.swift -o .build/history-validation
.build/history-validation
```

The internal bundle identifier `com.morphine.grab` preserves compatibility with existing preferences and history.

## License

[MIT](LICENSE) © 2026 morphinephotographer.
