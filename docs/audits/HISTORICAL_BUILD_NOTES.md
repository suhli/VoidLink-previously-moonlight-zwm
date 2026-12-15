# Historical Native Library Build Notes Archive (`libs/Build.txt` & `libs/Build-OpenSSL.txt`)

> **归档声明（重要）**
>
> 本文档归档的是仓库 `libs/` 目录下继承自上游的历史构建说明原文（`libs/Build.txt` 与 `libs/Build-OpenSSL.txt`）。
> 这两份说明**均已过时，不代表当前 `dev` 分支的实际构建流程**。
>
> - 当前项目构建指南请见：[**`docs/BUILD.md`**](../BUILD.md)
> - 当前第三方依赖与源码构建溯源请见：[**`docs/DEPENDENCIES.md`**](../DEPENDENCIES.md)
> - 历史预编译二进制专项审计请见：[**`docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md`**](HISTORICAL_PREBUILT_DEPENDENCIES.md)

---

## 1. 原 `libs/Build.txt`（已归档）

- **原始文件位置**：`libs/Build.txt`
- **归档前 SHA256**：`c72c7c96c423d1e6a835e27e06dfed95deaf34e67b9b62e8cf648b1789284c2d`（100 Bytes）
- **历史原文**：
  ```text
  Static libraries were built from https://github.com/cgutman/moonlight-mobile-deps using AppVeyor CI 
  ```
- **过时原因与实际差异**：
  1. 历史审计已证实，仓库中历史 `libs/SDL2/lib/iOS/libSDL2.a`（`2.31.0` 开发快照，提交 `616c7673`）实际为开发者本机编译产物，并非 `moonlight-mobile-deps` AppVeyor 构建产物（详见 [`HISTORICAL_PREBUILT_DEPENDENCIES.md`](HISTORICAL_PREBUILT_DEPENDENCIES.md)）。
  2. 自 `2026-12-14`（提交 `18c66291`）起，当前 iOS `arm64` CI Release 流水线已改为通过 [`BuildScripts/build-ios-deps.sh`](../../BuildScripts/build-ios-deps.sh) 从官方 SHA256 校验源码包构建 `FFmpeg 6.1.2`、`SDL2 2.32.10`、`Opus 1.4` 与 `OpenSSL 3.3.2`，并在打包前覆盖 `libs/` 下的 iOS `arm64` 历史预编译静态库。

---

## 2. 原 `libs/Build-OpenSSL.txt`（已归档）

- **原始文件位置**：`libs/Build-OpenSSL.txt`
- **归档前 SHA256**：`35411130c90ef81bd9e47f605f8d13603f34d9f8a5c799725c7e6eda5001b2f3`（388 Bytes）
- **历史原文**：
  ```text
  1. Pull latest https://github.com/x2on/OpenSSL-for-iPhone
  2. Patch build-libssl.sh to adjust IOS_MIN_SDK_VERSION and TVOS_MIN_SDK_VERSION
  3. ./build-libssl.sh --disable-bitcode --targets="ios-sim-cross-x86_64 ios-sim-cross-arm64 ios-cross-arm64 tvos-sim-cross-x86_64 tvos-sim-cross-arm64 tvos-cross-arm64"
  4. ./create-xcframework.sh
  5. Copy OpenSSL.xcframework into moonlight-ios/libs
  ```
- **过时原因与实际演变**：
  1. 该流程对应早期 `moonlight-ios` 手动使用 `x2on/OpenSSL-for-iPhone` 构建 `OpenSSL.xcframework` 的方式，上游 VoidLink 曾一度改用第三方预编译 SwiftPM `krzyzanowskim/OpenSSL-Package`。
  2. 自 `2026-12-14`（提交 `18c66291`）起，本 Fork 已彻底移除 `OpenSSL-Package`，改由 [`BuildScripts/build-ios-deps.sh`](../../BuildScripts/build-ios-deps.sh) 从 OpenSSL 官方源码包 `openssl-3.3.2.tar.gz` 编译静态库 `libssl.a` 与 `libcrypto.a` 并安装至 `libs/OpenSSL/lib/iOS/`（该目录已由 `.gitignore` 忽略，不提交至 Git）。
  3. 当前 `build-ios-deps.sh` 仅覆盖 `iphoneos` (`arm64`)；iOS Simulator、tvOS 与 tvOS Simulator 尚未补齐 OpenSSL 源码构建，详见 [`docs/BUILD.md`](../BUILD.md) 与 [`docs/DEPENDENCIES.md`](../DEPENDENCIES.md)。
