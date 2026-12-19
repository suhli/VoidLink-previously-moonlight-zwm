#!/usr/bin/env bash
# VoidLink macOS local development environment check script.
#
# Audits Apple Silicon/macOS host configuration, Xcode 26+ toolchain, iOS/Simulator SDKs,
# Metal Toolchain, required CLI tools, Git submodules, SwiftPM lockfile, and native
# dependency installation status without mutating system or repository state.
#
# Compatible with macOS Bash 3.2+.
#
# Usage:
#   bash BuildScripts/check-macos-env.sh [--platform iphoneos|iphonesimulator|all] [--strict]

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

CHECK_PLATFORM="all"
STRICT_MODE=0

usage() {
  cat <<'EOF'
Usage: bash BuildScripts/check-macos-env.sh [options]

Options:
  --platform <iphoneos|iphonesimulator|all>  Platform scope to check (default: all)
  --strict                                   Exit non-zero on warnings as well as failures
  -h, --help                                 Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --platform)
      if [[ $# -lt 2 ]]; then
        echo "ERROR: --platform requires an argument (iphoneos, iphonesimulator, or all)" >&2
        exit 2
      fi
      CHECK_PLATFORM="$2"
      shift 2
      ;;
    --platform=*)
      CHECK_PLATFORM="${1#*=}"
      shift
      ;;
    --strict)
      STRICT_MODE=1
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

case "${CHECK_PLATFORM}" in
  iphoneos|iphonesimulator|all) ;;
  *)
    echo "ERROR: Unsupported --platform '${CHECK_PLATFORM}'. Expected iphoneos, iphonesimulator, or all." >&2
    exit 2
    ;;
esac

# Ensure Apple Silicon Homebrew paths are discoverable in non-login shells (matches CI build.yml).
for brew_bin in /opt/homebrew/bin /opt/homebrew/sbin; do
  if [[ -d "$brew_bin" ]]; then
    case ":${PATH}:" in
      *":${brew_bin}:"*) ;;
      *) export PATH="${brew_bin}:${PATH}" ;;
    esac
  fi
done

PASS_COUNT=0
WARN_COUNT=0
FAIL_COUNT=0

log_pass() {
  PASS_COUNT=$((PASS_COUNT + 1))
  printf '[PASS] %s\n' "$1"
}

log_warn() {
  WARN_COUNT=$((WARN_COUNT + 1))
  printf '[WARN] %s\n' "$1"
}

log_fail() {
  FAIL_COUNT=$((FAIL_COUNT + 1))
  printf '[FAIL] %s\n' "$1"
}

log_info() {
  printf '[INFO] %s\n' "$1"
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
    printf '%s|%s\n' "$selected_xcode" "$selected_version"
  fi
}

echo "=== VoidLink macOS Development Environment Check ==="
echo "Repository: ${REPO_ROOT}"
echo "Scope:      ${CHECK_PLATFORM}"
echo ""

# ---------------------------------------------------------------------------
# 1. Host OS, Architecture & Disk Space
# ---------------------------------------------------------------------------
echo "--- [1/5] Host System & Architecture ---"
if [[ "$(uname -s)" != "Darwin" ]]; then
  log_fail "This script requires macOS (detected: $(uname -s))."
  exit 1
fi

macos_ver="$(sw_vers -productVersion 2>/dev/null || echo unknown)"
macos_build="$(sw_vers -buildVersion 2>/dev/null || echo unknown)"
host_arch="$(uname -m)"
cpu_brand="$(sysctl -n machdep.cpu.brand_string 2>/dev/null || echo unknown)"
rosetta_flag="$(sysctl -in sysctl.proc_translated 2>/dev/null || echo 0)"

log_pass "macOS ${macos_ver} (Build ${macos_build}), CPU: ${cpu_brand}, arch: ${host_arch}"
if [[ "${rosetta_flag}" == "1" ]]; then
  log_warn "Current shell is running under Rosetta 2 translation; prefer native arm64 shell on Apple Silicon."
else
  log_pass "Running natively (not translated by Rosetta 2)."
fi

avail_kb="$(df -k "${REPO_ROOT}" | awk 'NR==2 {print $4}')"
if [[ -n "${avail_kb}" && "${avail_kb}" -lt 15728640 ]]; then
  avail_gb="$((avail_kb / 1048576))"
  log_warn "Low free disk space on workspace volume (${avail_gb} GiB free; recommend >= 15 GiB for native deps & DerivedData)."
else
  avail_gb="$((avail_kb / 1048576))"
  log_pass "Available disk space on workspace volume: ~${avail_gb} GiB."
fi

