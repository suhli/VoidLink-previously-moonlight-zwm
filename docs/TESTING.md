# VoidLink (Unofficial Fork) Testing & Verification Guide

本文档说明当前 `dev` 分支的自动化测试、静态与策略检查、CI 产物校验及真机手动测试的实际执行方式，并严格区分**已执行验证**、**当前可执行测试**与**尚未验证的场景**。

> 构建环境与打包步骤见 [**`docs/BUILD.md`**](BUILD.md)；非 macOS 本地静态检查与开发验收工具链见 [**`docs/LOCAL_VALIDATION.md`**](LOCAL_VALIDATION.md)；日志与运行时诊断系统说明见 [**`docs/DIAGNOSTICS.md`**](DIAGNOSTICS.md) 与 [**`docs/LOGGING_GUIDELINES.md`**](LOGGING_GUIDELINES.md)；上游 Backport 防回退清单见 [**`docs/UPSTREAM_SYNC.md`**](UPSTREAM_SYNC.md)。

---

## 一、验证状态总览

| 验证类别 | 覆盖对象 | 自动化程度 | 当前状态与说明 |
| --- | --- | --- | --- |
| **Python 单元测试与日志策略检查** | `BuildScripts/tests/test_generate_app_metadata.py`、`BuildScripts/tests/test_check_logging_policy.py`、`BuildScripts/tests/test_build_ios_deps_script.py`、`BuildScripts/tests/test_local_validation.py`、`BuildScripts/check-logging-policy.py` | 本地 & CI 自动执行 | **已执行（54/54 通过）**：已在本地 macOS Python 3.13 / Xcode 27.2（Swift 6.4.2）环境运行通过，并接入 `.github/workflows/test.yml`（Linux 快速检查）与 `.github/workflows/build.yml`。 |
| **本地静态检查套件** | `BuildScripts/check-local.py`（Swift 6.4 `swift-frontend -parse` 与 `-dump-parse` AST 互操作索引、Clang `-fsyntax-only`、`ast-grep 0.51.3`、Target/配置感知 Objective-C++ 传递依赖与 `extern "C"` 分析、跨文件桥接/SwiftUI/Xcode 工程检查） | 本地开发验收（macOS / Windows / Linux） | **已执行（`--fast` 11 PASS，0 FAIL，0 warning）**：推送 CI 前的前置静态验收入口；不替代 Apple SDK 完整编译与真机测试（详见 [`docs/LOCAL_VALIDATION.md`](LOCAL_VALIDATION.md)）。 |
| **iOS `arm64` 构建与 Unsigned IPA 校验** | `VoidLink` Debug / Release Clean Build & Unsigned IPA | 本地 macOS & CI 自动执行 | **已执行（本地 macOS Xcode 27.2 / iOS 27.2 SDK 实测全部通过）**：`iphoneos` `arm64` Debug/Release 增量与 Clean Build、`generate-app-metadata.py --verify-bundle`、`lipo`/`otool -L`/无签名/无 EasyTier/SHA256 校验均已实测通过。 |
| **静态与工程一致性检查** | EasyTier 防回退、`.xcstrings` JSON、`project.pbxproj` 配平、Core Data 兼容、文档链接、全量一阶日志策略 | CI 自动执行 | **已执行**：全部通过，并纳入 `.github/workflows/test.yml` Linux Job。 |
| **XCTest 单元测试与微基准** | `VoidLinkTests/*.swift`（10 个测试文件，含 `AudioPlaybackLifecycleTests.swift`、`DiagnosticsBenchmarkTests.swift` 及本轮新增的音频恢复/虚拟手柄生命周期/快速切换无闪烁回归用例） | **已正式接入 `VoidLinkTests` Target、共享 Scheme 与 `.github/workflows/test.yml`** | **基线 63 项曾于 macOS Simulator 实跑通过；本轮新增回归用例已完成非 macOS 静态检查，待 macOS / CI 实跑复验**（当前 Windows 环境无 macOS / Xcode / iOS Simulator，未将新增用例标为已实跑通过）。 |
| **iOS / iPadOS 真机功能测试与性能基准** | 串流、虚拟手柄、布局编辑器、引导、About、日志与诊断导出、真机性能基准 | 手动测试 | **需开发者自签真机验证**：本地与 CI 仅完成无签名 IPA 打包与 Simulator 单元测试，不包含真机运行实测。 |
| **iOS Simulator（`iphonesimulator` `arm64`）** | `VoidLink`（Debug XCTest + Release 编译验证） | 本地 macOS & CI 自动执行（`.github/workflows/test.yml`） | **已执行（本地 macOS 实测通过）**：`BuildScripts/build-ios-deps.sh --platform iphonesimulator` 独立产出 `include-iOS-Sim`/`lib/iOS-Sim` 并通过 Mach-O `IOSSIMULATOR` 校验，Simulator `Release` 构建与 63/63 `VoidLinkTests` 全部通过。 |
| **tvOS / tvOS Simulator** | `VoidLink TV`（`appletvos` / `appletvsimulator`） | **当前暂缓 / 阻塞** | **尚未验证（当前无法构建）**：缺失对应平台的 OpenSSL 静态库且非 iOS 平台源码构建暂未覆盖（见 [`docs/BUILD.md`](BUILD.md)）。 |

