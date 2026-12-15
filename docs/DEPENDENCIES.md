# Third-Party Dependencies & Prebuilt Binary Provenance Audit

本文档基于当前仓库 `dev` 分支的 Xcode 工程配置（`VoidLink.xcodeproj/project.pbxproj`、`moonlight-common/moonlight-common.xcodeproj/project.pbxproj`）、`Package.resolved`、`.gitmodules`、头文件、构建脚本、Git 历史以及预编译静态库中的实际元数据，审查所有直接依赖、传递依赖、内嵌源码与预编译二进制。

> **构建溯源状态更新（重要）**
>
> 自 `BuildScripts/build-ios-deps.sh` 接入 `.github/workflows/build.yml` 起，**CI 打包的最终 iOS `arm64` IPA 已全部改为从官方 SHA256 校验源码包构建**以下 4 项原生依赖（通过 `actions/cache` 缓存，支持手动输入 `discard_cache=true` 丢弃缓存强制全量源码重编）：
> - **FFmpeg `6.1.2`**（`LGPL-2.1-or-later`，无 `--enable-gpl`/`--enable-nonfree`）
> - **SDL2 `2.32.10`**（`Zlib`，含 7.1 声道修复）
> - **Opus `1.4`**（`BSD-3-Clause`，无 `OPUS_FLOAT_APPROX`）
> - **OpenSSL `3.3.2`**（`Apache-2.0`，静态库 `libssl.a` + `libcrypto.a`，已彻底移除第三方预编译 SPM `OpenSSL-Package`）
>
> 仓库 `libs/{FFmpeg,SDL2,opus}` 目录中仍保留继承自上游的历史静态库（为减少与 `upstream/Integration` 合并冲突），但在 CI 构建期间会被 `BuildScripts/build-ios-deps.sh --install-only` 用源码构建产物完整覆盖并做 SHA256 一致性校验，**历史预编译二进制不再进入 CI 产出的 IPA**。下文同时保留对历史预编译二进制的审计记录以供溯源参考。
>
> **应用内离线元数据同步**：自 `2026-12-15` 起，Xcode 构建阶段与 CI 共同调用 `BuildScripts/generate-app-metadata.py`，从 `BuildScripts/build-ios-deps.sh`、`build/deps-ios-arm64/manifest.txt`、`.gitmodules`、`Package.resolved` 及 `VoidLink.xcodeproj/project.pbxproj` 自动生成 `BuildMetadata/Dependencies.json` 并随 `LICENSE.txt`、`THIRD-PARTY-NOTICES.txt`、`licenses/` 一同打包进 `VoidLink.app`，供应用内 About 页面离线查看（并准确区分直接依赖、传递依赖、源码内联依赖以及未参与当前目标构建的仓库文件）。

---

## 一、总览矩阵

| 依赖名称 | 引入方式 | 实际版本 / Commit | SPDX 许可 | 进入 iOS IPA | 链接/分发形式 | CI 源码构建 | 溯源状态 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| **FFmpeg** (`libavcodec`, `libavformat`, `libavutil`) | CI 官方源码构建 (`BuildScripts/build-ios-deps.sh`) | `6.1.2` (`ffmpeg-6.1.2.tar.xz`) | `LGPL-2.1-or-later` | 是 | 静态链接进 `VoidLink` | **是**（可缓存） | **`Verified`**（CI 源码构建） |
| **SDL2** (`libSDL2.a`) | CI 官方源码构建 (`BuildScripts/build-ios-deps.sh`) | `2.32.10` (`SDL2-2.32.10.tar.gz`) | `Zlib` | 是 | 静态链接进 `VoidLink` | **是**（可缓存） | **`Verified`**（CI 源码构建） |
| **Opus** (`libopus.a`) | CI 官方源码构建 (`BuildScripts/build-ios-deps.sh`) | `1.4` (`opus-1.4.tar.gz`) | `BSD-3-Clause` | 是 | 静态链接进 `VoidLink` | **是**（可缓存） | **`Verified`**（CI 源码构建） |
| **OpenSSL** (`libssl.a`, `libcrypto.a`) | CI 官方源码构建 (`BuildScripts/build-ios-deps.sh`) | `3.3.2` (`openssl-3.3.2.tar.gz`) | `Apache-2.0` | 是 | 静态链接进 `VoidLink`（已移除 SPM `OpenSSL-Package`） | **是**（可缓存） | **`Verified`**（CI 源码构建） |
| **Moonlight Common (`voidlink-c`)** | Git Submodule | `efed38d070d0a271e56190b3525173b56ef3d102` | `GPL-3.0-or-later` | 是 | 静态库 `libmoonlight-common.a` | 是 | `Verified` |
| **ENet** | 嵌套 Submodule (`moonlight-common-c/enet`) | `115a10baa1d7f291ff5b870765610fd3b4a6e43c` | `MIT` | 是 | 编译进 `libmoonlight-common.a` | 是 | `Verified` |
| **nanors**（含 `deps/obl`） | 内嵌于 `voidlink-c` 子模块源码 | 随 `voidlink-c` `efed38d0` | `MIT` | 是 | 经 `rswrapper.c` 编译进 `libmoonlight-common.a` | 是 | `Verified` |
| **SIMDe** (`simde-no-tests`) | 嵌套 Submodule (`nanors/deps/simde`) | `595b743dcebc05756244a66dcd78e9d64c07b3b7` | `MIT` | 是 | Header-only，编译进 `libmoonlight-common.a` | 是 | `Verified` |
| **X1Kit** | Git Submodule (`X1Kit`) | `6e842ae9d5a21916d7c9693c7385d1ac672bc4fa` | `MIT` | 是 | 源码直接编译进 `VoidLink` | 是 | `Verified` |
| **Dear ImGui**（含修改版 `imgui_impl_metal`） | Git Submodule (`third_party/imgui`) + 仓库源码 (`ImGui/`) | `d99ab9f90355adb3197f81eef9060b44d1076ae0` (`1.92.1 WIP`) | `MIT` | 是 | 源码直接编译进 `VoidLink` | 是 | `Verified` |
| **moonlight-audio-haptics** | Git Submodule (`third_party/moonlight-audio-haptics`) | `21aae5018e36397d45b3dffff4005c952592ec0b` (`0.7.0`) | `Apache-2.0`（仅编译 `authored_haptics_engine.cpp`） | 是 | 源码直接编译进 `VoidLink`（未编译 `libfvad`） | 是 | `Verified` |
| **SVGKit** (`SVGKit`, `SVGKitSwift`) | SPM 源码包 (`Package.resolved`) | `3.0.0` (`58152b9f7c85eab239160b36ffdfd364aa43d666`) | `MIT` | 是 | 源码编译并静态链接进 `VoidLink` | 是 | `Verified`（构建期由 SPM 拉取） |
| **CocoaLumberjack** | SPM 传递依赖（来自 `SVGKit`） | `3.9.0` (`a9ed4b6f9bdedce7d77046f43adfb8ce1fd54114`) | `BSD-3-Clause` | 是 | 源码编译并静态链接进 `VoidLink` | 是 | `Verified`（构建期由 SPM 拉取） |
| **swift-collections** (`DequeModule` & `InternalCollectionsUtilities`) | 仓库内联源码 (`VoidLink/ThirdParty/SwiftCollections`) | 上游导入提交 `65577202`（未记录上游 Tag/Commit） | `Apache-2.0 WITH Swift-exception` | 是 | 通过 Xcode 同步目录编译进 `VoidLink` | 是 | **`Unverified`**（上游确切 Commit 未记录，源码与许可头完整在库内） |
| **SWRevealViewController** | 仓库内联源码 (`VoidLink/ViewControllers/`) | `2.3.0`（True砖家修改版） | `MIT` | 是 | 源码直接编译进 `VoidLink` | 是 | `Verified` |
| **swift-log** | SPM 传递清单依赖（来自 `CocoaLumberjack`） | `1.8.0` (`bc386b95f2a16ccd0150a8235e7c69eab2b866ca`) | `Apache-2.0` | **否** | 仅解析在 `Package.resolved`，`VoidLink` 未链接 | 不适用 | `Verified`（未进入 IPA） |
| **libfvad** / **AOSP HapticGenerator** | 位于 `moonlight-audio-haptics` 子模块内 | `libfvad` `532ab666` / AOSP | `BSD-3-Clause` + `PATENTS` / `Apache-2.0` | **否** | 未加入 `VoidLink` 编译列表 | 不适用 | `Verified`（未进入 IPA） |
| **Roboto / Roboto Condensed 字体** | 仓库文件 (`VoidLink/Font/Roboto/*.ttf`) | `1.100141` (2012/2013) | `Apache-2.0` | **否** | 未加入 `project.pbxproj` 或 `Info.plist` | 不适用 | `Verified`（未进入 IPA） |
| **GLFW** (`third_party/imgui/examples/libs/glfw`) | 位于 `third_party/imgui` 示例目录 | 随 ImGui 子模块 | `Zlib` | **否** | 仅示例目录，未编译 | 不适用 | `Verified`（未进入 IPA） |
| **build-libopus.sh** | 仓库历史构建脚本 (`BuildScripts/`) | 脚本写 `1.3.1`（已过时） | `Apache-2.0` | **否** | 仅历史构建脚本，CI 未调用 | 不适用 | `Verified`（仅脚本） |
| **EasyTier** (`Integrations/EasyTier/`) | **已彻底移除**（提交 `c011f2db`） | — | — | **否** | 已删除，CI 强制拦截残留 | 不适用 | 已移除 |

