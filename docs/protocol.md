# hsocial Mobile 协议 1（局域网优先直连 + 可选客户自建零知识中继 + Noise IK）

默认采用 **局域网直连优先 + 可选客户自建中继兜底**（官方不托管中继）：

- **局域网直连（优先）**：桌面端监听本地 TCP 端口（默认 `18642`，冲突自动回退随机端口）并通过 Bonjour/mDNS 广播 `_hsocial._tcp.local`（TXT 携带 `id=<hostId>`）。TCP 流仅传输 `u16 BE 长度(1..65535) + Noise 密文帧`，零明文暴露。手机端通过 `Network.framework`（`NWBrowser` + `NWConnection`）并发竞速直连，无中继延迟且绕过系统 HTTP 代理。
- **客户自建中继（可选兜底）**　局域网 1.5 秒内不可达且配置了自建中继时，手机端尝试连接中继的 WebSocket 通道。中继转发 Noise 密文，能看到连接标识、时序和流量大小等信息。断开后客户端需重新订阅会话、核对任务回执和文件偏移。
- **配对电脑转发**　手机向已配对的电脑发起 `mobile.peers.call`，由电脑在另一条加密连接上向目标主机发送允许的 RPC。此处转发电脑会处理明文请求和响应，需信任这台电脑。只支持转发一跳。
- **动态路由同步**：任意通道握手完成后，桌面端在 `welcome` 中附带最新的 `addresses`（局域网 IPv4:port 列表）与 `relays`（客户自建中继列表），手机端自动持久化更新。

```mermaid
sequenceDiagram
  participant D as 桌面端 Bridge (host)
  participant R as Relay (协议 1)
  participant P as iPhone (device)
  D->>R: WS /v1/hosts/<id>
  R-->>D: challenge(nonce)
  D->>R: sign-in(ed25519 pub, sig, accessKey?)
  R-->>D: ready
  P->>R: WS /v1/hosts/<id>/connect
  P->>R: connect(features:["drain"])
  R-->>D: incoming(token)
  D->>R: WS /v1/hosts/<id>/accept/<token>
  R-->>P: joined
  P->>D: Noise msg1 (IK 或 IKpsk1)
  D-->>P: Noise msg2
  Note over P,D: 双方派生相同 6 位配对确认码（仅首次配对）
  P->>D: 密文 hello
  D-->>P: 密文 confirming / welcome
  P->>D: 密文 RPC request
  D-->>P: 密文 response / event
```

## 1. 中继层（Relay Protocol 1）

所有 WebSocket 禁用压缩（`perMessageDeflate: false`），单帧上限 **64 KiB (65536 B)**，超限返回关闭码 `1009`。任意 socket 随时可发送文本 `ping` 并收到文本 `pong`。

### HTTP 端点

| 端点 | 说明 |
| --- | --- |
| `GET /v1` | 返回 `{"relay":"hsocial","protocol":1,"features":[...],"version":"0.2.0"}` |
| `GET /v1/ping` | 返回 `204`，用于客户端测延迟 |
| `GET /healthz` | 返回 `{"ok":true,"hosts":N,"devices":M}`（drain 期间 `503`） |
| `POST /v1/pair-codes/redeem` | 请求 `{"code":"XXXX-XXXX"}`，单次兑换配对链接 `{"link":"hsocial://pair#..."}` |

### 标识

- **Host Relay ID**：`base32(SHA-256(Ed25519 公钥)[0..16])`，小写无填充 26 字符（`a-z2-7`）。
- **Device ID**：`hex(SHA-256(X25519 静态公钥)[0..16])`，32 位小写十六进制。

### 主机控制 Socket：`WS /v1/hosts/<id>`

1. 中继下发 `{"type":"challenge","nonce":"<32B b64url>"}`。
2. 10 秒内主机发送 `{"type":"sign-in","publicKey":"<b64url>","signature":"<b64url>","token":"<hrk_...>"}`。签名对象为 UTF-8 四行文本：
   ```
   hsocial-relay/1
   <relay origin>
   <id>
   <nonce>
   ```
