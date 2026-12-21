local S = dofile('src/state.lua')
local Browser = dofile('src/browser.lua')
local Text = dofile('src/ui/text.lua')
local I18N = dofile('src/i18n.lua')
local THEME = dofile('src/theme.lua')
local Widgets = dofile('src/ui/widgets.lua')

local Panel = {}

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

local function language_label()
  local current = S.settings and S.settings.lang or 'auto'
  for _, entry in ipairs(I18N.languages) do
    if entry[1] == current then
      return entry[2]
    end
  end
  return current
end

local function engine_label()
  local current = S.settings and S.settings.engine or 'ddg'
  for _, engine in ipairs(S.settings_engines or {}) do
    if engine.id == current then
      return engine.label
    end
  end
  return current
end

local function adblock_error_text(err)
  if err == 'network' or err == 'too_many_redirects' then
    return T('settings.adblock_error_network')
  elseif err == 'too_large' then
    return T('settings.adblock_error_too_large')
  elseif err == 'empty' then
    return T('settings.adblock_error_empty')
  elseif err == 'io_error' then
    return T('settings.adblock_error_io')
  elseif err == 'invalid_url' then
    return T('settings.adblock_error_url')
  elseif tostring(err):match('^http_%d+$') then
    return T('settings.adblock_error_network')
  end
  return T('settings.adblock_error_other')
end

local function adblock_status_text()
  local status = S.adblock_status or {}
  local counts = status.counts or {}
  local total = tonumber(counts.total) or 0
  local summary = T('settings.adblock_loaded', {
    hosts = tostring(tonumber(counts.hosts) or 0),
    network = tostring((tonumber(counts.network) or 0) + (tonumber(counts.exceptions) or 0)),
    hidden = tostring(tonumber(counts.cosmetic) or 0),
  })
  if status.state == 'loading' then
    return T('settings.adblock_loading')
  end
  if status.state == 'error' then
    local err = adblock_error_text(status.err)
    if total > 0 then
      return T('settings.adblock_failed_kept', { err = err, counts = summary })
    end
    return T('settings.adblock_failed', { err = err })
  end
  if total > 0 then
    return summary
  end
  return T('settings.adblock_builtin')
end

local function entries_text(entries)
  if type(entries) ~= 'table' or #entries == 0 then
    return T('settings.adblock_none')
  end
  return table.concat(entries, ', ')
end

