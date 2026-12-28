// 手机端参考实现（Node）：与 iOS 端同一套流程（支持局域网直连 TCP 与自建中继 WebSocket），用于协议互通测试与本地调试。
import net from 'node:net'
import { loadDesktopModule } from './desktop.mjs'

const noise = await loadDesktopModule('mobile-noise.mjs')

export function createDeviceIdentity(name = 'Test iPhone') {
  return { name, model: 'iPhone18,1', static: noise.generateX25519() }
}

function parseLanTarget(addr) {
  const s = String(addr)
  if (s.startsWith('[')) {
    const i = s.indexOf(']:')
    return { host: s.slice(1, i), port: Number(s.slice(i + 2)) }
  }
  const i = s.lastIndexOf(':')
  return { host: s.slice(0, i), port: Number(s.slice(i + 1)) }
}

/**
 * 通过局域网直连 TCP（2 字节大端长度前缀）连接电脑，无需任何中继服务器。
 */
export function connectPhoneLan({ link, known, device, onConfirming }) {
  const info = link ? noise.decodePairingLink(link) : known
  const target = parseLanTarget(info.addresses[0])
  return new Promise((resolve, reject) => {
    const sock = net.createConnection({ host: target.host, port: target.port })
    sock.setNoDelay(true)
    const phone = new Phone({ close: () => sock.destroy() }, info, device, 'lan')
    const hs = new noise.Handshake({ initiator: true, s: device.static, rs: info.hostStatic, psk: link ? info.psk : null })
    let settled = false
    const fail = (err) => {
      if (settled) return
      settled = true
      reject(err)
    }
    const reader = new noise.LanFrameReader((buf) => {
      if (!phone.channel) {
        try {
          const r = hs.readMessage2(buf)
          phone.channel = new noise.SecureChannel({
            send: r.send,
            recv: r.recv,
            sendRaw: (b) => sock.write(noise.encodeLanFrame(b)),
          })
          phone.code = noise.pairingCode(hs.handshakeHash)
          phone.channel.sendJson({ type: 'hello', v: 1, device: { name: device.name, model: device.model, os: 'iOS 27' } })
        } catch (e) {
          sock.destroy()
          fail(e)
        }
        return
      }
      let msg
      try {
        msg = phone.channel.receive(buf)
      } catch (e) {
        sock.destroy()
        return fail(e)
      }
      if (!msg || msg.kind !== 'json') return
      const m = msg.value
      if (m.type === 'confirming') onConfirming?.(phone.code)
      else if (m.type === 'welcome') {
        phone.welcome = m
        settled = true
        resolve(phone)
      } else if (m.type === 'closing') {
        phone.closing = m.reason
        fail(Object.assign(new Error(`closing: ${m.reason}`), { code: m.reason }))
      } else phone.onMessage(m)
    })

    sock.on('connect', () => {
      sock.write(noise.encodeLanFrame(hs.writeMessage1()))
    })
    sock.on('data', (chunk) => {
      try {
        reader.push(chunk)
      } catch (e) {
        sock.destroy()
        fail(e)
      }
    })
    sock.on('close', () => {
      phone.closed = 1000
      for (const [, p] of phone.pending) p.reject(Object.assign(new Error('closed'), { code: 'offline' }))
      fail(Object.assign(new Error('lan socket closed'), { code: phone.closing || 1000 }))
    })
    sock.on('error', (err) => fail(err))
  })
}

/**
 * 通过中继连接电脑。pairing（来自配对链接）存在时走 IKpsk1 并等待电脑确认。
 * onConfirming(code) 在需要用户核对 6 位码时回调。
 */