3. 验签与 `accessKey`（可选）通过后回复 `{"type":"ready"}`。同 `id` 新登录会向旧连接发 `{"type":"replaced"}` 并以 `4409` 关闭。
4. 主机可发 `{"type":"pair-code","code":"8位码","link":"hsocial://pair#..."}` 登记单次短码（5 分钟有效），或发 `{"type":"pair-code-clear"}` 清除。
5. 有手机连入时，中继发 `{"type":"incoming","token":"<32B b64url>"}`，主机须在 10 秒内打开 `/v1/hosts/<id>/accept/<token>`。

### 设备 Socket：`WS /v1/hosts/<id>/connect`

1. 10 秒内发送 `{"type":"connect","features":["drain"]}`（不携带访问密钥）。
2. 主机在线且 accept 后收到 `{"type":"joined"}`；之后所有二进制帧直通转发。主机须在 10 秒内发出第一条二进制帧（Noise msg2），否则双方以 `4408` 关闭。
3. 关闭码：`1000` 对端断开、`1001` 服务关闭、`1009` 超长、`4400` 协议错误、`4401` 鉴权失败、`4403` 禁止、`4404` 主机离线/超时、`4408` 超时、`4409` 被顶号、`4429` 限流/满槽（每主机默认 32 槽）。

## 2. 端到端加密通道（Noise Protocol rev 34）

- **已配对重连**：`Noise_IK_25519_ChaChaPoly_SHA256`
- **扫码/短码首次配对**：`Noise_IKpsk1_25519_ChaChaPoly_SHA256`（PSK 为二维码中的 32 字节随机密钥）
- **Prologue**：`hsocial-channel/1`
- **全零 DH 拒绝**，**解密失败立即消耗 nonce 并关闭通道（fail closed）**。

### 传输分帧与填充

每条 Noise 传输消息明文格式：`flags(1) | payloadLen(2 BE) | payload | 0x00 填充`。

- 帧长向上取整至 `256, 512, 1024, …, 65519` 字节（加 16 字节 Poly1305 tag 后最大 65535 B，总能装进单条 64 KiB WebSocket 帧），避免中继通过包长推断内容。
- `flags`：`bit0-1` 为类型（`0` JSON、`1` raw-deflate 压缩 JSON、`2` 二进制流），`0x40` 为 `REKEY`（发送满 1 GiB 或满 1 小时自动轮换密钥），`0x80` 为 `MORE`（分片继续，单条消息上限 32 MiB）。超过 1024 字节的 JSON 自动 raw-deflate 压缩。

## 3. 配对与 6 位确认码

### 二进制配对链接

`hsocial://pair#<base64url>`，支持 v2（默认）并向后兼容 v1：

- **v1（兼容）**：`ver(1)=1 | hostX25519Pub(32) | psk(32) | hostId(16) | expiresAt(u32 秒 BE) | nRelays(1) | (len|origin)* | nameLen(1) | name(utf8)`
- **v2（默认）**：`ver(1)=2 | hostX25519Pub(32) | psk(32) | hostId(16) | expiresAt(u32 秒 BE) | nRelays(1) | (len|origin)* | nAddrs(1) | (len|host:port)* | nameLen(1) | name(utf8)`
  - `nRelays` 为 `0..4`，`nAddrs` 为 `0..8`，且至少满足 `nRelays + nAddrs >= 1`。不配置中继时（`nRelays = 0`）仍可直接局域网扫码配对。

仅当配置了自建中继时，桌面端会额外生成 8 位短码（去掉 `0/1/I/L/O` 的 31 字符表，如 `K7M9-P4X2`）并登记到该中继；纯局域网模式下直接扫码或复制配对链接即可。

### 6 位确认码与电脑端显式审批

1. 手机以 `IKpsk1` 完成握手，发送 `{"type":"hello","v":1,"device":{"name":"…","model":"…","os":"…"}}`。
2. 双方各自独立计算 `SHA-256("hsocial-pair-code/1" || handshakeHash)`，取前 4 字节无符号大端整数 `mod 1_000_000` 补齐 6 位数字。
3. 桌面端作废一次性配对码，向手机发送 `{"type":"confirming","expiresAt":…}`，并在桌面端全局弹出 6 位确认码审批窗（2 分钟超时）。
4. 只有电脑端人工核对数字一致并点击「允许」后，桌面端才把手机 X25519 公钥写入 `~/.hsocial/mobile/devices.json`（`0600`）并回复 `welcome`；拒绝则回复 `{"type":"closing","reason":"rejected"}`。
5. 移除设备时，桌面端从 `devices.json` 删除该公钥并向活跃连接发送 `{"type":"closing","reason":"removed"}`，后续 `IK` 握手在解密 `s` 阶段即被拒绝。

