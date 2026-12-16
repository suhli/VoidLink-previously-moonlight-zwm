#!/usr/bin/env bash
# Reproducible source build script for VoidLink iOS / iOS Simulator (arm64) native dependencies:
#   - FFmpeg  6.1.2   (LGPL-2.1-or-later, minimal AV1 CBS + FLV muxer build)
#   - SDL2    2.32.10 (Zlib, static library including 7.1 channel fix)
#   - Opus    1.4     (BSD-3-Clause, static library without float-approx)
#   - OpenSSL 3.3.2   (Apache-2.0, static libssl.a + libcrypto.a)
#
# Compatible with macOS Bash 3.2+. Requires Xcode Command Line Tools + CMake.
#
# Usage:
#   bash BuildScripts/build-ios-deps.sh [--platform iphoneos|iphonesimulator] [--install-to-repo]
#   bash BuildScripts/build-ios-deps.sh [--platform iphoneos|iphonesimulator] --install-only

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

DEPS_PLATFORM="${DEPS_PLATFORM:-iphoneos}"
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
while [[ $# -gt 0 ]]; do
  case "$1" in
    --platform)
      if [[ $# -lt 2 ]]; then
        echo "ERROR: --platform requires an argument (iphoneos or iphonesimulator)" >&2
        exit 1
      fi
      DEPS_PLATFORM="$2"
      shift 2
      ;;
    --platform=*)
      DEPS_PLATFORM="${1#*=}"
      shift
      ;;
    --install-to-repo)
      INSTALL_TO_REPO=1
      shift
      ;;
    --install-only)
      INSTALL_ONLY=1
      INSTALL_TO_REPO=1
      shift
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

TARGET_ARCH="arm64"
case "${DEPS_PLATFORM}" in
  iphoneos)
    TARGET_SDK_NAME="iphoneos"
    LIB_SUBDIR="iOS"
    INCLUDE_DIR_NAME="include"
    DEFAULT_OUTPUT_DIR="${REPO_ROOT}/build/deps-ios-arm64"
    DEFAULT_WORK_DIR="${REPO_ROOT}/build/deps-work-ios-arm64"
    EXPECTED_MACHO_PLATFORM="IOS"
    EXPECTED_MACHO_PLATFORM_ID="2"
    MIN_VERSION_FLAG="-mios-version-min=${MIN_IOS_VERSION}"
    CLANG_TARGET_TRIPLE="arm64-apple-ios${MIN_IOS_VERSION}"
    OPENSSL_TARGET="ios64-xcrun"
    ;;
  iphonesimulator)
    TARGET_SDK_NAME="iphonesimulator"
    LIB_SUBDIR="iOS-Sim"
    INCLUDE_DIR_NAME="include-iOS-Sim"
    DEFAULT_OUTPUT_DIR="${REPO_ROOT}/build/deps-ios-sim-arm64"
    DEFAULT_WORK_DIR="${REPO_ROOT}/build/deps-work-ios-sim-arm64"
    EXPECTED_MACHO_PLATFORM="IOSSIMULATOR"
    EXPECTED_MACHO_PLATFORM_ID="7"
    MIN_VERSION_FLAG="-mios-simulator-version-min=${MIN_IOS_VERSION}"
    CLANG_TARGET_TRIPLE="arm64-apple-ios${MIN_IOS_VERSION}-simulator"
    OPENSSL_TARGET="iossimulator-arm64-xcrun"
    ;;
  *)
    echo "ERROR: Unsupported platform '${DEPS_PLATFORM}'. Supported: iphoneos, iphonesimulator" >&2
    exit 1
    ;;
esac

DEPS_OUTPUT_DIR="${DEPS_OUTPUT_DIR:-${DEFAULT_OUTPUT_DIR}}"
DEPS_WORK_DIR="${DEPS_WORK_DIR:-${DEFAULT_WORK_DIR}}"

