#!/usr/bin/env bash
# Idempotent macOS local development bootstrap script for VoidLink (Apple Silicon & Intel).
#
# Reuses existing repository scripts and CI build logic without duplicating build steps:
#   - Ensures Homebrew ARM64 PATH and installs missing cmake only (never runs blind `brew upgrade`)
#   - Initializes recursive Git submodules at locked commits (never uses `--remote`)
#   - Installs pinned `ast-grep` into `.local-tools/` for `BuildScripts/check-local.py`
#   - Verifies Xcode 26+, first-launch status, and Metal Toolchain availability
#   - Builds/installs source-built native dependencies via `BuildScripts/build-ios-deps.sh`
#   - Resolves locked SwiftPM packages via `-onlyUsePackageVersionsFromResolvedFile`
#   - Runs `BuildScripts/check-macos-env.sh` to verify final state
#
# Compatible with macOS Bash 3.2+. Never modifies global proxy, Keychain, certificates, or shell rc files.
#
# Usage:
#   bash BuildScripts/bootstrap-macos.sh [--platform iphoneos|iphonesimulator|both] [options]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

TARGET_PLATFORM="iphoneos"
REBUILD_DEPS=0
UPGRADE_CMAKE=0
SKIP_SUBMODULES=0
SKIP_LOCAL_TOOLS=0
SKIP_DEPS=0
SKIP_SPM=0
SKIP_XCODE_STEPS=0
DRY_RUN=0

usage() {
  cat <<'EOF'
Usage: bash BuildScripts/bootstrap-macos.sh [options]

Options:
  --platform <iphoneos|iphonesimulator|both>  Native dependency platform(s) to prepare (default: iphoneos)
  --rebuild-deps                              Force rebuild native dependencies even if cached manifest matches
  --upgrade-cmake                             Upgrade installed cmake via Homebrew (never upgrades other formulae)
  --skip-submodules                           Skip git submodule sync/update
  --skip-local-tools                          Skip local static check tool installation (ast-grep)
  --skip-deps                                 Skip native dependency build/install
  --skip-spm                                  Skip SwiftPM locked package resolution
  --skip-xcode-steps                          Skip all Xcode-dependent steps (Metal, native deps, SwiftPM)
  --dry-run                                   Print commands without executing mutating actions
  -h, --help                                  Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --platform)
      if [[ $# -lt 2 ]]; then
        echo "ERROR: --platform requires an argument (iphoneos, iphonesimulator, or both)" >&2
        exit 2
      fi
      TARGET_PLATFORM="$2"
      shift 2
      ;;
    --platform=*)
      TARGET_PLATFORM="${1#*=}"
      shift
      ;;
    --rebuild-deps)
      REBUILD_DEPS=1
      shift
      ;;
    --upgrade-cmake)
      UPGRADE_CMAKE=1
      shift
      ;;
    --skip-submodules)
      SKIP_SUBMODULES=1
      shift
      ;;
    --skip-local-tools)
      SKIP_LOCAL_TOOLS=1
      shift
      ;;
    --skip-deps)
      SKIP_DEPS=1
      shift
      ;;
    --skip-spm)
      SKIP_SPM=1
      shift
      ;;
    --skip-xcode-steps)
      SKIP_XCODE_STEPS=1
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

case "${TARGET_PLATFORM}" in
  iphoneos|iphonesimulator|both) ;;
  *)
    echo "ERROR: Unsupported --platform '${TARGET_PLATFORM}'. Expected iphoneos, iphonesimulator, or both." >&2
    exit 2
    ;;
esac

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "ERROR: BuildScripts/bootstrap-macos.sh must be run on macOS." >&2
  exit 1
fi

# Ensure Apple Silicon Homebrew paths are on PATH (matches .github/workflows/build.yml).
for brew_bin in /opt/homebrew/bin /opt/homebrew/sbin; do
  if [[ -d "$brew_bin" ]]; then
    case ":${PATH}:" in
      *":${brew_bin}:"*) ;;
      *) export PATH="${brew_bin}:${PATH}" ;;
    esac
  fi
done

run_cmd() {
  echo "  \$ $*"
  if [[ "${DRY_RUN}" -eq 0 ]]; then
    "$@"
  fi
}