---

## 二、预编译二进制来源追溯专项审查（高风险项）

以下 4 项预编译二进制直接进入最终 `VoidLink-<version>-unsigned.ipa`。核查中特别注意区分了仓库历史文档（`libs/Build.txt`、`libs/Build-OpenSSL.txt`、`BuildScripts/build-libopus.sh`）与二进制自身元数据之间的**不一致之处**。

### 1. FFmpeg (`libs/FFmpeg/lib/iOS/lib{avcodec,avformat,avutil}.a`) — **`Unverified`（部分溯源）**

- **项目名称**：FFmpeg
- **官方源码仓库**：`https://git.ffmpeg.org/ffmpeg.git`（GitHub 镜像：`https://github.com/FFmpeg/FFmpeg`）
- **实际版本 / Commit**：
  - 头文件 `libs/FFmpeg/include/libavutil/ffversion.h` 及三个 iOS 静态库内嵌字符串均一致显示：**`FFmpeg version N-112686-g3f890fbfd9`**（对应 FFmpeg 上游提交 `3f890fbfd9`）。
  - 库版本宏：`libavutil 58.31.100`、`libavcodec 60.32.102`、`libavformat 60.17.100`。
  - 仓库内 iOS `arm64` 静态库 SHA256：
    - `libs/FFmpeg/lib/iOS/libavcodec.a`（2,643,784 B）：`6e9c99a06a9d4bd64634f487a3265eca15d956d59804f28ec64e3899312d86e4`
    - `libs/FFmpeg/lib/iOS/libavformat.a`（1,887,504 B）：`7a881ad35ae365806a446f194267ac761f3a6e52c65e00edc9f840b6a6388051`
    - `libs/FFmpeg/lib/iOS/libavutil.a`（2,907,184 B）：`c6d210e33c59f0cffadcc3825504a6a2bc4855934fec6aee3591f2be3398065a`
- **SPDX 许可证与原文来源**：
  - **`LGPL-2.1-or-later`**。
  - 依据：直接从 `libs/FFmpeg/lib/iOS/lib{avutil,avcodec,avformat}.a` 提取出的内嵌配置与许可字符串均包含 `libavutil license: LGPL version 2.1 or later` / `libavcodec license: LGPL version 2.1 or later` / `libavformat license: LGPL version 2.1 or later`，且经检查**不包含** `--enable-gpl`、`--enable-nonfree` 或 `--enable-version3`；头文件（如 `avcodec.h`）声明 LGPL-2.1-or-later。完整许可原文见 [licenses/LGPL-2.1.txt](../licenses/LGPL-2.1.txt)。
