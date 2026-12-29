# 上游同步维护说明 / Upstream Sync Maintenance Guide

本 fork 长期在 `dev` 分支独立维护，上游代码来源为 `upstream/Integration`（而非默认 README 分支）。为保持本 fork 架构完整性、降低合并冲突并避免二进制依赖与许可证合规风险，自 `2026-12-15` 起，**本仓库正式采用「选择性 Backport（Selective Backport）」策略**替代早期整分支 `git merge upstream/Integration` 方式。

> **长期增量维护快捷指令**
> 后续执行增量同步时，仅需给出如下指令即可依据本文档自包含完成全流程：
> 「获取 `upstream/Integration` 最新代码，按照 `docs/UPSTREAM_SYNC.md` 执行增量 Backport。」

---

## 1. 长期同步策略与标准操作流程（SOP）

### 1.1 基本原则

- **严禁整分支 Merge / Rebase / 批量 Cherry-pick**：不得直接对 `upstream/Integration` 执行整体 `git merge`、`git rebase` 或无差别批量 `git cherry-pick`。
- **不得伪造合并历史**：不得使用 `git merge -s ours`、空 Merge 提交或改写祖先关系的方式将实际未合入的上游提交标记为已合并；不得修改 `upstream` remote 配置。
- **语义移植优先于机械覆盖**：优先移植语义清晰、边界明确的独立修复；若同一上游提交混合了需要吸收和需要拒绝的变更，进行细粒度代码级移植；若与本地架构冲突，理解其根因后基于本地架构做等价适配实现。
- **禁止不必要的大规模重构与版本联动**：同步不自动调整版本号、不创建 Release、不自动推送远端、不覆盖或丢弃本地已有未提交修改。
- **可追溯性**：每个实际移植或适配的本地 Commit 必须在提交信息中注明完整 40 位上游来源 SHA（`Upstream-Commit: <full-sha>`），一项修复涉及多个上游提交时逐行列出。
- **严格区分两个概念**：
  1. **已审查的上游 HEAD（Last Reviewed Upstream HEAD）**：表示同步审查已推进到该提交，**不等于**该提交之前的全部上游变更都已合入。
  2. **已实际移植的上游提交（Applied / Backported Commits）**：仅指同步历史中标记为 `backported` 或 `adapted` 的具体提交或其细分变更。

### 1.2 增量 Backport 标准流程（8 步）

1. **阅读维护文档与历史记录**：完整阅读 `docs/UPSTREAM_SYNC.md`、`docs/DEPENDENCIES.md`、`CHANGELOG.md`、`README.md`，定位最近一次同步的「已审查上游 HEAD」与所有 `deferred` 待复查项。
2. **确认工作区并获取上游代码**：
   - 确认当前分支为 `dev`，保留已有未提交修改（不得丢弃或覆盖）。
   - 执行 `git fetch upstream --tags`（使用本地已配置的 `upstream` remote，不依赖 GitHub 网页/API）。
3. **识别增量提交范围**：
   - 使用 `git rev-parse HEAD`、`git rev-parse upstream/Integration`、`git merge-base HEAD upstream/Integration` 确认分支状态。
   - 优先检查 `<上一次已审查的上游 HEAD>..upstream/Integration` 区间内的新增提交，同时复查历史记录中的 `deferred` 项目。
   - 若上游发生历史重写（force-push / rebase 导致上一次已审查 HEAD 不再是 `upstream/Integration` 的祖先），先运行 `BASE=$(git merge-base HEAD upstream/Integration)`，再以 `git log "${BASE}..upstream/Integration"`（或直接使用 `git log HEAD..upstream/Integration`）结合历史记录重新核对提交范围。
4. **逐项审查与分类**：使用 `git log`、`git show`、`git diff` 逐个分析上游提交，按统一状态分类（同一提交含多项独立变更时可细分记录）：
   - `backported`：已直接移植。
   - `adapted`：结合本地架构进行了等价适配实现。
   - `already-equivalent`：本地已存在等价或更完善的实现，无需重复移植。
   - `skipped`：明确不合入（如 EasyTier、新版 Onboarding 重启、二进制模板、与本地 CI/品牌冲突项）。
   - `deferred`：暂缓处理，留待后续周期重新评估。
5. **实施选择性移植与本地化合并**：
   - 针对 `backported` / `adapted` 项目实施最小范围修改，避免大文件整块覆盖。
   - 本地化更新不得整文件覆盖 `Localizable.xcstrings`；须通过结构化 JSON 解析，仅合并适用于当前已有功能的词条，不恢复已删除的 EasyTier 文案，保留本 fork 新增功能文案；若新增语言资源，同步核查 `VoidLink.xcodeproj/project.pbxproj` 的 `knownRegions` 与资源引用。
