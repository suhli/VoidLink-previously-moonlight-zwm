# Third-Party Dependencies & Build Provenance

本文档是当前仓库 **`dev` 分支**第三方依赖状态、源码构建配置、目标平台覆盖范围、构建溯源验证机制及许可证合规状态的权威记录，基于仓库当前实际文件与配置核查整理：

- 原生依赖构建脚本：[`BuildScripts/build-ios-deps.sh`](../BuildScripts/build-ios-deps.sh)
- CI 打包与发布流水线：[`.github/workflows/build.yml`](../.github/workflows/build.yml)
- 应用内元数据与许可证打包脚本：[`BuildScripts/generate-app-metadata.py`](../BuildScripts/generate-app-metadata.py)、[`BuildScripts/app-metadata-static.json`](../BuildScripts/app-metadata-static.json)
- Xcode 工程配置：[`VoidLink.xcodeproj/project.pbxproj`](../VoidLink.xcodeproj/project.pbxproj)、[`moonlight-common/moonlight-common.xcodeproj/project.pbxproj`](../moonlight-common/moonlight-common.xcodeproj/project.pbxproj)
- Submodule 与 SwiftPM 锁定文件：[`.gitmodules`](../.gitmodules)、[`Package.resolved`](../VoidLink.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved)
- 许可证与声明文件：[`LICENSE.txt`](../LICENSE.txt)、[`THIRD-PARTY-NOTICES.txt`](../THIRD-PARTY-NOTICES.txt)、[`licenses/`](../licenses/)

> **关联文档与历史归档**
>
> - 本地与 CI 构建流程、平台限制及未签名 IPA 打包步骤请见 [**`docs/BUILD.md`**](BUILD.md)；测试与验证指引请见 [**`docs/TESTING.md`**](TESTING.md)。
> - 原项目整改前关于历史预编译 `FFmpeg`、`SDL2`、`Opus`、已移除的预编译 SwiftPM `OpenSSL-Package` 及历史构建说明（`libs/Build*.txt`）的审计与原文已完整归档至 [**`docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md`**](audits/HISTORICAL_PREBUILT_DEPENDENCIES.md) 与 [**`docs/audits/HISTORICAL_BUILD_NOTES.md`**](audits/HISTORICAL_BUILD_NOTES.md)。本文档仅描述当前实际工程状态。

---

## 溯源与构建状态术语定义

为避免概念混用，本文档严格区分以下状态定义。**源码存在、版本固定、源码编译、二进制验证与逐字节可复现构建互不等同，不得混用**；所有标为 `Verified` 的项目均对应明确核查依据：

| 状态标签 | 含义说明 |
| --- | --- |
| **`Source-built`** | 产物由源码编译生成。用于 CI 原生依赖时，涵盖“本次从源码编译”与“命中同一源码构建脚本与 SDK 对应 CI 缓存”两种路径，但**绝不**将缓存命中描述为每次 CI 均重新编译；且仅适用于明确覆盖的目标平台。 |
| **`Pinned`** | 上游版本、官方源码归档 SHA256 或 Git Commit SHA 已在仓库脚本、Git Submodule gitlink 或 `Package.resolved` 中固定。 |
| **`Verified`** | 具备可复核的实际验证依据（如官方 Tarball SHA256 校验、静态库架构/符号/许可字符串检查、安装前后 `.a` 一致性校验、Git Submodule 提交锁定或 `project.pbxproj` 链接配置实测）。 |
| **`Unverified`** | 部分来源、上游确切 Tag/Commit、编译参数或本地未覆盖产物的构建状态无法独立确认。 |
| **`Legacy`** | 继承自上游的历史遗留二进制、文档或已废弃脚本（如仓库 `libs/` 中残留的旧 `.a` 静态库及 `BuildScripts/build-libopus.sh`）。 |
| **`Not linked`** | 文件存在于仓库、Submodule 或 `Package.resolved` 中，但未编译或未链接进入当前 iOS `arm64` 发行目标。 |
| **`Removed`** | 已从源码、工程配置、依赖锁文件与 CI 发行产物中彻底删除。 |
| **`Unknown`** | 当前仓库或构建环境中缺少足够证据以确定其状态。 |

---

## 一、当前依赖状态总览

