#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
vendor="$PWD/.build/vendor"
mkdir -p "$vendor"
[[ -d "$vendor/ffmpeg-9.0.2" ]] || tar -xf "$vendor/ffmpeg.tar.xz" -C "$vendor"
cd "$vendor/ffmpeg-9.0.2"
export MACOSX_DEPLOYMENT_TARGET=14.0
./configure --disable-autodetect --disable-network --disable-everything --disable-doc --disable-debug \
  --disable-ffplay --disable-ffprobe --enable-ffmpeg --enable-protocol=file,pipe \
  --enable-demuxer=ogg,mov,wav,mp3,matroska,aac,flac,amr,caf,aiff \
  --enable-decoder=opus,vorbis,aac,alac,mp3,mp3float,flac,amrnb,amrwb,pcm_s16le,pcm_s24le,pcm_s32le,pcm_f32le,pcm_s16be \
  --enable-parser=opus,aac,mpegaudio,flac --enable-filter=aresample,aformat,anull \
  --enable-encoder=pcm_f32le --enable-muxer=pcm_f32le
make -j4 ffmpeg
cp ffmpeg "$vendor/decoder"