## 4. 应用层 RPC 与权限护栏

加密通道内的 JSON 消息：

- `{"type":"request","id":1,"method":"…","params":{…}}`
- `{"type":"response","id":1,"result":{…}}` / `{"type":"error","id":1,"error":{"code":"…","message":"…"}}`
- `{"type":"event","event":{"channel":"…",…}}`
- `{"type":"ping"}` / `{"type":"pong"}`（10 秒静默发 ping，5 秒无响应断开）
- `{"type":"rename","name":"…"}` / `{"type":"renamed","name":"…"}` / `{"type":"closing","reason":"…"}`

### 手机工作台使用的主要方法

| 方法 | 用途 |
| --- | --- |
| `mobile.sessions`、`mobile.subscribe` | 拉取会话摘要、运行和待审批状态，订阅当前会话 |
| `mobile.peers.list`、`mobile.peers.call`、`mobile.peers.subscribe` | 获取配对设备，向目标转发一跳调用或订阅 |
| `acp.agents`、`acp.workspace` | 读取目标 Agent、项目、技能和可选 MCP 摘要。工作区仅公开名称、ID、Git 状态及共享标记，插件命令、环境和凭证留在主机 |
| `projects.gitBranches`、`projects.gitSwitch` | 查询和切换已注册项目的 Git 分支 |
| `projects.gitReview` | 在执行端显式共享后查看已跟踪文件的改动列表或单文件差异 |
| `acp.prompt`、`acp.getSession`、`acp.updateSession`、`acp.deleteSession` | 首条消息建会话、追问、读取或更新现有会话。旧客户端仍可使用 `acp.createSession` |
| `acp.cancel`、`acp.dequeue`、`acp.permission` | 停止、撤回排队消息与审批。审批携带 `sessionId`、`permissionId`、`decision`，已失效的请求返回 `not_found` |
| `acp.answerQuestion`、`acp.compactSession` | 回答智能体的提问（`questionId`、`action` 为 `accept` 或 `decline`、`answers`），压缩会话上下文。摘要中的 `questionCount` 表示等待回答的问题数 |
| `usage.quotas` | 读取执行端各 Agent 的额度窗口 |
| `remote.*` | 遥控窗口、终端和浏览器，见「遥控」 |
| `bots.list`、`bots.targets`、`bots.chat`、`bots.newChat` | 获取助理、核对助理主机配对的候选设备、持续对话和新开主对话 |
| `bots.run`、`bots.handoff`、`bots.memory.*`、`bots.draft.*` | 后台任务、转派、记忆和草稿审批 |
| `mobile.files.list`、`mobile.files.read`、`files.list`、`files.read` | 读取工作区与授权导出文件。PPTX、XLSX 可传 `original: true` 读取原文件，远程上限为 8 MiB |
| `transfers.*` | 在设备收件箱中收发文件、引用附件或分块下载共享原件，单文件上限为 64 MiB |

### 设备与会话

先选 `hostId`，再用 `acp.workspace` 传入 `agentId` 和可选的 `projectId`。项目与 MCP 的标识归属于执行设备。向远端发送首条消息的示例如下。

```json
{
  "expectedHostId": "<所选设备的 hostId>",
  "clientRequestId": "aa343675-81a4-444f-9b99-058e77a90100",
  "agentId": "codex",
  "projectId": "prj_example",
  "permissionMode": "readonly",
  "text": "检查当前 Git 改动并列出缺少的测试。"
}
```

