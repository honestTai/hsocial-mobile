import http from 'node:http'
import { createHash, createPublicKey, randomBytes, timingSafeEqual, verify } from 'node:crypto'
import { WebSocketServer } from 'ws'

export const RELAY_VERSION = '0.2.0'

export const DEFAULT_LIMITS = Object.freeze({
  maxMessageBytes: 64 * 1024,
  deviceSlotsPerHost: 32,
  maxConnectionsPerIp: 64,
  newConnectionsPerIpPerMinute: 120,
  signInTimeoutMs: 10_000,
  connectTimeoutMs: 10_000,
  acceptTimeoutMs: 10_000,
  firstReplyTimeoutMs: 10_000,
  heartbeatMs: 25_000,
  maxBufferedBytes: 4 * 1024 * 1024,
  maxHosts: 2048,
  maxPairCodes: 2048,
  pairCodeTtlMs: 5 * 60_000,
  pairCodeRedeemsPerIpPerMinute: 10,
  drainGraceMs: 5_000,
})

export const CLOSE = Object.freeze({
  NORMAL: 1000,
  GOING_AWAY: 1001,
  TOO_BIG: 1009,
  MALFORMED: 4400,
  UNAUTHORIZED: 4401,
  FORBIDDEN: 4403,
  OFFLINE: 4404,
  TIMEOUT: 4408,
  REPLACED: 4409,
  TOO_MANY: 4429,
})
const REASON = {
  [CLOSE.TOO_BIG]: 'too_big',
  [CLOSE.MALFORMED]: 'malformed',
  [CLOSE.UNAUTHORIZED]: 'unauthorized',
  [CLOSE.FORBIDDEN]: 'forbidden',
  [CLOSE.OFFLINE]: 'offline',
  [CLOSE.TIMEOUT]: 'timeout',
  [CLOSE.REPLACED]: 'replaced',
  [CLOSE.TOO_MANY]: 'too_many',
}

const B32 = 'abcdefghijklmnopqrstuvwxyz234567'
const HOST_ID_RE = /^[a-z2-7]{26}$/
const SHORT_CODE_RE = /^[23456789ABCDEFGHJKMNPQRSTUVWXYZ]{8}$/

export function base32(buf) {
  let bits = 0
  let value = 0
  let out = ''
  for (const byte of buf) {
    value = (value << 8) | byte
    bits += 8
    while (bits >= 5) {
      out += B32[(value >>> (bits - 5)) & 31]
      bits -= 5
    }
  }
  if (bits > 0) out += B32[(value << (5 - bits)) & 31]
  return out
}

export function hostIdFromPublicKey(raw) {
  return base32(createHash('sha256').update(raw).digest().subarray(0, 16))
}

/** 主机登录签名文本：绑定中继 origin、主机 id 与一次性 nonce，防止重放到别的中继。 */
export function signInText(origin, id, nonce) {
  return `hsocial-relay/1\n${origin}\n${id}\n${nonce}`
}

class TokenBucket {
  constructor(perSecond, burst) {
    this.rate = perSecond
    this.burst = burst
    this.tokens = burst
    this.at = Date.now()
  }

  take(n = 1) {
    const now = Date.now()
    this.tokens = Math.min(this.burst, this.tokens + ((now - this.at) / 1000) * this.rate)
    this.at = now
    if (this.tokens < n) return false
    this.tokens -= n
    return true
  }
}

function sendJson(ws, obj) {
  if (ws.readyState === ws.OPEN) ws.send(JSON.stringify(obj))
}

function closeWith(ws, code) {
  if (ws.readyState === ws.OPEN || ws.readyState === ws.CONNECTING) ws.close(code, REASON[code] || '')
}

function safeEqual(a, b) {
  const x = Buffer.from(String(a))
  const y = Buffer.from(String(b))
  return x.length === y.length && timingSafeEqual(x, y)
}

