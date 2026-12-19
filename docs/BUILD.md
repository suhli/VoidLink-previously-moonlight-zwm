# VoidLink (Unofficial Fork) Build Guide

本文档记录当前 `dev` 分支在本地 macOS 与 GitHub Actions CI 中的实际构建流程、依赖准备、缓存管理、版本号注入、未签名 IPA 打包校验，以及各目标平台的真实支持范围。

> 第三方依赖版本、官方源码 SHA256、具体编译参数与溯源状态统一维护在 [**`docs/DEPENDENCIES.md`**](DEPENDENCIES.md)，本文档不重复完整依赖清单。测试与验证方式见 [**`docs/TESTING.md`**](TESTING.md)；非 macOS（Windows / Linux）开发时的前置本地静态检查流程见 [**`docs/LOCAL_VALIDATION.md`**](LOCAL_VALIDATION.md)。

---

## 一、环境前置要求

| 工具 / 环境 | 要求说明 |
| --- | --- |
| **操作系统** | macOS（IPA 构建 CI 与自动化测试 CI 均支持 GitHub Public `macos-latest`、GetMac 按需 Runner `getmac` 与自托管 `self-hosted`（路由至 `["self-hosted", "macOS"]`）；自动触发的 push/PR 测试与其他未指定 `runner` 场景默认回退至 GitHub Public `macos-26`） |
| **Xcode / iOS SDK** | **Xcode 26+** / iOS 26+ SDK（`.github/workflows/build.yml` 与 `.github/workflows/test.yml` 均强制校验主版本 `>= 26`，兼容 Xcode 26.x / 27.x+；最低部署目标 `IPHONEOS_DEPLOYMENT_TARGET=14.0`） |
| **CMake** | 用于编译 `SDL2` 与 `Opus`（`BuildScripts/build-ios-deps.sh` 启动时校验 `cmake` 可用） |
| **标准命令行工具** | `bash`（兼容 macOS Bash 3.2+）、`git`、`curl`、`tar`、`shasum`、`lipo`、`nm`、`strings`、`xcrun`、`xcodebuild`、`ditto`、`zip`、`unzip` |
| **Python 3** | 仅依赖标准库；用于 `BuildScripts/generate-app-metadata.py` 生成应用内 `BuildMetadata/` 及打包许可证。若本地缺少 `python3`，Xcode Build Phase 会打印警告并跳过生成，应用运行时回退至内置静态元数据（CI 要求 `python3` 可用并强制校验产物） |

---

## 二、目标平台支持范围与现有限制

当前构建体系支持 **iOS / iPadOS `arm64` 真机（`iphoneos`）** 以及 **iOS Simulator `arm64`（`iphonesimulator`，用于自动化 XCTest 与 Release 编译校验）**；tvOS 相关平台仍存在明确阻塞，不得误认为已支持：

| 目标平台 / 构建方式 | 当前支持状态 | 实际说明与限制 |
| --- | --- | --- |
| **iOS / iPadOS `arm64` Release（CI）** | **完整支持** | `.github/workflows/build.yml` 自动准备源码构建原生依赖、解析锁定 SwiftPM、注入版本与元数据、打包并校验 `VoidLink-<version>-unsigned.ipa`。 |
| **iOS / iPadOS `arm64`（本地 Xcode）** | **需先运行前置脚本** | 仓库 `.gitignore` 排除了 `libs/OpenSSL/`，新克隆仓库缺失 OpenSSL 头文件与静态库，**无法直接点击 Xcode Build**；须先初始化递归 Submodule 并执行 `bash BuildScripts/build-ios-deps.sh --platform iphoneos --install-to-repo`。 |
| **iOS Simulator `arm64`（`iphonesimulator`）** | **源码构建与 CI 测试已接入（待 macOS/CI 首次实跑验证）** | `BuildScripts/build-ios-deps.sh --platform iphonesimulator --install-to-repo` 独立输出至 `build/deps-ios-sim-arm64/` 并安装至隔离的 `libs/*/include-iOS-Sim` 与 `libs/*/lib/iOS-Sim`，经 `vtool`/`otool` 校验 Mach-O `IOSSIMULATOR` 平台，不覆盖真机目录；`.github/workflows/test.yml` 使用独立缓存运行 `VoidLinkTests` 与 Simulator `Release` 编译验证（暂不额外支持历史 `x86_64` Simulator）。 |
| **tvOS（`appletvos`）** | **当前无法完成构建（暂缓）** | 无 CI 覆盖，脚本暂不构建 `appletvos`，仓库缺失 `libs/OpenSSL/lib/tvOS/lib{ssl,crypto}.a`，其余三项为历史预编译库。 |
| **tvOS Simulator（`appletvsimulator`）** | **当前无法完成构建（暂缓）** | 同 tvOS，缺失 `libs/OpenSSL/lib/tvOS-Sim/lib{ssl,crypto}.a`。 |

