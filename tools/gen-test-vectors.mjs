// 生成 Node ↔ Swift 互通测试向量（SecureChannel 分桶+deflate+分片、pairingCode、PairingLink）。
// 用法：node tools/gen-test-vectors.mjs > ios/HsocialMobileTests/interop-vectors.json
import { join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = fileURLToPath(new URL('.', import.meta.url))
const desktopDir = resolve(process.env.HSOCIAL_DESKTOP_DIR || join(here, '../../hsocial/desktop'))
const noise = await import(join(desktopDir, 'bridge/mobile-noise.mjs'))

const seed = (b) => Buffer.alloc(32, b)
const iniS = noise.x25519FromPrivate(seed(1))
const iniE = noise.x25519FromPrivate(seed(2))
const respS = noise.x25519FromPrivate(seed(3))
const respE = noise.x25519FromPrivate(seed(4))
const psk = seed(9)

const ini = new noise.Handshake({ initiator: true, s: iniS, rs: respS.publicKey, psk, e: iniE })
const resp = new noise.Handshake({ initiator: false, s: respS, psk, e: respE })
const msg1 = ini.writeMessage1()
resp.readMessage1(msg1)
const w = resp.writeMessage2()
const r = ini.readMessage2(w.message)

const h2cFrames = []
const hostCh = new noise.SecureChannel({ send: w.send, recv: w.recv, sendRaw: (b) => h2cFrames.push(b) })
hostCh.sendJson({ type: 'welcome', ok: true, msg: '你好 hsocial' })
const bigText = '露营装备高赞笔记分析报告：'.repeat(160) // > 1 KiB → triggers raw deflate
hostCh.sendJson({ type: 'response', id: 1, result: { text: bigText } })

const link = noise.encodePairingLink({
  version: 1,
  hostStatic: respS.publicKey,
  psk,
  hostId: noise.relayHostId(seed(5)),
  expiresAt: 1_900_000_000_000,
  relays: ['https://relay.example.com', 'http://127.0.0.1:18640'],
  name: '工作室 MacBook Pro',
})

const linkV2LanOnly = noise.encodePairingLink({
  hostStatic: respS.publicKey,
  psk,
  hostId: noise.relayHostId(seed(5)),
  expiresAt: 1_900_000_000_000,
  relays: [],
  addresses: ['192.168.1.25:18642', '100.64.0.9:18642'],
  name: '工作室 MacBook Pro',
})

const linkV2Both = noise.encodePairingLink({
  hostStatic: respS.publicKey,
  psk,
  hostId: noise.relayHostId(seed(5)),
  expiresAt: 1_900_000_000_000,
  relays: ['https://my-relay.example.com'],
  addresses: ['192.168.1.25:18642'],
  name: '工作室 MacBook Pro',
})

console.log(JSON.stringify({
  iniStaticSeed: seed(1).toString('hex'),
  iniEphSeed: seed(2).toString('hex'),
  respStaticPub: respS.publicKey.toString('hex'),
  psk: psk.toString('hex'),
  msg1: msg1.toString('hex'),
  msg2: w.message.toString('hex'),
  handshakeHash: ini.handshakeHash.toString('hex'),
  pairCode: noise.pairingCode(ini.handshakeHash),
  deviceId: noise.deviceIdFor(iniS.publicKey),
  hostId: noise.relayHostId(seed(5)),
  h2cSmallFrame: h2cFrames[0].toString('hex'),
  h2cDeflateFrame: h2cFrames[1].toString('hex'),
  bigText,
  link,
  linkV2LanOnly,
  linkV2Both,
}, null, 2))