find_best_xcode_26() {
  local selected_xcode=""
  local selected_version=""
  local selected_is_beta=1
  local app plist ver is_beta app_lower highest

  shopt -s nullglob
  for app in /Applications/Xcode*.app; do
    plist="${app}/Contents/Info.plist"
    [[ -f "$plist" ]] || continue
    ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$plist" 2>/dev/null || true)"
    case "$ver" in
      26|26.*|2[7-9]|2[7-9].*|[3-9][0-9]|[3-9][0-9].*) ;;
      *) continue ;;
    esac

    is_beta=0
    app_lower="$(printf '%s' "$app" | tr '[:upper:]' '[:lower:]')"
    case "$app_lower" in
      *beta*|*rc*) is_beta=1 ;;
    esac

    if [[ -z "$selected_xcode" ]]; then
      selected_xcode="$app"
      selected_version="$ver"
      selected_is_beta="$is_beta"
    elif [[ "$selected_is_beta" -eq 1 && "$is_beta" -eq 0 ]]; then
      selected_xcode="$app"
      selected_version="$ver"
      selected_is_beta=0
    elif [[ "$selected_is_beta" -eq "$is_beta" ]]; then
      highest="$(printf '%s\n%s\n' "$selected_version" "$ver" | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)"
      if [[ "$highest" == "$ver" && "$ver" != "$selected_version" ]]; then
        selected_xcode="$app"
        selected_version="$ver"
      fi
    fi
  done
  shopt -u nullglob

  if [[ -n "$selected_xcode" ]]; then
    printf '%s\n' "$selected_xcode"
  fi
}

cd "${REPO_ROOT}"
echo "=== VoidLink macOS Local Bootstrap ==="
echo "Repository: ${REPO_ROOT}"
echo "Host:       macOS $(sw_vers -productVersion) ($(uname -m))"
echo "Platform:   ${TARGET_PLATFORM}"
echo ""

# ---------------------------------------------------------------------------
# 1. Required CLI dependencies (install cmake only if missing)
# ---------------------------------------------------------------------------
echo "=== [1/5] Checking required CLI tools ==="
if ! command -v cmake >/dev/null 2>&1; then
  if command -v brew >/dev/null 2>&1; then
    echo "Installing missing required dependency: cmake"
    run_cmd env HOMEBREW_NO_AUTO_UPDATE=1 brew install cmake
  else
    echo "ERROR: cmake is missing and Homebrew is unavailable. Install cmake first." >&2
    exit 1
  fi
elif [[ "${UPGRADE_CMAKE}" -eq 1 ]]; then
  if command -v brew >/dev/null 2>&1; then
    echo "Upgrading cmake via Homebrew..."
    run_cmd env HOMEBREW_NO_AUTO_UPDATE=1 brew upgrade cmake
  else
    echo "WARN: --upgrade-cmake requested but Homebrew is unavailable; keeping existing cmake."
  fi
else
  echo "cmake already available: $(cmake --version | head -n 1)"
fi

if ! command -v python3 >/dev/null 2>&1; then
  echo "ERROR: python3 is required for metadata generation and policy checks." >&2
  exit 1
fi

# ---------------------------------------------------------------------------
# 2. Recursive Git Submodules (locked commits only; never --remote)
# ---------------------------------------------------------------------------
echo ""
echo "=== [2/5] Initializing recursive Git submodules ==="
if [[ "${SKIP_SUBMODULES}" -eq 1 ]]; then
  echo "Skipped (--skip-submodules)."
else
  submod_before="$(git submodule status --recursive 2>/dev/null || true)"
  if printf '%s\n' "${submod_before}" | grep -qE '^[+U]'; then
    echo "ERROR: One or more submodules have local modifications or merge conflicts:" >&2
    printf '%s\n' "${submod_before}" >&2
    echo "Resolve or stash submodule changes manually before running bootstrap." >&2
    exit 1
  fi

  run_cmd git submodule sync --recursive
  if ! run_cmd git submodule update --init --recursive; then
    echo "Retrying submodule update with HTTP/1.1 fallback..."
    run_cmd git -c http.version=HTTP/1.1 submodule update --init --recursive
  fi

  if [[ "${DRY_RUN}" -eq 0 ]]; then
    submod_after="$(git submodule status --recursive)"
    if [[ -z "${submod_after}" ]] || printf '%s\n' "${submod_after}" | grep -qE '^[-+U]'; then
      echo "ERROR: Submodules are still incomplete or out of sync:" >&2
      printf '%s\n' "${submod_after}" >&2
      exit 1
    fi
    echo "Verified recursive submodules:"
    printf '%s\n' "${submod_after}"
  fi