> 注：仓库根目录遗留的 [`appveyor.yml`](../appveyor.yml) 引用旧工程 `Moonlight.xcodeproj`，为上游历史残留文件，当前不可用。`libs/Build.txt`、`libs/Build-OpenSSL.txt` 与 `BuildScripts/build-libopus.sh` 均已标注为历史遗留说明/脚本（原文归档见 [`docs/audits/HISTORICAL_BUILD_NOTES.md`](audits/HISTORICAL_BUILD_NOTES.md)）。

---

## 三、本地构建流程（macOS / iOS `arm64`）

### 0. 一键环境检查与幂等初始化（推荐）

仓库提供面向 macOS（原生支持 Apple Silicon）的环境体检与可重复执行初始化脚本，复用与 CI 一致的 Xcode 26+ 检测、子模块锁定检出、`BuildScripts/build-ios-deps.sh` 及 SwiftPM 锁定解析逻辑：

```bash
# 仅审计当前 macOS 开发环境、Xcode 26+ / SDK / Metal Toolchain / CLI 工具与依赖状态（不修改系统）
bash BuildScripts/check-macos-env.sh

# 幂等初始化（初始化递归子模块、按需安装缺失的 cmake 与 ast-grep、编译安装原生依赖并解析锁定 SwiftPM）
bash BuildScripts/bootstrap-macos.sh --platform iphoneos

# 如需同时准备 iOS Simulator（arm64）原生依赖以本地运行 VoidLinkTests
bash BuildScripts/bootstrap-macos.sh --platform both
```

> 说明：`bootstrap-macos.sh` 不会执行无差别的 `brew upgrade`、不会使用 `git submodule update --remote`、也不会修改系统代理、Keychain、签名证书或 Shell 配置文件。若本机尚未升级至 Xcode 26+，可先运行 `bash BuildScripts/bootstrap-macos.sh --skip-xcode-steps` 完成子模块与本地静态检查工具准备。

如需手动分步执行，可按以下 4 个步骤操作：

### 1. 克隆仓库并初始化递归 Submodule

本仓库包含嵌套 Git Submodule（`moonlight-common-c` → `enet`、`nanors/deps/simde`，以及 `X1Kit`、`third_party/imgui`、`third_party/moonlight-audio-haptics`）：

```bash
git clone --recursive https://github.com/suhli/VoidLink-previously-moonlight-zwm.git
cd VoidLink-previously-moonlight-zwm
git checkout dev
git submodule update --init --recursive
```

确认所有子模块均已干净检出至锁定提交（输出行首不得出现 `-`、`+` 或 `U`）：

```bash
git submodule status --recursive
```

### 2. 从官方源码编译并安装原生依赖（iOS 真机 / Simulator 平台隔离）

执行 [`BuildScripts/build-ios-deps.sh`](../BuildScripts/build-ios-deps.sh) 从官方 SHA256 校验源码归档编译 `FFmpeg 6.1.2`、`SDL2 2.32.10`、`Opus 1.4`、`OpenSSL 3.3.2` 并安装至平台隔离目录：

