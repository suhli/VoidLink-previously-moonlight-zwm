# VoidLink (Unofficial Fork) Testing & Verification Guide

本文档说明当前 `dev` 分支的自动化测试、静态与策略检查、CI 产物校验及真机手动测试的实际执行方式，并严格区分**已执行验证**、**当前可执行测试**与**尚未验证的场景**。

> 构建环境与打包步骤见 [**`docs/BUILD.md`**](BUILD.md)；日志与运行时诊断系统说明见 [**`docs/DIAGNOSTICS.md`**](DIAGNOSTICS.md) 与 [**`docs/LOGGING_GUIDELINES.md`**](LOGGING_GUIDELINES.md)；上游 Backport 防回退清单见 [**`docs/UPSTREAM_SYNC.md`**](UPSTREAM_SYNC.md)。

---

## 一、验证状态总览

| 验证类别 | 覆盖对象 | 自动化程度 | 当前状态与说明 |
| --- | --- | --- | --- |
| **Python 单元测试与日志策略检查** | `BuildScripts/tests/test_generate_app_metadata.py`、`BuildScripts/tests/test_check_logging_policy.py`、`BuildScripts/check-logging-policy.py` | CI 自动执行 | **可执行（CI 已接入）**：每次运行 `.github/workflows/build.yml` 自动执行；需本机或 Runner 安装 Python 3。 |
| **CI 构建与产物校验** | iOS `arm64` Release Unsigned IPA | CI 自动执行 | **已执行（历史预发布 `v3.5.23-cus.rc1` / `v3.5.23-cus.rc2` 经 CI 产出）**；`v3.5.23-cus.rc2` 之后的 `dev` 新增提交（含 Backport、About/AppMetadata 改造与统一日志诊断系统）待下一次 CI 运行验证。 |
| **静态与工程一致性检查** | EasyTier 防回退、`.xcstrings` JSON、`project.pbxproj` 配平、Core Data 兼容、文档链接 | 手动命令行 | **已执行**：`2026-12-15` Backport 及本次文档一致性审计均已执行并记录结果。 |
| **XCTest 单元测试** | `VoidLinkTests/*.swift`（8 个已提交测试文件，共 49 项用例） | **尚未接入 Xcode Target / CI** | **尚未在 Xcode / CI 中自动化执行**：当前 `VoidLink.xcodeproj` 未配置 XCTest Target，`VoidLink.xcscheme` `<Testables>` 为空，需在 macOS 手动挂载 Target 后运行。 |
| **iOS / iPadOS 真机功能测试** | 串流、虚拟手柄、布局编辑器、引导、About、日志与诊断导出 | 手动测试 | **需开发者自签真机验证**：CI 仅产出无签名 IPA，不包含真机运行测试。 |
| **iOS Simulator / tvOS / tvOS Simulator** | `VoidLink`（Simulator）、`VoidLink TV` | **当前阻塞** | **尚未验证（当前无法构建）**：缺失对应平台的 OpenSSL 静态库且非 iOS `arm64` 源码构建尚未覆盖（见 [`docs/BUILD.md`](BUILD.md)）。 |

---

## 二、Python 自动化测试与日志策略检查（BuildScripts）

当前 `dev` 分支包含两套 Python 3 标准库 `unittest` 测试及一套静态策略检查脚本，均已接入 `.github/workflows/build.yml`：

1. [`BuildScripts/tests/test_generate_app_metadata.py`](../BuildScripts/tests/test_generate_app_metadata.py)：
   - 验证 CI 与本地模式下 `AppMetadata.json`、`BuildInfo.json`、`Contributors.json`、`Dependencies.json`、`CHANGELOG.md` 及许可证文件生成；
   - 验证 `swift-log` 归类为 `notBuilt`、`swift-collections` 标为 `unverified`、EasyTier 缺失、`--verify-bundle` 完整版本一致性、敏感路径/凭证拦截及上游公司/ICP 字符串拦截。