- 一次 `acp.prompt` 返回 `sessionId`。追问传入同一设备的 `sessionId`，省略模型和权限可保留主机上的设置。会话丢失或目标不符时返回错误。手机只能引用目标收件箱中有权读取的 `attachmentIds`，不能指定执行主机的任意目录或附件路径。
- 新任务省略 `mcpServerIds`，按执行设备上的配置自动挂载。显式的数组只选择本次会话由工作台注入的可选服务。空数组关闭这些服务，内置协作工具仍保留。外部 Agent 自己的 MCP 配置由它管理。
- 只对相同请求正文重用 `clientRequestId`。主机进程按直接来源及转发来源区分回执，保留 10 分钟，总计最多 1024 条。主机重启或切换转发路径后，应先核对最近会话。
- 代理请求用 `mobile.peers.call` 包含 `hostId`、`method` 和 `params`。权限按每跳收紧，手机最高为电脑授予的级别（`readonly`、`confirm_writes`、`full`）。`permissionCeiling` 限制本轮执行，省略 `permissionMode` 不会把只读会话提升到写入确认。目录浏览、源码读取和通用 `projects.gitDiff` 需要每一跳都授予 `full`。仅限本机的审批携带 `localOnly: true`，远程摘要不将其列为待处理项，内容由占位提示替代。
- `bots.chat` 中 `targetHostId: "local"` 指助理所在的主机。设置 `background: true` 可在该主机独立执行。指定其他已配对主机时另开后台任务。`bots.targets` 仅返回所传 `hostIds` 中助理主机也已配对的设备摘要。
- 项目导出使用 `project-exports/<项目ID>/<相对路径>`。只有执行主机开启共享，配对设备才能通过文件接口列出和读取该项目 `exports/` 下支持的文件。关闭共享会停止后续访问，已保存副本由接收设备管理。

会话事件使用 `acp:session` 和 `acp:session:digest`，客户端按 `epoch`、`seq` 合并，重连后重新拉取并订阅。设备事件使用 `peers:status`、`peer:event` 与 `peer:grant:updated`，助理使用 `bots:updated`。旧版定时采集调用不再开放。

`projects.gitBranches` 读取注册项目的本地与远程跟踪分支、工作树占用和当前提交。`projects.gitSwitch` 需要 `expectedHostId`、`projectId`、`expectedHead`、`expectedBranch`、`kind`（`local`、`create` 或 `remote`）、`name` 和 `confirmed: true`，每一跳都须允许写入确认。切换作用于该工作目录的全部会话，运行任务和文件冲突会阻止切换。

**管理接口**　`plugins.*`、`mcp.*`、`skills.*`、`marketplace.*`、`auth.*`、`projects.*`、`config.*` 等方法以桌面端 `bridge/remote-manage.mjs` 中的表为准。表中没有的方法返回 `restricted`，权限不足返回 `grant_required`。每个方法只接收列出的参数，返回值不含启动命令、环境变量值、技能路径和 Cookie。`agents:changed` 事件表示智能体列表有变化，客户端应重新读取 `acp.agents`。

`projects.gitBranches` 返回 `shareGit: true` 时，持有写入确认权限的手机可用 `projects.gitReview` 复核该项目。传 `expectedHostId` 与 `projectId` 获取改动列表，附加 `relPath` 与布尔值 `staged` 获取对应文件的工作区或已暂存差异。列表最多从前 200 项筛出已跟踪且未被敏感文件名规则排除的改动。主机重新核对项目共享和当前改动，过滤差异中的已知凭据格式。每一跳均检查设备身份、授权及其是否在读取期间发生变化。关闭共享后拒绝后续请求。

### 项目与收件箱通知

| 事件 | 接收方与后续请求 |
| --- | --- |
| `{"channel":"projects:changed","projectId":"prj_example"}` | 工作台注册、移除项目、更改导出或 Git 共享、切换分支后，通知连接该主机的授权设备。可经配对电脑在 `peer:event` 内转发，外层 `hostId` 是发生变更的主机。按该主机重读 `acp.workspace`、`projects.gitBranches` 或文件列表。不会广播本地工作台快照、路径或工具配置 |
| `{"channel":"transfers:changed","added":true}` | 主机投递文件给指定手机后通知该手机，删除时 `added` 为 `false`。不含文件名、句柄或内容。不广播给其他配对设备。重复 `finish` 不重复通知。客户端按原配对连接重新调用 `transfers.list` |

