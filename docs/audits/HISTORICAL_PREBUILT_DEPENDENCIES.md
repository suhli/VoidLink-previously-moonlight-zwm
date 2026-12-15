# Historical Prebuilt Native Dependencies Audit Archive

> **归档声明（重要）**
>
> - **记录性质**：本文档归档的是针对本仓库**整改前历史依赖状态**的专项审计记录（最初形成于 `2026-12-14` 提交 `25eb279b`，对应上游预编译静态库及预编译 SwiftPM `OpenSSL-Package` 时期）。
> - **不代表当前 CI 发行产物状态**：本文档内容**不代表**当前 `dev` 分支由 GitHub Actions（[`.github/workflows/build.yml`](../../.github/workflows/build.yml)）构建的 iOS `arm64` Release IPA 的实际依赖状态。
> - **当前权威文档**：当前项目有效依赖矩阵、源码构建配置、平台覆盖情况、溯源状态与维护计划请统一以 [**`docs/DEPENDENCIES.md`**](../DEPENDENCIES.md) 为准。

---

## 整改状态与历史文件留存对照

### 1. 已在当前 iOS `arm64` CI Release 中解决的问题

自 `2026-12-14` 提交 `18c66291` 接入 [`BuildScripts/build-ios-deps.sh`](../../BuildScripts/build-ios-deps.sh) 以来，以下原高风险预编译问题已在 **iOS `arm64` CI Release** 流水线中解决：

1. **FFmpeg**：由历史预编译快照 `N-112686-g3f890fbfd9` 改为从官方 SHA256 校验源码包 `ffmpeg-6.1.2.tar.xz` 编译 `libavcodec.a`、`libavformat.a`、`libavutil.a`（`LGPL-2.1-or-later`，无 `--enable-gpl`/`--enable-nonfree`）。
2. **SDL2**：由来源不明的开发者本机开发快照 `2.31.0` 改为从官方 SHA256 校验源码包 `SDL2-2.32.10.tar.gz` 编译 `libSDL2.a`（`Zlib`，已含 7.1 声道修复）。
3. **Opus**：由历史预编译 `opus-1.4` 改为从官方 SHA256 校验源码包 `opus-1.4.tar.gz` 编译 `libopus.a`（`BSD-3-Clause`，显式关闭 `OPUS_FLOAT_APPROX`）。
4. **OpenSSL**：彻底移除第三方预编译 SwiftPM `krzyzanowskim/OpenSSL-Package`（`3.3.2000` / `OpenSSL.xcframework` / 动态 `OpenSSL.framework`），改为从官方 SHA256 校验源码包 `openssl-3.3.2.tar.gz` 编译静态库 `libssl.a` + `libcrypto.a`（`Apache-2.0`）。
5. **EasyTier**（独立于上述 4 项原生库）：已于 `2026-12-14` 提交 `c011f2db` 彻底删除 `Integrations/EasyTier/` 及全部引用，并在 CI 中强制拦截残留（详见 [`docs/UPSTREAM_SYNC.md`](../UPSTREAM_SYNC.md)）。

### 2. 目前仍保留在 Git 仓库中的历史预编译文件与过时说明

为降低与上游历史文件差异及在尚未补齐 Simulator / tvOS 源码构建脚本前保留参考，以下历史二进制与说明文件目前**仍存在于 Git 仓库中**：

- **FFmpeg 历史预编译库与头文件**（`N-112686-g3f890fbfd9`）：
  - `libs/FFmpeg/lib/iOS/lib{avcodec,avformat,avutil}.a`（**当前 iOS `arm64` CI 构建时会被源码产物覆盖，不进入 IPA**）
  - `libs/FFmpeg/lib/{iOS-Sim,tvOS,tvOS-Sim}/lib{avcodec,avformat,avutil}.a`（当前 CI 不覆盖）
  - `libs/FFmpeg/include/`（当前 iOS `arm64` CI 构建时会被源码安装头文件覆盖）