- **引入方式**：预编译静态库（由上游提交 `ce25a66d` 于 2023-11-04 引入、`c51caba1` 于 2023-11-06 重新构建以启用 AV1 CBS）。
- **是否参与最终 IPA 构建 / 分发方式 / CI 源码构建**：参与构建；静态链接进入 `VoidLink` 可执行文件；**当前 CI 未从源码构建**。
- **可确认的构建脚本及编译参数**：
  - 来源文档 `libs/Build.txt` 指向 `https://github.com/cgutman/moonlight-mobile-deps`（现位于 `https://github.com/moonlight-stream/moonlight-mobile-deps`）上的 AppVeyor CI。
  - 从 `libs/FFmpeg/lib/iOS/lib{avutil,avcodec,avformat}.a` 直接提取的实际 `configure` 参数如下：
    ```text
    --prefix=/Users/appveyor/projects/moonlight-mobile-deps/FFmpeg/../build/FFmpeg_ios_arm64
    --extra-cflags='-mios-version-min=12.0 -arch arm64 --target=arm64-apple-ios -isysroot /Applications/Xcode-14.1.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS16.1.sdk'
    --extra-ldflags='-mios-version-min=12.0 -arch arm64'
    --arch=arm64 --enable-cross-compile --disable-all --disable-autodetect --disable-x86asm
    --enable-avcodec --enable-avformat --enable-muxer=flv --enable-decoder=av1
    ```
- **对应源码获取方式**：`git clone https://git.ffmpeg.org/ffmpeg.git && git checkout 3f890fbfd9`（构建脚本参考 `https://github.com/moonlight-stream/moonlight-mobile-deps`）。
- **版权声明与分发义务**：
  - 保留 FFmpeg 版权声明（Fabrice Bellard 及 FFmpeg 开发者）并提供 LGPL-2.1 原文。
  - **静态链接 LGPL 义务**：在纯 LGPL-2.1 分发下，静态链接通常要求提供目标文件以便用户重新链接；而 VoidLink 整体以 **GPL-3.0** 许可发布，可根据 LGPL-2.1 第 3 条将 `LGPL-2.1-or-later` 代码以 GPL-3.0 条款随整体分发，但无论采用哪种路径，都必须根据 GPLv3 第 6 条提供与最终静态库完全对应的源码与构建脚本。
- **尚未核实的问题（标记 `Unverified` 的原因）**：
  1. 本仓库未锁定 `moonlight-mobile-deps` 在 2023-11-06 AppVeyor 构建时的精确提交 SHA，无法仅凭本仓库证明该 AppVeyor 构建未对 `3f890fbfd9` 施加额外本地补丁（例如启用 AV1 CBS 头文件导出时的补丁）。
  2. 当前 CI 未从源码编译 FFmpeg，也未随 Release 分发 FFmpeg 对应源码归档。
  - **后续解决方案**：在 CI 或独立脚本中固定官方 FFmpeg 源码 Commit/Tarball 与明确补丁集（若有），从源码编译 `libavcodec.a` / `libavformat.a` / `libavutil.a`，并在 Release 中提供对应源码或固定源码归档。

---

### 2. SDL2 (`libs/SDL2/lib/iOS/libSDL2.a`) — **`Unverified`**

- **项目名称**：Simple DirectMedia Layer 2 (SDL2)
- **官方源码仓库**：`https://github.com/libsdl-org/SDL`
- **实际版本 / Commit**：
  - `libs/SDL2/include/SDL_version.h` 显示 **`2.31.0`**（`SDL_MAJOR_VERSION 2`、`SDL_MINOR_VERSION 31`、`SDL_PATCHLEVEL 0` — 这是 SDL2 在 2.30.x 与 2.32.0 之间的开发快照版本号，并非正式发行版 Tag）。
  - `libs/SDL2/include/SDL_revision.h` 中 `SDL_REVISION` 为空字符串 `""`，`SDL_REVISION_NUMBER` 为 `0`。
  - 仓库内 iOS `arm64` 静态库 SHA256：
    - `libs/SDL2/lib/iOS/libSDL2.a`（1,866,296 B）：`90c360f6c27fc36577a1a3bf15758484b3c9070bd299ac6dfef21ac71d583cc8`
  - **关键溯源矛盾**：`libs/Build.txt` 声称静态库来自 `cgutman/moonlight-mobile-deps` AppVeyor，但 Git 历史显示提交 `616c7673`（2025-07-07，作者 `Acaki`，引用 `libsdl-org/SDL#11709` 修复 7.1 声道播放）替换了 `libs/SDL2/`；且二进制 `libs/SDL2/lib/iOS/libSDL2.a` 中内嵌的调试/源路径为 `/Users/danielheyer/xcode/SDL/src/...`，证明其为开发者本机手动编译产物，**并非** `moonlight-mobile-deps` CI 产物。
- **SPDX 许可证与原文来源**：`Zlib`（来源：`libs/SDL2/include/SDL_version.h` 等头文件，Copyright (C) 1997-2024 Sam Lantinga `<slouken@libsdl.org>`）。
- **引入方式**：预编译静态库（`libs/SDL2/lib/iOS/libSDL2.a`）。
- **是否参与最终 IPA 构建 / 分发方式 / CI 源码构建**：参与构建；静态链接进入 `VoidLink`；**当前 CI 未从源码构建**。
- **对应源码获取方式**：**无法确认准确 Commit**（仅知源于 `https://github.com/libsdl-org/SDL` 的 `SDL2` 开发分支 2.31.0 期间，且包含 `SDL#11709` 相关变更）。
- **构建脚本及编译参数**：**未知（未记录）**。
- **版权声明与分发义务**：
  - Zlib 许可要求不得歪曲软件来源、修改版本须明确标注、源码分发须保留许可声明。
  - **关键 GPLv3 义务**：尽管 SDL2 本身是宽松的 Zlib 许可，但因为 `libSDL2.a` 被静态链接进了 GPLv3 的 `VoidLink` 可执行文件，根据 **GPLv3 第 1 条与第 6 条**，它属于整个 GPLv3 作品的 **Corresponding Source** 的一部分；无法定位其精确源码 Commit 会直接阻塞 GPLv3 合规公开发布。
- **尚未核实的问题（标记 `Unverified` 的原因）**：
  1. 无法确定 `libSDL2.a` 对应的确切 SDL2 Git Commit SHA、是否存在本地未提交补丁，以及实际编译选项。
  - **后续解决方案**：在后续构建改造中，使用固定官方发行 Tag（如 `release-2.32.x`）的 SDL2 源码在 CI 中直接从源码构建 `libSDL2.a`（并确认 7.1 声道修复已包含在所选正式版本中）。