fi

# ---------------------------------------------------------------------------
# 3. Local Static Analysis Tools (pinned ast-grep into .local-tools/)
# ---------------------------------------------------------------------------
echo ""
echo "=== [3/5] Checking local static analysis tools ==="
if [[ "${SKIP_LOCAL_TOOLS}" -eq 1 ]]; then
  echo "Skipped (--skip-local-tools)."
elif [[ -x "${REPO_ROOT}/.local-tools/ast-grep/ast-grep" ]] || command -v ast-grep >/dev/null 2>&1; then
  echo "ast-grep already available."
else
  run_cmd python3 "${REPO_ROOT}/BuildScripts/setup-local-tools.py" --tools ast-grep
fi

# ---------------------------------------------------------------------------
# 4. Xcode 26+ Toolchain, Metal Toolchain & Source-Built Native Dependencies
# ---------------------------------------------------------------------------
echo ""
echo "=== [4/5] Verifying Xcode 26+ & preparing native dependencies ==="
if [[ "${SKIP_XCODE_STEPS}" -eq 1 ]]; then
  echo "Skipped (--skip-xcode-steps)."
else
  # If active Xcode is < 26, select a compatible Xcode 26+ from /Applications for this process only.
  active_major=""
  if active_ver="$(xcodebuild -version 2>/dev/null | sed -n '1p')"; then
    active_major="$(printf '%s' "${active_ver}" | sed -E 's/^Xcode ([0-9]+).*/\1/')"
  fi
  if [[ -z "${active_major}" || "${active_major}" -lt 26 ]]; then
    best_app="$(find_best_xcode_26)"
    if [[ -n "${best_app}" ]]; then
      export DEVELOPER_DIR="${best_app}/Contents/Developer"
      echo "Using detected Xcode 26+ for this session: DEVELOPER_DIR=${DEVELOPER_DIR}"
    fi
  fi

  xcode_ver_line="$(xcodebuild -version | sed -n '1p')"
  xcode_major="$(printf '%s' "${xcode_ver_line}" | sed -E 's/^Xcode ([0-9]+).*/\1/')"
  if [[ -z "${xcode_major}" || "${xcode_major}" -lt 26 ]]; then
    echo "ERROR: VoidLink requires Xcode 26+ (iOS 26 SDK), found '${xcode_ver_line}'." >&2
    echo "Install Xcode 26+ from the Mac App Store or Apple Developer portal, then re-run." >&2
    exit 1
  fi
  echo "Active toolchain: ${xcode_ver_line}"

  if ! xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1; then
    echo "ERROR: Xcode first-launch setup is incomplete." >&2
    echo "Run: sudo xcodebuild -license accept && sudo xcodebuild -runFirstLaunch" >&2
    exit 1
  fi

  if ! xcrun --sdk iphoneos metal --version >/dev/null 2>&1 && ! xcrun metal --version >/dev/null 2>&1; then
    echo "Metal Toolchain missing; attempting download via xcodebuild -downloadComponent MetalToolchain..."
    run_cmd xcodebuild -downloadComponent MetalToolchain
    if [[ "${DRY_RUN}" -eq 0 ]] && ! xcrun --sdk iphoneos metal --version >/dev/null 2>&1 && ! xcrun metal --version >/dev/null 2>&1; then
      echo "ERROR: Metal Toolchain is still unavailable after download." >&2
      exit 1
    fi
  else
    metal_ver="$(xcrun --sdk iphoneos metal --version 2>/dev/null | head -n 1 || xcrun metal --version 2>/dev/null | head -n 1 || echo available)"
    echo "Metal Toolchain available: ${metal_ver}"
  fi

  prepare_platform_deps() {
    local plat="$1"
    local subdir="$2"
    local out_dir="$3"
    local manifest="${REPO_ROOT}/build/${out_dir}/manifest.txt"
    local script_sha current_sdk manifest_sha manifest_sdk needs_build=0

    script_sha="$(shasum -a 256 "${REPO_ROOT}/BuildScripts/build-ios-deps.sh" | awk '{print $1}')"
    current_sdk="$(xcrun --sdk "${plat}" --show-sdk-version)"

    if [[ "${REBUILD_DEPS}" -eq 1 || ! -f "${manifest}" ]]; then
      needs_build=1
    else
      manifest_sha="$(grep '^Script SHA256:' "${manifest}" | awk '{print $3}' || true)"
      manifest_sdk="$(grep '^Toolchain:' "${manifest}" | sed -nE "s|.*/ ${plat} SDK ([^ ]+).*|\1|p" || true)"
      if [[ "${manifest_sha}" != "${script_sha}" || "${manifest_sdk}" != "${current_sdk}" ]]; then
        echo "Cached ${plat} native deps are stale (script or SDK changed); rebuilding from official sources..."
        needs_build=1
      fi
    fi

    if [[ "${needs_build}" -eq 1 ]]; then
      run_cmd bash "${REPO_ROOT}/BuildScripts/build-ios-deps.sh" --platform "${plat}" --install-to-repo
    elif [[ ! -f "${REPO_ROOT}/libs/OpenSSL/lib/${subdir}/libssl.a" || ! -f "${REPO_ROOT}/libs/OpenSSL/lib/${subdir}/libcrypto.a" ]]; then
      echo "Installing verified cached ${plat} native deps into libs/..."
      run_cmd bash "${REPO_ROOT}/BuildScripts/build-ios-deps.sh" --platform "${plat}" --install-only
    else
      echo "Source-built native deps (${plat}, SDK ${current_sdk}) already up-to-date and installed."
    fi
  }

  if [[ "${SKIP_DEPS}" -eq 1 ]]; then
    echo "Skipped native dependency build (--skip-deps)."
  else
    if [[ "${TARGET_PLATFORM}" == "iphoneos" || "${TARGET_PLATFORM}" == "both" ]]; then
      prepare_platform_deps "iphoneos" "iOS" "deps-ios-arm64"
    fi
    if [[ "${TARGET_PLATFORM}" == "iphonesimulator" || "${TARGET_PLATFORM}" == "both" ]]; then
      prepare_platform_deps "iphonesimulator" "iOS-Sim" "deps-ios-sim-arm64"
    fi
  fi

  # -------------------------------------------------------------------------
  # 5. Locked SwiftPM Dependency Resolution
  # -------------------------------------------------------------------------
  echo ""
  echo "=== [5/5] Resolving locked SwiftPM dependencies ==="
  if [[ "${SKIP_SPM}" -eq 1 ]]; then
    echo "Skipped (--skip-spm)."
  else
    if ! run_cmd xcodebuild -resolvePackageDependencies \
      -project "${REPO_ROOT}/VoidLink.xcodeproj" \
      -scheme VoidLink \
      -clonedSourcePackagesDirPath "${REPO_ROOT}/build/SourcePackages" \
      -onlyUsePackageVersionsFromResolvedFile; then
      echo "Retrying SwiftPM package resolution with -scmProvider system..."
      run_cmd xcodebuild -resolvePackageDependencies \
        -project "${REPO_ROOT}/VoidLink.xcodeproj" \
        -scheme VoidLink \
        -clonedSourcePackagesDirPath "${REPO_ROOT}/build/SourcePackages" \
        -onlyUsePackageVersionsFromResolvedFile \
        -scmProvider system
    fi
  fi
fi

echo ""
echo "=== Running final environment verification ==="
check_plat="${TARGET_PLATFORM}"
if [[ "${check_plat}" == "both" ]]; then
  check_plat="all"
fi
if [[ "${SKIP_XCODE_STEPS}" -eq 1 ]]; then
  bash "${REPO_ROOT}/BuildScripts/check-macos-env.sh" --platform "${check_plat}" || true
else
  bash "${REPO_ROOT}/BuildScripts/check-macos-env.sh" --platform "${check_plat}"
fi