6. **核查本地独立功能与兼容性保护**：对照本文档第 2、3 节逐项核验，确认未破坏自由摇杆、触摸归属、手势映射、长按锁定/连点、布局编辑器、可选引导、Core Data `virtualIP` 迁移及源码依赖构建体系。
7. **验证与回归测试**：执行本文档第 5 节的静态检查、Swift/ObjC 桥接核查、JSON/Xcode 工程检查、EasyTier 防回退清单，补充必要回归测试并在支持环境下运行 XCTest 与 iOS / unsigned IPA 构建（环境不支持的项目须如实记录未执行及原因，严禁将未执行项标为通过）。
8. **逻辑拆分提交并更新文档**：按「独立修复与适配 / 本地化合并 / 回归测试 / 维护文档与日志」拆分提交，更新本文档第 6 节的 Backport 同步历史与 `CHANGELOG.md`。

---

## 2. 本地独立功能保护清单与架构约束

本 fork 基于 `upstream/Integration` 提交 `201ecd73b157145b369196c8aaadacc7207eb374` 演进，已在 `dev` 上建立以下独立模块与长期架构约束，任何上游 Backport 均不得导致回退：

### 2.1 输入系统与串流控制

| 模块 / 能力 | 关键文件 | 必须保护的约束与行为 |
| --- | --- | --- |
| **统一触摸归属仲裁** | `VoidLink/Input/TouchOwnershipManager.swift`、`VoidLink/Input/StreamView.m` | 维持按单个 `UITouch` 仲裁的优先级：`System/UI > 有效组件 > 多指手势 > 自由摇杆 > 原有鼠标/原生触屏`。 |
| **自由摇杆模式** | `VoidLink/Input/FloatingJoystickController.swift`、`VoidLink/Input/CustomOSC/OSCProfile.{h,m}`、`VoidLink/Input/StreamView.m` | 按 `OSCProfile` 持久化（默认关闭）；支持可调分界线、左右独立配置、动态/固定原点、圆形限幅、L3/R3 双击与陀螺仪混合；**开启时非破坏性抑制固定虚拟摇杆/触摸板 Widget 与空白区鼠标/原生触屏**，折叠/展开文件夹不得意外解除已抑制组件（通过 `isSuppressedByFloatingJoystick` 与 `FoldedWidgetInteractionPolicy` 协同保护）。 |
| **多指手势映射** | `VoidLink/Input/GestureMappingController.swift`、`VoidLink/Input/StreamView.m` | 按 `OSCProfile` 持久化（`gestureMappingConfigData`，`OSCProfilesManager.profileCodingClasses` 必须保留 `NSData.self`）；支持 2/3 指并排按下与下滑映射，保持与软键盘呼出（`CustomTapGestureRecognizer`）及双摇杆回退的冲突消歧。 |
| **长按锁定、持续连点与多源虚拟输入管理** | `VoidLink/Input/ButtonActivationController.swift`、`VoidLink/Input/CustomOSC/OnScreenButtonState.{h,m}`、`VoidLink/Input/OnScreenWidgetView.swift` | `VirtualInputStateManager` 对按键/扳机/键鼠实行多来源引用计数，防止不同组件/锁定/连点/手势误释放且不干扰实体手柄；折叠/隐藏/移除/模式切换时须通过 `releaseActiveStreamingInputState()` 彻底释放激活状态与虚拟输入。 |
| **全局虚拟输入与触摸重置** | `VoidLink/Input/StreamView.{h,m}`、`VoidLink/ViewControllers/StreamFrameViewController.m` | 保留 `StreamView.resetTouchAndVirtualInputState`（联动 `VirtualInputCleanupBridge`、`OnScreenWidgetView.releaseAllActiveStreamingInputStates`、`GestureMappingController`、`TouchOwnershipManager`、`FloatingJoystickController`、`RelativeTouchHandler`）在断流、后台、切换模式/配置、打开工具箱/编辑器、旋转与 `touchesCancelled` 时的全量清理。 |

### 2.2 布局编辑器与配置管理

合并上游布局修改时，检查 `WidgetPickerView` 的批量创建入口仅供布局编辑器使用。保留 `LayoutArrangement`、`LayoutArrangementPanel` 和 `LayoutGroupActionBar` 的临时预览与单次撤销语义。自定义控件和旧版图层都通过 `OnScreenButtonState` 保存可选的 `layoutGroupID` 和默认值为零的 `layoutRotationDegrees`。分组独立于文件夹层级，不可嵌套。框选范围、排列顺序和镜像配对不得写入配置或改变串流时的按键映射。

