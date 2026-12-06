<p align="center"><img src="AppIcon.png" width="160" alt="CopyBar app icon"></p>
<h1 align="center">CopyBar</h1>
<p align="center">Grab text anywhere. Keep it local.</p>
<p align="center">macOS 14+ · Apple silicon · Swift · MIT</p>

**English** · [Українська](README.uk.md) · [Русский](README.ru.md)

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

Download **CopyBar-0.6.2.dmg** from [Releases](https://github.com/morphinephotographer/CopyBar/releases), open it and drag **CopyBar.app** into **Applications**. A ZIP with the application and source is also provided with the release.

Requires **macOS 14 or later**. The distributed 0.6.2 build is for **Apple silicon**. It is ad hoc signed and is not notarized with an Apple Developer ID. macOS may require approval in **System Settings → Privacy & Security** before the first launch. Only approve a build whose source you trust.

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

Download and extract [CopyBar-0.6.2-Source.zip](CopyBar-0.6.2-Source.zip). Install Xcode Command Line Tools, then run from the extracted source folder:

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