通知只用于提示客户端刷新，文件访问权仍由主机在每次请求时检查。断线期间的事件无需回放，重新打开项目或收件箱时读取当前状态。桌面端按主机与项目合并 80 毫秒内的重复刷新，手机按执行设备分别记录项目变化。

### Agent 能力

`acp.agents` 返回每个引擎的 `capabilities`。`attachments` 指本地文件引用，`mcp` 指工作台注入的工具，`delegation` 指任务委派，`steering` 指运行中即时追问，`resume` 指原生上下文恢复，`reasoning` 指思考强度。状态为 `supported`、`partial` 或 `unavailable`。`partial` 表示最终取决于适配器和运行时握手。具体模型的思考档位取自模型列表。旧主机没有声明的能力应按未知处理。

### 遥控

每台配对设备有独立的 `remoteControl` 开关，默认关闭，只能在执行主机上修改，重新配对后不会自动提升。`welcome.device.remoteControl` 给出当前值，变化时推送 `{"channel":"peer:remote:updated","remoteControl":true}`。调用还要求每一跳的授权不低于 `confirm_writes`。经配对电脑转发时，转发主机和目标主机都要允许。每次调用携带 `expectedHostId` 和 `action`（`remote.status` 不需要 `action`）。

| 方法 | `action` |
| --- | --- |
| `remote.status` | 返回 `allowed`。未允许时附 `reason`（`switch`、`readonly`、`unpaired`、`changed`、`unsupported`）和 `hop`（`hub`、`target`）。允许时附终端、窗口、网页和智能体占用情况 |
| `remote.terminal` | `list`、`run`、`read`、`input`、`resize`、`take`、`release`、`close`。`read` 传 `cursor` 与 `waitMs` 长轮询增量输出 |
| `remote.computer` | `status`、`apps`、`windows`、`enable`、`take`、`release`、`extend`、`stop`、`frame`、`click_at`、`scroll`、`key`、`type`、`raise` |
| `remote.desktop` | `open`。打开整个桌面的视频流，见下文「远程桌面」 |
| `remote.browser` | `list`、`navigate`、`frame`、`take`、`release`、`close`、`click_at`、`scroll`、`key`、`insert`、`back`、`forward`、`reload`、`switchTab`、`closeTab` |

`frame` 接受 `maxDim`、`quality` 和上一帧的 `frameId`，画面没有变化时只返回 `unchanged: true`。坐标使用返回的 `width`、`height` 坐标系。由智能体打开的资源在 `take` 之前只能读取，写操作返回 `needs_takeover`。其他错误码为 `remote_disabled`、`restricted`、`not_found`、`invalid_target`、`invalid_params` 和 `too_large`。

### 远程桌面

`remote.status` 的 `desktop.supported` 表示能否使用，旧主机没有这一项。发起方先选一个连接内唯一的 `streamId`（1 起），再调用 `remote.desktop`，参数为 `action: "open"`、`streamId`，可选 `quality`（`auto`、`sharp`、`smooth`）和 `display`。同一设备再次打开会替换之前的画面。

之后双方用加密通道的二进制消息（kind 2，4 字节大端流编号加内容）通信。发起方发出的编号最高位为 1。

- 主机到发起方：首字节 `1` 为画面，依次是关键帧标记 u8、序号 u32、宽 u16、高 u16、avcC 长度 u16、avcC、AVCC 格式的 H.264 数据，均为大端。首字节 `2` 为 JSON，`type` 为 `info`（显示器列表和尺寸）、`stats`、`clipboard` 或 `ended`（附 `code`、`message`）。
- 发起方到主机：JSON，`op` 为 `ack`（每解出一帧必须确认 `seq`，主机据此控制码率和延迟）、`keyframe`、`configure`、`clipboard`、`input` 或 `stop`。
- `input.events` 的 `t` 为 `move`、`down`、`up`、`wheel`、`key`、`text`、`release`。坐标是占画面的比例，0 到 1。`key.code` 使用 DOM `KeyboardEvent.code`。

主机在每条指令前以及每秒检查一次授权，收回后立即断开并松开按住的键。点击、滚动或按键会暂停正在控制这台电脑的智能体，断开后交还。

## 5. 文件传输协议 v1

