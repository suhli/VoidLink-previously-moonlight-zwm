#!/usr/bin/env bash
# Reproducible source build script for VoidLink iOS (arm64) native dependencies:
#   - FFmpeg  6.1.2   (LGPL-2.1-or-later, minimal AV1 CBS + FLV muxer build)
#   - SDL2    2.32.10 (Zlib, static library including 7.1 channel fix)
#   - Opus    1.4     (BSD-3-Clause, static library without float-approx)
#   - OpenSSL 3.3.2   (Apache-2.0, static libssl.a + libcrypto.a)
#
# Compatible with macOS Bash 3.2+. Requires Xcode Command Line Tools + CMake.
#
# Usage:
#   bash BuildScripts/build-ios-deps.sh [--install-to-repo]
#   bash BuildScripts/build-ios-deps.sh --install-only   (copy already-built/cached output into libs/)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

DEPS_OUTPUT_DIR="${DEPS_OUTPUT_DIR:-${REPO_ROOT}/build/deps-ios-arm64}"
DEPS_WORK_DIR="${DEPS_WORK_DIR:-${REPO_ROOT}/build/deps-work}"
MIN_IOS_VERSION="${MIN_IOS_VERSION:-14.0}"

# Pinned official upstream source releases and verified SHA256 checksums.
FFMPEG_VERSION="6.1.2"
FFMPEG_TARBALL="ffmpeg-${FFMPEG_VERSION}.tar.xz"
FFMPEG_URL="https://ffmpeg.org/releases/${FFMPEG_TARBALL}"
FFMPEG_SHA256="3b624649725ecdc565c903ca6643d41f33bd49239922e45c9b1442c63dca4e38"

SDL2_VERSION="2.32.10"
SDL2_TARBALL="SDL2-${SDL2_VERSION}.tar.gz"
SDL2_URL="https://github.com/libsdl-org/SDL/releases/download/release-${SDL2_VERSION}/${SDL2_TARBALL}"
SDL2_SHA256="5f5993c530f084535c65a6879e9b26ad441169b3e25d789d83287040a9ca5165"

OPUS_VERSION="1.4"
OPUS_TARBALL="opus-${OPUS_VERSION}.tar.gz"
OPUS_URL="https://downloads.xiph.org/releases/opus/${OPUS_TARBALL}"
OPUS_SHA256="c9b32b4253be5ae63d1ff16eea06b94b5f0f2951b7a02aceef58e3a3ce49c51f"

OPENSSL_VERSION="3.3.2"
OPENSSL_TARBALL="openssl-${OPENSSL_VERSION}.tar.gz"
OPENSSL_URL="https://github.com/openssl/openssl/releases/download/openssl-${OPENSSL_VERSION}/${OPENSSL_TARBALL}"
OPENSSL_SHA256="2e8a40b01979afe8be0bbfb3de5dc1c6709fedb46d6c89c10da114ab5fc3d281"

INSTALL_TO_REPO=0
INSTALL_ONLY=0
for arg in "$@"; do
  case "$arg" in
    --install-to-repo) INSTALL_TO_REPO=1 ;;
    --install-only)    INSTALL_ONLY=1; INSTALL_TO_REPO=1 ;;
    *)
      echo "Unknown argument: $arg" >&2
      exit 1
      ;;
  esac
done