verify_arm64_static_lib() {
  local lib_path="$1"
  if [[ ! -f "$lib_path" ]]; then
    echo "ERROR: Missing expected static library: ${lib_path}" >&2
    exit 1
  fi
  local archs
  archs="$(lipo -archs "$lib_path")"
  if [[ "$archs" != "${TARGET_ARCH}" ]]; then
    echo "ERROR: Expected ${TARGET_ARCH} in ${lib_path}, found '${archs}'" >&2
    exit 1
  fi
}

verify_macho_platform() {
  local lib_path="$1"
  local tmp_dir
  tmp_dir="$(mktemp -d)"
  local first_obj
  first_obj="$(ar t "$lib_path" | grep '\.o$' | head -n 1 || true)"
  if [[ -z "$first_obj" ]]; then
    rm -rf "$tmp_dir"
    echo "ERROR: Could not find any .o member inside ${lib_path}" >&2
    exit 1
  fi
  (
    cd "$tmp_dir"
    ar x "$lib_path" "$first_obj"
  )
  local obj_path="${tmp_dir}/${first_obj}"
  local meta=""
  if command -v vtool >/dev/null 2>&1; then
    meta="$(vtool -show-build "$obj_path" 2>/dev/null || true)"
  fi
  if [[ -z "$meta" ]]; then
    meta="$(otool -l "$obj_path" 2>/dev/null || true)"
  fi
  rm -rf "$tmp_dir"

  if [[ "${TARGET_SDK_NAME}" == "iphonesimulator" ]]; then
    if ! grep -Eq "platform[[:space:]]+(IOSSIMULATOR|${EXPECTED_MACHO_PLATFORM_ID})([[:space:]]|$)" <<< "$meta"; then
      echo "ERROR: ${lib_path} (${first_obj}) does not match expected Mach-O platform IOSSIMULATOR:" >&2
      echo "$meta" >&2
      exit 1
    fi
  else
    if grep -Eq "platform[[:space:]]+(IOSSIMULATOR|7)([[:space:]]|$)" <<< "$meta"; then
      echo "ERROR: ${lib_path} (${first_obj}) was unexpectedly built for IOSSIMULATOR instead of IOS:" >&2
      echo "$meta" >&2
      exit 1
    fi
    if ! grep -Eq "platform[[:space:]]+(IOS|${EXPECTED_MACHO_PLATFORM_ID})([[:space:]]|$)|LC_VERSION_MIN_IPHONEOS" <<< "$meta"; then
      echo "ERROR: ${lib_path} (${first_obj}) does not match expected Mach-O platform IOS:" >&2
      echo "$meta" >&2
      exit 1
    fi
  fi
}

verify_platform_static_lib() {
  local lib_path="$1"
  verify_arm64_static_lib "$lib_path"
  verify_macho_platform "$lib_path"
}