---

### 3. Opus (`libs/opus/lib/iOS/libopus.a`) — **`Unverified`（部分溯源）**

- **项目名称**：libopus (Opus Interactive Audio Codec)
- **官方源码仓库**：`https://gitlab.xiph.org/xiph/opus`（镜像：`https://github.com/xiph/opus`；官方发布页：`https://opus-codec.org/downloads/`）
- **实际版本 / Commit**：
  - 二进制 `libs/opus/lib/iOS/libopus.a` 内嵌版本字符串为 **`opus-1.4`** / **`libopus 1.4`**，内嵌路径 `/Users/appveyor/projects/moonlight-mobile-deps/opus-1.4`，编译器信息 `Apple clang version 14.0.0 (clang-1400.0.29.202)`。
  - Git 历史：提交 `3ebcc86f`（2023-11-04，Cameron Gutman，`Fix simulator builds and update to libopus v1.4`）。
  - 仓库内 iOS `arm64` 静态库 SHA256：
    - `libs/opus/lib/iOS/libopus.a`（2,086,256 B）：`a2fbb2ac4e2c11177c6a8ec696c5e3a097527811c58f49afde70edd60dacb213`
    - 注：`libs/opus/lib/libopus.a` 与 `libs/opus/lib/iOS/libopus.a` SHA256 完全一致；`project.pbxproj` 中 `OTHER_LDFLAGS[sdk=iphoneos*]` 显式链接 `$(PROJECT_DIR)/libs/opus/lib/iOS/libopus.a`。
  - **关键脚本不一致**：仓库中 `BuildScripts/build-libopus.sh` 记录的是过时的 `VERSION="1.3.1"` / `TARGET="AppleTV"`，**并非**用于构建当前 `opus-1.4` 静态库的脚本。
- **SPDX 许可证与原文来源**：`BSD-3-Clause`（来源：`libs/opus/include/opus/opus.h` 与 `opus_defines.h`，Copyright (c) 2010-2011 Xiph.Org Foundation, Skype Limited；注：Opus 1.4 源码中不同组件还包含 Jean-Marc Valin、CSIRO、Broadcom 等 BSD-3-Clause 版权声明）。
- **引入方式**：预编译静态库（`libs/opus/lib/iOS/libopus.a`）。
- **是否参与最终 IPA 构建 / 分发方式 / CI 源码构建**：参与构建；通过 `OTHER_LDFLAGS` 静态链接进入 `VoidLink`；**当前 CI 未从源码构建**。
- **对应源码获取方式**：官方发布归档 `https://downloads.xiph.org/releases/opus/opus-1.4.tar.gz` 或 `https://github.com/xiph/opus/releases/tag/v1.4`（构建脚本参考 `https://github.com/moonlight-stream/moonlight-mobile-deps`）。
- **构建脚本及编译参数**：已知由 `moonlight-mobile-deps` AppVeyor CI 使用 Apple Clang 14.0.0 构建，但本仓库未锁定 `moonlight-mobile-deps` 的确切提交与精确 `./configure` / CMake 参数（历史提交 `4f265cd0` 曾提及禁用 LTO 与浮点近似，但是否沿用至 `3ebcc86f` 的 1.4 构建未在仓库内验证）。
- **版权声明与分发义务**：
  - BSD-3-Clause 要求在二进制分发文档/声明中保留版权声明、许可条款与免责声明。
  - 同时因静态链接进 GPLv3 应用，须满足 GPLv3 第 6 条 Corresponding Source 要求。
- **尚未核实的问题（标记 `Unverified` 的原因）**：
  1. 未能独立核实 `moonlight-mobile-deps` 构建 `opus-1.4` 时的精确构建脚本提交、编译参数及是否施加额外补丁；
  2. 未从官方 `opus-1.4` 源码独立重编验证。
  - **后续解决方案**：在 CI 中从官方 `opus-1.4.tar.gz`（校验官方 SHA256）直接交叉编译 iOS `arm64` `libopus.a`，并废弃过时的 `BuildScripts/build-libopus.sh`。

---

### 4. OpenSSL / OpenSSL-Package (`OpenSSL.xcframework`) — **`Unverified`（预编译二进制）**

- **项目名称**：OpenSSL（通过 Swift Package `krzyzanowskim/OpenSSL-Package` 引入）
- **官方源码仓库**：
  - SPM 封装仓库：`https://github.com/krzyzanowskim/OpenSSL-Package.git`
  - OpenSSL 上游源码仓库：`https://github.com/openssl/openssl`
- **版本分层核实（严格区分三层版本）**：
  1. **SPM 包版本（已核实）**：`Package.resolved` 锁定 `OpenSSL-Package` Tag **`3.3.2000`**，Commit **`b9eb055fdf73e595cb4b9f665d13dc85975bf80a`**。
  2. **OpenSSL 实际源码版本（上游包元数据声明，待独立校验）**：`OpenSSL-Package 3.3.2000` 对应封装 **OpenSSL `3.3.2`**（尚未在本地下载解压 `OpenSSL.xcframework.zip` 检查其内嵌 `opensslv.h` 与二进制版本字符串）。
  3. **二进制发行版本（`Unverified`）**：SPM 在构建期从 `OpenSSL-Package` 的 `Package.swift` 中 `.binaryTarget` 指向的远程 `OpenSSL.xcframework.zip` 下载预编译框架；SwiftPM 对下载包进行的 SHA256 校验仅能证明下载的二进制压缩包与 `Package.swift` 清单一致，**不能替代 OpenSSL 对应源码及构建脚本的核实与提供**。
  - **历史文档过时说明**：`libs/Build-OpenSSL.txt` 描述的是历史版本中通过 `x2on/OpenSSL-for-iPhone` 构建并拷贝到 `moonlight-ios/libs` 的流程，当前 Xcode 工程已不再使用该方式。
- **SPDX 许可证与原文来源**：
  - `OpenSSL-Package` 封装仓库与 OpenSSL 3.x 本体均采用 **`Apache-2.0`**（自 OpenSSL 3.0.0 起由旧 OpenSSL/SSLeay 双许可切换为 Apache-2.0，与 **GPL-3.0** 兼容）。完整许可文本见 [licenses/Apache-2.0.txt](../licenses/Apache-2.0.txt)。
