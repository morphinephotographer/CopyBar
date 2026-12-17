# 0.8.6 build 31 draft validation status

Pending macOS CI. New regressions simulate a non-writable queue destination after a stage-one checkpoint, verify that publication is blocked on the first attempt and on retry, then repair the storage destination and verify retry of the processed checkpoint plus persisted completed output. Checkpoint writes are atomic at the file level; this does not guarantee survival of abrupt power loss.

# 0.8.5 build 30 validation status

Pending macOS CI. New tests synchronize cancellation on actual CLI launch (not progress text), require clean output and bounded cancellation latency, and independently exercise a running child process. Model and language recommendations are opt-in; no claim of fixed automatic detection.

Local M1 Pro / 16 GB observation (build 28, one synthetic 31.07-second English clip, four successful nonempty transcripts):

| Model | CPU wall time | Metal wall time | CPU RSS | Metal RSS |
| --- | ---: | ---: | ---: | ---: |
| small-q5_1 | 12.67 s | 1.87 s | 539 MB | 495 MB |
| large-v3-turbo-q5_0 | 14.79 s | 3.21 s | 906 MB | 839 MB |

Metal engine logs confirmed the GPU backend. Single-pass timing (including startup) is not a quality comparison or a measurement of total system/GPU memory. Real multilingual recordings, repeated benchmarks and manual GUI verification remain necessary.

# 0.8.4 build 29 validation status

New regular-file export journal regression tests simulate a crash after rename, edited user destination, and restoring a missing output at its recorded path. Directory exports do not yet have recursive journal identity. Compare small-q5_1 and large-v3-turbo-q5_0 independently even if a language check fails; non-blocking expanded suite, English smoke required. CI 50079070173 passed 196 deterministic checks, English inference and package verification. Extended suite: explicit UK/RU WER 46.2%/30.8% for small Q5 and 30.8%/7.7% for Turbo Q5; auto UK misidentified Czech (small) or Polish (Turbo), while auto RU matched explicit WER. Long cancellation test did not establish cancellation because its progress-text barrier did not trigger before completion.

# 0.8.3 build 28 validation status

New regressions cover transactional transcript bundle publication, invalid input and cancellation. An additional CI suite exercises synthetic Ukrainian and Russian speech, automatic language recognition and cancelling a long English recording during inference. This additional suite is non-blocking (developer fixture/voice availability and synthetic speech quality may vary); the English inference smoke remains mandatory. CI 50072586646 attempt 2 passed 45 deterministic and 148 smart checks (193 total), real English inference and installer checksum verification. Ukrainian forced-language synthetic WER 46.2%; auto detection misidentified it as Czech (WER 130.8%), causing the suite to stop before Russian and cancellation. Those latter scenarios remain unverified for build 28.

# 0.8.2 build 27 validation status

CI 50062677585 passed 45 deterministic and 144 smart checks (189 total), plus the required English CPU inference smoke test. Five nonempty exports verified; DMG checksum validated. Metal and manual GUI not tested.

# 0.8.1 build 26 validation status

New regression tests validate model receipt checks, timestamp/search, progress and edited export safety. CI 50038948332 passed 45 deterministic and 143 smart checks (188 total). The standalone speech smoke failed integrity verification; its step was non-blocking. Build 26 is not verified for actual Whisper inference.

# 0.8.0 build 25 validation status

New deterministic checks cover contextual actions, direct media checkpoint processing, option defaults, duplicate queue feedback and panel geometry. macOS CI run 50023858740 passed 45 deterministic and 129 smart checks (174 total).

# 0.7.9 build 24 validation status

New tests cover cancellation callback ordering, pause/cancel precedence, retry after cancellation and empty checkpoints. macOS CI run 50018639504 passed 45 deterministic and 114 smart checks (159 total).

# UX2 validation status (build 23)