---

## 二、Python 自动化测试与日志策略检查（BuildScripts）

当前 `dev` 分支包含四套 Python 3 标准库 `unittest` 测试及一套全仓库第一方日志策略检查脚本，已接入 `.github/workflows/test.yml` 与 `.github/workflows/build.yml`：

1. [`BuildScripts/tests/test_generate_app_metadata.py`](../BuildScripts/tests/test_generate_app_metadata.py)：
   - 验证 CI 与本地模式下 `AppMetadata.json`、`BuildInfo.json`、`Contributors.json`、`Dependencies.json`、`CHANGELOG.md` 及许可证文件生成；
   - 验证 `swift-log` 归类为 `notBuilt`、`swift-collections` 标为 `unverified`、EasyTier 缺失、`--verify-bundle` 完整版本一致性、敏感路径/凭证拦截及上游公司/ICP 字符串拦截。
2. [`BuildScripts/tests/test_check_logging_policy.py`](../BuildScripts/tests/test_check_logging_policy.py)：
   - 验证日志策略检查脚本对 `#ifdef DEBUG` 剥离日志、`LogCategory` 命名冲突/重复、第一方代码残留 `NSLog`/`print` 以及明文 PIN/salt 日志回退的检出能力。
3. [`BuildScripts/tests/test_build_ios_deps_script.py`](../BuildScripts/tests/test_build_ios_deps_script.py)：
   - 验证 `BuildScripts/build-ios-deps.sh` 的 LF 行尾、iOS / Simulator 隔离目录与 Mach-O 平台校验逻辑、`VoidLink.xcodeproj` / `moonlight-common.xcodeproj` 的配平与 Simulator 隔离配置、`VoidLinkTests` Target 完整纳入全部测试文件、`VoidLink.xcscheme` `<Testables>` 合法性以及 `.github/workflows/test.yml` 独立 Simulator 缓存配置。
4. [`BuildScripts/tests/test_local_validation.py`](../BuildScripts/tests/test_local_validation.py)：
   - 针对历史 macOS CI 失败与全量静态审查发现的问题（SwiftUI 裸 `@State` 冲突、SwiftUI 跨文件隐式 `private init`、`@StateObject`/默认值 `@ObservedObject` 在 `init` 中错误赋值、非逃逸闭包被 Optional/逃逸闭包捕获、Swift `os_unfair_lock(&lock)` 存储属性取地址、缺失 `Security`/`CommonCrypto`/`UIKit`/`CoreGraphics` 导入、非法 `VL_LOG_*` 枚举与未声明函数、头文件路径与 Target/配置感知 Objective-C++ 直接/间接/多层/循环 `@import` 与合法 `-fcxx-modules` 校验、跨语言 `extern "C"` 与声明/实现一致性、基于官方 `swift-frontend -frontend -dump-parse` AST 与 `Decl.cpp` 介词规则的 Swift↔ObjC 全场景互操作验证（隐式/显式 Selector、默认参数、参数标签/个数不匹配、类/实例方法混用、继承与 Extension、读写属性与 `let`/`private(set)`、Target Membership 隔离、iOS/tvOS 条件编译隔离、多行 ObjC 消息、外部框架/动态调用防误报与外部父类未验证调用统计、CI #19 `DiagnosticsViewController` 最小复现）以及 CI #20 Fail-closed 与跨平台兼容测试（编译器缺失/启动失败/超时/非零退出/不支持参数/空输出/无效 AST/跨 Swift 5.x–6.x 格式与 stderr AST/合法空声明/部分失败覆盖率上报/损坏与版本变化缓存失效）、iOS 14.0 Availability 保护、Target 漏注册、OpenSSL Simulator `Configure` 拆分 `-arch`、真实 `swift-frontend -parse` 与 `clang -fsyntax-only` 报错、状态语义隔离）执行正反例回归测试（37 项用例）。
