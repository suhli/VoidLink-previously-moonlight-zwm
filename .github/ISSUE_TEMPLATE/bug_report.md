---
name: Bug report
about: Report a bug in this unofficial VoidLink fork (dev branch)
title: "[Bug]: "
labels: bug
---

> **说明 / Notice**
> 本 Issue 模板仅用于反馈本非官方个人 Fork（`suhli/VoidLink-previously-moonlight-zwm`，`dev` 分支）中的问题。
> 若您使用的是上游 App Store 官方版 VoidLink 或官方 Moonlight 客户端，请前往对应上游仓库反馈，勿将本 Fork 问题反馈至 Moonlight 官方社区。

### 问题分类 / Issue Category（可多选，将 `[ ]` 改为 `[x]`）

- [ ] UI / 界面显示（About、设置、主机列表等）
- [ ] 布局编辑器（网格吸附、缩放、撤销、快捷栏、Profile 管理）
- [ ] 输入与虚拟控制（虚拟按键、锁定/连点、自由摇杆、多指手势、触控、实体手柄）
- [ ] 网络与连接（局域网发现、直连、WOL、配对、USB、外部 VPN）
- [ ] 音视频串流（画面解码、AV1/HEVC/H.264、音频/多声道、麦克风、延迟/花屏）
- [ ] 性能与稳定性（卡顿、发热、内存、闪退/崩溃）
- [ ] 其他

### 构建与版本信息 / Build & Version Info

> 可在应用内 **`关于 > 构建信息`（`About > Build Information`）** 中查看并一键复制。

- **完整 Release 版本 / Full Release Version**：例如 `3.5.23-cus.rc2`（或本地构建标注 `local dev`）
- **Git Commit SHA**：例如 `88cf2bee`
- **安装来源 / Install Source**：GitHub Releases Unsigned IPA 自签 / 本地 Xcode 编译

### 设备与系统环境 / Device & OS

- **设备型号 / Device Model**：例如 `iPhone 16 Pro` / `iPad Pro (M4)`
- **系统版本 / OS Version**：例如 `iOS 26.2` / `iPadOS 26.2`
- **外设情况（如相关）**：实体手柄型号 / 键鼠 / Apple Pencil / 外接显示器

### 服务端与网络环境 / Host Server & Network

- **服务端类型及版本 / Server Software & Version**：例如 `Sunshine 2025.x`、`Apollo x.y.z`、`Sunshine-Foundation x.y.z` 或其他兼容服务端
- **主机系统与显卡驱动 / Host OS & GPU Driver**：例如 `Windows 11 24H2 / NVIDIA 5xx.xx` 或 `AMD / Intel`
- **连接方式 / Network Path**：局域网 Wi-Fi / 有线 / USB 直连 / 外部 VPN（Tailscale / ZeroTier 等）

### 问题描述 / Describe the Bug

简明扼要地描述实际现象与预期行为。

### 复现步骤 / Steps to Reproduce

1. 
2. 
3. 

**相关设置或 Profile 说明（如适用）**：
- 修改过的关键设置（分辨率/帧率/码率/编码器/触控模式/自由摇杆/手势映射等）：
- 复现频率：每次必现 / 偶发（约几次中出现一次）

### 诊断信息与日志 / Diagnostics & Logs

#### 1. 构建诊断摘要（推荐提供）

请打开应用内 **`关于 > 构建信息`（`About > Build Information`）**，点击 **复制诊断信息（`Copy Diagnostics`）** 并粘贴到下方代码块：

```text
（在此粘贴 About > Build Information 复制的诊断摘要）
```

#### 2. 日志导出与诊断报告（适用于 `dev` 统一日志与诊断构建）

> 注：统一日志与诊断模块已合入 `dev` 分支（详细说明见 `docs/DIAGNOSTICS.md`）；较早期的预发布版本（如 `v3.5.23-cus.rc1` / `v3.5.23-cus.rc2`）不包含该入口，仅需提供上方“构建诊断摘要”即可。

若您的构建版本包含 **`日志与诊断`（`Logs & Diagnostics`）**，请按以下步骤收集诊断包并作为附件拖拽至本 Issue：
1. 进入 **`设置 > 其他 > 日志与诊断`**（或串流中通过 **工具箱 > `日志与诊断`**）；
2. 根据需要开启详细诊断或相关模块日志级别，复现问题（建议添加事件标记以定位时间点）；
3. 导出 **`VoidLink-Diagnostics-*.zip`** 诊断报告并附在本 Issue 中。

> **隐私与敏感信息检查提醒（上传前必读）**
> 在公开发布 Issue、粘贴日志或上传诊断 ZIP / 截图前，请务必人工检查并移除任何敏感信息：
> - 即使导出工具已对配对 PIN、密钥、证书、剪贴板内容及原始 IP/MAC 做默认脱敏或排除，仍请解压复核 `diagnostics/` 内的文本/JSON 与您的截图；
> - 确认未暴露公网/内网敏感地址、私人域名、自定义 URL 参数、账号凭证或屏幕中的个人隐私画面。

### 截图 / 录屏 / 崩溃日志（如适用）

如有画面异常、UI 错位或闪退，请附上截图、录屏或 iOS 系统分析崩溃日志（`.ips`）。
