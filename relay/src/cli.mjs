#!/usr/bin/env node
import { randomBytes } from 'node:crypto'
import { createRelay } from './relay.mjs'

const port = Number(process.env.PORT || process.env.RELAY_PORT || 18640)
const host = process.env.RELAY_HOST || '0.0.0.0'
const trustProxy = process.env.RELAY_TRUST_PROXY === '1'
const rawOrigin = process.env.RELAY_ORIGIN ? process.env.RELAY_ORIGIN.trim() : null
let origin = null
if (rawOrigin) {
  try {
    const parsedOrigin = new URL(rawOrigin)
    if (parsedOrigin.protocol !== 'http:' && parsedOrigin.protocol !== 'https:') throw new Error('invalid')
    origin = parsedOrigin.origin
  } catch {
    console.error('[hsocial-relay] RELAY_ORIGIN 格式无效（应为 http(s)://域名[:端口]，切勿包含路径或密钥片段）')
    process.exit(1)
  }
}
const quiet = process.env.RELAY_QUIET === '1'
const primaryAllowedEnv = process.env.RELAY_ALLOWED_HOSTS
const fallbackAllowedEnv = process.env.HSOCIAL_RELAY_ALLOWED_HOSTS
const allowedHostsEnv = primaryAllowedEnv !== undefined && primaryAllowedEnv !== '' ? primaryAllowedEnv : fallbackAllowedEnv
const allowedHosts = allowedHostsEnv !== undefined && allowedHostsEnv !== '' ? allowedHostsEnv : undefined
const hasAccessKeyEnv = Object.hasOwn(process.env, 'RELAY_ACCESS_KEY')
let accessKey = hasAccessKeyEnv ? process.env.RELAY_ACCESS_KEY : null

if (process.argv.includes('keygen')) {
  console.log(`hrk_${randomBytes(32).toString('base64url')}`)
  process.exit(0)
}
if (hasAccessKeyEnv && (typeof accessKey !== 'string' || !/^hrk_[A-Za-z0-9_-]{43}$/.test(accessKey.trim()))) {
  console.error('[hsocial-relay] RELAY_ACCESS_KEY 格式应为 hrk_ + 43 位 base64url（未启用访问密钥请取消设置该环境变量，可用 `hsocial-relay keygen` 生成）')
  process.exit(1)
}
if (accessKey !== null) accessKey = accessKey.trim()

const relay = createRelay({
  accessKey,
  allowedHosts,
  origin,
  trustProxy,
  log: quiet ? () => {} : (...args) => console.log(new Date().toISOString(), ...args),
})

const address = await relay.listen(port, host)
const relayStats = relay.stats()
accessKey = null
const authPolicy = relayStats.accessKeyRequired ? `accessKey(${relayStats.accessKeyMask})` : 'open (no auth)'
console.log(
  `[hsocial-relay] listening on ${address.address}:${address.port} auth=${authPolicy} accessKeyRequired=${relayStats.accessKeyRequired} allowedHosts=${relayStats.allowedHostsCount} trustProxy=${trustProxy}`,
)
if (relayStats.accessKeyRequired && origin) console.log(`[hsocial-relay] origin=${origin}（在电脑端「手机端 → 中继」粘贴 ${origin}#key=<RELAY_ACCESS_KEY>）`)

let stopping = false
const shutdown = async () => {
  if (stopping) return
  stopping = true
  await relay.drain()
  await relay.close()
  process.exit(0)
}
process.on('SIGINT', shutdown)
process.on('SIGTERM', shutdown)
