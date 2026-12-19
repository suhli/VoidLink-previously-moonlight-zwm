# Repository Maintenance Guidelines (VoidLink Fork `dev`)

本文件作为本仓库 `dev` 分支的长期维护约束与文档同步索引，不重复各专题文档的完整清单、日志规范全文或历史明细。

## 文档入口索引

- 项目概览与 Fork 声明：[`README.md`](README.md)
- 构建指南（本地 / CI / 平台支持与限制）：[`docs/BUILD.md`](docs/BUILD.md)
- 第三方依赖与构建溯源权威文档：[`docs/DEPENDENCIES.md`](docs/DEPENDENCIES.md)
- 测试与验证指南：[`docs/TESTING.md`](docs/TESTING.md)
- 非 macOS 本地静态检查与开发验收指南：[`docs/LOCAL_VALIDATION.md`](docs/LOCAL_VALIDATION.md)
- 长期日志开发规范（唯一权威来源）：[`docs/LOGGING_GUIDELINES.md`](docs/LOGGING_GUIDELINES.md)
- 当前日志与运行时诊断系统架构与使用参考：[`docs/DIAGNOSTICS.md`](docs/DIAGNOSTICS.md)
- 上游选择性 Backport 同步规范与本地保护清单：[`docs/UPSTREAM_SYNC.md`](docs/UPSTREAM_SYNC.md)
- 变更日志与发布记录：[`CHANGELOG.md`](CHANGELOG.md)
- 历史审计归档目录：[`docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md`](docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md)、[`docs/audits/HISTORICAL_BUILD_NOTES.md`](docs/audits/HISTORICAL_BUILD_NOTES.md)、[`docs/audits/LOGGING_AUDIT.md`](docs/audits/LOGGING_AUDIT.md)、[`docs/audits/LOGGING_FOLLOWUP_AUDIT.md`](docs/audits/LOGGING_FOLLOWUP_AUDIT.md)
- 第三方版权与许可证声明：[`THIRD-PARTY-NOTICES.txt`](THIRD-PARTY-NOTICES.txt)、[`LICENSE.txt`](LICENSE.txt)、[`licenses/`](licenses/)
- Bug 反馈模板：[`.github/ISSUE_TEMPLATE/bug_report.md`](.github/ISSUE_TEMPLATE/bug_report.md)

## 变更类型与文档同步矩阵

执行以下任一类型变更时，**必须同步检查并更新对应文档**，避免同一事实在多处重复维护或彼此冲突：

| 变更类型 | 必须同步核查 / 更新的文档与配置 |
| --- | --- |
| **功能变更**（新增/修改/移除面向用户的功能、设置或 UI 入口） | `CHANGELOG.md`（记入 `[Unreleased]`）；涉及核心特性或定位变更时同步更新 `README.md`（中英文一致）；涉及验证项时更新 `docs/TESTING.md`；涉及日志/诊断反馈流程时检查 `docs/DIAGNOSTICS.md` 与 `.github/ISSUE_TEMPLATE/bug_report.md`。 |
| **第三方依赖变更**（新增、删除、升级、替换原生库、Submodule、SwiftPM 或内联源码） | `docs/DEPENDENCIES.md`、`THIRD-PARTY-NOTICES.txt`、`licenses/`、`BuildScripts/generate-app-metadata.py`、`BuildScripts/app-metadata-static.json` 及对应单元测试。 |
| **构建方式变更**（`BuildScripts/*`、`.github/workflows/build.yml`、Xcode 链接/编译参数、平台支持范围或缓存策略） | `docs/BUILD.md`、`docs/DEPENDENCIES.md`、`CHANGELOG.md`。 |
| **测试方式变更**（新增/移除 XCTest、Python 测试、静态检查或 CI 校验门禁） | `docs/TESTING.md`、`docs/LOCAL_VALIDATION.md`（涉及本地静态检查工具或规则时）；影响防回退检查清单时同步更新 `docs/UPSTREAM_SYNC.md`。 |
| **日志与诊断架构变更**（日志接口、等级语义、事件模型、脱敏规则、导出格式或性能策略） | `docs/DIAGNOSTICS.md`、`docs/LOGGING_GUIDELINES.md`、`BuildScripts/check-logging-policy.py` 及对应单测。 |
| **架构与上游同步约束变更**（新增本 Fork 独立模块、高冲突文件、核心兼容性保护或 Backport 策略调整） | `docs/UPSTREAM_SYNC.md`、`AGENTS.md`（如需补充文档索引）。 |
| **发版 / 打 Tag**（创建新的 GitHub Release Tag） | `CHANGELOG.md`（仅按实际 Git Release Tag 与真实 Commit 归档，不得虚构日期或版本号）。 |

## 日志与运行时诊断开发约束

新增、修改或 Review 业务代码前，**必须**阅读并遵守 [`docs/LOGGING_GUIDELINES.md`](docs/LOGGING_GUIDELINES.md)；需要使用或修改日志基础设施时，参考 [`docs/DIAGNOSTICS.md`](docs/DIAGNOSTICS.md)。