2. [`BuildScripts/tests/test_check_logging_policy.py`](../BuildScripts/tests/test_check_logging_policy.py)：
   - 验证日志策略检查脚本对 `#ifdef DEBUG` 剥离日志、`LogCategory` 命名冲突/重复、受控目录残留 `NSLog`/`print` 以及明文 PIN/salt 日志回退的检出能力。
3. [`BuildScripts/check-logging-policy.py`](../BuildScripts/check-logging-policy.py)：
   - 校验 Release 日志未被 `#ifdef DEBUG` 剥离、必需文档与测试文件存在、`LogCategory` 命名唯一合法、受控/已迁移源码未回退至原生 `NSLog`/`print`/`fprintf(stderr)`、无已知明文凭据日志回归。

执行命令（macOS / Linux / 已安装 Python 3 的 Windows）：

```bash
python3 -m unittest discover -s BuildScripts/tests -p 'test_*.py' -v
python3 BuildScripts/check-logging-policy.py
```

---

## 三、XCTest 单元测试（`VoidLinkTests/`）

### 1. 当前仓库中的测试文件清册

当前 `dev` 分支已提交 **8 个 UI 无关的 XCTest 套件**（共 49 个测试方法），覆盖本 Fork 核心纯逻辑模块：

| 测试文件 | 覆盖模块 | 测试数量 |
| --- | --- | ---: |
| [`VoidLinkTests/AppMetadataTests.swift`](../VoidLinkTests/AppMetadataTests.swift) | `AppMetadataLoader`、`AppMetadataModels`、完整版本优先展示、Schema 回退、诊断摘要 | 4 |
| [`VoidLinkTests/ButtonActivationTests.swift`](../VoidLinkTests/ButtonActivationTests.swift) | `VirtualInputStateManager` 引用计数、无间隙长按锁定、模拟扳机最大值聚合、双目标布局 | 5 |
| [`VoidLinkTests/DiagnosticsLoggingTests.swift`](../VoidLinkTests/DiagnosticsLoggingTests.swift) | `AppLogger` 默认等级与层级覆盖、临时诊断过期、惰性求值、限速、轮转恢复、ZIP 导出与隐私脱敏 | 12 |
| [`VoidLinkTests/FloatingJoystickAndOwnershipTests.swift`](../VoidLinkTests/FloatingJoystickAndOwnershipTests.swift) | `FloatingJoystickMath`、`TouchOwnershipArbitrator` 优先级与分界线双摇杆锁定 | 4 |
| [`VoidLinkTests/GestureMappingStateMachineTests.swift`](../VoidLinkTests/GestureMappingStateMachineTests.swift) | `MultiFingerGestureStateMachine` 2/3 指区分、按下/下滑前缀消歧、回退与取消 | 5 |
| [`VoidLinkTests/GridSnapEngineTests.swift`](../VoidLinkTests/GridSnapEngineTests.swift) | `GridSnapEngine` 画布网格吸附、对齐线优先级、滞回防抖、等比尺寸吸附 | 6 |
| [`VoidLinkTests/LayoutEditorLogicTests.swift`](../VoidLinkTests/LayoutEditorLogicTests.swift) | 重叠组件 Z-Order 循环选择、快捷栏边缘避让、`LayoutUndoManager` 合并与容量上限 | 4 |
| [`VoidLinkTests/UpstreamBackportRegressionTests.swift`](../VoidLinkTests/UpstreamBackportRegressionTests.swift) | `FoldedWidgetInteractionPolicy`、4:7 竖屏比例限定、`LayoutSaveConfirmationState`、`OSCProfileSelectionResolver` | 9 |

### 2. 实际执行方式与当前限制（重要）

经核查 [`VoidLink.xcodeproj/project.pbxproj`](../VoidLink.xcodeproj/project.pbxproj) 与 [`VoidLink.xcodeproj/xcshareddata/xcschemes/VoidLink.xcscheme`](../VoidLink.xcodeproj/xcshareddata/xcschemes/VoidLink.xcscheme)：

