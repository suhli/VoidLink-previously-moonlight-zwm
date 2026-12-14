# 上游同步维护说明 / Upstream Sync Maintenance Guide

本 fork 长期在 `dev` 分支维护，并按需从上游 `upstream/Integration` 合并更新。为降低二进制依赖、应用体积与许可证合规风险，本仓库已彻底移除 VoidLink 内置的 EasyTier 集成。

## 1. 移除的模块及原因

- **移除内容**：
  - `Integrations/EasyTier/` 整个目录（含预编译 `VoidLinkEasyTier.xcframework`、iOS 真机/模拟器两份 Rust 静态库 `libvoidlink_easytier.a`、C ABI Header、modulemap、manifest、`EasyTier-LICENSE.txt`、诊断头 `StreamDiagnostics.inc`、`embed-core-payload.sh` 及全部 EasyTier Swift 模块）。
  - Xcode 工程中 `Embed ET Payload` Build Phase、`VoidLinkEasyTier.xcframework` 引用、仅用于 EasyTier 的系统框架链接（`Security.framework`、`SystemConfiguration.framework`、`libresolv.tbd`）及 Debug 宏 `VOIDLINK_EASYTIER_PROBE=1`。
  - 仅用于扫描 EasyTier 配置二维码的相机权限 `NSCameraUsageDescription`（`Limelight-Info.plist` 及对应 `InfoPlist.strings`）。
  - 68 条 EasyTier 专属本地化文案（`VoidLink/Localization/Localizable.xcstrings`）。
- **移除原因**：
  1. **体积与二进制透明性**：预编译静态库在仓库中占用约 85 MB（其中 `ios-arm64/libvoidlink_easytier.a` 约 44.5 MB，打包为嵌入式 `VoidLinkEasyTierPayload.framework` 后显著增大 IPA 体积），且构建依赖黑盒预编译二进制。
  2. **许可证与合规风险**：减少第三方嵌入式二进制与跨许可证集成带来的审查负担。
  3. **可替代性**：Tailscale、Headscale、ZeroTier 等外部系统级虚拟网络以及原生局域网发现、公网/手动 IP、USB 直连已完整覆盖远程串流需求。

## 2. EasyTier 原先涉及的主要业务入口

- **应用生命周期与调试**：`VoidLink/AppDelegate.m`、`VoidLink/Utility/Logger.m`
- **主机数据模型与持久化**：`VoidLink/Database/TemporaryHost.h`、`VoidLink/Database/TemporaryHost.m`、`VoidLink/Database/DataManager.swift`
  - > **注意（Core Data 兼容）**：为保证升级后不破坏已有用户本地数据库，`VoidLink/Limelight.xcdatamodeld/VoidLink v1.0.xcdatamodel/contents` 中的可选属性 `virtualIP` 以及 `DataManager.swift` 中的历史迁移兼容项 `virtualIPAttribute` 均被刻意保留（但不再写入或读取）。合并上游时请继续保留该兼容字段。
- **主机发现与网络探测**：`VoidLink/Network/DiscoveryManager.h`、`VoidLink/Network/DiscoveryManager.m`、`VoidLink/Network/DiscoveryWorker.m`
- **HTTP / 主机信息 / 配对**：`VoidLink/Network/HttpManager.m`、`VoidLink/Network/ServerInfoResponse.m`、`VoidLink/Network/PairManager.m`
- **串流连接与隧道**：`VoidLink/Stream/StreamConfiguration.h`、`VoidLink/Stream/Connection.m`、`VoidLink/Stream/StreamManager.m`、`VoidLink/ViewControllers/StreamFrameViewController.m`
- **UI 与资源**：`VoidLink/ViewControllers/MainFrameViewController.m`、`VoidLink/ViewControllers/HostSettingsSwiftUI.swift`、`VoidLink/HostCardView.swift`、`VoidLink/Limelight-Info.plist`、`VoidLink/*.lproj/InfoPlist.strings`、`VoidLink/Localization/Localizable.xcstrings`
- **构建与 CI**：`VoidLink.xcodeproj/project.pbxproj`、`.github/workflows/build.yml`

## 3. 合并上游变更时需要重点检查的文件

执行 `git merge upstream/Integration` 后，以下文件最容易产生冲突或被上游重新引入 EasyTier 代码：

