# Repository Maintenance Guidelines (VoidLink Fork `dev`)

本文件作为本仓库 `dev` 分支的长期维护约束与关键文档入口，不包含完整依赖清单、完整日志规范全文或历史明细。

## 关键文档入口

- 长期日志开发规范（唯一权威来源）：[`docs/LOGGING_GUIDELINES.md`](docs/LOGGING_GUIDELINES.md)
- 当前日志与运行时诊断系统架构与使用参考：[`docs/DIAGNOSTICS.md`](docs/DIAGNOSTICS.md)
- 历史日志审计与热路径性能审查归档：[`docs/audits/LOGGING_AUDIT.md`](docs/audits/LOGGING_AUDIT.md)
- 当前第三方依赖与构建溯源权威文档：[`docs/DEPENDENCIES.md`](docs/DEPENDENCIES.md)
- 历史预编译二进制审计归档：[`docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md`](docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md)
- 上游选择性 Backport 同步规范与本地保护清单：[`docs/UPSTREAM_SYNC.md`](docs/UPSTREAM_SYNC.md)
- 第三方版权与许可证声明：[`THIRD-PARTY-NOTICES.txt`](THIRD-PARTY-NOTICES.txt)、[`LICENSE.txt`](LICENSE.txt)、[`licenses/`](licenses/)
- 变更日志：[`CHANGELOG.md`](CHANGELOG.md)

## 日志与运行时诊断开发约束

新增、修改或 Review 业务代码前，**必须**阅读并遵守 [`docs/LOGGING_GUIDELINES.md`](docs/LOGGING_GUIDELINES.md)；需要使用或修改日志基础设施时，参考 [`docs/DIAGNOSTICS.md`](docs/DIAGNOSTICS.md)。

1. **统一使用项目 Logger**：所有应用代码必须使用统一日志接口（Swift 使用 `AppLogger.shared`，Objective-C/C 使用 `VLLog` / `VLLogRateLimited` / `VLLogOnce`），禁止随意新增 `print`、`debugPrint`、`NSLog`、`printf`、`fprintf(stderr, ...)` 等独立日志输出。
2. **Release 必须保留运行时诊断能力**：不得通过 `#ifdef DEBUG` 条件编译移除必要日志埋点，也不得依赖专用 Debug IPA 完成常规问题诊断；`DEBUG` / `TRACE` 默认关闭但必须支持在正常 Release 构建中动态开启。
3. **关键路径必须具备诊断覆盖**：新功能与重要业务模块改动必须同步维护对应日志覆盖；关键状态转换、分支判断依据、失败分支、拒绝/忽略操作原因及异常恢复路径必须有日志，`DEBUG` / `TRACE` 日志应足以还原执行路径及判断依据。
4. **高频与实时路径必须评估性能开销**：日志等级与模块过滤必须先于字符串格式化及诊断专用参数计算；高频输入、渲染、音视频实时回调与异常风暴路径必须使用限速、采样、聚合或有界缓冲，严禁同步日志 I/O 或持关键业务锁写日志。
5. **严禁记录敏感信息**：任何日志等级（含 `TRACE`）均不得记录配对 PIN、salt、认证 Token、`rikey`、密码、私钥、含凭据原始 URL、原始剪贴板内容或用户实际输入文本；主机地址/MAC 等须在产生阶段脱敏或匿名化。
6. **规范检查属于功能验收的一部分**：提交代码前须确保通过 `python3 BuildScripts/check-logging-policy.py` 及相关单元测试；修改日志架构、等级语义、事件模型或性能策略时，必须同步更新 `docs/DIAGNOSTICS.md` 与 `docs/LOGGING_GUIDELINES.md`。

## 第三方依赖文档维护规范

1. **依赖变更必须同步文档**：新增、删除、升级或替换任何第三方依赖（原生库、Git Submodule、SwiftPM 包或仓库内联源码）时，必须同步更新 `docs/DEPENDENCIES.md`（以及必要的 `THIRD-PARTY-NOTICES.txt` 与 `licenses/`）。
2. **构建与链接变更必须同步文档**：修改依赖构建脚本（如 `BuildScripts/build-ios-deps.sh`）、CI 构建流程（`.github/workflows/build.yml`）、编译参数、平台覆盖范围、Xcode 链接方式或依赖许可证时，必须同步更新 `docs/DEPENDENCIES.md`。
3. **当前状态文档保持时效性**：`docs/DEPENDENCIES.md` 仅记录当前实际工程状态，不得长期保留已失效的整改前结论或与当前实现冲突的历史描述。
4. **历史审计独立归档**：历史预编译二进制分析或已完成整改前的审计证据应迁移并保留在 `docs/audits/` 目录下，不得与当前状态文档混合维护。
5. **自动生成元数据与实际配置一致**：变更依赖版本、来源、链接目标或构建方式时，必须同步核查并保持 `BuildScripts/generate-app-metadata.py`、`BuildScripts/app-metadata-static.json` 及相关单元测试与实际构建配置一致。
6. **严禁猜测与混淆溯源概念**：无法验证的依赖版本、来源或构建信息必须明确标记（如 `Unverified` / `Unknown`），不得猜测；严格区分源码存在、版本固定（`Pinned`）、源码编译（`Source-built`）、验证证据（`Verified`）与逐字节可复现构建，不得将单一平台的源码构建覆盖推广到未覆盖平台，也不得将 CI 缓存命中描述为每次构建均重新编译。