- **SDL2 历史预编译库与头文件**（`2.31.0` 开发快照）：
  - `libs/SDL2/lib/iOS/libSDL2.a`（**当前 iOS `arm64` CI 构建时会被源码产物覆盖，不进入 IPA**）
  - `libs/SDL2/lib/{iOS-Sim,tvOS,tvOS-Sim}/libSDL2.a`（当前 CI 不覆盖）
  - `libs/SDL2/include/`（当前 iOS `arm64` CI 构建时会被源码安装头文件覆盖）
- **Opus 历史预编译库与头文件**（`1.4` AppVeyor 产物）：
  - `libs/opus/lib/iOS/libopus.a` 及 `libs/opus/lib/libopus.a`（**当前 iOS `arm64` CI 构建时会被源码产物覆盖，不进入 IPA**）
  - `libs/opus/lib/{iOS-Sim,tvOS,tvOS-Sim}/libopus.a` 及 `libs/opus/lib/libopus-sim.a`（当前 CI 不覆盖）
  - `libs/opus/include/`（当前 iOS `arm64` CI 构建时会被源码安装头文件覆盖）
- **已过时的历史构建说明与脚本**：
  - `libs/Build.txt`、`libs/Build-OpenSSL.txt`、`BuildScripts/build-libopus.sh`

> 注意：仓库中**不再保留** `OpenSSL-Package` 的 `Package.resolved` 引用或任何预编译 OpenSSL 二进制；`libs/OpenSSL/` 目录已在 `.gitignore` 中排除，仅在运行 `BuildScripts/build-ios-deps.sh` 后生成。

---

## 历史审计正文（整改前状态完整留存）

以下内容迁移自整改前的 `docs/DEPENDENCIES.md`（提交 `25eb279b`），保留全部原始版本、Commit、内嵌编译参数、文件体积、SHA256 哈希、许可证分析与历史风险判断，仅修正相对路径并补充仓库内其余非 iOS 平台历史 `.a` 文件的实测哈希清单。

---

### 一、历史预编译二进制专项审查记录

整改前，以下 4 项预编译二进制直接进入最终 `VoidLink-<version>-unsigned.ipa`。原始核查中重点记录了仓库历史文档（`libs/Build.txt`、`libs/Build-OpenSSL.txt`、`BuildScripts/build-libopus.sh`）与二进制自身元数据之间的不一致之处。

#### 1. 历史 FFmpeg（`libs/FFmpeg/lib/iOS/lib{avcodec,avformat,avutil}.a`）— 历史评级：`Unverified`（部分溯源）

- **项目名称**：FFmpeg
- **官方源码仓库**：`https://git.ffmpeg.org/ffmpeg.git`（GitHub 镜像：`https://github.com/FFmpeg/FFmpeg`）
- **实际版本 / Commit**：
  - 头文件 `libs/FFmpeg/include/libavutil/ffversion.h` 及三个 iOS 静态库内嵌字符串均一致显示：**`FFmpeg version N-112686-g3f890fbfd9`**（对应 FFmpeg 上游提交 `3f890fbfd9`）。
  - 库版本宏：`libavutil 58.31.100`、`libavcodec 60.32.102`、`libavformat 60.17.100`。
  - 仓库内 iOS `arm64` 历史静态库 SHA256：
    - `libs/FFmpeg/lib/iOS/libavcodec.a`（2,643,784 B）：`6e9c99a06a9d4bd64634f487a3265eca15d956d59804f28ec64e3899312d86e4`
    - `libs/FFmpeg/lib/iOS/libavformat.a`（1,887,504 B）：`7a881ad35ae365806a446f194267ac761f3a6e52c65e00edc9f840b6a6388051`
    - `libs/FFmpeg/lib/iOS/libavutil.a`（2,907,184 B）：`c6d210e33c59f0cffadcc3825504a6a2bc4855934fec6aee3591f2be3398065a`
- **历史 SPDX 许可证分析与原文来源**：
  - **`LGPL-2.1-or-later`**。
  - 依据：直接从 `libs/FFmpeg/lib/iOS/lib{avutil,avcodec,avformat}.a` 提取出的内嵌配置与许可字符串均包含 `libavutil license: LGPL version 2.1 or later` / `libavcodec license: LGPL version 2.1 or later` / `libavformat license: LGPL version 2.1 or later`，且经检查**不包含** `--enable-gpl`、`--enable-nonfree` 或 `--enable-version3`；头文件（如 `avcodec.h`）声明 `LGPL-2.1-or-later`。完整许可原文见 [`licenses/LGPL-2.1.txt`](../../licenses/LGPL-2.1.txt)。