/**
 * hsocial 中继（协议 1）。只在桌面端与手机之间转发 Noise 密文，自己什么也解不开：
 * - 主机控制 socket   /v1/hosts/<id>             challenge → sign-in → ready → incoming{token}
 * - 设备 socket       /v1/hosts/<id>/connect     connect → joined → 二进制直通
 * - 主机接入 socket   /v1/hosts/<id>/accept/<t>  每台设备一条
 */
const RELAY_ACCESS_KEY_RE = /^hrk_[A-Za-z0-9_-]{43}$/

function parseAccessKeyOption(raw, { required = false } = {}) {
  if (raw === undefined || raw === null) {
    if (required) throw new Error('Invalid relay accessKey: expected hrk_<43 base64url> string (call disableAccessKey() to disable)')
    return null
  }
  if (typeof raw !== 'string') {
    throw new Error('Invalid relay accessKey: expected hrk_<43 base64url> string')
  }
  const trimmed = raw.trim()
  if (!trimmed) {
    // P2-02 -> P1: Never silently treat explicit empty/whitespace accessKey as disabled auth.
    throw new Error('Invalid relay accessKey: blank/whitespace value is not allowed (omit option or call disableAccessKey() to disable)')
  }
  if (!RELAY_ACCESS_KEY_RE.test(trimmed)) {
    throw new Error('Invalid relay accessKey format: expected hrk_ followed by 43 base64url characters')
  }
  return trimmed
}

function parseOriginOption(raw) {
  if (raw === undefined || raw === null || raw === '') return null
  if (typeof raw !== 'string') {
    throw new Error('Invalid relay origin URL (expected http(s)://host[:port])')
  }
  let u
  try {
    u = new URL(raw.trim())
  } catch {
    // P2-04: Never echo raw invalid URL strings (may include #key= credentials) to stderr/logs!
    throw new Error('Invalid relay origin URL (expected http(s)://host[:port])')
  }
  if (u.protocol !== 'http:' && u.protocol !== 'https:') {
    throw new Error('Invalid relay origin URL (expected http(s)://host[:port])')
  }
  return u.origin
}

function parseAllowedHostsOption(raw) {
  if (raw === undefined || raw === null) return null
  let rawList
  if (raw instanceof Set) {
    rawList = [...raw]
  } else if (Array.isArray(raw)) {
    rawList = raw
  } else if (typeof raw === 'string') {
    rawList = raw.split(/[\s,]+/).filter(Boolean)
  } else {
    throw new Error('Invalid relay allowedHosts configuration: expected non-empty array, Set, or string')
  }
  if (rawList.length === 0) {
    throw new Error('Invalid relay allowedHosts configuration: allowlist cannot be empty when configured')
  }
  const set = new Set()
  for (const item of rawList) {
    if (typeof item !== 'string') throw new Error('Invalid relay allowed hostId: expected base32 string')
    const id = item.trim().toLowerCase()
    if (!HOST_ID_RE.test(id)) throw new Error('Invalid relay allowed hostId: expected 26-char lowercase base32 hostId')
    set.add(id)
  }
  return set
}

