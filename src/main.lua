-- Entry point: host callbacks, input dispatch and screen state.
local S = dofile('src/state.lua')
local Async = dofile('src/async.lua')
local LOG = dofile('src/log.lua')
local GUARD = dofile('src/guard.lua')
local I18N = dofile('src/i18n.lua')
local THEME = dofile('src/theme.lua')
local Canvas = dofile('src/ui/canvas.lua')
local Icons = dofile('src/ui/icons.lua')
local View = dofile('src/view.lua')
local Browser = dofile('src/browser.lua')
local History = dofile('src/history.lua')
local Bookmarks = dofile('src/bookmarks.lua')
local Settings = dofile('src/settings.lua')
local Adblock = dofile('src/adblock.lua')
local Lazy = dofile('src/lazy.lua')

local function hit(hits, x, y, field)
  for i = #(hits or {}), 1, -1 do
    local r = hits[i]
    if x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h and (not field or r[field]) then
      return r
    end
  end
  return nil
end

function on_load(ctx)
  S.ctx, S.fonts = ctx, ctx.fonts
  Async.bind(ctx)
  LOG.init(ctx)
  S.hits, S.history, S.forward = {}, {}, {}
  S.scroll, S.scroll_x, S.doc, S.loading, S.error = 0, 0, nil, false, nil
  S.loading_frame = 0
  S.load_progress = 0
  S.menu, S.download, S.js_step, S.js_off, S.js_page, S.js_gate, S.js_debug =
    false, nil, false, false, nil, nil, nil
  S.settings_open = false
  S.diag_open = false
  S.engines_open = false
  S.adblock_open = false
  S.icons = Icons.load(ctx)
  S.url_scroll = nil
  S.settings_scroll = 0
  S.settings_scroll_max = 0
  S.adblock_scroll = 0
  S.adblock_scroll_max = 0
  S.engines_scroll = 0
  S.engines_scroll_max = 0
  S.share = nil
  S.link_menu = nil
  S.history_open = false
  S.history_scroll, S.history_scroll_max = 0, 0
  S.bookmarks_open = false
  S.bookmarks_scroll, S.bookmarks_scroll_max = 0, 0
  S.page_fonts = nil
  S.zoom = 100
  S.settings_engines = Settings.ENGINES
  Adblock.load(ctx)
  S.settings = Settings.load(ctx)
  local locale = I18N.locale_of(ctx)
  S.t = I18N.new({ setting = S.settings.lang, locale = locale, ctx = ctx })
  S.rtl = I18N.rtl_of(S.settings.lang ~= 'auto' and S.settings.lang or locale)
  LOG.set_level(S.settings.log)
  History.load(ctx)
  Bookmarks.load(ctx)
  local cached_adblock = false
  pcall(function()
    if ctx.files:exists('adblock.txt') then
      local size = tonumber(ctx.files:size('adblock.txt') or 0)
      cached_adblock = size ~= nil and size > 0
    end
  end)
  if cached_adblock then
    local store = Lazy.store()
    if store then
      S.adblock_status = store.load_cache(ctx)
    end
  end
  S.width = tonumber(ctx.screen.width) or 480
  S.height = tonumber(ctx.screen.height) or 800
  LOG.info('app', 'started')
  LOG.flush()
  Browser.start()
end

local function draw(ctx, g)
  S.ctx, S.g, S.fonts = ctx, g, ctx.fonts
  for i = #S.hits, 1, -1 do
    S.hits[i] = nil
  end
  local w, h = g:size()
  local occ = ctx.screen.occlusion or {}
  local inset = {
    left = occ.left or 0,
    top = occ.top or 0,
    right = occ.right or 0,
    bottom = occ.bottom or 0,
  }
  S.inset = inset
  S.w = w - inset.left - inset.right
  S.h = h - inset.top - inset.bottom
  local system_dark = THEME.detect(ctx) == 'dark'
  local want_dark = THEME.resolve(ctx, S.settings.theme) == 'dark'
  local invert = want_dark ~= system_dark
  S.dark = want_dark
  if invert then
    g:rect(0, 0, w, h, { fill = true, color = 15 })
  else
    g:clear(0)
  end
  local canvas = Canvas.proxy(g, invert, inset, system_dark)
  Browser.ensure_window()
  View.draw(canvas)
end

