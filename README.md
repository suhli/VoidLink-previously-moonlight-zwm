# Fork 声明与许可证说明 / Fork Notice & Licensing

## 中文说明

> **使用与安装声明**
> 本仓库仅用于**个人定制开发与自用**，**不会**上架或分发至 App Store 或 TestFlight。
> 如需日常安装和使用 VoidLink，请移步原仓库的官方渠道购买下载，以支持原作者的持续开发与维护：
> - 上游仓库：[The-Fried-Fish/VoidLink-previously-moonlight-zwm](https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm)
> - 官方 App Store 渠道：[VoidLink on App Store](https://apps.apple.com/cn/app/voidlink/id6747717070)

本仓库是从上游项目 [The-Fried-Fish/VoidLink-previously-moonlight-zwm](https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm)（基于上游 `Integration` 分支提交 `201ecd73`）Fork 而来的**非官方个人维护版本**（演进关系：`Moonlight iOS → VoidLink → 当前 Fork`）。本 Fork 与上游 VoidLink 作者及 Moonlight 项目之间**不存在官方合作、授权或背书关系**。

- **开发分支与发行性质**：
  - 本 Fork 在 **`dev`** 分支独立维护（不同于上游的 `Integration` 分支）。
  - GitHub Releases 仅作为个人构建归档提供 **Unsigned IPA（未签名 iOS/iPadOS `arm64` 安装包）**，不包含签名或描述文件，亦不向 App Store / TestFlight 发布。
- **许可证与版权归属**：
  - 本项目遵循 **GNU General Public License v3.0（GPL-3.0）**，完整原文见 [LICENSE.txt](LICENSE.txt)。
  - 完整保留 **Moonlight Game Streaming Project（moonlight-iOS）**、**True砖家（True Zhuanjia）@ Bilibili** 及所有上游 VoidLink / moonlight-iOS 贡献者的版权声明与源码版权头。
- **相比上游的主要特性**（完整发布记录与提交明细见 [CHANGELOG.md](CHANGELOG.md)）：
  - **可选交互式引导与即时终止**：在 `设置 > 其他` 提供独立全局开关控制自动引导，所有引导模块均支持随时立即「终止向导（`End Guide`）」。
  - **布局编辑器重构**：新增画布网格与智能对齐吸附、单击仅高亮、双指捏合等比缩放、长按浮动快捷栏、快速双击重叠组件循环选择、统一快照撤销栈与延迟嵌入保存确认。
  - **批量添加与分组**（开发中，待 iOS 验证）：可从 Xbox、NS 或肩键预设开始，也可将不同类型的控件编为一组。控件仍可独立编辑。布局会保存分组关系和最终位置、尺寸、角度。菱形、斜线、镜像等排列工具仅在编辑时联动。
  - **虚拟控制与触控仲裁增强**：新增按键长按锁定与持续连点、多来源虚拟输入引用计数管理、按 Profile 保存的自由摇杆模式与 2/3 指手势映射，以及统一单指触摸归属仲裁与全场景输入清理。
  - **移除内置 EasyTier 集成**：彻底删除 `Integrations/EasyTier/` 预编译二进制、集成代码与专属相机权限，保留局域网发现、手动 IP/域名、USB 直连及外部系统 VPN（Tailscale/Headscale/ZeroTier）支持。
  - **独立 About 页面与自动化构建元数据**：移除上游官方发行主体、备案号与社区入口，构建期自动生成离线 `BuildMetadata/` 并打包完整许可证文本，支持查看完整 Release 版本、依赖信息与一键复制诊断摘要。
  - **统一日志与运行时诊断系统**：替换旧版 Release 编译移除的 `NSLog` 宏，提供零第三方依赖的异步分级日志、按模块动态开关、串流性能指标采样、敏感信息脱敏、应用内实时/历史日志查看器及一键导出 `VoidLink-Diagnostics-*.zip` 诊断报告（入口位于 `设置 > 其他 > 日志与诊断` 与串流工具箱）。
  - **iOS `arm64` & Simulator 源码构建、自动化 XCTest 与 Unsigned IPA 流水线**：通过 [BuildScripts/build-ios-deps.sh](BuildScripts/build-ios-deps.sh) 从官方 SHA256 校验源码包隔离构建 `iphoneos` 与 `iphonesimulator` `arm64` 所需的 `FFmpeg`、`SDL2`、`Opus` 与 `OpenSSL`；`.github/workflows/test.yml` 自动执行静态/Python 检查与 iOS Simulator `VoidLinkTests`，`.github/workflows/build.yml` 手动触发产出经校验的 Unsigned IPA。
- **构建、测试与合规文档入口**：
  - 构建指南（本地构建、CI、平台支持与限制）：[docs/BUILD.md](docs/BUILD.md)
  - 第三方依赖与构建溯源权威文档：[docs/DEPENDENCIES.md](docs/DEPENDENCIES.md)（历史预编译审计见 [docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md](docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md)）
  - 测试与验证指南：[docs/TESTING.md](docs/TESTING.md)
  - 日志与运行时诊断参考：[docs/DIAGNOSTICS.md](docs/DIAGNOSTICS.md)、[docs/LOGGING_GUIDELINES.md](docs/LOGGING_GUIDELINES.md)
  - 变更日志与发布记录：[CHANGELOG.md](CHANGELOG.md)
  - 上游选择性 Backport 维护说明：[docs/UPSTREAM_SYNC.md](docs/UPSTREAM_SYNC.md)
  - 第三方版权与许可证声明：[THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt)、[LICENSE.txt](LICENSE.txt)、[licenses/](licenses/)

---

## English Notice

> **Usage & Installation Notice**
> This repository is maintained strictly for **personal customized development and self-use**, and will **never** be distributed on the App Store or TestFlight.
> If you would like to install and use VoidLink, please obtain it through the upstream project's official channel to support the original author's ongoing work:
> - Upstream Repository: [The-Fried-Fish/VoidLink-previously-moonlight-zwm](https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm)
> - Official App Store Channel: [VoidLink on App Store](https://apps.apple.com/app/voidlink/id6747717070)

This repository is an **unofficial, personally maintained fork** of [The-Fried-Fish/VoidLink-previously-moonlight-zwm](https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm) (forked from upstream `Integration` at commit `201ecd73`; lineage: `Moonlight iOS → VoidLink → Current Fork`). This fork is **not affiliated with, authorized by, or endorsed by** the upstream VoidLink authors or the Moonlight project.

- **Development Branch & Distribution**:
  - Maintenance and custom changes live on the **`dev`** branch (unlike upstream's `Integration` branch).
  - GitHub Releases archive unofficial **unsigned iOS/iPadOS `arm64` IPAs** for personal self-signed testing only, with no App Store or TestFlight distribution.
- **License & Copyright Attribution**:
  - Licensed under the **GNU General Public License v3.0 (GPL-3.0)**; see [LICENSE.txt](LICENSE.txt).
  - All copyright notices and source headers of **Moonlight Game Streaming Project (moonlight-iOS)**, **True砖家 (True Zhuanjia) @ Bilibili**, and all upstream VoidLink / moonlight-iOS contributors are preserved intact.
- **Key Changes Relative to Upstream** (full release history and commit log in [CHANGELOG.md](CHANGELOG.md)):
  - **Optional Interactive Guides & Immediate Termination**: Global toggle under `Settings > Others` to suppress automatic onboarding plus an always-available **End Guide** action across all guide modules.
  - **Layout Editor Overhaul**: Configurable canvas grid and smart guidelines, tap-to-select highlighting, two-finger center pinch resize, long-press floating quick action bar, double-tap overlap Z-order cycling, unified snapshot undo stack, and deferred default-layout embedding confirmation.
  - **Batch creation and groups** (in development, pending iOS verification). Start with Xbox, Nintendo Switch or shoulder presets, or group different control types. Each control remains editable. Profiles retain group membership and final positions, sizes and angles. Diamond, angled-line and mirror arrangements link controls only during editing.
  - **Virtual Controls & Unified Touch Arbitration**: Per-button long-press lock and continuous auto-tap, reference-counted multi-source virtual input ownership, per-profile Floating Joystick mode and 2/3-finger gesture mapping, unified per-`UITouch` arbitration, and full virtual input cleanup.
  - **Built-in EasyTier Integration Removed**: Completely removed `Integrations/EasyTier/` prebuilt archives, integration code, and EasyTier-only camera permissions while keeping LAN discovery, manual IP/domain, USB wired streaming, and external system VPNs (Tailscale/Headscale/ZeroTier) intact.
  - **Independent About Screen & Automated Build Metadata**: Removed upstream publisher/ICP strings and community links; automatically generates offline `BuildMetadata/` and bundles full license texts during builds with full release version display, dependency visibility, and one-tap diagnostic copy.
  - **Unified Logging & Runtime Diagnostics**: Replaced Release-stripped `NSLog` macros with a zero-dependency asynchronous structured logger supporting runtime per-module level overrides, streaming metrics sampling, privacy redaction, an in-app live/history log viewer, and one-tap `VoidLink-Diagnostics-*.zip` export (`Settings > Others > Logs & Diagnostics` and the in-stream toolbox).
  - **iOS `arm64` & Simulator Source Builds, Automated XCTest & Unsigned IPA Pipeline**: [BuildScripts/build-ios-deps.sh](BuildScripts/build-ios-deps.sh) builds platform-isolated `FFmpeg`, `SDL2`, `Opus`, and `OpenSSL` from SHA256-verified official archives for both `iphoneos` and `iphonesimulator` `arm64`; `.github/workflows/test.yml` runs static/Python checks and iOS Simulator `VoidLinkTests`, while `.github/workflows/build.yml` packages verified unsigned IPAs on demand.
- **Build, Testing & Compliance Documentation**:
  - Build Guide (local, CI, platform coverage & limitations): [docs/BUILD.md](docs/BUILD.md)
  - Third-Party Dependencies & Provenance Authority: [docs/DEPENDENCIES.md](docs/DEPENDENCIES.md) (historical prebuilt audit in [docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md](docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md))
  - Testing & Verification Guide: [docs/TESTING.md](docs/TESTING.md)
  - Logging & Runtime Diagnostics Reference: [docs/DIAGNOSTICS.md](docs/DIAGNOSTICS.md), [docs/LOGGING_GUIDELINES.md](docs/LOGGING_GUIDELINES.md)
  - Changelog & Release History: [CHANGELOG.md](CHANGELOG.md)
  - Upstream Selective Backport Guide: [docs/UPSTREAM_SYNC.md](docs/UPSTREAM_SYNC.md)
  - Third-Party Notices & Licenses: [THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt), [LICENSE.txt](LICENSE.txt), [licenses/](licenses/)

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
