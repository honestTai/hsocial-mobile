import { existsSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const here = fileURLToPath(new URL('.', import.meta.url))
export const desktopDir = resolve(process.env.HSOCIAL_DESKTOP_DIR || join(here, '../../../../hsocial/desktop'))

/** 载入 hsocial 桌面端 bridge 模块；仓库不在旁边时返回 null（测试跳过）。 */
export async function loadDesktopModule(name) {
  const file = join(desktopDir, 'bridge', name)
  if (!existsSync(file)) return null
  return import(pathToFileURL(file).href)
}