- **当前工程未包含 XCTest Unit Testing Bundle Target**，`VoidLink.xcscheme` 的 `<Testables>` 为空，且 `.github/workflows/build.yml` **尚未执行 `xcodebuild test`**。
- 因此，**当前直接执行 `xcodebuild test -project VoidLink.xcodeproj -scheme VoidLink` 不会运行上述测试**。
- 在 macOS 上执行这些测试的实际途径：
  1. 在 Xcode 中新建本地无宿主（logic-only）Unit Testing Bundle Target，加入上述 `VoidLinkTests/*.swift` 与对应纯 Swift 逻辑源文件后在 Xcode Test Navigator 中运行（可避免受限于当前缺少 `iphonesimulator` OpenSSL 静态库）；
  2. 长期建议：在补齐 `iphonesimulator` 依赖源码构建后，向 `VoidLink.xcodeproj` 添加正式 `VoidLinkTests` Target 并接入共享 Scheme 与 CI。

---

## 四、静态检查与防回退验证

在任意操作系统（含 Windows / Linux / macOS）均可在提交前执行以下静态检查：

1. **EasyTier、无用相机权限与上游发行商字符串防回退**：
   - 完整命令见 [`docs/UPSTREAM_SYNC.md`](UPSTREAM_SYNC.md) 第 5.1 节，涵盖确认无 `Integrations/EasyTier`、无 `ja.lproj/InfoPlist.strings`、无 EasyTier 代码引用、无 `NSCameraUsageDescription`、无上游公司名/ICP 备案号/QQ 群字符串。
2. **Core Data 迁移兼容检查**：
   - 确认 `VoidLink/Limelight.xcdatamodeld/VoidLink v1.0.xcdatamodel/contents` 保留 `virtualIP` 可选属性，且 `VoidLink/Database/DataManager.swift` 保留 `virtualIPAttribute`。
3. **本地化 `.xcstrings` 与 Xcode 工程完整性校验**：
   - 使用 JSON 解析器校验 `VoidLink/Localization/Localizable.xcstrings`、`iPhone.xcstrings`、`iPad.xcstrings` 语法合法；
   - 校验 `VoidLink.xcodeproj/project.pbxproj` 大括号与小括号配平、目标成员及 `#if !os(tvOS)` 条件编译一致。
4. **文档相对链接与一致性检查**：
   - 核验 `README.md`、`AGENTS.md`、`docs/*.md`、`docs/audits/*.md` 与 `.github/ISSUE_TEMPLATE/bug_report.md` 中所有本地相对链接可达，且版本号、分支名、依赖状态与构建脚本一致。

---

## 五、CI 自动化验证清单

[`.github/workflows/build.yml`](../.github/workflows/build.yml) 每次运行均自动执行以下门禁校验（任一失败即中断构建与发布）：

1. **输入与发布防覆盖**：版本号正则与 `CFBundleVersion` 规则校验；远端 Tag 与 GitHub Release 查重。
2. **源码与依赖完整性**：Submodule 递归状态无 `[-+U]`；原生依赖官方 Tarball SHA256、`lipo -archs == arm64`、FFmpeg `LGPL version 2.1 or later` 且无 `--enable-gpl`/`--enable-nonfree`、5 项关键 C 符号（`ff_isom_write_av1c`、`ff_cbs_init`、`_SDL_OpenAudioDevice`、`_opus_decoder_create`、`_PKCS12_create`）、安装前后 7 个 `.a` SHA256 一致；SwiftPM 强制 `-onlyUsePackageVersionsFromResolvedFile`。
3. **构建脚本单测与日志策略检查**：`python3 -m unittest discover -s BuildScripts/tests -p 'test_*.py' -v` 与 `python3 BuildScripts/check-logging-policy.py`。
4. **Bundle 与 IPA 产物验收**：
   - `generate-app-metadata.py --verify-bundle`（必需文件、JSON Schema、`releaseVersion` 匹配、无路径/凭证泄露、无上游公司/ICP 字符串）；
   - `Info.plist` 短版本号与构建号精确匹配；
   - 主二进制 `lipo -archs` 为 `arm64`；
   - `VoidLink.app` 文件树、`otool -L` 输出与最终 `.ipa` 的 `unzip -l` 列表均无 `easytier` 条目；
   - 无 `_CodeSignature`、`embedded.mobileprovision`、`CodeResources`，且 `codesign -dv` 确认未签名；
   - `.ipa.sha256` 校验通过。

