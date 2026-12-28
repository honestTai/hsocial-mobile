import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { generateKeyPairSync, sign } from 'node:crypto'
import { after, before, test } from 'node:test'
import { fileURLToPath } from 'node:url'
import { createRelay, hostIdFromPublicKey, signInText } from '../src/relay.mjs'

let relay
let origin
let base
const ACCESS_KEY = `hrk_${'A'.repeat(43)}`

before(async () => {
  relay = createRelay({ accessKey: ACCESS_KEY, limits: { heartbeatMs: 60_000, firstReplyTimeoutMs: 500, acceptTimeoutMs: 400 } })
  const addr = await relay.listen(0, '127.0.0.1')
  origin = `http://127.0.0.1:${addr.port}`
  base = origin.replace('http', 'ws')
})
after(() => relay.close())

function queue(ws) {
  const items = []
  ws.binaryType = 'arraybuffer'
  ws.addEventListener('message', (ev) => items.push(typeof ev.data === 'string' ? (ev.data === 'pong' ? 'pong' : JSON.parse(ev.data)) : Buffer.from(ev.data)))
  ws.addEventListener('close', (ev) => items.push({ closed: ev.code }))
  return async (timeoutMs = 2000) => {
    const deadline = Date.now() + timeoutMs
    while (!items.length) {
      if (Date.now() > deadline) throw new Error('timeout')
      await new Promise((r) => setTimeout(r, 10))
    }
    return items.shift()
  }
}
const opened = (ws) => new Promise((r) => ws.addEventListener('open', r))

async function signIn({ keys = generateKeyPairSync('ed25519'), token = ACCESS_KEY, signOrigin } = {}) {
  const pub = Buffer.from(keys.publicKey.export({ format: 'jwk' }).x, 'base64url')
  const id = hostIdFromPublicKey(pub)
  const ws = new WebSocket(`${base}/v1/hosts/${id}`)
  const next = queue(ws)
  const ch = await next()
  assert.equal(ch.type, 'challenge')
  const sig = sign(null, Buffer.from(signInText(signOrigin || origin, id, ch.nonce)), keys.privateKey)
  ws.send(JSON.stringify({ type: 'sign-in', publicKey: pub.toString('base64url'), signature: sig.toString('base64url'), token }))
  return { ws, next, id, keys }
}

test('discovery and ping endpoints', async () => {
  const d = await (await fetch(`${origin}/v1`)).json()
  assert.equal(d.relay, 'hsocial')
  assert.equal(d.protocol, 1)
  assert.ok(d.features.includes('access-key'))
  assert.equal((await fetch(`${origin}/v1/ping`)).status, 204)
  assert.equal((await fetch(`${origin}/v1/hosts/${'a'.repeat(26)}`)).status, 426)
})

test('sign-in is bound to origin, id and access key', async () => {
  const wrongOrigin = await signIn({ signOrigin: 'https://evil.example' })
  assert.deepEqual(await wrongOrigin.next(), { closed: 4401 })
  const wrongKey = await signIn({ token: `hrk_${'B'.repeat(43)}` })
  assert.deepEqual(await wrongKey.next(), { closed: 4401 })
  const ok = await signIn()
  assert.deepEqual(await ok.next(), { type: 'ready' })
  ok.ws.send('ping')
  assert.equal(await ok.next(), 'pong')
  ok.ws.close()
})

test('device → incoming → accept → joined, binary passes both ways', async () => {
  const host = await signIn()
  assert.deepEqual(await host.next(), { type: 'ready' })
  const dev = new WebSocket(`${base}/v1/hosts/${host.id}/connect`)
  const dnext = queue(dev)
  await opened(dev)
  dev.send(JSON.stringify({ type: 'connect', features: ['drain'] }))
  const inc = await host.next()
  assert.equal(inc.type, 'incoming')
  const acc = new WebSocket(`${base}/v1/hosts/${host.id}/accept/${inc.token}`)
  const anext = queue(acc)
  assert.deepEqual(await dnext(), { type: 'joined' })
  dev.send(Buffer.from([1, 2, 3]))
  assert.deepEqual([...(await anext())], [1, 2, 3])
  acc.send(Buffer.from([9]))
  assert.deepEqual([...(await dnext())], [9])
  acc.close()
  assert.deepEqual(await dnext(), { closed: 1000 })
  host.ws.close()
})

test('offline host, unanswered pair and replaced sign-in', async () => {
  const dev = new WebSocket(`${base}/v1/hosts/${'b'.repeat(26)}/connect`)
  const dnext = queue(dev)
  await opened(dev)
  dev.send(JSON.stringify({ type: 'connect' }))
  assert.deepEqual(await dnext(), { closed: 4404 })

  const host = await signIn()
  await host.next()
  // host never opens accept → device gets 4404
  const d2 = new WebSocket(`${base}/v1/hosts/${host.id}/connect`)
  const d2next = queue(d2)
  await opened(d2)
  d2.send(JSON.stringify({ type: 'connect' }))
  assert.equal((await host.next()).type, 'incoming')
  assert.deepEqual(await d2next(), { closed: 4404 })

  // accepted but host side never answers → 4408 for both
  const d3 = new WebSocket(`${base}/v1/hosts/${host.id}/connect`)
  const d3next = queue(d3)
  await opened(d3)
  d3.send(JSON.stringify({ type: 'connect' }))
  const inc = await host.next()
  const acc = new WebSocket(`${base}/v1/hosts/${host.id}/accept/${inc.token}`)
  const anext = queue(acc)
  assert.deepEqual(await d3next(), { type: 'joined' })
  assert.deepEqual(await d3next(), { closed: 4408 })
  assert.deepEqual(await anext(), { closed: 4408 })

  const again = await signIn({ keys: host.keys })
  assert.deepEqual(await again.next(), { type: 'ready' })
  assert.deepEqual(await host.next(), { type: 'replaced' })
  assert.deepEqual(await host.next(), { closed: 4409 })
  again.ws.close()
})