install_into_repo() {
  local manifest="${DEPS_OUTPUT_DIR}/manifest.txt"
  if [[ ! -f "$manifest" ]]; then
    echo "ERROR: Built dependency manifest missing at ${manifest}" >&2
    exit 1
  fi

  echo "Installing source-built iOS arm64 dependencies into ${REPO_ROOT}/libs ..."

  # FFmpeg
  rm -rf "${REPO_ROOT}/libs/FFmpeg/include" "${REPO_ROOT}/libs/FFmpeg/lib/iOS"
  mkdir -p "${REPO_ROOT}/libs/FFmpeg/include" "${REPO_ROOT}/libs/FFmpeg/lib/iOS"
  cp -R "${DEPS_OUTPUT_DIR}/FFmpeg/include/." "${REPO_ROOT}/libs/FFmpeg/include/"
  cp "${DEPS_OUTPUT_DIR}/FFmpeg/lib/iOS/"*.a "${REPO_ROOT}/libs/FFmpeg/lib/iOS/"

  # SDL2
  rm -rf "${REPO_ROOT}/libs/SDL2/include" "${REPO_ROOT}/libs/SDL2/lib/iOS"
  mkdir -p "${REPO_ROOT}/libs/SDL2/include" "${REPO_ROOT}/libs/SDL2/lib/iOS"
  cp -R "${DEPS_OUTPUT_DIR}/SDL2/include/." "${REPO_ROOT}/libs/SDL2/include/"
  cp "${DEPS_OUTPUT_DIR}/SDL2/lib/iOS/libSDL2.a" "${REPO_ROOT}/libs/SDL2/lib/iOS/libSDL2.a"

  # Opus
  rm -rf "${REPO_ROOT}/libs/opus/include" "${REPO_ROOT}/libs/opus/lib/iOS"
  mkdir -p "${REPO_ROOT}/libs/opus/include" "${REPO_ROOT}/libs/opus/lib/iOS"
  cp -R "${DEPS_OUTPUT_DIR}/opus/include/." "${REPO_ROOT}/libs/opus/include/"
  cp "${DEPS_OUTPUT_DIR}/opus/lib/iOS/libopus.a" "${REPO_ROOT}/libs/opus/lib/iOS/libopus.a"
  cp "${DEPS_OUTPUT_DIR}/opus/lib/iOS/libopus.a" "${REPO_ROOT}/libs/opus/lib/libopus.a"

  # OpenSSL (static libssl.a + libcrypto.a; symlink OpenSSL -> openssl for case-sensitive includes)
  rm -rf "${REPO_ROOT}/libs/OpenSSL"
  mkdir -p "${REPO_ROOT}/libs/OpenSSL/include" "${REPO_ROOT}/libs/OpenSSL/lib/iOS"
  cp -R "${DEPS_OUTPUT_DIR}/OpenSSL/include/openssl" "${REPO_ROOT}/libs/OpenSSL/include/openssl"
  ln -sfn openssl "${REPO_ROOT}/libs/OpenSSL/include/OpenSSL"
  cp "${DEPS_OUTPUT_DIR}/OpenSSL/lib/iOS/libssl.a" "${REPO_ROOT}/libs/OpenSSL/lib/iOS/libssl.a"
  cp "${DEPS_OUTPUT_DIR}/OpenSSL/lib/iOS/libcrypto.a" "${REPO_ROOT}/libs/OpenSSL/lib/iOS/libcrypto.a"

  # Verify installed .a archives match the source-built cache byte-for-byte.
  local rel_paths=(
    "FFmpeg/lib/iOS/libavcodec.a"
    "FFmpeg/lib/iOS/libavformat.a"
    "FFmpeg/lib/iOS/libavutil.a"
    "SDL2/lib/iOS/libSDL2.a"
    "opus/lib/iOS/libopus.a"
    "OpenSSL/lib/iOS/libssl.a"
    "OpenSSL/lib/iOS/libcrypto.a"
  )
  for rel in "${rel_paths[@]}"; do
    local src_hash dst_hash
    src_hash="$(shasum -a 256 "${DEPS_OUTPUT_DIR}/${rel}" | awk '{print $1}')"
    dst_hash="$(shasum -a 256 "${REPO_ROOT}/libs/${rel}" | awk '{print $1}')"
    if [[ "$src_hash" != "$dst_hash" ]]; then
      echo "ERROR: Checksum mismatch installing ${rel}" >&2
      exit 1
    fi
  done

  echo "Verified all 7 source-built static libraries installed into libs/."
}

if [[ "$INSTALL_ONLY" -eq 1 ]]; then
  install_into_repo
  exit 0
fi

JOBS="$(sysctl -n hw.ncpu)"
IOS_SDK="$(xcrun --sdk iphoneos --show-sdk-path)"
IOS_SDK_VERSION="$(xcrun --sdk iphoneos --show-sdk-version)"
CLANG_BIN="$(xcrun --sdk iphoneos --find clang)"
CLANGXX_BIN="$(xcrun --sdk iphoneos --find clang++)"
AR_BIN="$(xcrun --sdk iphoneos --find ar)"
RANLIB_BIN="$(xcrun --sdk iphoneos --find ranlib)"
STRIP_BIN="$(xcrun --sdk iphoneos --find strip)"
XCODE_VERSION="$(xcodebuild -version | tr '\n' ' ' | sed 's/ $//')"

