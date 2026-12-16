# VoidLink 非 macOS 本地静态检查与开发验收指南

本文档定义本仓库（`dev` 分支）在 **Windows / Linux 等非 macOS 开发环境**下的本地静态分析工具链、统一验收入口、增量与全量检查策略、历史 CI 编译错误回归防护，以及与 macOS / Xcode CI 的清晰能力边界。

> 构建与 CI 发布流程见 [**`docs/BUILD.md`**](BUILD.md)；自动化测试与真机验证清单见 [**`docs/TESTING.md`**](TESTING.md)；长期日志开发规范见 [**`docs/LOGGING_GUIDELINES.md`**](LOGGING_GUIDELINES.md)；本仓库 Agent 强制验收约束见 [**`AGENTS.md`**](../AGENTS.md)。

---

## 一、设计目标与边界原则

VoidLink 是 Swift、Objective-C、Objective-C++、C/C++ 混合语言的 iOS 工程。在 Windows 环境下缺少 Xcode 即时编译反馈，历史多次语义错误直到 macOS CI 阶段才暴露。本套本地检查体系旨在**推送至 macOS CI 之前，在非 macOS 宿主上用秒级开销尽早发现语法、AST、跨语言桥接、模块导入、属性包装器初始化、可见性与工程配置错误**。

必须遵守的核心边界：

1. **本地开发前置门禁，不替代 macOS CI**：不修改 `.github/workflows/build.yml` 与 `.github/workflows/test.yml` 的编译、测试与发布逻辑。
2. **禁止伪造成功或隐藏缺失**：所有检查项显式区分 `PASS`、`FAIL`、`SKIPPED`、`UNAVAILABLE`、`UNSUPPORTED` 五种状态；缺少必需工具返回退出码 `2`，不会静默跳过或标为通过。
3. **不引入 Apple SDK Stub 层、不合规外下载 Apple SDK**：严格遵守 Apple Xcode 许可协议（SLA），不从非授权来源获取或提交 Apple SDK。
4. **覆盖全仓库第一方源码**：默认扫描 `VoidLink/` 下全部第一方 Swift（92 个）及 Objective-C / C / C++ / Header（135 个）与 `VoidLinkTests/`（9 个 XCTest 套件），排除第三方子模块与内联第三方库。

---

## 二、工具选型、版本锁定与运行方式

### 2.1 工具组合与选型理由