```bash
# iOS / iPadOS arm64 真机（默认 --platform iphoneos）
bash BuildScripts/build-ios-deps.sh --platform iphoneos --install-to-repo

# iOS Simulator arm64（用于本地 / CI 运行 VoidLinkTests）
bash BuildScripts/build-ios-deps.sh --platform iphonesimulator --install-to-repo
```

脚本行为与平台隔离说明：

- **输出与缓存隔离**：`iphoneos` 输出至 `build/deps-ios-arm64/` 并安装到 `libs/*/include` 与 `libs/*/lib/iOS`；`iphonesimulator` 输出至 `build/deps-ios-sim-arm64/` 并安装到 `libs/*/include-iOS-Sim` 与 `libs/*/lib/iOS-Sim`。安装任一平台均不会清空另一平台的 OpenSSL、头文件或静态库目录；Xcode 通过 `HEADER_SEARCH_PATHS[sdk=iphonesimulator*]` 与 `OTHER_LDFLAGS[sdk=iphoneos*]` / `OTHER_LDFLAGS[sdk=iphonesimulator*]` 严格隔离链接。
- **Mach-O 平台校验**：除 `lipo -archs == arm64` 外，`build-ios-deps.sh` 会提取各静态库内的 `.o` 目标文件并调用 `vtool -show-build`（回退 `otool -l`）强制断言 `IOS` 与 `IOSSIMULATOR` 平台元数据不混用，并校验全部 7 个 `.a` 安装前后 SHA256 一致。
- **仅重新安装已编译产物**：若对应平台的 `manifest.txt` 已存在，可执行 `bash BuildScripts/build-ios-deps.sh --platform <iphoneos|iphonesimulator> --install-only`。
- **工作区提示**：`--install-to-repo` / `--install-only` 会覆盖 Git 已跟踪的 `libs/{FFmpeg,SDL2,opus}` 静态库或头文件。**提交代码前请勿误提交被覆盖的 `libs/` 二进制或头文件。**

### 3. 严格按 `Package.resolved` 解析 SwiftPM 依赖

```bash
xcodebuild -resolvePackageDependencies \
  -project VoidLink.xcodeproj \
  -scheme VoidLink \
  -clonedSourcePackagesDirPath "$PWD/build/SourcePackages" \
  -onlyUsePackageVersionsFromResolvedFile
```

### 4. 编译 / 归档 `VoidLink`

- **Xcode GUI**：打开 `VoidLink.xcodeproj`，选择共享 Scheme **`VoidLink`**，真机安装需在 Signing & Capabilities 中配置你自己的 Apple Developer Team 与 Bundle Identifier。
- **命令行无签名归档**（与 CI 保持一致）：
  ```bash
  xcodebuild archive \
    -project VoidLink.xcodeproj \
    -scheme VoidLink \
    -configuration Release \
    -sdk iphoneos \
    -destination 'generic/platform=iOS' \
    -archivePath "$PWD/build/VoidLink.xcarchive" \
    -derivedDataPath "$PWD/build/DerivedData" \
    -clonedSourcePackagesDirPath "$PWD/build/SourcePackages" \
    -onlyUsePackageVersionsFromResolvedFile \
    ARCHS=arm64 \
    ONLY_ACTIVE_ARCH=NO \
    VOIDLINK_DEPS_MANIFEST="$PWD/build/deps-ios-arm64/manifest.txt" \
    CODE_SIGN_STYLE=Manual \
    CODE_SIGN_IDENTITY="" \
    EXPANDED_CODE_SIGN_IDENTITY="" \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGNING_ALLOWED=NO \
    AD_HOC_CODE_SIGNING_ALLOWED=NO \
    CODE_SIGN_ENTITLEMENTS="" \
    DEVELOPMENT_TEAM="" \
    PROVISIONING_PROFILE="" \
    PROVISIONING_PROFILE_SPECIFIER=""
  ```
