// 用 cacophony 公开测试向量校验桌面端 Noise 实现（IK / IKpsk1，25519 + ChaChaPoly + SHA256）。
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { join } from 'node:path'
import { test } from 'node:test'
import { loadDesktopModule } from './support/desktop.mjs'

const vectors = JSON.parse(readFileSync(new URL('./vectors/noise-vectors.json', import.meta.url), 'utf8'))
const noise = await loadDesktopModule('mobile-noise.mjs')

for (const v of vectors) {
  test(`standard vector ${v.protocol_name}`, { skip: !noise && 'hsocial desktop not found' }, () => {
    const hex = (s) => Buffer.from(s, 'hex')
    const psk = v.init_psks?.length ? hex(v.init_psks[0]) : null
    const ini = new noise.Handshake({
      initiator: true,
      s: noise.x25519FromPrivate(hex(v.init_static)),
      rs: hex(v.init_remote_static),
      psk,
      prologue: hex(v.init_prologue),
      e: noise.x25519FromPrivate(hex(v.init_ephemeral)),
    })
    const resp = new noise.Handshake({
      initiator: false,
      s: noise.x25519FromPrivate(hex(v.resp_static)),
      psk,
      prologue: hex(v.resp_prologue),
      e: noise.x25519FromPrivate(hex(v.resp_ephemeral)),
    })
    const [m0, m1, ...rest] = v.messages
    const c0 = ini.writeMessage1(hex(m0.payload))
    assert.equal(c0.toString('hex'), m0.ciphertext)
    assert.equal(resp.readMessage1(c0).toString('hex'), m0.payload)
    const w = resp.writeMessage2(hex(m1.payload))
    assert.equal(w.message.toString('hex'), m1.ciphertext)
    const r = ini.readMessage2(w.message)
    assert.equal(r.payload.toString('hex'), m1.payload)
    assert.equal(ini.handshakeHash.toString('hex'), v.handshake_hash)
    assert.equal(resp.handshakeHash.toString('hex'), v.handshake_hash)
    rest.forEach((m, i) => {
      const fromInitiator = i % 2 === 0
      const [tx, rx] = fromInitiator ? [r.send, w.recv] : [w.send, r.recv]
      const ct = tx.encryptWithAd(Buffer.alloc(0), hex(m.payload))
      assert.equal(ct.toString('hex'), m.ciphertext)
      assert.equal(rx.decryptWithAd(Buffer.alloc(0), ct).toString('hex'), m.payload)
    })
  })
}

test('channel framing pads to buckets, fragments, deflates and rejects tampering', { skip: !noise && 'hsocial desktop not found' }, () => {
  const a = noise.generateX25519()
  const b = noise.generateX25519()
  const ini = new noise.Handshake({ initiator: true, s: a, rs: b.publicKey })
  const resp = new noise.Handshake({ initiator: false, s: b })
  resp.readMessage1(ini.writeMessage1())
  const w = resp.writeMessage2()
  const r = ini.readMessage2(w.message)
  assert.equal(noise.pairingCode(ini.handshakeHash), noise.pairingCode(resp.handshakeHash))
  const wire = []
  const left = new noise.SecureChannel({ send: r.send, recv: r.recv, sendRaw: (m) => wire.push(m) })
  const right = new noise.SecureChannel({ send: w.send, recv: w.recv, sendRaw: () => {} })
  left.sendJson({ hello: 'x' })
  assert.equal(wire[0].length, 256 + 16)
  const big = { blob: Array.from({ length: 30000 }, (_, i) => `${i}-${Math.random()}`).join(',') }
  left.sendJson(big)
  assert.ok(wire.length > 2)
  assert.ok(wire.every((m) => m.length <= 65535))
  const got = wire.map((m) => right.receive(m)).filter(Boolean)
  assert.deepEqual(got[0].value, { hello: 'x' })
  assert.deepEqual(got[1].value, big)
  wire.length = 0
  left.sendJson({ again: true })
  wire[0][10] ^= 1
  assert.throws(() => right.receive(wire[0]))
})

test('pairing link round trip (v1 compat + v2 LAN-only + v2 dual-route) and LAN framing', { skip: !noise && 'hsocial desktop not found' }, () => {
  const hostId = noise.relayHostId(Buffer.alloc(32, 1))
  // v1 兼容解码
  const v1 = noise.encodePairingLink({
    version: 1,
    hostStatic: Buffer.alloc(32, 7),
    psk: Buffer.alloc(32, 9),
    hostId,
    expiresAt: 1_800_000_000_000,
    relays: ['https://relay.example.com', 'http://127.0.0.1:18640'],
    name: '小明的 MacBook Pro',
  })
  const backV1 = noise.decodePairingLink(v1)
  assert.equal(backV1.version, 1)
  assert.equal(backV1.name, '小明的 MacBook Pro')
  assert.deepEqual(backV1.relays, ['https://relay.example.com', 'http://127.0.0.1:18640'])
  assert.deepEqual(backV1.addresses, [])
  assert.equal(backV1.hostId.length, 26)
  assert.equal(backV1.expiresAt, 1_800_000_000_000)

  // v2 纯局域网（无中继）
  const v2Lan = noise.encodePairingLink({
    hostStatic: Buffer.alloc(32, 7),
    psk: Buffer.alloc(32, 9),
    hostId,
    expiresAt: 1_800_000_000_000,
    relays: [],
    addresses: ['192.168.1.25:18642', '100.64.0.9:18642'],
    name: '办公室 Mac',
  })
  const backLan = noise.decodePairingLink(v2Lan)
  assert.equal(backLan.version, 2)
  assert.deepEqual(backLan.relays, [])
  assert.deepEqual(backLan.addresses, ['192.168.1.25:18642', '100.64.0.9:18642'])
  assert.equal(backLan.name, '办公室 Mac')

  // v2 局域网 + 自建中继双路由
  const v2Both = noise.encodePairingLink({
    hostStatic: Buffer.alloc(32, 7),
    psk: Buffer.alloc(32, 9),
    hostId,
    expiresAt: 1_800_000_000_000,
    relays: ['https://my-relay.example.com'],
    addresses: ['192.168.1.25:18642'],
    name: '双模电脑',
  })
  const backBoth = noise.decodePairingLink(v2Both)
  assert.deepEqual(backBoth.relays, ['https://my-relay.example.com'])
  assert.deepEqual(backBoth.addresses, ['192.168.1.25:18642'])

  // 零路由必须拒绝
  assert.throws(() =>
    noise.encodePairingLink({
      hostStatic: Buffer.alloc(32, 7),
      psk: Buffer.alloc(32, 9),
      hostId,
      expiresAt: 1_800_000_000_000,
      relays: [],
      addresses: [],
      name: '空路由',
    }),
  )

  // LAN TCP 2 字节长度帧拆分重组与边界保护
  const frames = []
  const reader = new noise.LanFrameReader((f) => frames.push(f))
  const combined = Buffer.concat([noise.encodeLanFrame(Buffer.from('hello')), noise.encodeLanFrame(Buffer.from('world!'))])
  reader.push(combined.subarray(0, 3))
  reader.push(combined.subarray(3, 9))
  reader.push(combined.subarray(9))
  assert.deepEqual(frames.map((f) => f.toString()), ['hello', 'world!'])
  assert.throws(() => new noise.LanFrameReader(() => {}).push(Buffer.from([0, 0, 1])))
  assert.throws(() => new noise.LanFrameReader(() => {}, 16).push(Buffer.alloc(32, 1)))
})

void join