| 模块 / 能力 | 关键文件 | 必须保护的约束与行为 |
| --- | --- | --- |
| **可配置网格与统一对齐辅助线** | `VoidLink/LayoutEditor/GridSnapEngine.swift`、`VoidLink/Input/CustomOSC/LayoutOnScreenControls.{h,m}`、`LayoutOnScreenControlsViewController.swift` | 保持画布相对坐标系网格叠加、中心/边缘/尺寸吸附、滞回防抖、触觉防高频、保留初始按下偏移以及不自动改写已有组件位置。 |
| **交互重构与统一撤销** | `VoidLink/LayoutEditor/WidgetSelectionController.swift`、`VoidLink/LayoutEditor/WidgetQuickActionBar.swift`、`VoidLink/LayoutEditor/LayoutUndoManager.swift`、`LayoutOnScreenControlsViewController.swift` | 保持单击仅选中高亮（透明组件虚线框）、双指中心等比缩放、快速双击按 Z-Order 循环重叠组件、长按浮动快捷栏（撤销/无阻断删除/详细配置/背景透明度滑块，移除拖入垃圾桶主删除流）与全量快照撤销栈。 |
| **延迟嵌入持久化与保存确认** | `VoidLink/ViewControllers/CustomOSCViewControl/LayoutOnScreenControlsViewController.swift` | 保持 `LayoutSaveConfirmationState` 与代次保护：切换 `embedWithDefaultLayout` 仅修改临时状态，点击确认后才持久化；取消/切配置/退出/保存失败均不产生副作用。 |
| **稳定标识配置选择** | `VoidLink/Input/CustomOSC/OSCProfilesManager.swift` | 保持 `OSCProfileSelectionResolver`：模板更新、删除、重排或索引越界时优先按稳定配置名保留当前选中项，安全回退至有效索引或 `Default`，避免强切索引 0 或越界崩溃。 |

### 2.3 交互式操作引导

- **核心文件**：`VoidLink/Onboarding.swift`、`VoidLink/Database/TemporarySettings.swift`、`VoidLink/ViewControllers/SettingsSwiftUI.swift`、`VoidLink/HostCardView.swift`、`VoidLink/ViewControllers/StreamFrameViewController.m`、`LayoutOnScreenControlsViewController.swift`。
- **必须保护**：
  - `Settings > Others` 中的 `showInteractiveGuidesAutomatically` 全局开关（独立于 App 与引导版本的 `UserDefaults` Key，默认开启；关闭后抑制所有自动触发引导及手柄覆盖层抑制等副作用）。
  - 所有引导模块始终可用的即时「终止向导 / `End Guide`」能力（无强制倒计时、无强制完成练习），结束时完整清理遮罩、计时器、`CADisplayLink`、Probe 与临时状态，且不关闭全局开关。
  - 保留布局编辑器手动重启教程入口与已有用户引导完成状态。
- **明确拒绝**：不引入上游新版强制引导、强制等待或默认模板内嵌的 `=restartOnboarding` 引导重启按钮及重启流。

### 2.4 网络、串流与数据兼容

- **彻底移除 EasyTier**（详见第 3 节），严禁以任何形式重新引入。
- **必须保留的网络与串流能力**：
  - 局域网发现、手动 IP/域名直连、公网与端口配置；
  - Tailscale、Headscale、ZeroTier 等外部系统级虚拟网络兼容；
  - Sunshine / Sunshine-Foundation 特性（含 `FoundationClipboardSession`）；
  - USB 有线直连（`USBStreamVideoChannel`）；
  - `PublicUtils.swift` 中的 `VLHostDiscoveryTitleAnimator`（供 `MainFrameViewController` 使用）与 `hardwareModelName`。
- **自动化测试与日志策略门禁**：
  - `VoidLink.xcodeproj` 的正式 `VoidLinkTests` Target、`VoidLink.xcscheme` `<Testables>`、`.github/workflows/test.yml` 及 `BuildScripts/build-ios-deps.sh` 的 `--platform iphonesimulator` 平台隔离机制由本 Fork 独立维护；未来上游 Backport 不得破坏 `VoidLinkTests`、重新引入未迁移的第一方 `NSLog`/`print` 或弱化 `BuildScripts/check-logging-policy.py`。
- **Core Data 历史兼容约束（不可破坏）**：
  - `VoidLink/Limelight.xcdatamodeld/VoidLink v1.0.xcdatamodel/contents` 中的可选属性 `virtualIP` 与 `VoidLink/Database/DataManager.swift` 中的历史迁移兼容项 `virtualIPAttribute` **必须继续保留**（不读取、不写入），确保已有用户升级后不破坏本地数据库。

### 2.5 About 页面、项目归属与构建元数据体系（本 Fork 独立维护）

- **核心文件**：`VoidLink/AboutView.swift`、`VoidLink/AboutViewController.swift`、`VoidLink/About/{AppMetadataModels,AppMetadataLoader,AboutComponents,AboutDetailViews}.swift`、`BuildScripts/app-metadata-static.json`、`BuildScripts/generate-app-metadata.py`、`BuildScripts/tests/test_generate_app_metadata.py`、`VoidLinkTests/AppMetadataTests.swift`。
- **必须保护**：
  - About 页面及项目归属信息由当前 Fork **完全独立维护**，明确标识非官方个人 Fork 身份、`Moonlight iOS → VoidLink → 当前 Fork` 来源关系、GPL-3.0 许可及 Moonlight / VoidLink 原作者版权归属。
  - 保留统一 `BuildMetadata/` 生成与打包流程（Xcode `Generate App Metadata & Licenses` Run Script Build Phase + CI 完整 Release 版本注入与 `--verify-bundle` 产物校验），不得将每次构建生成的动态元数据提交到 Git 工作区。