1. **统一使用项目 Logger**：所有应用代码必须使用统一日志接口（Swift 使用 `AppLogger.shared`，Objective-C/C 使用 `VLLog` / `VLLogRateLimited` / `VLLogOnce`），禁止随意新增 `print`、`debugPrint`、`NSLog`、`printf`、`fprintf(stderr, ...)` 等独立日志输出。
2. **Release 必须保留运行时诊断能力**：不得通过 `#ifdef DEBUG` 条件编译移除必要日志埋点，也不得依赖专用 Debug IPA 完成常规问题诊断；`DEBUG` / `TRACE` 默认关闭但必须支持在正常 Release 构建中动态开启。
3. **关键路径必须具备诊断覆盖**：新功能与重要业务模块改动必须同步维护对应日志覆盖；关键状态转换、分支判断依据、失败分支、拒绝/忽略操作原因及异常恢复路径必须有日志，`DEBUG` / `TRACE` 日志应足以还原执行路径及判断依据。
4. **端到端有界队列与高频/实时路径非阻塞**：日志等级、模块过滤及限速判断必须先于字符串格式化及诊断专用参数计算；所有待写日志队列必须同时约束事件数与字节数（禁止转交下游无界 `DispatchQueue`），高频输入、渲染、串流断流与音视频实时回调严禁执行 `flushSync` / `ioQueue.sync` 或持关键业务锁写日志。
5. **严禁记录敏感信息（先脱敏后截断）**：任何日志等级（含 `TRACE`）均不得记录配对 PIN、salt、认证 Token、`rikey`、密码、私钥、含凭据原始 URL、原始剪贴板内容或用户实际输入文本；主机 IP（IPv4/IPv6）/MAC 等须在产生阶段使用不导出的临时密钥 HMAC 匿名化，且脱敏必须早于长度截断。
6. **严格诊断范围、可执行测试与实测性能原则**：诊断导出必须严格遵守所选会话/时间/文件范围，不得在空范围时回退至全局内存日志或给历史日志伪造当前版本信息；新增 XCTest 必须正式加入 `VoidLinkTests` Target 与共享 Scheme；严禁将未执行测试标为通过或写入未经实测的性能数字；提交前须通过 `python3 BuildScripts/check-logging-policy.py` 及全部 `BuildScripts/tests` 单测，并在架构变更时同步更新 `docs/DIAGNOSTICS.md` 与 `docs/LOGGING_GUIDELINES.md`。

## 非 macOS 本地静态检查与开发验收约束

在 Windows / Linux 等非 macOS 环境修改代码时，**必须**执行本地静态检查与开发验收流程，完整工具清单、规则说明与边界见 [`docs/LOCAL_VALIDATION.md`](docs/LOCAL_VALIDATION.md)：

1. **首次或环境异常时先做体检**：执行 `python BuildScripts/check-local.py --doctor`；缺少必需工具（官方 Swift、Clang、`ast-grep`）时先运行 `python BuildScripts/setup-local-tools.py` 安装并复验，无法安装时必须明确报告阻塞原因，不得跳过检查或伪造通过。
2. **代码修改后的最低必跑验收命令**：
   - 修改 Swift、Objective-C、C/C++、Header、`VoidLink.xcodeproj`、`Package.resolved`、`.xcstrings`、`Info.plist` 或 `BuildScripts/*` 后，**提交或宣布完成前必须运行 `python BuildScripts/check-local.py --fast` 且全部必需检查返回 `PASS`（退出码 `0`）**；在具备宿主 Swift SDK 的常规终端下，推荐运行 `python BuildScripts/check-local.py --all` 以同时执行纯 Foundation 模块真实 `swiftc -typecheck`。
   - 仅在迭代修改单一实现文件且未改动公共接口时可使用 `python BuildScripts/check-local.py --changed` 做快速反馈；一旦涉及头文件（`.h`/`.hpp`）、`VoidLink-Bridging-Header.h`、`project.pbxproj`、`Package.resolved`、新增/删除/重命名源码文件、跨文件 API 变更或提交前最终验收，**必须运行全量检查**（`--changed` 也会对上述高风险变更自动升级为全量）。
3. **失败闭环与禁止绕过规则**：若本地检查返回 `FAIL`（退出码 `1`），必须根据诊断定位修复代码并**重新运行直到完全通过**，才可提交或向用户报告完成；禁止为迎合静态检查而削弱类型安全、修改正常业务逻辑、引入 Apple SDK Stub 层、或删除/放宽已有检查规则。
4. **严格区分检查状态与 macOS CI 边界**：
   - 必需检查报 `UNAVAILABLE`（退出码 `2`）属于环境未就绪，必须安装工具或如实上报阻塞；可选工具（`SwiftLint`、`xcross`）或 Apple SDK 编译项报 `UNAVAILABLE` / `UNSUPPORTED` 时须如实记录，**严禁将静态检查 `PASS` 描述为 iOS 编译通过、XCTest 已实跑通过或 IPA 可直接运行**。
   - 依赖 Apple SDK 的完整 Swift/Objective-C 语义编译、Core Data `momc`、Metal `Shaders.metal`、Storyboard `ibtool`、原生静态库链接、`VoidLinkTests` 实跑及 Unsigned IPA 打包仍必须由 macOS / Xcode CI 最终验证，汇报结果时应明确列出上述待 macOS 复验项。
