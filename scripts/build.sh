#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
project="$PWD"
vendor="$PWD/.build/vendor"
mkdir -p "$vendor" dist .build/module-cache
fetch() {
    local url="$1" file="$2" sha="$3" size="$4"
    if [[ ! -f "$file" ]]; then
        curl --fail --location --show-error --max-filesize "$size" "$url" -o "$file.part"
        echo "$sha  $file.part" | shasum -a 256 -c -
        mv "$file.part" "$file"
    else
        echo "$sha  $file" | shasum -a 256 -c -
    fi
}
fetch https://github.com/ggml-org/whisper.cpp/releases/download/v1.9.2/whisper-v1.9.2-xcframework.zip \
    "$vendor/whisper.zip" af74fed13ea7f2d5ca2a39d9f58ec177713fafd7cab63aef4e27b79f3ceca80b 53575921
fetch https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q8_0.bin \
    "$vendor/ggml-small-q8_0.bin" 49c8fb02b65e6049d5fa6c04f81f53b867b5ec9540406812c643f177317f779f 264464607
fetch https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-medium-q8_0.bin \
    "$vendor/ggml-medium-q8_0.bin" 42a1ffcbe4167d224232443396968db4d02d4e8e87e213d3ee2e03095dea6502 823369779
fetch https://ffmpeg.org/releases/ffmpeg-9.0.2.tar.xz \
    "$vendor/ffmpeg.tar.xz" 8c3850283eb25fa026482078a04051e0be17347b09ef81a0849bec15a96e002e 12040788
frameworks="$vendor/build-apple/whisper.xcframework/macos-arm64_x86_64"
[[ -d "$frameworks/whisper.framework" ]] || (cd "$vendor" && unzip -qo whisper.zip '*/macos-*/*')
if [[ ! -x "$vendor/decoder" || scripts/build-decoder.sh -nt "$vendor/decoder" ]]; then scripts/build-decoder.sh; fi
app="$project/dist/Transcriber.app/Contents"
mkdir -p "$app"/{MacOS,Resources,Frameworks}
cp Info.plist "$app/Info.plist"
ditto "$frameworks/whisper.framework" "$app/Frameworks/whisper.framework"
cp "$vendor/decoder" "$vendor/ggml-small-q8_0.bin" "$vendor/ggml-medium-q8_0.bin" "$app/Resources/"
cp ThirdParty.md "$vendor/ffmpeg-9.0.2/COPYING.LGPLv2.1" "$app/Resources/"
clang++ -O2 -arch arm64 -std=c++17 -mmacosx-version-min=14.0 -F "$frameworks" -framework whisper \
    -Wl,-rpath,@executable_path/../Frameworks Sources/Recognize.cpp -o "$app/Resources/recognize"
swiftc -O -swift-version 5 -target arm64-apple-macosx14.0 -module-cache-path "$project/.build/module-cache" \
    -parse-as-library Sources/*.swift -o "$app/MacOS/Transcriber"
for binary in "$app/Resources/decoder" "$app/Resources/recognize" "$app/Frameworks/whisper.framework" "$app/.."; do
    codesign --force --sign - "$binary"
done
codesign --verify --deep --strict "$app/.."