- **明确拒绝（未来 Backport 严禁恢复）**：
  - 上游官方公司名称（如 `福州创图信息技术有限公司`）、ICP 备案号（如 `闽ICP备17012590号-3A`）、原官方发行宣传文案以及 About 页面内的官方社区、QQ 群、推广或捐赠入口。

### 2.6 构建、依赖、合规与发布体系

- **iOS `arm64` CI 原生依赖源码构建**：保留 `BuildScripts/build-ios-deps.sh`（从官方 SHA256 校验源码包构建 `FFmpeg 6.1.2`、`SDL2 2.32.10`、`Opus 1.4`、`OpenSSL 3.3.2`，支持 CI 缓存与 `discard_cache` 强制重编）及 `VoidLink.xcodeproj` / `moonlight-common.xcodeproj` / `Package.resolved` 中移除预编译 SPM `OpenSSL-Package` 的配置（详见 `docs/DEPENDENCIES.md`）。
- **CI 与未签名 IPA 发布**：保留 `.github/workflows/build.yml`（手动指定版本号含 SemVer prerelease、`discard_cache` 缓存开关、剥离嵌入式框架签名、打包 `LICENSE.txt` / `THIRD-PARTY-NOTICES.txt` / `licenses/`、EasyTier 产物强制拦截与 unsigned 校验）及共享 Scheme `VoidLink.xcodeproj/xcshareddata/xcschemes/VoidLink.xcscheme`。
- **回归单元测试**：保留并持续维护 `VoidLinkTests/` 下全部 UI 无关 XCTest 套件。

### 2.7 明确默认跳过项

- EasyTier 及其依赖、构建阶段、相机权限（`NSCameraUsageDescription` / `*.lproj/InfoPlist.strings`）与本地化文案。
- 上游 About 页面改动中包含的官方公司名称、ICP 备案号、宣传文案、社区/QQ 群及商业推广入口。
- 上游新版 Onboarding 及引导重启机制。
- 上游默认控件二进制模板（`VoidLink/PresetConfigs/widgetTemplates*.bin`）及其强制刷新 token（`widgetProfileUpdatedKey`），除非明确确认包含必要修复且不破坏本地配置兼容。
- 与本地 CI、源码依赖构建、签名及 unsigned IPA 发布体系冲突的改动。
- 上游版本号、App Store / TestFlight 品牌与分发标识变更。

---

## 3. EasyTier 移除记录与历史集成入口

为降低二进制依赖、应用体积与许可证合规风险，本仓库已于 `2026-12-14`（提交 `c011f2db`）彻底移除内置 EasyTier 集成：

- **已移除内容**：
  - `Integrations/EasyTier/` 整个目录（预编译 `VoidLinkEasyTier.xcframework`、约 85 MB Rust 静态库 `libvoidlink_easytier.a`、C ABI Header、modulemap、manifest、`EasyTier-LICENSE.txt`、`StreamDiagnostics.inc`、`embed-core-payload.sh` 及全部 EasyTier Swift 模块）。
  - Xcode 工程中 `Embed ET Payload` Build Phase、`VoidLinkEasyTier.xcframework` 引用、仅用于 EasyTier 的系统框架链接（`Security.framework`、`SystemConfiguration.framework`、`libresolv.tbd`）及 `VOIDLINK_EASYTIER_PROBE=1`。
  - 仅用于扫描 EasyTier 二维码的相机权限 `NSCameraUsageDescription`（`Limelight-Info.plist` 及对应 `InfoPlist.strings`，含后续上游新增的 `ja.lproj/InfoPlist.strings`）。
  - 68 条 EasyTier 专属本地化文案（`VoidLink/Localization/Localizable.xcstrings`）。
- **原业务入口（审查上游补丁时须重点防范回流）**：
  - 生命周期与日志：`VoidLink/AppDelegate.m`、`VoidLink/Utility/Logger.m`
  - 主机模型与数据库：`VoidLink/Database/TemporaryHost.{h,m}`、`VoidLink/Database/DataManager.swift`（保留 Core Data `virtualIP` / `virtualIPAttribute` 迁移兼容）
  - 发现与网络：`VoidLink/Network/DiscoveryManager.{h,m}`、`DiscoveryWorker.m`、`HttpManager.m`、`ServerInfoResponse.m`、`PairManager.m`
  - 串流连接：`VoidLink/Stream/StreamConfiguration.h`、`Connection.m`、`StreamManager.m`、`VoidLink/ViewControllers/StreamFrameViewController.m`
  - UI、权限与工程：`VoidLink/ViewControllers/MainFrameViewController.m`、`HostSettingsSwiftUI.swift`、`HostCardView.swift`、`VoidLink/Limelight-Info.plist`、`VoidLink/*.lproj/InfoPlist.strings`、`VoidLink/Localization/Localizable.xcstrings`、`VoidLink.xcodeproj/project.pbxproj`、`.github/workflows/build.yml`