| 工具 / 检查器 | 锁定版本 | 必需性 | 运行方式 | 负责范围与选型理由 |
| --- | --- | --- | --- | --- |
| **Official Swift Toolchain** (`swift-frontend` / `swiftc`) | `6.4.4` | **必需** | Windows 原生 | 使用官方 Swift 6.4 编译器前端执行 `swift-frontend -parse -swift-version 5`（全量 92 个 Swift 文件约 `0.8–1.1s`），检查真实 Swift 语法与声明结构；Deep 模式在具备宿主 Windows Swift SDK 且允许驱动拉起子进程时，对纯 Foundation 模块（`AppMetadataModels.swift` + `AppMetadataLoader.swift`）执行真实 `swiftc -emit-sil -whole-module-optimization -parse-as-library`（覆盖完整类型检查与 SIL 必检通道：逃逸闭包捕获、独占访问、明确初始化，约 `1.3s`）。 |
| **LLVM / Clang** (`clang`) | `21.1.6`（随 Swift 6.4.4 工具链自带；兼容 LLVM 18+） | **必需** | Windows 原生 | 对不依赖 Apple SDK 的 C/C++ 头文件与源码（`NativeLogBridge.h` C11 + C++17、`Limelight.h`、`third_party/moonlight-audio-haptics`）执行真实 `clang -fsyntax-only`；同时显式上报 `objc-apple-sdk-compile` 为 `UNSUPPORTED`。 |
| **ast-grep** (`ast-grep`) | `0.51.3` | **必需** | Windows 原生（安装至 `.local-tools/ast-grep/`，Git 忽略） | 高性能跨平台 tree-sitter AST 规则引擎（扫描 162 个 Swift/C/C++ 文件约 `2.4–2.6s`），承载项目级可复用 AST 规则（`@State` 冲突、属性包装器 `init` 赋值、缺失模块导入、非法 `VL_LOG_*` 宏等）。实测 `ast-grep 0.51.3` 不内置 Objective-C 语法树（`--lang objc` 不可用），Objective-C 由专用项目分析器补齐。 |
| **VoidLink Swift ↔ ObjC Interop Analyzer** (`BuildScripts/local_checks/swift_objc_interop.py`) | 仓库内置（官方 `swift-frontend -frontend -dump-parse` + Python 3） | **必需** | Windows / Linux / WSL / macOS 原生 | 通过 `xcrun --find swift-frontend`（macOS，遵循 `DEVELOPER_DIR`/`TOOLCHAINS`）或工具链同级目录解析真实 `swift-frontend`，按每个 Xcode Target 的平台三元组（`arm64-apple-ios*` / `arm64-apple-tvos*`）与保留行号的 Swift `#if` 平台过滤器调用标准 `swift-frontend -frontend -dump-parse -swift-version 5 -target <triple> -`（**不依赖任何实验性特性开关**，兼容生产版 macOS Xcode、Windows、Linux 与 WSL；版本化缓存位于 `.local-check-cache/swift-ast-index/`），严格按 Swift `Decl.cpp` + 30 词 `PartsOfSpeech.def` 介词规则构建按 Target / 平台隔离的跨文件接口索引；采用严格 Fail-closed 策略（编译器缺失、启动失败、超时、非零退出、不支持参数、空输出、无法解析 AST 或部分文件提取失败均禁止静默通过且禁止写入缓存），并在 Objective-C 侧按方法作用域与 `#if TARGET_OS_TV` 校验多行消息与点语法属性，显式区分已验证调用、确定性错误及因缺少 Apple SDK 无法验证的外部父类继承调用。 |
| **VoidLink Project & ObjC++ Analyzers** (`BuildScripts/local_checks/project_checker.py`, `objcpp_checker.py`) | 仓库内置（Python 3 标准库） | **必需** | Windows 原生 | 补齐跨文件与工程级语义检查：Objective-C `VL_LOG_LEVEL_*` / `vl_log_*` 符号一致性、按 Xcode Target / Build Configuration / 文件级 `COMPILER_FLAGS` 解析全部 Objective-C++ 编译单元并递归构建 `#import`/`#include`（含 PCH 与 `<Module>-Swift.h` -> Bridging Header）依赖图以检测未启用 `-fcxx-modules` 时的直接/间接 `@import`、跨语言头文件 `extern "C"` 与声明/实现一致性、`VoidLink-Bridging-Header.h` 头文件存在性与 Core Data 生成头识别、ObjC 枚举名与 Swift `@State` 跨文件碰撞、跨文件 SwiftUI `struct` 隐式 `private init` 可见性、常见缺失模块导入、iOS 14.0 Deployment Target API Availability 提示、以及 `project.pbxproj` / Scheme / `Package.resolved` / `.xcstrings` / `Info.plist` / Core Data `virtualIP` / EasyTier & ICP 防回退检查。 |
| **现有策略与单测** (`check-logging-policy.py` + `BuildScripts/tests`) | 仓库内置 | **必需** | Windows 原生 | 统一日志/隐私策略校验与全部 52 项 Python 单元测试（含历史 CI 失败、跨版本 Swift AST 格式、Fail-closed 错误处理与缓存失效回归测试）。 |
| **SwiftLint** (`swiftlint`) | `0.65.1` | 可选（Deep） | Windows 原生（`.local-tools/swiftlint/`） | 仅启用 15 条基于 SwiftSyntax 的正确性/安全规则（见 [`BuildScripts/local_checks/swiftlint.local.yml`](../BuildScripts/local_checks/swiftlint.local.yml)），不开启风格/格式噪声，也不依赖 SourceKit。未安装时明确报 `UNAVAILABLE`，不阻塞 Fast 检查。 |
| **xcross** (`arxdeus/xcross`) | 社区上游（可选） | 可选（Deep） | Windows 原生 / WSL | 仅当开发者在合规环境自行准备了官方 `Xcode.xip` Darwin SDK 时可选接入诊断（见第八节评估）。默认未安装，明确报 `UNAVAILABLE`。 |

### 2.2 Windows 原生与 WSL 运行策略

