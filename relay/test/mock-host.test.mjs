import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { once } from 'node:events'
import { existsSync, mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import test from 'node:test'
import { setTimeout as sleep } from 'node:timers/promises'
import { fileURLToPath } from 'node:url'
import { desktopDir } from './support/desktop.mjs'

const options = { timeout: 30000, skip: !existsSync(join(desktopDir, 'bridge', 'execution-context.mjs')) }

async function pairedPhone(t, ...flags) {
  const { createDeviceIdentity, connectPhoneLan } = await import('./support/phone.mjs')
  const dir = mkdtempSync(join(tmpdir(), 'hsocial-mock-check-'))
  const pairFile = join(dir, 'mobile', 'pair.txt')
  const script = fileURLToPath(new URL('../../tools/mock-host.mjs', import.meta.url))
  const child = spawn(process.execPath, [script, '--loopback', '--auto-approve', '20', ...flags], {
    stdio: 'ignore', env: { ...process.env, MOCK_HOST_HOME: dir, HSOCIAL_DESKTOP_DIR: desktopDir },
  })
  let phone
  t.after(async () => {
    phone?.close()
    if (child.exitCode === null && child.signalCode === null) {
      const exited = once(child, 'exit')
      child.kill('SIGINT')
      await exited
    }
    rmSync(dir, { recursive: true, force: true })
  })
  for (let i = 0; i < 160 && !existsSync(pairFile) && child.exitCode === null; i++) await sleep(50)
  assert.ok(existsSync(pairFile), 'demo host did not issue a pairing link')
  phone = await connectPhoneLan({ device: createDeviceIdentity(), link: readFileSync(pairFile, 'utf8') })
  return phone
}

test('demo host supports a scoped agent task, a retried first turn and a streamed response', options, async (t) => {
  const phone = await pairedPhone(t)
  const args = { agentId: 'codex', projectId: 'prj_media', expectedHostId: phone.known.hostId }
  const workspace = await phone.call('acp.workspace', args)
  assert.equal(workspace.mcpServers[0].id, 'media')
  const send = () => phone.call('acp.prompt', {
    ...args, text: 'review', clientRequestId: 'demo-test-001', mcpServerIds: ['media'],
  })
  const { sessionId } = await send()
  assert.equal((await send()).sessionId, sessionId)
  await phone.waitFor((e) => e.channel === 'acp:session:digest' && e.session?.id === sessionId && !e.session.running, 5000)
  const { session } = await phone.call('acp.getSession', { sessionId })
  assert.equal(session.entries.filter((e) => e.kind === 'user').length, 1)
  assert.match(session.entries.at(-1).text, /账号分析/)
})

test('phone answers a question and withdraws a queued prompt', options, async (t) => {
  const phone = await pairedPhone(t)
  const expectedHostId = phone.known.hostId
  const { sessions } = await phone.call('mobile.sessions', {})
  assert.equal(sessions.find((s) => s.id === 's_question').questionCount, 1)
  const answer = () => phone.call('acp.answerQuestion', { expectedHostId, sessionId: 's_question', questionId: 'ask_migrate', action: 'accept', answers: { way: 'online', backup: true } })
  assert.deepEqual(await answer(), { ok: true })
  await assert.rejects(answer(), { code: 'not_found' })
  const { session } = await phone.call('acp.getSession', { sessionId: 's_question' })
  assert.deepEqual(session.entries.find((e) => e.id === 'ask_migrate').answers, { way: 'online', backup: true })

  await phone.call('acp.prompt', { expectedHostId, sessionId: 's_question', text: '慢一点', clientRequestId: 'queue-test-001' })
  await phone.call('acp.prompt', { expectedHostId, sessionId: 's_question', text: '之后再做', clientRequestId: 'queue-test-002' })
  const queued = (await phone.call('acp.getSession', { sessionId: 's_question' })).session.queuedPrompts
  assert.equal(queued.length, 1)
  await phone.call('acp.dequeue', { expectedHostId, sessionId: 's_question', queueId: queued[0].id })
  assert.deepEqual((await phone.call('acp.getSession', { sessionId: 's_question' })).session.queuedPrompts, [])
})

test('phone is refused remote control until the computer allows it', options, async (t) => {
  const phone = await pairedPhone(t)
  const expectedHostId = phone.known.hostId
  assert.equal(phone.welcome.device.remoteControl, false)
  assert.equal((await phone.call('remote.status', { expectedHostId })).reason, 'switch')
  await assert.rejects(phone.call('remote.terminal', { expectedHostId, action: 'run' }), { code: 'remote_disabled' })
})

test('allowed phone drives a window and a terminal, and takes over from an agent', { ...options, skip: options.skip || process.platform === 'win32' }, async (t) => {
  const phone = await pairedPhone(t, '--allow-remote')
  const remote = (tool, params) => phone.call(`remote.${tool}`, { expectedHostId: phone.known.hostId, ...params })
  let status
  for (let i = 0; i < 40 && !status?.allowed; i++, await sleep(50)) status = await remote('status')
  const agent = status.terminals.find((x) => x.agent)
  assert.equal(status.agents[0].id, agent.id)
  await assert.rejects(remote('terminal', { action: 'input', id: agent.id, data: 'x' }), { code: 'needs_takeover' })
  assert.equal((await remote('terminal', { action: 'take', id: agent.id })).held, true)
  assert.equal((await remote('terminal', { action: 'release', id: agent.id })).held, false)

  const { id } = await remote('terminal', { action: 'run', cols: 80, rows: 24 })
  await remote('terminal', { action: 'input', id, data: 'echo hi-$((40+2))\r' })
  let text = ''
  for (let cursor = 0, i = 0; i < 20 && !text.includes('hi-42'); i++) {
    const r = await remote('terminal', { action: 'read', id, cursor, waitMs: 500 })
    cursor = r.cursor
    text += r.output
  }
  assert.match(text, /hi-42/)
  await remote('terminal', { action: 'close', id })

  await remote('computer', { action: 'enable', pid: 7, window: 0, title: '周报草稿' })
  const frame = await remote('computer', { action: 'frame', maxDim: 900, quality: 50 })
  assert.deepEqual([frame.width, frame.height], [900, 600])
  assert.equal((await remote('computer', { action: 'frame', frameId: frame.frameId })).unchanged, true)
  await remote('computer', { action: 'click_at', x: 300, y: 200, button: 'left', clicks: 1 })
  assert.notEqual((await remote('computer', { action: 'frame', frameId: frame.frameId })).frameId, frame.frameId)
})