The UX2 archive added regression checks for retry isolation, HTTP failures and size limits. Build 23 passed macOS CI on Apple Silicon (run 50015473372), including 105 smart validation checks. Earlier results below belong to earlier builds.

# CopyBar 0.7.6 preview — validation report

Date: 11 December 2026. Host: Apple Silicon macOS 27.2, Swift 6.4.2.

## Actual results on this Mac

- Native app compiles and ad hoc code-sign verification succeeds.
- 45 existing deterministic OCR geometry, shortcut and Option-drag checks pass.
- 67 native CLI checks pass: URL/domain/credential validation, mixed-batch action
  selection, private clipboard markers, archive path checks, literal child-process
  arguments and cancellation, Display P3 image export, proportional resize/profile
  preservation, byte-identical CopyBar/Post Instagram JPEGs, ZIP inspect/round trip,
  TXT/SRT/VTT/Markdown/JSON/DOCX output and subtitle timestamps.
- 57 checks pass in a separately launched graphical verification app, adding real
  PDFKit optimization/page preservation and PDF transcription export.
- The current CopyBar UI was opened through Finder. The original visual structure,
  new import/task controls, Smart Actions settings and model/engine manager appear.
- On-demand yt-dlp installation succeeded in the app and reports version 2026.12.06.

The 30 archive/queue checks added for 0.7.1 execute actual ZIP/TAR/TAR.GZ
round trips with duplicate Unicode filenames, nested directories and empty files;
plain GZIP and .tar.gz extraction; rejection of truncated/CRC-damaged GZIP,
excessive expansion and symbolic links; refusal to overwrite existing extraction
destinations; grouped queue execution/deduplication; legacy and multi-source JSON;
restart-to-paused recovery; checkpoint export with an unavailable original;
cancellation before publication; and a shutdown flush that cannot be replaced by
an older asynchronous save. These queues use isolated temporary state/output/cache
directories. The graphical harness displayed GUI VALIDATION PASSED and was closed.

The existing main CopyBar UI and optional yt-dlp install observations above were
made during 0.7.0 validation. The 0.7.1 graphical run verifies the processing and
queue regressions plus PDF exports, not every main-window interaction. An existing
AVAssetExportSession Sendable warning remains in Swift 5 language mode; strict
Swift 6 concurrency migration is not claimed.

These are executed checks, not inferred from successful compilation. The 14 tests
reported in an earlier disconnected Linux session are not used as evidence for
this recovered Mac implementation. No downloadable file from that session is
required anymore.

## Important limits and remaining work

This is a preview, not completion of every item in the approved specification.
Actual Whisper accuracy/speed on Russian, Ukrainian and English, long recordings,
all optional engine installations, real-site download/playlist/subtitle scenarios,
video target-size/codec/HDR tests, audio conversions and queue restart/cancellation
under load still require validation. PDF embedded-image extraction is not exposed;
complex PDF images, unrestricted custom workflow editing, background automatic
engine updates and broader archive formats need work. TAR uses a validated USTAR
subset of regular files/directories; PAX/GNU extensions and links are rejected.
GZIP expansion is bounded by 10 GiB and a 200:1 ratio (with a 1 MiB allowance).
Cancellation/restart under sustained media-processing load still needs testing.
HDR re-encoding and gain-map image conversion are rejected to avoid color loss;
compatible original video passthrough is retained. Native image exports expose
JPEG, PNG, HEIC and TIFF. No unsupported encoder availability is claimed.

Clipboard images are stored as references, with a 32 MB per-item and 256 MB image
cache limit. A complete cache-retention policy and Instruments idle CPU/RAM/leak
benchmarks remain open. No performance targets are claimed as measured.

App/ZIP/DMG packaging contains no optional models, clipboard history, preferences,
engine downloads or development caches. Developer ID notarization is not supplied;
the preview uses the project's existing ad hoc signing method.