---

## 4. 高冲突代码区域与处理指引

| 高冲突区域 | 冲突原因 | Backport 处理原则 |
| --- | --- | --- |
| `VoidLink/ViewControllers/StreamFrameViewController.m` | 交汇了 EasyTier 移除、可选引导、自由摇杆/触摸重置、编辑器会话锁与画布比例逻辑 | 严禁整文件覆盖；任何移植必须保留 `resetTouchAndVirtualInputState`、可选引导判断与无 EasyTier 探测逻辑。 |
| `VoidLink/Input/OnScreenWidgetView.swift` | 交汇了网格吸附、长按锁定/连点、`VirtualInputStateManager`、自由摇杆互斥抑制与折叠动画 | 同步折叠/交互修复时必须兼顾 `FoldedWidgetInteractionPolicy`、`isSuppressedByFloatingJoystick` 与 `releaseActiveStreamingInputState()`。 |
| `VoidLink/ViewControllers/CustomOSCViewControl/LayoutOnScreenControlsViewController.swift` | 本 fork 重构了选中、捏合缩放、快捷栏、双击层级切换、统一撤销与自由摇杆/手势配置入口 | 仅做细粒度语义移植；保留本地工具栏按钮、撤销栈、`GridSnapEngine` 及 `LayoutSaveConfirmationState`。 |
| `VoidLink/Input/CustomOSC/OSCProfilesManager.swift` | 本地扩展了 `NSData.self` 安全解码、长按锁定/连点字段及稳定名称选择解析器 | 保持 `OSCProfileSelectionResolver` 与全部本地编码字段；除非同步二进制模板，否则不随意更改 `widgetProfileUpdatedKey`。 |
| `VoidLink/Input/StreamView.m` | 本地集成了 `TouchOwnershipManager`、`FloatingJoystickController`、`GestureMappingController` 与统一输入清理 | 移植上游触控或布局重载修复时，保持 `resetTouchAndVirtualInputState` 与自由摇杆互斥调用顺序。 |
| `VoidLink/Onboarding.swift` | 本地实现了全局自动引导开关与全模块即时 `End Guide` | 默认跳过上游 Onboarding 交互改版与重启流，仅按需吸收不冲突的底层安全修复。 |
| `VoidLink/AboutView.swift`、`AboutViewController.swift`、`VoidLink/About/*` | About 页面与 `AppMetadata` 归属体系由当前 Fork 独立维护 | 跳过上游 About 页面 UI/宣传/备案/社区入口修改，严禁恢复上游官方公司、备案号或商业推广文案。 |
| `VoidLink/Utility/Logger.{h,m}`、`VoidLink/Diagnostics/*`、`AGENTS.md` | 统一日志与运行时诊断体系由当前 Fork 独立维护（遵循 `docs/LOGGING_GUIDELINES.md`） | 严禁恢复旧版 `#ifdef DEBUG` 编译移除 Release 日志机制、严禁引入重复 Logger 或恢复 EasyTier 耦合诊断模块；上游新增日志调用须适配 `AppLogger` / `VLLog*`，上游高频路径日志变更须通过性能审查，上游新增业务功能须补齐必要诊断覆盖。 |
| `VoidLink/Localization/Localizable.xcstrings`、`mul.lproj/*.xcstrings` | 删除了 68 条 EasyTier 文案，新增了 65+ 条本 fork 文案 | 必须采用结构化 JSON 合并，仅处理当前 `dev` 存在的有效 Key，绝不整文件覆盖。 |
| `VoidLink.xcodeproj/project.pbxproj` | 移除了 EasyTier 与 SPM `OpenSSL-Package`，新增本地 `LayoutEditor/`、`Input/` 源码与共享 Scheme | 仅增量增删非冲突引用（如新语言 `knownRegions` 或新独立源文件），严禁回流 EasyTier 或 `OpenSSL-Package`。 |

---

## 5. 验证与防回退检查清单

每次完成增量 Backport 后，提交前必须执行以下检查：

### 5.1 EasyTier 与无用权限防回退检查