- **历史引入方式**：预编译静态库（由上游提交 `ce25a66d` 于 2023-11-04 引入、`c51caba1` 于 2023-11-06 重新构建以启用 AV1 CBS）。
- **整改前构建状态**：参与最终 IPA 构建；静态链接进入 `VoidLink` 可执行文件；整改前 CI 未从源码构建。
- **可确认的历史构建脚本及内嵌编译参数**：
  - 来源文档 `libs/Build.txt` 指向 `https://github.com/cgutman/moonlight-mobile-deps`（现位于 `https://github.com/moonlight-stream/moonlight-mobile-deps`）上的 AppVeyor CI。
  - 从 `libs/FFmpeg/lib/iOS/lib{avutil,avcodec,avformat}.a` 直接提取的实际 `configure` 参数如下：
    ```text
    --prefix=/Users/appveyor/projects/moonlight-mobile-deps/FFmpeg/../build/FFmpeg_ios_arm64
    --extra-cflags='-mios-version-min=12.0 -arch arm64 --target=arm64-apple-ios -isysroot /Applications/Xcode-14.1.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS16.1.sdk'
    --extra-ldflags='-mios-version-min=12.0 -arch arm64'
    --arch=arm64 --enable-cross-compile --disable-all --disable-autodetect --disable-x86asm
    --enable-avcodec --enable-avformat --enable-muxer=flv --enable-decoder=av1
    ```
- **历史对应源码获取方式**：`git clone https://git.ffmpeg.org/ffmpeg.git && git checkout 3f890fbfd9`（构建脚本参考 `https://github.com/moonlight-stream/moonlight-mobile-deps`）。
- **历史版权声明与分发义务分析**：
  - 保留 FFmpeg 版权声明（Fabrice Bellard 及 FFmpeg 开发者）并提供 LGPL-2.1 原文。
  - **静态链接 LGPL 义务**：在纯 LGPL-2.1 分发下，静态链接通常要求提供目标文件以便用户重新链接；而 VoidLink 整体以 **GPL-3.0** 许可发布，可根据 LGPL-2.1 第 3 条将 `LGPL-2.1-or-later` 代码以 GPL-3.0 条款随整体分发，但无论采用哪种路径，都必须根据 GPLv3 第 6 条提供与最终静态库完全对应的源码与构建脚本。
- **历史审计发现与风险（当时标记 `Unverified` 的原因）**：
  1. 仓库未锁定 `moonlight-mobile-deps` 在 2023-11-06 AppVeyor 构建时的精确提交 SHA，无法仅凭本仓库证明该 AppVeyor 构建未对 `3f890fbfd9` 施加额外本地补丁（例如启用 AV1 CBS 头文件导出时的补丁）。
  2. 整改前 CI 未从源码编译 FFmpeg，也未随 Release 分发 FFmpeg 对应源码归档。
- **历史整改建议**：在 CI 或独立脚本中固定官方 FFmpeg 源码 Commit/Tarball 与明确补丁集（若有），从源码编译 `libavcodec.a` / `libavformat.a` / `libavutil.a`，并在 Release 中提供对应源码或固定源码归档。

---

#### 2. 历史 SDL2（`libs/SDL2/lib/iOS/libSDL2.a`）— 历史评级：`Unverified`

