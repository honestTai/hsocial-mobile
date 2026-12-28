#!/usr/bin/env node
/**
 * 发布 iOS 最新版本清单到官网静态存储（https://hsocial.app/ios/latest.json）。
 * 依赖 ~/.hsocial/portal-admin.json 中的管理员凭证，不会打印或写入任何明文密钥。
 *
 * 用法：
 *   node tools/publish-ios-version.mjs --version 0.2.0 --build 17 --notes="- 修复投屏点击无响应\n- 新增应用内新版本提示"
 *   node tools/publish-ios-version.mjs --version 0.2.0 --build 17 --notes-file release-notes.txt
 */
import { constants } from 'node:fs'
import { lstat, open, readFile } from 'node:fs/promises'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { parseArgs } from 'node:util'

const CONSOLE_ORIGIN = 'https://console.hsocial.app'
const DEFAULT_TESTFLIGHT_WEB = 'https://testflight.apple.com/join/FnP6fz5z'
const DEFAULT_TESTFLIGHT_APP = 'itms-beta://beta.itunes.apple.com/v1/app/6849531583'

function fail(msg) {
  console.error(msg)
  process.exit(1)
}

async function readPortalAdmin() {
  const dir = join(homedir(), '.hsocial')
  const file = join(dir, 'portal-admin.json')
  const dirStat = await lstat(dir)
  if (!dirStat.isDirectory()) fail('~/.hsocial 不能是软链接')
  const st = await lstat(file)
  if (!st.isFile()) fail('~/.hsocial/portal-admin.json 不存在或不是普通文件')
  if (process.platform !== 'win32' && (st.mode & 0o7777) !== 0o600) {
    fail('~/.hsocial/portal-admin.json 权限必须为 0600')
  }
  const fh = await open(file, constants.O_RDONLY | (constants.O_NOFOLLOW ?? 0))
  try {
    return JSON.parse(await fh.readFile('utf8'))
  } finally {
    await fh.close()
  }
}

const { values } = parseArgs({
  options: {
    version: { type: 'string' },
    build: { type: 'string' },
    'min-build': { type: 'string' },
    notes: { type: 'string', default: '' },
    'notes-file': { type: 'string' },
    channel: { type: 'string', default: 'testflight' },
    'download-url': { type: 'string', default: DEFAULT_TESTFLIGHT_WEB },
    'testflight-url': { type: 'string', default: DEFAULT_TESTFLIGHT_APP },
    'force-update': { type: 'boolean', default: false },
    'dry-run': { type: 'boolean', default: false },
  },
})

const version = (values.version || '').trim()
const build = Number(values.build)
const minBuild = values['min-build'] != null ? Number(values['min-build']) : undefined
if (!/^\d+\.\d+\.\d+$/.test(version)) fail('请传入合法的 --version（如 0.2.0）')
if (!Number.isInteger(build) || build <= 0) fail('请传入正整数 --build（如 17）')
if (minBuild != null && (!Number.isInteger(minBuild) || minBuild <= 0)) fail('--min-build 必须为正整数')

const rawNotes = values['notes-file']
  ? await readFile(values['notes-file'], 'utf8')
  : String(values.notes || '').replace(/\\n/g, '\n')

const payload = {
  version,
  build,
  ...(minBuild != null ? { minBuild } : {}),
  forceUpdate: Boolean(values['force-update']),
  notes: rawNotes.trim(),
  downloadUrl: values['download-url'],
  testflightUrl: values['testflight-url'],
  channel: values.channel === 'appstore' ? 'appstore' : 'testflight',
  publishedAt: new Date().toISOString(),
}

const body = JSON.stringify(payload, null, 2) + '\n'
if (values['dry-run']) {
  process.stdout.write(body)
  process.exit(0)
}

const cfg = await readPortalAdmin()
const key = String(cfg.adminKey ?? cfg.adminApiKey ?? cfg.apiKey ?? cfg.token ?? '').trim()
if (!key) fail('~/.hsocial/portal-admin.json 缺少管理员凭证')

const headers = {
  'content-type': 'application/json; charset=utf-8',
  authorization: `Bearer ${key}`,
}
const cfId = cfg.cfAccessClientId ?? process.env.CF_ACCESS_CLIENT_ID
const cfSecret = cfg.cfAccessClientSecret ?? process.env.CF_ACCESS_CLIENT_SECRET
if (typeof cfId === 'string' && cfId.trim() && typeof cfSecret === 'string' && cfSecret.trim()) {
  headers['CF-Access-Client-Id'] = cfId.trim()
  headers['CF-Access-Client-Secret'] = cfSecret.trim()
}

const res = await fetch(`${CONSOLE_ORIGIN}/api/admin/portal/static-asset?path=ios/latest.json`, {
  method: 'PUT',
  headers,
  body,
  redirect: 'error',
  signal: AbortSignal.timeout(20_000),
})
if (!res.ok) fail(`上传失败 (HTTP ${res.status})`)
console.log(`已发布 iOS 版本清单：v${version} (${build}) -> https://hsocial.app/ios/latest.json`)