install_into_repo() {
  local manifest="${DEPS_OUTPUT_DIR}/manifest.txt"
  if [[ ! -f "$manifest" ]]; then
    echo "ERROR: Built dependency manifest missing at ${manifest}" >&2
    exit 1
  fi

  if grep -q '^Platform:' "$manifest"; then
    local manifest_platform
    manifest_platform="$(grep '^Platform:' "$manifest" | head -n 1 | awk '{print $2}')"
    if [[ "$manifest_platform" != "${TARGET_SDK_NAME}" ]]; then
      echo "ERROR: Manifest platform '${manifest_platform}' does not match requested '${TARGET_SDK_NAME}'" >&2
      exit 1
    fi
  fi

  echo "Installing source-built ${TARGET_SDK_NAME} (${TARGET_ARCH}) dependencies into ${REPO_ROOT}/libs ..."

  # FFmpeg (platform-isolated include and lib directories)
  rm -rf "${REPO_ROOT}/libs/FFmpeg/${INCLUDE_DIR_NAME}" "${REPO_ROOT}/libs/FFmpeg/lib/${LIB_SUBDIR}"
  mkdir -p "${REPO_ROOT}/libs/FFmpeg/${INCLUDE_DIR_NAME}" "${REPO_ROOT}/libs/FFmpeg/lib/${LIB_SUBDIR}"
  cp -R "${DEPS_OUTPUT_DIR}/FFmpeg/include/." "${REPO_ROOT}/libs/FFmpeg/${INCLUDE_DIR_NAME}/"
  cp "${DEPS_OUTPUT_DIR}/FFmpeg/lib/${LIB_SUBDIR}/"*.a "${REPO_ROOT}/libs/FFmpeg/lib/${LIB_SUBDIR}/"

  # SDL2
  rm -rf "${REPO_ROOT}/libs/SDL2/${INCLUDE_DIR_NAME}" "${REPO_ROOT}/libs/SDL2/lib/${LIB_SUBDIR}"
  mkdir -p "${REPO_ROOT}/libs/SDL2/${INCLUDE_DIR_NAME}" "${REPO_ROOT}/libs/SDL2/lib/${LIB_SUBDIR}"
  cp -R "${DEPS_OUTPUT_DIR}/SDL2/include/." "${REPO_ROOT}/libs/SDL2/${INCLUDE_DIR_NAME}/"
  cp "${DEPS_OUTPUT_DIR}/SDL2/lib/${LIB_SUBDIR}/libSDL2.a" "${REPO_ROOT}/libs/SDL2/lib/${LIB_SUBDIR}/libSDL2.a"

  # Opus
  rm -rf "${REPO_ROOT}/libs/opus/${INCLUDE_DIR_NAME}" "${REPO_ROOT}/libs/opus/lib/${LIB_SUBDIR}"
  mkdir -p "${REPO_ROOT}/libs/opus/${INCLUDE_DIR_NAME}" "${REPO_ROOT}/libs/opus/lib/${LIB_SUBDIR}"
  cp -R "${DEPS_OUTPUT_DIR}/opus/include/." "${REPO_ROOT}/libs/opus/${INCLUDE_DIR_NAME}/"
  cp "${DEPS_OUTPUT_DIR}/opus/lib/${LIB_SUBDIR}/libopus.a" "${REPO_ROOT}/libs/opus/lib/${LIB_SUBDIR}/libopus.a"
  if [[ "${TARGET_SDK_NAME}" == "iphoneos" ]]; then
    cp "${DEPS_OUTPUT_DIR}/opus/lib/${LIB_SUBDIR}/libopus.a" "${REPO_ROOT}/libs/opus/lib/libopus.a"
  fi

  # OpenSSL (preserve sibling platform directories; symlink OpenSSL -> openssl for case-sensitive includes)
  rm -rf "${REPO_ROOT}/libs/OpenSSL/${INCLUDE_DIR_NAME}" "${REPO_ROOT}/libs/OpenSSL/lib/${LIB_SUBDIR}"
  mkdir -p "${REPO_ROOT}/libs/OpenSSL/${INCLUDE_DIR_NAME}" "${REPO_ROOT}/libs/OpenSSL/lib/${LIB_SUBDIR}"
  cp -R "${DEPS_OUTPUT_DIR}/OpenSSL/include/openssl" "${REPO_ROOT}/libs/OpenSSL/${INCLUDE_DIR_NAME}/openssl"
  ln -sfn openssl "${REPO_ROOT}/libs/OpenSSL/${INCLUDE_DIR_NAME}/OpenSSL"
  cp "${DEPS_OUTPUT_DIR}/OpenSSL/lib/${LIB_SUBDIR}/libssl.a" "${REPO_ROOT}/libs/OpenSSL/lib/${LIB_SUBDIR}/libssl.a"
  cp "${DEPS_OUTPUT_DIR}/OpenSSL/lib/${LIB_SUBDIR}/libcrypto.a" "${REPO_ROOT}/libs/OpenSSL/lib/${LIB_SUBDIR}/libcrypto.a"

  # Verify installed .a archives match the source-built cache byte-for-byte and Mach-O platform.
  local rel_paths=(
    "FFmpeg/lib/${LIB_SUBDIR}/libavcodec.a"
    "FFmpeg/lib/${LIB_SUBDIR}/libavformat.a"
    "FFmpeg/lib/${LIB_SUBDIR}/libavutil.a"
    "SDL2/lib/${LIB_SUBDIR}/libSDL2.a"
    "opus/lib/${LIB_SUBDIR}/libopus.a"
    "OpenSSL/lib/${LIB_SUBDIR}/libssl.a"
    "OpenSSL/lib/${LIB_SUBDIR}/libcrypto.a"
  )
  for rel in "${rel_paths[@]}"; do
    local src_hash dst_hash
    src_hash="$(shasum -a 256 "${DEPS_OUTPUT_DIR}/${rel}" | awk '{print $1}')"
    dst_hash="$(shasum -a 256 "${REPO_ROOT}/libs/${rel}" | awk '{print $1}')"
    if [[ "$src_hash" != "$dst_hash" ]]; then
      echo "ERROR: Checksum mismatch installing ${rel}" >&2
      exit 1
    fi
    verify_platform_static_lib "${REPO_ROOT}/libs/${rel}"
  done

  echo "Verified all 7 source-built ${TARGET_SDK_NAME} (${TARGET_ARCH}) static libraries installed into libs/."
}