- **项目名称**：Simple DirectMedia Layer 2 (SDL2)
- **官方源码仓库**：`https://github.com/libsdl-org/SDL`
- **实际版本 / Commit**：
  - `libs/SDL2/include/SDL_version.h` 显示 **`2.31.0`**（`SDL_MAJOR_VERSION 2`、`SDL_MINOR_VERSION 31`、`SDL_PATCHLEVEL 0` — 这是 SDL2 在 2.30.x 与 2.32.0 之间的开发快照版本号，并非正式发行版 Tag）。
  - `libs/SDL2/include/SDL_revision.h` 中 `SDL_REVISION` 为空字符串 `""`，`SDL_REVISION_NUMBER` 为 `0`。
  - 仓库内 iOS `arm64` 历史静态库 SHA256：
    - `libs/SDL2/lib/iOS/libSDL2.a`（1,866,296 B）：`90c360f6c27fc36577a1a3bf15758484b3c9070bd299ac6dfef21ac71d583cc8`
  - **关键历史溯源矛盾**：`libs/Build.txt` 声称静态库来自 `cgutman/moonlight-mobile-deps` AppVeyor，但 Git 历史显示提交 `616c7673`（2025-07-07，作者 `Acaki`，引用 `libsdl-org/SDL#11709` 修复 7.1 声道播放）替换了 `libs/SDL2/`；且二进制 `libs/SDL2/lib/iOS/libSDL2.a` 中内嵌的调试/源路径为 `/Users/danielheyer/xcode/SDL/src/...`，证明其为开发者本机手动编译产物，**并非** `moonlight-mobile-deps` CI 产物。
- **历史 SPDX 许可证分析与原文来源**：`Zlib`（来源：`libs/SDL2/include/SDL_version.h` 等头文件，Copyright (C) 1997-2024 Sam Lantinga `<slouken@libsdl.org>`）。
- **历史引入方式**：预编译静态库（`libs/SDL2/lib/iOS/libSDL2.a`）。
- **整改前构建状态**：参与最终 IPA 构建；静态链接进入 `VoidLink`；整改前 CI 未从源码构建。
- **历史对应源码获取方式**：**无法确认准确 Commit**（仅知源于 `https://github.com/libsdl-org/SDL` 的 `SDL2` 开发分支 2.31.0 期间，且包含 `SDL#11709` 相关变更）。
- **历史构建脚本及编译参数**：**未知（未记录）**。
- **历史版权声明与分发义务分析**：
  - Zlib 许可要求不得歪曲软件来源、修改版本须明确标注、源码分发须保留许可声明。
  - **关键 GPLv3 义务**：尽管 SDL2 本身是宽松的 Zlib 许可，但因为 `libSDL2.a` 被静态链接进了 GPLv3 的 `VoidLink` 可执行文件，根据 **GPLv3 第 1 条与第 6 条**，它属于整个 GPLv3 作品的 **Corresponding Source** 的一部分；无法定位其精确源码 Commit 会直接阻塞 GPLv3 合规公开发布。
- **历史审计发现与风险（当时标记 `Unverified` 的原因）**：
  1. 无法确定 `libSDL2.a` 对应的确切 SDL2 Git Commit SHA、是否存在本地未提交补丁，以及实际编译选项。
- **历史整改建议**：使用固定官方发行 Tag（如 `release-2.32.x`）的 SDL2 源码在 CI 中直接从源码构建 `libSDL2.a`（并确认 7.1 声道修复已包含在所选正式版本中）。

---

#### 3. 历史 Opus（`libs/opus/lib/iOS/libopus.a`）— 历史评级：`Unverified`（部分溯源）

- **项目名称**：libopus (Opus Interactive Audio Codec)
- **官方源码仓库**：`https://gitlab.xiph.org/xiph/opus`（镜像：`https://github.com/xiph/opus`；官方发布页：`https://opus-codec.org/downloads/`）
- **实际版本 / Commit**：
  - 二进制 `libs/opus/lib/iOS/libopus.a` 内嵌版本字符串为 **`opus-1.4`** / **`libopus 1.4`**，内嵌路径 `/Users/appveyor/projects/moonlight-mobile-deps/opus-1.4`，编译器信息 `Apple clang version 14.0.0 (clang-1400.0.29.202)`。
  - Git 历史：提交 `3ebcc86f`（2023-11-04，Cameron Gutman，`Fix simulator builds and update to libopus v1.4`）。
  - 仓库内 iOS `arm64` 历史静态库 SHA256：
    - `libs/opus/lib/iOS/libopus.a`（2,086,256 B）：`a2fbb2ac4e2c11177c6a8ec696c5e3a097527811c58f49afde70edd60dacb213`
    - 注：`libs/opus/lib/libopus.a` 与 `libs/opus/lib/iOS/libopus.a` SHA256 完全一致；`libs/opus/lib/libopus-sim.a` 与 `libs/opus/lib/iOS-Sim/libopus.a` SHA256 完全一致；`project.pbxproj` 中 `OTHER_LDFLAGS[sdk=iphoneos*]` 显式链接 `$(PROJECT_DIR)/libs/opus/lib/iOS/libopus.a`。
  - **关键历史脚本不一致**：仓库中 [`BuildScripts/build-libopus.sh`](../../BuildScripts/build-libopus.sh) 记录的是过时的 `VERSION="1.3.1"` / `TARGET="AppleTV"`，**并非**用于构建该 `opus-1.4` 静态库的脚本。