1. **`Integrations/EasyTier/`（新增/修改冲突）**
   - 直接删除整个目录：`git rm -rf Integrations/EasyTier`（不要保留任何预编译库或脚本）。
2. **`VoidLink.xcodeproj/project.pbxproj`**
   - 确保不重新引入 `VoidLinkEasyTier.xcframework`、`Embed ET Payload` Build Phase、`Integrations/EasyTier` PBXGroup、`VOIDLINK_EASYTIER_PROBE` 或 EasyTier 源文件引用。
   - 若上游新增了**非 EasyTier** 源文件（例如新的串流特性、UI 或工具类），需保留这些新增引用。
3. **网络与串流核心文件**
   - `VoidLink/Network/DiscoveryManager.{h,m}`、`DiscoveryWorker.m`、`HttpManager.m`、`ServerInfoResponse.m`、`PairManager.m`
   - `VoidLink/Stream/StreamConfiguration.h`、`Connection.m`、`StreamManager.m`、`ViewControllers/StreamFrameViewController.m`
   - 解决冲突时**拒绝所有 EasyTier 专属分支**，同时务必保留上游的非 EasyTier 修复以及以下现有功能：
     - 局域网发现、手动 IP/域名、公网/端口配置、Tailscale/ZeroTier 等系统 VPN
     - Sunshine / Sunshine-Foundation（含 `FoundationClipboardSession`）与 USB 直连（`USBStreamVideoChannel`）
     - `PublicUtils.swift` 中的 `VLHostDiscoveryTitleAnimator`（供 `MainFrameViewController` 使用）与 `hardwareModelName`
4. **UI、权限与本地化**
   - `VoidLink/ViewControllers/MainFrameViewController.m`、`HostSettingsSwiftUI.swift`、`HostCardView.swift`
   - `VoidLink/Limelight-Info.plist` 与 `VoidLink/*.lproj/InfoPlist.strings`：确认没有因为 EasyTier 重新带回 `NSCameraUsageDescription`（除非上游真的新增了其他需要相机的非 EasyTier 功能）。
   - `VoidLink/Localization/Localizable.xcstrings`：清理上游新增或恢复的 EasyTier 专属文案，同时保留本 fork 新增的自动教程引导开关文案。
5. **本 fork 自定义功能**
   - 确认 `VoidLink/Onboarding.swift` 及相关设置开关（`showInteractiveGuidesAutomatically`）和立即结束引导（`End Guide`）逻辑未被覆盖。
   - 确认 `.github/workflows/build.yml` 和 `VoidLink.xcodeproj/xcshareddata/xcschemes/VoidLink.xcscheme` 保持有效。

## 4. 确认上游更新未重新引入 EasyTier 的检查清单

每次合并上游完成后，在提交前运行以下命令验证：

```bash
# 1. 确认 Integrations/EasyTier 目录不存在
test ! -e Integrations/EasyTier && echo "OK: no Integrations/EasyTier"

# 2. 全仓库搜索 EasyTier 相关残留（仅允许出现在本说明文档、README 与 CI 反向拦截检查中）
git grep -niE 'easytier|vl_et_|ETPayload|Embed ET|VLDiscoveryProbe|VLEasyTier|VOIDLINK_EASYTIER' -- ':!docs/UPSTREAM_SYNC.md' ':!README.md' ':!.github/workflows/build.yml'

# 3. 检查 Xcode 工程与 Info.plist 未重新引入 EasyTier 或无用相机权限
git grep -nE 'VoidLinkEasyTier|Embed ET Payload|NSCameraUsageDescription' -- VoidLink.xcodeproj VoidLink/Limelight-Info.plist 'VoidLink/*.lproj/InfoPlist.strings'
```

在 macOS 或 GitHub Actions 构建完成后，CI（`.github/workflows/build.yml`）还会自动执行以下产物校验：

- 检查 `VoidLink.app` 中不存在任何 `*easytier*` 文件或 Framework；
- 检查 `otool -L VoidLink.app/VoidLink` 不链接任何 EasyTier 动态库；
- 检查最终 `VoidLink-<version>-unsigned.ipa` 的 `unzip -l` 列表不包含任何 `easytier` 条目。