- **引入方式**：Swift Package Manager `.binaryTarget` 预编译动态 `XCFramework`。
- **是否参与最终 IPA 构建 / 分发方式 / CI 源码构建**：
  - 参与构建；作为动态库嵌入 `Payload/VoidLink.app/Frameworks/OpenSSL.framework`（已在 CI `otool -L` 中验证主二进制链接 `@rpath/OpenSSL.framework/OpenSSL`）；CI 暂存阶段会剥离其继承的上游签名，确保 IPA 整体未签名。
  - **当前 CI 未从源码构建 OpenSSL**。
- **对应源码获取方式**：
  - SPM 封装定义：`https://github.com/krzyzanowskim/OpenSSL-Package/tree/b9eb055fdf73e595cb4b9f665d13dc85975bf80a`
  - OpenSSL 3.3.2 上游源码：`https://github.com/openssl/openssl/releases/tag/openssl-3.3.2`
- **构建脚本及编译参数**：由第三方仓库 `krzyzanowskim/OpenSSL` / `OpenSSL-Package` 预先构建，当前仓库未直接包含或执行其构建脚本（`Unverified`）。
- **版权声明与分发义务**：
  - Apache-2.0 第 4 条要求分发时附带 Apache-2.0 许可全文、保留版权与 NOTICE 声明（OpenSSL 3.x 源码本身不含必须保留的 `NOTICE` 文件，但须保留版权声明与 Apache-2.0 全文）。
  - **GPLv3 对应源码义务**：`OpenSSL.framework` 是随应用打包分发的非系统动态库，不属于 GPLv3 第 1 条豁免的 OS System Library，因此依据 GPLv3 第 6 条，公开发布 IPA 时仍需能提供与之精确对应的 OpenSSL 源码及构建方式。
- **尚未核实的问题（标记 `Unverified` 的原因）**：
  1. 预编译 `OpenSSL.xcframework.zip` 由第三方提前编译，未独立校验其内部 `opensslv.h`、编译配置及是否包含非上游补丁；
  2. 未由本仓库 CI 从 OpenSSL 官方源码自行编译生成。
  - **后续解决方案**：改由本仓库 CI 从官方 `openssl-3.3.2.tar.gz`（或更高 3.3.x 补丁版，校验官方 SHA256）直接构建 `OpenSSL.xcframework`，并归档对应源码与构建脚本。

---

## 三、由 CI 从源码构建的第三方依赖

### 5. Moonlight Common (`moonlight-common-c` / `voidlink-c`) — `Verified`

- **项目名称**：VoidLink-C / moonlight-common-c
- **官方源码仓库**：`https://github.com/TrueZhuangJia/voidlink-c.git`（基于 `https://github.com/moonlight-stream/moonlight-common-c`）
- **实际版本 / Commit**：Submodule 锁定提交 `efed38d070d0a271e56190b3525173b56ef3d102`
- **SPDX 许可证及原文来源**：`GPL-3.0-or-later`（见 `moonlight-common/moonlight-common-c/LICENSE.txt`）
- **引入方式**：Git Submodule（`moonlight-common/moonlight-common-c`），经子工程 `moonlight-common/moonlight-common.xcodeproj` 构建
- **参与 IPA 构建 / 分发方式 / CI 源码构建**：是；编译为静态库 `libmoonlight-common.a` 并静态链接进入 `VoidLink`；**由当前 CI 从源码构建**
- **对应源码获取方式**：`git clone --recursive` 本仓库（严格检出 `efed38d0`）
- **构建脚本及编译参数**：Xcode 子工程 `moonlight-common/moonlight-common.xcodeproj`（随 `VoidLink` Scheme 自动构建）
- **版权声明与分发义务**：保留 Moonlight Game Streaming Project 及 VoidLink 贡献者版权与 GPLv3 许可，通过递归 Submodule 提供完整对应源码
- **尚未核实的问题**：无

### 6. ENet — `Verified`

- **项目名称**：ENet（Moonlight 定制分支）
- **官方源码仓库**：`https://github.com/cgutman/enet.git`（上游：`https://github.com/lsalzman/enet`）
- **实际版本 / Commit**：嵌套 Submodule（`moonlight-common/moonlight-common-c/enet`）锁定提交 `115a10baa1d7f291ff5b870765610fd3b4a6e43c`
- **SPDX 许可证及原文来源**：`MIT`（见 `moonlight-common/moonlight-common-c/enet/LICENSE`，Copyright (c) 2002-2020 Lee Salzman）
- **引入方式**：嵌套 Git Submodule
- **参与 IPA 构建 / 分发方式 / CI 源码构建**：是；编译进 `libmoonlight-common.a` 并静态链接进 `VoidLink`；**由当前 CI 从源码构建**
- **对应源码获取方式**：`git clone --recursive` 本仓库
- **构建脚本及编译参数**：由 `moonlight-common/moonlight-common.xcodeproj` 直接编译 `callbacks.c`、`compress.c`、`host.c`、`list.c`、`packet.c`、`peer.c`、`protocol.c`、`unix.c`、`win32.c`
- **版权声明与分发义务**：随分发保留 MIT 许可文本与版权声明（已收录于 `THIRD-PARTY-NOTICES.txt`）
- **尚未核实的问题**：无

### 7. nanors（含内嵌 `deps/obl`） — `Verified`

- **项目名称**：nanors（Reed-Solomon FEC 库，内含 `deps/obl` / `oblas_lite`）
- **官方源码仓库**：`https://github.com/sleepybishop/nanors`（作为源码目录内嵌于 `TrueZhuangJia/voidlink-c` 的 `nanors/`）
- **实际版本 / Commit**：随 `moonlight-common/moonlight-common-c` 提交 `efed38d070d0a271e56190b3525173b56ef3d102`
- **SPDX 许可证及原文来源**：`MIT`（见 `moonlight-common/moonlight-common-c/nanors/LICENSE`，Copyright (c) 2021 Joseph Calderon）
- **引入方式**：随 `voidlink-c` Submodule 内嵌源码
- **参与 IPA 构建 / 分发方式 / CI 源码构建**：是；经 `moonlight-common-c/src/rswrapper.c` 包含并编译进 `libmoonlight-common.a`；**由当前 CI 从源码构建**
- **对应源码获取方式**：`git clone --recursive` 本仓库
- **构建脚本及编译参数**：由 `moonlight-common/moonlight-common.xcodeproj` 编译 `rswrapper.c`
- **版权声明与分发义务**：随分发保留 MIT 许可文本与版权声明（已收录于 `THIRD-PARTY-NOTICES.txt`）
- **尚未核实的问题**：`nanors/deps/obl` 下文件未单独携带版权头，随 `nanors` 目录整体适用 `nanors/LICENSE`（MIT）