- **历史 SPDX 许可证分析与原文来源**：`BSD-3-Clause`（来源：`libs/opus/include/opus/opus.h` 与 `opus_defines.h`，Copyright (c) 2010-2011 Xiph.Org Foundation, Skype Limited；注：Opus 1.4 源码中不同组件还包含 Jean-Marc Valin、CSIRO、Broadcom 等 BSD-3-Clause 版权声明）。
- **历史引入方式**：预编译静态库（`libs/opus/lib/iOS/libopus.a`）。
- **整改前构建状态**：参与最终 IPA 构建；通过 `OTHER_LDFLAGS` 静态链接进入 `VoidLink`；整改前 CI 未从源码构建。
- **历史对应源码获取方式**：官方发布归档 `https://downloads.xiph.org/releases/opus/opus-1.4.tar.gz` 或 `https://github.com/xiph/opus/releases/tag/v1.4`（构建脚本参考 `https://github.com/moonlight-stream/moonlight-mobile-deps`）。
- **历史构建脚本及编译参数**：已知由 `moonlight-mobile-deps` AppVeyor CI 使用 Apple Clang 14.0.0 构建，但本仓库未锁定 `moonlight-mobile-deps` 的确切提交与精确 `./configure` / CMake 参数（历史提交 `4f265cd0` 曾提及禁用 LTO 与浮点近似，但是否沿用至 `3ebcc86f` 的 1.4 构建未在仓库内验证）。
- **历史版权声明与分发义务分析**：
  - BSD-3-Clause 要求在二进制分发文档/声明中保留版权声明、许可条款与免责声明。
  - 同时因静态链接进 GPLv3 应用，须满足 GPLv3 第 6 条 Corresponding Source 要求。
- **历史审计发现与风险（当时标记 `Unverified` 的原因）**：
  1. 未能独立核实 `moonlight-mobile-deps` 构建 `opus-1.4` 时的精确构建脚本提交、编译参数及是否施加额外补丁；
  2. 未从官方 `opus-1.4` 源码独立重编验证。
- **历史整改建议**：在 CI 中从官方 `opus-1.4.tar.gz`（校验官方 SHA256）直接交叉编译 iOS `arm64` `libopus.a`，并废弃过时的 `BuildScripts/build-libopus.sh`。

---

#### 4. 历史 OpenSSL / `OpenSSL-Package`（`OpenSSL.xcframework`）— 历史评级：`Unverified`（预编译二进制；现已移除）

- **项目名称**：OpenSSL（整改前通过 Swift Package `krzyzanowskim/OpenSSL-Package` 引入）
- **历史源码与封装仓库**：
  - SPM 封装仓库：`https://github.com/krzyzanowskim/OpenSSL-Package.git`
  - OpenSSL 上游源码仓库：`https://github.com/openssl/openssl`