if command -v brew >/dev/null 2>&1; then
  brew_path="$(command -v brew)"
  brew_ver="$(brew --version 2>/dev/null | head -n 1 || echo unknown)"
  if [[ "${host_arch}" == "arm64" && "${brew_path}" == "/opt/homebrew/bin/brew" ]]; then
    log_pass "Homebrew (Apple Silicon native): ${brew_ver} (${brew_path})"
  else
    log_warn "Homebrew found at ${brew_path} (${brew_ver}); expected /opt/homebrew/bin/brew on Apple Silicon."
  fi
else
  log_warn "Homebrew not found (optional if cmake is already installed)."
fi

# ---------------------------------------------------------------------------
# 2. Xcode & Apple Toolchain
# ---------------------------------------------------------------------------
echo ""
echo "--- [2/5] Xcode & Apple Toolchain ---"
active_dev_dir="${DEVELOPER_DIR:-$(xcode-select -p 2>/dev/null || true)}"
log_info "Active developer directory: ${active_dev_dir:-<unset>}"

best_xcode_info="$(find_best_xcode_26)"
if [[ -n "${best_xcode_info}" ]]; then
  best_xcode_app="${best_xcode_info%%|*}"
  best_xcode_ver="${best_xcode_info#*|}"
  log_info "Detected compatible Xcode in /Applications: ${best_xcode_app} (${best_xcode_ver})"
fi

xcode_ok=0
if command -v xcodebuild >/dev/null 2>&1 && xcode_out="$(xcodebuild -version 2>/dev/null)"; then
  xcode_ver_line="$(printf '%s\n' "${xcode_out}" | sed -n '1p')"
  xcode_build_line="$(printf '%s\n' "${xcode_out}" | sed -n '2p')"
  xcode_major="$(printf '%s' "${xcode_ver_line}" | sed -E 's/^Xcode ([0-9]+).*/\1/')"
  if [[ -n "${xcode_major}" && "${xcode_major}" -ge 26 ]]; then
    log_pass "${xcode_ver_line} (${xcode_build_line}) satisfies VoidLink requirement (>= 26)."
    xcode_ok=1
  else
    log_fail "Active ${xcode_ver_line} (${xcode_build_line}) is too old; VoidLink requires Xcode 26+ (project objectVersion 70 & iOS 26 SDK)."
    if [[ -n "${best_xcode_info}" ]]; then
      log_info "Switch via: sudo xcode-select -s \"${best_xcode_app}/Contents/Developer\" (or export DEVELOPER_DIR=\"${best_xcode_app}/Contents/Developer\")"
    else
      log_info "Install Xcode 26+ via Mac App Store or Apple Developer portal, then run: sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
    fi
  fi
else
  log_fail "xcodebuild is unavailable or failed to execute."
fi

if xcodebuild -checkFirstLaunchStatus >/dev/null 2>&1; then
  log_pass "Xcode first-launch setup and license acceptance verified."
else
  log_fail "Xcode first-launch check failed (license not accepted or components not initialized). Run: sudo xcodebuild -license accept && sudo xcodebuild -runFirstLaunch"
fi

if clang_ver="$(xcrun clang --version 2>/dev/null | head -n 1)"; then
  log_pass "Apple Clang: ${clang_ver}"
else
  log_fail "xcrun clang unavailable."
fi

if swift_ver="$(xcrun swift --version 2>/dev/null | head -n 1)"; then
  log_pass "Swift: ${swift_ver}"
else
  log_fail "xcrun swift unavailable."
fi

if [[ "${CHECK_PLATFORM}" == "iphoneos" || "${CHECK_PLATFORM}" == "all" ]]; then
  if ios_sdk_ver="$(xcrun --sdk iphoneos --show-sdk-version 2>/dev/null)"; then
    ios_sdk_major="$(printf '%s' "${ios_sdk_ver}" | cut -d. -f1)"
    if [[ -n "${ios_sdk_major}" && "${ios_sdk_major}" -ge 26 ]]; then
      log_pass "iOS SDK (iphoneos): ${ios_sdk_ver}"
    else
      log_fail "iOS SDK (iphoneos) is ${ios_sdk_ver}; VoidLink requires iOS 26+ SDK."
    fi
  else
    log_fail "iOS SDK (iphoneos) not found."
  fi
fi

