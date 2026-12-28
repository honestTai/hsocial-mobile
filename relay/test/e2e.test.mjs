// 端到端：中继 + 桌面端 MobileLink（hsocial/desktop/bridge）+ 手机参考实现。
// 包含 GPT-6.3 审核指出的全部 P1 缺陷回归用例。
import assert from 'node:assert/strict'
import { createHash, randomBytes, randomUUID } from 'node:crypto'
import { mkdirSync, mkdtempSync, rmdirSync, rmSync, statSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { after, before, test } from 'node:test'
import { createRelay } from '../src/relay.mjs'
import { loadDesktopModule } from './support/desktop.mjs'

const linkMod = await loadDesktopModule('mobile-link.mjs')
const skip = !linkMod && 'hsocial desktop not found'
const phoneMod = linkMod ? await import('./support/phone.mjs') : null

let relay
let origin
let link
let home
const sinks = new Set()
const emit = (e) => sinks.forEach((s) => s(e))

const sessions = {
  s1: { id: 's1', title: '露营分析', agentId: 'codex', modelId: 'gpt', permissionMode: 'readonly', createdAt: 'a', updatedAt: 'b', entries: [{ id: 'u', kind: 'user', text: 'hi', at: 'a' }, { id: 'a', kind: 'assistant', text: '## 结论\n完成', at: 'b' }] },
  s2: { id: 's2', title: '发微博', agentId: 'claude', modelId: 'opus', permissionMode: 'confirm_writes', createdAt: 'a', updatedAt: 'c', entries: [{ id: 'perm_1', kind: 'permission', command: 'hsocial weibo post publish --text hi', status: 'pending', at: 'c' }] },
  full: { id: 'full', title: 'full', agentId: 'codex', modelId: 'gpt', permissionMode: 'full', createdAt: 'a', updatedAt: 'a', entries: [] },
}

async function dispatch(method, params) {
  switch (method) {
    case 'acp.sessions':
      return { sessions: Object.values(sessions).map(({ entries, ...s }) => s), activeSessionIds: ['s1'] }
    case 'acp.getSession':
      return { session: sessions[params.sessionId] || null, running: params.sessionId === 's1' }
    case 'acp.updateSession': {
      const s = sessions[params.sessionId]
      if (params.permissionMode) s.permissionMode = params.permissionMode
      return { session: s }
    }
    case 'acp.permission':
      return { ok: params.permissionId === 'perm_1' }
    case 'acp.workspace':
      return { projects: [{ id: 'demo', name: 'Demo' }], mcpServers: [{ id: 'media', name: 'Media' }] }
    case 'acp.prompt':
      return { ok: true, params }
    case 'dashboard.snapshot':
      return {
        stats: { datasetCount: 1 },
        datasets: [{ id: 'd', title: 'x', count: 3, items: [1, 2, 3] }],
        operations: [],
        hotSnapshots: { weibo: { platformId: 'weibo', updatedAt: '2026-12-19T00:00:00Z', keywords: [{ rank: 1, word: '热词', tag: 123 }] } },
      }
    case 'dashboard.dataset':
      return { dataset: { id: params.id, blob: 'x'.repeat(300 * 1024) } }
    default:
      throw Object.assign(new Error(method), { code: 'USAGE' })
  }
}

before(async () => {
  if (skip) return
  relay = createRelay({ limits: { heartbeatMs: 60_000 } })
  const addr = await relay.listen(0, '127.0.0.1')
  origin = `http://127.0.0.1:${addr.port}`
  home = mkdtempSync(join(tmpdir(), 'hsocial-mobile-'))
  link = new linkMod.MobileLink({
    dispatch,
    subscribeEvents: (s) => {
      sinks.add(s)
      return () => sinks.delete(s)
    },
    homeDir: join(home, 'mobile'),
    hostName: 'Test Mac',
    appVersion: '9.9.9',
    lanHost: '127.0.0.1',
    lanPort: 0,
    advertiseLan: false,
    peerIdleMs: 180,
    summaryThrottleMs: 300,
  })
  await link.init()
  await link.setEnabled({ enabled: true, relayUrl: origin })
  for (let i = 0; i < 100 && link.status().connection !== 'online'; i++) await new Promise((r) => setTimeout(r, 20))
  assert.equal(link.status().connection, 'online')
})

after(async () => {
  link?.dispose()
  await relay?.close()
  if (home) rmSync(home, { recursive: true, force: true })
})

let device
let known

test('P1-01: approval stage stays alive past peerIdleMs, then approves with matching 6-digit code', { skip }, async () => {
  device = phoneMod.createDeviceIdentity('小明的 iPhone')
  const { link: pairLink, shortCode } = link.createPairing()
  assert.match(shortCode, /^[2-9A-Z]{4}-[2-9A-Z]{4}$/)
  let phoneCode = null
  const connecting = phoneMod.connectPhone({ link: pairLink, device, onConfirming: (c) => (phoneCode = c) })
  for (let i = 0; i < 100 && link.status().requests.length === 0; i++) await new Promise((r) => setTimeout(r, 20))
  const [req] = link.status().requests
  assert.equal(req.deviceName, '小明的 iPhone')
  for (let i = 0; i < 50 && !phoneCode; i++) await new Promise((r) => setTimeout(r, 20))
  assert.equal(phoneCode, req.code)
  assert.equal(link.status().pairing, null, 'pairing code is single use')

  // Wait LONGER than peerIdleMs (180ms) before approving to verify approval isn't killed by idle check!
  await new Promise((r) => setTimeout(r, 420))
  assert.equal(link.status().requests.length, 1)

  await link.approvePairing({ requestId: req.requestId, approve: true })
  const phone = await connecting
  assert.equal(phone.welcome.host.name, 'Test Mac')
  assert.equal(phone.welcome.protocol, 1)
  assert.equal(JSON.stringify(phone.welcome).includes('SECRET'), false)
  assert.equal(link.status().devices.length, 1)
  assert.equal(statSync(join(home, 'mobile/devices.json')).mode & 0o777, 0o600)
  known = phone.known
  phone.close()
})

test('Interrupted LAN upload resumes via the private WebSocket relay and returns verified bytes', { skip }, async () => {
  const bytes = randomBytes(2 * 65536 + 73)
  const expectedHostId = known.hostId
  const request = { expectedHostId, requestId: randomUUID(), size: bytes.length, name: 'report.json',
    sha256: createHash('sha256').update(bytes).digest('hex') }
  let phone = await phoneMod.connectPhoneLan({ known, device })
  const write = (id, offset) => phone.call('transfers.write', { id, expectedHostId, offset, data: bytes.subarray(offset, offset + 65536).toString('base64') })
  try {
    assert.equal(phone.welcome.transfers.version, 1)
    const { id } = await phone.call('transfers.begin', request)
    assert.equal((await write(id, 0)).offset, 65536)
    phone.close()
    phone = await phoneMod.connectPhone({ known, device })
    assert.equal(phone.transport, 'relay')
    const resumed = await phone.call('transfers.begin', request)
    assert.equal(resumed.id, id)
    assert.equal(resumed.offset, 65536)
    for (let at = resumed.offset; at < bytes.length;) at = (await write(id, at)).offset
    const saved = await phone.call('transfers.finish', { id, expectedHostId })
    assert.equal(saved.sha256, request.sha256)
    const parts = []
    for (let offset = 0; offset < bytes.length;) {
      const part = await phone.call('transfers.read', { id, offset, expectedHostId })
      parts.push(Buffer.from(part.data, 'base64'))
      offset = part.offset
    }
    assert.deepEqual(Buffer.concat(parts), bytes)
    await phone.call('transfers.remove', { id, expectedHostId, confirmed: true })
  } finally { phone.close() }
})

test('desktop can deny a pairing request', { skip }, async () => {
  const other = phoneMod.createDeviceIdentity('陌生手机')
  const { link: pairLink } = link.createPairing()
  const p = phoneMod.connectPhone({ link: pairLink, device: other })
  for (let i = 0; i < 100 && link.status().requests.length === 0; i++) await new Promise((r) => setTimeout(r, 20))
  await link.approvePairing({ requestId: link.status().requests[0].requestId, approve: false })
  await assert.rejects(p, { code: 'rejected' })
  assert.equal(link.status().devices.length, 1)
})

test('wrong or reused pairing secret is dropped before msg2', { skip }, async () => {
  const { link: pairLink } = link.createPairing()
  link.cancelPairing()
  await assert.rejects(phoneMod.connectPhone({ link: pairLink, device: phoneMod.createDeviceIdentity('x') }))
})

test('RPC contracts, targeted agent tasks, unthrottled approval digest', { skip }, async () => {
  const phone = await phoneMod.connectPhone({ known, device })
  const list = await phone.call('mobile.sessions')
  assert.equal(typeof list.seq, 'number')
  const s2 = list.sessions.find((s) => s.id === 's2')
  assert.equal(s2.tone, 'waiting')
  assert.equal(s2.pending[0].destructive, true)
  assert.equal(list.sessions.find((s) => s.id === 's1').running, true)

  // P2-15: non-string hot keyword tag normalized to string
  const dash = await phone.call('mobile.dashboard')
  assert.equal(dash.hotSnapshots.weibo.keywords[0].tag, '123')

  // Guardrails
  await assert.rejects(phone.call('cli.exec', { args: ['x'] }), { code: 'restricted' })
  await assert.rejects(phone.call('acp.createSession', { permissionMode: 'full' }), { code: 'restricted' })
  for (const sessionId of ['full', 's1']) {
    const { params } = await phone.call('acp.prompt', { sessionId, text: 'hi' })
    assert.equal(params.permissionMode, undefined)
    assert.equal(params.permissionCeiling, 'confirm_writes')
  }

  // P1-02: stale permission returns not_found instead of fake ok
  await assert.rejects(phone.call('acp.permission', { permissionId: 'perm_stale', decision: 'allow_once' }), { code: 'not_found' })
  assert.deepEqual(await phone.call('acp.permission', { permissionId: 'perm_1', decision: 'allow_once' }), { ok: true })

  // P1-11: acp.updateSession returns running boolean
  const updated = await phone.call('acp.updateSession', { sessionId: 's1', permissionMode: 'confirm_writes' })
  assert.equal(updated.running, true)

  await assert.rejects(phone.call('routines.runNow', { id: 'r1' }), { code: 'restricted' })
  const expectedHostId = link.identity.hostId
  const workspace = await phone.call('acp.workspace', { agentId: 'codex', expectedHostId })
  const task = { expectedHostId, text: 'review', projectId: workspace.projects[0].id,
    mcpServerIds: workspace.mcpServers.map(({ id }) => id), clientRequestId: 'relay-first-turn' }
  const { params } = await phone.call('acp.prompt', task)
  assert.equal(params.projectId, 'demo')
  assert.deepEqual(params.mcpServerIds, ['media'])
  assert.equal(params.clientRequestId, task.clientRequestId)
  assert.equal(params.permissionCeiling, 'confirm_writes')
  await assert.rejects(phone.call('acp.prompt', { ...task, expectedHostId: 'another' }), { code: 'invalid_target' })

  // P1-03: streaming update immediately followed by pending permission is NOT swallowed by 300ms throttle
  emit({ channel: 'acp:session', sessionId: 's1', running: true, session: { ...sessions.s1, entries: [{ id: 'a1', kind: 'assistant', text: 'streaming 1' }] } })
  emit({
    channel: 'acp:session',
    sessionId: 's1',
    running: true,
    session: {
      ...sessions.s1,
      entries: [{ id: 'perm_urgent', kind: 'permission', command: 'hsocial xhs post publish', status: 'pending', at: 'now' }],
    },
  })
  const urgent = await phone.waitFor((e) => e.channel === 'acp:session:digest' && e.session?.tone === 'waiting', 200)
  assert.equal(urgent.session.pending[0].id, 'perm_urgent')
  assert.equal(typeof urgent.seq, 'number')

  // Large chunked response
  const big = await phone.call('dashboard.dataset', { id: 'd' })
  assert.equal(big.dataset.blob.length, 300 * 1024)

  phone.send({ type: 'ping' })
  await phone.waitFor((m) => m.type === 'pong')
  phone.close()
})

test('P1-07: persistence errors propagate and do not corrupt in-memory state', { skip }, async () => {
  const lockedDir = join(home, 'readonly-mobile')
  const broken = new linkMod.MobileLink({
    dispatch,
    subscribeEvents: () => () => {},
    homeDir: lockedDir,
    hostName: 'RO Mac',
    appVersion: '1.0.0',
  })
  await broken.init()
  // The store repairs directory permissions. A directory at the destination
  // reliably prevents the atomic replacement even with elevated privileges.
  mkdirSync(broken.files.settings)
  try {
    await assert.rejects(broken.setEnabled({ enabled: true, relayUrl: origin }))
    assert.equal(broken.status().enabled, false)
    rmdirSync(broken.files.settings)
    await broken.setEnabled({ enabled: true, relayUrl: origin })
    assert.equal(broken.status().enabled, true)
  } finally {
    broken.dispose()
  }
})

test('unknown device is refused; revoked device explicitly receives closing:removed', { skip }, async () => {
  const stranger = phoneMod.createDeviceIdentity('stranger')
  await assert.rejects(phoneMod.connectPhone({ known, device: stranger }))
  const live = await phoneMod.connectPhone({ known, device })
  await link.revokeDevice(link.status().devices[0].deviceId)
  for (let i = 0; i < 60 && live.closing === undefined; i++) await new Promise((r) => setTimeout(r, 20))
  assert.equal(live.closing, 'removed')
  await assert.rejects(phoneMod.connectPhone({ known, device }))
})

test('LAN-direct without any relay server: pair, approve, RPC, reconnect, and sync added self-hosted relay', { skip }, async () => {
  const lanHome = mkdtempSync(join(tmpdir(), 'hsocial-lan-only-'))
  const lanLink = new linkMod.MobileLink({
    dispatch,
    subscribeEvents: (s) => {
      sinks.add(s)
      return () => sinks.delete(s)
    },
    homeDir: join(lanHome, 'mobile'),
    hostName: 'Pure LAN Mac',
    appVersion: '0.4.0',
    lanHost: '127.0.0.1',
    lanPort: 0,
    advertiseLan: false,
    peerIdleMs: 500,
  })
  try {
    await lanLink.init()
    // 默认无官方中继：留空直接开启即进入纯局域网直连就绪态
    const st = await lanLink.setEnabled({ enabled: true, relayUrl: '' })
    assert.equal(st.relayUrl, '')
    assert.equal(st.relayConnection, 'off')
    assert.equal(st.lanListening, true)
    assert.equal(st.connection, 'online')
    assert.ok(st.lanPort > 0)
    assert.deepEqual(st.lanAddresses, [`127.0.0.1:${st.lanPort}`])

    const pair = lanLink.createPairing()
    assert.equal(pair.shortCode, null, 'LAN-only mode does not emit relay short code')
    const lanPhoneDev = phoneMod.createDeviceIdentity('局域网 iPhone')
    let lanPhoneCode = null
    const connecting = phoneMod.connectPhoneLan({
      link: pair.link,
      device: lanPhoneDev,
      onConfirming: (c) => (lanPhoneCode = c),
    })
    for (let i = 0; i < 100 && lanLink.status().requests.length === 0; i++) await new Promise((r) => setTimeout(r, 20))
    const [req] = lanLink.status().requests
    for (let i = 0; i < 50 && !lanPhoneCode; i++) await new Promise((r) => setTimeout(r, 20))
    assert.equal(lanPhoneCode, req.code)
    await lanLink.approvePairing({ requestId: req.requestId, approve: true })
    const p1 = await connecting
    assert.equal(p1.welcome.host.name, 'Pure LAN Mac')
    assert.deepEqual(p1.welcome.addresses, [`127.0.0.1:${st.lanPort}`])
    assert.deepEqual(p1.welcome.relays, [])
    assert.equal(lanLink.status().devices[0].online, true)
    assert.equal(lanLink.status().devices[0].transport, 'lan')

    const sess = await p1.call('mobile.sessions')
    assert.ok(sess.sessions.length >= 2)
    const savedKnown = p1.known
    p1.close()

    // 客户后续自行部署中继并在电脑端填入：下次局域网重连自动通过 welcome.relays 同步给手机，之后可经自建中继远程连接
    await lanLink.setEnabled({ enabled: true, relayUrl: origin })
    for (let i = 0; i < 100 && lanLink.status().relayConnection !== 'online'; i++) await new Promise((r) => setTimeout(r, 20))
    const updatedSt = lanLink.status()
    savedKnown.addresses = updatedSt.lanAddresses
    const p2 = await phoneMod.connectPhoneLan({ known: savedKnown, device: lanPhoneDev })
    assert.deepEqual(p2.welcome.relays, [origin])
    const syncedKnown = p2.known
    p2.close()

    // 手机离开局域网后，凭自动同步的自建中继地址无缝远程连接
    const p3 = await phoneMod.connectPhone({ known: syncedKnown, device: lanPhoneDev })
    assert.equal(p3.welcome.host.name, 'Pure LAN Mac')
    assert.equal(lanLink.status().devices[0].transport, 'relay')
    p3.close()
  } finally {
    lanLink.dispose()
    rmSync(lanHome, { recursive: true, force: true })
  }
})