- **优先 Windows 原生工具链**：当前验证环境为 Windows 11 (AMD64)，虽已安装 WSL 2 (`Ubuntu-22.04`)，但 Swift `6.4.4`、Clang `21.1.6`、`ast-grep 0.51.3` 与 Python `3.12` 均可原生运行，无需路径映射（`/mnt/c/...`）、行尾/编码转换或 WSL 启动开销，且在受限终端沙箱中也能直接运行全部 Fast 检查（总耗时约 `12–13s`）。
- **WSL 兼容支持**：[`BuildScripts/local_checks/tool_registry.py`](../BuildScripts/local_checks/tool_registry.py) 内置了 WSL 发行版检测与路径转换辅助函数；如果开发者处于 Linux / WSL 原生环境，同样可直接运行同一套脚本。

---

## 三、首次环境初始化

使用可重复执行的安装与自检脚本 [`BuildScripts/setup-local-tools.py`](../BuildScripts/setup-local-tools.py)：

```powershell
# 1. 检查当前环境已安装工具状态
python BuildScripts/setup-local-tools.py --check

# 2. 自动安装缺少的必需工具（官方 Swift 6.4.4 + ast-grep 0.51.3，Clang 随 Swift 自带）
python BuildScripts/setup-local-tools.py

# 3. 如需同时安装可选 SwiftLint 0.65.1（依赖可稳定访问 GitHub Releases）
python BuildScripts/setup-local-tools.py --with-optional
# 或单独安装某一项：
python BuildScripts/setup-local-tools.py --tools swiftlint
```