local function scroll_step()
  return math.max(120, (S.content_h or 736) - 80)
end

local function scroll_side(direction)
  if S.share or S.link_menu then
    return true
  end
  if S.history_open then
    Browser.scroll_history(direction * scroll_step())
    return true
  end
  if S.bookmarks_open then
    Browser.scroll_bookmarks(direction * scroll_step())
    return true
  end
  if S.settings_open then
    if S.adblock_open then
      Browser.scroll_adblock(direction * scroll_step())
    elseif S.engines_open then
      Browser.scroll_engines(direction * scroll_step())
    elseif not S.diag_open then
      Browser.scroll_settings(direction * scroll_step())
    end
    return true
  end
  Browser.page(direction)
  return true
end

local function input(ctx, ev)
  if not ev then
    return
  end
  if ev.type == 'key' then
    if ev.key == 'back' then
      if ev.phase == 'up' then
        return Browser.back()
      end
      return true
    end
    local direction
    if ev.key == 'up' or ev.key == 'left' then
      direction = -1
    elseif ev.key == 'down' or ev.key == 'right' then
      direction = 1
    else
      return
    end
    local pressed = ev.phase == 'up' or (ev.phase == nil and (ev.state == nil or ev.state == 'down'))
    if not pressed then
      return true
    end
    return scroll_side(direction)
  end
  if ev.type ~= 'pointer' then
    return
  end
  local x = (ev.x or 0) - (S.inset and S.inset.left or 0)
  local y = (ev.y or 0) - (S.inset and S.inset.top or 0)
  if S.js_gate then
    local overlay = S.menu or S.settings_open or S.history_open or S.bookmarks_open or S.share or S.link_menu
    local ui = y < 64 or overlay
    if ev.phase == 'down' then
      if not ui then
        return true
      end
    elseif ev.phase == 'move' or ev.phase == 'cancel' then
      if not S.press then
        return true
      end
    elseif ev.phase == 'up' then
      if not S.press and not ui then
        local resume = S.js_gate
        S.js_gate = nil
        resume()
        return true
      end
    else
      return true
    end
  end
  if ev.phase == 'down' then
    S.press = { x = x, y = y, last_x = x, last_y = y }
    return
  end
  if ev.phase == 'cancel' then
    S.press = nil
    return
  end
  if ev.phase == 'move' then
    local press = S.press
    if press then
      local region = hit(S.hits, press.x, press.y, 'scroll')
      if region then
        local dx = x - (press.last_x or press.x)
        local dy = y - (press.last_y or press.y)
        if dx ~= 0 or dy ~= 0 then
          if region.scroll_xy then
            press.panned = true
            press.last_x, press.last_y = x, y
            region.scroll_xy(-dx, -dy)
          elseif region.scroll and dy ~= 0 then
            press.panned = true
            press.last_x, press.last_y = x, y
            region.scroll(-dy)
          end
        end
      end
    end
    return
  end
  if ev.phase ~= 'up' then
    return
  end
  local press = S.press
  S.press = nil
  local dx = press and (x - press.x) or 0
  local dy = press and (y - press.y) or 0
  if press and press.panned then
    return
  end
  if press and math.abs(dy) >= 28 and math.abs(dy) > math.abs(dx) then
    local region = hit(S.hits, press.x, press.y, 'scroll')
    if region and region.scroll then
      region.scroll(-dy)
      return
    end
  end
  if press and math.abs(dx) >= 28 and math.abs(dx) > math.abs(dy) then
    local region = hit(S.hits, press.x, press.y, 'scroll')
    if region and region.scroll_xy then
      region.scroll_xy(-dx, 0)
      return
    end
  end
  if ev.gesture == 'long' then
    if press then
      local region = hit(S.hits, press.x, press.y)
      if region and region.link and region.href then
        Browser.open_link_menu(region.href)
      elseif region and region.long then
        region.long()
      end
    end
    return
  end
  local region = hit(S.hits, x, y)
  if region and region.action then
    region.action(x, y)
  end
end

function on_draw(ctx, g)
  GUARD.run(draw, ctx, g)
end

function on_input(ctx, ev)
  return GUARD.run(input, ctx, ev)
end

function on_leave()
  LOG.info('app', 'leaving')
  Browser.leave()
  S.press = nil
  Async.cancel_all()
  LOG.flush()
end