- **应用内元数据与许可证自动生成**：Xcode 构建期间会自动执行 `Generate App Metadata & Licenses` Run Script Build Phase，调用 `BuildScripts/generate-app-metadata.py` 将 `BuildMetadata/{AppMetadata.json,BuildInfo.json,Contributors.json,Dependencies.json,CHANGELOG.md}` 与 `LICENSE.txt`、`THIRD-PARTY-NOTICES.txt`、`licenses/*` 写入 `.app` Bundle，不会向 Git 工作区写入动态文件。

---

## 四、GitHub Actions CI 构建与发布流程

工作流定义位于 [`.github/workflows/build.yml`](../.github/workflows/build.yml)（**Build & Release Unsigned IPA**），通过手动 `workflow_dispatch` 触发，支持在 GitHub Public（`macos-latest`，默认）、GetMac 按需 Runner（`getmac`）与自托管 macOS Runner（`self-hosted`，自动路由至 `["self-hosted", "macOS"]`）之间切换（未指定时回退至 `macos-26`，超时 60 分钟，按 `inputs.version` 做并发隔离，不自动取消进行中的任务）。

### 1. 触发参数与版本号映射规则

| 输入参数 | 类型 / 必填 | 说明 |
| --- | --- | --- |
| `version` | `string`（必填） | 发布版本号，不含前导 `v`（最大 64 字符），支持 2/3/4 段数字核心及可选 SemVer prerelease 后缀（如 `3.5.23`、`3.5.23.1`、`3.5.23-cus.rc1`；第 4 段数字须为 `0–999`）。 |
| `discard_cache` | `boolean`（默认 `false`） | 设为 `true` 时丢弃/绕过原生依赖 `actions/cache`，强制重新从官方源码全量编译 4 项原生库且不写回缓存。 |
| `runner` | `choice`（默认 `macos-latest`） | 选择 macOS 构建 Runner：`macos-latest`（GitHub Public Runner）、`getmac`（GetMac Apple Silicon ARM64 按需 Runner）或 `self-hosted`（自托管 macOS Runner，工作流自动附加 `macOS` 标签路由为 `["self-hosted", "macOS"]`）。工作流会自动补齐 `/opt/homebrew/bin` 到 `PATH`、清理自托管工作区残留归档目录、按需检测 `cmake`/`gh`、通过 `DEVELOPER_DIR`（仅在支持免密 `sudo -n` 时同步 `xcode-select`）选择最高可用稳定版 Xcode `>= 26`（兼容 26.x / 27.x+），并兼容 Xcode 26/27+ Metal Toolchain 检测与自动下载，无硬编码 Runner 路径。 |

iOS `Info.plist` 版本映射与 Release 规则（不修改仓库 `project.pbxproj`）：

- 2 段（如 `3.5`）：`MARKETING_VERSION=3.5`，`CURRENT_PROJECT_VERSION=3.5.0`
- 3 段（如 `3.5.23`）：`MARKETING_VERSION=3.5.23`，`CURRENT_PROJECT_VERSION=3.5.23000`
- 4 段（如 `3.5.23.1`）：`MARKETING_VERSION=3.5.23`，`CURRENT_PROJECT_VERSION=3.5.23001`
- 含 `-` 后缀（如 `3.5.23-cus.rc1`）：GitHub Release 自动附带 `--prerelease`，完整版本字符串通过 `VOIDLINK_RELEASE_VERSION` 注入 `BuildMetadata/BuildInfo.json`（About 页面优先展示完整版本）。
- Git Tag 为 `v<version>`；CI 在编译前与发布前两次校验远端 Tag 与 GitHub Release 不存在，**拒绝覆盖已有 Tag 或 Release**。

### 2. 原生依赖缓存管理与源码构建