if ! command -v cmake >/dev/null 2>&1; then
  echo "ERROR: cmake is required to build SDL2 and Opus." >&2
  exit 1
fi

DOWNLOAD_DIR="${DEPS_WORK_DIR}/downloads"
SRC_DIR="${DEPS_WORK_DIR}/src"
STAGE_DIR="${DEPS_WORK_DIR}/stage"
rm -rf "${SRC_DIR}" "${STAGE_DIR}" "${DEPS_OUTPUT_DIR}"
mkdir -p "${DOWNLOAD_DIR}" "${SRC_DIR}" "${STAGE_DIR}" "${DEPS_OUTPUT_DIR}"

download_and_verify() {
  local name="$1"
  local url="$2"
  local tarball="$3"
  local expected_sha="$4"
  local dest="${DOWNLOAD_DIR}/${tarball}"

  if [[ -f "$dest" ]]; then
    local existing_sha
    existing_sha="$(shasum -a 256 "$dest" | awk '{print $1}')"
    if [[ "$existing_sha" != "$expected_sha" ]]; then
      echo "Removing stale/corrupt download: ${dest}"
      rm -f "$dest"
    fi
  fi

  if [[ ! -f "$dest" ]]; then
    echo "Downloading ${name} from ${url} ..."
    curl -fsSL --retry 3 --retry-delay 3 -o "$dest" "$url"
  fi

  local actual_sha
  actual_sha="$(shasum -a 256 "$dest" | awk '{print $1}')"
  if [[ "$actual_sha" != "$expected_sha" ]]; then
    echo "ERROR: SHA256 mismatch for ${tarball}!" >&2
    echo "  Expected: ${expected_sha}" >&2
    echo "  Actual:   ${actual_sha}" >&2
    exit 1
  fi
  echo "Verified ${tarball} SHA256: ${actual_sha}"
}

verify_arm64_static_lib() {
  local lib_path="$1"
  if [[ ! -f "$lib_path" ]]; then
    echo "ERROR: Missing expected static library: ${lib_path}" >&2
    exit 1
  fi
  local archs
  archs="$(lipo -archs "$lib_path")"
  if [[ "$archs" != "arm64" ]]; then
    echo "ERROR: Expected arm64 in ${lib_path}, found '${archs}'" >&2
    exit 1
  fi
}

verify_symbol_present() {
  local lib_path="$1"
  local symbol="$2"
  local context="${3:-}"
  local symbols
  symbols="$(nm -gU "$lib_path")"
  if ! grep -Fq -- "$symbol" <<< "$symbols"; then
    if [[ -n "$context" ]]; then
      echo "ERROR: Built $(basename "$lib_path") is missing ${symbol} (${context})" >&2
    else
      echo "ERROR: Built $(basename "$lib_path") is missing ${symbol}" >&2
    fi
    exit 1
  fi
}

lib_strings_match() {
  local lib_path="$1"
  local pattern="$2"
  local content
  content="$(strings "$lib_path")"
  grep -qE -- "$pattern" <<< "$content"
}

echo "=== Building iOS arm64 dependencies from official sources ==="
echo "Toolchain: ${XCODE_VERSION} (iOS SDK ${IOS_SDK_VERSION}, min iOS ${MIN_IOS_VERSION})"
echo "Parallel jobs: ${JOBS}"

download_and_verify "FFmpeg ${FFMPEG_VERSION}" "${FFMPEG_URL}" "${FFMPEG_TARBALL}" "${FFMPEG_SHA256}"
download_and_verify "SDL2 ${SDL2_VERSION}" "${SDL2_URL}" "${SDL2_TARBALL}" "${SDL2_SHA256}"
download_and_verify "Opus ${OPUS_VERSION}" "${OPUS_URL}" "${OPUS_TARBALL}" "${OPUS_SHA256}"
download_and_verify "OpenSSL ${OPENSSL_VERSION}" "${OPENSSL_URL}" "${OPENSSL_TARBALL}" "${OPENSSL_SHA256}"