test('short pairing codes redeem once', async () => {
  const host = await signIn()
  await host.next()
  host.ws.send(JSON.stringify({ type: 'pair-code', code: 'K7M9P4X2', link: 'hsocial://pair#abc' }))
  await new Promise((r) => setTimeout(r, 50))
  const redeem = (code) => fetch(`${origin}/v1/pair-codes/redeem`, { method: 'POST', body: JSON.stringify({ code }) })
  const r1 = await redeem('k7m9-p4x2')
  assert.equal(r1.status, 200)
  assert.equal((await r1.json()).link, 'hsocial://pair#abc')
  assert.equal((await redeem('K7M9P4X2')).status, 404)
  assert.equal((await redeem('nope')).status, 400)
  host.ws.close()
})

test('oversized frames close with 1009, origin header not required', async () => {
  const host = await signIn()
  await host.next()
  host.ws.send('x'.repeat(70 * 1024))
  assert.deepEqual(await host.next(), { closed: 1009 })
})

test('allowedHosts validation rejects empty/malformed lists and setAccessKey tears down established and detached tunnels', async () => {
  assert.throws(() => createRelay({ allowedHosts: [] }), /cannot be empty/)
  assert.throws(() => createRelay({ allowedHosts: ' , , ' }), /cannot be empty/)
  assert.throws(() => createRelay({ allowedHosts: 42 }), /Invalid relay allowedHosts/)
  assert.throws(() => createRelay({ allowedHosts: ['bad!host'] }), /Invalid relay allowed hostId/)
  assert.throws(() => createRelay({ accessKey: 'weak' }), /Invalid relay accessKey/)
  assert.throws(() => createRelay({ accessKey: '   ' }), /Invalid relay accessKey/)
  assert.throws(() => createRelay({ accessKey: '' }), /Invalid relay accessKey/)
  assert.equal(relay.stats().accessKeyRequired, true)
  assert.equal(relay.stats().accessKeyMask, 'hrk_…AAAA')
  const cliScript = fileURLToPath(new URL('../src/cli.mjs', import.meta.url))
  const emptyKeyCli = spawnSync(process.execPath, [cliScript], {
    env: { ...process.env, RELAY_ACCESS_KEY: '', PORT: '0' },
    encoding: 'utf8',
    timeout: 5000,
  })
  assert.notEqual(emptyKeyCli.status, 0)
  assert.throws(
    () => createRelay({ origin: 'https://bad host#key=hrk_SECRET_SENTINEL' }),
    (err) => err instanceof Error && /Invalid relay origin URL/.test(err.message) && !err.message.includes('SECRET_SENTINEL'),
  )
  assert.throws(() => relay.setAccessKey(), /Invalid relay accessKey/)
  assert.throws(() => relay.setAccessKey(null), /Invalid relay accessKey/)
  assert.throws(() => relay.setAccessKey('bad-key'), /Invalid relay accessKey/)
  assert.throws(() => relay.setAccessKey(''), /Invalid relay accessKey/)

  // P2-12: Retired/replaced host control socket CANNOT register or clear pair codes
  const host1 = await signIn()
  assert.deepEqual(await host1.next(), { type: 'ready' })
  const host2 = await signIn({ keys: host1.keys })
  assert.deepEqual(await host2.next(), { type: 'ready' })
  assert.deepEqual(await host1.next(), { type: 'replaced' })
  host1.ws.send(JSON.stringify({ type: 'pair-code', code: 'ZZZZ9999', link: 'hsocial://pair#stale' }))
  await new Promise((r) => setTimeout(r, 30))
  assert.equal(relay.stats().pairCodes, 0)
  host2.ws.close()
  await host2.next()

  const host = await signIn()
  assert.deepEqual(await host.next(), { type: 'ready' })
  const dev = new WebSocket(`${base}/v1/hosts/${host.id}/connect`)
  const dnext = queue(dev)
  await opened(dev)
  dev.send(JSON.stringify({ type: 'connect' }))
  const inc = await host.next()
  assert.equal(inc.type, 'incoming')
  const acc = new WebSocket(`${base}/v1/hosts/${host.id}/accept/${inc.token}`)
  const anext = queue(acc)
  assert.deepEqual(await dnext(), { type: 'joined' })
  acc.send(Buffer.from('ping-bytes'))
  assert.equal((await dnext()).toString('utf8'), 'ping-bytes')
  assert.equal(relay.stats().devices, 1)

  // Detach host control socket BEFORE rotation (simulating control drop / replacement race, P1-09)
  host.ws.close()
  assert.deepEqual(await host.next(), { closed: 1005 })
  assert.equal(relay.stats().hosts, 0)
  assert.equal(relay.stats().devices, 1)

  const NEXT_KEY = `hrk_${'B'.repeat(43)}`
  relay.setAccessKey(NEXT_KEY)
  assert.deepEqual(await dnext(), { closed: 4401 })
  assert.deepEqual(await anext(), { closed: 4401 })
  assert.equal(relay.stats().hosts, 0)
  assert.equal(relay.stats().devices, 0)

  // Old key rejected, new key accepted; restore ACCESS_KEY cleanly
  const stale = await signIn({ token: ACCESS_KEY })
  assert.deepEqual(await stale.next(), { closed: 4401 })
  const fresh = await signIn({ token: NEXT_KEY })
  assert.deepEqual(await fresh.next(), { type: 'ready' })
  fresh.ws.close()
  relay.setAccessKey(ACCESS_KEY)
})
