# CopyBar architecture

The existing AppKit application/SwiftUI glass popover, capybara assets, Option-drag,
OCR, shortcuts, bundle identity and `copiedTextHistory` preference key are preserved.

| Component | Responsibility |
| --- | --- |
| SmartContent | Local type/URL classifier, suitable actions, clipboard polling/privacy |
| CopyHistory | Optional typed references/bookmarks; backward-compatible text entries |
| SmartWindows / SmartDrop | Nonactivating suggestions, options, task/results, settings, drop and transcript views |
| SmartTaskManager | MainActor UI state, queue limits, priority, cancellation, resume/retry and persistence |
| WorkflowEngine | Download, local processing and safe export with persisted stage inputs |
| NativeEngines | ImageIO/ColorSync, AVFoundation, VideoToolbox-compatible exports and PDFKit |
| MorphineImageCore | Reused unchanged Post Float32/Lanczos3/JPEG 4:4:4 algorithm |
| Download/dependency adapters | URLSession, yt-dlp, signed/checksummed optional executables and Whisper models |
| Transcription | Local Whisper CLI, timestamped segments, editable text and seven export formats |

Heavy work runs in detached tasks. Jobs reserve at most two downloads, one speech
job and one video encode; other local processing is serialized. Thermal pressure
conservatively limits admission. Restarted unfinished jobs become paused rather
than automatically repeating network operations. Queue persistence is atomic and
revision-ordered. User originals are never removed or replaced.

Archive selections are persisted as one job with a primary reference and optional
additional references; older records decode without migration. Shutdown flushes
through the same locked revision-ordered writer before AppKit exits. Other writes
run off the main actor. Queue validation uses injected temporary state, cache and
output roots, without touching the real user's tasks. GZIP decoding streams in
bounded chunks; TAR uses a checked USTAR subset and ZIP uses a checked central
directory. Failed extraction removes its newly created destination.

Results use Downloads/CopyBar or a selected folder. Support data uses Application
Support/CopyBar and temporary processing uses Caches/CopyBar. No network analysis
is triggered by clipboard changes: metadata fetching and all operations require
an explicit action. Secret/transient markers and password-manager exceptions are
checked before ingestion. No cloud inference or telemetry is present.

See TEST_REPORT.md for actual validation and unfinished scope.
