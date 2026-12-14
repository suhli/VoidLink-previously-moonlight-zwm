# Fork 声明与许可证说明 / Fork Notice & Licensing

## 中文说明

本仓库是由独立维护者从上游项目 [The-Fried-Fish/VoidLink-previously-moonlight-zwm](https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm)（基于上游 `Integration` 分支提交 `201ecd73`）Fork 而来的**非官方独立维护版本**。本 Fork 与上游 VoidLink 作者及 Moonlight 项目之间**不存在官方合作、授权或背书关系**。

- **许可证与版权归属**：
  - 本项目继续遵循 **GNU General Public License v3.0（GPL-3.0）** 发布，完整许可文本见 [LICENSE.txt](LICENSE.txt)。
  - 完整保留 **Moonlight Game Streaming Project（moonlight-iOS）**、**True砖家（True Zhuanjia）@ Bilibili** 及所有上游 VoidLink / moonlight-iOS 贡献者的版权声明与源码版权头。
- **开发分支**：
  - 本 Fork 的自定义改动与维护工作在 **`dev`** 分支进行（不同于上游仓库的 `Integration` 分支）。
- **发行物性质（重要）**：
  - 本仓库 GitHub Releases 提供的产物为本 Fork 自行通过 GitHub Actions 构建的 **Unsigned IPA（未签名安装包）**，需用户自行签名或侧载安装，**并非**官方 App Store 或 TestFlight 版本。
  - 如需官方签名版，请通过上游 VoidLink 的官方 App Store 渠道获取：[VoidLink on App Store](https://apps.apple.com/cn/app/voidlink/id6747717070)。
- **相比上游的主要变更**（完整提交记录见 [CHANGELOG.md](CHANGELOG.md)）：
  - **可选的交互式教程引导**：在 `设置 > 其他` 新增「自动显示教程引导」（`Show Interactive Guides Automatically`）全局开关（默认开启，使用独立于 App 与引导版本的 `UserDefaults` Key 持久化），关闭后禁用所有自动触发的交互式教程引导及相关副作用（如串流手柄覆盖层抑制），同时保留布局编辑器手动重启教程入口。
  - **支持随时立即结束引导**：为所有交互式引导模块（主机卡片、串流边缘手势与屏幕控件、放大镜、布局编辑器）提供始终可用的即时「终止向导」（`End Guide`）入口，无需等待倒计时或完成练习/额外步骤，结束时完整清理遮罩、手势拦截、计时器、`CADisplayLink`、Probe 及临时控件状态，仅记录当前版本引导已结束，不影响全局开关。
  - **移除内置 EasyTier 集成**：彻底移除 `Integrations/EasyTier/` 预编译 Rust 静态库、动态 Payload 打包脚本及全部业务/UI/相机权限/本地化集成，保留局域网发现、手动 IP/域名直连、USB 直连以及 Tailscale/Headscale/ZeroTier 等外部系统级虚拟网络支持。详见 [docs/UPSTREAM_SYNC.md](docs/UPSTREAM_SYNC.md)。
  - **Unsigned IPA 自动构建与发布**：新增共享 Xcode Scheme（`VoidLink.xcscheme`）并调整 `.github/workflows/build.yml` 为手动触发工作流 **Build & Release Unsigned IPA**，支持标准版本号及 SemVer 预发布后缀（如 `3.5.23`、`3.5.23.1`、`3.5.23-cus.rc1`），在 `macos-26` + Xcode 26 上构建 iOS/iPadOS `arm64` Release 未签名 IPA，剥离嵌入 Framework 的历史签名、校验无签名/无描述文件/无 EasyTier 残留并打包许可证声明，生成 SHA256 后发布至 GitHub Releases（不向 App Store / TestFlight 发布）。
- **合规文档与第三方依赖溯源**：
  - 修改记录：[CHANGELOG.md](CHANGELOG.md)
  - 第三方依赖与预编译二进制溯源审查：[docs/DEPENDENCIES.md](docs/DEPENDENCIES.md)
  - 第三方许可证与版权声明汇总：[THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt)（含 [licenses/](licenses/) 完整许可文本）
  - 上游同步维护说明：[docs/UPSTREAM_SYNC.md](docs/UPSTREAM_SYNC.md)
  - > **合规提示**：本仓库继承自上游的部分预编译二进制（`libs/FFmpeg`、`libs/SDL2`、`libs/opus` 及 SPM 预编译 `OpenSSL.xcframework`）尚未完成源码级独立重建与完整 Corresponding Source 校验，详见 [docs/DEPENDENCIES.md](docs/DEPENDENCIES.md)。在完成这些二进制的源码重建或对应源码核实前，请勿将本仓库构建的二进制产物视为已完全满足 GPLv3 / LGPLv2.1 公开分发义务。

---

## English Notice

This repository is an **unofficial, independently maintained fork** of [The-Fried-Fish/VoidLink-previously-moonlight-zwm](https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm) (forked from upstream `Integration` at commit `201ecd73`). This fork is **not affiliated with, authorized by, or endorsed by** the upstream VoidLink authors or the Moonlight project.

- **License & Copyright Attribution**:
  - This project remains licensed under the **GNU General Public License v3.0 (GPL-3.0)**; see [LICENSE.txt](LICENSE.txt).
  - All copyright notices and source headers of **Moonlight Game Streaming Project (moonlight-iOS)**, **True砖家 (True Zhuanjia) @ Bilibili**, and all upstream VoidLink / moonlight-iOS contributors are preserved intact.
- **Development Branch**:
  - Maintenance and custom changes in this fork live on the **`dev`** branch (unlike upstream's `Integration` branch).
- **Distribution Notice (Important)**:
  - GitHub Releases in this repository provide **self-built unsigned IPAs** generated via GitHub Actions (requiring self-signing or sideloading). They are **NOT** official App Store or TestFlight builds.
  - For official signed releases, please use upstream VoidLink's official App Store channel: [VoidLink on App Store](https://apps.apple.com/app/voidlink/id6747717070).
- **Changes Relative to Upstream** (full history in [CHANGELOG.md](CHANGELOG.md)):
  - **Optional Interactive Guides**: Added a version-independent global toggle **Show Interactive Guides Automatically** under `Settings > Others` (enabled by default, persisted in `UserDefaults`). Disabling it suppresses all automatic interactive guides and related side effects (such as gamepad overlay suppression), while preserving manual guide restart in the layout editor.
  - **Immediate Guide Termination**: Added an always-available **End Guide** action across all interactive onboarding modules (`HostCardOnboarding`, `StreamViewOnboarding`, `MagnifierOnboarding`, and `LayoutEditorOnboarding`) to exit immediately without waiting for countdowns or completing exercises/extra steps, with full cleanup of overlays, timers, display links, probes, and temporary states without disabling the global toggle.
  - **Built-in EasyTier Integration Removed**: Completely removed `Integrations/EasyTier/` (prebuilt Rust static archives, dynamic payload packaging scripts, Swift/ObjC integration, UI, camera permission, and EasyTier-only localization strings) to reduce binary footprint and licensing risk while keeping LAN discovery, direct IP/domain, USB wired streaming, and external system VPNs (Tailscale/Headscale/ZeroTier) intact. See [docs/UPSTREAM_SYNC.md](docs/UPSTREAM_SYNC.md).
  - **Unsigned IPA Build & Release CI**: Added a shared Xcode scheme (`VoidLink.xcscheme`) and updated `.github/workflows/build.yml` to a manual `workflow_dispatch` workflow (**Build & Release Unsigned IPA**) on `macos-26` / Xcode 26. Providing a version (e.g. `3.5.23`, `3.5.23.1`, or `3.5.23-cus.rc1`) builds an unsigned iOS/iPadOS `arm64` Release IPA, strips inherited signatures from prebuilt embedded frameworks, verifies no signatures, provisioning profiles, or EasyTier artifacts are present, bundles license notices, generates a SHA256 checksum, and publishes to GitHub Releases (no App Store or TestFlight distribution).
- **Compliance & Dependency Documentation**:
  - Change History: [CHANGELOG.md](CHANGELOG.md)
  - Third-Party Dependency & Prebuilt Binary Provenance Audit: [docs/DEPENDENCIES.md](docs/DEPENDENCIES.md)
  - Third-Party Licenses & Notices: [THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt) (and full texts in [licenses/](licenses/))
  - Upstream Sync Guide: [docs/UPSTREAM_SYNC.md](docs/UPSTREAM_SYNC.md)
  - > **Compliance Notice**: Several prebuilt binaries inherited from upstream (`libs/FFmpeg`, `libs/SDL2`, `libs/opus`, and the prebuilt SPM `OpenSSL.xcframework`) have not yet been rebuilt from source or fully verified for GPLv3 / LGPLv2.1 Corresponding Source completeness. See [docs/DEPENDENCIES.md](docs/DEPENDENCIES.md) for details; public binary redistribution should remain paused until those gaps are resolved.

---

# 上游项目信息（原仓库 README 保留内容） / Upstream Project Information (Preserved from Upstream README)

> 以下内容保留自上游项目 [The-Fried-Fish/VoidLink-previously-moonlight-zwm](https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm) 的说明，介绍原项目背景、官方 App Store 发行渠道、原开发者与上游贡献者。本 Fork 的最新代码位于本仓库 `dev` 分支，并非官方 App Store 版本。
>
> The section below is preserved from the upstream repository [The-Fried-Fish/VoidLink-previously-moonlight-zwm](https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm) for project attribution, official App Store links, and upstream contributors. Latest commits for this fork are on the `dev` branch, and releases here are unofficial unsigned builds.

## 上游官方 App Store 渠道 / Upstream Official App Store Channel
### [https://apps.apple.com/app/voidlink/id6747717070](https://apps.apple.com/cn/app/voidlink/id6747717070)

<br>

## 上游代码分支 / Upstream Coding Branch
- 上游项目代码提交在 [上游仓库](https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm) 的 `Integration` 分支；本 Fork 维护分支为 `dev`。
- Upstream coding commits live on the `Integration` branch of the [upstream repository](https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm); this fork is maintained on `dev`.

<br>

## 关于VoidLink. About VoidLink
- 本项目最初基于开源项目 [moonlight-iOS](https://github.com/moonlight-stream/moonlight-ios) fork 而来。在此基础上，True砖家（True Zhuanjia）@ Bilibili 及其他社区开发者对项目进行了大量重构、重新设计与功能扩展，包括全新的用户界面和显著增强的功能特性。<br>我们对 moonlight-iOS 开发者的开创性工作表示衷心感谢。 <br><br>
- VoidLink was originally forked from the open-source project [moonlight-iOS](https://github.com/moonlight-stream/moonlight-ios), but has since been extensively reworked, redesigned, and expanded by True砖家 (True Zhuanjia) @ Bilibili and other community developers. These contributions include a completely new user interface and significant enhancements to the application's functionality.<br>We gratefully acknowledge the foundational work of the moonlight-iOS developers.

<br>

## 上游 App Store 分发一次性收费声明 / Upstream Statement on One-Time App Store Distribution Fee
- 上游官方 VoidLink 的 App Store 安装费用用于覆盖通过 Apple 框架进行安全可靠应用分发的成本，同时也支持上游项目维护者进行持续的开发、维护，以及公众用户访问并下载官方签名版本。（说明：本非官方 Fork 不通过 App Store 分发，也不收取任何费用。）<br><br>
- The official upstream VoidLink App Store fee covers the cost of secure and trusted distribution using Apple's infrastructure, supporting ongoing upstream development, maintenance, and access to the official signed build. (Note: This unofficial fork is not distributed on the App Store and charges no fees.)

<br>

## 原项目开发者B站号 / Upstream Developer on Bilibili

如果你在用Bilibili，请关注原项目作者 `True砖家`，了解上游 VoidLink 的最新消息。<br>
If you are on Bilibili, follow upstream author `True砖家` for news on the upstream VoidLink project:<br>
https://b23.tv/A0F9v7n

<br>

## 贡献者 Contributors
[@TrueZhuangJia](https://github.com/TrueZhuangJia) <br>
[@All contributors from moonlight-iOS](https://github.com/moonlight-stream/moonlight-ios/graphs/contributors) <br>
[@stefanilijev97](https://github.com/stefanilijev97/stefanilijev97) <br>
[@Acaki](https://github.com/Acaki) <br>
[@seastwood](https://github.com/seastwood) <br>
[@Danos0100](https://github.com/Danos0100) <br>
[@xzzpig](https://github.com/xzzpig) <br>
[@King0fSpace](https://github.com/King0fSpace) <br>
