# Dependencies

- Apple system frameworks: AppKit, SwiftUI, Vision, AVFoundation, AudioToolbox,
  VideoToolbox, ImageIO, CoreGraphics/ColorSync, PDFKit and related system libraries.
- Post image core is copied without changing the stable Post/Drop projects.
- libjpeg-turbo 3.2.1 is built from checksum-pinned source for developer builds.
- Optional yt-dlp and Deno are fetched from their official GitHub releases.
- Optional FFmpeg/FFprobe use signed Martin Riedl release builds, verified against
  their version-pinned publisher SHA-256 files; release asset URLs are resolved
  from the publisher homepage because the latest redirect endpoints returned 404.
- Optional Whisper CLI uses derektu/whisper-cpp-macos-bin builds of whisper.cpp,
  architecture-selected and checked against GitHub release asset SHA-256 metadata.
- Models use ggerganov/whisper.cpp on Hugging Face, checked against LFS SHA-256/size.

Install/update are explicit, integrity/signature checks fail closed, and previous
executables are retained for rollback. No quarantine removal or macOS security
policy changes are performed. No Homebrew/Python installation is needed by the
end user. CMake/Xcode are developer-only build dependencies.

Source references:
https://github.com/yt-dlp/yt-dlp
https://github.com/denoland/deno
https://ffmpeg.martin-riedl.de/
https://github.com/ggml-org/whisper.cpp
https://github.com/derektu/whisper-cpp-macos-bin
https://huggingface.co/ggerganov/whisper.cpp
https://github.com/libjpeg-turbo/libjpeg-turbo