# ---------------------------------------------------------------------------
# 1. FFmpeg (LGPL-2.1-or-later, minimal AV1 CBS + FLV muxer build)
# ---------------------------------------------------------------------------
echo ""
echo "=== [1/4] Building FFmpeg ${FFMPEG_VERSION} (LGPL-2.1-or-later) ==="
tar -xf "${DOWNLOAD_DIR}/${FFMPEG_TARBALL}" -C "${SRC_DIR}"
FFMPEG_SRC="${SRC_DIR}/ffmpeg-${FFMPEG_VERSION}"
FFMPEG_PREFIX="${STAGE_DIR}/ffmpeg"
(
  cd "${FFMPEG_SRC}"
  ./configure \
    --prefix="${FFMPEG_PREFIX}" \
    --target-os=darwin \
    --arch=arm64 \
    --enable-cross-compile \
    --cc="${CLANG_BIN}" \
    --cxx="${CLANGXX_BIN}" \
    --ar="${AR_BIN}" \
    --ranlib="${RANLIB_BIN}" \
    --strip="${STRIP_BIN}" \
    --sysroot="${IOS_SDK}" \
    --extra-cflags="-mios-version-min=${MIN_IOS_VERSION} -arch arm64 --target=arm64-apple-ios" \
    --extra-ldflags="-mios-version-min=${MIN_IOS_VERSION} -arch arm64" \
    --enable-static \
    --disable-shared \
    --disable-all \
    --disable-autodetect \
    --disable-programs \
    --disable-doc \
    --disable-x86asm \
    --enable-avcodec \
    --enable-avformat \
    --enable-muxer=flv \
    --enable-decoder=av1
  make -j"${JOBS}"
  make install
)

# Copy private AV1 CBS headers required by VoidLink/Stream/VideoDecoderRenderer.m
cp "${FFMPEG_SRC}/libavcodec/av1.h" \
   "${FFMPEG_SRC}/libavcodec/cbs.h" \
   "${FFMPEG_SRC}/libavcodec/cbs_av1.h" \
   "${FFMPEG_PREFIX}/include/libavcodec/"

mkdir -p "${DEPS_OUTPUT_DIR}/FFmpeg/include" "${DEPS_OUTPUT_DIR}/FFmpeg/lib/iOS"
cp -R "${FFMPEG_PREFIX}/include/." "${DEPS_OUTPUT_DIR}/FFmpeg/include/"
cp "${FFMPEG_PREFIX}/lib/libavcodec.a" \
   "${FFMPEG_PREFIX}/lib/libavformat.a" \
   "${FFMPEG_PREFIX}/lib/libavutil.a" \
   "${DEPS_OUTPUT_DIR}/FFmpeg/lib/iOS/"

verify_arm64_static_lib "${DEPS_OUTPUT_DIR}/FFmpeg/lib/iOS/libavcodec.a"
verify_arm64_static_lib "${DEPS_OUTPUT_DIR}/FFmpeg/lib/iOS/libavformat.a"
verify_arm64_static_lib "${DEPS_OUTPUT_DIR}/FFmpeg/lib/iOS/libavutil.a"

if ! lib_strings_match "${DEPS_OUTPUT_DIR}/FFmpeg/lib/iOS/libavutil.a" "LGPL version 2\.1 or later"; then
  echo "ERROR: Built FFmpeg does not report LGPL-2.1-or-later license." >&2
  exit 1
fi
if lib_strings_match "${DEPS_OUTPUT_DIR}/FFmpeg/lib/iOS/libavutil.a" "--enable-gpl|--enable-nonfree"; then
  echo "ERROR: Built FFmpeg unexpectedly has GPL or nonfree flags enabled." >&2
  exit 1
fi
verify_symbol_present "${DEPS_OUTPUT_DIR}/FFmpeg/lib/iOS/libavformat.a" "ff_isom_write_av1c" "required by VideoDecoderRenderer.m"
verify_symbol_present "${DEPS_OUTPUT_DIR}/FFmpeg/lib/iOS/libavcodec.a" "ff_cbs_init" "required by VideoDecoderRenderer.m"
echo "FFmpeg ${FFMPEG_VERSION} built and verified (LGPL-2.1-or-later, AV1 CBS + av1C symbols present)."