- **历史版本分层核实（整改前记录）**：
  1. **SPM 包版本（已核实）**：整改前 `Package.resolved`（提交 `18c66291` 移除前）锁定 `OpenSSL-Package` Tag **`3.3.2000`**，Commit **`b9eb055fdf73e595cb4b9f665d13dc85975bf80a`**。
  2. **OpenSSL 实际源码版本（上游包元数据声明，当时未独立校验）**：`OpenSSL-Package 3.3.2000` 对应封装 **OpenSSL `3.3.2`**（当时未在本地下载解压 `OpenSSL.xcframework.zip` 检查其内嵌 `opensslv.h` 与二进制版本字符串）。
  3. **二进制发行版本（当时标为 `Unverified`）**：SPM 在构建期从 `OpenSSL-Package` 的 `Package.swift` 中 `.binaryTarget` 指向的远程 `OpenSSL.xcframework.zip` 下载预编译框架；SwiftPM 对下载包进行的 SHA256 校验仅能证明下载的二进制压缩包与 `Package.swift` 清单一致，**不能替代 OpenSSL 对应源码及构建脚本的核实与提供**。
  - **历史文档过时说明**：`libs/Build-OpenSSL.txt` 描述的是更早历史版本中通过 `x2on/OpenSSL-for-iPhone` 构建并拷贝到 `moonlight-ios/libs` 的流程，早在改用 `OpenSSL-Package` 时便已失效。
- **历史 SPDX 许可证分析与原文来源**：
  - `OpenSSL-Package` 封装仓库与 OpenSSL 3.x 本体均采用 **`Apache-2.0`**（自 OpenSSL 3.0.0 起由旧 OpenSSL/SSLeay 双许可切换为 Apache-2.0，与 **GPL-3.0** 兼容）。完整许可文本见 [`licenses/Apache-2.0.txt`](../../licenses/Apache-2.0.txt)。
- **历史引入方式**：Swift Package Manager `.binaryTarget` 预编译动态 `XCFramework`。
- **整改前构建与动态链接状态**：
  - 整改前参与构建并作为动态库嵌入 `Payload/VoidLink.app/Frameworks/OpenSSL.framework`（曾在早期 CI `otool -L` 中验证主二进制链接 `@rpath/OpenSSL.framework/OpenSSL`）；提交 `15eba854` 曾专门在 CI 暂存阶段剥离其继承的上游代码签名以确保 IPA 整体未签名。
  - 整改前 CI 未从源码构建 OpenSSL。
- **历史对应源码获取方式**：
  - SPM 封装定义：`https://github.com/krzyzanowskim/OpenSSL-Package/tree/b9eb055fdf73e595cb4b9f665d13dc85975bf80a`
  - OpenSSL 3.3.2 上游源码：`https://github.com/openssl/openssl/releases/tag/openssl-3.3.2`
- **历史构建脚本及编译参数**：由第三方仓库 `krzyzanowskim/OpenSSL` / `OpenSSL-Package` 预先构建，仓库未直接包含或执行其构建脚本（当时标为 `Unverified`）。
- **历史版权声明与分发义务分析**：
  - Apache-2.0 第 4 条要求分发时附带 Apache-2.0 许可全文、保留版权与 NOTICE 声明（OpenSSL 3.x 源码本身不含必须保留的 `NOTICE` 文件，但须保留版权声明与 Apache-2.0 全文）。
  - **GPLv3 对应源码义务**：`OpenSSL.framework` 是随应用打包分发的非系统动态库，不属于 GPLv3 第 1 条豁免的 OS System Library，因此依据 GPLv3 第 6 条，公开发布 IPA 时仍需能提供与之精确对应的 OpenSSL 源码及构建方式。
- **历史审计发现与风险（当时标记 `Unverified` 的原因）**：
  1. 预编译 `OpenSSL.xcframework.zip` 由第三方提前编译，未独立校验其内部 `opensslv.h`、编译配置及是否包含非上游补丁；
  2. 未由本仓库 CI 从 OpenSSL 官方源码自行编译生成。
- **历史整改建议**：改由本仓库 CI 从官方 `openssl-3.3.2.tar.gz`（或更高 3.3.x 补丁版，校验官方 SHA256）直接构建 OpenSSL，并归档对应源码与构建脚本。（现已于提交 `18c66291` 改为由 `BuildScripts/build-ios-deps.sh` 编译为静态库 `libssl.a` + `libcrypto.a`，并移除 `OpenSSL-Package`。）

---

### 二、历史构建脚本/说明文档与实际二进制之间的差异汇总