5. **CI 编译错误回灌与通用规则演进**：
   - 每当 macOS CI 暴露新的编译、链接或跨语言互操作错误时，除修复业务代码外，必须同步分析本地静态检查的遗漏根因，评估补齐通用、结构化的本地检查规则，并在 `BuildScripts/tests/test_local_validation.py` 补充最小化正反例回归测试。
   - 严禁通过按单文件、单类、单方法硬编码特化白名单或临时豁免来掩盖误报或追求表面通过；对跨语言调用的一方 Swift 接口优先显式声明稳定的 `@objc(...)` Selector。

## macOS 本地开发验证与构建闭环约束

在具备 Xcode 26+ 的本地 macOS 环境开发与修复代码时，**必须**复用仓库现有脚本建立本地验证闭环（完整命令见 [`docs/BUILD.md`](docs/BUILD.md) 与 [`docs/TESTING.md`](docs/TESTING.md)），优先于推送远程 CI 之前发现并解决所有编译、链接与测试问题：

1. **环境检查与依赖复用**：首次进入或切换工具链后先运行 `bash BuildScripts/check-macos-env.sh`；缺少子模块、原生依赖或 SwiftPM 缓存时运行 `bash BuildScripts/bootstrap-macos.sh --platform both`（幂等复用既有 `build/deps-ios-*` 与 `build/SourcePackages`，避免重复编译原生库）。
2. **先静态检查与调用方排查，再增量构建**：
   - 修改代码后先运行 `python3 BuildScripts/check-local.py --fast`（必需项全部 `PASS`、退出码 `0`）；若改动跨语言公共接口（`@objc`、Bridging Header、Protocol/Delegate、C/ObjC 头文件），必须全局排查全部调用方，不依赖编译器逐个暴露。
   - 日常迭代优先使用工作区隔离的 `-derivedDataPath "$PWD/build/DerivedData"` 与 `-clonedSourcePackagesDirPath "$PWD/build/SourcePackages"` 执行**无签名 `iphoneos` `arm64` 增量构建**，不要对每次小改动执行全量 Clean Build 或 IPA 打包。
3. **按变更范围分级交付验收**：
   - **常规业务/单模块改动**：交付前须通过 `check-local.py --fast`、无签名 `iphoneos` `arm64` Debug 构建，以及关联 `VoidLinkTests` 单元测试。
   - **跨文件公共接口 / Bridging Header / `.xcodeproj` / SwiftPM / 原生依赖 / 构建与打包脚本改动**：交付前须执行完整的 `iphoneos` `arm64` Debug + Release 构建（涉及头文件、依赖或构建配置变更时加跑 Clean Build）、`iphonesimulator` `arm64` 编译与全量 `VoidLinkTests`（`xcodebuild test`）；涉及打包、元数据或原生依赖时须同步验证无签名 IPA 产物与 `generate-app-metadata.py --verify-bundle`。
4. **提交前工作区与基线保护**：
   - 禁止提交由 `build-ios-deps.sh --install-to-repo` / `--install-only` 覆盖的 `libs/` 本地编译产物；
   - 禁止通过注释业务代码、降级 SDK/Deployment Target、关闭编译器警告或修改正式签名配置来绕过错误；
   - 仅在本地静态检查、对应范围构建与自动化测试全部通过后再建议提交代码，并如实区分编译通过、Simulator 实测与真机待验证边界。

## 文档与依赖维护通用约束

1. **当前状态文档保持时效性**：`docs/DEPENDENCIES.md`、`docs/BUILD.md`、`docs/TESTING.md`、`docs/DIAGNOSTICS.md` 仅描述当前 `dev` 分支实际工程状态，不得长期保留已失效的整改前结论或与当前实现冲突的历史描述。
2. **历史审计独立归档**：历史预编译二进制分析、过时构建说明或已完成整改前的审计证据统一归档至 `docs/audits/`，不得与当前状态文档混合维护。
3. **不提前声明未合入或未验证功能**：尚未提交/合入或尚未验证的模块、平台与测试必须如实标明状态与限制，不得将未执行测试标为通过，不得将单一平台（如 iOS `arm64` CI）的覆盖范围推广至未覆盖平台（如 Simulator / tvOS）。
4. **自动生成元数据与实际配置一致**：变更依赖版本、来源、构建模式或链接配置时，须同步保持 `BuildScripts/generate-app-metadata.py`、`BuildScripts/app-metadata-static.json` 及其单元测试一致。
5. **严禁猜测与混淆溯源概念**：无法验证的依赖版本、来源或构建信息必须明确标记（如 `Unverified` / `Unknown`），严格区分源码存在、版本固定（`Pinned`）、源码编译（`Source-built`）、验证证据（`Verified`）与逐字节可复现构建，不得将 CI 缓存命中描述为每次构建均重新编译。
6. **保留合法版权与许可证声明**：任何文档整理均不得删除仍然有效的第三方版权声明、归属说明或修改 `LICENSE.txt`。
