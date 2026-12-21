-- Entry point: host callbacks, input dispatch and screen state.
local S = dofile('src/state.lua')
local Async = dofile('src/async.lua')
local LOG = dofile('src/log.lua')
local GUARD = dofile('src/guard.lua')
local Canvas = dofile('src/ui/canvas.lua')
local View = dofile('src/view.lua')
local Browser = dofile('src/browser.lua')
local Settings = dofile('src/settings.lua')

local function host_dark(ctx)
  local dark = false
  pcall(function()
    local d = ctx.device:display()
    dark = d and d.dark == true
  end)
  return dark
end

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
  LOG.set_level('info')
  S.hits, S.history, S.forward = {}, {}, {}
  S.scroll, S.doc, S.loading, S.error = 0, nil, false, nil
  S.menu, S.download, S.js_step, S.js_page, S.js_gate, S.js_debug = false, nil, false, nil, nil, nil
  S.settings_open = false
  S.share = nil
  S.link_menu = nil
  S.page_fonts = nil
  S.zoom = 100
  S.settings_engines = Settings.ENGINES
  S.settings = Settings.load(ctx)
  local sw, sh = 480, 800
  pcall(function()
    if ctx.screen then
      sw = tonumber(ctx.screen.width) or sw
      sh = tonumber(ctx.screen.height) or sh
    end
  end)
  S.width, S.height = sw, sh
  LOG.info('app', 'started')
  Browser.start()
end

local function draw(ctx, g)
  S.ctx, S.g, S.fonts = ctx, g, ctx.fonts
  for i = #S.hits, 1, -1 do
    S.hits[i] = nil
  end
  local w, h = g:size()
  local occ = (ctx.screen and ctx.screen.occlusion) or {}
  local inset = {
    left = occ.left or 0,
    top = occ.top or 0,
    right = occ.right or 0,
    bottom = occ.bottom or 0,
  }
  S.inset = inset
  S.w = w - inset.left - inset.right
  S.h = h - inset.top - inset.bottom
  local dark = host_dark(ctx)
  S.dark = dark
  g:clear(0)
  local canvas = Canvas.proxy(g, false, inset, dark)
  View.draw(canvas)
end

local function input(ctx, ev)
  if not ev then
    return
  end
  if ev.type == 'key' then
    if ev.key ~= 'back' then
      return
    end
    if ev.phase == 'up' then
      return Browser.back()
    end
    return true
  end
  if ev.type ~= 'pointer' then
    return
  end
  if S.js_gate then
    if ev.phase == 'up' then
      local resume = S.js_gate
      S.js_gate = nil
      resume()
    end
    return true
  end
  local x = (ev.x or 0) - (S.inset and S.inset.left or 0)
  local y = (ev.y or 0) - (S.inset and S.inset.top or 0)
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
      if region and region.scroll then
        local dy = y - (press.last_y or press.y)
        if dy ~= 0 then
          press.panned = true
          press.last_x, press.last_y = x, y
          region.scroll(-dy)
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
  if ev.gesture == 'long' then
    if press then
      local region = hit(S.hits, press.x, press.y)
      if region and region.link and region.href then
        Browser.open_link_menu(region.href)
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