| 历史文件 | 历史文档/脚本声称内容 | 实际仓库二进制或工程事实 |
| --- | --- | --- |
| `libs/Build.txt` | 所有静态库均由 `https://github.com/cgutman/moonlight-mobile-deps` 通过 AppVeyor CI 构建 | FFmpeg (`N-112686-g3f890fbfd9`) 与 Opus (`1.4`) 确含 `/Users/appveyor/projects/moonlight-mobile-deps/...` 路径，但未锁定 `moonlight-mobile-deps` 提交；而 **SDL2 (`2.31.0`) 实际在 `616c7673` 中被替换为开发者本机 `/Users/danielheyer/xcode/SDL/src/...` 编译产物**，与 `Build.txt` 矛盾。 |
| `libs/Build-OpenSSL.txt` | 使用 `x2on/OpenSSL-for-iPhone` 构建 `OpenSSL.xcframework` 并拷贝至 `moonlight-ios/libs` | 整改前已切换为第三方 SPM `krzyzanowskim/OpenSSL-Package`；整改后（`18c66291`）已切换为 `BuildScripts/build-ios-deps.sh` 官方源码编译静态库，该说明早已完全过时。 |
| `BuildScripts/build-libopus.sh` | 构建 Opus `1.3.1`（`TARGET="AppleTV"`、`SDKVERSION="16.1"`） | 仓库中的历史 Opus 二进制实际为 AppVeyor 构建的 **`opus-1.4`**；该脚本既未用于生成历史 `1.4` 二进制，也未被当前 CI 调用。 |

---

### 三、仓库内全部历史预编译 `.a` 文件哈希清册（留存备份）

以下为当前 Git 仓库 `libs/` 目录中所有历史预编译 `.a` 静态库的实测文件大小与 SHA256（核查日期：`2026-12-15`）：

