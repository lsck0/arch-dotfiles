import type { EngineInterface, Register, ThemeSetArgs } from 'claude-code'

import { makeColors } from './make-colors.js'

// written by programming/claude's theme verb, repainted when the engine's watch reports it changed; a missing palette
// leaves the app's own look
const PALETTE = 'palette.json'
// core/wallust palette.nu's
const LIGHT_LUMINANCE = 0.4
const MIX_STEPS = 50
const PRIMARY_RATIO = 7
const SECONDARY_RATIO = 5.5
const MUTED_RATIO = 4.5
// how makeColors opens the problem that makes Desktop refuse the whole look
const UNPAINTED = "Desktop won't paint"

type Rgb = [number, number, number]

const channel = (hex: string, i: number): number => parseInt(hex.slice(1 + 2 * i, 3 + 2 * i), 16)
const rgb = (hex: string): Rgb => [channel(hex, 0), channel(hex, 1), channel(hex, 2)]
const hex = (c: Rgb): string => '#' + c.map(v => Math.round(v).toString(16).padStart(2, '0')).join('')
const mix = (a: string, b: string, t: number): string => {
  const [xr, xg, xb] = rgb(a)
  const [yr, yg, yb] = rgb(b)
  return hex([xr + (yr - xr) * t, xg + (yg - xg) * t, xb + (yb - xb) * t])
}
const linear = (v: number): number => {
  const s = v / 255
  return s <= 0.04045 ? s / 12.92 : ((s + 0.055) / 1.055) ** 2.4
}
const luminance = (c: string): number => {
  const [r, g, b] = rgb(c)
  return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
}

const contrast = (a: string, b: string): number => {
  const [x, y] = [luminance(a), luminance(b)]
  return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05)
}

// walked toward black or white until it reaches ratio on every surface, else Desktop refuses the whole look
const readable = (color: string, surfaces: string[], ratio: number, light: boolean): string => {
  const end = light ? '#000000' : '#ffffff'
  for (let step = 0; step <= MIX_STEPS; step++) {
    const c = mix(color, end, step / MIX_STEPS)
    if (surfaces.every(s => contrast(c, s) >= ratio)) return c
  }
  return end
}

// One mode only: the palette is either light or dark.
type Palette = {
  special: { background: string; foreground: string }
  colors: Record<'color1' | 'color2' | 'color3' | 'color4' | 'color5', string>
}

export function look(palette: Palette): {
  args: ThemeSetArgs
  problems: string[]
} {
  const bg = palette.special.background.toLowerCase()
  const fg = palette.special.foreground.toLowerCase()
  const c = palette.colors
  const light = luminance(bg) >= LIGHT_LUMINANCE
  const surfaces: [string, string, string, string] = light
    ? [mix(bg, fg, 0.06), mix(bg, fg, 0.03), bg, bg]
    : [bg, mix(bg, fg, 0.03), mix(bg, fg, 0.05), mix(bg, fg, 0.07)]
  const primary = readable(fg, surfaces, PRIMARY_RATIO, light)
  const mode = {
    gray: {
      anchors: {
        'surface-0': surfaces[0],
        'surface-1': surfaces[1],
        'surface-2': surfaces[2],
        'surface-3': surfaces[3],
        'text-primary': primary,
        'text-secondary': readable(mix(primary, bg, 0.2), surfaces, SECONDARY_RATIO, light),
        'text-muted': readable(mix(primary, bg, 0.35), surfaces, MUTED_RATIO, light),
      },
    },
    git: { added: c.color2, removed: c.color1, modified: c.color3 },
  }
  // a bright amber overfills comment highlights: its fill steps toward the surface until Desktop paints the look
  const shades = light ? [undefined, 300, 200, 100] : [undefined, 700, 800, 900]
  let made = { theme: undefined as unknown as ThemeSetArgs['colors'], problems: [] as string[] }
  for (const fillShade of shades) {
    made = makeColors({
      label: 'Wallust',
      only: light ? 'light' : 'dark',
      roles: { accent: c.color4, danger: c.color1, success: c.color2, warning: { seed: c.color3, fillShade }, pro: c.color5 },
      ...(light ? { light: mode } : { dark: mode }),
    })
    if (!made.problems.some(line => line.startsWith(UNPAINTED))) break
  }
  return { args: { colors: made.theme }, problems: made.problems }
}

function palettePath($: EngineInterface): string {
  return `${$.plugin.root}/${PALETTE}`
}

// a palette Desktop refuses to paint is logged once per version and the look in place stays
async function paint($: EngineInterface): Promise<void> {
  try {
    const { args, problems } = look(JSON.parse(await $.fs.read(palettePath($))) as Palette)
    const unpainted = problems.find(line => line.startsWith(UNPAINTED))
    if (unpainted !== undefined) $.ui.log(`wallust-look: ${unpainted}`)
    else await $.theme.set(args)
  } catch (error) {
    $.ui.log(`wallust-look: ${PALETTE}: ${String(error)}`)
  }
}

export const register: Register = on => {
  on('session.start', async ($, e, next) => {
    const present = await $.fs.stat(palettePath($)).then(() => true, () => false) // none yet: the app's own look
    if (present) await paint($)
    return next(e)
  })
  // the engine watches the palette for the session and reports each rewrite of the theme verb
  on('classic.SessionStart', async ($, e, next) => {
    const result = await next(e)
    return { ...result, watchPaths: [...(result.watchPaths ?? []), palettePath($)] }
  })
  on('classic.FileChanged', async ($, e, next) => {
    if (e.file_path === palettePath($) && e.event !== 'unlink') await paint($)
    return next(e)
  })
}
