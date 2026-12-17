# CopyBar Smart Toolkit implementation status

The original approved specification is «Вставленный текст.txt» (sections 1–27).

- [x] Preserve original CopyBar 0.6.3 and current recovery checkpoints locally.
- [x] Audit CopyBar and Post; retain stable Post/Drop without modifications.
- [x] Restore working implementation directly on this Mac after remote files became inaccessible.
- [x] Local classifier, privacy exclusions, typed history/bookmarks and clipboard image references.
- [x] Glass suggestions/history actions, import/drop and advanced settings.
- [x] Persistent cancellable queue, priorities, conservative lane limits and retry checkpoints.
- [x] Direct downloads and optional verified media/Whisper dependency/model adapters.
- [x] Native image/media/PDF/archives and unchanged Post image algorithms.
- [x] Local transcript editor, timestamps, playback references and seven export formats.
- [x] Compile/sign real native app; 45 regression + 25 CLI + 27 graphical checks.
- [x] 0.7.1: combined multi-file archives, streaming GZIP/TAR.GZ extraction,
  cancellable staging, backwards-compatible queue records and shutdown/retry fixes.
- [x] 0.7.2: component installer regression fix, 12 parser/installer regressions,
  and first real three-language Whisper smoke validation.
- [ ] Complete the remaining functional scope and real-media scenarios in TEST_REPORT.md.
- [ ] Instruments CPU/RAM/leak measurements and final release validation/notarization.

Checkmarks indicate implemented code and the specifically documented executed
checks, not completion of every detailed feature in the full specification.
Publication of feature/smart-actions was explicitly authorized by the user.

- [x] 0.7.2 follow-up: 38 real two-model speech checks, three-language synthetic
  comparison and long-source cancellation; results recorded in TEST_REPORT.md.

- [x] 0.7.3: explicit transcript JSON save and reopen/source-protection checks.

- [x] 0.7.4: on-demand media dependencies, FFmpeg installer repair, video/audio
  selection and export settings; real W3C video/MP3 round trip.
- [x] Diagnose unavailable YouTube test source; verify real video/audio merging
  and English subtitles on the official Sintel source.
- [x] Validate selected video/audio ranges from a real public YouTube playlist.
- [ ] Validate unavailable playlist entries, interruption recovery and additional media platforms.

- [x] 0.7.5: YouTube round trip, available subtitle-language menu and clearer
  unavailable-source/no-subtitles errors; 84 CLI checks pass.

- [x] 0.7.6: playlist range UI, numbered outputs, legacy task decoding and
  real 1–2 video / 2–2 audio downloads; 92 CLI checks pass.
- [x] 0.7.7: recover missing batch exports from a processed checkpoint without duplicating later items.
- [x] 0.7.8: persist queued media playlist downloads across retries and validate HTTP error and interrupted range transfers on a local fixture. Subtitle batches remain separate.