---

## 六、iOS / iPadOS 真机手动测试清单

CI 产出的 `VoidLink-<version>-unsigned.ipa` 需使用个人证书或自签工具（如 AltStore、SideStore、Sideloadly 等）签名安装至真机后进行功能验证：

- **基础连接与串流**：
  - 局域网主机发现（mDNS）、手动 IP/域名添加、WOL、配对与证书持久化；
  - 串流视频解码（H.264 / HEVC / AV1，验证 FFmpeg AV1 CBS）、多声道音频播放（Opus + SDL2，含 5.1/7.1 若适用）、麦克风音频回传。
- **本 Fork 定制功能**：
  - `设置 > 其他` 中关闭/开启「自动显示教程引导」，验证自动引导抑制与布局编辑器手动重启入口；各引导模块点击 `End Guide` 立即退出并无残留遮罩或手势拦截；
  - 布局编辑器：网格显示与吸附独立开关、间距预设/自定义、对齐辅助线、单击仅高亮、双指捏合等比缩放、长按快捷操作栏（撤销/删除/详细配置/透明度）、快速双击重叠切换、统一撤销栈、切换嵌入默认布局后取消与确认行为；
  - 串流虚拟控制：按键长按锁定与持续连点（单次点击立即解除且不误触发）、自由摇杆模式左右区配置与固定控件非破坏性抑制、2/3 指按下与下滑手势映射、切后台/断流/旋转/切配置/接入实体手柄时的虚拟输入彻底释放；
  - **关于页面（About）**：离线查看来源关系、更新日志、贡献者、开源许可证全文、第三方依赖列表、构建信息（完整 Release 版本与一键复制诊断摘要）；
  - **统一日志与运行时诊断**：在 `设置 > 其他 > 日志与诊断` 与串流工具箱 `日志与诊断` 中切换详细诊断/模块级别、查看实时与历史日志、添加事件标记、导出 `VoidLink-Diagnostics-*.zip` 并核查内容完整性与敏感信息脱敏。
- **数据升级兼容**：从旧版本覆盖安装后，既有主机记录（含历史 Core Data `virtualIP` 字段）与自定义 `OSCProfile` 配置正常加载无崩溃。

---

## 七、尚未验证的场景汇总

以下场景当前**未完成实测验证**，后续变更或发布前应重点补齐：

1. **自 `v3.5.23-cus.rc2` 之后 `dev` 新增提交的实机与 CI 端到端验证**：包括 `2026-12-15` 选择性 Backport 修复（`25318cc6`、`f7305235`、`d9a4621c`）、About / `AppMetadata` 自动化生成链路（`656048fb`、`aa7f839c`）及统一日志与运行时诊断系统（`205809dd`–`2a0c979d`），尚未在新一轮 macOS / GitHub Actions 运行与真机上验证。
2. **`VoidLinkTests/` 全量 XCTest 编译与执行**：因缺少 Xcode XCTest Target 及当前 Windows 核查环境无 macOS/Xcode 工具链，49 项已提交 XCTest 用例尚未执行。
3. **iOS Simulator、tvOS 与 tvOS Simulator 编译与运行**：受限于缺失对应平台 OpenSSL 静态库及未覆盖的跨平台原生依赖源码构建。
4. **Python 单元测试在本机 Windows 的直接执行**：当前 Windows 核查环境未安装 Python 3 解释器，需在 macOS / 已配置 Python 3 环境或 GitHub Actions Runner 中执行。