```bash
# 1. 确认 Integrations/EasyTier 与 EasyTier 专属 InfoPlist.strings 不存在
test ! -e Integrations/EasyTier && echo "OK: no Integrations/EasyTier"
test ! -e VoidLink/ja.lproj/InfoPlist.strings && echo "OK: no EasyTier-only ja InfoPlist.strings"

# 2. 全仓库搜索 EasyTier 残留（仅允许出现在维护/合规文档、GPLv3 修改声明注释与 CI 拦截规则中）
git grep -niE 'easytier|vl_et_|ETPayload|Embed ET|VLDiscoveryProbe|VLEasyTier|VOIDLINK_EASYTIER' -- ':!docs/UPSTREAM_SYNC.md' ':!docs/DEPENDENCIES.md' ':!docs/audits/' ':!CHANGELOG.md' ':!README.md' ':!THIRD-PARTY-NOTICES.txt' ':!.github/workflows/build.yml'

# 3. 检查 Xcode 工程与 Info.plist 未重新引入 EasyTier 或无用相机权限
git grep -nE 'VoidLinkEasyTier|Embed ET Payload|NSCameraUsageDescription' -- VoidLink.xcodeproj VoidLink/Limelight-Info.plist 'VoidLink/*.lproj/InfoPlist.strings'

# 4. 检查应用源码与本地化未重新引入上游官方公司或 ICP 备案字符串
git grep -nE '17012590|创图|加入QQ群' -- VoidLink/ VoidLink.xcodeproj/

# 5. 运行元数据生成与日志规范脚本单元测试及策略检查
python3 -m unittest discover -s BuildScripts/tests -p 'test_*.py' -v
python3 BuildScripts/check-logging-policy.py
```

### 5.2 架构兼容性与工程完整性检查

- **Core Data 兼容**：确认 `VoidLink/Limelight.xcdatamodeld/VoidLink v1.0.xcdatamodel/contents` 仍保留 `virtualIP`，且 `VoidLink/Database/DataManager.swift` 仍保留 `virtualIPAttribute`。
- **本地化 JSON 校验**：使用脚本校验 `Localizable.xcstrings`、`iPhone.xcstrings`、`iPad.xcstrings` 为合法 JSON，无 EasyTier 词条回流，且本 fork 新增词条完整保留。
- **Xcode 工程与桥接校验**：确认 `project.pbxproj` 括号配平、目标成员归属（iOS `VoidLink` 与 `VoidLink TV`）及 `@objc` / `NS_SWIFT_NAME` / `#if !os(tvOS)` 一致。
- **测试与构建**：
  - 在 macOS / Xcode 环境下运行 `VoidLinkTests/` 全部单元测试并完成 iOS `arm64` 构建与 unsigned IPA 校验；
  - 在 GitHub Actions（`.github/workflows/build.yml`）产物阶段自动验证：
    - `VoidLink.app` 中不存在任何 `*easytier*` 文件或 Framework；
    - `otool -L VoidLink.app/VoidLink` 不链接任何 EasyTier 动态库；
    - 最终 `VoidLink-<version>-unsigned.ipa` 的 `unzip -l` 列表不包含任何 `easytier` 条目且无代码签名/描述文件。
  - 若当前操作环境不支持 Xcode / iOS 构建（例如 Windows/Linux 开发机），须在下方同步历史中**如实记录未执行项及原因**。

---

## 6. 上游 Backport 同步历史

> **拆分约定**：当同步历史累计超过多轮导致本文档过长时，可将历史明细迁移至 `docs/UPSTREAM_SYNC_HISTORY.md` 并在本节保留唯一索引入口与最新已审查 HEAD，避免两处重复维护。

### 同步状态索引

- **上游跟踪分支**：`upstream/Integration`
- **初始 Fork 共同祖先**：`201ecd73b157145b369196c8aaadacc7207eb374`（`2026-12-13`）
- **最新已审查的上游 HEAD（Reviewed Upstream HEAD）**：`4fd9cbc0b40f371dc0e0d2f5f3077563ad86b33d`（`2026-12-15`）
  - *注：上述 SHA 仅代表已完成逐提交审查的进度水印，不代表该提交之前的所有上游变更均已合入。*
- **当前待复查（`deferred`）项**：无

---

### 2026-12-15 增量同步记录

- **同步日期**：`2026-12-15`
- **上游分支**：`upstream/Integration`
- **上一次已审查的上游 HEAD**：`201ecd73b157145b369196c8aaadacc7207eb374`
- **本次已审查的上游 HEAD**：`4fd9cbc0b40f371dc0e0d2f5f3077563ad86b33d`
- **本次审查提交范围**：`201ecd73b157145b369196c8aaadacc7207eb374..4fd9cbc0b40f371dc0e0d2f5f3077563ad86b33d`（共 12 个上游提交，涉及 13 个文件）
- **本次产出的本地提交（`dev`）**：
  - `25318cc6c4bd70654f75ca1f82c76e0b000452c6` — `fix(widgets): backport editor guard, portrait ratio scoping, and folded touch fixes`
  - `f730523544dfeec3d64b127c88fb9444754666c4` — `fix(layout-editor,profiles): defer embed persistence and preserve selected profile by name`
  - `d9a4621cd0acd5fe8e4ff1804797b5228c0c47e2` — `feat(i18n): merge Japanese localization and widget label polish without EasyTier strings`
  - `df3c61a1a755e6633b485cbdb275cdaaf80db136` — `test(backport): add regression tests for folded policy, aspect ratio, save confirmation, and profile selection`