if [[ "$INSTALL_ONLY" -eq 1 ]]; then
  install_into_repo
  exit 0
fi

JOBS="$(sysctl -n hw.ncpu)"
TARGET_SDK="$(xcrun --sdk "${TARGET_SDK_NAME}" --show-sdk-path)"
TARGET_SDK_VERSION="$(xcrun --sdk "${TARGET_SDK_NAME}" --show-sdk-version)"
CLANG_BIN="$(xcrun --sdk "${TARGET_SDK_NAME}" --find clang)"
CLANGXX_BIN="$(xcrun --sdk "${TARGET_SDK_NAME}" --find clang++)"
AR_BIN="$(xcrun --sdk "${TARGET_SDK_NAME}" --find ar)"
RANLIB_BIN="$(xcrun --sdk "${TARGET_SDK_NAME}" --find ranlib)"
STRIP_BIN="$(xcrun --sdk "${TARGET_SDK_NAME}" --find strip)"
XCODE_VERSION="$(xcodebuild -version | tr '\n' ' ' | sed 's/ $//')"
SCRIPT_SHA256="$(shasum -a 256 "$0" | awk '{print $1}')"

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

echo "=== Building ${TARGET_SDK_NAME} (${TARGET_ARCH}) dependencies from official sources ==="
echo "Toolchain: ${XCODE_VERSION} (${TARGET_SDK_NAME} SDK ${TARGET_SDK_VERSION}, min iOS ${MIN_IOS_VERSION})"
echo "Output dir: ${DEPS_OUTPUT_DIR}"
echo "Parallel jobs: ${JOBS}"

download_and_verify "FFmpeg ${FFMPEG_VERSION}" "${FFMPEG_URL}" "${FFMPEG_TARBALL}" "${FFMPEG_SHA256}"
download_and_verify "SDL2 ${SDL2_VERSION}" "${SDL2_URL}" "${SDL2_TARBALL}" "${SDL2_SHA256}"
download_and_verify "Opus ${OPUS_VERSION}" "${OPUS_URL}" "${OPUS_TARBALL}" "${OPUS_SHA256}"
download_and_verify "OpenSSL ${OPENSSL_VERSION}" "${OPENSSL_URL}" "${OPENSSL_TARBALL}" "${OPENSSL_SHA256}"