工具安装位置与工作区隔离：
- 官方 Swift 工具链（含 `swiftc`、`swift-frontend`、`clang`）：用户级安装在 `%LOCALAPPDATA%\Programs\Swift\`（通过 `winget install --exact --id Swift.Toolchain --version 6.4.4 --scope user`）。
- `ast-grep`（及可选 `swiftlint`）：安装在仓库根目录下 `.local-tools/`；本地解析响应文件与 Swift 模块缓存位于 `.local-check-cache/`。两者均已加入 `.gitignore`，**不会污染 Git 工作区，也不会成为 App 运行时依赖**。

安装后运行环境体检：

```powershell
python BuildScripts/check-local.py --doctor
python BuildScripts/check-local.py --doctor --json
```

---

## 四、日常验收命令与状态语义

统一入口脚本：[`BuildScripts/check-local.py`](../BuildScripts/check-local.py)

### 4.1 常用模式

| 命令 | 定位 | 典型耗时（本机实测） | 包含内容 |
| --- | --- | --- | --- |
| `python BuildScripts/check-local.py --doctor` | 环境自检 | `< 1s` | 检查各工具路径、版本、Darwin SDK / WSL 状态、可用能力与未覆盖边界。 |
| `python BuildScripts/check-local.py --changed` | 开发中快速增量检查 | `~1–13s`（升级全量时同 `--fast`） | 自动识别 Git 暂存/未暂存/未跟踪/重命名/删除变更；修改头文件、Bridging Header、`project.pbxproj`、`Package.resolved`、新增/删除/重命名源码或修改检查脚本本身时，**自动升级为全量扫描**并在报告中说明原因。 |
| `python BuildScripts/check-local.py --fast` | **默认提交前必需检查** | `~18–20s` | 全部 11 项必需检查：`swift-parse`、`ast-grep-rules`、`clang-c-syntax`、`objc-symbols-and-macros`、`objcpp-compatibility`、`swift-objc-bridge`、`swift-objc-interop`、`swiftui-and-imports`、`xcode-project-integrity`、`logging-policy`、`python-unit-tests`，以及 `objc-apple-sdk-compile`（`UNSUPPORTED`）。 |
| `python BuildScripts/check-local.py --deep` | 深度语义检查 | `~14s`（常规终端） | 在 `--fast` 基础上增加：`swift-foundation-typecheck`（真实 `swiftc -typecheck`）、可选 `swiftlint-correctness`、可选 `xcross-darwin-semantic`。 |
| `python BuildScripts/check-local.py --all` | 完整本地验收 | `~14s` | 等同全量 Scope + Deep 全部检查。 |
| `python BuildScripts/check-local.py --all --json` | 机器可读报告 | `~14s` | 输出标准 JSON（含 `mode`、`counts`、`results`、`diagnostics`、`unsupported_areas`、`exit_code`），供 Agent 或脚本解析。 |

> 说明：若当前终端的 `python` 指向不可访问的 Microsoft Store 应用执行别名，请使用真实安装路径（例如本机为 `C:\Users\shuhangli\AppData\Local\Programs\Python\Python312\python.exe`）。

### 4.2 状态与退出码语义

- **检查项状态**：
  - `PASS`：检查已实际执行且无 `ERROR` 级别诊断。
  - `FAIL`：发现至少一条 `ERROR` 级别诊断，或必需工具运行崩溃/超时。
  - `SKIPPED`：当前增量 Scope 中没有匹配的目标文件（不会出现在必需全量门禁的静默跳过中）。
  - `UNAVAILABLE`：工具未安装或当前受限运行环境无法拉起（例如受限沙箱阻止 `swiftc` 驱动创建子进程）；若该项为**必需检查**，则总退出码为 `2`；若为**可选检查**，明确提示缺失原因而不伪造 `PASS`。
  - `UNSUPPORTED`：该类编译/验证本身依赖 Apple 专有 SDK 或 macOS 工具链（如 Objective-C 针对 UIKit/Metal 编译），在非 macOS 上永久归类为 `UNSUPPORTED`。
- **进程退出码**：
  - `0`：全部已执行必需检查均为 `PASS`（允许存在明确的 `UNSUPPORTED` 或可选 `UNAVAILABLE`）。
  - `1`：至少一项检查为 `FAIL`（存在错误诊断或测试失败）。
  - `2`：本地环境缺失必需工具或检查参数错误（`environment_incomplete = true`）。

---

## 五、已覆盖 vs 未覆盖错误类别矩阵

| 类别 | 本地非 macOS 覆盖状态 | 执行工具 / 规则 | 典型可捕获问题 / 限制说明 |
| --- | --- | --- | --- |
| **Swift 语法与声明结构** | **已覆盖** | `swift-frontend -parse` | 括号失配、非法声明、无效属性/泛型语法、Swift 5 模式解析错误（覆盖全部 92 个第一方 `.swift` 文件）。 |
| **SwiftUI `@State` 与 ObjC 枚举名冲突** | **已覆盖** | `ast-grep` (`swift-bare-state-collision`) + `swift-objc-bridge` | 捕获裸 `@State` 与 `Bridging-Header` 中 Objective-C `NS_ENUM(..., State)` 碰撞，强制使用 `@SwiftUI.State`。 |
| **SwiftUI 跨文件隐式 `private init`** | **已覆盖** | `swiftui-and-imports` (`swiftui-private-memberwise-init`) | 捕获 `struct` 含 `private var`（如 `@SwiftUI.State private var`）或无默认值 `private let` 且未声明显式 `init`，却被其他文件直接 `MyView(...)` 构造的问题；正确排除带默认值的 `private let`。 |
| **属性包装器 `init` 非法赋值** | **已覆盖** | `ast-grep` (`swift-property-wrapper-init-assign`) | 捕获在 `init(...)` 中对 `@StateObject` 或带默认值的 `@ObservedObject` 执行 `self.prop = ...`（应使用 `_prop = StateObject(wrappedValue: ...)`）。 |
| **Swift 缺失系统框架导入** | **已覆盖** | `ast-grep` + `swiftui-and-imports` | 捕获使用 `SecRandomCopyBytes`/`kSec*` 缺 `import Security`、`CC_SHA256`/`CCHmac` 缺 `import CommonCrypto`、`OSLog`/`Logger` 缺 `import os` 等。 |
| **ObjC/C 枚举常量与桥接函数一致性** | **已覆盖** | `ast-grep` (`c-invalid-vl-log-level`) + `objc-symbols-and-macros` | 捕获 `VL_LOG_DEBUG`/`VL_LOG_INFO` 等不存在的日志等级宏、以及未在 `NativeLogBridge.h`/`Logger.h` 声明的 `vl_log_*` 函数调用。 |
| **Swift ↔ Objective-C 跨语言桥接与互操作** | **已覆盖（官方 Swift AST 级）** | `swift-objc-bridge` + `swift-objc-interop` | 检查 `VoidLink-Bridging-Header.h` 所有 `#import` 存在（自动识别 Core Data 生成头）及 C 桥接符号；基于官方 `swift-frontend -dump-parse` 按 Target 与平台（iOS/tvOS）建立完整 Swift `@objc` 接口索引并应用精确 `Decl.cpp` 介词规则，校验显式/隐式 Selector、初始化器、默认参数、属性读写、继承/Extension、类/实例区分、Target Membership 与 `#if TARGET_OS_TV`；外部 Apple 父类继承调用与动态 `id`/`performSelector:` 显式统计为“缺少 Apple SDK 无法验证”。 |
| **SDK 无关 C/C++ 头文件与源码语义** | **已覆盖（真实 Clang）** | `clang -fsyntax-only` | 真实编译检查 `NativeLogBridge.h`（C11 & C++17）、`Limelight.h`（含 `libs/opus/include/opus`）及 `third_party/moonlight-audio-haptics`。 |
| **纯 Foundation Swift 真实类型检查** | **部分覆盖（Deep，常规终端）** | `swiftc -typecheck` | 对不依赖 Apple UIKit/SwiftUI/ObjC 桥接的 `AppMetadataModels.swift` + `AppMetadataLoader.swift` 执行真实 Swift 6.4 类型检查。 |
| **iOS 14.0 Deployment Target Availability** | **启发式告警覆盖** | `swiftui-and-imports` (`ios-availability-guard`) | 检测高版本 API（如 iOS 15+ `.searchable`/`.refreshable`、iOS 16+ `NavigationStack`/`UIWindowScene.GeometryPreferences`）在未加 `@available` / `#available` 保护时的潜在不兼容。 |
| **Xcode 工程 / 资源 / 策略完整性** | **已覆盖** | `xcode-project-integrity` + `logging-policy` | `project.pbxproj` 括号配平与重复编译源告警、一等源码是否遗漏注册至 `VoidLink`/`VoidLinkTests` Target、`VoidLink.xcscheme` `<Testables>`、`Package.resolved` JSON、`.xcstrings` JSON、`Info.plist` XML、Core Data `virtualIP` 保留、EasyTier & 上游 ICP/公司名防回退、日志与隐私规范。 |
| **依赖 Apple SDK 的完整 Swift / ObjC 语义编译** | **未覆盖（需 macOS/Xcode）** | `objc-apple-sdk-compile` (`UNSUPPORTED`) | 涉及 UIKit、SwiftUI、Metal、AVFoundation、VideoToolbox、CoreData、GameController、StoreKit、SwiftPM (`SVGKit`/`CocoaLumberjack`) 与完整模块间类型推断。 |
| **Core Data / Metal / Storyboard / 链接 / XCTest / IPA** | **未覆盖（需 macOS/Xcode）** | macOS CI (`build.yml` / `test.yml`) | `momc` (`Limelight.xcdatamodeld`)、`metal` (`Shaders.metal`)、`ibtool` (`.storyboard`)、iOS 原生静态库链接、`xcodebuild test` 真跑 9 套 XCTest、Unsigned IPA 打包。 |

