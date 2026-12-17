# Changelog

## 0.8.6 preview (build 31)

- Commit intermediate checkpoints and each published output to the task queue before the worker continues.
- Stop processing on checkpoint persistence failure; keep checkpoints available for retry, and notify completion only after persistence succeeds.
- Add regressions for a blocked queue file and a subsequent successful retry.

## 0.8.5 preview (build 30)

- Verify long Whisper cancellation after actual process launch, without depending on progress text.
- Add a bounded cancellation regression for a running child process.
- Offer an opt-in Turbo Q5 + Metal recommendation on Apple silicon, clearer language guidance, and readable reported language in the editor. Existing defaults remain unchanged.

## 0.8.4 preview (build 29)

- Journal regular-file export destinations before rename; recover already-published bytes after interruption without duplicate output.
- Keep checkpoints until completed job state is saved, and never overwrite changed user output during recovery.
- Independently compare two Whisper models on multilingual fixtures; make explicit language guidance visible.

## 0.8.3 preview (build 28)

- Stage raw Whisper JSON and temporary PCM privately and clean them on exit.
- Publish five export formats together; no partial bundle on failure.
- Reset partial native audio preparation before FFmpeg fallback.
- Add multilingual explicit/automatic language tests and long-recording cancellation CI suite, using synthetic speech only.

## 0.8.2 preview (build 27)

- Build whisper.cpp 1.8.2 from its pinned upstream commit and bundle the signed CLI.
- Pin model SHA-256 and download revision; avoid reliance on mutable release metadata.
- Require actual local speech recognition in CI before packaging.
- Show the built-in engine as non-removable in settings.

## 0.8.1 preview (build 26)

- Local Whisper first-use engine/model installation with resumable, checksum-verified model download.
- Completion popup and direct open/copy from tasks.
- Transcript editor search, full-text view, duration, word count and safe save/export.
- Validate model receipts, progress callbacks and transcript timestamps.
- Add an English synthetic-speech inference smoke test to CI.

## 0.8.0 preview (build 25)

- Context panel with one-click queueing, visible defaults, settings and confirmation.
- Preserve an interacting panel and anchor its expanded view to the original screen.
- Recognize URL clipboard objects and direct image, audio and video links.
- Download direct media through the native downloader before applying local actions.
- Respect media and transcription preferences; avoid incompatible mixed-batch formats.
- Reuse last conversion format without accidentally resizing images.

## 0.7.9 preview (build 24)

- Wait for URLSession resume data before releasing a cancelled download slot.
- Clear invalid resume data and preserve verified downloads as checkpoints.
- Correct pause/cancel precedence and reset stale retry progress.
- Reject empty checkpoints and prepare Whisper during processing.
- Offer pause for media downloads, with regression checks.

## 0.7.8 UX2 (build 23)

- History search and active task count.
- Reuse single-media job download folders across retries.
- Distinguish HTTP response failures, disk space and file size limits.
- Add regression checks and macOS CI packaging.

## 0.7.8 preview

Queued media playlists reuse their job-specific download folder across retries.
Each attempt exports only the final files reported for its current playlist.

## 0.7.7 preview

Retry restores missing exports by position and reuses surviving files later in the same batch.

## 0.7.6 preview

Add playlist item ranges within positions 1–100 and indexed output filenames.
Preserve compatibility with old queue records. Ignore hidden range fields in
single-video mode and use automatic format selection across playlist items.
Verify two video items and a non-first audio-only range from a real playlist.


## 0.7.5 preview

Validate real YouTube video, audio and subtitle downloads using the official
Sintel source. Replace the unavailable legacy test source and classify its exact
error wording. Expose manual/automatic subtitle languages from source metadata
and report missing subtitles separately from an unavailable video.


## 0.7.4 preview

Complete on-demand media dependency installation and fix broken FFmpeg latest
redirects by resolving signed/checksummed release assets from the publisher page.
Keep audio with selected video streams, enforce automatic resolution limits,
forward audio export settings, isolate download attempts and filter partial or
bookkeeping files out of results. Classify common source/format/network errors
without exposing private URLs. Restrict download controls to supported containers.


## 0.7.3 preview

Save edited transcripts back to JSON with a Save button and Command-S. Preserve
source references, segment IDs and timestamps; export other formats again after
editing. Audio originals cannot be used as edit-save destinations.


## 0.7.2 preview

Fix ZIP component installation after the archive destination safety change.
Validate the actual Whisper installer, model download and local transcription.
Drain long engine output without retaining transcript text in subprocess buffers;
enable intermediate progress, complete progress after export, and check
cancellation during transcript export. Report silent/empty recognition clearly.
Protect subtitle timestamp rendering against numeric overflow. Add deterministic
installer/parser regressions and opt-in synthetic speech validation.

## 0.7.1 preview

Create one ZIP, TAR or TAR.GZ from multiple local files/folders, including mixed
types and duplicate filenames. Add bounded streaming GZIP/TAR.GZ extraction,
cancel-aware archive input copying, partial-output cleanup and isolated queue
regressions. Preserve existing task JSON compatibility and flush shutdown state
through the revision-ordered persistence writer. Retry missing exported results
from the last available checkpoint. See TEST_REPORT.md for executed validation.

## 0.7.0 preview

Extend the existing CopyBar with private clipboard classification, typed file
history, floating/history actions, drag/drop, persistent task queues and workflows.
Add native direct/media download adapters, verified optional engine/model managers,
native image/audio/video/PDF processing, safe archives, Post Instagram exports and
local Whisper transcription with seven output formats. Preserve existing UI/OCR
and capybara artwork. See TEST_REPORT.md for executed tests and remaining scope.