# ---------------------------------------------------------------------------
# 1. FFmpeg (LGPL-2.1-or-later, minimal AV1 CBS + FLV muxer build)
# ---------------------------------------------------------------------------
echo ""
echo "=== [1/4] Building FFmpeg ${FFMPEG_VERSION} (${TARGET_SDK_NAME}/${TARGET_ARCH}, LGPL-2.1-or-later) ==="
tar -xf "${DOWNLOAD_DIR}/${FFMPEG_TARBALL}" -C "${SRC_DIR}"
FFMPEG_SRC="${SRC_DIR}/ffmpeg-${FFMPEG_VERSION}"
FFMPEG_PREFIX="${STAGE_DIR}/ffmpeg"
(
  cd "${FFMPEG_SRC}"
  ./configure \
    --prefix="${FFMPEG_PREFIX}" \
    --target-os=darwin \
    --arch="${TARGET_ARCH}" \
    --enable-cross-compile \
    --cc="${CLANG_BIN}" \
    --cxx="${CLANGXX_BIN}" \
    --ar="${AR_BIN}" \
    --ranlib="${RANLIB_BIN}" \
    --strip="${STRIP_BIN}" \
    --sysroot="${TARGET_SDK}" \
    --extra-cflags="${MIN_VERSION_FLAG} -arch ${TARGET_ARCH} --target=${CLANG_TARGET_TRIPLE}" \
    --extra-ldflags="${MIN_VERSION_FLAG} -arch ${TARGET_ARCH} -isysroot ${TARGET_SDK}" \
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

mkdir -p "${DEPS_OUTPUT_DIR}/FFmpeg/include" "${DEPS_OUTPUT_DIR}/FFmpeg/lib/${LIB_SUBDIR}"
cp -R "${FFMPEG_PREFIX}/include/." "${DEPS_OUTPUT_DIR}/FFmpeg/include/"
cp "${FFMPEG_PREFIX}/lib/libavcodec.a" \
   "${FFMPEG_PREFIX}/lib/libavformat.a" \
   "${FFMPEG_PREFIX}/lib/libavutil.a" \
   "${DEPS_OUTPUT_DIR}/FFmpeg/lib/${LIB_SUBDIR}/"

verify_platform_static_lib "${DEPS_OUTPUT_DIR}/FFmpeg/lib/${LIB_SUBDIR}/libavcodec.a"
verify_platform_static_lib "${DEPS_OUTPUT_DIR}/FFmpeg/lib/${LIB_SUBDIR}/libavformat.a"
verify_platform_static_lib "${DEPS_OUTPUT_DIR}/FFmpeg/lib/${LIB_SUBDIR}/libavutil.a"

if ! lib_strings_match "${DEPS_OUTPUT_DIR}/FFmpeg/lib/${LIB_SUBDIR}/libavutil.a" "LGPL version 2\.1 or later"; then
  echo "ERROR: Built FFmpeg does not report LGPL-2.1-or-later license." >&2
  exit 1
fi
if lib_strings_match "${DEPS_OUTPUT_DIR}/FFmpeg/lib/${LIB_SUBDIR}/libavutil.a" "--enable-gpl|--enable-nonfree"; then
  echo "ERROR: Built FFmpeg unexpectedly has GPL or nonfree flags enabled." >&2
  exit 1
fi
verify_symbol_present "${DEPS_OUTPUT_DIR}/FFmpeg/lib/${LIB_SUBDIR}/libavformat.a" "ff_isom_write_av1c" "required by VideoDecoderRenderer.m"
verify_symbol_present "${DEPS_OUTPUT_DIR}/FFmpeg/lib/${LIB_SUBDIR}/libavcodec.a" "ff_cbs_init" "required by VideoDecoderRenderer.m"
echo "FFmpeg ${FFMPEG_VERSION} built and verified (${TARGET_SDK_NAME}/${TARGET_ARCH}, LGPL-2.1-or-later, AV1 CBS + av1C symbols present)."

# ---------------------------------------------------------------------------
# 2. SDL2 (Zlib, static library)
# ---------------------------------------------------------------------------
echo ""
echo "=== [2/4] Building SDL2 ${SDL2_VERSION} (${TARGET_SDK_NAME}/${TARGET_ARCH}, Zlib) ==="
tar -xf "${DOWNLOAD_DIR}/${SDL2_TARBALL}" -C "${SRC_DIR}"
SDL2_SRC="${SRC_DIR}/SDL2-${SDL2_VERSION}"
SDL2_BUILD="${STAGE_DIR}/sdl2-build"
SDL2_PREFIX="${STAGE_DIR}/sdl2"
cmake -S "${SDL2_SRC}" -B "${SDL2_BUILD}" \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_SYSROOT="${TARGET_SDK_NAME}" \
  -DCMAKE_OSX_ARCHITECTURES="${TARGET_ARCH}" \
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

mkdir -p "${DEPS_OUTPUT_DIR}/SDL2/include" "${DEPS_OUTPUT_DIR}/SDL2/lib/${LIB_SUBDIR}"
cp -R "${SDL2_PREFIX}/include/SDL2/." "${DEPS_OUTPUT_DIR}/SDL2/include/"
cp "${SDL2_PREFIX}/lib/libSDL2.a" "${DEPS_OUTPUT_DIR}/SDL2/lib/${LIB_SUBDIR}/libSDL2.a"
verify_platform_static_lib "${DEPS_OUTPUT_DIR}/SDL2/lib/${LIB_SUBDIR}/libSDL2.a"
verify_symbol_present "${DEPS_OUTPUT_DIR}/SDL2/lib/${LIB_SUBDIR}/libSDL2.a" "_SDL_OpenAudioDevice"
echo "SDL2 ${SDL2_VERSION} built and verified (${TARGET_SDK_NAME}/${TARGET_ARCH})."

# ---------------------------------------------------------------------------
# 3. Opus (BSD-3-Clause, static library without float-approx)
# ---------------------------------------------------------------------------
echo ""
echo "=== [3/4] Building Opus ${OPUS_VERSION} (${TARGET_SDK_NAME}/${TARGET_ARCH}, BSD-3-Clause) ==="
tar -xf "${DOWNLOAD_DIR}/${OPUS_TARBALL}" -C "${SRC_DIR}"
OPUS_SRC="${SRC_DIR}/opus-${OPUS_VERSION}"
OPUS_BUILD="${STAGE_DIR}/opus-build"
OPUS_PREFIX="${STAGE_DIR}/opus"
cmake -S "${OPUS_SRC}" -B "${OPUS_BUILD}" \
  -DCMAKE_SYSTEM_NAME=iOS \
  -DCMAKE_OSX_SYSROOT="${TARGET_SDK_NAME}" \
  -DCMAKE_OSX_ARCHITECTURES="${TARGET_ARCH}" \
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

mkdir -p "${DEPS_OUTPUT_DIR}/opus/include" "${DEPS_OUTPUT_DIR}/opus/lib/${LIB_SUBDIR}"
cp -R "${OPUS_PREFIX}/include/." "${DEPS_OUTPUT_DIR}/opus/include/"
cp "${OPUS_PREFIX}/lib/libopus.a" "${DEPS_OUTPUT_DIR}/opus/lib/${LIB_SUBDIR}/libopus.a"
verify_platform_static_lib "${DEPS_OUTPUT_DIR}/opus/lib/${LIB_SUBDIR}/libopus.a"
verify_symbol_present "${DEPS_OUTPUT_DIR}/opus/lib/${LIB_SUBDIR}/libopus.a" "_opus_decoder_create"
echo "Opus ${OPUS_VERSION} built and verified (${TARGET_SDK_NAME}/${TARGET_ARCH})."

# ---------------------------------------------------------------------------
# 4. OpenSSL (Apache-2.0, static libssl.a + libcrypto.a)
# ---------------------------------------------------------------------------
echo ""
echo "=== [4/4] Building OpenSSL ${OPENSSL_VERSION} (${TARGET_SDK_NAME}/${TARGET_ARCH}, Apache-2.0) ==="
tar -xf "${DOWNLOAD_DIR}/${OPENSSL_TARBALL}" -C "${SRC_DIR}"
OPENSSL_SRC="${SRC_DIR}/openssl-${OPENSSL_VERSION}"
OPENSSL_PREFIX="${STAGE_DIR}/openssl"
(
  cd "${OPENSSL_SRC}"
  if [[ "${TARGET_SDK_NAME}" == "iphonesimulator" ]]; then
    # OpenSSL 3.3.2's iossimulator-arm64-xcrun target sets -arch arm64, -fno-common,
    # and SIXTY_FOUR_BIT_LONG directly in Configurations/15-ios.conf. Do NOT pass
    # `-arch arm64` as two separate arguments to ./Configure (Configure parses bare
    # `arm64` as a second target and fails with `target already defined`).
    ./Configure "${OPENSSL_TARGET}" \
      no-shared \
      no-dso \
      no-engine \
      no-tests \
      no-apps \
      no-asm \
      "${MIN_VERSION_FLAG}" \
      --prefix="${OPENSSL_PREFIX}" \
      --openssldir="${OPENSSL_PREFIX}/ssl"
  else
    ./Configure "${OPENSSL_TARGET}" \
      no-shared \
      no-dso \
      no-engine \
      no-tests \
      no-apps \
      "${MIN_VERSION_FLAG}" \
      --prefix="${OPENSSL_PREFIX}" \
      --openssldir="${OPENSSL_PREFIX}/ssl"
  fi
  make -j"${JOBS}" build_libs
  make install_dev
)

mkdir -p "${DEPS_OUTPUT_DIR}/OpenSSL/include" "${DEPS_OUTPUT_DIR}/OpenSSL/lib/${LIB_SUBDIR}"
cp -R "${OPENSSL_PREFIX}/include/openssl" "${DEPS_OUTPUT_DIR}/OpenSSL/include/openssl"
cp "${OPENSSL_PREFIX}/lib/libssl.a" "${DEPS_OUTPUT_DIR}/OpenSSL/lib/${LIB_SUBDIR}/libssl.a"
cp "${OPENSSL_PREFIX}/lib/libcrypto.a" "${DEPS_OUTPUT_DIR}/OpenSSL/lib/${LIB_SUBDIR}/libcrypto.a"
verify_platform_static_lib "${DEPS_OUTPUT_DIR}/OpenSSL/lib/${LIB_SUBDIR}/libssl.a"
verify_platform_static_lib "${DEPS_OUTPUT_DIR}/OpenSSL/lib/${LIB_SUBDIR}/libcrypto.a"
verify_symbol_present "${DEPS_OUTPUT_DIR}/OpenSSL/lib/${LIB_SUBDIR}/libcrypto.a" "_PKCS12_create"
echo "OpenSSL ${OPENSSL_VERSION} built and verified (${TARGET_SDK_NAME}/${TARGET_ARCH})."

# ---------------------------------------------------------------------------
# Write build provenance manifest (cached alongside built libraries)
# ---------------------------------------------------------------------------
cat > "${DEPS_OUTPUT_DIR}/manifest.txt" <<EOF
Platform: ${TARGET_SDK_NAME}
Arch: ${TARGET_ARCH}
Min iOS: ${MIN_IOS_VERSION}
Script SHA256: ${SCRIPT_SHA256}
Toolchain: ${XCODE_VERSION} / ${TARGET_SDK_NAME} SDK ${TARGET_SDK_VERSION} (min iOS ${MIN_IOS_VERSION}, arch ${TARGET_ARCH})

Sources:
- FFmpeg  ${FFMPEG_VERSION}  | ${FFMPEG_URL}  | sha256:${FFMPEG_SHA256}
- SDL2    ${SDL2_VERSION}    | ${SDL2_URL}    | sha256:${SDL2_SHA256}
- Opus    ${OPUS_VERSION}    | ${OPUS_URL}    | sha256:${OPUS_SHA256}
- OpenSSL ${OPENSSL_VERSION} | ${OPENSSL_URL} | sha256:${OPENSSL_SHA256}

Built Static Libraries (SHA256):
$(cd "${DEPS_OUTPUT_DIR}" && shasum -a 256 \
  FFmpeg/lib/${LIB_SUBDIR}/libavcodec.a \
  FFmpeg/lib/${LIB_SUBDIR}/libavformat.a \
  FFmpeg/lib/${LIB_SUBDIR}/libavutil.a \
  SDL2/lib/${LIB_SUBDIR}/libSDL2.a \
  opus/lib/${LIB_SUBDIR}/libopus.a \
  OpenSSL/lib/${LIB_SUBDIR}/libssl.a \
  OpenSSL/lib/${LIB_SUBDIR}/libcrypto.a)
EOF

echo ""
echo "=== Native Dependency Manifest (${TARGET_SDK_NAME}/${TARGET_ARCH}) ==="
cat "${DEPS_OUTPUT_DIR}/manifest.txt"

if [[ "$INSTALL_TO_REPO" -eq 1 ]]; then
  install_into_repo
fi
