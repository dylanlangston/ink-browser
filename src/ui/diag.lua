local S = dofile('src/state.lua')
local Browser = dofile('src/browser.lua')
local Text = dofile('src/ui/text.lua')
local LOG = dofile('src/log.lua')
local Widgets = dofile('src/ui/widgets.lua')

local Diag = {}

local FONT_OPTS = setmetatable({}, { __mode = 'k' })

local function opts_for(font)
  local opts = FONT_OPTS[font]
  if not opts then
    opts = { font = font }
    FONT_OPTS[font] = opts
  end
  return opts
end

local function T(key, vars)
  return S.t and S.t(key, vars) or key
end

local function draw_text(g, font, x, y, text, right, width)
  local shown = Text.short(font, text, width)
  if right then
    x = x - Text.width(font, shown)
  end
  g:text(x, y, shown, opts_for(font))
  return shown
end

local function perf_text(perf)
  if not perf then
    return T('diag.perf_none')
  end
  return T('diag.perf_value', {
    draw = tostring(perf.draw),
    frames = tostring(perf.frames),
    images = tostring(perf.images),
  })
end

Diag.draw = function(g, fonts, top, margin)
  local small, medium = fonts.small, fonts.medium
  local large = fonts.large or medium
  local tw = S.w - 2 * margin
  local edge = S.rtl and (S.w - margin) or margin
  draw_text(g, large, edge, top + 20, T('diag.title'), S.rtl, tw)
  local y = top + 68
  local stats = Browser.diag_stats()
  local kb = math.floor(((stats.cache_total or 0) + 512) / 1024)
  local rows = {
    { label = T('diag.level'), value = LOG.level():upper(), action = Browser.cycle_log },
    {
      label = T('diag.export'),
      value = T('diag.lines', { count = #LOG.lines() }),
      action = Browser.export_logs,
    },
    { label = T('diag.clear'), value = '', action = Browser.clear_logs },
    { label = T('diag.file'), value = LOG.path() },
    {
      label = T('diag.cache'),
      value = T('diag.cache_value', {
        count = tostring(stats.cache_count or 0),
        kb = tostring(kb),
      }),
      action = Browser.clear_http_cache,
    },
    {
      label = T('diag.images'),
      value = T('diag.images_value', {
        count = tostring(stats.images or 0),
        max = tostring(stats.images_max or 0),
      }),
    },
    { label = T('diag.perf'), value = perf_text(stats.perf) },
  }
  for _, row in ipairs(rows) do
    draw_text(g, small, edge, y + 8, row.label, S.rtl, tw)
    if row.value ~= '' then
      draw_text(g, medium, edge, y + 30, row.value, S.rtl, tw)
    end
    g:line(margin, y + 64, S.w - margin, y + 64)
    if row.action then
      S.hits[#S.hits + 1] = {
        x = 0,
        y = y,
        w = S.w,
        h = 66,
        action = row.action,
      }
    end
    y = y + 66
  end
  if S.diag_notice and S.diag_notice ~= '' then
    local footer_y = S.h - 64
    draw_text(g, small, edge, footer_y - 30, S.diag_notice, S.rtl, tw)
  end
  local footer_h = 64
  local footer_y = S.h - footer_h
  g:rect(0, footer_y, S.w, footer_h, { fill = true, color = 0 })
  g:line(0, footer_y, S.w, footer_y, { line_width = 1 })
  local bw, bh = 160, 44
  local bx = math.floor((S.w - bw) / 2)
  local by = footer_y + math.floor((footer_h - bh) / 2)
  g:rect(bx, by, bw, bh, { radius = 10, line_width = Widgets.LINE })
  local label = T('nav.back')
  local lw = Text.width(medium, label)
  g:text(
    bx + math.floor((bw - lw) / 2),
    by + math.floor((bh - (medium.line_height or 24)) / 2) + 1,
    label,
    opts_for(medium)
  )
  S.hits[#S.hits + 1] = {
    x = bx,
    y = by,
    w = bw,
    h = bh,
    action = function()
      Browser.close_diag()
    end,
  }
end

return Diag
