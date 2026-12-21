local S = dofile('src/state.lua')
local Browser = dofile('src/browser.lua')
local Settings = dofile('src/settings.lua')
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

local function rows()
  local out = {}
  for _, engine in ipairs(Settings.custom_engines(S.settings)) do
    out[#out + 1] = { id = engine.id, label = engine.label }
  end
  for _, engine in ipairs(S.settings_engines or {}) do
    out[#out + 1] = { id = engine.id, label = engine.label }
  end
  out[#out + 1] = { label = '+ ' .. T('settings.add_engine'), action = Browser.add_custom_engine }
  if #Settings.custom_engines(S.settings) > 0 then
    out[#out + 1] = { label = T('settings.engine_clear'), action = Browser.clear_custom_engines }
  end
  return out
end

Engines.draw = function(g, fonts, top, margin)
  local small, medium = fonts.small, fonts.medium
  local large = fonts.large or medium
  local tw = S.w - 2 * margin
  local edge = S.rtl and (S.w - margin) or margin
  local footer_h = 64
  local footer_y = S.h - footer_h
  local list_top = top + 64
  local view_h = math.max(0, footer_y - list_top)
  draw_text(g, large, edge, top + 20, T('settings.search_engine'), S.rtl, tw)
  local selected = S.settings and S.settings.engine or 'ddg'
  local list = rows()
  local row_h = 48
  local content_h = #list * row_h + 8
  local max_scroll = math.max(0, content_h - view_h)
  S.engines_scroll_max = max_scroll
  local scroll = math.max(0, math.min(S.engines_scroll or 0, max_scroll))
  S.engines_scroll = scroll
  S.hits[#S.hits + 1] = {
    x = 0,
    y = list_top,
    w = S.w,
    h = view_h,
    scroll = function(delta)
      Browser.scroll_engines(delta)
    end,
  }
  local y = list_top + 4 - scroll
  for _, row in ipairs(list) do
    local visible = y + 42 > list_top and y < footer_y
    if visible then
      local active = row.id ~= nil and row.id == selected
      g:rect(margin, y, tw, 42, { radius = 10, line_width = active and Widgets.PRIMARY or Widgets.LINE })
      local label = (active and '• ' or (row.id and '  ' or '')) .. row.label
      local tx = S.rtl and edge or (margin + 14)
      draw_text(
        g,
        medium,
        tx,
        y + math.floor((42 - (medium.line_height or 24)) / 2) + 1,
        label,
        S.rtl,
        tw - 28
      )
      local hit_top = math.max(y, list_top)
      local hit_bottom = math.min(y + 46, footer_y)
      if row.action and hit_bottom > hit_top then
        S.hits[#S.hits + 1] = {
          x = 0,
          y = hit_top,
          w = S.w,
          h = hit_bottom - hit_top,
          action = row.action,
        }
      elseif row.id then
        local id = row.id
        S.hits[#S.hits + 1] = {
          x = 0,
          y = hit_top,
          w = S.w,
          h = hit_bottom - hit_top,
          action = function()
            Browser.set_engine(id)
          end,
        }
      end
    end
    y = y + row_h
  end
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