5. [`BuildScripts/check-logging-policy.py`](../BuildScripts/check-logging-policy.py)：
   - 覆盖 `VoidLink/` 下**全部第一方应用源码**（仅保留第三方库与底层日志桥接/存储自诊断 4 处显式例外），校验 Release 日志未被 `#ifdef DEBUG` 剥离、必需文档与测试文件存在、`LogCategory` 命名唯一合法、无未迁移 `NSLog`/`print`/`printf`/`fprintf(stderr)`、无已知明文凭据日志回归。

执行命令（macOS / Linux / 已安装 Python 3 的 Windows）：

```bash
python3 -m unittest discover -s BuildScripts/tests -p 'test_*.py' -v
python3 BuildScripts/check-logging-policy.py
```

---

## 三、XCTest 单元测试（`VoidLinkTests/`）

### 1. 当前仓库中的测试文件清册

当前 `dev` 分支已提交并正式注册至 `VoidLinkTests` Target 的 **10 个 XCTest 套件**，覆盖本 Fork 核心纯逻辑模块、音频播放与恢复状态机、虚拟手柄并发/延迟输入生命周期、快速切换无闪烁、日志与诊断整改回归测试以及微基准测试：

| 测试文件 | 覆盖模块 |
| --- | --- |
| [`VoidLinkTests/AppMetadataTests.swift`](../VoidLinkTests/AppMetadataTests.swift) | `AppMetadataLoader`、`AppMetadataModels`、完整版本优先展示、Schema 回退、诊断摘要 |
| [`VoidLinkTests/AudioPlaybackLifecycleTests.swift`](../VoidLinkTests/AudioPlaybackLifecycleTests.swift) | `VLAudioPlaybackStateTracker`、`VLAudioPlaybackController`（可注入 `VLAudioPlaybackSystemDriver`）：缺失 `ended` 前台恢复、激活失败保持中断与防假 Ready、恢复中并发中断、旧会话晚到回调隔离、AVAudioEngine/SDL2 双后端与背压分离 |
| [`VoidLinkTests/ButtonActivationTests.swift`](../VoidLinkTests/ButtonActivationTests.swift) | `VirtualInputStateManager` 引用计数、无间隙长按锁定、按住图标触发（松手即停）与持久化、模拟扳机最大值聚合、双目标布局、`WidgetInputLifecycleRegistry` 并发线程安全、`WidgetDelayedInputCoordinator` 延迟组合键/松开后动作/OSC 重绑/断连重连隔离与统一手柄 Mask 矩阵 |
| [`VoidLinkTests/DiagnosticsLoggingTests.swift`](../VoidLinkTests/DiagnosticsLoggingTests.swift) | 端到端有界单消费者队列（事件+字节上限、慢盘/满盘/优先级淘汰）、`CircularBuffer`、非阻塞断流与异步 Flush、严格导出范围（空范围不回退、会话隔离、前置上下文、历史 Unknown 元数据）、Attempt/Session 生命周期与过期回调防护、上下文感知去重与定时提交、不消耗状态 `logOnce`、并发配置/Timer 代次保护、实时数值通道、HMAC-SHA256 与截断前脱敏 |
| [`VoidLinkTests/DiagnosticsBenchmarkTests.swift`](../VoidLinkTests/DiagnosticsBenchmarkTests.swift) | 禁用快路径、单模块 DEBUG、限速 TRACE、多线程并发与环形缓冲回绕、慢速消费者背压、去重与流式 ZIP 并发导出微基准 |
| [`VoidLinkTests/FloatingJoystickAndOwnershipTests.swift`](../VoidLinkTests/FloatingJoystickAndOwnershipTests.swift) | `FloatingJoystickMath`、`TouchOwnershipArbitrator` 优先级与分界线双摇杆锁定、双击 L3/R3 脉冲在快速抬手后保持与硬重置清理、多指手势共存下的单指快速点按回落 |
| [`VoidLinkTests/GestureMappingStateMachineTests.swift`](../VoidLinkTests/GestureMappingStateMachineTests.swift) | `MultiFingerGestureStateMachine` 2/3 指区分、按下/下滑前缀消歧、单指快点回落、回退与取消 |
| [`VoidLinkTests/GridSnapEngineTests.swift`](../VoidLinkTests/GridSnapEngineTests.swift) | `GridSnapEngine` 画布网格吸附、对齐线优先级、滞回防抖、等比尺寸吸附。`LayoutGroupingAndUndoTests` 覆盖多选与组内编辑、分组和角度变化的撤销、Xbox 与 NS 位置切换 |
| [`VoidLinkTests/LayoutEditorLogicTests.swift`](../VoidLinkTests/LayoutEditorLogicTests.swift) | 重叠组件 Z-Order 循环选择、快捷栏边缘避让、`LayoutUndoManager` 合并与容量上限、自适应顶部工具栏、快速切换布局全生命周期无网格/分割线闪烁（iPhone & iPad Storyboard KVO 监控）、排列预设与几何计算、镜像配对、面板避让 |
| [`VoidLinkTests/UpstreamBackportRegressionTests.swift`](../VoidLinkTests/UpstreamBackportRegressionTests.swift) | `FoldedWidgetInteractionPolicy`、4:7 竖屏比例限定、`LayoutSaveConfirmationState`、`OSCProfileSelectionResolver`、分组与旋转存档兼容性、导入时分组隔离、旋转后触控方向 |