### 8. SIMDe (`simde-no-tests`) — `Verified`

- **项目名称**：SIMDe (SIMD Everywhere)
- **官方源码仓库**：`https://github.com/simd-everywhere/simde-no-tests.git`（主仓库：`https://github.com/simd-everywhere/simde`）
- **实际版本 / Commit**：嵌套 Submodule（`moonlight-common/moonlight-common-c/nanors/deps/simde`）锁定提交 `595b743dcebc05756244a66dcd78e9d64c07b3b7`
- **SPDX 许可证及原文来源**：`MIT`（见 `moonlight-common/moonlight-common-c/nanors/deps/simde/COPYING`，Copyright (c) 2017 Evan Nemerson `<evan@nemerson.com>`）
- **引入方式**：嵌套 Git Submodule（纯头文件库）
- **参与 IPA 构建 / 分发方式 / CI 源码构建**：是；编译 `rswrapper.c` / `nanors` 时内联展开进 `libmoonlight-common.a`；**由当前 CI 从源码构建**
- **对应源码获取方式**：`git clone --recursive` 本仓库
- **构建脚本及编译参数**：头文件由 `moonlight-common/moonlight-common.xcodeproj` 编译期间包含
- **版权声明与分发义务**：随分发保留 MIT 许可文本与版权声明（已收录于 `THIRD-PARTY-NOTICES.txt`）
- **尚未核实的问题**：无

### 9. X1Kit — `Verified`

- **项目名称**：X1Kit
- **官方源码仓库**：`https://github.com/cgutman/X1Kit.git`（上游：`https://github.com/adrian-carpenter/X1Kit`）
- **实际版本 / Commit**：Submodule 锁定提交 `6e842ae9d5a21916d7c9693c7385d1ac672bc4fa`
- **SPDX 许可证及原文来源**：`MIT`（见 `X1Kit/LICENSE.md`，Copyright (c) 2019 Adrian Carpenter）
- **引入方式**：Git Submodule（`X1Kit`），直接将 `X1Kit/Sources/X1Kit/X1Kit.swift` 加入 `VoidLink` Target Sources
- **参与 IPA 构建 / 分发方式 / CI 源码构建**：是；直接编译进 `VoidLink` 可执行文件；**由当前 CI 从源码构建**
- **对应源码获取方式**：`git clone --recursive` 本仓库
- **构建脚本及编译参数**：Xcode `VoidLink` Target 默认 Swift 编译配置
- **版权声明与分发义务**：随分发保留 MIT 许可文本与版权声明（已收录于 `THIRD-PARTY-NOTICES.txt`）
- **尚未核实的问题**：无

### 10. Dear ImGui（含仓库内 Metal 后端 `ImGui/imgui_impl_metal.{h,mm}`） — `Verified`

- **项目名称**：Dear ImGui
- **官方源码仓库**：`https://github.com/ocornut/imgui.git`
- **实际版本 / Commit**：Submodule `third_party/imgui` 锁定提交 `d99ab9f90355adb3197f81eef9060b44d1076ae0`（`imgui.h` 显示 `IMGUI_VERSION "1.92.1 WIP"` / `19201`）
- **SPDX 许可证及原文来源**：`MIT`（见 `third_party/imgui/LICENSE.txt`，Copyright (c) 2014-2025 Omar Cornut）
- **引入方式**：Git Submodule（编译 `imgui.cpp`、`imgui_draw.cpp`、`imgui_tables.cpp`、`imgui_widgets.cpp`、`imgui_demo.cpp`）+ 仓库内修改版 Metal 后端 `ImGui/imgui_impl_metal.{h,mm}`
- **参与 IPA 构建 / 分发方式 / CI 源码构建**：是；直接编译进 `VoidLink`；**由当前 CI 从源码构建**
- **对应源码获取方式**：`git clone --recursive` 本仓库
- **构建脚本及编译参数**：Xcode `VoidLink` Target 直接编译
- **版权声明与分发义务**：随分发保留 MIT 许可文本与版权声明（已收录于 `THIRD-PARTY-NOTICES.txt`）。注：`third_party/imgui/examples/libs/glfw` 仅存在于示例目录，未参与编译
- **尚未核实的问题**：无

### 11. moonlight-audio-haptics — `Verified`

- **项目名称**：Moonlight Audio Haptics SDK
- **官方源码仓库**：`https://github.com/TrueZhuangJia/moonlight-audio-haptics.git`
- **实际版本 / Commit**：Submodule `third_party/moonlight-audio-haptics` 锁定提交 `21aae5018e36397d45b3dffff4005c952592ec0b`（`VERSION.txt` 为 `0.7.0`）
- **SPDX 许可证及原文来源**：`Apache-2.0`（见 `third_party/moonlight-audio-haptics/LICENSE` 与 `src/core/authored_haptics_engine.cpp` 文件头 `SPDX-License-Identifier: Apache-2.0`）
- **引入方式**：Git Submodule，Xcode 仅编译 `src/core/authored_haptics_engine.cpp` 并引用 `include/`
- **参与 IPA 构建 / 分发方式 / CI 源码构建**：是；直接编译进 `VoidLink`（编译参数 `-std=c++17`）；**由当前 CI 从源码构建**
- **子模块内未编译组件说明**：该子模块目录内还包含 `third_party/libfvad`（`BSD-3-Clause` + WebRTC `PATENTS`）与 `src/dsp/aosp_haptic_envelope.*`（AOSP `Apache-2.0`），经检查 `VoidLink.xcodeproj/project.pbxproj` 与 `authored_haptics_engine.cpp` 的 `#include` 列表，这两部分**均未参与 VoidLink iOS IPA 编译或链接**
- **对应源码获取方式**：`git clone --recursive` 本仓库
- **构建脚本及编译参数**：Xcode `VoidLink` Target，文件级 `COMPILER_FLAGS = "-std=c++17"`，`HEADER_SEARCH_PATHS` 包含 `$(PROJECT_DIR)/third_party/moonlight-audio-haptics/include`
- **版权声明与分发义务**：随分发提供 Apache-2.0 全文（见 `licenses/Apache-2.0.txt` 及 `THIRD-PARTY-NOTICES.txt`）
- **尚未核实的问题**：无