---

## 六、历史 macOS CI 编译错误回归映射表

针对近期 `dev` 分支在 macOS CI 中暴露并修复的真实编译错误，本体系均已建立**通用静态规则**与**正反例自动回归测试**（见 [`BuildScripts/tests/test_local_validation.py`](../BuildScripts/tests/test_local_validation.py)）：

| 历史修复 Commit | macOS CI 实际编译错误 | 本地检出能力 | 对应规则 / 检查器 | 回归测试函数 |
| --- | --- | --- | --- | --- |
| `726cf9af` | `AboutBuildInfoView` 含 `@SwiftUI.State private var copiedDiagnostics` 导致隐式 `init` 为 `private`，在 `AboutView.swift` 调用报 `initializer is inaccessible due to 'private' protection level` | **可检出（ERROR）** | `swiftui-and-imports` / `swiftui-private-memberwise-init` | `test_swiftui_private_memberwise_init_positive_and_exceptions` |
| `be2eda77` | `DiagnosticsSettingsView` 构造 `@ObservedObject` 时在 `init` 中错误赋值或缺少包装器初始化 | **可检出（ERROR）** | `ast-grep` / `swift-property-wrapper-init-assign` | `test_ast_grep_property_wrapper_init_assign_and_exceptions` |
| `ee13056a` | `LogCoreTypes.swift` 调用 `SecRandomCopyBytes` 缺失 `import Security` | **可检出（ERROR）** | `ast-grep` / `swift-missing-security-import` + `swiftui-and-imports` | `test_swift_missing_security_and_commoncrypto_imports` |
| `ee13056a` | 多个 `.m` 文件使用不存在的 `VL_LOG_DEBUG` / `VL_LOG_INFO`（应为 `VL_LOG_LEVEL_*`） | **可检出（ERROR）** | `ast-grep` / `c-invalid-vl-log-level` + `objc-symbols-and-macros` | `test_objc_invalid_vl_log_level_and_undeclared_func` |
| `64d6b82a` | `AboutComponents.swift`、`AboutDetailViews.swift`、`DiagnosticsSettingsView.swift`、`DiagnosticsLogViewerView.swift` 中 17 处裸 `@State` 与 Bridging Header 中 ObjC `State` 枚举冲突，报 `'State' is ambiguous for type lookup` | **可检出（ERROR）** | `ast-grep` / `swift-bare-state-collision` + `swift-objc-bridge` | `test_swiftui_bare_state_collision_with_objc_enum` |
| 2026-12-16 审计修复 | `LogStorageManager.swift:581` 非逃逸闭包参数 `filter` / `onEvent` 被 Optional 逃逸闭包捕获 | **可检出（ERROR）** | `swiftui-and-imports` / `swift-non-escaping-closure-capture` + `swiftc -emit-sil` | `test_swift_non_escaping_closure_captured_by_optional_or_async_closure` |
| 2026-12-16 审计修复 | `BuildScripts/build-ios-deps.sh` OpenSSL 3.3.2 Simulator `./Configure` 拆分传递 `-arch "${TARGET_ARCH}"` 导致 `target already defined (offending arg: arm64)` | **可检出（ERROR）** | `xcode-project-integrity` / `build-openssl-configure-split-arch` + `test_build_ios_deps_script.py` | `test_build_ios_deps_openssl_split_arch_detector` |
| 2026-12-16 审计修复 | `VoidLink/Utility/Logger.h:19` 子路径 `#import "Diagnostics/Bridge/NativeLogBridge.h"` 无法解析，且 `NativeLogBridge.h` `#ifdef __OBJC__` 中函数缺少 `extern "C"` 导致 `.mm`/`.m` 链接符号名改编失配 | **可检出（ERROR）** | `objc-symbols-and-macros` / `objc-header-subpath-not-found` + `objcpp-compatibility` / `cross-lang-missing-extern-c` & `cross-lang-missing-impl` & `cross-lang-param-count-mismatch` | `test_objc_header_subpath_not_found_check`、`test_cross_language_extern_c_linkage_and_impl_parity` |
| 2026-12-16 审计修复 | Objective-C++（`.mm`）未开启 `-fcxx-modules` 时直接或经多层头文件 / `<Module>-Swift.h` 间接引入 `@import`（如 `NativeLogBridge.mm`） | **可检出（ERROR）** | `objcpp-compatibility` / `objcpp-at-import-without-cxx-modules`（按 Target/Config/文件级 `COMPILER_FLAGS` 解析并支持循环依赖与合法 `-fcxx-modules` 豁免） | `test_objcpp_direct_indirect_multilayer_and_swift_bridging_at_import`、`test_objcpp_circular_includes_terminate_cleanly`、`test_objcpp_respects_legitimate_cxx_modules_target_and_file_flags` |
| 2026-12-16 审计修复 | `VoidLinkTests/*.swift` 缺失 `import UIKit` / `import CoreGraphics` 及 Swift `os_unfair_lock_lock(&lock)` 存储属性取地址独占访问风险 | **可检出（ERROR）** | `swift-missing-framework-import`（测试目标）+ `ast-grep` / `swift-os-unfair-lock-address` | `test_swift_missing_uikit_and_coregraphics_imports_in_tests`、`test_ast_grep_os_unfair_lock_address_rule` |
| `aceac0ed` (CI #19) | `DiagnosticsViewController.swift:16` `@objc init(inStreamMode: Bool = false)` 因首词 `"in"` 属于 Swift 介词列表而隐式导出 `initInStreamMode:`，导致 `StreamFrameViewController.m:1359` 调用 `initWithInStreamMode:` 报 `no visible @interface ... declares the selector` | **可检出（ERROR）** | `swift-objc-interop` / `objc-swift-preposition-selector-mismatch`（官方 `swift-frontend -frontend -dump-parse` AST + `Decl.cpp` 30 词介词规则 + Target/平台感知全项目索引） | `SwiftObjCInteropTests`（6 组测试覆盖 14 类场景，含 `test_ci19_diagnostics_vc_preposition_repro_and_explicit_objc_fix`） |
| `e5cdeb90` (CI #20) | macOS 生产版 Xcode 拒绝实验性 `-enable-experimental-feature ParserASTGen` 且 `/usr/bin/swiftc` shim 导致 `_resolve_swift_frontend` 回退到驱动器；同时 `_dump_and_extract_swift_file` 吞掉异常与非零退出并缓存空结果，造成空索引却错误返回 `PASS` | **可检出（Fail-closed `FAIL`/`UNAVAILABLE`/`UNSUPPORTED`）** | `swift_objc_interop.py` 移除实验性参数并改为标准 `-frontend -dump-parse` + 保留行号 `#if` 平台过滤；`tool_registry.py`/`swift_checker.py` 支持 `xcrun --find` 与 `DEVELOPER_DIR`；严格校验退出码、输出、AST 根节点与版本化缓存 | `SwiftObjCInteropFailClosedAndCrossPlatformTests`（11 组测试覆盖缺失/启动失败/超时/非零退出/不支持参数/空输出/无效 AST/跨 Swift 版本格式/合法空声明/部分失败/缓存失效） |

---

## 七、扩展规则与回归测试指南

### 7.1 新增 `ast-grep` AST 规则

1. 在 `BuildScripts/local_checks/rules/` 下新增 `<lang>-<rule-name>.yml`，显式指定 `id`、`language`（`swift` / `c` / `cpp`）、`severity`（`error` 或 `warning`）、`message`、`note` 与 `rule`。
2. 避免过度特化某一次历史提交中的变量名或文件名，优先从 AST 结构抽象通用模式，并明确排除合法写法（例如 `@ObservedObject` 未赋默认值时在 `init` 中直接赋值是 Swift 5.4+ 合法写法）。
3. 在 [`BuildScripts/tests/test_local_validation.py`](../BuildScripts/tests/test_local_validation.py) 中为新规则同时添加**负例测试（应报错）**与**正例测试（合法代码不应误报）**。
4. 运行 `python BuildScripts/check-local.py --fast` 验证全仓库零误报且所有单测通过。

### 7.2 扩展跨文件或工程级检查与长期维护约束

- 跨文件/Objective-C/Xcode 工程规则分别位于 [`BuildScripts/local_checks/project_checker.py`](../BuildScripts/local_checks/project_checker.py)、[`BuildScripts/local_checks/objcpp_checker.py`](../BuildScripts/local_checks/objcpp_checker.py) 与 [`BuildScripts/local_checks/swift_objc_interop.py`](../BuildScripts/local_checks/swift_objc_interop.py)。
- 新增检查项时必须遵循统一 `Diagnostic` 与 `CheckResult` 模型，并提供清晰的 `file:line:column` 定位与修复 `hint`。
- **CI 编译错误回灌原则**：每当 macOS CI 暴露新的编译、链接或跨语言互操作错误时，应同步评估能否沉淀为通用本地检查规则，并在 [`BuildScripts/tests/test_local_validation.py`](../BuildScripts/tests/test_local_validation.py) 中补充最小化正反例回归测试。
- **禁止特化白名单豁免**：严禁按单文件、单类、单方法硬编码白名单或豁免来规避误报或绕过失败；无法在不依赖 Apple SDK 的条件下可靠推导的接口必须显式标记为无法验证，而非静默跳过或假定通过。

---

## 八、`arxdeus/xcross` 与真实 Darwin SDK 语义检查评估

本任务已基于 [`arxdeus/xcross`](https://github.com/arxdeus/xcross) 官方仓库文档（`README.md`、`docs/swift.md`、`docs/darwin-sdk.md`）对 VoidLink 工程做了针对性技术与合规评估：

### 8.1 实际能力

- 支持在 Windows / Linux 原生环境下解析 `.xcodeproj` / `.xcworkspace` 与 SwiftPM，调用 Swift 6.4+、Clang 20+ 与 `ld64.lld` 19+ 编译混合 Swift / Objective-C / C / C++、处理 Bridging Header 及生成 `<Module>-Swift.h`。
- 与本机已安装的官方 Swift `6.4.4` 和 Clang `21.1.6` 在基础编译器版本上是兼容的。

### 8.2 对 VoidLink 的硬性限制与合规结论

1. **Apple SDK 授权限制（合规边界）**：`xcross` 的 Darwin 语义编译强依赖开发者自行提供官方 `Xcode.xip` 提取的 `iPhoneOS.sdk`。根据 Apple Xcode Software License Agreement，Apple SDK 仅授权在 Apple 品牌硬件上使用；因此本仓库**不自动下载、不内嵌、不提交任何 Apple SDK**，也不要求开发者违规使用。
2. **VoidLink 关键构建环节仍不受支持**：据 `xcross` 官方文档，其显式跳过或不支持：
   - Core Data 模型编译（`momc`）—— VoidLink 强依赖 `Limelight.xcdatamodeld` 自动生成的 `Settings` / `Host` / `App` 类及其头文件；
   - Metal 着色器编译（`VoidLink/Metal/Shaders.metal`）；
   - 非 Launch Screen 的 Storyboard（`ibtool`）；
   - Xcode `PBXShellScriptBuildPhase`（如 `Generate App Metadata & Licenses`）；
   - `VoidLinkTests` 单元测试目标；
   - 此外仓库 `.gitignore` 排除了 `libs/OpenSSL/`，无 macOS 原生依赖构建产物时无法完整链接。
3. **集成结论**：保留为可选 Deep 检查项（[`BuildScripts/local_checks/xcross_checker.py`](../BuildScripts/local_checks/xcross_checker.py)）。仅当用户在合规前提下自行安装 `xcross` 并配置 Darwin SDK 时自动探测并输出诊断；默认环境明确报告 `UNAVAILABLE`，不阻塞也不改动现有 Xcode 工程结构。

---

## 九、常见问题排查

1. **受限沙箱中 `swift-foundation-typecheck` 报 `UNAVAILABLE`（`exit 3221225501` / `0xC000001D`）**：
   - Windows AppContainer 沙箱会拦截 `swiftc.exe` 驱动创建子进程；而在常规开发者 PowerShell / CMD 终端下（已安装 VS 2022 MSVC Build Tools 与 Swift 6.4.4 Windows SDK）可正常 `PASS`（约 `1.3s`）。
   - Fast 模式使用的 `swift-frontend.exe -parse` 为单进程模式，在沙箱与常规终端均可稳定 `PASS`（约 `0.8–0.9s`）。
2. **终端运行 `python` 报 `The file cannot be accessed by the system`**：
   - 这是 Windows 应用执行别名拦截了 Store 占位 `python.exe`。请直接调用实际 Python 3 解释器路径，或在系统 `PATH` 中将真实 Python 目录置于 `%LOCALAPPDATA%\Microsoft\WindowsApps` 之前。
3. **可选 `SwiftLint` 安装下载缓慢或超时**：
   - `SwiftLint` 官方 Release 托管在 GitHub Releases CDN，在部分网络环境下可能限速。它属于可选 Deep 工具，未安装不影响 `--fast` 通过；需要时可单独重试 `python BuildScripts/setup-local-tools.py --tools swiftlint`（支持断点/重新拉取）。
4. **`xcode-project-integrity` 报告 `SceneDelegate.m` 重复编译源 `WARNING`**：
   - 该告警反映上游遗留在 `VoidLink.xcodeproj/project.pbxproj` 中的真实重复 `PBXBuildFile` 条目，级别为 `WARNING`（不阻塞退出码 `0`），记录以提醒后续清理。
