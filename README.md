# Fork 声明与许可证说明 / Fork Notice & Licensing

## 中文说明

> **使用与安装声明**
> 本仓库仅用于**个人定制开发与自用**，**不会**上架或分发至 App Store 或 TestFlight。
> 如需日常安装和使用 VoidLink，请移步原仓库的官方渠道购买下载，以支持原作者的持续开发与维护：
> - 上游仓库：[The-Fried-Fish/VoidLink-previously-moonlight-zwm](https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm)
> - 官方 App Store 渠道：[VoidLink on App Store](https://apps.apple.com/cn/app/voidlink/id6747717070)

本仓库是从上游项目 [The-Fried-Fish/VoidLink-previously-moonlight-zwm](https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm)（基于上游 `Integration` 分支提交 `201ecd73`）Fork 而来的**非官方个人维护版本**。本 Fork 与上游 VoidLink 作者及 Moonlight 项目之间**不存在官方合作、授权或背书关系**。

- **许可证与版权归属**：
  - 本项目继续遵循 **GNU General Public License v3.0（GPL-3.0）** 发布，完整许可文本见 [LICENSE.txt](LICENSE.txt)。
  - 完整保留 **Moonlight Game Streaming Project（moonlight-iOS）**、**True砖家（True Zhuanjia）@ Bilibili** 及所有上游 VoidLink / moonlight-iOS 贡献者的版权声明与源码版权头。
- **开发分支**：
  - 本 Fork 的自定义改动与维护工作在 **`dev`** 分支进行（不同于上游仓库的 `Integration` 分支）。
- **发行物性质（重要）**：
  - 本仓库仅供个人定制开发与自签测试使用，**不会**向 App Store 或 TestFlight 分发。GitHub Releases 仅作为个人构建归档提供 **Unsigned IPA（未签名安装包）**，并非官方发行版本。
  - 普通用户如需安装使用，请通过上游官方 App Store 渠道获取：[VoidLink on App Store](https://apps.apple.com/cn/app/voidlink/id6747717070)，以支持原作者。
- **相比上游的主要变更**（完整提交记录见 [CHANGELOG.md](CHANGELOG.md)）：
  - **可选的交互式教程引导**：在 `设置 > 其他` 新增「自动显示教程引导」（`Show Interactive Guides Automatically`）全局开关（默认开启，使用独立于 App 与引导版本的 `UserDefaults` Key 持久化），关闭后禁用所有自动触发的交互式教程引导及相关副作用（如串流手柄覆盖层抑制），同时保留布局编辑器手动重启教程入口。
  - **支持随时立即结束引导**：为所有交互式引导模块（主机卡片、串流边缘手势与屏幕控件、放大镜、布局编辑器）提供始终可用的即时「终止向导」（`End Guide`）入口，无需等待倒计时或完成练习/额外步骤，结束时完整清理遮罩、手势拦截、计时器、`CADisplayLink`、Probe 及临时控件状态，仅记录当前版本引导已结束，不影响全局开关。
  - **布局编辑器增强与交互重构**：
    - **网格与智能吸附**（`VoidLink/LayoutEditor/GridSnapEngine.swift`）：新增基于布局画布坐标系的可配置网格系统（显示网格与网格吸附独立开关、4/8/16/24/32/48/64pt 预设与自定义间距、中心/边缘/尺寸吸附、吸附距离阈值、滞回防抖、防高频触觉反馈），保留并统一组件间水平/垂直智能对齐辅助线，修改网格设置不改写已有组件位置。
    - **交互与撤销重构**（`WidgetSelectionController.swift`、`WidgetQuickActionBar.swift`、`LayoutUndoManager.swift`）：单击组件仅选中高亮（完全透明组件以虚线外框可见）不再自动弹出详细配置面板；单指拖动保留按下偏移；双指捏合围绕组件中心等比缩放并支持网格尺寸吸附；长按组件弹出自适应安全区与边缘的浮动快捷操作栏（撤销、删除、打开详细配置、背景透明度滑块），移除拖入垃圾桶删除方式；支持快速双击按 Z-Order 循环选择重叠组件而不改变实际层级；扩展为覆盖移动、缩放、透明度、删除、新增、配置编辑、层级与文件夹/批量操作的统一快照撤销栈。
  - **虚拟按键长按锁定与持续连点**（`VoidLink/Input/ButtonActivationController.swift`）：为按键类组件新增按 Profile 保存的长按锁定与持续连点配置（默认关闭）；串流时长按超出阈值后弹出边缘自适应的锁定/连点目标图标，拖入目标松手即可无缝进入持续按下或复用 `SafeTimer` 的持续连点（支持无限或指定次数），再次点击原组件直接解除/停止且不额外触发按键；通过 `VirtualInputStateManager` 对按钮/扳机/键鼠进行多来源引用计数管理，避免不同组件、锁定、连点、手势与实体手柄间互相误释放。
  - **自由摇杆模式、多指手势映射与统一触摸归属**（`TouchOwnershipManager.swift`、`FloatingJoystickController.swift`、`GestureMappingController.swift`）：
    - **统一触摸归属仲裁**：以单个 `UITouch` 为单位按「系统/UI > 有效组件 > 多指手势 > 自由摇杆 > 原有鼠标/原生触屏」优先级仲裁，并在断流、进后台、切 Profile、切触摸模式、进入编辑器、打开菜单、旋转与 `touchesCancelled` 时彻底释放虚拟输入与计时器，不影响实体手柄。
    - **自由摇杆模式**（按 `OSCProfile` 保存，默认关闭）：在触摸分发层将画布按可调归一化比例划分为左右摇杆区（编辑模式支持直接拖拽分界线），支持独立开关、半径、灵敏度、死区、X/Y 反转、固定/动态跟随原点、圆形限幅、触摸期指示器、可选双击 L3/R3 及陀螺仪混合；开启后运行时临时隐藏固定虚拟摇杆与触摸板类 Widget 并禁用空白区鼠标/原生触屏，关闭后完整恢复原有状态。
    - **多指手势映射**（按 `OSCProfile` 保存，默认未绑定）：支持双指/三指并排同时按下与下滑映射至手柄按键及模拟扳机（`LT`/`RT`），具备统一状态机处理错峰到达、2/3 指区分、按下与下滑前缀冲突及失败后保留原始起点回退，并与多指唤出软键盘等既有手势协调。
  - **移除内置 EasyTier 集成**：彻底移除 `Integrations/EasyTier/` 预编译 Rust 静态库、动态 Payload 打包脚本及全部业务/UI/相机权限/本地化集成，保留局域网发现、手动 IP/域名直连、USB 直连以及 Tailscale/Headscale/ZeroTier 等外部系统级虚拟网络支持。详见 [docs/UPSTREAM_SYNC.md](docs/UPSTREAM_SYNC.md)。
  - **重构 About 页面与自动化构建元数据体系**：移除原 About 页面中的上游发行主体、备案号、宣传文案及官方社区/QQ 群入口，明确展示 `Moonlight iOS → VoidLink → 当前 Fork` 来源关系、GPL-3.0 许可与非官方独立维护声明；新增 `BuildScripts/generate-app-metadata.py` 与 `VoidLink/About/` 模块，在本地 Xcode 构建与 CI 打包期间自动生成 `BuildMetadata/` 资源并内置完整许可证与更新日志，支持应用内离线查看项目源码、更新日志、贡献者与致谢、开源许可证、第三方依赖及完整 Release 版本/构建诊断信息（含一键复制与回退保护）。
  - **Unsigned IPA 自动构建与全源码依赖编译**：新增共享 Xcode Scheme（`VoidLink.xcscheme`）、原生依赖源码构建脚本 [BuildScripts/build-ios-deps.sh](BuildScripts/build-ios-deps.sh) 并调整 `.github/workflows/build.yml` 为手动触发工作流 **Build & Release Unsigned IPA**，支持版本号（如 `3.5.23`、`3.5.23.1`、`3.5.23-cus.rc1`）及 `discard_cache`（是否舍弃原生依赖构建缓存并重新从源码编译）参数，在 `macos-26` + Xcode 26 上从官方校验源码构建 FFmpeg 6.1.2、SDL2 2.32.10、Opus 1.4 与 OpenSSL 3.3.2，产出 iOS/iPadOS `arm64` Release 未签名 IPA，打包许可证声明并校验无签名/无描述文件/无 EasyTier 残留后发布至 GitHub Releases（不向 App Store / TestFlight 发布）。
- **合规文档与第三方依赖溯源**：
  - 修改记录：[CHANGELOG.md](CHANGELOG.md)
  - 第三方依赖与构建溯源审查：[docs/DEPENDENCIES.md](docs/DEPENDENCIES.md)
  - 第三方许可证与版权声明汇总：[THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt)（含 [licenses/](licenses/) 完整许可文本）
  - 上游同步维护说明：[docs/UPSTREAM_SYNC.md](docs/UPSTREAM_SYNC.md)
  - > **说明**：针对 iOS `arm64` CI Release 构建，CI 已改为从官方 SHA256 校验源码包构建 `FFmpeg`、`SDL2`、`Opus`、`OpenSSL` 四项原生依赖（支持 `actions/cache` 缓存复用与 `discard_cache` 强制重编）并移除预编译 SPM `OpenSSL-Package`；各平台构建覆盖范围、溯源状态及完整对应源码归档计划详见 [docs/DEPENDENCIES.md](docs/DEPENDENCIES.md)，历史预编译二进制审计见 [docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md](docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md)。

---

## English Notice

> **Usage & Installation Notice**
> This repository is maintained strictly for **personal customized development and self-use**, and will **never** be distributed on the App Store or TestFlight.
> If you would like to install and use VoidLink, please obtain it through the upstream project's official channel to support the original author's ongoing work:
> - Upstream Repository: [The-Fried-Fish/VoidLink-previously-moonlight-zwm](https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm)
> - Official App Store Channel: [VoidLink on App Store](https://apps.apple.com/app/voidlink/id6747717070)

This repository is an **unofficial, personally maintained fork** of [The-Fried-Fish/VoidLink-previously-moonlight-zwm](https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm) (forked from upstream `Integration` at commit `201ecd73`). This fork is **not affiliated with, authorized by, or endorsed by** the upstream VoidLink authors or the Moonlight project.

- **License & Copyright Attribution**:
  - This project remains licensed under the **GNU General Public License v3.0 (GPL-3.0)**; see [LICENSE.txt](LICENSE.txt).
  - All copyright notices and source headers of **Moonlight Game Streaming Project (moonlight-iOS)**, **True砖家 (True Zhuanjia) @ Bilibili**, and all upstream VoidLink / moonlight-iOS contributors are preserved intact.
- **Development Branch**:
  - Maintenance and custom changes in this fork live on the **`dev`** branch (unlike upstream's `Integration` branch).
- **Distribution Notice (Important)**:
  - This fork is solely for personal customized development and self-signed testing and will **not** be published to the App Store or TestFlight. Any GitHub Releases here are unofficial **self-built unsigned IPAs** archived for personal use.
  - To install VoidLink for everyday use and support the original author, please use the official upstream App Store channel: [VoidLink on App Store](https://apps.apple.com/app/voidlink/id6747717070).
- **Changes Relative to Upstream** (full history in [CHANGELOG.md](CHANGELOG.md)):
  - **Optional Interactive Guides**: Added a version-independent global toggle **Show Interactive Guides Automatically** under `Settings > Others` (enabled by default, persisted in `UserDefaults`). Disabling it suppresses all automatic interactive guides and related side effects (such as gamepad overlay suppression), while preserving manual guide restart in the layout editor.
  - **Immediate Guide Termination**: Added an always-available **End Guide** action across all interactive onboarding modules (`HostCardOnboarding`, `StreamViewOnboarding`, `MagnifierOnboarding`, and `LayoutEditorOnboarding`) to exit immediately without waiting for countdowns or completing exercises/extra steps, with full cleanup of overlays, timers, display links, probes, and temporary states without disabling the global toggle.
  - **Layout Editor Overhaul & Grid Snapping**:
    - **Configurable Grid & Smart Guidelines** (`VoidLink/LayoutEditor/GridSnapEngine.swift`): Canvas-relative grid overlay and snapping with independent visibility/snap toggles, 4/8/16/24/32/48/64pt presets plus custom spacing, center/edge/size snapping, adjustable snap threshold, hysteresis, debounced haptics, and unified horizontal/vertical smart alignment guidelines without mutating existing widget positions when settings change.
    - **Selection, Pinch Resize, Quick Action Bar, Overlap Cycling & Unified Undo** (`WidgetSelectionController.swift`, `WidgetQuickActionBar.swift`, `LayoutUndoManager.swift`): Single tap selects and highlights only (including dashed edit outlines for fully transparent widgets) without auto-opening the detail panel; drag preserves finger-to-center offset; two-finger pinch proportionally resizes around widget center with grid size snapping; long-press shows an edge- and safe-area-aware floating quick action bar (undo, delete without blocking confirmation, detail config, background opacity slider), replacing drag-to-trash; rapid double-tap cycles overlapping widgets in Z-order without altering layer order; snapshot-based unified undo covers move, resize, opacity, delete, add, config edits, Z-order, and folder/batch operations.
  - **Long-Press Lock, Continuous Auto-Tap & Multi-Source Input Ownership** (`VoidLink/Input/ButtonActivationController.swift`): Per-widget persisted long-press lock and continuous auto-tap (disabled by default, limited to press/release button widgets). Holding past the trigger threshold displays edge-aware drag targets to enter seamless sustained press (zero release gap) or `SafeTimer`-backed continuous tapping (infinite or fixed repeat count); tapping the widget again immediately cancels without firing an extra press. `VirtualInputStateManager` tracks reference-counted multi-source ownership across widgets, locks, auto-tap, gestures, and analog triggers without disturbing physical controllers.
  - **Floating Joystick Mode, Multi-Finger Gesture Mapping & Unified Touch Ownership** (`TouchOwnershipManager.swift`, `FloatingJoystickController.swift`, `GestureMappingController.swift`):
    - **Unified Touch Ownership**: Per-`UITouch` arbitration with `System/UI > Valid Widget > Multi-Finger Gesture > Floating Joystick > Mouse/Native Touch` priority and full cleanup of virtual inputs/timers on cancellation, disconnect, backgrounding, profile/mode switches, menus, editor entry, and rotation.
    - **Floating Joystick Mode** (per-`OSCProfile`, disabled by default): Handles unowned canvas touches directly in `StreamView` across configurable left/right split zones (draggable divider in edit mode), supporting independent enables, radii, sensitivity, deadzones, X/Y inversion, fixed or dynamic-follow origin, circular clamping, touch-active indicators, optional L3/R3 double-tap, gyro mixing, and non-destructive transient suppression of fixed virtual sticks, touchpad widgets, and blank-area mouse/native touch.
    - **Multi-Finger Gesture Mapping** (per-`OSCProfile`, unbound by default): Supports 2-finger and 3-finger side-by-side press and swipe-down mapped to gamepad buttons and analog triggers (`LT`/`RT`), with unified conflict disambiguation (2- vs 3-finger, press vs swipe-down prefix, dual-stick fallback preserving initial touch origins, and soft-keyboard tap suppression).
  - **Built-in EasyTier Integration Removed**: Completely removed `Integrations/EasyTier/` (prebuilt Rust static archives, dynamic payload packaging scripts, Swift/ObjC integration, UI, camera permission, and EasyTier-only localization strings) to reduce binary footprint and licensing risk while keeping LAN discovery, direct IP/domain, USB wired streaming, and external system VPNs (Tailscale/Headscale/ZeroTier) intact. See [docs/UPSTREAM_SYNC.md](docs/UPSTREAM_SYNC.md).
  - **Redesigned About Screen & Automated Build Metadata Pipeline**: Removed hardcoded upstream publisher/ICP strings, promotional slogans, and official community/QQ links from About while preserving all upstream copyrights and attributions. Added `BuildScripts/generate-app-metadata.py` and modular `VoidLink/About/` SwiftUI views to automatically generate and bundle `BuildMetadata/` (`AppMetadata.json`, `BuildInfo.json`, `Contributors.json`, `Dependencies.json`, `CHANGELOG.md`) and full license texts into the app bundle for offline inspection of project lineage (`Moonlight iOS → VoidLink → Current Fork`), full Release version, dependencies, contributors, licenses, and one-tap diagnostic copy.
  - **Unsigned IPA & Source-Built Native Dependencies CI**: Added a shared Xcode scheme (`VoidLink.xcscheme`), a pinned source build script ([BuildScripts/build-ios-deps.sh](BuildScripts/build-ios-deps.sh)), and updated `.github/workflows/build.yml` (**Build & Release Unsigned IPA**) on `macos-26` / Xcode 26. Providing a `version` (e.g. `3.5.23`, `3.5.23.1`, or `3.5.23-cus.rc1`) and optional `discard_cache` toggle builds FFmpeg 6.1.2, SDL2 2.32.10, Opus 1.4, and OpenSSL 3.3.2 from SHA256-verified official upstream source tarballs (cached with `actions/cache`), builds an unsigned iOS/iPadOS `arm64` Release IPA, bundles license notices, verifies no signatures, provisioning profiles, or EasyTier artifacts are present, generates a SHA256 checksum, and publishes to GitHub Releases (no App Store or TestFlight distribution).
- **Compliance & Dependency Documentation**:
  - Change History: [CHANGELOG.md](CHANGELOG.md)
  - Third-Party Dependency & Provenance Audit: [docs/DEPENDENCIES.md](docs/DEPENDENCIES.md)
  - Third-Party Licenses & Notices: [THIRD-PARTY-NOTICES.txt](THIRD-PARTY-NOTICES.txt) (and full texts in [licenses/](licenses/))
  - Upstream Sync Guide: [docs/UPSTREAM_SYNC.md](docs/UPSTREAM_SYNC.md)
  - > **Note**: For the iOS `arm64` CI Release IPA, CI builds `FFmpeg`, `SDL2`, `Opus`, and `OpenSSL` from SHA256-verified official upstream source archives (cached with `actions/cache` and rebuildable via `discard_cache`, replacing the prebuilt SPM `OpenSSL-Package` binary target). See [docs/DEPENDENCIES.md](docs/DEPENDENCIES.md) for per-platform coverage, provenance status, and local build requirements, and [docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md](docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md) for the historical prebuilt binary audit archive.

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