#### 逐提交处理明细

| 上游完整 SHA | 提交标题与变更细分 | 状态 | 本地对应实现 / 提交 | 说明（冲突适配或跳过原因） |
| --- | --- | --- | --- | --- |
| `dfaaff6c6c371ea46407e0415a584d25909b97a6` | `looped alertController for embedWithDefaultLayout/cancelDefaultLayout button`（`LayoutOnScreenControlsViewController.swift`） | `adapted` | `f730523544dfeec3d64b127c88fb9444754666c4`、`df3c61a1a755e6633b485cbdb275cdaaf80db136` | 引入 `LayoutSaveConfirmationState` 与代次保护（`saveConfirmationGeneration`），切换嵌入选项仅改临时状态，确认时才持久化；防止重复保存弹窗、切配置/退出/失败副作用并保留本地布局编辑器与引导兼容。 |
| `9e8ca8506e6c62cf3c1394e8a0117764294f759f` | **子项 A**：`OSCProfilesManager.swift` 模板更新后不强切至索引 0 | `adapted` | `f730523544dfeec3d64b127c88fb9444754666c4`、`df3c61a1a755e6633b485cbdb275cdaaf80db136` | 基于 `OSCProfileSelectionResolver` 升级为优先按稳定配置名保留选中项，同时加固删除、越界、重排、空列表与迁移回退逻辑。 |
| `9e8ca8506e6c62cf3c1394e8a0117764294f759f` | **子项 B**：`Localizable.xcstrings` 现有控件标签 `=pressureCurve`（`zh-HK`）与 `=pushToTalk`（`zh-Hans`/`zh-Hant`/`zh-HK`）文案优化 | `backported` | `d9a4621cd0acd5fe8e4ff1804797b5228c0c47e2` | 通过结构化 JSON 合并 4 处已有 Key 的翻译更新；不引入该提交新增的 11 条上游 Onboarding 文案。 |
| `9e8ca8506e6c62cf3c1394e8a0117764294f759f` | **子项 C**：`Onboarding.swift` 手动终止引导 UI | `already-equivalent` | 本地既有 `3d9bfe9f83c845f5787dba3e5bc3d93f78b110c7` | 本 fork 已实现全局可选引导开关与始终可用的即时 `End Guide` 终止机制，功能更完善且无强制确认流程。 |
| `9e8ca8506e6c62cf3c1394e8a0117764294f759f` | **子项 D**：`StreamFrameViewController.{h,m}`、`OnScreenWidgetView.swift`（`=restartOnboarding`）与二进制模板 `widgetTemplates*.bin` | `skipped` | — | 属于明确跳过的上游新版引导重启机制及预设二进制模板。 |
| `52bfc46d558863dfbd22d6ea499bc31736f33ce6` | **子项 A**：`StreamFrameViewController.m` 新增 `beginWidgetToolPresentation` 防重复打开控件编辑器与配置选择器 | `adapted` | `25318cc6c4bd70654f75ca1f82c76e0b000452c6` | 移植会话重入保护与每次新建控制器逻辑，保留本地 `[_streamView resetTouchAndVirtualInputState]`，补充主线程安全派发、呈现失败回滚与视图销毁时释放 `widgetToolOpened` 锁。 |
| `52bfc46d558863dfbd22d6ea499bc31736f33ce6` | **子项 B**：`StreamFrameViewController.m` 仅对 `Default` 基础布局应用 4:7 `portraitAspectRatioOverride` | `adapted` | `25318cc6c4bd70654f75ca1f82c76e0b000452c6`、`df3c61a1a755e6633b485cbdb275cdaaf80db136` | 抽离可单测的 `WidgetCanvasView.portraitAspectRatioOverride(forProfileName:isIPhone:isFoldable:)` 与 `resolvedFrame`，确保独立自定义布局不再误套 4:7 比例修正，嵌入默认布局仍正常生效。 |
| `abe6a50270c0b85b56f8fbb0d4ebad3387f4c1b8` | `refresh widget template update token`（`OSCProfilesManager.swift`） | `skipped` | — | 仅用于强制重新导入上游新版 `widgetTemplates*.bin`（含 `=restartOnboarding`），本 fork 未引入上游二进制模板，跳过以避免无意义重导。 |
| `019ceb1644d8ea5a9278f6281f5cfc84d7b73ee6` | `load default layout before restart widget onboarding`（`Onboarding.swift`、`StreamFrameViewController.m`） | `skipped` | — | 专属于上游引导重启流程，按策略跳过。 |
| `718de9a083ca6f17b31820ccc5960a451f294b5f` | `dynamic widget loading fix`（`OnScreenWidgetView.swift` 折叠完成回调触摸交互状态修复） | `adapted` | `25318cc6c4bd70654f75ca1f82c76e0b000452c6`、`df3c61a1a755e6633b485cbdb275cdaaf80db136` | 通过 `FoldedWidgetInteractionPolicy` 移植编辑/串流双模式折叠交互修复，兼容 `FloatingJoystickController` 互斥抑制状态，并新增 `releaseActiveStreamingInputState()` 在折叠/隐藏/删除/模式切换与全局重置时完整释放 `capturedTouches`、长按锁定、连点、`VirtualInputStateManager` 与摇杆/触控板状态。 |
| `4d083327758449f1c7a6ce83d42c331e3e02d5fc` | **子项 A**：`Localizable.xcstrings`、`iPhone.xcstrings`、`iPad.xcstrings` 日语（`ja`）翻译与 `project.pbxproj` `knownRegions` | `adapted` | `d9a4621cd0acd5fe8e4ff1804797b5228c0c47e2` | 结构化 JSON 合并 1253 条（`Localizable`）+ 242 条（`iPhone`）+ 248 条（`iPad`）日语翻译，仅针对 `dev` 已有 Key；在 `project.pbxproj` 注册 `ja` 区域；已校验 0 条 EasyTier 文案。 |
| `4d083327758449f1c7a6ce83d42c331e3e02d5fc` | **子项 B**：新增 `VoidLink/ja.lproj/InfoPlist.strings` 及对应工程引用 | `skipped` | — | 该文件仅包含 EasyTier 专属相机权限 `NSCameraUsageDescription`，明确拒绝合入。 |
| `a9ef3d347b3ee74c42dc7d77c40b482649e135a7` | `chore(i18n): polish minor Japanese wording and spacing`（`Localizable.xcstrings`） | `backported` | `d9a4621cd0acd5fe8e4ff1804797b5228c0c47e2` | 已随结构化日语合并直接采用修正后的 2 处日语表述。 |
| `1a5969184c0bfcc19035f430e30b5feacd6d8845` | `ko: polish widget onboarding strings to match existing Korean style`（`Localizable.xcstrings`） | `skipped` | — | 涉及的 8 处韩语调整全部属于 `9e8ca850` 新增的上游 Onboarding 文案，本 fork 未使用这些 Key。 |
| `7287cf1acf27bbcbe744b32c977c3d2590230b47` | `Merge pull request #263 from JBsitekr/korean-localization` | `skipped` | — | 合并提交（对应 `1a596918`），无额外代码变更。 |
| `c5dd4c4b238e5cfa7f0d26ed6f89526654d20f45` | `Merge pull request #14 from sirius128/feature/ja-localization` | `skipped` | — | 合并提交（对应 `4d083327` 与 `a9ef3d34`，具体内容已在上述条目中细粒度合并/跳过）。 |
| `4fd9cbc0b40f371dc0e0d2f5f3077563ad86b33d` | `Merge with new localizations` | `skipped` | — | 合并提交（汇合 `c5dd4c4b` 与 `7287cf1a`），无额外代码变更；已登记为最新审查水印。 |