if [[ "${CHECK_PLATFORM}" == "iphonesimulator" || "${CHECK_PLATFORM}" == "all" ]]; then
  if sim_sdk_ver="$(xcrun --sdk iphonesimulator --show-sdk-version 2>/dev/null)"; then
    sim_sdk_major="$(printf '%s' "${sim_sdk_ver}" | cut -d. -f1)"
    if [[ -n "${sim_sdk_major}" && "${sim_sdk_major}" -ge 26 ]]; then
      log_pass "iOS Simulator SDK (iphonesimulator): ${sim_sdk_ver}"
    else
      log_fail "iOS Simulator SDK (iphonesimulator) is ${sim_sdk_ver}; VoidLink requires iOS 26+ Simulator SDK."
    fi
  else
    log_fail "iOS Simulator SDK (iphonesimulator) not found."
  fi
fi

if metal_ver="$(xcrun --sdk iphoneos metal --version 2>/dev/null | head -n 1)" && [[ -n "${metal_ver}" ]]; then
  log_pass "Metal Toolchain: ${metal_ver}"
elif metal_ver="$(xcrun metal --version 2>/dev/null | head -n 1)" && [[ -n "${metal_ver}" ]]; then
  log_pass "Metal Toolchain: ${metal_ver}"
else
  log_fail "Metal Toolchain missing for active Xcode. Install via: xcodebuild -downloadComponent MetalToolchain"
fi

if [[ "${CHECK_PLATFORM}" == "iphonesimulator" || "${CHECK_PLATFORM}" == "all" ]]; then
  if sim_summary="$(python3 - <<'PY' 2>/dev/null
import json, subprocess, sys
raw = subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "-j"], text=True, stderr=subprocess.DEVNULL)
data = json.loads(raw)
cands = []
for rt, devs in data.get("devices", {}).items():
    if "iOS" not in rt:
        continue
    for d in devs:
        if d.get("isAvailable") and "iPhone" in d.get("name", ""):
            cands.append((rt, d["name"], d["udid"]))
cands.sort(reverse=True)
if not cands:
    sys.exit(1)
rt, name, udid = cands[0]
print(f"{name} ({rt}, {udid}) [{len(cands)} available]")
PY
  )"; then
    log_pass "iPhone Simulator available: ${sim_summary}"
  else
    log_warn "No available iPhone Simulator runtime detected (or CoreSimulatorService unavailable in current environment)."
  fi
fi

# ---------------------------------------------------------------------------
# 3. Required CLI Tools & Static Analysis Tools
# ---------------------------------------------------------------------------
echo ""
echo "--- [3/5] Build & Validation CLI Tools ---"
required_cli=(git cmake make python3 curl tar shasum lipo nm strings vtool otool ditto zip unzip)
for tool in "${required_cli[@]}"; do
  if loc="$(command -v "${tool}" 2>/dev/null)"; then
    case "${tool}" in
      cmake)
        cmake_ver="$(cmake --version 2>/dev/null | head -n 1 | awk '{print $3}')"
        cmake_major="$(printf '%s' "${cmake_ver}" | cut -d. -f1)"
        cmake_minor="$(printf '%s' "${cmake_ver}" | cut -d. -f2)"
        if [[ -n "${cmake_major}" && ( "${cmake_major}" -gt 3 || ( "${cmake_major}" -eq 3 && "${cmake_minor}" -ge 28 ) ) ]]; then
          log_pass "cmake ${cmake_ver} (${loc})"
        else
          log_warn "cmake ${cmake_ver} (${loc}) is older than 3.28; consider running: HOMEBREW_NO_AUTO_UPDATE=1 brew upgrade cmake"
        fi
        ;;
      git|python3)
        ver="$("${tool}" --version 2>/dev/null | head -n 1)"
        log_pass "${ver} (${loc})"
        ;;
      *)
        log_pass "${tool} (${loc})"
        ;;
    esac
  else
    log_fail "Missing required CLI tool: ${tool}"
  fi
done

ast_grep_bin=""
if [[ -x "${REPO_ROOT}/.local-tools/ast-grep/ast-grep" ]]; then
  ast_grep_bin="${REPO_ROOT}/.local-tools/ast-grep/ast-grep"
elif command -v ast-grep >/dev/null 2>&1; then
  ast_grep_bin="$(command -v ast-grep)"
elif command -v sg >/dev/null 2>&1 && sg --version 2>/dev/null | grep -iq 'ast-grep'; then
  ast_grep_bin="$(command -v sg)"
fi

if [[ -n "${ast_grep_bin}" ]]; then
  ag_ver="$("${ast_grep_bin}" --version 2>/dev/null | head -n 1 || echo unknown)"
  log_pass "ast-grep (for BuildScripts/check-local.py): ${ag_ver} (${ast_grep_bin})"
else
  log_warn "ast-grep not installed (required by BuildScripts/check-local.py). Install via: python3 BuildScripts/setup-local-tools.py --tools ast-grep"
fi