### 12. SVGKit (`SVGKit`, `SVGKitSwift`) — `Verified`

- **项目名称**：SVGKit
- **官方源码仓库**：`https://github.com/SVGKit/SVGKit.git`
- **实际版本 / Commit**：`Package.resolved` 锁定 Tag `3.0.0`，Commit `58152b9f7c85eab239160b36ffdfd364aa43d666`
- **SPDX 许可证及原文来源**：`MIT`（来源：上游仓库 `LICENSE` 文件，Copyright (c) 2010-2011 Matt Rajca, 2011-2025 various authors; Parts Copyright (c) Tipbit Inc）
- **引入方式**：Swift Package Manager（`project.pbxproj` 声明 `upToNextMajorVersion` `3.0.0`，CI 使用 `-onlyUsePackageVersionsFromResolvedFile` 严格按 `Package.resolved` 解析）
- **参与 IPA 构建 / 分发方式 / CI 源码构建**：是；链接 `SVGKit` 与 `SVGKitSwift` 产品，静态链接进入 `VoidLink`；**由当前 CI 从源码构建**
- **对应源码获取方式**：`git clone https://github.com/SVGKit/SVGKit.git && git checkout 58152b9f7c85eab239160b36ffdfd364aa43d666`
- **构建脚本及编译参数**：由 Xcode / SwiftPM 依据其 `Package.swift` 在 Release 构建期间编译
- **版权声明与分发义务**：随分发保留 MIT 许可文本与版权声明（已收录于 `THIRD-PARTY-NOTICES.txt`）
- **尚未核实的问题**：无（注：为避免未来上游仓库删除/变更历史提交影响 GPLv3 对应源码获取，长期建议在 Release 对应源码归档中包含 `SourcePackages/checkouts/`）

### 13. CocoaLumberjack — `Verified`

- **项目名称**：CocoaLumberjack
- **官方源码仓库**：`https://github.com/CocoaLumberjack/CocoaLumberjack.git`
- **实际版本 / Commit**：`Package.resolved` 锁定 Tag `3.9.0`，Commit `a9ed4b6f9bdedce7d77046f43adfb8ce1fd54114`
- **SPDX 许可证及原文来源**：`BSD-3-Clause`（来源：上游仓库 `LICENSE` 文件，Copyright (c) 2010-2026, Deusty, LLC.）
- **引入方式**：Swift Package Manager 传递依赖（由 `SVGKit 3.0.0` 依赖引入）
- **参与 IPA 构建 / 分发方式 / CI 源码构建**：是；随 `SVGKit` 从源码编译并静态链接进 `VoidLink`；**由当前 CI 从源码构建**
- **对应源码获取方式**：`git clone https://github.com/CocoaLumberjack/CocoaLumberjack.git && git checkout a9ed4b6f9bdedce7d77046f43adfb8ce1fd54114`
- **构建脚本及编译参数**：由 Xcode / SwiftPM 在构建 `SVGKit` 时自动编译
- **版权声明与分发义务**：随分发保留 BSD-3-Clause 版权声明、条件列表与免责声明（已收录于 `THIRD-PARTY-NOTICES.txt`）
- **尚未核实的问题**：无

### 14. swift-collections (`DequeModule` & `InternalCollectionsUtilities`) — **`Unverified`（上游确切 Commit 未记录）**

- **项目名称**：Swift Collections (`DequeModule` 与 `InternalCollectionsUtilities` 子集)
- **官方源码仓库**：`https://github.com/apple/swift-collections`
- **实际版本 / Commit**：仓库内联源码（由上游提交 `65577202` 于 2026-09-28 直接拷入 `VoidLink/ThirdParty/SwiftCollections/`，未记录原始上游 Tag/Commit；源码文件头显示 `Copyright (c) 2021 - 2024 Apple Inc. and the Swift project authors`）
- **SPDX 许可证及原文来源**：`Apache-2.0 WITH Swift-exception`（源码文件头声明 `Licensed under Apache License v2.0 with Runtime Library Exception`，详见 `licenses/Apache-2.0.txt` 与 `licenses/Swift-Runtime-Library-Exception.txt`）
- **引入方式**：仓库内直接内联源码，通过 Xcode 16 `PBXFileSystemSynchronizedRootGroup`（`ThirdParty/SwiftCollections`）自动编译进 `VoidLink` 与 `VoidLink TV`
- **参与 IPA 构建 / 分发方式 / CI 源码构建**：是；直接从仓库内源码编译进 `VoidLink`；**由当前 CI 从源码构建**
- **对应源码获取方式**：完整源码已直接位于本仓库 `VoidLink/ThirdParty/SwiftCollections/` 目录中（GPLv3 对应源码完整可获取）
- **构建脚本及编译参数**：Xcode `VoidLink` Target 默认 Swift 编译配置
- **版权声明与分发义务**：附带 Apache-2.0 全文、Swift Runtime Library Exception 及 Apple Inc. / Swift project authors 版权声明（已收录于 `THIRD-PARTY-NOTICES.txt` 与 `licenses/`）
- **尚未核实的问题**：原始拷贝时的上游 `apple/swift-collections` 确切 Tag/Commit 编号未记录在提交 `65577202` 中（但因完整源码已直接包含在本仓库内，不影响 GPLv3 Corresponding Source 完整性）

### 15. SWRevealViewController — `Verified`

