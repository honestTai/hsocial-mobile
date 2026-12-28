<div align="center">

<img src="https://hsocial.app/media/logo.png" width="88" height="88" alt="hsocial logo" />

# hsocial Mobile（iOS 伴侣端）

### 用 iPhone 随时掌控你的整个 AI Agent 工作台。

出门在外也能查看 Mac、Windows 与 Linux 服务器上的 Claude Code / Codex 会话进度、审批敏感操作、审查 Git 改动、收发文件，必要时直接遥控电脑桌面。

**本仓库是开源个人 Agent 工作台 [hsocial](https://github.com/honestTai/hsocial) 的官方开源 iOS 伴侣端与可选自建中继服务，与主仓库和 [hsocial-android](https://github.com/honestTai/hsocial-android) 共用同一套协议，构成完整一体化的跨设备体系。**

<p>
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p>
  <a href="https://github.com/honestTai/hsocial"><img src="https://img.shields.io/badge/%E4%B8%BB%E4%BB%93%E5%BA%93-honestTai%2Fhsocial-111827?style=for-the-badge&logo=github&logoColor=white" alt="hsocial 主仓库" /></a>
  <a href="https://github.com/honestTai/hsocial-android"><img src="https://img.shields.io/badge/Android-hsocial--android-3DDC84?style=for-the-badge&logo=android&logoColor=black" alt="hsocial Android" /></a>
  <a href="https://testflight.apple.com/join/FnP6fz5z"><img src="https://img.shields.io/badge/iOS-TestFlight%20%E5%85%AC%E6%B5%8B-0A84FF?style=for-the-badge&logo=apple&logoColor=white" alt="iOS TestFlight" /></a>
  <a href="https://hsocial.app"><img src="https://img.shields.io/badge/%E5%AE%98%E7%BD%91-hsocial.app-059669?style=for-the-badge&logo=googlechrome&logoColor=white" alt="官网" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-AGPL--3.0-2563EB?style=for-the-badge" alt="AGPL-3.0 许可证" /></a>
  <a href="docs/protocol.md"><img src="https://img.shields.io/badge/%E5%AE%89%E5%85%A8-Noise%20IK%20%E7%AB%AF%E5%88%B0%E7%AB%AF%E5%8A%A0%E5%AF%86-7C3AED?style=for-the-badge" alt="Noise 端到端加密" /></a>
</p>

<p>
  <a href="#-与-hsocial-一体化的多端架构">🧩 一体化生态</a> ·
  <a href="#-核心功能">✨ 核心功能</a> ·
  <a href="#-遥控与远程管理">🖥️ 遥控与管理</a> ·
  <a href="#-收发文件与保存交付物">📦 文件互传</a> ·
  <a href="#-快速开始与源码构建">🚀 快速开始</a> ·
  <a href="#-代码入口">🗂️ 代码结构</a>
</p>

</div>

---

## 🧩 与 hsocial 一体化的多端架构

**hsocial Mobile 不是独立的云端 App**，而是 **[hsocial](https://github.com/honestTai/hsocial)** 的原生 iOS 控制端。所有模型、项目源码、MCP、插件与账号授权都严格留在执行任务的电脑或 Linux 服务器上；手机与电脑之间优先通过 **局域网 Bonjour 直连**，跨网自动走 Tailscale / 虚拟局域网、官方免费零知识中继或你自建的零知识中继（全程 **Noise IK / IKpsk1** 端到端加密，零云端账号）。

| 仓库 | 平台与定位 | 技术栈 | 协议 |
| --- | --- | --- | --- |
| **[honestTai/hsocial](https://github.com/honestTai/hsocial)** | 桌面工作台（macOS / Windows / Linux）、无头 Linux 守护进程、CLI 与 26 工具 MCP 核心 | Tauri v2 + React 19 + Node.js / TypeScript | AGPL-3.0 |
| **[honestTai/hsocial-mobile](https://github.com/honestTai/hsocial-mobile)** *（本仓库）* | **原生 iOS 伴侣端**（主 App、灵动岛/小组件、ReplayKit 投屏）与 **自建零知识中继** | SwiftUI（iOS 17+ / Liquid Glass）+ SwiftTerm + Node.js | AGPL-3.0 |
| **[honestTai/hsocial-android](https://github.com/honestTai/hsocial-android)** | **原生 Android 伴侣端**（1:1 协议与界面对齐，零 GMS 依赖） | Kotlin + Jetpack Compose Material 3 + MediaCodec | AGPL-3.0 |

```mermaid
flowchart LR
    iPhone["📱 hsocial Mobile (iOS)<br/>SwiftUI · 灵动岛 · ReplayKit 投屏"]
    Android["🤖 hsocial Android<br/>Compose M3 · MediaCodec"]
    Transport["🔐 Noise IK / IKpsk1 端到端加密<br/>局域网 Bonjour (TCP 18642) → Tailscale → 零知识中继 (WSS)"]
    Desktop["🖥️ hsocial 桌面工作台<br/>macOS / Windows 主机"]
    Linux["🐧 hsocial Linux 无头节点<br/>7×24 守护进程与云端助理"]

    iPhone <--> Transport
    Android <--> Transport
    Transport <--> Desktop
    Transport <--> Linux
```

<div align="center">
  <img src="https://hsocial.app/media/ios-home.webp" width="260" alt="hsocial iOS 伴侣端扫码配对" />
  <br /><sub><b>hsocial Mobile（iOS）</b> —— 扫码或输入 8 位短码配对，核对 6 位确认码即可控制全部已配对电脑</sub>
</div>

---

## ✨ 核心功能

1. **多设备配对与自动 Mesh 路由**：在桌面端左侧「设备与 Agent」打开「配对与管理设备」，手机扫码或输入 8 位短码后核对两端 6 位确认码即可配对。手机可直连多台主机，也能通过已配对电脑访问它连接的其他节点；同一设备只展示一次，局域网可达时优先直连，跨网自动测速择优。
2. **多设备对话工作台（「对话」页）**：按 **设备 → 文件夹（项目）→ 对话**（含子智能体树与定时会话分组）三层展开。支持新建会话、切换文件夹/分支/Agent/模型/思考强度、流式渲染、运行中插队引导或撤回排队消息、审批高危操作与上下文压缩；已启用的 MCP 由执行端按项目和 Agent 自动挂载。
3. **Git 分支管理与代码差异复核**：在新对话页点分支名或已有会话顶部菜单中切换、新建、跟踪分支（执行端共用该目录的会话会自动刷新）。在执行电脑开启已跟踪文件的 Git 差异共享后，可在手机端逐文件查看工作区与暂存区 diff（共享默认关闭，未跟踪文件与敏感文件自动过滤）。
4. **7×24 云端个人助理（「助理」页）**：助理运行在你的 Linux 服务器上，点底部「助理」直接进入主助理对话，支持切换底座模型与思考强度、从模板新建助理、查看任务台账与长期记忆，邮件等敏感草稿支持原位修改并确认发送。
5. **灵动岛与实时活动**：通过 `HsocialWidgets` 在锁屏与灵动岛实时追踪进行中的任务、待审批操作与定时执行状态。

---

## 🖥️ 遥控与远程管理

### 遥控电脑（「遥控」页）
能否遥控完全由电脑端决定，默认关闭，关闭后立即失效：
- 在电脑「设备与 Agent」→「配对与管理设备」把该手机权限设为写入确认或更高，再开启「允许遥控」（无头 Linux 节点运行 `node desktop/bridge/daemon.mjs set-remote <设备ID> on`）。经另一台电脑转发时，每一跳都必须允许遥控。
- **远程屏幕**：仅查看与操作授权窗口（单次授权 15 分钟，可续期），支持触控板、直接点按、滚动、组合键与横屏操作（macOS 首次使用需开启「辅助功能」与「屏幕录制」）。
- **远程 PTY 终端**：内置 [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)（MIT）交互终端；智能体占用终端、窗口或浏览器时默认只读观看，点「接管」后智能体暂停读写，点「交还」后恢复。
- **工作台隔离浏览器**：打开独立隔离浏览器，不带日常浏览器登录态。
- **iPhone 投屏到电脑**：内置 `HsocialBroadcast` ReplayKit 扩展，将手机画面经 Noise 加密投屏到已配对电脑。

### 管理电脑上的工作台（「管理这台电脑」）
支持远程管理 **MCP 管理中心 v2**（跨 Agent 只读发现、作用域策略、按需共享与连通性检查）、技能、市场插件、Workspace App 通用宿主、模型与供应商、定时任务、智能体安装更新、共享记忆、额度与用量账单、平台账号、项目源码与电脑设置：
- **严格权限分级**：只读可查看工具/市场/用量；写入确认可查看账号与体检；修改配置与查看源码必须由电脑端显式授予「完全访问」。手机无法自行提权。
- **零明文密钥出机**：API Key、Cookie 与供应商密钥始终保存在电脑端，不会回传给手机。

---

## 📦 收发文件与保存交付物

- 在「遥控」页选好电脑打开「互传」，可向电脑发文件、查看收件箱、下载并通过系统分享菜单存入「文件」；电脑发给指定手机的文件会在握手摘要与顶部/标签角标显示待下载数量，在线手机自动刷新，离线文件留存发送端待重连取回。
- 基于 Noise 通道进行 **64 KiB 分块传输 + SHA-256 完整性校验**，单文件上限 **64 MiB**（每台主机收件箱上限 512 MiB / 256 条）。断线或局域网↔中继切换时支持分块重试与**断点续传**。
- 支持在对话或助理中点击交付路径（如 `exports/内容复盘.pptx`）原生预览 Markdown、PDF、CSV、XLSX、PPTX、HTML、SVG、图片与源码（远程预览上限 8 MiB，原件可通过收件箱/共享下载取回）。

---

## 🚀 快速开始与源码构建

### 1. 直接配对体验（TestFlight）
1. 在 macOS / Windows / Linux 安装并启动 **[hsocial 桌面端](https://github.com/honestTai/hsocial/releases/latest)**。
2. 加入 [iOS TestFlight 公测](https://testflight.apple.com/join/FnP6fz5z)（或下方自行编译安装）。
3. 在桌面端开启「配对与管理设备」，手机扫码并核对 6 位确认码即可开始使用。

### 2. 编译与测试 iOS 客户端

需要 macOS、Xcode（iOS 17+，支持 iOS 26/27 Liquid Glass）与 [XcodeGen](https://github.com/yonaskolb/XcodeGen)：

```bash
git clone https://github.com/honestTai/hsocial-mobile.git
cd hsocial-mobile/ios

xcodegen generate
open HsocialMobile.xcodeproj
```

> **真机签名提示**：编译到个人真机前，请在 [ios/project.yml](ios/project.yml) 或 Xcode 的 *Signing &amp; Capabilities* 中将 `DEVELOPMENT_TEAM` 改为你自己的 Apple Developer Team ID。

命令行运行全量 XCTest 单元测试（含 Noise 标准向量与 Node ↔ Swift 互通校验）：

```bash
cd ios
xcodebuild test \
  -project HsocialMobile.xcodeproj \
  -scheme HsocialMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

### 3. 本地局域网模拟宿主机联调（可选）

需同级克隆主仓库 **[honestTai/hsocial](https://github.com/honestTai/hsocial)**（默认读取 `../hsocial/desktop`，或通过 `HSOCIAL_DESKTOP_DIR` 指定）并完成主仓库构建与桌面依赖安装：

```bash
# 纯局域网直连 + Bonjour 广播（无需中继）
node tools/mock-host.mjs --name "MacBook Pro"
# 加 --allow-remote 可体验遥控演示画面与本机真实 shell（仅限在自己的电脑使用）
```

### 4. 自建零知识中继服务器（可选，用于 4G/5G 公网远程）

```bash
cd relay
npm ci

# 本地联调（监听 18640）
npm start

# 生产部署（带访问密钥，配合 Nginx / Caddy 反代 HTTPS）
KEY=$(node src/cli.mjs keygen)
RELAY_ACCESS_KEY="$KEY" RELAY_ORIGIN="https://relay.example.com" RELAY_TRUST_PROXY=1 PORT=18640 npm start
```

Docker Compose 与 Nginx HTTPS/WSS 生产部署模板位于 `relay/deploy/`：

```bash
cd relay/deploy
cp .env.example .env
# 在 .env 中填入 RELAY_ACCESS_KEY 与 RELAY_ORIGIN
docker compose up -d --build
```

启动后，在电脑端 `hsocial` 的「设备互联 → 自建中继」粘贴 `https://relay.example.com#key=<你的 RELAY_ACCESS_KEY>` 即可。

---

## 🗂️ 代码入口

- `ios/HsocialMobile/App/` — 应用入口、`AppModel`、设备路由、主机目录与主导航壳体。
- `ios/HsocialMobile/Core/` — Noise IK/IKpsk1 加密、钥匙串身份存储、局域网/中继传输、RPC 调度、MCP v2 与设备管理模型、分块断点续传 `DeviceTransfers`、遥控与投屏编码。
- `ios/HsocialMobile/Features/` — 对话、助理、遥控、收件箱与文件预览、定时任务、MCP/设备管理、配对、Workspace App 宿主与设置界面。
- `ios/HsocialWidgets/` — 灵动岛、实时活动与主屏小组件。
- `ios/HsocialBroadcast/` — ReplayKit 手机投屏到电脑扩展。
- `ios/HsocialShared/` — App Group 共享状态与投屏票据工具。
- `relay/` — 独立 Node.js 零知识中继服务与 `relay/deploy/` 部署模板。
- `docs/protocol.md` — 端到端通道、配对、文件传输与任务 RPC 协议 1 完整规范。
- `tools/mock-host.mjs` — 真实配对协议模拟电脑端。

---

## 🤝 参与贡献与安全反馈

- 欢迎提交 Issue 与 Pull Request！详见主仓库的 **[贡献指南](https://github.com/honestTai/hsocial/blob/master/docs/zh-CN/contributing.md)** 与 **[安全策略](https://github.com/honestTai/hsocial/blob/master/docs/zh-CN/security.md)**。
- **hsocial** 坚持 **macOS、Windows、Linux、iOS、Android 五端协议与体验一致**，涉及协议或 RPC 变更时请同步协调 [hsocial](https://github.com/honestTai/hsocial)、[hsocial-mobile](https://github.com/honestTai/hsocial-mobile) 与 [hsocial-android](https://github.com/honestTai/hsocial-android)。

---

## 📄 开源协议与致谢

Copyright © 2026 **honestTai-studio**.

本仓库采用 **[GNU Affero General Public License v3.0 (AGPL-3.0)](LICENSE)** 开源协议，与主仓库 **[honestTai/hsocial](https://github.com/honestTai/hsocial)** 保持一致。

终端视图使用 **[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)**（MIT 协议）。