# ---------------------------------------------------------------------------
# 4. Repository Submodules, Scheme & SwiftPM Lockfile
# ---------------------------------------------------------------------------
echo ""
echo "--- [4/5] Repository Submodules & Project Files ---"
submod_status="$(git -C "${REPO_ROOT}" submodule status --recursive 2>/dev/null || true)"
if [[ -z "${submod_status}" ]]; then
  log_fail "Failed to query git submodules."
elif printf '%s\n' "${submod_status}" | grep -qE '^[-+U]'; then
  log_fail "Submodules are uninitialized, modified, or conflicted. Run: git submodule update --init --recursive"
  printf '%s\n' "${submod_status}" | sed 's/^/       /'
else
  submod_count="$(printf '%s\n' "${submod_status}" | wc -l | tr -d ' ')"
  log_pass "All ${submod_count} recursive git submodules cleanly checked out at locked commits."
fi

pkg_resolved="${REPO_ROOT}/VoidLink.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
if [[ -f "${pkg_resolved}" ]]; then
  log_pass "SwiftPM lockfile present: VoidLink.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
else
  log_fail "Missing SwiftPM lockfile: ${pkg_resolved}"
fi

scheme_file="${REPO_ROOT}/VoidLink.xcodeproj/xcshareddata/xcschemes/VoidLink.xcscheme"
if [[ -f "${scheme_file}" ]]; then
  log_pass "Shared Xcode scheme present: VoidLink.xcscheme"
else
  log_fail "Missing shared Xcode scheme: ${scheme_file}"
fi

if [[ "${xcode_ok}" -eq 1 ]]; then
  if [[ -d "${REPO_ROOT}/build/SourcePackages" ]]; then
    if xcodebuild -list -project "${REPO_ROOT}/VoidLink.xcodeproj" \
      -clonedSourcePackagesDirPath "${REPO_ROOT}/build/SourcePackages" \
      -onlyUsePackageVersionsFromResolvedFile \
      -disableAutomaticPackageResolution >/dev/null 2>&1; then
      log_pass "VoidLink.xcodeproj parsed cleanly by active xcodebuild (offline SwiftPM cache)."
    else
      log_fail "xcodebuild -list failed to parse VoidLink.xcodeproj."
    fi
  else
    log_warn "SwiftPM cache not yet resolved at build/SourcePackages. Run: bash BuildScripts/bootstrap-macos.sh"
  fi
fi

# ---------------------------------------------------------------------------
# 5. Source-Built Native Dependencies Status
# ---------------------------------------------------------------------------
echo ""
echo "--- [5/5] Source-Built Native Dependencies ---"
check_native_deps_platform() {
  local plat="$1"
  local subdir="$2"
  local out_dir="$3"
  local manifest="${REPO_ROOT}/build/${out_dir}/manifest.txt"
  local openssl_ssl="${REPO_ROOT}/libs/OpenSSL/lib/${subdir}/libssl.a"
  local openssl_crypto="${REPO_ROOT}/libs/OpenSSL/lib/${subdir}/libcrypto.a"

  if [[ -f "${manifest}" && -f "${openssl_ssl}" && -f "${openssl_crypto}" ]]; then
    local toolchain_line
    toolchain_line="$(grep '^Toolchain:' "${manifest}" | head -n 1 || true)"
    log_pass "Native deps (${plat}) built and installed (${toolchain_line:-manifest present})."
  elif [[ -f "${manifest}" ]]; then
    log_warn "Native deps (${plat}) cache exists at build/${out_dir} but not installed in libs/. Run: bash BuildScripts/build-ios-deps.sh --platform ${plat} --install-only"
  else
    log_warn "Native deps (${plat}) not yet built (libs/OpenSSL/lib/${subdir} missing). Run: bash BuildScripts/build-ios-deps.sh --platform ${plat} --install-to-repo"
  fi
}

if [[ "${CHECK_PLATFORM}" == "iphoneos" || "${CHECK_PLATFORM}" == "all" ]]; then
  check_native_deps_platform "iphoneos" "iOS" "deps-ios-arm64"
fi
if [[ "${CHECK_PLATFORM}" == "iphonesimulator" || "${CHECK_PLATFORM}" == "all" ]]; then
  check_native_deps_platform "iphonesimulator" "iOS-Sim" "deps-ios-sim-arm64"
fi

echo ""
echo "=== Summary: ${PASS_COUNT} PASS, ${WARN_COUNT} WARN, ${FAIL_COUNT} FAIL ==="
if [[ "${FAIL_COUNT}" -gt 0 ]]; then
  exit 1
fi
if [[ "${STRICT_MODE}" -eq 1 && "${WARN_COUNT}" -gt 0 ]]; then
  exit 1
fi
exit 0
