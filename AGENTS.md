# Repository Maintenance Guidelines (VoidLink Fork `dev`)

本文件作为本仓库 `dev` 分支的长期维护约束与关键文档入口，不包含完整依赖清单或历史明细。

## 关键文档入口

- 当前第三方依赖与构建溯源权威文档：[`docs/DEPENDENCIES.md`](docs/DEPENDENCIES.md)
- 历史预编译二进制审计归档：[`docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md`](docs/audits/HISTORICAL_PREBUILT_DEPENDENCIES.md)
- 上游选择性 Backport 同步规范与本地保护清单：[`docs/UPSTREAM_SYNC.md`](docs/UPSTREAM_SYNC.md)
- 第三方版权与许可证声明：[`THIRD-PARTY-NOTICES.txt`](THIRD-PARTY-NOTICES.txt)、[`LICENSE.txt`](LICENSE.txt)、[`licenses/`](licenses/)
- 变更日志：[`CHANGELOG.md`](CHANGELOG.md)

## 第三方依赖文档维护规范

1. **依赖变更必须同步文档**：新增、删除、升级或替换任何第三方依赖（原生库、Git Submodule、SwiftPM 包或仓库内联源码）时，必须同步更新 `docs/DEPENDENCIES.md`（以及必要的 `THIRD-PARTY-NOTICES.txt` 与 `licenses/`）。
2. **构建与链接变更必须同步文档**：修改依赖构建脚本（如 `BuildScripts/build-ios-deps.sh`）、CI 构建流程（`.github/workflows/build.yml`）、编译参数、平台覆盖范围、Xcode 链接方式或依赖许可证时，必须同步更新 `docs/DEPENDENCIES.md`。
3. **当前状态文档保持时效性**：`docs/DEPENDENCIES.md` 仅记录当前实际工程状态，不得长期保留已失效的整改前结论或与当前实现冲突的历史描述。
4. **历史审计独立归档**：历史预编译二进制分析或已完成整改前的审计证据应迁移并保留在 `docs/audits/` 目录下，不得与当前状态文档混合维护。
5. **自动生成元数据与实际配置一致**：变更依赖版本、来源、链接目标或构建方式时，必须同步核查并保持 `BuildScripts/generate-app-metadata.py`、`BuildScripts/app-metadata-static.json` 及相关单元测试与实际构建配置一致。
6. **严禁猜测与混淆溯源概念**：无法验证的依赖版本、来源或构建信息必须明确标记（如 `Unverified` / `Unknown`），不得猜测；严格区分源码存在、版本固定（`Pinned`）、源码编译（`Source-built`）、验证证据（`Verified`）与逐字节可复现构建，不得将单一平台的源码构建覆盖推广到未覆盖平台，也不得将 CI 缓存命中描述为每次构建均重新编译。
