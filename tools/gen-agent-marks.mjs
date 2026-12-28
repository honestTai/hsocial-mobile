#!/usr/bin/env node
// 从桌面端 AgentMark.tsx 生成手机端的智能体标志，两端始终是同一套图形。
// 桌面端标志或品牌色有变化时重新运行：node tools/gen-agent-marks.mjs
// iOS 自带的 SVG 渲染会画错部分弧线和渐变，所以用 Chrome 渲染成 PNG。可用 CHROME_PATH 指定浏览器。
import { execFileSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const here = fileURLToPath(new URL('.', import.meta.url))
const desktopDir = resolve(process.env.HSOCIAL_DESKTOP_DIR || join(here, '../../hsocial/desktop'))
const assets = join(here, '../ios/HsocialMobile/Assets.xcassets/Agents')
const require = createRequire(join(desktopDir, 'package.json'))

const work = mkdtempSync(join(desktopDir, 'node_modules/.agent-marks-'))
let AgentMark
try {
  const out = join(work, 'mark.mjs')
  await require('esbuild').build({
    entryPoints: [join(desktopDir, 'src/components/AgentMark.tsx')], outfile: out,
    bundle: true, format: 'esm', platform: 'node', jsx: 'automatic', external: ['react', 'react/jsx-runtime'],
  })
  ;({ AgentMark } = await import(pathToFileURL(out)))
} finally {
  rmSync(work, { recursive: true, force: true })
}
const { createElement } = require('react')
const { renderToStaticMarkup } = require('react-dom/server')

// 深色变量写在后面，只覆盖有变化的颜色。
const colors = { light: {}, dark: {} }
for (const [, name, value] of readFileSync(join(desktopDir, 'src/index.css'), 'utf8').matchAll(/(--brand-[\w-]+):\s*(#[0-9a-f]{6})/gi)) {
  colors[name in colors.light ? 'dark' : 'light'][name] = value
}
colors.dark = { ...colors.light, ...colors.dark }

function svg(agentId, mode) {
  let mark = renderToStaticMarkup(createElement(AgentMark, { agentId, size: 48 }))
  mark = mark.replace(/var\((--[\w-]+)\)/g, (_, name) => {
    if (!colors[mode][name]) throw new Error(`缺少颜色 ${name}`)
    return colors[mode][name]
  })
  // SVG 渲染器只认属性里的普通 id，且没有 currentColor 的上下文。
  return mark.replaceAll('currentColor', mode === 'dark' ? '#e9e9ea' : '#1f1f1f')
    .replace(/ (?:class|aria-hidden)="[^"]*"/g, '')
    .replace(/(id="|url\(#)([^")]+)/g, (_, head, id) => head + id.replace(/[^\w-]/g, ''))
    .replace('<svg ', '<svg xmlns="http://www.w3.org/2000/svg" ')
}

const chrome = process.env.CHROME_PATH || '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'
const shots = mkdtempSync(join(tmpdir(), 'agent-marks-'))
function png(markup, file) {
  const page = join(shots, 'mark.html')
  writeFileSync(page, `<!doctype html><style>*{margin:0}svg{display:block}</style>${markup}`)
  // Chrome 偶尔不退出，每次用新的配置目录并重试。
  for (let attempt = 1; ; attempt++) {
    const profile = mkdtempSync(join(shots, 'profile-'))
    try {
      execFileSync(chrome, ['--headless', '--disable-gpu', '--no-first-run', '--hide-scrollbars', '--force-device-scale-factor=3', '--window-size=48,48',
        '--default-background-color=00000000', `--user-data-dir=${profile}`, `--screenshot=${file}`, pathToFileURL(page).href],
      { stdio: 'ignore', timeout: 20_000, killSignal: 'SIGKILL' })
      return
    } catch (error) {
      if (attempt === 3) throw error
    }
  }
}

const info = { author: 'xcode', version: 1 }
const json = (value) => `${JSON.stringify(value, null, 2)}\n`
rmSync(assets, { recursive: true, force: true })
mkdirSync(assets, { recursive: true })
writeFileSync(join(assets, 'Contents.json'), json({ info }))
const ids = ['codex', 'claude-code', 'antigravity', 'kimi', 'gemini', 'opencode', 'qwen']
for (const id of ids) {
  const dir = join(assets, `agent-${id}.imageset`)
  mkdirSync(dir)
  for (const mode of ['light', 'dark']) png(svg(id, mode), join(dir, `${mode}.png`))
  writeFileSync(join(dir, 'Contents.json'), json({
    images: [
      { filename: 'light.png', idiom: 'universal' },
      { appearances: [{ appearance: 'luminosity', value: 'dark' }], filename: 'dark.png', idiom: 'universal' },
    ],
    info,
  }))
}
// 平台图形取自桌面端市场页，底色由手机端绘制。
const market = readFileSync(join(desktopDir, 'src/views/MarketplaceView.tsx'), 'utf8')
const platforms = [...market.matchAll(/platformId === '(\w+)'\) \{[\s\S]*?(<svg[\s\S]*?<\/svg>)/g)]
if (platforms.length < 3) throw new Error('没有找到平台图形')
for (const [, id, markup] of platforms) {
  const dir = join(assets, `platform-${id}.imageset`)
  mkdirSync(dir)
  png(markup.replace(/ (?:width|height)="\d+"/g, '').replace('<svg ', '<svg width="48" height="48" ').replaceAll('currentColor', '#ffffff'), join(dir, 'mark.png'))
  writeFileSync(join(dir, 'Contents.json'), json({ images: [{ filename: 'mark.png', idiom: 'universal' }], info }))
}
rmSync(shots, { recursive: true, force: true })
console.log(`已生成 ${ids.length} 个智能体标志和 ${platforms.length} 个平台标志`)