以下矩阵反映当前 `dev` 分支在 **GitHub Actions iOS `arm64` Release IPA**（[`.github/workflows/build.yml`](../.github/workflows/build.yml)）中的真实依赖状态（其他平台的覆盖限制见[第五节](#五各目标平台构建覆盖情况)）：

| 依赖名称 | 版本或 Commit | SPDX 许可证 | 依赖来源 | 直接 / 传递 | 构建及链接方式 | 进入当前 CI IPA | 源码构建状态 | 溯源验证状态（含依据） |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| **FFmpeg** (`libavcodec`, `libavformat`, `libavutil`) | `6.1.2` (`ffmpeg-6.1.2.tar.xz`) | `LGPL-2.1-or-later` | 官方源码归档（`ffmpeg.org`） | 直接 | `build-ios-deps.sh` 编译为静态库，经 SDK 条件 `OTHER_LDFLAGS[sdk=iphoneos*]` / `[sdk=iphonesimulator*]` 静态链接进 `VoidLink` | **是** | `Source-built`（iOS `arm64` & Simulator `arm64`，独立缓存） | `Pinned` + `Verified`（源码 SHA256、Mach-O 平台/架构/符号/许可串、安装复制 SHA256 校验） |
| **SDL2** (`libSDL2.a`) | `2.32.10` (`SDL2-2.32.10.tar.gz`) | `Zlib` | 官方源码归档（`libsdl-org/SDL`） | 直接 | `build-ios-deps.sh` 经 CMake 编译为静态库，经 SDK 条件 `OTHER_LDFLAGS[sdk=iphoneos*]` / `[sdk=iphonesimulator*]` 静态链接进 `VoidLink` | **是** | `Source-built`（iOS `arm64` & Simulator `arm64`，独立缓存） | `Pinned` + `Verified`（源码 SHA256、Mach-O 平台/架构/符号、安装复制 SHA256 校验） |
| **Opus** (`libopus.a`) | `1.4` (`opus-1.4.tar.gz`) | `BSD-3-Clause` | 官方源码归档（`downloads.xiph.org`） | 直接 | `build-ios-deps.sh` 经 CMake 编译为静态库，经 `OTHER_LDFLAGS` 静态链接进 `VoidLink` | **是** | `Source-built`（iOS `arm64` CI，可缓存复用 / `discard_cache` 强制重编） | `Pinned` + `Verified`（源码 SHA256、架构/符号、安装复制 SHA256 校验） |
| **OpenSSL** (`libssl.a`, `libcrypto.a`) | `3.3.2` (`openssl-3.3.2.tar.gz`) | `Apache-2.0` | 官方源码归档（`openssl/openssl`） | 直接 | `build-ios-deps.sh` 编译为静态库，经 `OTHER_LDFLAGS` 静态链接进 `VoidLink`（不再使用预编译 SPM 或动态 Framework） | **是** | `Source-built`（iOS `arm64` CI，可缓存复用 / `discard_cache` 强制重编） | `Pinned` + `Verified`（源码 SHA256、架构/符号、安装复制 SHA256 校验） |
| **Moonlight Common (`voidlink-c`)** | `efed38d070d0a271e56190b3525173b56ef3d102` | `GPL-3.0-or-later` | Git Submodule（`TrueZhuangJia/voidlink-c`） | 直接 | 经子工程 `moonlight-common.xcodeproj` 编译为 `libmoonlight-common.a` 并静态链接 | **是** | `Source-built` | `Pinned` + `Verified`（Git gitlink 锁定 + CI Submodule 状态检查） |
| **ENet** | `115a10baa1d7f291ff5b870765610fd3b4a6e43c` | `MIT` | 嵌套 Git Submodule（`cgutman/enet`） | 传递（经 `voidlink-c`） | 由 `moonlight-common.xcodeproj` 编译进 `libmoonlight-common.a` | **是** | `Source-built` | `Pinned` + `Verified`（嵌套 gitlink 锁定 + CI 递归检查） |
| **nanors**（含 `deps/obl`） | 随 `voidlink-c` `efed38d0` | `MIT` | 内嵌于 `voidlink-c` 子模块源码（上游 `sleepybishop/nanors`） | 传递（经 `voidlink-c`） | 经 `rswrapper.c` 编译进 `libmoonlight-common.a` | **是** | `Source-built` | `Pinned` + `Verified`（源码随 `voidlink-c` 锁定提交检出） |
| **SIMDe** (`simde-no-tests`) | `595b743dcebc05756244a66dcd78e9d64c07b3b7` | `MIT` | 嵌套 Git Submodule（`simd-everywhere/simde-no-tests`） | 传递（经 `nanors`） | Header-only，随 `rswrapper.c` 编译进 `libmoonlight-common.a` | **是** | `Source-built` | `Pinned` + `Verified`（嵌套 gitlink 锁定 + CI 递归检查） |
| **X1Kit** | `6e842ae9d5a21916d7c9693c7385d1ac672bc4fa` | `MIT` | Git Submodule（`cgutman/X1Kit`） | 直接 | `X1Kit.swift` 直接加入 `VoidLink` Target Sources 编译 | **是** | `Source-built` | `Pinned` + `Verified`（Git gitlink 锁定 + CI Submodule 状态检查） |
| **Dear ImGui**（含本地 `ImGui/imgui_impl_metal.{h,mm}`） | `d99ab9f90355adb3197f81eef9060b44d1076ae0`（`1.92.1 WIP`） | `MIT` | Git Submodule（`ocornut/imgui`）+ 仓库内修改版 Metal 后端 | 直接 | 核心 `.cpp` 与本地 `imgui_impl_metal.mm` 直接编译进 `VoidLink` | **是** | `Source-built` | `Pinned` + `Verified`（Git gitlink 锁定 + 仓库内 Metal 后端源码） |
| **moonlight-audio-haptics** | `0.7.0`（`21aae5018e36397d45b3dffff4005c952592ec0b`） | `Apache-2.0` | Git Submodule（`TrueZhuangJia/moonlight-audio-haptics`） | 直接 | 仅编译 `src/core/authored_haptics_engine.cpp`（`-std=c++17`）进 `VoidLink` | **是** | `Source-built` | `Pinned` + `Verified`（Git gitlink 锁定 + `project.pbxproj` 编译列表核查） |
| **SVGKit** (`SVGKit`, `SVGKitSwift`) | `3.0.0`（`58152b9f7c85eab239160b36ffdfd364aa43d666`） | `MIT` | SwiftPM 源码包（`SVGKit/SVGKit`） | 直接 | CI 锁定 `Package.resolved` 由 SwiftPM 从源码编译并静态链接 | **是** | `Source-built` | `Pinned` + `Verified`（`Package.resolved` 锁定 + `-onlyUsePackageVersionsFromResolvedFile`） |
| **CocoaLumberjack** | `3.9.0`（`a9ed4b6f9bdedce7d77046f43adfb8ce1fd54114`） | `BSD-3-Clause` | SwiftPM 源码包（`CocoaLumberjack/CocoaLumberjack`） | 传递（经 `SVGKit`） | 随 `SVGKit` 由 SwiftPM 从源码编译并静态链接 | **是** | `Source-built` | `Pinned` + `Verified`（`Package.resolved` 锁定 + `-onlyUsePackageVersionsFromResolvedFile`） |
| **swift-collections** (`DequeModule` & `InternalCollectionsUtilities`) | 上游导入提交 `65577202`（原始上游 Tag/Commit 未记录） | `Apache-2.0 WITH Swift-exception` | 仓库内联源码（`VoidLink/ThirdParty/SwiftCollections`，源自 `apple/swift-collections`） | 直接（内联源码） | 经 Xcode 同步目录 `PBXFileSystemSynchronizedRootGroup` 编译进 `VoidLink` | **是** | `Source-built`（仓库内完整源码编译） | **`Unverified`**（原始上游 `apple/swift-collections` Tag/Commit 未记录；完整源码与许可头在库内） |
| **SWRevealViewController** | `2.3.0`（True砖家自 2024-07-13 修改版） | `MIT` | 仓库内联源码（`VoidLink/ViewControllers/SWRevealViewController.{h,m}`） | 直接（内联源码） | 直接编译进 `VoidLink` | **是** | `Source-built` | `Verified`（仓库源码及文件头版本与 MIT 声明核查） |
| **swift-log** | `1.8.0`（`bc386b95f2a16ccd0150a8235e7c69eab2b866ca`） | `Apache-2.0` | SwiftPM 锁定项（`apple/swift-log`） | 传递清单项（经 `CocoaLumberjack`） | 仅存在于 `Package.resolved`，未被 `VoidLink` 或 `SVGKit` 导入或链接 | **否** | `Not linked` | `Pinned` + `Not linked`（`project.pbxproj` 与源码检索核查） |
| **libfvad** / **AOSP HapticGenerator** | `libfvad` `532ab666` / AOSP | `BSD-3-Clause` + `PATENTS` / `Apache-2.0` | `third_party/moonlight-audio-haptics` 子模块内 | 子模块未使用文件 | 未加入 Xcode `Sources` 编译列表 | **否** | `Not linked` | `Verified` + `Not linked`（`project.pbxproj` 与 `authored_haptics_engine.cpp` include 核查） |
| **Roboto / Roboto Condensed 字体** | `1.100141`（2012/2013） | `Apache-2.0` | 仓库残留资源（`VoidLink/Font/Roboto/*.ttf`） | 仓库未使用文件 | 未加入 `project.pbxproj` 资源阶段或 `Info.plist` `UIAppFonts` | **否** | `Not linked` | `Verified` + `Not linked`（`project.pbxproj` 与 `Limelight-Info.plist` 核查） |
| **GLFW** | 随 ImGui `d99ab9f9` | `Zlib` | `third_party/imgui/examples/libs/glfw` | 子模块示例文件 | 仅示例目录，未编译链接（工程中仅残留未使用的 Windows 搜索路径） | **否** | `Not linked` | `Verified` + `Not linked`（`project.pbxproj` 核查） |
| **`BuildScripts/build-libopus.sh`** | 脚本内置 `1.3.1` | `Apache-2.0` | 仓库历史构建脚本 | 历史脚本 | CI 未调用，不进入 IPA | **否** | `Legacy` / `Not linked` | `Verified` + `Legacy`（脚本与 `.github/workflows/build.yml` 核查） |
| **OpenSSL-Package** (`krzyzanowskim/OpenSSL-Package`) | 原 `3.3.2000`（已移除） | 原 `Apache-2.0` | 原预编译 SwiftPM `.binaryTarget` | 已移除 | 已于提交 `18c66291` 从工程与 `Package.resolved` 移除，改为官方源码静态链接 | **否** | `Removed` | `Removed`（`project.pbxproj`、`Package.resolved` 与 `18c66291` 核查） |
| **EasyTier** (`Integrations/EasyTier/`) | —（已移除） | — | 原预编译 Rust 静态库与集成代码 | 已移除 | 已于提交 `c011f2db` 彻底删除，CI 强制校验无残留 | **否** | `Removed` | `Removed` + `Verified`（仓库检查与 CI 拦截规则） |

> **Apple 系统框架与运行库**：`VoidLink` 链接的系统框架与标准库（如 `UIKit`、`Foundation`、`CoreData`、`CoreGraphics`、`CoreMotion`、`StoreKit`、`ExternalAccessory`、`Metal`、`VideoToolbox`、`AVFoundation`、`libxml2.tbd`、`libswift*` 等）属于 iOS 系统组件（GPLv3 第 1 条 System Libraries 例外），不随 IPA 重新分发。

---

## 二、CI 源码构建的原生依赖

当前 GitHub Actions 工作流 [`.github/workflows/build.yml`](../.github/workflows/build.yml)（支持 GitHub Public `macos-latest` / `getmac` / `self-hosted` (`["self-hosted", "macOS"]`)，未指定时回退 `macos-26`，均强制校验 Xcode `>= 26`）已通过 [`BuildScripts/build-ios-deps.sh`](../BuildScripts/build-ios-deps.sh) 将 **iOS `arm64` Release** 所需的全部 4 项原生 C/C++ 依赖改为从官方源码包构建，**最低部署目标为 `MIN_IOS_VERSION=14.0`，输出架构为单一 `arm64`（`iphoneos`）**：

| 依赖 | 固定版本 | 官方源码下载地址 | 源码归档 SHA256 | 静态库产物 | SPDX 许可证 |
| --- | --- | --- | --- | --- | --- |
| **FFmpeg** | `6.1.2` | `https://ffmpeg.org/releases/ffmpeg-6.1.2.tar.xz` | `3b624649725ecdc565c903ca6643d41f33bd49239922e45c9b1442c63dca4e38` | `libavcodec.a`、`libavformat.a`、`libavutil.a` | `LGPL-2.1-or-later` |
| **SDL2** | `2.32.10` | `https://github.com/libsdl-org/SDL/releases/download/release-2.32.10/SDL2-2.32.10.tar.gz` | `5f5993c530f084535c65a6879e9b26ad441169b3e25d789d83287040a9ca5165` | `libSDL2.a` | `Zlib` |
| **Opus** | `1.4` | `https://downloads.xiph.org/releases/opus/opus-1.4.tar.gz` | `c9b32b4253be5ae63d1ff16eea06b94b5f0f2951b7a02aceef58e3a3ce49c51f` | `libopus.a` | `BSD-3-Clause` |
| **OpenSSL** | `3.3.2` | `https://github.com/openssl/openssl/releases/download/openssl-3.3.2/openssl-3.3.2.tar.gz` | `2e8a40b01979afe8be0bbfb3de5dc1c6709fedb46d6c89c10da114ab5fc3d281` | `libssl.a`、`libcrypto.a` | `Apache-2.0` |

### 1. FFmpeg `6.1.2`

- **用途**：供 [`VoidLink/Stream/VideoDecoderRenderer.m`](../VoidLink/Stream/VideoDecoderRenderer.m) 进行 AV1 码流解析（Coded Bitstream / CBS）及生成 `av1C`（AV1 Codec Configuration Box）封装数据。
- **实际编译参数**（`BuildScripts/build-ios-deps.sh` 第 231–256 行）：
  ```text
  ./configure
    --prefix="${FFMPEG_PREFIX}"
    --target-os=darwin
    --arch=arm64
    --enable-cross-compile
    --cc="${CLANG_BIN}" --cxx="${CLANGXX_BIN}" --ar="${AR_BIN}" --ranlib="${RANLIB_BIN}" --strip="${STRIP_BIN}"
    --sysroot="${IOS_SDK}"
    --extra-cflags="-mios-version-min=14.0 -arch arm64 --target=arm64-apple-ios"
    --extra-ldflags="-mios-version-min=14.0 -arch arm64"
    --enable-static --disable-shared
    --disable-all --disable-autodetect --disable-programs --disable-doc --disable-x86asm
    --enable-avcodec --enable-avformat --enable-muxer=flv --enable-decoder=av1
  ```
- **功能范围与必要处理**：最小化裁剪构建，仅启用 `libavcodec`、`libavformat`（含依赖的 `libavutil`）、`flv` 复用器与 `av1` 解码器；**未对 FFmpeg 源码施加补丁**，但编译安装后显式将私有头文件 `libavcodec/av1.h`、`libavcodec/cbs.h`、`libavcodec/cbs_av1.h` 复制到 `include/libavcodec/`，以满足 `VideoDecoderRenderer.m` 编译需求。
- **架构、许可与符号验证**：
  - `lipo -archs` 校验 `libavcodec.a`、`libavformat.a`、`libavutil.a` 均为单一 `arm64`。
  - `strings libavutil.a` 校验包含 `LGPL version 2.1 or later`，且拒绝出现 `--enable-gpl` 或 `--enable-nonfree`。
  - `nm -gU` 校验 `libavformat.a` 导出 `ff_isom_write_av1c`、`libavcodec.a` 导出 `ff_cbs_init`。
- **Xcode 实际链接路径**：`VoidLink` Target 的 `PBXFrameworksBuildPhase` 引用 `libavcodec.a`、`libavformat.a`、`libavutil.a`，并通过 `LIBRARY_SEARCH_PATHS[sdk=iphoneos*]`（`$(PROJECT_DIR)/libs/FFmpeg/lib/iOS`）与 `HEADER_SEARCH_PATHS`（`$(PROJECT_DIR)/libs/FFmpeg/include`）定位。

### 2. SDL2 `2.32.10`

- **用途**：供 [`VoidLink/Stream/Connection.m`](../VoidLink/Stream/Connection.m) 进行串流音频设备初始化、PCM 队列输出与清理（`SDL_InitSubSystem(SDL_INIT_AUDIO)`、`SDL_OpenAudioDevice`、`SDL_QueueAudio` 等）。
- **实际编译参数**（`BuildScripts/build-ios-deps.sh` 第 297–311 行）：
  ```text
  cmake -S "${SDL2_SRC}" -B "${SDL2_BUILD}"
    -DCMAKE_SYSTEM_NAME=iOS
    -DCMAKE_OSX_SYSROOT=iphoneos
    -DCMAKE_OSX_ARCHITECTURES=arm64
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5
    -DCMAKE_INSTALL_PREFIX="${SDL2_PREFIX}"
    -DSDL_STATIC=ON -DSDL_SHARED=OFF -DSDL_TEST=OFF -DSDL_DISABLE_INSTALL_DOCS=ON
  ```
- **功能范围与必要处理**：官方正式版本 `2.32.10` 静态库（已原生包含历史 7.1 声道修复，**无本地源码补丁**），禁用共享库、测试与文档安装；头文件由 `${SDL2_PREFIX}/include/SDL2/` 展平安装至 `libs/SDL2/include/`。
- **架构与符号验证**：`lipo -archs` 校验 `libSDL2.a` 为 `arm64`；`nm -gU` 校验导出 `_SDL_OpenAudioDevice`。
- **Xcode 实际链接路径**：`VoidLink` Target 的 `PBXFrameworksBuildPhase` 引用 `libSDL2.a`，配合 `LIBRARY_SEARCH_PATHS[sdk=iphoneos*]`（`$(PROJECT_DIR)/libs/SDL2/lib/iOS`）与 `HEADER_SEARCH_PATHS`（`$(PROJECT_DIR)/libs/SDL2/include`）。

### 3. Opus `1.4`

- **用途**：供 [`VoidLink/Stream/Connection.m`](../VoidLink/Stream/Connection.m) 进行多声道串流音频解码（`opus_multistream_decode_float`）及 [`VoidLink/Input/MicHandler.swift`](../VoidLink/Input/MicHandler.swift) 进行麦克风语音编解码（`opus_encoder_create` / `opus_decoder_create`）。
- **实际编译参数**（`BuildScripts/build-ios-deps.sh` 第 329–344 行）：
  ```text
  cmake -S "${OPUS_SRC}" -B "${OPUS_BUILD}"
    -DCMAKE_SYSTEM_NAME=iOS
    -DCMAKE_OSX_SYSROOT=iphoneos
    -DCMAKE_OSX_ARCHITECTURES=arm64
    -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0
    -DCMAKE_BUILD_TYPE=Release
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON
    -DCMAKE_POLICY_VERSION_MINIMUM=3.5
    -DCMAKE_INSTALL_PREFIX="${OPUS_PREFIX}"
    -DBUILD_SHARED_LIBS=OFF -DOPUS_BUILD_SHARED_LIBRARY=OFF
    -DOPUS_BUILD_PROGRAMS=OFF -DOPUS_BUILD_TESTING=OFF -DOPUS_FLOAT_APPROX=OFF
  ```
- **功能范围与必要处理**：官方 `1.4` 静态库，显式关闭浮点近似（`-DOPUS_FLOAT_APPROX=OFF`）、可执行程序与测试，**无本地源码补丁**。
- **架构与符号验证**：`lipo -archs` 校验 `libopus.a` 为 `arm64`；`nm -gU` 校验导出 `_opus_decoder_create`。
- **Xcode 实际链接路径**：`VoidLink` Target 通过 `OTHER_LDFLAGS[sdk=iphoneos*]` 直接链接 `$(PROJECT_DIR)/libs/opus/lib/iOS/libopus.a`（安装阶段同时覆盖 `libs/opus/lib/libopus.a` 保持一致），头文件搜索路径为 `$(PROJECT_DIR)/libs/opus/include/opus`。

### 4. OpenSSL `3.3.2`

- **用途**：供 [`VoidLink/Crypto/CryptoManager.m`](../VoidLink/Crypto/CryptoManager.m)、[`VoidLink/Crypto/mkcert.c`](../VoidLink/Crypto/mkcert.c) 以及子模块 [`moonlight-common/moonlight-common-c/src/PlatformCrypto.c`](../moonlight-common/moonlight-common-c/src/PlatformCrypto.c) 提供证书生成、配对加密与 TLS/加解密能力。
- **已彻底切换为源码静态链接**：自提交 `18c66291` 起，**OpenSSL 已不再使用原有的第三方预编译 SwiftPM `krzyzanowskim/OpenSSL-Package`，也不再向 `Payload/VoidLink.app/Frameworks/` 嵌入动态 `OpenSSL.framework`**，而是由 `build-ios-deps.sh` 从 OpenSSL 官方源码包编译为静态库 `libssl.a` 与 `libcrypto.a` 并静态链接进入 `VoidLink` 主可执行文件。
- **实际编译参数**（`BuildScripts/build-ios-deps.sh` 第 363–373 行）：
  ```text
  ./Configure ios64-xcrun \
    no-shared no-dso no-engine no-tests no-apps \
    -mios-version-min=14.0 \
    --prefix="${OPENSSL_PREFIX}" \
    --openssldir="${OPENSSL_PREFIX}/ssl"
  make -j"${JOBS}" build_libs
  make install_dev
  ```
- **功能范围与必要处理**：仅构建静态库与开发头文件（`build_libs` + `install_dev`），禁用共享库、DSO、Engine、测试与命令行工具；**无本地源码补丁**。安装阶段在 `libs/OpenSSL/include/` 创建符号链接 `OpenSSL -> openssl`，用于兼容 `VoidLink/Crypto/mkcert.c` 中混用的 `#include <OpenSSL/...>` 与 `#include <openssl/...>` 头文件大小写（在区分大小写的文件系统上必需）。
- **架构与符号验证**：`lipo -archs` 校验 `libssl.a` 与 `libcrypto.a` 均为 `arm64`；`nm -gU` 校验 `libcrypto.a` 导出 `_PKCS12_create`。
- **Xcode 实际链接路径**：
  - `VoidLink` Target：`OTHER_LDFLAGS[sdk=iphoneos*]` 显式链接 `$(PROJECT_DIR)/libs/OpenSSL/lib/iOS/libssl.a` 与 `$(PROJECT_DIR)/libs/OpenSSL/lib/iOS/libcrypto.a`；`HEADER_SEARCH_PATHS` 包含 `$(PROJECT_DIR)/libs/OpenSSL/include`。
  - `moonlight-common` 子工程：`HEADER_SEARCH_PATHS` 包含 `../libs/OpenSSL/include`（并继承 `../libs/**`）。
  - `libs/OpenSSL/` 目录已在 `.gitignore` 中排除，不提交至 Git 仓库，仅由 `build-ios-deps.sh` 生成并安装。

### 5. CI 缓存机制、`discard_cache`、覆盖安装与 Manifest 溯源流程

`.github/workflows/build.yml` 对上述 4 项原生依赖的执行与溯源流程如下：

1. **缓存键计算**：
   - 计算 `BuildScripts/build-ios-deps.sh` 的 SHA256 前 16 位十六进制字符作为 `script_hash`。
   - 组合缓存键：`ios-arm64-deps-v1-sdk-${IOS_SDK_VERSION}-${script_hash}`。
   - 缓存目录为 `build/deps-ios-arm64/`（同时包含全部 7 个静态库、对应头文件及 `manifest.txt`）。
   - 任何源码版本、URL、SHA256、编译参数或 iOS SDK 版本变更都会自动切换新缓存键。
2. **三种执行路径（严格区分缓存命中与源码重编）**：
   - **缓存命中**（`discard_cache=false` 且 `actions/cache/restore@v4` 命中）：跳过本次 `build-ios-deps.sh` 源码编译，直接复用该缓存键此前由官方源码编译并保存的 `build/deps-ios-arm64/`，记录模式为 `restored from CI cache (previously built from official source)`。
   - **缓存未命中**（`discard_cache=false` 且未命中）：执行 `bash BuildScripts/build-ios-deps.sh` 下载、校验官方源码包 SHA256 并从源码编译，完成后调用 `actions/cache/save@v4` 写入缓存，记录模式为 `rebuilt from official source (cache miss)`。
   - **强制重编**（手动输入 `discard_cache=true`）：跳过 `actions/cache/restore@v4` 与 `actions/cache/save@v4`，无条件执行 `bash BuildScripts/build-ios-deps.sh` 全量从官方源码重编，记录模式为 `rebuilt from official source (discard_cache=true)`。
3. **覆盖仓库历史预编译库与安装一致性校验**：
   - 无论走哪条路径，CI 均在 `xcodebuild archive` 之前执行 `bash BuildScripts/build-ios-deps.sh --install-only`。
   - `install_into_repo` 先确认 `build/deps-ios-arm64/manifest.txt` 存在，随后删除并整体覆盖：
     - `libs/FFmpeg/include` 与 `libs/FFmpeg/lib/iOS/*.a`
     - `libs/SDL2/include` 与 `libs/SDL2/lib/iOS/libSDL2.a`
     - `libs/opus/include`、`libs/opus/lib/iOS/libopus.a` 与 `libs/opus/lib/libopus.a`
     - `libs/OpenSSL/`（生成 `include/openssl`、`include/OpenSSL -> openssl` 软链及 `lib/iOS/lib{ssl,crypto}.a`）
   - 复制完成后，脚本逐一对全部 7 个 `.a` 静态库（`FFmpeg/lib/iOS/lib{avcodec,avformat,avutil}.a`、`SDL2/lib/iOS/libSDL2.a`、`opus/lib/iOS/libopus.a`、`OpenSSL/lib/iOS/lib{ssl,crypto}.a`）比对 `build/deps-ios-arm64/` 与 `libs/` 两端的 `shasum -a 256`，任一不一致即立即终止构建。
4. **构建 Manifest 与溯源信息**：
   - `build-ios-deps.sh` 生成 `build/deps-ios-arm64/manifest.txt`，内容包含：构建工具链（Xcode 版本 / iOS SDK 版本 / `min iOS 14.0` / `arm64`）、4 项官方源码 URL 与 Tarball SHA256，以及 7 个编译产出的 `.a` 静态库 SHA256。
   - CI 将 `manifest.txt` 完整写入 GitHub Release Notes，并通过 `VOIDLINK_DEPS_MANIFEST` 与 `VOIDLINK_DEPS_SOURCE_MODE` 传给 Xcode 构建阶段的 `generate-app-metadata.py` 以生成应用内元数据。
   - 注：本次核查所在 Windows 开发环境未运行 `build-ios-deps.sh`，本地工作区不存在 `build/deps-ios-arm64/manifest.txt`，上述机制系基于脚本与 CI 工作流源码交叉核查确认。

---

## 三、Git Submodule 依赖

仓库通过 [`.gitmodules`](../.gitmodules) 与嵌套子模块锁定以下源码依赖（以下 Commit 均经 `git ls-tree` 与各子模块 `git rev-parse HEAD` 实测一致）；CI 通过 `actions/checkout@v4`（`submodules: recursive`）递归检出，并校验 `git submodule status --recursive` 不得出现未初始化（`-`）、偏离锁定提交（`+`）或冲突（`U`）。

### 1. Moonlight Common（`voidlink-c`）— `Source-built` / `Pinned` + `Verified`

- **子模块路径**：`moonlight-common/moonlight-common-c`
- **仓库地址**：`https://github.com/TrueZhuangJia/voidlink-c.git`（基于 `https://github.com/moonlight-stream/moonlight-common-c`）
- **锁定 Commit**：`efed38d070d0a271e56190b3525173b56ef3d102`
- **许可证**：`GPL-3.0-or-later`（见 `moonlight-common/moonlight-common-c/LICENSE.txt`）
- **构建与链接**：由子工程 [`moonlight-common/moonlight-common.xcodeproj`](../moonlight-common/moonlight-common.xcodeproj/project.pbxproj) 编译为静态库 `libmoonlight-common.a`，随 `VoidLink` Scheme 自动构建并静态链接进 `VoidLink`（`VoidLink TV` Target 亦链接 `libmoonlight-common.a`；子工程内另含独立 `moonlight-common-tv` Target）。

### 2. ENet — `Source-built` / `Pinned` + `Verified`

- **子模块路径**：`moonlight-common/moonlight-common-c/enet`（嵌套 Submodule）
- **仓库地址**：`https://github.com/cgutman/enet.git`（上游：`https://github.com/lsalzman/enet`）
- **锁定 Commit**：`115a10baa1d7f291ff5b870765610fd3b4a6e43c`
- **许可证**：`MIT`（`moonlight-common/moonlight-common-c/enet/LICENSE`，Copyright (c) 2002-2020 Lee Salzman）
- **构建与链接**：`moonlight-common.xcodeproj` 直接编译 `callbacks.c`、`compress.c`、`host.c`、`list.c`、`packet.c`、`peer.c`、`protocol.c`、`unix.c`、`win32.c` 进入 `libmoonlight-common.a`。

### 3. nanors（含 `deps/obl`）— `Source-built` / `Pinned` + `Verified`

- **位置**：内嵌于 `moonlight-common/moonlight-common-c/nanors/`（上游：`https://github.com/sleepybishop/nanors`）
- **版本 / Commit**：随 `voidlink-c` 锁定提交 `efed38d070d0a271e56190b3525173b56ef3d102`
- **许可证**：`MIT`（`moonlight-common/moonlight-common-c/nanors/LICENSE`，Copyright (c) 2021 Joseph Calderon；`deps/obl` 文件未单独携带版权头，整体适用 `nanors/LICENSE`）
- **构建与链接**：经 `moonlight-common-c/src/rswrapper.c` 包含并编译进 `libmoonlight-common.a`。

### 4. SIMDe（`simde-no-tests`）— `Source-built` / `Pinned` + `Verified`

- **子模块路径**：`moonlight-common/moonlight-common-c/nanors/deps/simde`（嵌套 Submodule）
- **仓库地址**：`https://github.com/simd-everywhere/simde-no-tests.git`（主仓库：`https://github.com/simd-everywhere/simde`）
- **锁定 Commit**：`595b743dcebc05756244a66dcd78e9d64c07b3b7`
- **许可证**：`MIT`（`moonlight-common/moonlight-common-c/nanors/deps/simde/COPYING`，Copyright (c) 2017 Evan Nemerson）
- **构建与链接**：纯头文件库，在 `moonlight-common.xcodeproj` 编译 `rswrapper.c` / `nanors` 时内联展开进 `libmoonlight-common.a`。

### 5. X1Kit — `Source-built` / `Pinned` + `Verified`

- **子模块路径**：`X1Kit`
- **仓库地址**：`https://github.com/cgutman/X1Kit.git`（上游：`https://github.com/adrian-carpenter/X1Kit`）
- **锁定 Commit**：`6e842ae9d5a21916d7c9693c7385d1ac672bc4fa`
- **许可证**：`MIT`（`X1Kit/LICENSE.md`，Copyright (c) 2019 Adrian Carpenter）
- **构建与链接**：`X1Kit/Sources/X1Kit/X1Kit.swift` 直接加入 `VoidLink` 与 `VoidLink TV` 的 `Sources` 编译阶段。

### 6. Dear ImGui（含仓库内修改版 Metal 后端）— `Source-built` / `Pinned` + `Verified`

- **子模块路径**：`third_party/imgui` + 仓库本地后端 [`ImGui/imgui_impl_metal.h`](../ImGui/imgui_impl_metal.h) / `ImGui/imgui_impl_metal.mm`
- **仓库地址**：`https://github.com/ocornut/imgui.git`
- **锁定 Commit**：`d99ab9f90355adb3197f81eef9060b44d1076ae0`（`third_party/imgui/imgui.h` 显示 `IMGUI_VERSION "1.92.1 WIP"` / `19201`）
- **许可证**：`MIT`（`third_party/imgui/LICENSE.txt`，Copyright (c) 2014-2025 Omar Cornut）
- **构建与链接**：`VoidLink` 与 `VoidLink TV` 直接编译 `imgui.cpp`、`imgui_draw.cpp`、`imgui_tables.cpp`、`imgui_widgets.cpp`、`imgui_demo.cpp` 以及本地 `ImGui/imgui_impl_metal.mm`；`third_party/imgui/examples/libs/glfw` 属于示例目录，**未编译链接**（`Not linked`，注：`VoidLink` Target 的基础 `LIBRARY_SEARCH_PATHS` 中仍残留两条未使用的 Windows GLFW 路径，待后续清理）。

### 7. moonlight-audio-haptics — `Source-built` / `Pinned` + `Verified`

- **子模块路径**：`third_party/moonlight-audio-haptics`
- **仓库地址**：`https://github.com/TrueZhuangJia/moonlight-audio-haptics.git`
- **锁定 Commit**：`21aae5018e36397d45b3dffff4005c952592ec0b`（`VERSION.txt` 为 `0.7.0`）
- **许可证**：`Apache-2.0`（实际参与编译的 `src/core/authored_haptics_engine.cpp` 文件头标明 `SPDX-License-Identifier: Apache-2.0`，详见 `third_party/moonlight-audio-haptics/LICENSE`）
- **构建与链接**：`VoidLink` 与 `VoidLink TV` 仅编译 `src/core/authored_haptics_engine.cpp`（文件级 `COMPILER_FLAGS = "-std=c++17"`），并引用 `third_party/moonlight-audio-haptics/include`。
- **子模块内未编译组件（`Not linked`）**：子模块树内的 `third_party/libfvad`（`BSD-3-Clause` + WebRTC `PATENTS`）及 `src/dsp/aosp_haptic_envelope.*`（AOSP `Apache-2.0`）未加入 Xcode 编译列表，且未被 `authored_haptics_engine.cpp` `#include`，不进入 IPA。

---

## 四、SwiftPM 及内联源码依赖

### 1. 实际参与构建的 SwiftPM 源码依赖

[`VoidLink.xcodeproj/project.pbxproj`](../VoidLink.xcodeproj/project.pbxproj) 仅声明了一个远程 SwiftPM 仓库引用：`https://github.com/SVGKit/SVGKit.git`（`upToNextMajorVersion: 3.0.0`）。CI 构建期间强制使用 `-onlyUsePackageVersionsFromResolvedFile`，严格按 [`Package.resolved`](../VoidLink.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved) 解析并从源码编译：

- **SVGKit（`SVGKit`、`SVGKitSwift`）** — `Source-built` / `Pinned` + `Verified`
  - 来源：`https://github.com/SVGKit/SVGKit.git`
  - 锁定版本：`3.0.0`（Revision `58152b9f7c85eab239160b36ffdfd364aa43d666`）
  - 许可证：`MIT`
  - 链接方式：`VoidLink` 与 `VoidLink TV` 均在 `Frameworks` 阶段链接 `SVGKit` 与 `SVGKitSwift` 产品（静态链接进入主二进制）。
- **CocoaLumberjack** — `Source-built` / `Pinned` + `Verified`
  - 来源：`https://github.com/CocoaLumberjack/CocoaLumberjack.git`
  - 锁定版本：`3.9.0`（Revision `a9ed4b6f9bdedce7d77046f43adfb8ce1fd54114`）
  - 许可证：`BSD-3-Clause`
  - 链接方式：`SVGKit 3.0.0` 的传递源码依赖，随 `SVGKit` 编译并静态链接。

> **已移除的 SwiftPM 依赖**：`krzyzanowskim/OpenSSL-Package` 已于 `2026-12-14` 提交 `18c66291` 从 `VoidLink.xcodeproj`、`moonlight-common.xcodeproj` 及 `Package.resolved` 中完全移除，不再是有效 SPM 依赖（历史记录见 [`docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md`](audits/HISTORICAL_PREBUILT_DEPENDENCIES.md)）。

### 2. 实际参与构建的仓库内联源码依赖

- **swift-collections（`DequeModule` & `InternalCollectionsUtilities` 子集）** — `Source-built` / **`Unverified`**（上游确切版本未记录）
  - 仓库路径：`VoidLink/ThirdParty/SwiftCollections/`
  - 上游来源：`https://github.com/apple/swift-collections`
  - 版本状态：由上游提交 `65577202`（`2026-09-28`）直接拷入仓库，提交信息未记录对应的上游 `apple/swift-collections` Tag 或 Commit；文件头版权为 `Copyright (c) 2021 - 2024 Apple Inc. and the Swift project authors`。
  - 许可证：`Apache-2.0 WITH Swift-exception`（见 [`licenses/Apache-2.0.txt`](../licenses/Apache-2.0.txt) 与 [`licenses/Swift-Runtime-Library-Exception.txt`](../licenses/Swift-Runtime-Library-Exception.txt)）。
  - 构建方式：通过 Xcode `PBXFileSystemSynchronizedRootGroup` 自动纳入 `VoidLink` 与 `VoidLink TV` 编译。因完整源码已直接位于本仓库内，不影响源码可获取性，但其确切上游版本仍标记为 **`Unverified`**。
- **SWRevealViewController** — `Source-built` / `Verified`
  - 仓库路径：`VoidLink/ViewControllers/SWRevealViewController.{h,m}`
  - 上游来源：`https://github.com/John-Lluch/SWRevealViewController`
  - 版本状态：源码注释标明 `Version 2.3.0`，自 `2024-07-13` 起包含 True砖家本地修改。
  - 许可证：`MIT`（内嵌于文件头，Copyright (c) 2013 Joan Lluch）。
  - 构建方式：直接编译进 `VoidLink` 与 `VoidLink TV`。

### 3. 仅存在于 `Package.resolved` 或仓库中、未参与构建的依赖（`Not linked`）

以下组件存在于依赖锁文件或代码树中，但经核查 `project.pbxproj`、`Info.plist` 与源码导入关系，**均未编译或打包进入当前 iOS `arm64` IPA**：

- **`apple/swift-log`**（`1.8.0`，Revision `bc386b95f2a16ccd0150a8235e7c69eab2b866ca`，`Apache-2.0`）：因 `CocoaLumberjack 3.9.0` 的 `Package.swift` 为可选产品 `CocoaLumberjackSwiftLogBackend` 声明依赖而出现在 `Package.resolved` 中；`VoidLink` 与 `SVGKit` 均未 `import Logging` 或链接该后端产品。
- **Roboto / Roboto Condensed 字体**（`VoidLink/Font/Roboto/*.ttf`，`1.100141`，`Apache-2.0`）：未加入 `project.pbxproj` 资源拷贝阶段，也未在 `VoidLink/Limelight-Info.plist` 的 `UIAppFonts` 中注册。
- **`libfvad` / AOSP HapticGenerator**（位于 `third_party/moonlight-audio-haptics`）：未纳入编译列表。
- **GLFW**（位于 `third_party/imgui/examples/libs/glfw`）：仅示例目录，未编译链接。
- **`BuildScripts/build-libopus.sh`**（`Apache-2.0`）：针对 Opus `1.3.1` / `AppleTV` 的历史脚本，CI 不执行，也不进入 IPA。

### 4. 已彻底移除的第三方依赖（`Removed`）

- **EasyTier（原 `Integrations/EasyTier/`）**：已于 `2026-12-14` 提交 `c011f2db` 彻底移除（含预编译 Rust 静态库、`VoidLinkEasyTier.xcframework`、`embed-core-payload.sh`、Swift/ObjC 集成代码、专属相机权限及 68 条本地化词条）。`.github/workflows/build.yml` 在打包阶段强制检查 `VoidLink.app` 文件树、`otool -L` 动态库列表与最终 `.ipa` 列表，若发现任何 `easytier` 残留即构建失败。详情见 [`docs/UPSTREAM_SYNC.md`](UPSTREAM_SYNC.md)。

---

## 五、各目标平台构建覆盖情况

**严禁将已验证平台的覆盖范围推广至未验证平台。** `BuildScripts/build-ios-deps.sh` 现已支持 **`iphoneos` / `arm64`** 与 **`iphonesimulator` / `arm64`**（独立目录、独立头文件与独立 CI 缓存），而 tvOS 相关平台仍未覆盖：

| 目标平台 / 构建场景 | 当前构建状态 | FFmpeg / SDL2 / Opus 来源 | OpenSSL 来源 | 实际情况与限制说明 |
| --- | --- | --- | --- | --- |
| **iOS / iPadOS `arm64` CI Release**（`VoidLink`，`iphoneos`，`.github/workflows/build.yml`） | **已支持（CI 验证）** | `Source-built`（`build-ios-deps.sh --platform iphoneos`，独立缓存 `ios-arm64-deps-v1-*`） | `Source-built` 静态库（`libs/OpenSSL/lib/iOS/lib{ssl,crypto}.a`） | CI 完整执行 `--install-only` 覆盖 `libs/*/lib/iOS` 并验证 Mach-O `IOS` 平台、SHA256、符号与元数据，历史预编译库不进入 IPA。 |
| **iOS Simulator `arm64`**（`VoidLink` & `VoidLinkTests`，`iphonesimulator`，`.github/workflows/test.yml`） | **源码构建与 CI 已接入（待 macOS/CI 首次实跑验证）** | `Source-built`（`build-ios-deps.sh --platform iphonesimulator`，独立缓存 `ios-sim-arm64-deps-v1-*`，安装至 `include-iOS-Sim` 与 `lib/iOS-Sim`） | `Source-built` 静态库（`libs/OpenSSL/lib/iOS-Sim/lib{ssl,crypto}.a`） | 通过 `HEADER_SEARCH_PATHS[sdk=iphonesimulator*]` 与 `OTHER_LDFLAGS[sdk=iphonesimulator*]` 与真机产物严格隔离，并经 `vtool`/`otool` 校验 Mach-O `IOSSIMULATOR` 平台；不依赖仓库历史预编译库。 |
| **tvOS**（`VoidLink TV`，`appletvos`） | **当前无法直接完成构建（暂缓）** | 仓库内为 **`Legacy` 历史预编译库**（`libs/*/lib/tvOS/*.a`） | **缺失**（`OTHER_LDFLAGS[sdk=appletvos*]` 要求 `libs/OpenSSL/lib/tvOS/lib{ssl,crypto}.a`，仓库与脚本均未提供） | 无 CI 流水线覆盖，`build-ios-deps.sh` 暂不支持 `appletvos`。 |
| **tvOS Simulator**（`VoidLink TV`，`appletvsimulator`） | **当前无法直接完成构建（暂缓）** | 仓库内为 **`Legacy` 历史预编译库**（`libs/*/lib/tvOS-Sim/*.a`） | **缺失**（`OTHER_LDFLAGS[sdk=appletvsimulator*]` 要求 `libs/OpenSSL/lib/tvOS-Sim/lib{ssl,crypto}.a`，仓库与脚本均未提供） | 同 tvOS，当前无法完成链接构建。 |
| **本地直接 Xcode 构建**（新克隆仓库，未跑前置脚本） | **无法直接构建；需先执行前置脚本** | 新克隆时 `libs/*/lib/{iOS,iOS-Sim}/` 为 **`Legacy` 历史预编译库**；运行对应平台脚本后切换为 `Source-built` | 新克隆时 **`libs/OpenSSL/` 不存在**，必须先运行对应平台脚本生成 | 在 macOS 上按需执行 `bash BuildScripts/build-ios-deps.sh --platform iphoneos --install-to-repo` 和/或 `--platform iphonesimulator --install-to-repo`（两者目录互不覆盖）。 |

> 另注：工程中另有轻量化辅助 Target `VoidLinkPreview`（无第三方依赖链接）与 `VoidLink Top Shelf`（tvOS 扩展，无第三方原生库链接）；根目录下遗留的 [`appveyor.yml`](../appveyor.yml) 引用旧工程名 `Moonlight.xcodeproj`，属于历史遗留文件，当前不可用。

---

## 六、仓库中的历史二进制

目前 Git 仓库 `libs/` 目录下仍保留 **22 个继承自上游的历史预编译 `.a` 静态库**（以及历史头文件和过时说明 `libs/Build.txt`、`libs/Build-OpenSSL.txt`、历史脚本 `BuildScripts/build-libopus.sh`）。

**保留原因**：暂时保留以降低与上游仓库历史文件的差异成本，并作为 Simulator / tvOS 源码构建覆盖完成前的历史留存参照，待跨平台源码构建与清理方案落地后统一移除。

下表严格区分“存在于 Git 仓库”、“被 Xcode 工程引用”、“被当前 iOS `arm64` CI 覆盖”与“实际进入当前 CI 发行产物”四个状态：

| 仓库中的历史 `.a` 文件组 | 存在于 Git 仓库 | 被 Xcode 工程引用 | 被当前 iOS `arm64` CI 覆盖 | 进入当前 iOS `arm64` CI IPA |
| --- | --- | --- | --- | --- |
| `libs/FFmpeg/lib/iOS/lib{avcodec,avformat,avutil}.a`（3 个） | 是（`Legacy`） | 是（`VoidLink` `iphoneos`） | **是**（`build-ios-deps.sh --install-only` 覆盖） | **否**（进入 IPA 的是 `6.1.2` 源码产物） |
| `libs/SDL2/lib/iOS/libSDL2.a`（1 个） | 是（`Legacy`） | 是（`VoidLink` `iphoneos`） | **是**（`build-ios-deps.sh --install-only` 覆盖） | **否**（进入 IPA 的是 `2.32.10` 源码产物） |
| `libs/opus/lib/iOS/libopus.a` 与 `libs/opus/lib/libopus.a`（2 个） | 是（`Legacy`） | 是（`iOS/libopus.a` 经 `OTHER_LDFLAGS[sdk=iphoneos*]`；`libs/opus/lib` 在基础搜索路径） | **是**（`build-ios-deps.sh --install-only` 同步覆盖两处） | **否**（进入 IPA 的是 `1.4` 源码产物） |
| `libs/{FFmpeg,SDL2,opus}/lib/iOS-Sim/*.a`（5 个） | 是（`Legacy`） | 是（`VoidLink` `iphonesimulator`） | **否** | **否**（CI 仅构建 `iphoneos arm64`） |
| `libs/opus/lib/libopus-sim.a`（1 个） | 是（`Legacy`） | 仅 `PBXFileReference`（未出现在 `OTHER_LDFLAGS`） | **否** | **否** |
| `libs/{FFmpeg,SDL2,opus}/lib/tvOS/*.a`（5 个） | 是（`Legacy`） | 是（`VoidLink TV` `appletvos`） | **否** | **否** |
| `libs/{FFmpeg,SDL2,opus}/lib/tvOS-Sim/*.a`（5 个） | 是（`Legacy`） | 是（`VoidLink TV` `appletvsimulator`） | **否** | **否** |

> 全部 22 个历史 `.a` 文件的具体大小、SHA256、历史版本（如 FFmpeg `N-112686-g3f890fbfd9`、SDL2 本机快照 `2.31.0`、Opus AppVeyor `1.4`）、内嵌编译参数以及已移除 `OpenSSL-Package` 的完整历史审计记录，请查阅归档文档 [**`docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md`**](audits/HISTORICAL_PREBUILT_DEPENDENCIES.md)；原 `libs/Build.txt` 与 `libs/Build-OpenSSL.txt` 历史构建说明归档见 [**`docs/audits/HISTORICAL_BUILD_NOTES.md`**](audits/HISTORICAL_BUILD_NOTES.md)。

---

## 七、依赖溯源及验证机制

### 1. 当前已实现的验证环节（iOS `arm64` CI Release）

1. **固定源码版本及 SHA256 校验**：`BuildScripts/build-ios-deps.sh` 的 `download_and_verify` 固定官方 URL 与预期 SHA256，下载后校验不匹配即终止；若工作目录已存在损坏缓存文件则自动清理重下。
2. **Submodule Commit 锁定与校验**：`.gitmodules` + Git gitlink 固定 40 位 Commit；CI 通过 `actions/checkout@v4`（`submodules: recursive`）检出，并校验 `git submodule status --recursive` 不含 `[-+U]` 异常状态，随后将完整子模块状态写入 Release Notes。
3. **SwiftPM 版本锁定**：CI 在 `xcodebuild -resolvePackageDependencies` 与 `xcodebuild archive` 两阶段均传入 `-onlyUsePackageVersionsFromResolvedFile`，禁止漂移出 `Package.resolved`，并打印解析清单至 Release Notes。
4. **CI 缓存分桶与强制重编**：`actions/cache` 按 `IOS_SDK_VERSION` 与 `build-ios-deps.sh` SHA256 前 16 位分桶缓存 `build/deps-ios-arm64/`；设置 `discard_cache=true` 可完全绕过缓存强制重新编译。
5. **构建 Manifest**：`build-ios-deps.sh` 输出 `build/deps-ios-arm64/manifest.txt`，记录工具链、源码归档 SHA256 与 7 个静态库产物 SHA256。
6. **静态库架构、许可与符号检查**：
   - `lipo -archs` 强制校验 7 个静态库均为 `arm64`；
   - `strings` 强制校验 FFmpeg 为 `LGPL version 2.1 or later` 且无 `--enable-gpl` / `--enable-nonfree`；
   - `nm -gU` 校验关键符号存在（`ff_isom_write_av1c`、`ff_cbs_init`、`_SDL_OpenAudioDevice`、`_opus_decoder_create`、`_PKCS12_create`）；
   - `--install-only` 安装阶段对全部 7 个 `.a` 做源目录与 `libs/` 目标目录之间的 SHA256 一致性校验。
7. **最终 App Bundle 与 IPA 检查**：
   - 运行 `python3 -m unittest discover -s BuildScripts/tests -p 'test_*.py' -v` 验证元数据生成脚本逻辑；
   - 调用 `generate-app-metadata.py --verify-bundle` 校验 `BuildMetadata/*`、`LICENSE.txt`、`THIRD-PARTY-NOTICES.txt`、`licenses/*` 完整存在、JSON Schema 合法、`releaseVersion` 一致、无本机路径/凭证泄露且无上游公司名/ICP 备案字符串；
   - 校验 `Info.plist` 的 `CFBundleShortVersionString`、`CFBundleVersion` 与输入版本一致，主二进制 `lipo -archs` 为 `arm64`；
   - 扫描 `VoidLink.app`、`otool -L` 动态库列表及最终 `.ipa` 的 `unzip -l` 列表，确认无任何 `easytier` 残留、无代码签名/描述文件（并保留对任何嵌入式动态库/框架的签名剥离兜底逻辑）；
   - 生成并自检 `VoidLink-<version>-unsigned.ipa.sha256`。

### 2. 当前验证机制的局限性

- **尚未实现逐字节可复现构建（Bit-for-bit Reproducible Build）**：源码包 SHA256 校验与安装复制 SHA256 一致性校验，仅能证明“输入源码包与预期一致”及“缓存目录复制到 `libs/` 未损坏”，**不等同于**跨时间、跨 Runner 或跨 Xcode 小版本产出逐字节完全一致的静态库或 IPA（编译器版本差异、绝对路径、时间戳、归档元数据等均会影响最终二进制哈希）。
- **缓存命中路径不重复编译**：当 `discard_cache=false` 且缓存命中时，CI 直接信任同一缓存键此前源码编译产物及 `manifest.txt`，仅执行 `--install-only` 的复制与哈希一致性检查；若需最高置信度独立验证，应触发 `discard_cache=true`。
- **最终链接产物缺乏符号/目标文件级溯源绑定**：CI 目前未生成并比对链接器 Map 文件来证明最终 `VoidLink` Mach-O 仅从预期的 7 个 `.a` 链接，也未通过 `otool -L` 强制断言不存在任何非系统动态库（当前 `otool -L` 仅做日志输出与 `easytier` 关键字拦截）。
- **内联源码上游版本未自动校验**：`VoidLink/ThirdParty/SwiftCollections/` 无上游版本锁定，CI 无法自动核对其与 `apple/swift-collections` 特定提交的一致性。
- **平台校验范围受限**：上述自动化校验仅覆盖 iOS `arm64` Release，未覆盖 iOS Simulator、tvOS 与 tvOS Simulator。

---

## 八、应用内依赖信息

Xcode 工程中 `VoidLink` 与 `VoidLink TV` Target 均配置了 `Generate App Metadata & Licenses` Run Script Build Phase，在本地 Xcode 构建与 CI 归档期间调用 [`BuildScripts/generate-app-metadata.py`](../BuildScripts/generate-app-metadata.py)，将以下只读资源直接生成或复制到 App Bundle 内（不污染 Git 工作区），由 [`VoidLink/About/AppMetadataLoader.swift`](../VoidLink/About/AppMetadataLoader.swift) 加载展示于应用内 About 页面：

- `BuildMetadata/AppMetadata.json`（项目与 Fork 归属元数据）
- `BuildMetadata/BuildInfo.json`（版本、Git、工具链、CI、Submodule、SwiftPM 与原生依赖构建摘要）
- `BuildMetadata/Contributors.json`（必需归属与贡献者列表）
- `BuildMetadata/Dependencies.json`（第三方依赖清单，区分 `direct`、`transitive`、`vendored`、`notBuilt`）
- `BuildMetadata/CHANGELOG.md`（完整更新日志副本）
- Bundle 根目录许可证资源：`LICENSE.txt`、`THIRD-PARTY-NOTICES.txt`、`licenses/Apache-2.0.txt`、`licenses/LGPL-2.1.txt`、`licenses/Swift-Runtime-Library-Exception.txt`

按信息来源与可验证程度严格划分如下：

### 1. 脚本能够自动获取的信息

- **Git 与构建环境信息**：当前 `HEAD` Commit SHA、分支名、Tag、浅克隆标记；Xcode 版本与 Build 号、SDK 版本（优先取 CI 注入的 `VOIDLINK_XCODE_*` / `VOIDLINK_SDK_VERSION`、`GITHUB_*`、`VOIDLINK_RELEASE_VERSION` 等变量，本地构建时回退至 `xcodebuild -version`、`xcrun` 与 Xcode 环境变量）。
- **Submodule 提交列表**：执行 `git submodule status --recursive` 提取路径与 40 位 Commit（不可用时回退至 `git ls-tree HEAD` 与 `.gitmodules`）。
- **SwiftPM 锁定清单**：自动解析 `Package.resolved` 中的包标识、版本、Revision 与仓库 URL；尝试解析 `project.pbxproj` 中对应 Target 的 `packageProductDependencies`（注：`VoidLink` Target 将 `SVGKit`/`SVGKitSwift` 放在 `PBXFrameworksBuildPhase` 而未在 `PBXNativeTarget` 直接声明 `packageProductDependencies`，当解析结果为空时脚本回退将 `SVGKit` 视为已链接、`swift-log` 视为未链接）。
- **原生依赖源码配置与 Manifest 摘要**：解析 `BuildScripts/build-ios-deps.sh` 的版本/URL/SHA256 变量，并在存在 `VOIDLINK_DEPS_MANIFEST`（默认 `build/deps-ios-arm64/manifest.txt`）时优先读取其中的工具链、源码条目与静态库 SHA256，以及 CI 传入的 `VOIDLINK_DEPS_SOURCE_MODE`。
- **贡献者统计**：在存在完整 Git 历史时按 `forkBaseCommit` 统计 Fork 与上游提交作者并过滤 Bot；在 CI 浅克隆（`fetch-depth: 1`）环境下自动标记 `historyComplete: false` 并附注说明。
- **Bundle 合规体检**（`--verify-bundle`）：自动检查必需元数据与许可证文件非空、JSON Schema 合法、`releaseVersion` 匹配、无本机路径（`/Users/...`、`C:\Users\...`）或 Token/私钥泄露、无上游公司与 ICP 字符串。

### 2. 来自人工维护或脚本内静态定义的信息

- [`BuildScripts/app-metadata-static.json`](../BuildScripts/app-metadata-static.json)：项目名称、Fork 声明、`forkBaseCommit`、三级仓库 URL、必需版权归属与静态上游贡献者名单。
- `generate-app-metadata.py` 内的静态依赖描述：每个依赖的 SPDX 许可证标识、用途说明、构建方式文案、`category` 分类，以及内联源码与未编译仓库项（`swift-collections`、`SWRevealViewController`、`libfvad` / AOSP、`Roboto` 字体、`GLFW`）的元数据条目。
- 随包复制的文本文件：`LICENSE.txt`、`THIRD-PARTY-NOTICES.txt`、`licenses/*`、`CHANGELOG.md`。
- [`VoidLink/About/AppMetadataLoader.swift`](../VoidLink/About/AppMetadataLoader.swift) 中的内置回退常量（仅当构建环境缺少 `python3` 或 Bundle 缺失 `BuildMetadata/` 时启用）。

### 3. 当前脚本尚无法自动验证的信息

- **`manifest.txt` 与实际链接静态库的绑定**：`generate-app-metadata.py` 仅以 `manifest.txt` 文件是否存在来决定是否将 `FFmpeg`、`SDL2`、`Opus`、`OpenSSL` 标记为 `verified`，**不会**重新计算 `libs/` 下 `.a` 文件的哈希与 `manifest.txt` 比对，也**不会**校验 `manifest.txt` 记录的目标平台（`ios-arm64`）是否与当前构建 Target/SDK（例如本地构建 `VoidLink TV` 或 `iphonesimulator` 时若工作区恰巧残留 `build/deps-ios-arm64/manifest.txt`）一致。
- **`swift-collections` 上游版本**：无法自动验证 `VoidLink/ThirdParty/SwiftCollections/` 对应的 `apple/swift-collections` 确切版本，脚本固定标记为 `unverified`。
- **许可证内容一致性与最终二进制符号**：无法自动核对人工维护的 SPDX 字段或 `THIRD-PARTY-NOTICES.txt` 是否覆盖第三方升级后的最新版权头，也无法在最终 `VoidLink` 可执行文件层面验证实际链接符号。

---

## 九、许可证及 Corresponding Source

VoidLink 整体遵循 **GNU General Public License v3.0（`GPL-3.0`）**（见 [`LICENSE.txt`](../LICENSE.txt)）。当前进入 iOS `arm64` CI IPA 的全部第三方组件许可证（`GPL-3.0-or-later`、`LGPL-2.1-or-later` 且无 GPL/nonfree 标志、`Apache-2.0`、`Apache-2.0 WITH Swift-exception`、`MIT`、`BSD-3-Clause`、`Zlib`）均与 `GPL-3.0` 兼容。

需要严格区分以下五个合规维度，**不得将“全部依赖均可从源码构建”直接等同于“已满足全部 GPLv3 分发义务”**：

| 合规维度 | 当前状态（iOS `arm64` CI Release） | 具体事实说明 |
| --- | --- | --- |
| **第三方依赖源码可获取** | **已具备（依赖外部上游 URL）** | 主仓库代码 + 递归 Submodule（`git clone --recursive`）+ SwiftPM 锁定提交 + 4 项原生依赖官方发布 Tarball URL + 仓库内联源码（含 `SwiftCollections` 与 `SWRevealViewController`）均可获取。 |
| **固定版本及构建参数可追溯** | **基本满足（1 项内联上游版本除外）** | 4 项原生依赖固定版本号、URL、SHA256 与完整编译参数；Submodule 与 SwiftPM 锁定精确 Commit；Release Notes 记录提交、子模块、SPM、manifest 与构建模式。唯一未固定上游版本的是仓库内联的 `swift-collections`（但完整源码已在仓库内）。 |
| **构建脚本已提供** | **已满足（仅限 iOS `arm64`）** | 仓库提供 `BuildScripts/build-ios-deps.sh`、`.github/workflows/build.yml`、`BuildScripts/generate-app-metadata.py` 及 Xcode 工程配置。 |
| **许可证及版权声明已打包** | **已满足** | `LICENSE.txt`、`THIRD-PARTY-NOTICES.txt`、`licenses/LGPL-2.1.txt`、`licenses/Apache-2.0.txt`、`licenses/Swift-Runtime-Library-Exception.txt` 已随 `VoidLink.app` 打包进 IPA 并经 CI 强制校验，支持应用内离线查看。 |
| **完整 Corresponding Source 归档** | **尚未实现（Open）** | **当前 GitHub Release 仅上传 `.ipa` 与 `.ipa.sha256`，尚未随 Release 打包上传单份自包含的对应源码归档**（如 `VoidLink-<version>-corresponding-source.tar.gz`）。GitHub 自动生成的 *Source code (zip/tar.gz)* **不包含** Git Submodule、SwiftPM `SourcePackages/checkouts/` 及 `build-ios-deps.sh` 下载的 4 个外部源码 Tarball；若未来外部上游链接失效或历史提交被删除，仅靠文档链接将难以长期满足 GPLv3 第 6(d) 条在同一分发位置提供完整 Corresponding Source 的要求。 |

---

## 十、剩余问题及维护计划

### 已完成项（Completed）

- **`Completed`** — **iOS `arm64` CI Release 原生依赖官方源码构建整改**（提交 `18c66291`）：FFmpeg `6.1.2`、SDL2 `2.32.10`、Opus `1.4`、OpenSSL `3.3.2` 全部接入 `BuildScripts/build-ios-deps.sh` 与 `.github/workflows/build.yml`，支持 SHA256 校验、静态链接、CI 缓存复用、`discard_cache=true` 强制重编、覆盖安装一致性校验与 manifest 溯源；彻底移除预编译 SPM `OpenSSL-Package` 与动态 `OpenSSL.framework`。
- **`Completed`** — **内置 EasyTier 移除与 CI 防回退拦截**（提交 `c011f2db`）：删除 `Integrations/EasyTier/` 及全部引用，并在 CI 产物阶段强制校验无残留。
- **`Completed`** — **应用内离线依赖元数据与许可证资源打包**（提交 `656048fb`、`aa7f839c`）：接入 `generate-app-metadata.py`、Xcode Build Phase 与 CI `--verify-bundle` 校验。
- **`Completed`** — **历史预编译二进制审计归档与当前文档结构重组**（本次更新）：将整改前历史二进制审计迁移至 [`docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md`](audits/HISTORICAL_PREBUILT_DEPENDENCIES.md)，消除历史状态与当前实现间的文档冲突。

### 尚未完成事项（Open / Planned）

以下事项当前**尚未实施**，保留在后续维护计划中：

| 事项 | 状态 | 说明与目标 |
| --- | --- | --- |
| **iOS Simulator 依赖源码构建覆盖** | `Open` | 扩展原生依赖构建脚本支持 `iphonesimulator`（含 `OpenSSL` 静态库及 `FFmpeg`/`SDL2`/`Opus` 对应架构产物），解除 Simulator 链接缺失阻塞并消除头文件与旧库失配风险。 |
| **tvOS 及 tvOS Simulator 依赖源码构建覆盖** | `Open` | 扩展原生依赖构建脚本支持 `appletvos` 与 `appletvsimulator`，补齐 `libs/OpenSSL/lib/{tvOS,tvOS-Sim}/`，验证 `VoidLink TV` 编译与链接。 |
| **本地构建与 CI 构建依赖来源一致性** | `Open` | 完善本地构建前置引导或独立输出路径机制，避免新克隆直接构建缺少 `libs/OpenSSL/`、误链接仓库历史 `.a`，或运行 `--install-to-repo` 污染已跟踪的 `libs/` 工作区文件。 |
| **历史预编译二进制清理** | `Open` | 待 Simulator / tvOS 源码构建就绪并评估与上游同步冲突后，清理 `libs/{FFmpeg,SDL2,opus}` 中 22 个遗留 `.a` 文件及过时说明/脚本（`libs/Build.txt`、`libs/Build-OpenSSL.txt`、`BuildScripts/build-libopus.sh`）。 |
| **完整 Corresponding Source 归档** | `Open` | 在 Release CI 中构建并随 GitHub Release 上传单份自包含对应源码包（主仓库精确 Commit + 递归 Submodule + SwiftPM `SourcePackages/checkouts/` + 4 项原生库官方源码 Tarball 与构建脚本），完整履约 GPLv3 第 6(d) 条。 |
| **Swift Collections 确切上游版本溯源** | `Open` | 核对并记录 `VoidLink/ThirdParty/SwiftCollections/` 对应的 `apple/swift-collections` 确切 Tag/Commit，或评估改由 SwiftPM 锁定官方发布版本。 |
| **第三方依赖裁剪及替换评估** | `Open` | 评估清理未使用资源与残留配置（如 `VoidLink/Font/Roboto/*.ttf`、`VoidLink.xcodeproj` 中残留的 GLFW Windows `LIBRARY_SEARCH_PATHS`）及评估 `SVGKit` → `CocoaLumberjack` / `swift-log` 依赖链的轻量化替代可行性。 |
| **更严格的最终链接产物溯源验证** | `Open` | 增强 CI 与 `generate-app-metadata.py` 校验：例如校验 `otool -L` 仅含系统动态库、核对被链接 `.a` 哈希与 `manifest.txt` 及当前构建目标/SDK 匹配，并评估链接器 Map 或确定性构建参数。 |