#### 测试与构建验证结果（2026-12-15）

- **已执行并通过**：
  - Swift / Objective-C 接口、可空性、`@objc` 桥接签名与 `#if !os(tvOS)` / `#if !TARGET_OS_TV` 人工静态核查；
  - 3 个 `.xcstrings` 文件严格 JSON 解析校验（`Localizable.xcstrings` 1328 keys / 1253 `ja`、`iPhone.xcstrings` 251 keys / 242 `ja`、`iPad.xcstrings` 265 keys / 248 `ja`）；
  - `VoidLink.xcodeproj/project.pbxproj` 括号配平校验（`braces=0, parens=0`）与 `knownRegions` 检查；
  - EasyTier 与相机权限防回退清单检查（确认无 `Integrations/EasyTier`、无 `ja.lproj/InfoPlist.strings`、无 EasyTier 代码或 `NSCameraUsageDescription`）；
  - Core Data `virtualIP` / `virtualIPAttribute`、可选引导开关、`FoundationClipboardSession`、`USBStreamVideoChannel` 完整性检查；
  - 新增 `VoidLinkTests/UpstreamBackportRegressionTests.swift` 回归测试用例。
- **未执行及原因**：
  - **XCTest 编译与运行**、**iOS / tvOS `xcodebuild` 编译**、**unsigned IPA 打包与 `otool -L` / `unzip -l` 产物验证**：当前操作环境为 Windows，缺少 macOS、Xcode 及 Apple iOS SDK 工具链，需在 macOS 本机或 GitHub Actions（`.github/workflows/build.yml`）中完成实机编译与测试验证。