local function rows()
  local settings = S.settings or {}
  local out = {}
  local function add(row)
    out[#out + 1] = row
  end
  add({ kind = 'title', h = 46 })
  add({ kind = 'home', h = 112 })
  add({ kind = 'toggle', h = 60 })
  add({
    kind = 'field',
    h = 60,
    hit_h = 58,
    label = T('settings.theme'),
    value = THEME.label(settings.theme, T),
    action = Browser.cycle_theme,
  })
  add({
    kind = 'field',
    h = 60,
    hit_h = 58,
    label = T('settings.language'),
    value = language_label(),
    action = Browser.cycle_language,
  })
  local arrow = S.rtl and ' ‹' or ' ›'
  add({
    kind = 'field',
    h = 60,
    hit_h = 58,
    label = T('settings.search_engine'),
    value = engine_label() .. arrow,
    action = Browser.open_engines,
  })
  add({
    kind = 'field',
    h = 60,
    hit_h = 58,
    label = T('settings.diagnostics'),
    value = S.rtl and '‹' or '›',
    action = Browser.open_diag,
  })
  add({ kind = 'label', h = 30, text = T('settings.adblock_section') })
  add({
    kind = 'field',
    h = 60,
    hit_h = 58,
    label = T('settings.adblock_url'),
    value = settings.adblock_url ~= '' and settings.adblock_url or T('settings.adblock_url_none'),
    action = Browser.edit_adblock_url,
  })
  add({
    kind = 'field',
    h = 60,
    hit_h = 58,
    label = T('settings.adblock_status'),
    value = adblock_status_text(),
    action = Browser.update_adblock,
  })
  add({
    kind = 'field',
    h = 60,
    hit_h = 58,
    label = T('settings.adblock_clear'),
    value = T('settings.adblock_clear_hint'),
    action = Browser.clear_adblock,
  })
  add({
    kind = 'field',
    h = 60,
    hit_h = 58,
    label = T('settings.adblock_blacklist'),
    value = entries_text(settings.adblock_blacklist),
    action = Browser.edit_adblock_blacklist,
  })
  add({
    kind = 'field',
    h = 60,
    hit_h = 58,
    label = T('settings.adblock_whitelist'),
    value = entries_text(settings.adblock_whitelist),
    action = Browser.edit_adblock_whitelist,
  })
  return out
end

local function draw_text(g, font, x, y, text, right, width)
  local shown = Text.short(font, text, width)
  if right then
    x = x - Text.width(font, shown)
  end
  g:text(x, y, shown, opts_for(font))
  return shown
end

Panel.draw = function(g, fonts, top, margin)
  local small, medium, large = fonts.small, fonts.medium, fonts.large or fonts.medium
  local tw = S.w - 2 * margin
  local left_edge = S.rtl and (S.w - margin) or margin
  local footer_h = 64
  local footer_y = S.h - footer_h
  local view_top = top
  local view_h = math.max(0, footer_y - view_top)
  local list = rows()
  local content_h = 8 + 8
  for _, row in ipairs(list) do
    content_h = content_h + row.h
  end
  local max_scroll = math.max(0, content_h - view_h)
  S.settings_scroll_max = max_scroll
  local scroll = math.max(0, math.min(S.settings_scroll or 0, max_scroll))
  S.settings_scroll = scroll
  S.hits[#S.hits + 1] = {
    x = 0,
    y = view_top,
    w = S.w,
    h = view_h,
    scroll = function(delta)
      Browser.scroll_settings(delta)
    end,
  }
  local function visible(y, h)
    return y + h > view_top and y < footer_y
  end
  local function add_hit(y, h, action)
    local clipped_top = math.max(y, view_top)
    local clipped_bottom = math.min(y + h, footer_y)
    if clipped_bottom > clipped_top then
      S.hits[#S.hits + 1] = {
        x = 0,
        y = clipped_top,
        w = S.w,
        h = clipped_bottom - clipped_top,
        action = action,
      }
    end
  end
  local y = view_top + 8 - scroll
  for _, row in ipairs(list) do
    if visible(y, row.h) then
      if row.kind == 'title' then
        draw_text(g, large, left_edge, y + 4, T('settings.title'), S.rtl, tw)
      elseif row.kind == 'home' then
        local settings = S.settings or {}
        draw_text(g, small, left_edge, y + 2, T('settings.home'), S.rtl, tw)
        local box_y = y + 26
        g:rect(margin, box_y, tw, 44, { radius = 10, line_width = Widgets.LINE })
        local home = settings.home or 'https://m.wikipedia.com/'
        local hx = S.rtl and left_edge or (margin + 14)
        draw_text(g, small, hx, box_y + 10, home, S.rtl, tw - 28)
        draw_text(g, small, left_edge, y + 78, T('settings.home_hint'), S.rtl, tw)
      elseif row.kind == 'toggle' then
        local settings = S.settings or {}
        local on = not (settings.adblock == false)
        local toggle_y = y + 2
        g:rect(margin, toggle_y, tw, 44, { radius = 10, line_width = Widgets.LINE })
        local label = (on and '• ' or '  ') .. T(on and 'settings.adblock_on' or 'settings.adblock_off')
        local tx = S.rtl and left_edge or (margin + 14)
        draw_text(
          g,
          medium,
          tx,
          toggle_y + math.floor((44 - (medium.line_height or 24)) / 2) + 1,
          label,
          S.rtl,
          tw - 28
        )
      elseif row.kind == 'field' then
        draw_text(g, small, left_edge, y + 2, row.label, S.rtl, tw)
        draw_text(g, medium, left_edge, y + 26, row.value, S.rtl, tw)
        g:line(margin, y + 56, S.w - margin, y + 56)
      elseif row.kind == 'label' then
        draw_text(g, small, left_edge, y + 4, row.text, S.rtl, tw)
      elseif row.kind == 'engine' then
        g:rect(
          margin,
          y,
          tw,
          42,
          { radius = 10, line_width = row.active and Widgets.PRIMARY or Widgets.LINE }
        )
        local label = (row.active and '• ' or '  ') .. row.label
        local ex = S.rtl and left_edge or (margin + 14)
        draw_text(
          g,
          medium,
          ex,
          y + math.floor((42 - (medium.line_height or 24)) / 2) + 1,
          label,
          S.rtl,
          tw - 28
        )
      end
    end
    if row.action and visible(y, row.hit_h or row.h) then
      add_hit(y, row.hit_h or row.h, row.action)
    end
    if row.kind == 'home' and visible(y + 26, 44) then
      add_hit(y + 26, 44, Browser.edit_home)
    elseif row.kind == 'toggle' and visible(y + 2, 44) then
      add_hit(y + 2, 44, Browser.toggle_adblock)
    elseif row.kind == 'engine' and visible(y, 42) then
      local id = row.id
      add_hit(y, 42, function()
        Browser.set_engine(id)
      end)
    end
    y = y + row.h
  end
  g:rect(0, footer_y, S.w, footer_h, { fill = true, color = 0 })
  g:line(0, footer_y, S.w, footer_y, { line_width = 1 })
  local bw, bh = 160, 44
  local bx = math.floor((S.w - bw) / 2)
  local by = footer_y + math.floor((footer_h - bh) / 2)
  g:rect(bx, by, bw, bh, { radius = 10, line_width = 2 })
  local label = T('settings.done')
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
      Browser.close_settings()
    end,
  }
end

return Panel