export function connectPhone({ link, known, device, onConfirming, features = ['drain'] }) {
  const info = link ? noise.decodePairingLink(link) : known
  const origin = info.relays[0]
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(noise.wsUrl(origin, `/v1/hosts/${info.hostId}/connect`))
    ws.binaryType = 'arraybuffer'
    const phone = new Phone(ws, info, device, 'relay')
    let hs = null
    let settled = false
    const fail = (err) => {
      if (settled) return
      settled = true
      reject(err)
    }
    ws.addEventListener('open', () => ws.send(JSON.stringify({ type: 'connect', features })))
    ws.addEventListener('message', (ev) => {
      if (typeof ev.data === 'string') {
        if (ev.data === 'pong') return
        const m = JSON.parse(ev.data)
        if (m.type === 'joined') {
          hs = new noise.Handshake({ initiator: true, s: device.static, rs: info.hostStatic, psk: link ? info.psk : null })
          ws.send(hs.writeMessage1())
        } else if (m.type === 'drain') {
          phone.drained = true
        }
        return
      }
      const buf = Buffer.from(ev.data)
      if (!phone.channel) {
        try {
          const r = hs.readMessage2(buf)
          phone.channel = new noise.SecureChannel({ send: r.send, recv: r.recv, sendRaw: (b) => ws.send(b) })
          phone.code = noise.pairingCode(hs.handshakeHash)
          phone.channel.sendJson({ type: 'hello', v: 1, device: { name: device.name, model: device.model, os: 'iOS 27' } })
        } catch (e) {
          fail(e)
        }
        return
      }
      let msg
      try {
        msg = phone.channel.receive(buf)
      } catch (e) {
        ws.close()
        return fail(e)
      }
      if (!msg || msg.kind !== 'json') return
      const m = msg.value
      if (m.type === 'confirming') onConfirming?.(phone.code)
      else if (m.type === 'welcome') {
        phone.welcome = m
        settled = true
        resolve(phone)
      } else if (m.type === 'closing') {
        phone.closing = m.reason
        fail(Object.assign(new Error(`closing: ${m.reason}`), { code: m.reason }))
      } else phone.onMessage(m)
    })
    ws.addEventListener('close', (ev) => {
      phone.closed = ev.code
      for (const [, p] of phone.pending) p.reject(Object.assign(new Error('closed'), { code: 'offline' }))
      fail(Object.assign(new Error(`socket closed ${ev.code}`), { code: phone.closing || ev.code }))
    })
    ws.addEventListener('error', () => {})
  })
}

class Phone {
  constructor(ws, info, device, transport = 'relay') {
    this.ws = ws
    this.info = info
    this.device = device
    this.transport = transport
    this.pending = new Map()
    this.events = []
    this.messages = []
    this.nextId = 1
  }

  /** 配对成功后应保存的已知主机记录（优先采用 welcome 同步的最新地址与中继列表）。 */
  get known() {
    return {
      hostId: this.info.hostId,
      hostStatic: this.info.hostStatic,
      relays: Array.isArray(this.welcome?.relays) ? this.welcome.relays : (this.info.relays || []),
      addresses: Array.isArray(this.welcome?.addresses) ? this.welcome.addresses : (this.info.addresses || []),
      name: this.info.name,
    }
  }

  onMessage(m) {
    if (m.type === 'response' || m.type === 'error') {
      const p = this.pending.get(m.id)
      this.pending.delete(m.id)
      if (m.type === 'response') p?.resolve(m.result)
      else p?.reject(Object.assign(new Error(m.error.message), { code: m.error.code }))
    } else if (m.type === 'event') {
      this.events.push(m.event)
    } else {
      this.messages.push(m)
    }
  }

  call(method, params = {}) {
    const id = this.nextId++
    this.channel.sendJson({ type: 'request', id, method, params })
    return new Promise((resolve, reject) => this.pending.set(id, { resolve, reject }))
  }

  send(obj) {
    this.channel.sendJson(obj)
  }

  async waitFor(predicate, timeoutMs = 3000) {
    const deadline = Date.now() + timeoutMs
    for (;;) {
      const hit = [...this.events, ...this.messages].find(predicate)
      if (hit) return hit
      if (this.closed !== undefined) throw new Error(`closed ${this.closed}`)
      if (Date.now() > deadline) throw new Error('timeout')
      await new Promise((r) => setTimeout(r, 20))
    }
  }

  close() {
    try {
      this.ws.close()
    } catch {}
  }
}