主机可在 `welcome.transfers`、配对电脑的 `peer.info.transfers` 以及 `transfers.list` 的顶层返回以下字段。

```json
{ "version": 1, "chunkBytes": 65536, "maxBytes": 67108864, "hash": "sha256" }
```

每个远程请求都携带执行设备的 `expectedHostId`。表中省略此公共字段。`id` 是执行端生成的不透明句柄，`offset` 是从文件头起算的原始字节数。每个 `data` 字段使用标准 Base64。64 KiB 是编码前的分块上限，编码后的 RPC 可以由加密通道分成多帧。

| 方法 | 参数 | 结果与约束 |
| --- | --- | --- |
| `transfers.list` | 无 | 协议字段和 `files` 数组，含每项的 `canRemove`、`incoming` 与 `purpose`（`"inbox"` 或 `"attachment"`）。聊天附件不计入 `incoming` 待保存提醒。仅本机可见可投递的 `recipients` |
| `transfers.begin` | `requestId`、`name`、`size`、`mime`、`sha256`，可选 `purpose`（`"inbox"` 或 `"attachment"`），本机可指定 `recipientDeviceId`（不可与 `"attachment"` 共用） | 返回 `id`、`offset`、`chunkBytes`、`complete`。请求 ID 为 8 至 96 个字母、数字、下划线或连字符，摘要为 64 位小写十六进制 |
| `transfers.write` | `id`、`offset`、`data` | 只能从已写入的末尾继续，返回下一块起始 `offset`。每次等待确认后再发下一块 |
| `transfers.finish` | `id` | 复核长度和 SHA-256 后发布文件并返回元数据。重复完成返回同一结果，摘要错误时删除临时文件 |
| `transfers.cancel` | `id` | 放弃当前来源的未完成上传，删除临时文件 |
| `transfers.openExport` | `target` | 传入文件索引返回的完整 `relPath`，得到只读下载句柄和元数据。不能指定任意磁盘路径 |
| `transfers.read` | `id`、`offset` | 返回 `data`、下一次读取的 `offset` 和 `eof`。收件箱文件和导出句柄共用此方法 |
| `transfers.remove` | `id`、`confirmed: true` | 仅上传来源或执行主机本地可删除已完成的收件箱文件 |

**恢复与校验**　上传请求和回执都可能因断线丢失。用原 `requestId` 和相同文件信息再次调用 `begin`，以服务端返回的 `offset` 为准，最后再调用 `finish`。下载仅在同一偏移重试当前 `read`。双端对短暂断线最多自动重试两次，依次等待 800 毫秒和 1600 毫秒。权限撤销或完整性校验失败时停止。

同一对设备从局域网改经 WebSocket 中继仍沿用原身份。改用另一台配对电脑转发后，来源改变，不能沿用原上传。下载时只在长度、偏移及完整文件摘要通过校验后才交付文件。导出文件发生变化或关闭共享时，后续读取失败。

**权限与容量**　直连以已配对的设备身份隔离，转发以配对电脑和原始手机的组合隔离。主机可管理本机的全部文件，接收手机可读取指定给自己的文件。每次写操作都要求各跳允许写入。每台执行主机最多容纳 256 条、512 MiB，计入未完成文件的声明长度。最多同时开放 12 个未完成上传，每个直接来源最多 3 个。闲置 30 分钟的未完成上传和导出句柄会过期。已完成的收件箱文件保留至删除。

**会话引用**　`finish` 返回 `id`、`name`、`mime`、`size`、`sha256`、`createdAt`、`sender` 和 `purpose`。对话与助理上传附件时携带 `purpose: "attachment"`，不计入 `welcome.inbox` 或 `transfers:changed` 的新文件提醒。把最多 6 个不同的文件 ID 放进 `acp.prompt` 或 `bots.chat` 的 `attachmentIds`。执行主机在运行时重新解析文件并校验可见性与摘要。手机向直连助理派发远程后台任务时，须先经该助理主机向在线目标上传，派发沿用相同路径。已转发的助理不能再把手机附件转发第二跳。Agent 的 `list_attachments` 只枚举本轮文件，`send_attachment` 需用户批准，委派给另一台主机时引用该主机新返回的 ID（转发自动标记为 `purpose: "attachment"`）。