export function createRelay(options = {}) {
  const limits = { ...DEFAULT_LIMITS, ...(options.limits || {}) }
  let accessKey = parseAccessKeyOption(options.accessKey)
  const publicOrigin = parseOriginOption(options.origin)
  const trustProxy = Boolean(options.trustProxy)
  const allowedHostSet = parseAllowedHostsOption(options.allowedHosts)
  const log = options.log || (() => {})

  /** id -> { id, ws, authGeneration, devices: Set<ws>, tunnels: Set<object>, waiting: Map<token, object> } */
  const hosts = new Map()
  const pendingHostSockets = new Set()
  /** 全局活跃双端数据隧道（独立于控制连接断开或被顶号替换，确保密钥轮换 100% 切断，P1-09） */
  const activeTunnels = new Set()
  const allWaiting = new Set()
  /** 所有活跃的已桥接设备连接（独立于主机替换，保证统计准确） */
  const activeDevices = new Set()
  /** 8 位短码 -> { link, expiresAt, hostId } */
  const pairCodes = new Map()
  const ipConnections = new Map()
  const ipRates = new Map()
  const redeemRates = new Map()
  let authGeneration = 0
  let draining = false

  const currentFeatures = () => [
    'drain',
    'pair-codes',
    ...(accessKey ? ['access-key'] : []),
    ...(allowedHostSet ? ['host-allowlist'] : []),
  ]

  function clientIp(req) {
    if (trustProxy) {
      const cf = req.headers['cf-connecting-ip']
      if (typeof cf === 'string' && cf) return cf.trim()
      const xff = req.headers['x-forwarded-for']
      if (typeof xff === 'string' && xff) return xff.split(',')[0].trim()
    }
    return req.socket.remoteAddress || 'unknown'
  }

  function originOf(req) {
    if (publicOrigin) return publicOrigin
    const secure = (trustProxy && req.headers['x-forwarded-proto'] === 'https') || Boolean(req.socket.encrypted)
    const host = String(req.headers.host || '').toLowerCase()
    return `${secure ? 'https' : 'http'}://${host.replace(secure ? /:443$/ : /:80$/, '')}`
  }

  function rate(map, key, perMinute) {
    let b = map.get(key)
    if (!b) map.set(key, (b = new TokenBucket(perMinute / 60, perMinute)))
    return b.take()
  }

  // ---------------------------------------------------------------- HTTP

  async function readBody(req, max = 4096) {
    const chunks = []
    let n = 0
    for await (const c of req) {
      n += c.length
      if (n > max) throw new Error('too large')
      chunks.push(c)
    }
    return Buffer.concat(chunks).toString('utf8')
  }

  const server = http.createServer(async (req, res) => {
    const path = (req.url || '/').split('?')[0]
    const json = (status, body, extra = {}) => {
      res.writeHead(status, {
        'content-type': 'application/json; charset=utf-8',
        'cache-control': 'no-store',
        'x-content-type-options': 'nosniff',
        ...extra,
      })
      res.end(JSON.stringify(body))
    }
    if (req.method === 'GET' && path === '/v1') {
      return json(200, { relay: 'hsocial', protocol: 1, features: currentFeatures(), version: RELAY_VERSION }, { 'access-control-allow-origin': '*' })
    }
    if (req.method === 'GET' && path === '/v1/ping') {
      res.writeHead(204, { 'cache-control': 'no-store' })
      return res.end()
    }
    if (req.method === 'GET' && path === '/healthz') {
      return json(draining ? 503 : 200, { ok: !draining, hosts: hosts.size, devices: activeDevices.size })
    }
    if (req.method === 'POST' && path === '/v1/pair-codes/redeem') {
      if (!rate(redeemRates, clientIp(req), limits.pairCodeRedeemsPerIpPerMinute)) {
        return json(429, { error: 'too_many' }, { 'retry-after': '60' })
      }
      let code
      try {
        code = String(JSON.parse(await readBody(req)).code || '')
          .toUpperCase()
          .replace(/[\s\-\u2010-\u2015]/g, '')
      } catch {
        return json(400, { error: 'invalid' })
      }
      if (!SHORT_CODE_RE.test(code)) return json(400, { error: 'invalid' })
      const entry = pairCodes.get(code)
      pairCodes.delete(code) // 只能兑换一次
      if (!entry || entry.expiresAt < Date.now()) return json(404, { error: 'not_found' })
      return json(200, { link: entry.link })
    }
    if (path.startsWith('/v1/hosts/')) {
      res.writeHead(426, { 'content-type': 'text/plain' })
      return res.end('upgrade required')
    }
    json(404, { error: 'not_found' })
  })

  const wss = new WebSocketServer({ noServer: true, maxPayload: limits.maxMessageBytes, perMessageDeflate: false })

  server.on('upgrade', (req, socket, head) => {
    const reject = (status, reason, retry) => {
      try {
        socket.write(`HTTP/1.1 ${status} ${reason}\r\n${retry ? `Retry-After: ${retry}\r\n` : ''}Connection: close\r\nContent-Length: 0\r\n\r\n`)
      } catch {}
      socket.destroy()
    }
    if (draining) return reject(503, 'Service Unavailable', 30)
    const path = (req.url || '/').split('?')[0]
    const m = /^\/v1\/hosts\/([a-z2-7]{26})(?:\/(connect)|\/accept\/([A-Za-z0-9_-]{43}))?$/.exec(path)
    if (!m) return reject(404, 'Not Found')
    const ip = clientIp(req)
    if ((ipConnections.get(ip) || 0) >= limits.maxConnectionsPerIp) return reject(429, 'Too Many Requests', 60)
    if (!rate(ipRates, ip, limits.newConnectionsPerIpPerMinute)) return reject(429, 'Too Many Requests', 60)
    const origin = originOf(req)
    wss.handleUpgrade(req, socket, head, (ws) => {
      ipConnections.set(ip, (ipConnections.get(ip) || 0) + 1)
      ws.on('close', () => {
        const left = (ipConnections.get(ip) || 1) - 1
        if (left <= 0) ipConnections.delete(ip)
        else ipConnections.set(ip, left)
      })
      ws.isAlive = true
      ws.on('pong', () => {
        ws.isAlive = true
      })
      ws.on('error', () => {})
      const [, id, connect, acceptToken] = m
      if (connect) acceptDevice(ws, id)
      else if (acceptToken) acceptAccept(ws, id, acceptToken)
      else acceptHost(ws, id, origin)
    })
  })

  /** 任意 socket 都可以发文本 ping，回 pong。 */
  function handlePing(ws, data, isBinary) {
    if (!isBinary && data.length === 4 && data.toString() === 'ping') {
      if (ws.readyState === ws.OPEN) ws.send('pong')
      return true
    }
    return false
  }

  // ---------------------------------------------------------------- host control socket

  function acceptHost(ws, id, origin) {
    const nonce = randomBytes(32).toString('base64url')
    const challengeGen = authGeneration
    let state = null
    pendingHostSockets.add(ws)
    const timer = setTimeout(() => closeWith(ws, CLOSE.TIMEOUT), limits.signInTimeoutMs)
    sendJson(ws, { type: 'challenge', nonce })

    ws.on('message', (data, isBinary) => {
      if (handlePing(ws, data, isBinary)) return
      if (isBinary) return closeWith(ws, CLOSE.MALFORMED)
      let msg
      try {
        msg = JSON.parse(data.toString('utf8'))
      } catch {
        return closeWith(ws, CLOSE.MALFORMED)
      }
      if (!state) {
        if (msg?.type !== 'sign-in') return closeWith(ws, CLOSE.MALFORMED)
        const pub = typeof msg.publicKey === 'string' ? Buffer.from(msg.publicKey, 'base64url') : null
        const sig = typeof msg.signature === 'string' ? Buffer.from(msg.signature, 'base64url') : null
        if (!pub || pub.length !== 32 || !sig || sig.length !== 64) return closeWith(ws, CLOSE.MALFORMED)
        if (hostIdFromPublicKey(pub) !== id) return closeWith(ws, CLOSE.UNAUTHORIZED)
        let ok = false
        try {
          const key = createPublicKey({ key: { kty: 'OKP', crv: 'Ed25519', x: pub.toString('base64url') }, format: 'jwk' })
          ok = verify(null, Buffer.from(signInText(origin, id, nonce)), key, sig)
        } catch {}
        if (!ok) return closeWith(ws, CLOSE.UNAUTHORIZED)
        if (challengeGen !== authGeneration) return closeWith(ws, CLOSE.UNAUTHORIZED)
        if (accessKey && !safeEqual(msg.token || '', accessKey)) {
          return closeWith(ws, CLOSE.UNAUTHORIZED)
        }
        if (allowedHostSet && !allowedHostSet.has(id)) return closeWith(ws, CLOSE.FORBIDDEN)
        clearTimeout(timer)
        pendingHostSockets.delete(ws)
        const previous = hosts.get(id)
        if (!previous && hosts.size >= limits.maxHosts) return closeWith(ws, CLOSE.TOO_MANY)
        state = { id, ws, authGeneration, devices: new Set(), tunnels: new Set(), waiting: new Map() }
        hosts.set(id, state)
        if (previous) {
          for (const [, w] of previous.waiting) {
            clearTimeout(w.timer)
            allWaiting.delete(w)
            closeWith(w.device, CLOSE.OFFLINE)
          }
          previous.waiting.clear()
          sendJson(previous.ws, { type: 'replaced' })
          closeWith(previous.ws, CLOSE.REPLACED)
        }
        sendJson(ws, { type: 'ready' })
        log('host ready', id)
        return
      }
      // P2-12: Enforce live host ownership and authGeneration on every authenticated control message.
      if (hosts.get(id) !== state || state.authGeneration !== authGeneration) {
        return closeWith(ws, CLOSE.UNAUTHORIZED)
      }
      switch (msg?.type) {
        case 'profile':
        case 'token':
          return
        case 'pair-code': {
          const code = String(msg.code || '').toUpperCase().replace(/[^A-Z0-9]/g, '')
          const pairingId = typeof msg.pairingId === 'string' && msg.pairingId.length <= 128 ? msg.pairingId : undefined
          if (!SHORT_CODE_RE.test(code) || typeof msg.link !== 'string' || !msg.link.startsWith('hsocial://pair#') || msg.link.length > 2048) {
            sendJson(ws, { type: 'pair-code-ack', ok: false, code, ...(pairingId ? { pairingId } : {}), reason: 'invalid' })
            return
          }
          const existingCode = pairCodes.get(code)
          if (existingCode && existingCode.hostId !== id && existingCode.expiresAt > Date.now()) {
            sendJson(ws, { type: 'pair-code-ack', ok: false, code, ...(pairingId ? { pairingId } : {}), reason: 'collision' })
            return
          }
          for (const [c, e] of pairCodes) if (e.hostId === id) pairCodes.delete(c)
          if (pairCodes.size >= limits.maxPairCodes) {
            sendJson(ws, { type: 'pair-code-ack', ok: false, code, ...(pairingId ? { pairingId } : {}), reason: 'capacity' })
            return
          }
          const now = Date.now()
          const maxExp = now + limits.pairCodeTtlMs
          const reqExp = typeof msg.expiresAt === 'number' && Number.isFinite(msg.expiresAt) ? msg.expiresAt : maxExp
          const expiresAt = Math.min(maxExp, Math.max(now + 1000, reqExp))
          pairCodes.set(code, { link: msg.link, hostId: id, expiresAt })
          sendJson(ws, { type: 'pair-code-ack', ok: true, code, ...(pairingId ? { pairingId } : {}), expiresAt })
          return
        }
        case 'pair-code-clear':
          for (const [c, e] of pairCodes) if (e.hostId === id) pairCodes.delete(c)
          return
        default:
          return closeWith(ws, CLOSE.MALFORMED)
      }
    })

    ws.on('close', () => {
      clearTimeout(timer)
      pendingHostSockets.delete(ws)
      if (!state || hosts.get(id) !== state) return
      hosts.delete(id)
      log('host gone', id)
      for (const [, w] of state.waiting) {
        clearTimeout(w.timer)
        allWaiting.delete(w)
        closeWith(w.device, CLOSE.OFFLINE)
      }
      for (const [c, e] of pairCodes) if (e.hostId === id) pairCodes.delete(c)
    })
  }

  // ---------------------------------------------------------------- device socket

  function acceptDevice(ws, id) {
    let connected = false
    const timer = setTimeout(() => closeWith(ws, CLOSE.TIMEOUT), limits.connectTimeoutMs)
    const onMessage = (data, isBinary) => {
      if (handlePing(ws, data, isBinary)) return
      if (connected || isBinary) return closeWith(ws, CLOSE.MALFORMED)
      let msg
      try {
        msg = JSON.parse(data.toString('utf8'))
      } catch {
        return closeWith(ws, CLOSE.MALFORMED)
      }
      if (msg?.type !== 'connect') return closeWith(ws, CLOSE.MALFORMED)
      clearTimeout(timer)
      connected = true
      ws.wantsDrain = Array.isArray(msg.features) && msg.features.includes('drain')
      const host = hosts.get(id)
      if (!host) return closeWith(ws, CLOSE.OFFLINE)
      if (host.devices.size + host.waiting.size >= limits.deviceSlotsPerHost) return closeWith(ws, CLOSE.TOO_MANY)
      const token = randomBytes(32).toString('base64url')
      const w = { device: ws, onMessage, host, token }
      w.timer = setTimeout(() => {
        host.waiting.delete(token)
        allWaiting.delete(w)
        closeWith(ws, CLOSE.OFFLINE)
      }, limits.acceptTimeoutMs)
      allWaiting.add(w)
      host.waiting.set(token, w)
      ws.once('close', () => {
        clearTimeout(timer)
        allWaiting.delete(w)
        if (host.waiting.get(token) === w) {
          clearTimeout(w.timer)
          host.waiting.delete(token)
        }
      })
      sendJson(host.ws, { type: 'incoming', token })
    }
    ws.on('message', onMessage)
  }

  // ---------------------------------------------------------------- accept socket

  function acceptAccept(ws, id, token) {
    const host = hosts.get(id)
    const w = host?.waiting.get(token)
    if (!host || !w) return closeWith(ws, CLOSE.OFFLINE)
    clearTimeout(w.timer)
    host.waiting.delete(token)
    allWaiting.delete(w)
    if (host.authGeneration !== authGeneration) {
      closeWith(w.device, CLOSE.UNAUTHORIZED)
      return closeWith(ws, CLOSE.UNAUTHORIZED)
    }
    const device = w.device
    if (device.readyState !== device.OPEN) return closeWith(ws, CLOSE.NORMAL)
    device.off('message', w.onMessage)
    host.devices.add(device)
    activeDevices.add(device)
    sendJson(device, { type: 'joined' })
    pipe(device, ws, host)
  }

  function terminateTunnel(tunnel, code) {
    if (tunnel.closed) return
    tunnel.closed = true
    clearTimeout(tunnel.hold)
    tunnel.host?.tunnels?.delete(tunnel)
    activeTunnels.delete(tunnel)
    tunnel.host?.devices?.delete(tunnel.device)
    activeDevices.delete(tunnel.device)
    closeWith(tunnel.device, code)
    closeWith(tunnel.accept, code)
  }

  function pipe(device, accept, host) {
    const tunnel = { device, accept, host, authGeneration: host.authGeneration, hostId: host.id, hold: null, closed: false }
    host.tunnels.add(tunnel)
    activeTunnels.add(tunnel)
    let answered = false
    const hold = setTimeout(() => {
      if (answered) return
      terminateTunnel(tunnel, CLOSE.TIMEOUT)
    }, limits.firstReplyTimeoutMs)
    tunnel.hold = hold
    const both = (code) => terminateTunnel(tunnel, code)
    const forward = (to, data) => {
      if (tunnel.authGeneration !== authGeneration) return both(CLOSE.UNAUTHORIZED)
      if (to.readyState !== to.OPEN) return
      if (to.bufferedAmount > limits.maxBufferedBytes) return both(CLOSE.TOO_MANY)
      to.send(data, { binary: true })
    }
    device.on('message', (data, isBinary) => {
      if (handlePing(device, data, isBinary)) return
      if (!isBinary) return both(CLOSE.MALFORMED)
      forward(accept, data)
    })
    accept.on('message', (data, isBinary) => {
      if (handlePing(accept, data, isBinary)) return
      if (!isBinary) return both(CLOSE.MALFORMED)
      answered = true
      forward(device, data)
    })
    const end = (other) => (code) => {
      clearTimeout(hold)
      tunnel.closed = true
      host.tunnels.delete(tunnel)
      activeTunnels.delete(tunnel)
      host.devices.delete(device)
      activeDevices.delete(device)
      closeWith(other, code >= 4000 || code === 1001 || code === 1009 ? code : CLOSE.NORMAL)
    }
    device.once('close', end(accept))
    accept.once('close', end(device))
  }

  // ---------------------------------------------------------------- liveness

  const heartbeat = setInterval(() => {
    for (const ws of wss.clients) {
      if (!ws.isAlive) {
        ws.terminate()
        continue
      }
      ws.isAlive = false
      try {
        ws.ping()
      } catch {}
    }
    for (const [c, e] of pairCodes) if (e.expiresAt < now) pairCodes.delete(c)
    for (const map of [ipRates, redeemRates]) for (const [k, b] of map) if (now - b.at > 5 * 60_000) map.delete(k)
  }, limits.heartbeatMs)
  heartbeat.unref()

  function rotateAuthState(nextKeyOrNull) {
    authGeneration++
    accessKey = nextKeyOrNull
    pairCodes.clear()
    const pending = [...pendingHostSockets]
    pendingHostSockets.clear()
    const waitingSnapshot = [...allWaiting]
    allWaiting.clear()
    const tunnelsSnapshot = [...activeTunnels]
    activeTunnels.clear()
    const activeHosts = [...hosts.values()]
    hosts.clear()
    for (const ws of pending) closeWith(ws, CLOSE.UNAUTHORIZED)
    for (const w of waitingSnapshot) {
      clearTimeout(w.timer)
      w.host?.waiting?.delete(w.token)
      closeWith(w.device, CLOSE.UNAUTHORIZED)
    }
    // P1-09: Close BOTH ends of EVERY established tunnel globally (even if host control disconnected or was replaced!).
    for (const t of tunnelsSnapshot) {
      activeDevices.delete(t.device)
      closeWith(t.device, CLOSE.UNAUTHORIZED)
      closeWith(t.accept, CLOSE.UNAUTHORIZED)
    }
    for (const host of activeHosts) {
      host.waiting.clear()
      host.tunnels.clear()
      for (const dev of [...host.devices]) {
        activeDevices.delete(dev)
        closeWith(dev, CLOSE.UNAUTHORIZED)
      }
      host.devices.clear()
      closeWith(host.ws, CLOSE.UNAUTHORIZED)
    }
  }

  return {
    server,
    setAccessKey(nextKey) {
      // P1-09 / P2-02: Strictly require valid hrk_<43> string (call disableAccessKey() to explicitly disable auth).
      const normalized = parseAccessKeyOption(nextKey, { required: true })
      rotateAuthState(normalized)
    },
    disableAccessKey() {
      rotateAuthState(null)
    },
    stats() {
      return {
        hosts: hosts.size,
        devices: activeDevices.size,
        pairCodes: pairCodes.size,
        accessKeyRequired: Boolean(accessKey),
        accessKeyMask: accessKey ? `hrk_…${accessKey.slice(-4)}` : null,
        allowedHostsCount: allowedHostSet ? allowedHostSet.size : 0,
      }
    },
    listen(port = 18640, host = '0.0.0.0') {
      return new Promise((resolve, reject) => {
        server.once('error', reject)
        server.listen(port, host, () => {
          server.off('error', reject)
          resolve(server.address())
        })
      })
    },
    /** 优雅下线：通知主机与声明了 drain 的设备迁移，宽限期后再关闭。 */
    async drain() {
      draining = true
      for (const h of hosts.values()) {
        sendJson(h.ws, { type: 'drain' })
        for (const d of h.devices) if (d.wantsDrain) sendJson(d, { type: 'drain' })
      }
      await new Promise((r) => setTimeout(r, limits.drainGraceMs))
    },
    async close() {
      clearInterval(heartbeat)
      for (const ws of wss.clients) closeWith(ws, CLOSE.GOING_AWAY)
      await new Promise((resolve) => server.close(() => resolve()))
    },
  }
}
