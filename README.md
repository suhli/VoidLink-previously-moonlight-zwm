# Fork 声明 / Fork Notice

本仓库是从上游项目 [The-Fried-Fish/VoidLink-previously-moonlight-zwm](https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm)（基于 `Integration` 分支）Fork 而来的独立维护版本。

- **开发分支**：当前自定义改动在 `dev` 分支维护，并会定期合并上游变更。
- **相比上游的主要变更**：
  - **可选的交互式教程引导**：在 `设置 > 其他` 新增「自动显示教程引导」（`Show Interactive Guides Automatically`）全局开关（默认开启，使用独立于 App 与引导版本的 `UserDefaults` Key 持久化），关闭后禁用所有自动触发的交互式教程引导及相关副作用（如串流手柄覆盖层抑制），同时保留布局编辑器手动重启教程入口。
  - **支持随时立即结束引导**：为所有交互式引导模块（主机卡片、串流边缘手势与屏幕控件、放大镜、布局编辑器）提供始终可用的即时「终止向导」（`End Guide`）入口，无需等待倒计时或完成练习/额外步骤，结束时完整清理遮罩、手势拦截、计时器、`CADisplayLink`、Probe 及临时控件状态，仅记录当前版本引导已结束，不影响全局开关。
  - **Unsigned IPA 自动构建与发布**：新增共享 Xcode Scheme（`VoidLink.xcscheme`）并调整 `.github/workflows/build.yml` 为手动触发工作流 **Build & Release Unsigned IPA**，输入版本号（如 `3.5.23` 或 `3.5.23.1`）即可在 `macos-26` + Xcode 26 上构建 iOS/iPadOS `arm64` Release 未签名 IPA，自动校验无签名/无描述文件且不包含 EasyTier 产物后生成 SHA256 并发布至 GitHub Releases（需用户自行签名或侧载安装，不向 App Store / TestFlight 发布）。
  - **移除内置 EasyTier 集成**：彻底移除 `Integrations/EasyTier/` 预编译 Rust 静态库、动态 Payload 打包脚本及全部业务/UI/相机权限/本地化集成，保留局域网发现、手动 IP/域名直连、USB 直连以及 Tailscale/Headscale/ZeroTier 等外部系统级虚拟网络支持。详见上游同步维护说明：[docs/UPSTREAM_SYNC.md](docs/UPSTREAM_SYNC.md)。

This repository is an independently maintained fork of [The-Fried-Fish/VoidLink-previously-moonlight-zwm](https://github.com/The-Fried-Fish/VoidLink-previously-moonlight-zwm) (based on the `Integration` branch).

- **Development Branch**: Custom changes are maintained on the `dev` branch, with upstream changes merged periodically.
- **Changes Relative to Upstream**:
  - **Optional Interactive Guides**: Added a version-independent global toggle **Show Interactive Guides Automatically** under `Settings > Others` (enabled by default, persisted in `UserDefaults`). Disabling it suppresses all automatic interactive guides and related side effects (such as gamepad overlay suppression), while preserving manual guide restart in the layout editor.
  - **Immediate Guide Termination**: Added an always-available **End Guide** action across all interactive onboarding modules (`HostCardOnboarding`, `StreamViewOnboarding`, `MagnifierOnboarding`, and `LayoutEditorOnboarding`) to exit immediately without waiting for countdowns or completing exercises/extra steps, with full cleanup of overlays, timers, display links, probes, and temporary states without disabling the global toggle.
  - **Unsigned IPA Build & Release CI**: Added a shared Xcode scheme (`VoidLink.xcscheme`) and updated `.github/workflows/build.yml` to a manual `workflow_dispatch` workflow (**Build & Release Unsigned IPA**) on `macos-26` / Xcode 26. Providing a version (e.g. `3.5.23` or `3.5.23.1`) builds an unsigned iOS/iPadOS `arm64` Release IPA, verifies no unexpected signatures, provisioning profiles, or EasyTier artifacts are present, generates a SHA256 checksum, and publishes both to GitHub Releases (self-signing/sideloading required; no App Store or TestFlight distribution).
  - **Built-in EasyTier Integration Removed**: Completely removed `Integrations/EasyTier/` (prebuilt Rust static archives, dynamic payload packaging scripts, Swift/ObjC integration, UI, camera permission, and EasyTier-only localization strings) to reduce binary footprint and licensing risk while keeping LAN discovery, direct IP/domain, USB wired streaming, and external system VPNs (Tailscale/Headscale/ZeroTier) intact. See [docs/UPSTREAM_SYNC.md](docs/UPSTREAM_SYNC.md) for upstream merge maintenance notes.

---

# VoidLink 已上架App Store.
# VoidLink is available on App Store
### [https://apps.apple.com/app/voidlink/id6747717070](https://apps.apple.com/cn/app/voidlink/id6747717070)

<br>

# 代码 Coding
- 代码提交在`Integration`分支。
- For latest coding commits, go to branch `Integration`.

<br>

# 关于VoidLink. About VoidLink
- 本项目最初基于开源项目 [moonlight-iOS] fork 而来。在此基础上，True砖家（True Zhuanjia）@ Bilibili 及其他社区开发者对项目进行了大量重构、重新设计与功能扩展，包括全新的用户界面和显著增强的功能特性。<br>我们对 moonlight-iOS 开发者的开创性工作表示衷心感谢。 <br><br>
- VoidLink was originally forked from the open-source project [moonlight-iOS], but has since been extensively reworked, redesigned, and expanded by True砖家 (True Zhuanjia) @ Bilibili and other community developers. These contributions include a completely new user interface and significant enhancements to the application's functionality.<br>We gratefully acknowledge the foundational work of the moonlight-iOS developers.

<br>

# App Store 分发一次性收费声明. 
# Statement on One-Time App Store Distribution Fee. 
- VoidLink 的 App Store 安装费用用于覆盖通过 Apple 框架进行安全可靠应用分发的成本。同时也支持项目维护者进行持续的开发、维护，以及公众用户访问并下载官方签名版本。感谢您对项目的支持，帮助我们持续改进和优化。<br><br>
- The App Store fee for VoidLink covers the cost of secure and trusted distribution using Apple's infrastructure. It supports ongoing development, maintenance, and access to the official signed build. Thank you for supporting the project and helping sustain ongoing improvements.  

 <br>

# 开发者B站号. Developer on Bilibili

如果你在用Bilibili， 请关注`True砖家`，了解该fork的最新消息。 <br>
If you are on Bilibili, subscribe `True砖家` to get the latest news of this fork: <br>
https://b23.tv/A0F9v7n

<br>

# 贡献者 Contributors
[@TrueZhuangJia](https://github.com/TrueZhuangJia) <br>
[@All contributors from moonlight-iOS](https://github.com/moonlight-stream/moonlight-ios/graphs/contributors) <br>
[@stefanilijev97](https://github.com/stefanilijev97/stefanilijev97) <br>
[@Acaki](https://github.com/Acaki) <br>
[@seastwood](https://github.com/seastwood) <br>
[@Danos0100](https://github.com/Danos0100) <br>
[@xzzpig](https://github.com/xzzpig) <br>
[@King0fSpace](https://github.com/King0fSpace) <br>
