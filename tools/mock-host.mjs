#!/usr/bin/env node
// 本地模拟电脑端：使用桌面端真实的 MobileLink + Noise 协议 + 丰富演示数据，方便在 iOS 模拟器调试。
// 用法：node tools/mock-host.mjs [--relay http://127.0.0.1:18640] [--name "MacBook Pro"] [--auto-approve 2000]
// 不传 --relay 即为纯局域网直连模式（Bonjour + TCP 直连）；传入 --relay 则同时启用自建中继兜底。
// --auto-approve <ms>：收到手机扫码配对请求后，等待指定毫秒（便于观察 6 位码界面）自动点击「允许」；
// 不传则在终端按 y / n 手动审批（也支持发 SIGUSR1 触发新建配对码）。
// --grant full：配对时授予的权限（readonly / confirm_writes / full），默认写入确认。
// --allow-remote：配对后直接允许遥控。终端是本机真实的 shell，浏览器会启动本机 Chrome，窗口是画出来的演示画面。
import { randomUUID } from 'node:crypto'
import { mkdirSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import readline from 'node:readline'
import { crc32, deflateSync } from 'node:zlib'
import { fileURLToPath } from 'node:url'

const here = fileURLToPath(new URL('.', import.meta.url))
const desktopDir = resolve(process.env.HSOCIAL_DESKTOP_DIR || join(here, '../../hsocial/desktop'))
const { PromptReceipts, describeWorkspace, selectedServers, sessionTools } = await import(join(desktopDir, 'bridge/execution-context.mjs'))
const { MobileLink } = await import(join(desktopDir, 'bridge/mobile-link.mjs'))
const { RemoteControl } = await import(join(desktopDir, 'bridge/remote-control.mjs'))
const { WorkspaceComputer } = await import(join(desktopDir, 'bridge/workspace-computer.mjs'))
const { WorkspaceTools } = await import(join(desktopDir, 'bridge/workspace-tools.mjs'))

function arg(flag, fallback = null) {
  const i = process.argv.indexOf(flag)
  return i > 0 && process.argv[i + 1] ? process.argv[i + 1] : fallback
}

const relayUrl = arg('--relay', '')
const hostName = arg('--name', 'MacBook Pro')
const allowRemote = process.argv.includes('--allow-remote')
const demoCards = process.argv.includes('--demo-cards')
const grant = arg('--grant', undefined)
const autoApproveMs = arg('--auto-approve') !== null ? Number(arg('--auto-approve')) : null
const home = process.env.MOCK_HOST_HOME || join(tmpdir(), `hsocial-mock-${hostName.replace(/[^a-zA-Z0-9]/g, '') || 'mac'}`)

const sinks = new Set()
const emit = (event) => sinks.forEach((s) => s(event))
const now = () => new Date().toISOString()
const ago = (min) => new Date(Date.now() - min * 60_000).toISOString()
const sleep = (ms) => new Promise((r) => setTimeout(r, ms))

const agents = {
  defaultAgent: 'codex',
  agents: [
    {
      id: 'codex', name: 'Codex', badge: 'CX', accent: '#111111', protocol: 'codex', installed: true, binary: 'codex',
      defaultModel: 'gpt-5.5', efforts: ['low', 'medium', 'high'], defaultEffort: 'medium',
      models: [
        { id: 'gpt-5.5', name: 'GPT-5.5', efforts: ['low', 'medium', 'high'], defaultEffort: 'medium' },
        { id: 'gpt-5.5-mini', name: 'GPT-5.5 mini', efforts: ['low', 'medium'], defaultEffort: 'low' },
      ],
    },
    {
      id: 'claude-code', name: 'Claude Code', badge: 'CC', accent: '#D97706', protocol: 'claude', installed: true, binary: 'claude',
      defaultModel: 'opus', efforts: ['low', 'high'], defaultEffort: 'high',
      models: [{ id: 'opus', name: 'Claude Opus', effortOptions: [{ id: 'low', label: '低' }, { id: 'high', label: '高' }], defaultEffort: 'high' }],
    },
    {
      id: 'antigravity', name: 'Antigravity', badge: 'AG', accent: '#4285F4', protocol: 'acp', installed: true, binary: 'agy',
      defaultModel: 'gemini', efforts: [], defaultEffort: null,
      models: [{ id: 'gemini', name: 'Gemini 3.5 Pro' }],
    },
    { id: 'kimi', name: 'Kimi Code', badge: 'KM', accent: '#111111', protocol: 'acp', installed: false, supportsAutoInstall: true, vendor: 'Moonshot AI', defaultModel: 'k', efforts: [], defaultEffort: null, models: [{ id: 'k', name: 'Kimi' }] },
  ],
}

const report = `## 数据采集汇总分析报告

**关键词**：露营装备 · **平台**：小红书 · **样本**：48 条

| 排名 | 标题 | 点赞 | 收藏 |
|---|---|---|---|
| 1 | 新手露营清单｜一次买对不踩坑 | 2.3万 | 1.8万 |
| 2 | 300 元搞定全套露营装备 | 1.1万 | 9,812 |
| 3 | 秋冬露营保暖指南 | 8,640 | 7,203 |

### 规律洞察
- **清单类**内容收藏率最高（平均 78%）
- 标题带价格锚点的笔记互动高出 **2.1 倍**

### 行动建议
1. 做「预算分档」系列清单
2. 封面统一用实拍平铺图`

const sessions = new Map()
const addSession = (s) => sessions.set(s.id, s)

addSession({
  id: 's_hot', projectId: 'prj_media', projectName: '内容工作室', title: '三平台热榜交集与微博草稿', agentId: 'claude-code', modelId: 'opus', effort: 'high', permissionMode: 'confirm_writes', createdAt: ago(18), updatedAt: ago(2),
  entries: [
    { id: 'h1', kind: 'user', text: '拉取抖音、B 站、微博热榜，找出共同热点，然后把摘要发到我的微博草稿', at: ago(18) },
    { id: 'h2', kind: 'thought', text: '先并发读取三个平台的热榜接口，取交集后再请求写入草稿权限。', at: ago(17) },
    { id: 'h3', kind: 'tool', toolCallId: 't2', title: '拉取抖音热榜', command: 'hsocial douyin hot list', status: 'done', durationMs: 1240, output: '{"ok":true,"count":30}', at: ago(17) },
    { id: 'h4', kind: 'tool', toolCallId: 't3', title: '拉取 B 站与微博热榜', command: 'hsocial bilibili hot list && hsocial weibo hot list', status: 'done', durationMs: 1880, output: '{"ok":true,"count":80}', at: ago(16) },
    { id: 'h5', kind: 'assistant', text: '三平台共同热点有 **3 个**：\n\n1. 新一代国产大模型发布\n2. 冬至习俗与南北美食\n3. 冬季露营保暖装备\n\n接下来准备把整理好的摘要写入你的微博草稿，等你确认。', at: ago(14) },
    { id: 'perm_weibo', kind: 'permission', command: 'hsocial weibo post publish --draft "今日三平台共同热点速览：1. 国产大模型发布 2. 冬至习俗 3. 冬季露营装备"', status: 'pending', at: ago(2) },
  ],
})
addSession({
  id: 's_xhs_reply', projectId: 'prj_media', projectName: '内容工作室', title: '小红书评论区意向客户跟进', agentId: 'codex', modelId: 'gpt-5.5', effort: 'medium', permissionMode: 'confirm_writes', createdAt: ago(35), updatedAt: ago(4),
  entries: [
    { id: 'x1', kind: 'user', text: '筛一下我最新一条露营笔记下面问购买链接的评论，帮我回复其中点赞最高的那条', at: ago(35) },
    { id: 'x2', kind: 'tool', toolCallId: 'tx1', title: '读取笔记评论', command: 'hsocial xhs comment list 675a9f01 --limit 50', status: 'done', durationMs: 2100, output: '{"ok":true,"matched":6}', at: ago(34) },
    { id: 'x3', kind: 'assistant', text: '找到 **6 条**询价评论，最高赞（42 赞）询问的是天幕型号和搭建重量。我拟好了简短回复，确认后发送：', at: ago(5) },
    { id: 'perm_xhs', kind: 'permission', command: 'hsocial xhs comment reply 675a9f01 --comment-id c_9981 --text "是黑胶蝶形 4x4m 款，净重 2.8kg，收纳后放后备箱很省空间～"', status: 'pending', at: ago(4) },
  ],
})
addSession({
  id: 's_camp', projectId: 'prj_code', projectName: '示例代码库', title: '小红书露营装备爆款分析', agentId: 'codex', modelId: 'gpt-5.5', effort: 'medium', permissionMode: 'readonly', createdAt: ago(65), updatedAt: ago(41),
  entries: [
    { id: 'e1', kind: 'user', text: '搜索小红书「露营装备」近一周的高赞笔记，汇总成表格并分析爆款规律', at: ago(65) },
    { id: 'e2', kind: 'thought', text: '按热门排序抓取 50 条笔记，计算收藏赞比并总结爆款模板。', at: ago(64) },
    { id: 'e3', kind: 'tool', toolCallId: 't1', title: '采集小红书搜索结果', command: 'hsocial xhs item search 露营装备 --limit 50 --sort popular', status: 'done', durationMs: 6420, output: '{"ok":true,"count":48}', datasetIds: ['d_camp'], at: ago(63) },
    { id: 'e4', kind: 'assistant', text: report, at: ago(41) },
  ],
})
addSession({
  id: 's_bili', title: 'B 站数码评测 UP 主趋势', agentId: 'antigravity', modelId: 'gemini', effort: null, permissionMode: 'readonly', createdAt: ago(220), updatedAt: ago(180),
  entries: [
    { id: 'b1', kind: 'user', text: '看看 B 站最近 7 天「AI 硬件」高播放视频的共同标题套路', at: ago(220) },
    { id: 'b2', kind: 'tool', toolCallId: 'tb1', title: '搜索 B 站视频', command: 'hsocial bilibili item search "AI 硬件" --order click --limit 30', status: 'done', durationMs: 3900, output: '{"ok":true,"count":30}', at: ago(218) },
    { id: 'b3', kind: 'assistant', text: '高播放视频（均播 38 万）几乎都具备两个特征：\n\n- **反差实测**：标题里带具体价位或对比机型\n- **首帧场景化**：通勤 / 桌面实拍高于纯产品图', at: ago(180) },
  ],
})

addSession({
  id: 's_question', projectId: 'prj_code', projectName: '示例代码库', title: '迁移数据库前的确认', agentId: 'claude-code', modelId: 'opus', effort: 'high', permissionMode: 'confirm_writes', createdAt: ago(12), updatedAt: ago(1),
  usage: { contextUsed: 84000, contextSize: 200000 },
  plan: { entries: [{ content: '检查现有表结构', status: 'completed' }, { content: '确认迁移方式', status: 'in_progress' }, { content: '执行迁移', status: 'pending' }] },
  entries: [
    { id: 'q1', kind: 'user', text: '把订单表迁移到新结构', at: ago(12) },
    { id: 'q2', kind: 'tool', toolCallId: 'tq1', title: '读取表结构', command: 'cat schema.sql', status: 'done', durationMs: 900, at: ago(11) },
    { id: 'q3', kind: 'assistant', text: '现有数据约 12 万行，迁移前需要你确认两件事。', at: ago(2) },
    { id: 'ask_migrate', kind: 'question', title: '确认迁移方式', status: 'pending', at: ago(1), questions: [
      { id: 'way', prompt: '怎样迁移？', kind: 'single', required: true, options: [{ id: 'online', label: '在线迁移', description: '不停机，耗时较长', recommended: true }, { id: 'offline', label: '停机迁移', description: '约 5 分钟' }] },
      { id: 'backup', prompt: '迁移前先备份？', kind: 'boolean', defaultValue: true },
    ] },
  ],
})

const summary = (s) => ({ id: s.id, title: s.title, agentId: s.agentId, modelId: s.modelId, effort: s.effort, permissionMode: s.permissionMode, createdAt: s.createdAt, updatedAt: s.updatedAt, entryCount: s.entries.length })
const running = new Set()
const turns = new Map()
const broadcast = (s) => emit({ channel: 'acp:session', sessionId: s.id, running: running.has(s.id), session: s })

const receipts = new PromptReceipts()
const workspace = {
  getEnrichedProjects: async () => [
    { id: 'prj_code', name: '示例代码库', isGit: true, branch: 'main', exists: true },
    { id: 'prj_media', name: '内容工作室', isGit: false, exists: true },
  ],
  resolveRuntimeMcpServers: ({ projectId }) => projectId === 'prj_media' ? [{ id: 'media', name: '账号分析（模拟）' }] : [],
  skills: [{ id: 'slides', name: '演示文稿' }],
}

async function createSession(params) {
  const project = (await workspace.getEnrichedProjects()).find((p) => p.id === params.projectId)
  if (params.projectId && !project) throw new Error('项目不存在')
  const agent = agents.agents.find((a) => a.id === (params.agentId || agents.defaultAgent))
  if (!agent) throw new Error('Agent 不可用')
  sessionTools(workspace, params)
  const s = {
    id: `s_${randomUUID()}`, title: params.title || params.text?.slice(0, 28) || '新会话',
    agentId: agent.id, modelId: params.modelId || agent.defaultModel, effort: params.effort ?? null,
    projectId: project?.id, projectName: project?.name, mcpServerIds: selectedServers(params.mcpServerIds),
    permissionMode: params.permissionMode || 'readonly', createdAt: now(), updatedAt: now(), entries: [],
  }
  addSession(s)
  return s
}

async function simulateRun(s, text) {
  running.add(s.id)
  const t0 = Date.now()
  turns.set(s.id, t0)
  const active = () => turns.get(s.id) === t0 && running.has(s.id) && sessions.has(s.id)
  s.entries.push({ id: `u${t0}`, kind: 'user', text, at: now() })
  s.updatedAt = now()
  broadcast(s)
  await sleep(500)
  if (!active()) return
  const names = sessionTools(workspace, s).servers.map((server) => server.name)
  if (/慢/.test(text)) await sleep(8000)
  if (!active()) return
  const tool = { id: `t${t0}`, kind: 'tool', toolCallId: `tc${t0}`, title: '模拟任务派发', status: 'running', at: now() }
  s.entries.push(tool)
  broadcast(s)
  await sleep(500)
  if (!active()) return
  tool.status = 'done'
  tool.durationMs = 500
  const answer = { id: `a${t0}`, kind: 'assistant', text: '', at: now() }
  s.entries.push(answer)
  const full = `**模拟回执** · ${hostName} / ${s.projectName || '默认工作区'} / ${s.agentId}\n\n可选 MCP · ${names.join('、') || '无'}。本次仅演示路由和流式回复，未调用模型、修改文件或访问真实账号。`
  for (let i = 0; i < full.length; i += 8) {
    if (!active()) return
    answer.text = full.slice(0, i + 8)
    s.updatedAt = now()
    broadcast(s)
    await sleep(60)
  }
  if (!active()) return
  running.delete(s.id)
  turns.delete(s.id)
  const next = s.queuedPrompts?.shift()
  if (next) return simulateRun(s, next.text)
  broadcast(s)
}

// 管理页的演示数据：修改只留在内存里。
const manage = {
  plugins: [{ id: 'browser', name: '浏览器', description: '打开网页并操作', enabled: true }],
  customPlugins: [
    { id: 'mcp_x', name: 'X 账号助手', description: '读取和发布 X 内容', enabled: true, envKeys: ['X_TOKEN'], missingEnvKeys: ['X_TOKEN'] },
    { id: 'mcp_mem', name: 'Memory Graph', description: '跨对话记忆', enabled: true, envKeys: [], lastCheck: { status: 'connected', tools: [{ name: 'read_graph', description: '读取记忆' }] } },
  ],
  discoveredMcps: [{ id: 'd_github', name: 'github', transport: 'stdio', imported: false, sources: [{ agentName: 'Codex' }] }],
  mcpCatalog: [{ id: 'postgres', name: 'Postgres', description: '查询数据库', requiredEnvKeys: ['DATABASE_URL'], installed: false }],
  skills: [{ id: 'sk_brief', name: '周报', description: '整理一周进展', source: 'user', sourceLabel: '个人', enabled: true }],
}
const market = { registryStatus: 'connected', registryName: '演示市场', customRegistryUrl: '', catalog: [], platforms: [
  { id: 'x', name: 'X', description: '读取与发布', builtin: true, installed: true, enabled: true },
  { id: 'weibo', name: '微博', description: '热搜与内容', builtin: false, installed: false, enabled: false, hasRemotePackage: true },
] }
const accounts = [
  { platform: 'x', endpoint: 'web', account: 'main', current: true, label: '品牌主号', status: 'healthy', recommendations: [], user: { id: '1', name: 'demo' } },
  { platform: 'x', endpoint: 'web', account: 'acct-2', current: false, label: '', status: 'expired', recommendations: ['请重新登录'], user: { id: '2', name: 'demo_two' } },
]
const config = { timeout: '30' }
let instructions = '回答使用简体中文。'
let autoUpdateEnabled = true
const bucket = (n) => ({ totalTokens: n, inputTokens: n * 0.8, outputTokens: n * 0.2, requests: Math.round(n / 9000) })
const usageRange = (n, points) => ({ bucket: bucket(n), previousBucket: bucket(n / 2), byAgent: [{ agentId: 'codex', totalTokens: n * 0.6 }, { agentId: 'claude-code', totalTokens: n * 0.4 }],
  byModel: [{ agentId: 'codex', model: 'GPT-5.5', totalTokens: n * 0.6 }], series: Array.from({ length: points }, (_, i) => ({ key: String(i), label: `${i + 1}`, totalTokens: (n / points) * (1 + (i % 3) / 3), requests: 3, byAgent: { codex: (n / points) * 0.6 * (1 + (i % 3) / 3), 'claude-code': (n / points) * 0.4 * (1 + (i % 3) / 3) } })) })
const demoFiles = { '': [{ name: 'src', relPath: 'src', isDir: true, size: 0 }, { name: 'README.md', relPath: 'README.md', isDir: false, size: 24 }], src: [{ name: 'backoff.ts', relPath: 'src/backoff.ts', isDir: false, size: 24 }] }

function manageCall(method, params) {
  const all = [...manage.plugins, ...manage.customPlugins]
  const hit = () => all.find((p) => p.id === params.id)
  switch (method) {
    case 'plugins.list': case 'plugins.refresh': return manage
    case 'plugins.toggle': hit().enabled = params.enabled; return {}
    case 'plugins.importDiscovered': manage.discoveredMcps[0].imported = true; manage.customPlugins.push({ id: 'mcp_github', name: 'github', enabled: true, envKeys: [] }); return { importedCount: 1 }
    case 'mcp.add': {
      const item = manage.mcpCatalog.find((c) => c.id === params.catalogId)
      if (item) item.installed = true
      const plugin = { id: `mcp_${Date.now()}`, name: item?.name || params.name || '自定义 MCP', enabled: true, envKeys: item?.requiredEnvKeys || [], missingEnvKeys: item?.requiredEnvKeys || [] }
      manage.customPlugins.push(plugin)
      return { plugin }
    }
    case 'mcp.update': {
      const p = hit()
      if (params.env) p.missingEnvKeys = (p.missingEnvKeys || []).filter((k) => !params.env[k])
      if (params.agents !== undefined) p.agents = params.agents
      return { plugin: p }
    }
    case 'mcp.check': return (hit().lastCheck = { status: 'connected', tools: [{ name: 'demo_tool', description: '演示工具' }] })
    case 'mcp.remove': manage.customPlugins = manage.customPlugins.filter((p) => p.id !== params.id); return {}
    case 'skills.toggle': manage.skills.find((s) => s.id === params.id).enabled = params.enabled; return {}
    case 'skills.read': return { id: params.id, content: '# 周报\n\n整理本周完成的工作。' }
    case 'marketplace.list': case 'marketplace.status': case 'marketplace.refresh': return market
    case 'marketplace.setRegistry': market.customRegistryUrl = params.url; return market
    case 'marketplace.install': Object.assign(market.platforms.find((p) => p.id === params.id), { installed: true, enabled: true }); return { ok: true, pluginId: params.id }
    case 'marketplace.uninstall': market.platforms.find((p) => p.id === params.id).installed = false; return { ok: true }
    case 'marketplace.togglePlatform': market.platforms.find((p) => p.id === params.id).enabled = params.enabled; return { ok: true }
    case 'auth.overview': return { summary: {}, platforms: [{ platformId: 'x', name: 'X', supportsChromeCapture: true, accounts }, { platformId: 'youtube', name: 'YouTube', supportsChromeCapture: true, accounts: [] }] }
    case 'auth.status': return { status: { logged_in: accounts.find((a) => a.account === params.account)?.status === 'healthy', user: { name: 'demo' } } }
    case 'auth.use': for (const a of accounts) a.current = a.account === params.account; return {}
    case 'auth.updateMeta': accounts.find((a) => a.account === params.account).label = params.label; return {}
    case 'auth.logout': accounts.splice(accounts.findIndex((a) => a.account === params.account), 1); return {}
    case 'browser.launchSubAccount': return { sessionId: 'sub-demo12345', platform: params.platform }
    case 'browser.captureOneClick': return { status: 'login_required', message: '还没有检测到登录' }
    case 'browser.close': return {}
    case 'acp.checkAgentUpdates': return agents
    case 'acp.installAgent': case 'acp.updateAgent': Object.assign(agents.agents.find((a) => a.id === params.agentId), { installed: true, updateAvailable: false }); return { ok: true }
    case 'acp.updateAgentSettings': autoUpdateEnabled = params.autoUpdateEnabled; return {}
    case 'projects.list': return { projects: [{ id: 'prj_code', name: '示例代码库', path: '/demo/code', isGit: true, branch: 'main', exists: true, shareGit: true, shareExports: false }] }
    case 'projects.files': return { entries: demoFiles[params.relDir || ''] || [] }
    case 'files.readAgent': return { file: { id: params.target, name: params.target.split('/').pop(), relPath: params.target.split('/').slice(2).join('/'), ext: '.md', kind: 'text', mime: 'text/plain', size: 24, updatedAt: ago(5) }, encoding: 'utf8', text: 'demo file content 123456' }
    case 'usage.summary': return { scannedAt: now(), ranges: { '1d': usageRange(420_000, 24), '7d': usageRange(3_600_000, 7), '30d': usageRange(12_000_000, 30) } }
    case 'doctor.run': return { checks: [{ name: 'Node.js', ok: true, message: '版本符合要求' }, { name: 'Chrome', ok: false, message: '没有找到 Chrome' }] }
    case 'config.list': return config
    case 'config.set': config[params.key] = params.value; return {}
    case 'config.unset': delete config[params.key]; return {}
    case 'workspace.instructions': if (params.action === 'save') instructions = params.instructions; return { instructions }
    default: return undefined
  }
}

// 助理和导出文件的演示数据。
const demoExports = [
  ['内容周报.pptx', 'pptx', 2_480_000, 12], ['账号数据.xlsx', 'xlsx', 184_000, 95], ['选题清单.md', 'markdown', 6_200, 1500],
].map(([name, kind, size, minutes]) => ({
  id: `file_${kind}`, name, relPath: `exports/${name}`, ext: name.split('.').pop(), kind, mime: 'application/octet-stream', size,
  updatedAt: new Date(Date.now() - minutes * 60_000).toISOString(),
}))
const bots = []
const botDrafts = []
// --no-account：服务器上的底座都还没有账号。
const signIns = process.argv.includes('--no-account') ? Object.fromEntries(agents.agents.map((a) => [a.id, false])) : {}
function saveBot(params) {
  const now = new Date().toISOString()
  const existing = bots.find((b) => b.id === params.id)
  if (existing) return Object.assign(existing, params, { updatedAt: now })
  const bot = {
    id: `bot_${bots.length + 1}`, handle: params.handle || 'assistant', name: params.name || '个人总助理', avatar: 'sparkles', accent: '#2563EB',
    templateId: params.templateId || null, description: params.description || '整理文档与待办，跨设备派发任务并汇总结果。', roleMarkdown: params.roleMarkdown || '# 角色职责',
    enabled: true, agentId: params.agentId || 'codex', modelId: params.modelId || '', effort: null, agentAuto: true, targetHostId: params.targetHostId || 'local',
    permissionCeiling: params.permissionCeiling || 'confirm_writes', requireApprovalForWrites: true, allowedPlatforms: [],
    rateLimits: { maxActionsPerHour: 20, maxActionsPerDay: 100, cooldownSec: 0 }, circuitBreaker: { tripped: false }, memory: [],
    workLedger: [{ id: 'job_1', kind: 'chat', status: 'done', prompt: '整理本周会议纪要', summary: '已整理 3 份会议纪要，列出 7 项待办', targetHostId: 'local', targetHostName: '本机', createdAt: now, updatedAt: now }],
    stats: { totalRuns: 12, todayRuns: 3, hourRuns: 1 }, createdAt: now, updatedAt: now,
    ...(demoCards ? {
      needs: [{ kind: 'google', title: 'Gmail 和日历' }],
      routines: [
        { id: 'rt_morning', title: '晨间邮件汇总', scheduleText: '每天 08:30', enabled: true },
        { id: 'rt_weekly', title: '周五周报草稿', scheduleText: '每周五 17:00', enabled: false },
      ],
    } : {}),
  }
  bots.push(bot)
  if (demoCards && botDrafts.length === 0) {
    botDrafts.push({
      id: 'drf_email_1',
      botId: bot.id,
      botHandle: bot.handle,
      botName: bot.name,
      title: '回复：周五下午产品评审',
      platform: 'gmail',
      actionType: 'email',
      content: '好的，我周五下午 3 点准时参加，评审材料会在明天上午前发到群里。',
      email: {
        to: ['alex@example.com'],
        cc: ['pm@example.com'],
        subject: 'Re: 周五下午产品评审',
      },
      status: 'pending',
      createdAt: now,
    })
  }
  return bot
}

if (demoCards) {
  saveBot({ templateId: 'assistant', name: '个人总助理', handle: 'assistant' })
}

async function dispatch(method, params) {
  const managed = manageCall(method, params)
  if (managed !== undefined) return managed
  switch (method) {
    case 'acp.agents': return { ...agents, agentSettings: { autoUpdateEnabled } }
    case 'acp.workspace': return describeWorkspace(workspace, params)
    case 'files.list': return { files: demoExports }
    case 'bots.list': return { bots, drafts: botDrafts, templates: [], signIns }
    case 'bots.save': return { bot: saveBot(params) }
    case 'bots.chat': {
      const bot = bots.find((b) => b.id === params.botId) || bots[0]
      if (!bot) throw Object.assign(new Error('未找到助理'), { code: 'NOT_FOUND' })
      let s = bot.mainSessionId ? sessions.get(bot.mainSessionId) : null
      if (!s) {
        s = await createSession({ title: bot.name, agentId: bot.agentId, modelId: bot.modelId, permissionMode: 'confirm_writes' })
        bot.mainSessionId = s.id
      }
      void simulateRun(s, params.text)
      emit({ channel: 'bots:updated', bots, drafts: botDrafts, templates: [] })
      return { ok: true, mode: 'main_chat', botId: bot.id, botHandle: bot.handle, sessionId: s.id }
    }
    case 'bots.draft.resolve': {
      const d = botDrafts.find((x) => x.id === (params.draftId || params.id))
      if (!d) throw Object.assign(new Error('未找到该草稿'), { code: 'NOT_FOUND' })
      if (params.editedContent) d.content = String(params.editedContent)
      d.status = params.decision === 'approve' ? 'approved' : 'rejected'
      d.resolvedAt = now()
      emit({ channel: 'bots:updated', bots, drafts: botDrafts, templates: [] })
      return { draft: d }
    }
    case 'bots.routine.toggle': {
      const bot = bots.find((b) => b.id === params.botId)
      const r = bot?.routines?.find((x) => x.id === params.id)
      if (!r) throw Object.assign(new Error('未找到定时任务'), { code: 'NOT_FOUND' })
      r.enabled = Boolean(params.enabled)
      emit({ channel: 'bots:updated', bots, drafts: botDrafts, templates: [] })
      return { ok: true }
    }
    case 'bots.routine.delete': {
      const bot = bots.find((b) => b.id === params.botId)
      if (bot?.routines) bot.routines = bot.routines.filter((x) => x.id !== params.id)
      emit({ channel: 'bots:updated', bots, drafts: botDrafts, templates: [] })
      return { ok: true }
    }
    case 'acp.sessions': return { sessions: [...sessions.values()].map(summary), activeSessionIds: [...running] }
    case 'acp.getSession': return { session: sessions.get(params.sessionId) || null, running: running.has(params.sessionId) }
    case 'acp.createSession': return { session: await createSession(params), running: false }
    case 'acp.updateSession': {
      const s = sessions.get(params.sessionId)
      if (!s) throw Object.assign(new Error('会话不存在'), { code: 'NOT_FOUND' })
      if (params.permissionMode) s.permissionMode = params.permissionMode
      if (params.title) s.title = params.title
      if (params.agentId) s.agentId = params.agentId
      if (params.modelId) s.modelId = params.modelId
      if (params.effort !== undefined) s.effort = params.effort
      broadcast(s)
      return { session: s, running: running.has(s.id) }
    }
    case 'acp.deleteSession':
      running.delete(params.sessionId)
      turns.delete(params.sessionId)
      return { ok: sessions.delete(params.sessionId) }
    case 'acp.prompt':
      return receipts.run(params, async () => {
        const s = params.sessionId ? sessions.get(params.sessionId) : await createSession(params)
        if (!s) throw Object.assign(new Error('会话不存在'), { code: 'NOT_FOUND' })
        if (running.has(s.id)) {
          s.queuedPrompts = [...(s.queuedPrompts || []), { id: `queue_${randomUUID()}`, text: params.text, at: now() }]
          broadcast(s)
          return { ok: true, sessionId: s.id, queued: true, running: true }
        }
        void simulateRun(s, params.text)
        return { ok: true, sessionId: s.id, running: true }
      }, (id) => sessions.has(id))
    case 'acp.cancel': {
      running.delete(params.sessionId)
      turns.delete(params.sessionId)
      if (sessions.has(params.sessionId)) broadcast(sessions.get(params.sessionId))
      return { ok: true }
    }
    case 'acp.dequeue': {
      const s = sessions.get(params.sessionId)
      s.queuedPrompts = (s.queuedPrompts || []).filter((q) => params.queueId && q.id !== params.queueId)
      broadcast(s)
      return { ok: true, queuedPrompts: s.queuedPrompts }
    }
    case 'acp.compactSession': {
      const s = sessions.get(params.sessionId)
      if (running.has(s.id)) throw new Error('请等当前任务结束后再压缩')
      if (s.usage) s.usage = { ...s.usage, contextUsed: Math.round(s.usage.contextUsed / 4) }
      broadcast(s)
      return { session: s, compacted: true, removedCount: 3, running: false }
    }
    case 'acp.answerQuestion': {
      const s = sessions.get(params.sessionId)
      const e = s?.entries.find((x) => x.id === params.questionId && x.kind === 'question' && x.status === 'pending')
      if (!e) return { ok: false }
      e.status = params.action === 'accept' ? 'answered' : 'declined'
      if (params.action === 'accept') e.answers = params.answers
      s.updatedAt = now()
      s.entries.push({ id: `qa${Date.now()}`, kind: 'assistant', text: params.action === 'accept' ? '收到，按你的选择继续。' : '好的，先不迁移。', at: now() })
      broadcast(s)
      return { ok: true }
    }
    case 'usage.quotas': return { providers: [
      { agentId: 'codex', name: 'Codex', status: 'ok', windows: [{ id: '5h', label: '5 小时', usedPercent: 38, resetsAt: null }] },
      { agentId: 'claude-code', name: 'Claude', status: 'ok', windows: [{ id: 'week', label: '本周', usedPercent: 69, resetsAt: null }] },
    ] }
    case 'projects.gitBranches': return { projectId: params.projectId, isGit: params.projectId === 'prj_code', shareGit: true, branch: 'main', head: '1234567890', local: ['main', 'fix/backoff'], remote: ['origin/main'], occupied: [] }
    case 'projects.gitReview': return params.relPath
      ? { projectId: params.projectId, relPath: params.relPath, staged: params.staged, truncated: false, diff: '@@ -1,2 +1,3 @@\n-const wait = 1000\n+const wait = Math.min(30_000, 500 * 2 ** n)\n+const jitter = wait * 0.2\n export default wait' }
      : { projectId: params.projectId, isGit: true, branch: 'main', limited: false, changedFiles: [
        { path: 'src/relay/backoff.ts', code: 'M', staged: false, unstaged: true, additions: 24, deletions: 9 },
        { path: 'src/relay/connection.ts', code: 'M', staged: false, unstaged: true, additions: 6, deletions: 3 }] }
    case 'acp.permission': {
      for (const s of sessions.values()) {
        if (params.sessionId && params.sessionId !== s.id) continue
        const e = s.entries.find((x) => x.id === params.permissionId && x.kind === 'permission' && x.status === 'pending')
        if (e) {
          e.status = params.decision === 'reject' ? 'rejected' : 'approved'
          if (e.status === 'approved') s.entries.push({ id: `pa${Date.now()}`, kind: 'assistant', text: '操作已执行完成 ✅', at: now() })
          else s.entries.push({ id: `pr${Date.now()}`, kind: 'assistant', text: '已取消该写入操作。需要调整参数可以告诉我。', at: now() })
          s.updatedAt = now()
          broadcast(s)
          return { ok: true }
        }
      }
      return { ok: false }
    }
    default: throw Object.assign(new Error(`mock host 不支持 ${method}`), { code: 'USAGE' })
  }
}

// 演示窗口：浅色窗口、侧栏和文字块，每次点击画一个橙点，用来核对坐标。
const demoWindow = { width: 900, height: 600, clicks: [], typed: 0, scroll: 0 }
function drawWindow() {
  const { width: w, height: h } = demoWindow
  const raw = Buffer.alloc((w * 3 + 1) * h, 0xff)
  const rect = (x, y, rw, rh, [r, g, b]) => {
    for (let j = Math.max(0, y); j < Math.min(h, y + rh); j++) for (let i = Math.max(0, x); i < Math.min(w, x + rw); i++) raw.set([r, g, b], j * (w * 3 + 1) + 1 + i * 3)
  }
  for (let j = 0; j < h; j++) raw[j * (w * 3 + 1)] = 0
  rect(0, 0, w, 40, [236, 236, 238])
  ;[[255, 95, 87], [254, 188, 46], [40, 200, 64]].forEach((c, i) => rect(16 + i * 22, 14, 12, 12, c))
  rect(0, 40, 200, h, [246, 246, 247])
  for (let i = 0; i < 8; i++) rect(20, 64 + i * 34, 90 + (i * 37) % 60, 10, [190, 190, 195])
  for (let i = 0; i < 30; i++) rect(230, 70 + i * 26 - demoWindow.scroll, 240 + (i * 97) % 380, 9, [120, 120, 128])
  rect(230, h - 50, 20 + Math.min(600, demoWindow.typed * 9), 16, [40, 40, 44])
  for (const [x, y] of demoWindow.clicks) rect(x - 6, y - 6, 12, 12, [242, 88, 27])
  const chunk = (type, data) => {
    const body = Buffer.concat([Buffer.from(type), data])
    const out = Buffer.alloc(body.length + 8)
    out.writeUInt32BE(data.length, 0)
    body.copy(out, 4)
    out.writeUInt32BE(crc32(body), body.length + 4)
    return out
  }
  const head = Buffer.alloc(13)
  head.writeUInt32BE(w, 0)
  head.writeUInt32BE(h, 4)
  head.set([8, 2], 8)
  return Buffer.concat([Buffer.from([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]), chunk('IHDR', head), chunk('IDAT', deflateSync(raw)), chunk('IEND', Buffer.alloc(0))]).toString('base64')
}

const demoDir = join(home, 'project')
mkdirSync(demoDir, { recursive: true })
const tools = new WorkspaceTools({
  store: { getSession: (id) => sessions.get(id) || null },
  _assertAuthorized() {},
  _effectiveTurnPermission: () => 'full',
  _promptUserPermission: async () => 'allow_once',
  workbenchManager: {
    getProjectSync: (id) => ({ prj_code: { id, name: '示例代码库' }, prj_media: { id, name: '内容工作室' } })[id] || null,
    resolveProjectDir: async () => ({ dir: demoDir }),
  },
})
tools.computer = new WorkspaceComputer(async (req) => {
  switch (req.action) {
    case 'status': return { trusted: true, screenRecording: true }
    case 'apps': return { apps: [{ pid: 7, name: '备忘录', bundle: 'demo.notes', launch: 1, active: true }, { pid: 8, name: 'Xcode', bundle: 'demo.xcode', launch: 2 }] }
    case 'windows': return { windows: [{ index: 0, title: req.pid === 8 ? 'HsocialMobile' : '周报草稿' }] }
    case 'screenshot': return { image: drawWindow(), width: demoWindow.width, height: demoWindow.height, title: req.title }
    case 'click_at': demoWindow.clicks = [...demoWindow.clicks.slice(-4), [Math.round(req.x), Math.round(req.y)]]; break
    case 'type': demoWindow.typed += req.text.length; break
    case 'scroll': demoWindow.scroll = Math.min(300, Math.max(0, demoWindow.scroll + req.deltaY)); break
    case 'key': demoWindow.typed += req.key === 'backspace' ? -1 : 1; break
  }
  console.log(`[mock-window] ${JSON.stringify({ action: req.action, x: req.x, y: req.y, key: req.key, modifiers: req.modifiers, chars: req.text?.length, deltaY: req.deltaY })}`)
  return { ok: true, title: req.title }
})
// 一条由智能体启动、持续输出的命令，用来演示观看与接管。
async function startAgentTerminal() {
  if (process.platform === 'win32') return
  await tools.call('terminal', { action: 'run', command: 'i=0; while true; do i=$((i+1)); printf "\\033[32mPASS\\033[0m test %d\\n" $i; sleep 2; done', cols: 60, rows: 24 },
    { session: sessions.get('s_hot'), check() {}, permissionMode: 'full' })
}

const handledRequests = new Set()
const remoteAllowed = new Set()
const link = new MobileLink({
  dispatch,
  ...(process.argv.includes('--loopback') ? { lanHost: '127.0.0.1', lanPort: 0, advertiseLan: false } : {}),
  readSessionsSnapshot: async () => ({ sessions: [...sessions.values()], activeSessionIds: [...running] }),
  subscribeEvents: (sink) => {
    sinks.add(sink)
    return () => sinks.delete(sink)
  },
  onStatus: (s) => {
    for (const d of allowRemote ? s.devices : []) {
      if (d.remoteControl || remoteAllowed.has(d.deviceId)) continue
      remoteAllowed.add(d.deviceId)
      setImmediate(() => void link.setDeviceRemote(d.deviceId, true).catch(() => {}).finally(() => remoteAllowed.delete(d.deviceId)))
    }
    const lanInfo = s.lanListening ? (s.lanAddresses?.[0] || `:${s.lanPort}`) : 'off'
    console.log(`[mock-host:${hostName}] lan=${lanInfo} relay=${s.relayConnection} devices=${s.devices.length} online=${s.devices.filter((d) => d.online).length} requests=${s.requests.length}`)
    for (const r of s.requests) {
      if (handledRequests.has(r.requestId)) continue
      handledRequests.add(r.requestId)
      console.log(`\n>>> 收到配对请求：「${r.deviceName}」(${r.model})  确认码：${r.code.slice(0, 3)} ${r.code.slice(3)}`)
      if (autoApproveMs !== null) {
        console.log(`>>> ${autoApproveMs}ms 后自动允许…`)
        setTimeout(() => void link.approvePairing({ requestId: r.requestId, approve: true, grant }).catch(() => {}), autoApproveMs)
      } else if (process.stdin.isTTY) {
        const rl = readline.createInterface({ input: process.stdin, output: process.stdout })
        rl.question('核对手机上的 6 位数字后输入 y 允许 / n 拒绝：', (ans) => {
          rl.close()
          void link.approvePairing({ requestId: r.requestId, approve: ans.trim().toLowerCase() === 'y', grant }).catch(() => {})
        })
      }
    }
  },
  homeDir: join(home, 'mobile'),
  hostName,
  // --server：扮演云服务器，助理只住在这种主机上。
  headless: process.argv.includes('--server'),
  appVersion: '0.4.0-mock',
})

link.remote = new RemoteControl(tools)
if (allowRemote) await startAgentTerminal()
await link.init()
await link.setEnabled({ enabled: true, relayUrl })
for (let i = 0; i < 60 && link.status().connection !== 'online'; i++) await sleep(100)
// The desktop bridge normally owns the event loop. Here the LAN listener is
// the only long-running component, including when Bonjour is disabled.
link.lanServer?.ref()

function issuePairing() {
  const { link: uri, shortCode, expiresAt } = link.createPairing()
  writeFileSync(join(home, 'mobile', 'pair.txt'), uri, { mode: 0o600 })
  if (shortCode) {
    console.log(`\n配对短码：${shortCode}（${new Date(expiresAt).toLocaleTimeString()} 前有效）`)
  } else {
    console.log(`\n纯局域网直连模式（未配置中继，不生成 8 位短码；${new Date(expiresAt).toLocaleTimeString()} 前有效）`)
  }
  console.log(`配对链接：${uri}\n`)
}
issuePairing()
process.on('SIGUSR1', issuePairing)
process.on('SIGINT', () => {
  link.dispose()
  void tools.dispose().finally(() => process.exit(0))
})