- **项目名称**：SWRevealViewController
- **官方源码仓库**：`https://github.com/John-Lluch/SWRevealViewController`
- **实际版本 / Commit**：源码注释标明 `Version 2.3.0`（位于 `VoidLink/ViewControllers/SWRevealViewController.{h,m}`，自 2024-07-13 起包含 True砖家修改）
- **SPDX 许可证及原文来源**：`MIT`（内嵌于 `SWRevealViewController.{h,m}` 文件头，Copyright (c) 2013 Joan Lluch `<joan.lluch@sweetwilliamsl.com>`；早期代码受 Philip Kluz 启发）
- **引入方式**：仓库内直接包含源码
- **参与 IPA 构建 / 分发方式 / CI 源码构建**：是；直接编译进 `VoidLink`；**由当前 CI 从源码构建**
- **对应源码获取方式**：直接位于本仓库 `VoidLink/ViewControllers/SWRevealViewController.{h,m}`
- **构建脚本及编译参数**：Xcode `VoidLink` Target 默认 Objective-C 编译配置
- **版权声明与分发义务**：保留 MIT 许可文本与原作者版权声明（已收录于 `THIRD-PARTY-NOTICES.txt`）
- **尚未核实的问题**：无

---

## 四、未进入最终 iOS IPA 的依赖与已移除依赖

### 16. swift-log（仅 SPM 清单解析，未链接进 IPA）

- **官方源码仓库**：`https://github.com/apple/swift-log`
- **实际版本 / Commit**：`Package.resolved` 锁定 `1.8.0` (`bc386b95f2a16ccd0150a8235e7c69eab2b866ca`)
- **SPDX 许可证**：`Apache-2.0`
- **说明**：由 `CocoaLumberjack 3.9.0` 的 `Package.swift` 为其可选产品 `CocoaLumberjackSwiftLogBackend` 声明的依赖，因此出现在 `Package.resolved` 中；经全仓库检索，`VoidLink` 与 `SVGKit` 均未 `import Logging` 或链接 `CocoaLumberjackSwiftLogBackend`，不进入最终 IPA。

### 17. Roboto / Roboto Condensed 字体（仓库残留资源，未进入 IPA）

- **官方源码仓库**：`https://github.com/googlefonts/roboto`
- **位置与元数据**：`VoidLink/Font/Roboto/*.ttf`（字体表元数据：Google 2012/2013，Christian Robertson，`Apache-2.0`）
- **说明**：经核查 `VoidLink.xcodeproj/project.pbxproj` 与 `VoidLink/Limelight-Info.plist`，这批 `.ttf` 文件既未加入 `PBXResourcesBuildPhase` / 同步资源组，也未在 `UIAppFonts` 中注册，**不会打包进最终 IPA**。

### 18. BuildScripts/build-libopus.sh（历史开发构建脚本，未进入 IPA）

- **来源与版权**：Copyright 2012 Mike Tigas `<mike@tig.as>`；基于 Felix Schulze (2010) 作品
- **SPDX 许可证**：`Apache-2.0`
- **说明**：历史上用于构建 Opus `1.3.1` 的脚本，当前 CI 并不执行，也不进入 IPA。

### 19. EasyTier（已彻底移除）

- **状态**：已于 `2026-12-14` 提交 `c011f2db` 彻底删除 `Integrations/EasyTier/` 及全部引用、构建脚本、Framework 嵌入与业务代码。`.github/workflows/build.yml` 已配置强制校验，确保最终 `VoidLink.app`、`otool -L` 动态库列表与 `.ipa` 均不包含任何 EasyTier 产物。详见 [UPSTREAM_SYNC.md](UPSTREAM_SYNC.md)。

### 20. Apple 系统框架与运行库（GPLv3 System Library 例外）

- 经 CI `otool -L VoidLink.app/VoidLink` 确认，除 `@rpath/OpenSSL.framework/OpenSSL` 外，其余所有动态依赖均为 iOS 系统自带框架与标准运行库（如 `UIKit`、`Foundation`、`CoreData`、`Metal`、`VideoToolbox`、`AVFoundation`、`StoreKit`、`ExternalAccessory`、`libxml2.2.dylib`、`libswift*` 等），属于 GPLv3 第 1 条定义的 System Libraries，不随 IPA 重新分发。

---

## 五、Corresponding Source（对应源码）评估与后续整改路线

### 为什么仅靠 GitHub 自动生成的 Source Code ZIP/TAR 不够？

1. **GitHub 自动 Source ZIP 不包含 Submodule**：GitHub Release 默认生成的 `Source code (zip/tar.gz)` 不会打包 `moonlight-common/moonlight-common-c`、`enet`、`simde`、`X1Kit`、`third_party/imgui`、`third_party/moonlight-audio-haptics` 的实际代码。
2. **不包含 SPM 依赖源码**：`SVGKit` 与 `CocoaLumberjack` 的源码在构建期由 SPM 拉取，不在主仓库归档中。
3. **不包含 4 项预编译二进制的对应源码**：`libs/FFmpeg`、`libs/SDL2`、`libs/opus` 与预编译 `OpenSSL.xcframework` 的对应源码与构建脚本均不在本仓库中。

### 建议的完整合规整改路线（分阶段）

1. **P0（阻塞公开发布前必须完成）**：
   - 将 **SDL2** 替换为从固定官方 Release Tag（如 `release-2.32.x`）在 CI 中从源码构建，消除本地未知提交快照 `2.31.0`。
   - 将 **FFmpeg**（固定官方 Commit/Release Tag + 明确 `configure` 参数，保持 `LGPL-2.1-or-later` 无 `--enable-gpl`/`--enable-nonfree`）、**Opus**（官方 `opus-1.4` 或最新稳定版源码包 + SHA256 校验）与 **OpenSSL**（官方 `openssl-3.3.x` 源码包 + SHA256 校验）改为在 CI 中从源码构建，或在同一构建流水线中完整产出并归档。
2. **P1（随公开发布提供完整 Corresponding Source 归档）**：
   - 在 CI 构建完成后，额外打包并随 GitHub Release 上传一份完整的 `VoidLink-<version>-corresponding-source.tar.gz`（包含：主仓库精确 Commit + 递归 Submodule 源码 + SPM `SourcePackages/checkouts/` 源码 + 全部第三方 C/C++ 库官方源码 Tarball 与实际构建脚本），从而在单一发行页同时满足 GPLv3 第 6(d) 条对“同等访问方式提供完整对应源码”的要求。
3. **P2（仓库内联源码记录完善）**：
   - 核实并记录 `VoidLink/ThirdParty/SwiftCollections/` 对应的 `apple/swift-collections` 确切版本，或改由 SPM 锁定 `apple/swift-collections` 官方版本。