- **缓存键**：`ios-arm64-deps-v1-sdk-${IOS_SDK_VERSION}-${script_hash}`（`script_hash` 为 `BuildScripts/build-ios-deps.sh` SHA256 前 16 位）。
- **缓存目录**：`build/deps-ios-arm64/`（含全部 7 个静态库、头文件与 `manifest.txt`）。
- **三种运行模式**（写入 `VOIDLINK_DEPS_SOURCE_MODE` 与 Release Notes）：
  1. `discard_cache=false` 且缓存命中：`restored from CI cache (previously built from official source)`（跳过重编，仅执行 `--install-only` 与复制 SHA256 校验）；
  2. `discard_cache=false` 且缓存未命中：`rebuilt from official source (cache miss)`（源码编译并写入缓存）；
  3. `discard_cache=true`：`rebuilt from official source (discard_cache=true)`（跳过读取与写入缓存，强制全量源码编译）。

### 3. 构建、元数据注入、Unsigned IPA 生成与校验

CI 按顺序执行以下阶段：

1. **检出与环境锁定**：`actions/checkout@v4`（`submodules: recursive`、`fetch-depth: 1`）→ 校验 `git submodule status --recursive` 无异常 → 解析记录 `Package.resolved` → 选取最高可用稳定版 Xcode `>= 26`（兼容 26.x / 27.x+）。
2. **原生依赖准备与安装**：按缓存策略准备 `build/deps-ios-arm64/` → `bash BuildScripts/build-ios-deps.sh --install-only` 覆盖 `libs/` 并校验 7 个 `.a` SHA256。
3. **脚本单测、日志策略检查与包解析**：执行 `python3 -m unittest discover -s BuildScripts/tests -p 'test_*.py' -v` 与 `python3 BuildScripts/check-logging-policy.py` → 确认 `VoidLink.xcscheme` 存在 → `-onlyUsePackageVersionsFromResolvedFile` 解析 SwiftPM。
4. **Unsigned Archive 与完整版本注入**：执行 `xcodebuild archive`（`Release` / `iphoneos` / `arm64` / 全部签名开关禁用），注入 `MARKETING_VERSION`、`CURRENT_PROJECT_VERSION`、`VOIDLINK_RELEASE_VERSION`、`VOIDLINK_RELEASE_TAG`、`VOIDLINK_DEPS_MANIFEST`、`VOIDLINK_DEPS_SOURCE_MODE`、`VOIDLINK_XCODE_*`、`VOIDLINK_SDK_VERSION`、`GITHUB_*`。
5. **打包与强校验**：
   - 使用 `ditto` 复制 `VoidLink.app` 至 `build/ipa-staging/Payload/VoidLink.app`；
   - 运行 `python3 BuildScripts/generate-app-metadata.py --verify-bundle "$staged_app" --expected-release-version "$RELEASE_VERSION"`，校验 `BuildMetadata/*`、`LICENSE.txt`、`THIRD-PARTY-NOTICES.txt`、`licenses/*`、JSON Schema、版本一致、无本机路径/凭证泄露与无上游公司/ICP 字符串；
   - 校验 `Info.plist` 版本、`lipo -archs` == `arm64`、`find` 与 `otool -L` 无任何 `easytier` 残留；
   - 若 `Frameworks/` 存在任何嵌入式框架/动态库则剥离继承签名，随后强制确认无 `_CodeSignature`、`embedded.mobileprovision`、`CodeResources` 且 `codesign -dv` 无签名；
   - 打包 `VoidLink-<version>-unsigned.ipa`，通过 `unzip -l` 复核必需元数据/许可证文件存在且无签名或 EasyTier 条目；
   - 生成并核验 `VoidLink-<version>-unsigned.ipa.sha256`。
6. **产物上传与发布**：上传 7 天保留期 Workflow Artifact，并调用 `gh release create` 发布附带构建信息、锁定 Submodule、`Package.resolved`、原生依赖 `manifest.txt` 与对应源码复现指引的 GitHub Release（不向 App Store / TestFlight 分发）。