The recovered working source and logs reside in the local project directory.
This continuation produces local preview packages. No GitHub publication was
attempted in this pass; the earlier publication block remains recorded. The stable
main branch and release are unchanged.

## 0.7.2 speech validation

The production Whisper installer and verified small-q5_1 model download succeeded.
A separate graphical app passed 19 real speech checks using synthesized English,
Ukrainian and Russian recordings, including five exports per language, timestamps,
automatic English detection, CPU-only execution and cancellation. Ukrainian Small
output contained recognition errors; these short synthetic fixtures do not establish
accuracy on human lectures or sustained-load performance. The two-model comparison
and longer cancellation scenario are implemented as opt-in checks but remain unrun.

The final 0.7.2 build passed 45 deterministic and 67 CLI checks. The 57-check
graphical suite above belongs to 0.7.1; it was not rerun for this final build.
Twelve new deterministic checks cover the component installer, Whisper JSON,
empty recognition, long timestamps and draining subprocess output without retention.
Fix the installer regression caused by pre-creating archive extraction directories.
Whisper now reports intermediate progress, drains text output without accumulating
it, checks cancellation while exporting and reports empty recognition explicitly.

## Completed two-model comparison — 11 December 2026

Supersedes the earlier note that the comparison remained unrun. The 0.7.2
binary passed 38 opt-in speech checks in a separately launched GUI application.
Both model downloads/installations were verified by the production managers.

| Synthetic source | Duration | Small q5_1 time / WER | Large v3 Turbo q5_0 time / WER |
| --- | --- | --- | --- |
| English | 6.04 s | 1.03 s / 0% | 2.24 s / 0% |
| Ukrainian | 7.56 s | 0.85 s / 23.1% | 1.95 s / 0% |
| Russian | 5.80 s | 0.76 s / 0% | 1.79 s / 0% |

WER uses lowercase letter-only words and ignores punctuation. Single runs on
short macOS synthesized phrases are smoke checks, not a human-speech benchmark.
Large v3 Turbo corrected Small's Ukrainian errors in this fixture. Both models
passed intermediate progress, five exports and source-bounded timestamps.
Automatic language detection, CPU execution and cancellation two seconds into
a long synthetic source also passed, leaving no completed transcript. This does
not establish hour-long completion, peak memory, or universal recognition accuracy.
No application defaults were changed. No new application binary was needed.

## 0.7.3 transcript editing

The final native build passes 45 existing deterministic checks and 69 CLI checks.
New checks reopen edited JSON and verify edited text, source and timestamps, and
reject an audio destination. Save/Command-S updates the JSON document atomically.
Other formats must be exported again. The new Save control was compiled but its
interactive GUI behavior has not been separately exercised in this pass.

## 0.7.4 media download implementation and actual coverage

Final native build: 45 deterministic checks and 82 CLI checks passed. Thirteen
new checks cover media selection, format validation, file filtering, release asset
resolution and privacy-preserving diagnostics. Existing AVFoundation concurrency
warning remains.

