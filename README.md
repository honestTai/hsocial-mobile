<div align="center">

<img src="https://hsocial.app/media/logo.png" width="88" height="88" alt="hsocial logo" />

# hsocial Mobile (iOS)

### Control your entire AI agent workspace from your iPhone.

Check live Claude Code &amp; Codex sessions, approve sensitive actions, review Git diffs, transfer files, or take over your Mac/Windows desktop — anywhere, with end-to-end encryption.

**hsocial Mobile is the official open-source iOS companion &amp; self-hosted relay for [hsocial](https://github.com/honestTai/hsocial).**

<p>
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a>
</p>

<p>
  <a href="https://github.com/honestTai/hsocial"><img src="https://img.shields.io/badge/Core%20%26%20Desktop-honestTai%2Fhsocial-111827?style=for-the-badge&logo=github&logoColor=white" alt="hsocial Main Repo" /></a>
  <a href="https://github.com/honestTai/hsocial-android"><img src="https://img.shields.io/badge/Android-hsocial--android-3DDC84?style=for-the-badge&logo=android&logoColor=black" alt="hsocial Android" /></a>
  <a href="https://testflight.apple.com/join/FnP6fz5z"><img src="https://img.shields.io/badge/iOS-TestFlight%20Beta-0A84FF?style=for-the-badge&logo=apple&logoColor=white" alt="iOS TestFlight" /></a>
  <a href="https://hsocial.app"><img src="https://img.shields.io/badge/Website-hsocial.app-059669?style=for-the-badge&logo=googlechrome&logoColor=white" alt="Website" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-AGPL--3.0-2563EB?style=for-the-badge" alt="AGPL-3.0 License" /></a>
  <a href="docs/protocol.md"><img src="https://img.shields.io/badge/Crypto-Noise%20IK%20E2EE-7C3AED?style=for-the-badge" alt="Noise E2EE" /></a>
</p>

<p>
  <a href="#-part-of-one-unified-hsocial-system">🧩 Ecosystem</a> ·
  <a href="#-core-capabilities">✨ Features</a> ·
  <a href="#-security--trust-boundaries">🔒 Security</a> ·
  <a href="#-quick-start">🚀 Quick Start</a> ·
  <a href="#-repository-layout">🗂️ Code Layout</a> ·
  <a href="#-license">📄 License</a>
</p>

</div>

---

## 🧩 Part of One Unified hsocial System

**hsocial Mobile is not a standalone cloud app** — it is the native iOS remote control plane of **[hsocial](https://github.com/honestTai/hsocial)**. Your models, projects, MCP servers, credentials, and execution engines stay strictly on your own macOS, Windows, or Linux machines. Your iPhone pairs directly over **Noise IK / IKpsk1** (LAN/Bonjour first, Tailscale/VPN, or zero-knowledge relay fallback) with zero cloud accounts.

| Repository | Platform / Role | Tech Stack | License |
| --- | --- | --- | --- |
| **[honestTai/hsocial](https://github.com/honestTai/hsocial)** | Desktop Workbench (macOS / Windows / Linux), Headless Linux Daemon, CLI &amp; 26-tool MCP Core | Tauri v2 + React 19 + Node.js / TypeScript | AGPL-3.0 |
| **[honestTai/hsocial-mobile](https://github.com/honestTai/hsocial-mobile)** *(this repo)* | **Native iOS Companion** (`HsocialMobile`, Widgets, ReplayKit Screen Share) &amp; **Self-Hosted Zero-Knowledge Relay** | SwiftUI (iOS 17+ / Liquid Glass) + SwiftTerm + Node.js | AGPL-3.0 |
| **[honestTai/hsocial-android](https://github.com/honestTai/hsocial-android)** | **Native Android Companion** (1:1 protocol &amp; UI parity, zero GMS) | Kotlin + Jetpack Compose Material 3 + MediaCodec | AGPL-3.0 |

<div align="center">
  <img src="https://hsocial.app/media/ios-home.webp" width="260" alt="hsocial Mobile iOS Companion" />
  <br /><sub><b>hsocial Mobile (iOS)</b> — Pair by QR or 8-char code, verify 6 digits, and control all linked computers</sub>
</div>

---

## 🏗️ How It Connects to hsocial

```mermaid
flowchart LR
    iPhone["📱 hsocial Mobile (iOS)<br/>SwiftUI · Live Activities · ReplayKit"]
    Android["🤖 hsocial Android<br/>Compose M3 · MediaCodec"]
    Transport["🔐 Noise IK / IKpsk1 E2EE<br/>LAN Bonjour (TCP 18642) → Tailscale → Zero-Knowledge Relay (WSS)"]
    Desktop["🖥️ hsocial Desktop<br/>macOS / Windows Workbench"]
    Linux["🐧 hsocial Linux Node<br/>7×24 Headless Daemon &amp; Assistants"]

    iPhone <--> Transport
    Android <--> Transport
    Transport <--> Desktop
    Transport <--> Linux
```

---

## ✨ Core Capabilities

- **Multi-Device Conversation Workbench**: Browse `Device → Project → Session` (including subagent trees and scheduled sessions). Start new threads, switch Git branches &amp; review tracked diffs, approve or deny tool actions inline, steer or withdraw queued prompts mid-run, compact context, and inspect live execution telemetry &amp; deliverables.
- **24×7 Cloud Personal Assistants**: Chat with assistants hosted on your Linux server directly from the **Assistants** tab. Switch backing models &amp; reasoning levels on the fly, edit sensitive drafts (such as emails) in place before confirming delivery, and manage shared memory &amp; task ledgers.
- **Remote Desktop, Terminal, Browser &amp; Phone Mirroring**:
  - **Remote Screen**: Low-latency H.264 desktop viewing &amp; touch/trackpad/landscape input (15-minute explicit authorization lease on macOS, off by default).
  - **Remote PTY Terminal**: Real terminal sessions powered by [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) (MIT), including watch/take-over/hand-back coordination when an agent is driving a terminal.
  - **Workbench Browser**: Inspect and take over the isolated workbench browser without exposing your daily browser cookies.
  - **iPhone-to-Desktop Mirroring**: Broadcast your iPhone screen directly to a paired computer over Noise via the built-in `HsocialBroadcast` ReplayKit extension.
- **Full Remote Workbench Management**: Manage **MCP Control Center v2** (read-only cross-agent discovery, per-agent/project scope policies, sharing &amp; health checks), Skills, Marketplace plugins, Workspace Apps (universal WebView host), Model Providers, Schedules, Usage/Quota ledgers, Platform Accounts, Project Files, and host settings — strictly bounded by the permission level granted by that computer.
- **Resumable Encrypted File Transfers &amp; Device Inbox**: Send and receive files up to **64 MiB** over Noise in 64 KiB chunks with SHA-256 verification, automatic chunk retry &amp; resumable downloads across LAN/relay switches, unread inbox badges in the welcome handshake, and native previews for Markdown, PDF, CSV, XLSX, PPTX, HTML, SVG, images, and source code.
- **Dynamic Island, Live Activities &amp; Widgets**: Track active agent turns, pending approvals, and scheduled runs right from the Lock Screen and Dynamic Island (`HsocialWidgets`).
- **Optional Self-Hosted Zero-Knowledge Relay (`relay/`)**: Included in this repo with Docker Compose + Nginx WebSocket templates (`relay/deploy/`). Forwards ciphertext only; never sees plaintext messages, files, or keys.

---

## 🔒 Security & Trust Boundaries

- **Computer Is Always the Authority**: Pairing requires scanning a QR code (or entering a one-time 8-character code) and confirming the **6-digit SAS verification code** on both devices. Permission ceilings (`readonly`, `confirm_writes`, `full`) and remote-control toggles can only be granted on the host computer — a phone can never escalate its own permissions.
- **End-to-End Encrypted Transport**: All sessions, approvals, remote screen frames, and file transfers run inside **Noise IK / IKpsk1** (`X25519 + ChaCha20-Poly1305 + SHA-256`). Full wire specification in [docs/protocol.md](docs/protocol.md).
- **Zero Plaintext Secrets on Phone**: API keys, platform cookies, and provider tokens stay encrypted on the host machine and are never read back to iOS.
- **Multi-Hop Enforcement**: When reaching another computer through a paired desktop hub, every hop enforces the minimum permission ceiling and explicit remote-control consent.

---

## 🚀 Quick Start

### 1. Try Immediately with hsocial Desktop (TestFlight)

1. Install and launch **[hsocial Desktop](https://github.com/honestTai/hsocial/releases/latest)** on macOS, Windows, or Linux.
2. Install **hsocial Mobile** via [iOS TestFlight Public Beta](https://testflight.apple.com/join/FnP6fz5z) (or build from source below).
3. In hsocial Desktop, open **Devices &amp; Agents → Pair &amp; Manage Devices**, turn on Mobile Link, scan the QR code with your iPhone, and verify the matching 6-digit code.

### 2. Build &amp; Test iOS from Source

Requires **macOS**, **Xcode** (iOS 17+ SDK), and **[XcodeGen](https://github.com/yonaskolb/XcodeGen)**:

```bash
git clone https://github.com/honestTai/hsocial-mobile.git
cd hsocial-mobile/ios

# Regenerate HsocialMobile.xcodeproj from project.yml if needed
xcodegen generate
open HsocialMobile.xcodeproj
```

> **Signing note for physical iPhones**: Change `DEVELOPMENT_TEAM` in [ios/project.yml](ios/project.yml) (or in Xcode's *Signing &amp; Capabilities* tab) to your own Apple Developer Team ID and update bundle identifiers as needed.

Run the full XCTest suite on iOS Simulator (including Noise rev 34 standard vectors and Node ↔ Swift interoperability tests):

```bash
cd ios
xcodebuild test \
  -project HsocialMobile.xcodeproj \
  -scheme HsocialMobile \
  -destination 'platform=iOS Simulator,name=iPhone 17'
```

### 3. Local LAN Pairing Mock Host (Optional)

Requires a sibling clone of **[honestTai/hsocial](https://github.com/honestTai/hsocial)** (`../hsocial`, or set `HSOCIAL_DESKTOP_DIR`) with core &amp; desktop dependencies installed:

```bash
# Pure LAN direct + Bonjour discovery (no relay needed)
node tools/mock-host.mjs --name "MacBook Pro"
# Add --allow-remote to test remote screen (demo frame) & real local shell terminal (use only on your own machine)
```

### 4. Deploy Your Own Zero-Knowledge Relay (Optional, for 4G/5G Remote Access)

```bash
cd relay
npm ci

# Generate an access key and run locally on port 18640
KEY=$(node src/cli.mjs keygen)
RELAY_ACCESS_KEY="$KEY" RELAY_ORIGIN="https://relay.example.com" RELAY_TRUST_PROXY=1 PORT=18640 npm start
```

Production Docker Compose + Nginx HTTPS/WSS templates are included in `relay/deploy/`:

```bash
cd relay/deploy
cp .env.example .env
# Fill in RELAY_ACCESS_KEY and RELAY_ORIGIN in .env
docker compose up -d --build
```

Then paste `https://relay.example.com#key=<YOUR_RELAY_ACCESS_KEY>` into hsocial Desktop → **Device Link → Custom Relay**.

---

## 🗂️ Repository Layout

- `ios/HsocialMobile/App/` — App entry point, `AppModel`, device routing, host directory, runtime &amp; navigation shell.
- `ios/HsocialMobile/Core/` — Noise IK/IKpsk1 crypto, Keychain identity store, LAN/Relay transport, RPC dispatcher, MCP v2 &amp; management models, resumable chunked `DeviceTransfers`, remote control, and screen encoding.
- `ios/HsocialMobile/Features/` — Conversation, Assistants, Remote Control, Device Inbox &amp; Previews, Schedules, MCP/Device Management, Pairing, Workspace Apps WebView host, and Settings views.
- `ios/HsocialWidgets/` — Live Activities, Dynamic Island, and home widgets.
- `ios/HsocialBroadcast/` — ReplayKit Broadcast Upload Extension for iPhone-to-Desktop screen mirroring.
- `ios/HsocialShared/` — Shared App Group IPC &amp; screen-share ticket helpers.
- `ios/HsocialMobileTests/` — Full XCTest suite (crypto vectors, protocol framing, transfers, MCP v2, scheduling, remote control).
- `relay/` — Standalone Node.js zero-knowledge WebSocket relay server &amp; `relay/deploy/` Docker/Nginx configs.
- `docs/protocol.md` — Complete Protocol v1 wire specification (shared with `hsocial` Desktop/Linux &amp; `hsocial-android`).
- `tools/mock-host.mjs` — Local pairing &amp; remote-control mock host for mobile development.

---

## 🤝 Contributing &amp; Security

- Issues, bug reports, and pull requests are welcome! Please also see the main repository's **[CONTRIBUTING.md](https://github.com/honestTai/hsocial/blob/master/CONTRIBUTING.md)** and **[SECURITY.md](https://github.com/honestTai/hsocial/blob/master/SECURITY.md)**.
- Because **hsocial** keeps protocol and UX parity across **macOS, Windows, Linux, iOS, and Android**, protocol changes should be coordinated across [hsocial](https://github.com/honestTai/hsocial), [hsocial-mobile](https://github.com/honestTai/hsocial-mobile), and [hsocial-android](https://github.com/honestTai/hsocial-android).

---

## 📄 License &amp; Acknowledgments

Copyright © 2026 **honestTai-studio**.

Licensed under the **[GNU Affero General Public License v3.0 (AGPL-3.0)](LICENSE)** — identical to **[honestTai/hsocial](https://github.com/honestTai/hsocial)**.

Terminal rendering uses **[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)** (MIT License).
