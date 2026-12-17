The image core uses libjpeg-turbo 3.2.1. The developer build script fetches the
original source archive from the author's Post repository at a pinned commit and
checks SHA-256 c27ad72a68da151177929aa969ae773a2da5ac2af9ce946079314fdac8cece7f.
It builds a static library locally with CMake when no architecture-matching cache
exists. End users do not need CMake, Homebrew or Python. No Whisper models or
external processing executables are bundled here.