# ---------------------------------------------------------------------------
# 2. SDL2 (Zlib, static library)
# ---------------------------------------------------------------------------
echo ""
echo "=== [2/4] Building SDL2 ${SDL2_VERSION} (Zlib) ==="
tar -xf "${DOWNLOAD_DIR}/${SDL2_TARBALL}" -C "${SRC_DIR}"
SDL2_SRC="${SRC_DIR}/SDL2-${SDL2_VERSION}"
SDL2_BUILD="${STAGE_DIR}/sdl2-build"
SDL2_PREFIX="${STAGE_DIR}/sdl2"
cmake -S "${SDL2_SRC}" -B "${SDL2_BUILD}" \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_SYSROOT=iphoneos \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="${MIN_IOS_VERSION}" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
  -DCMAKE_INSTALL_PREFIX="${SDL2_PREFIX}" \
  -DSDL_STATIC=ON \
  -DSDL_SHARED=OFF \
  -DSDL_TEST=OFF \
  -DSDL_DISABLE_INSTALL_DOCS=ON
cmake --build "${SDL2_BUILD}" --parallel "${JOBS}"
cmake --install "${SDL2_BUILD}"

mkdir -p "${DEPS_OUTPUT_DIR}/SDL2/include" "${DEPS_OUTPUT_DIR}/SDL2/lib/iOS"
cp -R "${SDL2_PREFIX}/include/SDL2/." "${DEPS_OUTPUT_DIR}/SDL2/include/"
cp "${SDL2_PREFIX}/lib/libSDL2.a" "${DEPS_OUTPUT_DIR}/SDL2/lib/iOS/libSDL2.a"
verify_arm64_static_lib "${DEPS_OUTPUT_DIR}/SDL2/lib/iOS/libSDL2.a"
verify_symbol_present "${DEPS_OUTPUT_DIR}/SDL2/lib/iOS/libSDL2.a" "_SDL_OpenAudioDevice"
echo "SDL2 ${SDL2_VERSION} built and verified."

# ---------------------------------------------------------------------------
# 3. Opus (BSD-3-Clause, static library without float-approx)
# ---------------------------------------------------------------------------
echo ""
echo "=== [3/4] Building Opus ${OPUS_VERSION} (BSD-3-Clause) ==="
tar -xf "${DOWNLOAD_DIR}/${OPUS_TARBALL}" -C "${SRC_DIR}"
OPUS_SRC="${SRC_DIR}/opus-${OPUS_VERSION}"
OPUS_BUILD="${STAGE_DIR}/opus-build"
OPUS_PREFIX="${STAGE_DIR}/opus"
cmake -S "${OPUS_SRC}" -B "${OPUS_BUILD}" \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_SYSROOT=iphoneos \
  -DCMAKE_OSX_ARCHITECTURES=arm64 \
  -DCMAKE_OSX_DEPLOYMENT_TARGET="${MIN_IOS_VERSION}" \
  -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5 \
  -DCMAKE_INSTALL_PREFIX="${OPUS_PREFIX}" \
  -DBUILD_SHARED_LIBS=OFF \
  -DOPUS_BUILD_SHARED_LIBRARY=OFF \
  -DOPUS_BUILD_PROGRAMS=OFF \
  -DOPUS_BUILD_TESTING=OFF \
  -DOPUS_FLOAT_APPROX=OFF
cmake --build "${OPUS_BUILD}" --parallel "${JOBS}"
cmake --install "${OPUS_BUILD}"

mkdir -p "${DEPS_OUTPUT_DIR}/opus/include" "${DEPS_OUTPUT_DIR}/opus/lib/iOS"
cp -R "${OPUS_PREFIX}/include/." "${DEPS_OUTPUT_DIR}/opus/include/"
cp "${OPUS_PREFIX}/lib/libopus.a" "${DEPS_OUTPUT_DIR}/opus/lib/iOS/libopus.a"
verify_arm64_static_lib "${DEPS_OUTPUT_DIR}/opus/lib/iOS/libopus.a"
verify_symbol_present "${DEPS_OUTPUT_DIR}/opus/lib/iOS/libopus.a" "_opus_decoder_create"
echo "Opus ${OPUS_VERSION} built and verified."