### 2. 实际执行方式（本地 macOS & CI）

`VoidLink.xcodeproj` 现已配置正式 Unit Testing Bundle Target **`VoidLinkTests`**（宿主为 `VoidLink.app`，支持 `@testable import VoidLink`），并已注册至共享 Scheme `VoidLink.xcscheme` `<Testables>` 与 [`.github/workflows/test.yml`](../.github/workflows/test.yml)：

1. 准备 iOS Simulator（`arm64`）源码构建原生依赖（不会覆盖 `iphoneos` 产物与头文件）：
   ```bash
   bash BuildScripts/build-ios-deps.sh --platform iphonesimulator --install-to-repo
   ```
2. 执行全量 XCTest：
   ```bash
   xcodebuild test \
     -project VoidLink.xcodeproj \
     -scheme VoidLink \
     -configuration Debug \
     -destination 'platform=iOS Simulator,arch=arm64,name=iPhone 16' \
     -onlyUsePackageVersionsFromResolvedFile \
     CODE_SIGNING_ALLOWED=NO
   ```
3. CI 自动化分层（`.github/workflows/test.yml`）：
   - **Linux 快速检查 Job（`ubuntu-latest`）**：每次 push / PR 到 `dev` 均运行 Python 单测、`check-logging-policy.py`、`bash -n`、JSON/XML 及 EasyTier/ICP 防回退检查；
   - **macOS Simulator XCTest Job（默认 `macos-26`，手动 `workflow_dispatch` 可选 `macos-latest` / `getmac` / `self-hosted`）**：按代码/测试/构建文件路径过滤触发（纯文档修改自动跳过以节省 Runner 耗时），自动补齐 `/opt/homebrew/bin`、`DEVELOPER_DIR`（不强制免密 `sudo`）、Xcode `>= 26` 与 Metal Toolchain，工作区隔离 `DerivedData` / `SourcePackages` 并使用独立缓存 `ios-sim-arm64-deps-v1-sdk-*`，执行全部 `VoidLinkTests`、上传 `.xcresult` 产物，并验证 iOS Simulator `Release` 编译通过。