| 仓库路径 | 文件大小 (Bytes) | SHA256 | 是否被当前 iOS `arm64` CI 覆盖 |
| --- | ---: | --- | --- |
| `libs/FFmpeg/lib/iOS/libavcodec.a` | 2,643,784 | `6e9c99a06a9d4bd64634f487a3265eca15d956d59804f28ec64e3899312d86e4` | **是**（不进入 CI IPA） |
| `libs/FFmpeg/lib/iOS/libavformat.a` | 1,887,504 | `7a881ad35ae365806a446f194267ac761f3a6e52c65e00edc9f840b6a6388051` | **是**（不进入 CI IPA） |
| `libs/FFmpeg/lib/iOS/libavutil.a` | 2,907,184 | `c6d210e33c59f0cffadcc3825504a6a2bc4855934fec6aee3591f2be3398065a` | **是**（不进入 CI IPA） |
| `libs/FFmpeg/lib/iOS-Sim/libavcodec.a` | 5,293,840 | `318fd5ca480e69d95d98dd26d53f38c7a020de0958bed505a801a12bdd9550cc` | 否（非 CI 目标） |
| `libs/FFmpeg/lib/iOS-Sim/libavformat.a` | 3,768,576 | `0aa7ff175f943d7f1722bf51c5ca72f8d69208338e950f15c9a0321b495bd84c` | 否（非 CI 目标） |
| `libs/FFmpeg/lib/iOS-Sim/libavutil.a` | 5,807,984 | `3caab4eea739d5a2f8e0de6a9144e27feb7b840606e9cdead7836feece4e12d6` | 否（非 CI 目标） |
| `libs/FFmpeg/lib/tvOS/libavcodec.a` | 2,644,240 | `e2d076305df91637c65137ae58278f4e19c6e6764f8f6611c7e40f538c0e954a` | 否（非 CI 目标） |
| `libs/FFmpeg/lib/tvOS/libavformat.a` | 1,887,768 | `1f1a6230d78194b4103b18b85397182adb1a3ce25e337b5937038bbcea476484` | 否（非 CI 目标） |
| `libs/FFmpeg/lib/tvOS/libavutil.a` | 2,907,904 | `8dfc839e59d302abc617d3c80b45ccf4d4e52103b325bf4fd36fab0d9391a0cf` | 否（非 CI 目标） |
| `libs/FFmpeg/lib/tvOS-Sim/libavcodec.a` | 5,294,640 | `2cff2bc2c6bb3538d0e480c1bae1ea81eaee8421becd18c9e031d6b863ae5f14` | 否（非 CI 目标） |
| `libs/FFmpeg/lib/tvOS-Sim/libavformat.a` | 3,769,136 | `9d0dbb6080cd4dcdcb68a9dbf6fdbbdace3ffe6d6a3e8c729db68832005ca9ef` | 否（非 CI 目标） |
| `libs/FFmpeg/lib/tvOS-Sim/libavutil.a` | 5,809,472 | `7226f796025e7b00a43a8286490a5ed4d08162ba26585d38774e5222a8b41b42` | 否（非 CI 目标） |
| `libs/SDL2/lib/iOS/libSDL2.a` | 1,866,296 | `90c360f6c27fc36577a1a3bf15758484b3c9070bd299ac6dfef21ac71d583cc8` | **是**（不进入 CI IPA） |
| `libs/SDL2/lib/iOS-Sim/libSDL2.a` | 3,763,512 | `2d9052928873456103bfce965dda9d4866bb8c6027b7d954e26a69a1c6e18259` | 否（非 CI 目标） |
| `libs/SDL2/lib/tvOS/libSDL2.a` | 1,831,312 | `6f570c45d633d12946c04ce19cb2bd1f1c46a0cffda927cb8d4d74b6423d0032` | 否（非 CI 目标） |
| `libs/SDL2/lib/tvOS-Sim/libSDL2.a` | 3,698,224 | `90305cdc759de6d59d06d466f268a50a52e0d4fcecf86b537d81dc1a2574aaac` | 否（非 CI 目标） |
| `libs/opus/lib/iOS/libopus.a` | 2,086,256 | `a2fbb2ac4e2c11177c6a8ec696c5e3a097527811c58f49afde70edd60dacb213` | **是**（不进入 CI IPA） |
| `libs/opus/lib/libopus.a` | 2,086,256 | `a2fbb2ac4e2c11177c6a8ec696c5e3a097527811c58f49afde70edd60dacb213` | **是**（不进入 CI IPA） |
| `libs/opus/lib/iOS-Sim/libopus.a` | 4,405,656 | `3296f7c993aba55396ba0e9efcd9cd12dc3c092c906d4af3de60a6fa74c2b32d` | 否（非 CI 目标） |
| `libs/opus/lib/libopus-sim.a` | 4,405,656 | `3296f7c993aba55396ba0e9efcd9cd12dc3c092c906d4af3de60a6fa74c2b32d` | 否（非 CI 目标） |
| `libs/opus/lib/tvOS/libopus.a` | 2,087,144 | `ac1dd3d9a80987283f3baeff2a4a3b249611c155a46ed8fb739e45822034b777` | 否（非 CI 目标） |
| `libs/opus/lib/tvOS-Sim/libopus.a` | 4,407,312 | `f935480c8a0d91a6365a6731493a3ff91c3d451d3339a2dfe6a89e120a6f7e1e` | 否（非 CI 目标） |

---

### 四、历史审计阶段性整改建议及当前结项追踪

| 历史优先级 | 原始审计整改建议 | 当前状态（详见 [`docs/DEPENDENCIES.md`](../DEPENDENCIES.md)） |
| --- | --- | --- |
| **原 P0** | 将 SDL2（消除本地未知快照 `2.31.0`）、FFmpeg、Opus、OpenSSL 全部改为在 CI 中从固定官方源码构建 | **iOS `arm64` CI Release 已完成**（提交 `18c66291`）；iOS Simulator、tvOS 与 tvOS Simulator 尚未覆盖，转入当前维护计划。 |
| **原 P1** | 随 GitHub Release 上传完整 `VoidLink-<version>-corresponding-source.tar.gz`（含主仓库、递归 Submodule、SPM checkouts、原生依赖源码 Tarball 与构建脚本） | **尚未完成**，继续保留在当前维护计划中。 |
| **原 P2** | 核实 `VoidLink/ThirdParty/SwiftCollections/` 对应的 `apple/swift-collections` 上游确切版本，或改由 SPM 锁定 | **尚未完成**，继续保留在当前维护计划中。 |