# ---------------------------------------------------------------------------
# 4. OpenSSL (Apache-2.0, static libssl.a + libcrypto.a)
# ---------------------------------------------------------------------------
echo ""
echo "=== [4/4] Building OpenSSL ${OPENSSL_VERSION} (Apache-2.0) ==="
tar -xf "${DOWNLOAD_DIR}/${OPENSSL_TARBALL}" -C "${SRC_DIR}"
OPENSSL_SRC="${SRC_DIR}/openssl-${OPENSSL_VERSION}"
OPENSSL_PREFIX="${STAGE_DIR}/openssl"
(
  cd "${OPENSSL_SRC}"
  ./Configure ios64-xcrun \
    no-shared \
    no-dso \
    no-engine \
    no-tests \
    no-apps \
    -mios-version-min="${MIN_IOS_VERSION}" \
    --prefix="${OPENSSL_PREFIX}" \
    --openssldir="${OPENSSL_PREFIX}/ssl"
  make -j"${JOBS}" build_libs
  make install_dev
)

mkdir -p "${DEPS_OUTPUT_DIR}/OpenSSL/include" "${DEPS_OUTPUT_DIR}/OpenSSL/lib/iOS"
cp -R "${OPENSSL_PREFIX}/include/openssl" "${DEPS_OUTPUT_DIR}/OpenSSL/include/openssl"
cp "${OPENSSL_PREFIX}/lib/libssl.a" "${DEPS_OUTPUT_DIR}/OpenSSL/lib/iOS/libssl.a"
cp "${OPENSSL_PREFIX}/lib/libcrypto.a" "${DEPS_OUTPUT_DIR}/OpenSSL/lib/iOS/libcrypto.a"
verify_arm64_static_lib "${DEPS_OUTPUT_DIR}/OpenSSL/lib/iOS/libssl.a"
verify_arm64_static_lib "${DEPS_OUTPUT_DIR}/OpenSSL/lib/iOS/libcrypto.a"
verify_symbol_present "${DEPS_OUTPUT_DIR}/OpenSSL/lib/iOS/libcrypto.a" "_PKCS12_create"
echo "OpenSSL ${OPENSSL_VERSION} built and verified."

# ---------------------------------------------------------------------------
# Write build provenance manifest (cached alongside built libraries)
# ---------------------------------------------------------------------------
cat > "${DEPS_OUTPUT_DIR}/manifest.txt" <<EOF
Toolchain: ${XCODE_VERSION} / iOS SDK ${IOS_SDK_VERSION} (min iOS ${MIN_IOS_VERSION}, arch arm64)

Sources:
- FFmpeg  ${FFMPEG_VERSION}  | ${FFMPEG_URL}  | sha256:${FFMPEG_SHA256}
- SDL2    ${SDL2_VERSION}    | ${SDL2_URL}    | sha256:${SDL2_SHA256}
- Opus    ${OPUS_VERSION}    | ${OPUS_URL}    | sha256:${OPUS_SHA256}
- OpenSSL ${OPENSSL_VERSION} | ${OPENSSL_URL} | sha256:${OPENSSL_SHA256}

Built Static Libraries (SHA256):
$(cd "${DEPS_OUTPUT_DIR}" && shasum -a 256 \
  FFmpeg/lib/iOS/libavcodec.a \
  FFmpeg/lib/iOS/libavformat.a \
  FFmpeg/lib/iOS/libavutil.a \
  SDL2/lib/iOS/libSDL2.a \
  opus/lib/iOS/libopus.a \
  OpenSSL/lib/iOS/libssl.a \
  OpenSSL/lib/iOS/libcrypto.a)
EOF

echo ""
echo "=== Native Dependency Manifest ==="
cat "${DEPS_OUTPUT_DIR}/manifest.txt"

if [[ "$INSTALL_TO_REPO" -eq 1 ]]; then
  install_into_repo
fi