---

## 四、静态检查与防回退验证

在任意操作系统（含 Windows / Linux / macOS）均可在提交前优先运行统一本地验收入口 [`BuildScripts/check-local.py`](../BuildScripts/check-local.py)（工具安装与规则详情见 [`docs/LOCAL_VALIDATION.md`](LOCAL_VALIDATION.md)）：

```bash
python BuildScripts/check-local.py --doctor
python BuildScripts/check-local.py --fast    # 提交前必需（覆盖全部第一方源码、AST、Clang C、桥接、工程完整性、日志策略与 Python 单测）
python BuildScripts/check-local.py --all     # 深度验收（含纯 Foundation 模块真实 swiftc -typecheck 及可选检查）
```

该入口已自动整合以下防回退验证：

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
  - 批量添加：在 iPhone 横屏和 iPad 上跨类别选择多个独立控件，分别测试成组与不成组。取消应不改变画布，确认后一次撤销应移除整批。检查单键、组合键、编辑旧控件、引导和编辑器以外的选择器仍按原流程工作。
  - 分组与存档：用普通按键、摇杆和旧版控件混合成组，整体移动、缩放、旋转，再单独移动一个成员。确认保存重载后仍可整组调整，成员映射和多点触控相互独立。重组不得嵌套，解组保留几何属性。检查旧配置加载、导入导出、文件夹折叠与撤销。
  - 临时排列：分别对临时多选和已有组调整范围及间距，用非 ABXY 控件测试菱形和斜线。检查 Xbox 从顶部顺时针为 Y、B、A、X，NS 为 X、A、B、Y。检查 LT 与 RT、LB 与 RB 关于画布中线对称，两侧倾角相反。预览取消应准确恢复且不占用撤销记录，确认后一次撤销应恢复操作前的布局。
  - 临时状态清理：确认镜像后单独移动一侧，另一侧应保持不动。重新进入编辑器或切换配置后，检查没有残留的框选范围、辅助线、配对、临时多选或排列规则。
  - 串流虚拟控制：按键长按锁定与持续连点（单次点击立即解除且不误触发）、自由摇杆模式左右区配置与固定控件非破坏性抑制、2/3 指按下与下滑手势映射、切后台/断流/旋转/切配置/接入实体手柄时的虚拟输入彻底释放；
  - **关于页面（About）**：离线查看来源关系、更新日志、贡献者、开源许可证全文、第三方依赖列表、构建信息（完整 Release 版本与一键复制诊断摘要）；
  - **统一日志与运行时诊断**：在 `设置 > 其他 > 日志与诊断` 与串流工具箱 `日志与诊断` 中切换详细诊断/模块级别、查看实时与历史日志、添加事件标记、导出 `VoidLink-Diagnostics-*.zip` 并核查内容完整性与敏感信息脱敏。
- **数据升级兼容**：从旧版本覆盖安装后，既有主机记录（含历史 Core Data `virtualIP` 字段）与自定义 `OSCProfile` 配置正常加载无崩溃。

---

## 七、尚未验证的场景汇总

以下场景当前**尚未完成真机或目标平台实测验证**，后续推进至真机或跨平台阶段时应优先验证：

1. **iOS / iPadOS 真机安装与端到端功能验证**：将无签名 IPA 自签安装至物理设备，验证实际串流解码（H.264 / HEVC / AV1）、多声道音频、自由摇杆/手势映射/布局编辑器交互、关于页面及日志诊断导出。
2. **iOS / iPadOS 真机 Release 串流性能基准测试**：需在物理设备上按 [`docs/DIAGNOSTICS.md`](DIAGNOSTICS.md) 第 10 节执行默认关闭 / 单模块 DEBUG / TRACE / 多模块 + Metrics 对照实测，并记录实际测得数据。
3. **tvOS 与 tvOS Simulator 编译与运行**：本周期暂缓，仍受限于缺少 `appletvos` / `appletvsimulator` 源码构建原生依赖。