Real GUI-hosted runs obtained metadata and downloaded the W3C Sintel trailer
(https://media.w3.org/2010/05/sintel/trailer.mp4). AVFoundation confirmed video
and audio tracks in the result and audio in the extracted MP3. FFprobe on the
final MP3 reported 48000 Hz, two channels and 192000 bit/s, matching the settings.
Independent attempts produced distinct result directories. FFmpeg and FFprobe
installed through the production manager with archive checksum and code signature
verification. The old publisher /redirect/latest/... paths returned 404; resolution
now uses the release section of the publisher's HTTPS homepage and a version-pinned
archive plus its SHA256 file. Missing architecture/releases fail closed.

YouTube check (public yt-dlp test video BaW_jenozKc) did NOT pass metadata
extraction, even after Deno installed. Its failure did not match the supported
diagnostic categories, so the general engine message remains for that case.
The development harness logs MEDIA/GUI VALIDATION PASSED for the successful
W3C checks and separately logs YOUTUBE CHECK NOT PASSED; these messages do not
establish working YouTube support. No YouTube download, playlist or subtitle
scenario is claimed as validated. Other platforms still need real-source tests.

No full Copy → suggestion → task interaction was exercised in this pass.
Automatic video height validation was added using FFprobe; only the sample's
within-limit download and pure selector regressions were executed. Explicit
format/audio merging still needs a real split-stream platform test.

## 0.7.5 YouTube verification — supersedes earlier failure conclusion

The previous test source BaW_jenozKc returned `This video is unavailable`.
That wording was missing from the error classifier. The installed yt-dlp version
2026.12.06 matched the current official stable release; no engine update or
security relaxation was needed. Both the old source failure and success of the
official Sintel source eRsGyueVLvQ were observed in the same diagnostic run.

A GUI-hosted production-engine run then passed actual Sintel metadata/formats,
video+audio download/merge, separate M4A audio download and English SRT download.
FFprobe confirmed the MP4 contains 854x364 video plus stereo audio, within the
requested 480-pixel maximum height; the M4A contains stereo 48000 Hz audio.
SRT was nonempty and contained numbered timestamps and English dialogue.

The final 0.7.5 native build passed 45 existing deterministic checks and 84 CLI
checks. New regressions cover unavailable-source wording and deduplicated manual
plus automatic subtitle languages. The new subtitle language menu compiled but
was not separately clicked in the main application UI. Real YouTube download
verification used the preceding diagnostic build of the same download pipeline;
subsequent production changes add caption metadata/UI and a no-subtitles error.

No assertion is made for all YouTube sources, account-restricted content,
playlists or other platforms. No browser cookies were accessed and no
authentication or DRM restrictions were bypassed. The earlier 0.7.4 YouTube
check failure applies to that unavailable source, not every YouTube URL.

## 0.7.6 real playlist validation

Final native build passed 45 deterministic checks and 92 CLI checks. Eight new
regressions cover explicit range arguments, bounds/order rejection, legacy JSON
decoding, single-video traversal exclusion, hidden range values and automatic
format selection for playlists.

A GUI-hosted production-engine run used the official Blender Studio playlist
Blender Open Movies, ID PLav47HAVZMjnTFVZL-aImCQIC0uLZtNCz, resolved from the
channel's public playlists page. Range 1–2 returned exactly two indexed files;
AVFoundation confirmed video and audio tracks in both. Range 2–2 in audio mode
returned exactly one indexed file with an audio track. The real run used the
initial range implementation; subsequent changes cover disabled/legacy field
handling and are exercised by the final deterministic checks.

The first/last range text fields compile but were not manually clicked in the
main application. The allowed positions are 1 through 100, inclusive. This does
not establish behavior for every playlist, unavailable/private entries, playlist
subtitle batches, or per-item checkpoint/resume after interruption. These remain
open alongside broader platform validation.

## 0.7.7 export retry

95 smart validation checks passed. A persisted stage-2 batch with three
synthetic outputs was reopened after deleting its first export. Retry restored
the missing bytes and preserved the two later paths without creating duplicates.
This case begins after download and processing have finished.

## 0.7.8 playlist transfer recovery

A local HTTP fixture served a two-item playlist of MP4 samples. In one run
the second endpoint returned 503. In another its connection closed after
2,186,186 of 4,372,373 bytes. Each retry reused the same staging directory
and a fresh after_move manifest. The first item's request count stayed at
one, the second transfer resumed with a byte range in the truncation test,
and both results matched the original bytes. The fixture ran the Python
distribution of yt-dlp 2025.10.14. It exercised downloader behavior outside
the app. No live-platform outage or GUI retry was simulated. Byte resume
depends on server range support and matching filenames.
The signed preview passed 97 Smart Toolkit checks, including duplicate final paths, unreported stream files and rejection of partial outputs.
