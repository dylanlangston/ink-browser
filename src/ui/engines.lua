local S = dofile('src/state.lua')
local Browser = dofile('src/browser.lua')
local Text = dofile('src/ui/text.lua')
local Widgets = dofile('src/ui/widgets.lua')

local Engines = {}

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

Engines.draw = function(g, fonts, top, margin)
  local small, medium = fonts.small, fonts.medium
  local large = fonts.large or medium
  local tw = S.w - 2 * margin
  local edge = S.rtl and (S.w - margin) or margin
  draw_text(g, large, edge, top + 20, T('settings.search_engine'), S.rtl, tw)
  local selected = S.settings and S.settings.engine or 'ddg'
  local y = top + 68
  for _, engine in ipairs(S.settings_engines or {}) do
    local active = engine.id == selected
    g:rect(margin, y, tw, 42, { radius = 10, line_width = active and Widgets.PRIMARY or Widgets.LINE })
    local label = (active and '• ' or '  ') .. engine.label
    local tx = S.rtl and edge or (margin + 14)
    draw_text(g, medium, tx, y + math.floor((42 - (medium.line_height or 24)) / 2) + 1, label, S.rtl, tw - 28)
    local id = engine.id
    S.hits[#S.hits + 1] = {
      x = 0,
      y = y,
      w = S.w,
      h = 46,
      action = function()
        Browser.set_engine(id)
      end,
    }
    y = y + 48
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
      Browser.close_engines()
    end,
  }
end

return Engines
