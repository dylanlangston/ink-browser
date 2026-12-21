-- Navigation, page loading, JavaScript execution and document lifetime.
local S = dofile('src/state.lua')
local Async = dofile('src/async.lua')
local NET = dofile('src/net.lua')
local URL = dofile('src/url.lua')
local Adblock = dofile('src/adblock.lua')
local Store = dofile('src/adblock/store.lua')
local Settings = dofile('src/settings.lua')
local Zoom = dofile('src/zoom.lua')
local Stream = dofile('src/stream.lua')
local Layout = dofile('src/layout.lua')
local Parser = dofile('src/html/parser.lua')
local DOM
local Lazy = dofile('src/lazy.lua')
local History = dofile('src/history.lua')
local Bookmarks = dofile('src/bookmarks.lua')
local JSVM
local JSV
local Images = dofile('src/images.lua')
local Downloads = dofile('src/downloads.lua')
local Cache = dofile('src/http_cache.lua')
local LOG = dofile('src/log.lua')
local I18N = dofile('src/i18n.lua')
local THEME = dofile('src/theme.lua')
local Charset = dofile('src/charset.lua')
local ExternalCSS = dofile('src/external_css.lua')
local Fonts = dofile('src/fonts.lua')

local Browser = {}

Browser.HOME = 'https://m.wikipedia.com/'
Browser.MAX_PAGE_BYTES = 8 * 1024 * 1024
Browser.MAX_RICH_BYTES = 512 * 1024
Browser.MAX_HISTORY = 50
Browser.MAX_JS_PAGE_BYTES = 196608
Browser.MAX_SCRIPT_BYTES = 196608
Browser.MAX_TOTAL_SCRIPT_BYTES = 204800
Browser.MAX_SCRIPTS = 12
Browser.MAX_SCRIPT_INSTRUCTIONS = 80000
Browser.MAX_SCRIPT_STEPS = 1000000
Browser.MAX_TIMER_RUNS = 400
Browser.MAX_TIMER_FIRES = 160
Browser.MAX_RERENDERS = 256
Browser.DESKTOP_WIDTH = 1024
Browser.DESKTOP_MAX_WIDTH = 2048

local job, gen, counter, render_counter = nil, 0, 0, 0
local url_scroll_gen = 0

local function stop_url_scroll()
  url_scroll_gen = url_scroll_gen + 1
  S.url_scroll = nil
end

function Browser.stop_url_scroll()
  stop_url_scroll()
end

function Browser.start_url_scroll()
  local url = (S.loading and S.loading_url) or (S.error and S.error_url) or S.url or ''
  if url == '' or not S.ctx then
    return
  end
  url_scroll_gen = url_scroll_gen + 1
  local my = url_scroll_gen
  S.url_scroll = { offset = 0, steps = 0 }
  if S.ctx then
    pcall(S.ctx.invalidate, S.ctx)
  end
  local function schedule()
    pcall(S.ctx.after, S.ctx, 350, function()
      if my ~= url_scroll_gen or not S.url_scroll then
        return
      end
      S.url_scroll.steps = S.url_scroll.steps + 1
      S.url_scroll.offset = S.url_scroll.offset + 2
      if S.url_scroll.steps >= 60 then
        S.url_scroll = nil
        if S.ctx then
          pcall(S.ctx.invalidate, S.ctx)
        end
        return
      end
      if S.ctx then
        pcall(S.ctx.invalidate, S.ctx)
      end
      schedule()
    end)
  end
  schedule()
end

local function invalidate()
  if S.ctx then
    pcall(S.ctx.invalidate, S.ctx)
  end
end

local function clamp_progress(value)
  local n = tonumber(value) or 0
  if n ~= n then
    n = 0
  end
  if n < 0 then
    return 0
  elseif n > 100 then
    return 100
  end
  return math.floor(n)
end

local function advance_progress(value)
  local next_progress = clamp_progress(value)
  local current = clamp_progress(S.load_progress)
  if next_progress > current then
    S.load_progress = next_progress
    invalidate()
  end
end

local loading_anim_gen = 0

local function stop_loading_anim()
  loading_anim_gen = loading_anim_gen + 1
  S.loading_frame = 0
end

local function start_loading_anim()
  loading_anim_gen = loading_anim_gen + 1
  local my = loading_anim_gen
  S.loading_frame = 0
  local function tick()
    if my ~= loading_anim_gen or not S.loading then
      return
    end
    S.loading_frame = ((S.loading_frame or 0) + 1) % 3
    local current = clamp_progress(S.load_progress)
    if current < 90 then
      S.load_progress = math.min(90, current + math.max(1, math.floor((95 - current) * 0.08)))
    end
    invalidate()
    pcall(S.ctx.after, S.ctx, 260, tick)
  end
  pcall(S.ctx.after, S.ctx, 260, tick)
end

local function T(key, vars)
  return S.t and S.t(key, vars) or key
end

local function toast(msg)
  if S.ctx and S.ctx.dialog and S.ctx.dialog.toast then
    pcall(function()
      S.ctx.dialog:toast(msg)
    end)
  end
end

local function ua_for(url)
  if Settings.desktop_for(S.settings, URL.host(url)) then
    return NET.DESKTOP_USER_AGENT
  end
  return NET.USER_AGENT
end

local function remove(name)
  if name then
    pcall(function()
      S.ctx.files:remove(name)
    end)
  end
end

local function write_file(name, text)
  local writer = Stream.writer(S.ctx, name, { chunk = Stream.CHUNK })
  local ok, err = writer:write(text)
  if not ok then
    return nil, err
  end
  ok, err = writer:close()
  if not ok then
    return nil, err
  end
  local size = 0
  pcall(function()
    size = tonumber(S.ctx.files:size(name) or 0)
  end)
  if size ~= #text then
    return nil, 'short_write'
  end
  return true
end

local function collect_gc()
  pcall(function()
    if S.ctx and S.ctx.gc then
      S.ctx.gc:collect()
    end
  end)
end

local function drop_lazy()
  DOM, JSVM, JSV = nil, nil, nil
  Lazy.clear()
  collect_gc()
end

local function write_dom(name, dom)
  local writer = Stream.writer(S.ctx, name, { chunk = Stream.CHUNK })
  local since_gc = 0
  local bytes, err = DOM.serialize(dom, function(chunk)
    local ok = writer:write(chunk)
    since_gc = since_gc + #chunk
    if since_gc >= 32768 then
      since_gc = 0
      collect_gc()
    end
    return ok ~= nil
  end)
  if bytes == nil then
    return nil, err
  end
  local ok, cerr = writer:close()
  if not ok then
    return nil, cerr
  end
  local size = 0
  pcall(function()
    size = tonumber(S.ctx.files:size(name) or 0)
  end)
  if size ~= bytes then
    return nil, 'short_write'
  end
  return true
end

local function read_file(name, size)
  local reader = Stream.reader(S.ctx, name)
  local parts, at = {}, 0
  while at < size do
    Async.checkpoint()
    local chunk = reader:read(math.min(Stream.CHUNK, size - at))
    if not chunk or chunk == '' then
      break
    end
    parts[#parts + 1] = chunk
    at = at + #chunk
  end
  return table.concat(parts)
end

local function max_scroll()
  if not S.doc then
    return 0
  end
  return math.max(0, S.doc.height - (S.content_h or 736) + 16)
end

local function max_scroll_x()
  if not S.doc then
    return 0
  end
  local viewport = tonumber(S.doc.viewport_w or S.doc.width) or S.width or 480
  return math.max(0, viewport - (S.w or S.width or 480))
end

local function desktop_mode(url)
  return url ~= nil and Settings.desktop_for(S.settings, URL.host(url))
end

local function text_only_mode(url)
  return url ~= nil and Settings.text_only_for(S.settings, URL.host(url))
end

local function layout_width(url)
  if desktop_mode(url) then
    return math.max(Browser.DESKTOP_WIDTH, S.width or 480)
  end
  return S.width or 480
end

local function fetch_stylesheets(filename, base)
  local links = ExternalCSS.links(S.ctx, filename, base, {
    width = layout_width(base),
    height = S.height or 800,
  })
  if #links == 0 then
    return nil
  end
  local sheets, total = {}, 0
  for _, link in ipairs(links) do
    if Async.cancelled() or total >= ExternalCSS.MAX_TOTAL_BYTES then
      break
    end
    if
      not (
        Adblock.enabled(S.settings) and Adblock.match(link.url, { page_url = base, settings = S.settings })
      )
    then
      counter = counter + 1
      local tmp = 'c' .. tostring(counter % 1000) .. '.tmp'
      local result = Async.await(function(resolve)
        return NET.get(S.ctx, link.url, {
          headers = { ['Accept'] = 'text/css,*/*;q=0.1' },
          user_agent = ua_for(link.url),
          user_agent_for = ua_for,
          save = { to = 'files', name = tmp, keep = true, max_bytes = ExternalCSS.MAX_SHEET_BYTES + 1 },
          timeout_ms = 8000,
        }, function(body, err, headers, nbytes, status, final_url)
          resolve({ err = err, headers = headers, final = final_url })
        end)
      end)
      if Async.cancelled() then
        remove(tmp)
        return sheets
      end
      if not result or result.err then
        remove(tmp)
        LOG.debug('css', 'stylesheet fetch failed ' .. link.url .. ' ' .. tostring(result and result.err))
      else
        local size = 0
        pcall(function()
          size = tonumber(S.ctx.files:size(tmp) or 0)
        end)
        if
          size > 0
          and size <= ExternalCSS.MAX_SHEET_BYTES
          and total + size <= ExternalCSS.MAX_TOTAL_BYTES
        then
          local text = read_file(tmp, size)
          remove(tmp)
          local charset = Charset.from_headers(result.headers)
          if charset then
            text = Charset.decode(text, charset)
          end
          sheets[link.url] = text
          if result.final and result.final ~= link.url then
            sheets[result.final] = text
          end
          total = total + size
          LOG.debug('css', 'stylesheet ' .. link.url .. ' ' .. tostring(size) .. ' bytes')
        else
          remove(tmp)
        end
      end
    end
  end
  if next(sheets) == nil then
    return nil
  end
  return sheets
end

local function restore_view(previous, fallback_url)
  S.doc = previous.doc
  S.base = previous.base
  S.url = previous.url
  S.title = previous.title
  S.scroll = previous.scroll
  S.scroll_x = previous.scroll_x or 0
  S.error = previous.error
  S.error_url = previous.error_url
  S.page_fonts = previous.page_fonts
  S.zoom = previous.zoom
  if previous.pushed then
    table.remove(S.history)
    if previous.dropped then
      table.insert(S.history, 1, previous.dropped)
    end
  end
  S.forward = previous.forward
  if not previous.doc and not previous.error then
    S.url = fallback_url
  end
  stop_loading_anim()
  S.loading = false
  S.loading_url = nil
  S.load_progress = 0
end

local function edit_text(title, text, cb)
  if not S.ctx or not S.ctx.input or not S.ctx.input.text then
    return
  end
  pcall(function()
    S.ctx.input:text({ title = title, text = text or '' }, function(_, value)
      if value == nil or value == false then
        return
      end
      cb(tostring(value))
    end)
  end)
end

local function now_ms()
  local ms = 0
  pcall(function()
    ms = tonumber(S.ctx.clock:millis()) or 0
  end)
  return ms
end

local function release_script_page(page)
  if not page then
    return
  end
  page.cancelled = true
  for _, timer in pairs(page.timers or {}) do
    timer.fn = nil
  end
  page.timers = {}
  if page.cancel_web then
    pcall(page.cancel_web)
  end
  page.dom = nil
  page.rt = nil
  page.web = nil
  page.stylesheets = nil
  page.modules = nil
  if S.js_page == page then
    S.js_page = nil
  end
end

local function cancel_js()
  release_script_page(S.js_page)
  S.js_gate = nil
  S.js_debug = nil
end

function Browser.cancel()
  stop_loading_anim()
  gen = gen + 1
  if job then
    Async.cancel(job)
    job = nil
  end
  Downloads.cancel()
  Store.cancel()
  Images.cancel()
  cancel_js()
end

local function has_scripts(filename)
  local reader = Stream.reader(S.ctx, filename, { chunk = 8192 })
  local tail = ''
  local seen = 0
  while seen < 65536 do
    Async.checkpoint()
    local chunk = reader:read(math.min(8192, 65536 - seen))
    if not chunk then
      return false
    end
    seen = seen + #chunk
    local lower = (tail .. chunk):lower()
    if lower:find('<script', 1, true) then
      return true
    end
    tail = lower:sub(-8)
  end
  return false
end

local function has_css_prop(text, name)
  local at = 1
  while true do
    local a, b = text:find(name, at, true)
    if not a then
      return false
    end
    local before = a > 1 and text:sub(a - 1, a - 1) or ''
    local after = text:sub(b + 1, b + 64):match('^[%w%-]*%s*:')
    if after and not before:match('[%w%-_]') then
      return true
    end
    at = b + 1
  end
end

local RICH_PROPS = {
  'background',
  'border',
  'margin',
  'padding',
  'width',
  'height',
  'line-height',
  'clear',
}

local function needs_rich_layout(filename)
  local reader = Stream.reader(S.ctx, filename, { chunk = 8192 })
  local tail, total = '', 0
  local has_style_block, has_style_attr = false, false
  while total < 131072 do
    Async.checkpoint()
    local chunk = reader:read(math.min(8192, 131072 - total))
    if not chunk then
      break
    end
    total = total + #chunk
    local window = (tail .. chunk):lower()
    if not has_style_block and window:find('<style', 1, true) then
      has_style_block = true
    end
    if not has_style_attr and window:find('style=', 1, true) then
      has_style_attr = true
    end
    if has_style_block or has_style_attr then
      if has_css_prop(window, 'float') or has_css_prop(window, 'position') then
        return true
      end
      if has_style_block then
        for _, prop in ipairs(RICH_PROPS) do
          if has_css_prop(window, prop) then
            return true
          end
        end
      end
    end
    tail = window:sub(-128)
  end
  return false
end

local schedule_timer

local function load_js()
  if DOM and JSVM and JSV then
    return true
  end
  if not Lazy.doc() then
    return false
  end
  local js = Lazy.js()
  if not (js and js.dom and js.vm and js.vm.V) then
    return false
  end
  DOM, JSVM, JSV = js.dom, js.vm, js.vm.V
  return true
end

local function page_busy(page)
  if page.rerender_scheduled then
    return true
  end
  if page.dom and page.dom.dirty and page.rerenders < Browser.MAX_RERENDERS then
    return true
  end
  if (page.pending_schedules or 0) > 0 then
    return true
  end
  if page.timers and next(page.timers) ~= nil then
    return true
  end
  if page.web and #page.web.entries > 0 then
    return true
  end
  return false
end

local function note_settled(page)
  if not page or not page.ready or page.settled or page_busy(page) then
    return
  end
  page.settled = true
  LOG.info('page', 'settled ' .. (page.base or '') .. ' ' .. tostring(page.rerenders) .. ' rerenders')
  LOG.flush()
end

local function schedule_rerender(page)
  if not page.ready or page.cancelled then
    return
  end
  if page.rerenders >= Browser.MAX_RERENDERS then
    if not page.rerender_limited then
      page.rerender_limited = true
      LOG.warn('js', 'rerender limit reached')
      note_settled(page)
    end
    return
  end
  if page.rerender_scheduled then
    return
  end
  page.mark_active()
  page.rerender_scheduled = true
  pcall(S.ctx.after, S.ctx, 40, function()
    page.rerender_scheduled = false
    if S.js_page ~= page or page.gen ~= gen or page.cancelled then
      return
    end
    if not page.dom.dirty then
      note_settled(page)
      if not page_busy(page) then
        release_script_page(page)
        drop_lazy()
      end
      return
    end
    page.rerenders = page.rerenders + 1
    render_counter = render_counter + 1
    local rtmp = 'r' .. tostring(render_counter % 1000) .. '.tmp'
    collect_gc()
    local ok, result = pcall(function()
      local wrote, werr = write_dom(rtmp, page.dom)
      if not wrote then
        error(werr or 'serialize failed')
      end
      local page_fonts = S.page_fonts or Zoom.fonts(S.ctx, S.zoom)
      local layout = Layout.new(page_fonts, { width = layout_width(page.base) })
      local doc = Parser.parse(S.ctx, rtmp, page.base, layout, {
        max_images = 12,
        adblock = Adblock.enabled(S.settings),
        adblock_settings = S.settings,
        stylesheets = page.stylesheets,
        viewport_h = S.height or 800,
      })
      remove(rtmp)
      return doc
    end)
    remove(rtmp)
    if not ok then
      LOG.warn('js', 'rerender error ' .. tostring(result))
      page.dom.dirty = false
      note_settled(page)
      if not page_busy(page) then
        release_script_page(page)
        drop_lazy()
      end
      return
    end
    local doc = result
    if S.js_page ~= page or page.gen ~= gen or page.cancelled then
      return
    end
    page.dom.dirty = false
    Images.cancel()
    S.doc = doc
    S.base = page.base
    S.url = page.base
    S.title = doc.title ~= '' and doc.title or page.base
    S.scroll = math.min(S.scroll or 0, max_scroll())
    S.scroll_x = math.min(S.scroll_x or 0, max_scroll_x())
    LOG.debug('page', 'rerender ' .. tostring(page.rerenders) .. ' ' .. #doc.lines .. ' lines')
    note_settled(page)
    if not page_busy(page) then
      release_script_page(page)
      drop_lazy()
    end
    invalidate()
    Images.start()
  end)
end
Browser.schedule_rerender = schedule_rerender

local function prepare_js(dom, base, page_gen)
  local page = {
    dom = dom,
    base = base,
    gen = page_gen,
    timers = {},
    seq = 0,
    timer_runs = 0,
    rerenders = 0,
    rerender_scheduled = false,
    cancelled = false,
    ready = false,
    pending_schedules = 0,
  }
  page.mark_active = function()
    page.settled = false
  end
  page.schedule = function(fn)
    page.mark_active()
    page.pending_schedules = page.pending_schedules + 1
    local ok = pcall(S.ctx.after, S.ctx, 1, function()
      if page.cancelled or page.gen ~= gen then
        return
      end
      pcall(fn)
      pcall(JSVM.drain_microtasks, page.rt)
      if page.dom and page.dom.dirty then
        schedule_rerender(page)
      end
      page.pending_schedules = page.pending_schedules - 1
      note_settled(page)
      if not page_busy(page) then
        release_script_page(page)
        drop_lazy()
      end
      invalidate()
    end)
    if not ok then
      page.pending_schedules = page.pending_schedules - 1
    end
  end
  schedule_timer = function(pg, timer)
    local delay = math.max(0, tonumber(timer.delay) or 0)
    pcall(S.ctx.after, S.ctx, delay, function()
      if S.js_page ~= pg or pg.gen ~= gen or pg.cancelled then
        return
      end
      if pg.timers[timer.id] ~= timer then
        return
      end
      if not timer.every then
        pg.timers[timer.id] = nil
      end
      timer.runs = timer.runs + 1
      pg.timer_runs = pg.timer_runs + 1
      if pg.timer_runs > Browser.MAX_TIMER_RUNS then
        pg.timers = {}
        LOG.warn('js', 'timer limit reached')
        note_settled(pg)
        return
      end
      local ok, err = pcall(pg.rt.call, timer.fn, pg.rt.global, {})
      if not ok then
        local ev = type(err) == 'table' and err.__js_error and err.value or err
        LOG.warn('js', 'timer error ' .. JSV.to_string(pg.rt, ev))
      end
      pcall(JSVM.drain_microtasks, pg.rt)
      if timer.every and timer.runs < Browser.MAX_TIMER_FIRES and pg.timers[timer.id] == timer then
        schedule_timer(pg, timer)
      end
      if pg.dom.dirty then
        schedule_rerender(pg)
      end
      note_settled(pg)
      if not page_busy(pg) then
        release_script_page(pg)
        drop_lazy()
      end
      invalidate()
    end)
  end
  local rt = JSVM.new({
    hooks = {
      console = function(level, msg)
        LOG.debug('js', tostring(level) .. ': ' .. tostring(msg))
      end,
      set_timer = function(fn, ms, every)
        if not JSV.is_function(fn) then
          return 0
        end
        page.mark_active()
        page.seq = page.seq + 1
        local id = page.seq
        local timer = { id = id, fn = fn, delay = ms, every = every, runs = 0 }
        page.timers[id] = timer
        schedule_timer(page, timer)
        return id
      end,
      clear_timer = function(id)
        page.timers[tonumber(JSV.to_number(rt, id)) or -1] = nil
      end,
      schedule = function(fn)
        page.schedule(fn)
      end,
    },
    now = now_ms,
    invoke_limit = 200000,
  })
  page.rt = rt
  DOM.install(rt, dom, { page = page })
  return page
end

local function fetch_script(url, page_url)
  if Adblock.enabled(S.settings) and Adblock.match(url, { page_url = page_url, settings = S.settings }) then
    LOG.debug('adblock', 'blocked script ' .. url)
    return nil
  end
  counter = counter + 1
  local tmp = 'j' .. tostring(counter % 1000) .. '.tmp'
  local result = Async.await(function(resolve)
    return NET.get(S.ctx, url, {
      headers = { ['Accept'] = 'application/javascript,text/javascript,*/*;q=0.5' },
      user_agent = ua_for(url),
      user_agent_for = ua_for,
      save = { to = 'files', name = tmp, keep = true, max_bytes = Browser.MAX_SCRIPT_BYTES + 1 },
      timeout_ms = 15000,
    }, function(body, err, headers, nbytes, status, final_url)
      resolve({ err = err, nbytes = nbytes, final = final_url, headers = headers })
    end)
  end)
  if Async.cancelled() then
    remove(tmp)
    return nil
  end
  if not result or result.err then
    remove(tmp)
    LOG.debug('js', 'script fetch failed ' .. url .. ' ' .. tostring(result and result.err))
    return nil
  end
  local size = 0
  pcall(function()
    size = tonumber(S.ctx.files:size(tmp) or 0)
  end)
  if size <= 0 or size > Browser.MAX_SCRIPT_BYTES then
    remove(tmp)
    return nil
  end
  local text = read_file(tmp, size)
  remove(tmp)
  local charset = Charset.from_headers(result.headers)
  if charset then
    text = Charset.decode(text, charset)
  end
  return text
end

local function decode_base64(s)
  local b64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  s = s:gsub('%s+', '')
  local out = {}
  local i = 1
  while i <= #s do
    local a = b64:find(s:sub(i, i), 1, true)
    local b = b64:find(s:sub(i + 1, i + 1), 1, true)
    local c = s:sub(i + 2, i + 2) ~= '=' and b64:find(s:sub(i + 2, i + 2), 1, true) or nil
    local d = s:sub(i + 3, i + 3) ~= '=' and b64:find(s:sub(i + 3, i + 3), 1, true) or nil
    if not a or not b then
      break
    end
    local n = (a - 1) * 262144 + (b - 1) * 4096 + ((c or 1) - 1) * 64 + ((d or 1) - 1)
    out[#out + 1] = string.char(math.floor(n / 65536) % 256)
    if c then
      out[#out + 1] = string.char(math.floor(n / 256) % 256)
    end
    if d then
      out[#out + 1] = string.char(n % 256)
    end
    i = i + 4
  end
  return table.concat(out)
end

local function data_uri_source(src)
  if src:sub(1, 5):lower() ~= 'data:' then
    return nil
  end
  local rest = src:sub(6)
  local comma = rest:find(',', 1, true)
  if not comma then
    return nil
  end
  local meta = rest:sub(1, comma - 1):lower()
  local payload = rest:sub(comma + 1)
  payload = payload:gsub('%%(%x%x)', function(h)
    return string.char(tonumber(h, 16))
  end)
  if meta:find(';base64', 1, true) then
    return decode_base64(payload)
  end
  return payload
end

local function run_chunk(page, chunk, label)
  local state = JSVM.start(page.rt, chunk)
  while not state.done do
    if Async.cancelled() or page.gen ~= gen then
      S.js_gate, S.js_debug = nil, nil
      return false
    end
    if S.js_off then
      S.js_gate, S.js_debug = nil, nil
      return false
    end
    if S.js_step then
      S.js_debug = { steps = state.steps, page = page }
      Async.await(function(resolve)
        S.js_gate = resolve
        return function()
          if S.js_gate == resolve then
            S.js_gate = nil
          end
        end
      end)
      if Async.cancelled() or page.gen ~= gen then
        S.js_gate, S.js_debug = nil, nil
        return false
      end
      if S.js_off then
        S.js_gate, S.js_debug = nil, nil
        return false
      end
      if S.js_step then
        JSVM.step(state, 1)
        pcall(JSVM.drain_microtasks, page.rt)
        invalidate()
      end
    else
      JSVM.step(state, 2000)
      pcall(JSVM.drain_microtasks, page.rt)
      Async.yield()
    end
    if state.steps > Browser.MAX_SCRIPT_STEPS then
      LOG.warn('js', 'step limit ' .. tostring(label))
      break
    end
  end
  S.js_gate, S.js_debug = nil, nil
  if state.error then
    LOG.warn('js', 'runtime error ' .. tostring(label) .. ' ' .. JSV.to_string(page.rt, state.error))
  end
  pcall(JSVM.drain_microtasks, page.rt)
  return true
end

local function run_page_scripts(page)
  local scripts = DOM.script_nodes(page.dom)
  local ran, executed, total = false, 0, 0
  local modules = {}
  for _, node in ipairs(scripts) do
    local attrs = node.attrs
    local typ = tostring(attrs.type or ''):lower():gsub('%s+', '')
    if typ == 'module' then
      modules[#modules + 1] = node
    end
  end
  local function module_runtime()
    if page.modules then
      return page.modules
    end
    local mod = {
      registry = {},
      loading = {},
      executed = 0,
      total = 0,
      current_base = nil,
      current_exports = nil,
      tops = {},
    }
    mod.import_fn = JSV.native(page.rt, function(_, _, args)
      local spec = JSV.to_string(page.rt, args[1] or '')
      local base = mod.current_base or page.base
      local target = URL.absolute(base, spec)
      local entry = target and mod.registry[target] or nil
      if not entry then
        JSV.throw(page.rt, JSV.type_error(page.rt, 'Module not loaded: ' .. tostring(spec)))
      end
      return entry.exports or JSV.UNDEF
    end, '__module_import', 1)
    mod.export_fn = JSV.native(page.rt, function(_, _, args)
      if mod.current_exports then
        local name = JSV.to_string(page.rt, args[1] or '')
        JSV.set(page.rt, mod.current_exports, name, args[2])
      end
      return JSV.UNDEF
    end, '__module_export', 2)
    mod.export_all_fn = JSV.native(page.rt, function(_, _, args)
      local src = args[1]
      if mod.current_exports and JSV.is_object(src) then
        for _, key in ipairs(JSV.keys(page.rt, src)) do
          if key ~= 'default' then
            JSV.set(page.rt, mod.current_exports, key, JSV.get(page.rt, src, key))
          end
        end
      end
      return JSV.UNDEF
    end, '__module_export_all', 1)
    JSV.set(page.rt, page.rt.global, '__module_import', mod.import_fn)
    JSV.set(page.rt, page.rt.global, '__module_export', mod.export_fn)
    JSV.set(page.rt, page.rt.global, '__module_export_all', mod.export_all_fn)
    page.modules = mod
    return mod
  end
  local function resolve_module(base, spec)
    if type(spec) ~= 'string' or spec == '' then
      return nil
    end
    return URL.absolute(base or page.base, spec)
  end
  local load_module
  local function ensure_module(page_ref, mod, node, index)
    local attrs = node.attrs
    local source, label, url
    if attrs.src then
      source = data_uri_source(attrs.src)
      label = source and 'data:' or nil
      if not source then
        url = resolve_module(page.base, attrs.src)
        if url then
          source, label = fetch_script(url, page.base), url
        end
      end
      if not url and source then
        url = page.base .. '#module-' .. tostring(index)
      end
    else
      source, label = DOM.text_of(node), page.base .. '#module-' .. tostring(index)
      url = label
    end
    if not source then
      return false
    end
    local base = attrs.src and url or page.base
    return load_module(page_ref, mod, url or label, source, label or url or 'module', base)
  end
  load_module = function(page_ref, mod, url, source, label, base)
    if mod.registry[url] then
      return true
    end
    if mod.loading[url] then
      return true
    end
    if executed >= Browser.MAX_SCRIPTS or total >= Browser.MAX_TOTAL_SCRIPT_BYTES then
      LOG.debug('js', 'skip module ' .. tostring(label) .. ' script limit reached')
      return false
    end
    source = source:gsub('^%s+', ''):gsub('%s+$', '')
    if source == '' then
      return false
    end
    if #source > Browser.MAX_SCRIPT_BYTES or total + #source > Browser.MAX_TOTAL_SCRIPT_BYTES then
      LOG.debug('js', 'skip module ' .. tostring(label) .. ' ' .. #source .. ' bytes')
      return false
    end
    mod.loading[url] = true
    mod.executed = mod.executed + 1
    executed = executed + 1
    total = total + #source
    collect_gc()
    local chunk, cerr =
      JSVM.compile(source, { module = true, max_instructions = Browser.MAX_SCRIPT_INSTRUCTIONS })
    collect_gc()
    if not chunk then
      mod.loading[url] = nil
      LOG.warn('js', 'compile error ' .. tostring(label) .. ' ' .. tostring(cerr))
      return false
    end
    local entry = {
      url = url,
      base = base or url,
      label = label or url,
      chunk = chunk,
      exports = JSV.new_object(page.rt, page.rt.Object_proto, 'Module'),
      state = 'loading',
    }
    mod.registry[url] = entry
    mod.tops[#mod.tops + 1] = url
    for _, spec in ipairs(chunk.imports or {}) do
      if Async.cancelled() or page.gen ~= gen then
        mod.loading[url] = nil
        return false
      end
      local dep_url = resolve_module(entry.base, spec)
      if dep_url then
        if not mod.registry[dep_url] then
          local dep_source = fetch_script(dep_url, page.base)
          if dep_source then
            load_module(page_ref, mod, dep_url, dep_source, dep_url, dep_url)
          end
        end
      else
        LOG.warn('js', 'bad module import ' .. tostring(spec) .. ' in ' .. tostring(label))
      end
    end
    mod.loading[url] = nil
    return true
  end
  local evaluating = {}
  local function eval_module(mod, url)
    local entry = mod.registry[url]
    if not entry or entry.state == 'done' then
      return entry and entry.exports or nil
    end
    if evaluating[url] then
      return entry.exports
    end
    evaluating[url] = true
    entry.state = 'evaluating'
    for _, spec in ipairs(entry.chunk.imports or {}) do
      local dep_url = resolve_module(entry.base, spec)
      if dep_url and mod.registry[dep_url] then
        eval_module(mod, dep_url)
      end
    end
    local prev_base, prev_exports = mod.current_base, mod.current_exports
    mod.current_base, mod.current_exports = entry.base or url, entry.exports
    run_chunk(page, entry.chunk, entry.label)
    collect_gc()
    mod.current_base, mod.current_exports = prev_base, prev_exports
    evaluating[url] = nil
    entry.state = 'done'
    return entry.exports
  end
  for _, node in ipairs(scripts) do
    if Async.cancelled() or page.gen ~= gen then
      return ran
    end
    local attrs = node.attrs
    local typ = tostring(attrs.type or ''):lower():gsub('%s+', '')
    local is_js = typ == '' or typ:find('javascript', 1, true) or typ:find('ecmascript', 1, true)
    if
      is_js
      and typ ~= 'module'
      and executed < Browser.MAX_SCRIPTS
      and total < Browser.MAX_TOTAL_SCRIPT_BYTES
    then
      local source, label
      if attrs.src then
        source = data_uri_source(attrs.src)
        label = source and 'data:' or nil
        if not source then
          local url = URL.absolute(page.base, attrs.src)
          if url then
            source, label = fetch_script(url, page.base), url
          end
        end
      else
        source, label = DOM.text_of(node), page.base
      end
      if source then
        source = source:gsub('^%s+', ''):gsub('%s+$', '')
        if source ~= '' then
          if #source > Browser.MAX_SCRIPT_BYTES or total + #source > Browser.MAX_TOTAL_SCRIPT_BYTES then
            LOG.debug('js', 'skip script ' .. tostring(label) .. ' ' .. #source .. ' bytes')
          else
            total = total + #source
            executed = executed + 1
            ran = true
            collect_gc()
            local chunk, cerr = JSVM.compile(source, { max_instructions = Browser.MAX_SCRIPT_INSTRUCTIONS })
            collect_gc()
            if not chunk then
              LOG.warn('js', 'compile error ' .. tostring(label) .. ' ' .. tostring(cerr))
            else
              run_chunk(page, chunk, label)
              collect_gc()
            end
          end
        end
      end
    end
  end
  if #modules > 0 then
    local mod = module_runtime()
    for i, node in ipairs(modules) do
      if Async.cancelled() or page.gen ~= gen then
        return ran
      end
      local ok = ensure_module(page, mod, node, i)
      if ok then
        ran = true
      end
    end
    for _, url in ipairs(mod.tops) do
      if mod.registry[url] and mod.registry[url].state ~= 'done' then
        eval_module(mod, url)
      end
    end
  end
  if ran then
    local body = DOM.find_first(page.dom, 'body')
    if body and body.attrs.onload and body.attrs.onload ~= '' then
      local ok, err = pcall(page.rt.eval_hook, body.attrs.onload)
      if not ok then
        local ev = type(err) == 'table' and err.__js_error and err.value or err
        LOG.warn('js', 'onload error ' .. JSV.to_string(page.rt, ev))
      end
    end
    local onload = rawget(page.rt.global.props, 'onload')
    if JSV.is_function(onload) then
      local ok, err = pcall(page.rt.call, onload, page.rt.global, {})
      if not ok then
        local ev = type(err) == 'table' and err.__js_error and err.value or err
        LOG.warn('js', 'window.onload error ' .. JSV.to_string(page.rt, ev))
      end
    end
    pcall(JSVM.drain_microtasks, page.rt)
  end
  LOG.debug('js', 'ran ' .. tostring(executed) .. ' script(s), ' .. total .. ' bytes')
  return ran
end

function Browser.load(url, opts)
  opts = opts or {}
  local target = URL.normalize_input(url, function(query)
    return Settings.search_url(S.settings, query)
  end)
  if not target then
    return
  end
  local previous = {
    doc = S.doc,
    base = S.base,
    url = S.url,
    title = S.title,
    scroll = S.scroll,
    scroll_x = S.scroll_x,
    error = S.error,
    error_url = S.error_url,
    page_fonts = S.page_fonts,
    zoom = S.zoom,
    pushed = false,
    dropped = nil,
    forward = S.forward,
  }
  if opts.reload then
    previous.doc = nil
  end
  if opts.record ~= false and S.url ~= '' and S.url ~= target then
    previous.pushed = true
    if #S.history >= Browser.MAX_HISTORY then
      previous.dropped = table.remove(S.history, 1)
    end
    S.history[#S.history + 1] = {
      url = S.url,
      title = S.title or '',
      scroll = S.scroll or 0,
      scroll_x = S.scroll_x or 0,
    }
    S.forward = {}
  end
  if job then
    Async.cancel(job)
    job = nil
  end
  Downloads.cancel()
  gen = gen + 1
  local mygen = gen
  Images.cancel()
  cancel_js()
  if Fonts and Fonts.clear then
    Fonts.clear()
  end
  S.doc = nil
  drop_lazy()
  S.url = target
  S.title = ''
  S.loading = true
  S.load_progress = 0
  start_loading_anim()
  S.error = nil
  S.error_url = nil
  S.loading_url = target
  S.scroll = 0
  S.scroll_x = 0
  stop_url_scroll()
  S.menu = false
  S.settings_open = false
  S.diag_open = false
  S.engines_open = false
  S.adblock_open = false
  S.history_open = false
  S.history_scroll = 0
  S.history_scroll_max = 0
  S.bookmarks_open = false
  S.bookmarks_scroll = 0
  S.bookmarks_scroll_max = 0
  S.settings_scroll = 0
  S.adblock_scroll = 0
  S.adblock_scroll_max = 0
  S.engines_scroll = 0
  S.engines_scroll_max = 0
  S.download = nil
  S.share = nil
  S.link_menu = nil
  invalidate()
  LOG.info('page', 'open ' .. target)
  LOG.flush()
  counter = counter + 1
  local temp = 'p' .. tostring(counter % 1000) .. '.tmp'
  remove(temp)
  local function cleanup()
    remove(temp)
  end
  local function fail(why)
    cleanup()
    if mygen ~= gen then
      return
    end
    cancel_js()
    S.doc = nil
    stop_loading_anim()
    S.loading = false
    S.error = why
    S.error_url = target
    S.title = ''
    S.load_progress = 0
    LOG.warn('page', 'failed ' .. target .. ' ' .. tostring(why))
    LOG.flush()
    invalidate()
  end
  local task = Async.spawn(function()
    Async.on_cancel(cleanup)
    local req_headers = { ['Accept'] = NET.ACCEPT }
    if opts.body ~= nil then
      req_headers['Content-Type'] = opts.content_type or 'application/x-www-form-urlencoded'
    end
    local result = Async.await(function(resolve)
      return NET.get(S.ctx, target, {
        headers = req_headers,
        method = opts.method,
        body = opts.body,
        user_agent = ua_for(target),
        user_agent_for = ua_for,
        save = {
          to = 'files',
          name = temp,
          keep = true,
          max_bytes = math.max(Browser.MAX_PAGE_BYTES, Downloads.MAX_BYTES),
        },
        timeout_ms = 30000,
      }, function(body, err, resp_headers, nbytes, status, final_url)
        resolve({ body, err, resp_headers, nbytes, status, final_url })
      end)
    end)
    if Async.cancelled() or mygen ~= gen then
      cleanup()
      return
    end
    local err, resp_headers, final_url = result[2], result[3], result[6]
    local base = final_url or target
    if err then
      if err == 'too_large' and Downloads.should_save(resp_headers) then
        restore_view(previous, base)
        cleanup()
        job = nil
        S.download = { state = 'error', err = 'too_large' }
        LOG.warn('download', 'too large ' .. base)
        LOG.flush()
        invalidate()
        return
      end
      return fail(err)
    end
    local files = S.ctx.files
    local size = 0
    pcall(function()
      size = tonumber(files:size(temp) or 0)
    end)
    if Downloads.should_save(resp_headers) then
      S.download = { state = 'saving', name = Downloads.choose_name(resp_headers, base, {}) }
      invalidate()
      local name, saved = Downloads.save(S.ctx, temp, resp_headers, base, {})
      if Async.cancelled() or mygen ~= gen then
        cleanup()
        return
      end
      cleanup()
      restore_view(previous, base)
      job = nil
      if not name then
        S.download = { state = 'error', err = saved }
        LOG.warn('download', 'failed ' .. base .. ' ' .. tostring(saved))
      else
        S.download = { state = 'done', name = name, size = saved }
        LOG.info('download', 'saved ' .. name .. ' ' .. tostring(saved))
      end
      LOG.flush()
      invalidate()
      if S.doc then
        Images.start()
      end
      return
    end
    if size == 0 then
      return fail('empty')
    end
    if size > Browser.MAX_PAGE_BYTES then
      return fail('too_large')
    end
    previous.doc = nil
    collect_gc()
    advance_progress(30)
    local zoom = Settings.zoom_for(S.settings, URL.host(base))
    local page_fonts = Zoom.fonts(S.ctx, zoom)
    S.zoom = zoom
    S.page_fonts = page_fonts
    local page = nil
    local ran = false
    local charset = Charset.from_headers(resp_headers)
    if not charset then
      pcall(function()
        local head = S.ctx.files:read(temp, 0, math.min(size, 2048))
        charset = Charset.sniff(head)
      end)
    end
    local text_only = text_only_mode(base)
    local stylesheets = nil
    if size <= Browser.MAX_RICH_BYTES and not text_only then
      local sheets_ok, sheets = pcall(fetch_stylesheets, temp, base)
      if not sheets_ok then
        collect_gc()
        LOG.warn('css', 'stylesheet fetch failed: ' .. tostring(sheets))
        sheets = nil
      end
      stylesheets = sheets
      if Async.cancelled() or mygen ~= gen then
        return cleanup()
      end
    end
    advance_progress(35)
    local function release_page()
      release_script_page(page)
      page = nil
      S.js_gate = nil
      S.js_debug = nil
    end
    local scripts_present = not S.js_off and not text_only and has_scripts(temp)
    local scripts = scripts_present and size <= Browser.MAX_JS_PAGE_BYTES
    local script_failed = false
    if scripts then
      local function run_scripts()
        local Doc = Lazy.doc()
        if not Doc then
          return false
        end
        local dom = Doc.build(S.ctx, temp, base, {
          max_nodes = 3500,
          max_text = 131072,
          charset = charset,
        })
        if Async.cancelled() or mygen ~= gen then
          return true
        end
        collect_gc()
        if #Doc.script_nodes(dom) == 0 then
          dom = nil
          collect_gc()
          return true
        end
        if not load_js() then
          dom = nil
          collect_gc()
          return false
        end
        page = prepare_js(dom, base, mygen)
        page.stylesheets = stylesheets
        S.js_page = page
        collect_gc()
        ran = run_page_scripts(page)
        if Async.cancelled() or mygen ~= gen then
          return true
        end
        if ran then
          DOM.release_script_text(dom)
          collect_gc()
          if page and page.dom and page.dom.dirty then
            local serialized = 'd' .. tostring(counter % 1000) .. '.tmp'
            remove(serialized)
            local written = write_dom(serialized, dom)
            if written then
              remove(temp)
              temp = serialized
              page.dom.dirty = false
              charset = nil
            else
              remove(serialized)
              LOG.debug('page', 'dom rewrite write failed')
            end
            collect_gc()
          end
          if page and not page_busy(page) and not (page.dom and page.dom.dirty) then
            release_page()
          end
          dom = nil
          collect_gc()
        else
          release_page()
          dom = nil
          collect_gc()
        end
        return true
      end
      local ok, script_result = pcall(run_scripts)
      if not ok then
        release_page()
        ran = false
        scripts = false
        script_failed = true
        collect_gc()
        LOG.warn('js', 'script path failed: ' .. tostring(script_result))
      elseif Async.cancelled() or mygen ~= gen then
        cleanup()
        return
      elseif script_result == false then
        scripts = false
        collect_gc()
        LOG.debug('js', 'script module unavailable')
      end
    end
    if not page and not S.js_page then
      drop_lazy()
    end
    advance_progress(45)
    if
      not scripts
      and not script_failed
      and not text_only
      and not (scripts_present and size > Browser.MAX_JS_PAGE_BYTES)
      and size <= Browser.MAX_RICH_BYTES
      and needs_rich_layout(temp)
    then
      local rich, rich_err = nil, nil
      local ok, failure = pcall(function()
        local Doc = Lazy.doc()
        local web = Lazy.web()
        local CSSLayout = web and web.css_layout
        if not (Doc and CSSLayout) then
          return
        end
        local dom = Doc.build(S.ctx, temp, base, {
          max_nodes = 3500,
          max_text = 131072,
          keep_nbsp = true,
          charset = charset,
        })
        if Async.cancelled() or mygen ~= gen then
          return
        end
        local desktop = desktop_mode(base)
        local viewport_w = layout_width(base)
        rich = CSSLayout.build(dom, page_fonts or S.fonts, viewport_w, S.height or 800, {
          allow_overflow = desktop,
          max_width = Browser.DESKTOP_MAX_WIDTH,
          stylesheets = stylesheets,
        })
      end)
      if not ok then
        rich = nil
        rich_err = failure
        collect_gc()
        LOG.warn('css', 'rich layout failed: ' .. tostring(failure))
      end
      if Async.cancelled() or mygen ~= gen then
        cleanup()
        return
      end
      if rich then
        cleanup()
        drop_lazy()
        advance_progress(90)
        S.doc = rich
        S.base = base
        S.url = base
        rich.url = base
        S.title = rich.title ~= '' and rich.title or base
        S.load_progress = 100
        stop_loading_anim()
        S.loading = false
        S.error = nil
        S.scroll = math.max(0, math.min(max_scroll(), tonumber(opts.restore) or 0))
        S.scroll_x = math.max(0, math.min(max_scroll_x(), tonumber(opts.restore_x) or 0))
        History.record(S.ctx, base, S.title)
        job = nil
        LOG.info('page', 'ready ' .. base .. ' ' .. #rich.ops .. ' ops')
        LOG.info('page', 'settled ' .. base .. ' 0 rerenders')
        LOG.flush()
        invalidate()
        return
      end
      if rich_err then
        LOG.debug('css', 'falling back to streaming layout')
      end
      drop_lazy()
    end
    if not page and not S.js_page then
      drop_lazy()
    end
    local viewport_w = layout_width(base)
    local layout = Layout.new(page_fonts, { width = viewport_w })
    local progress_lines, progress_ms = 0, -1000
    local function on_progress()
      if Async.cancelled() or mygen ~= gen then
        return
      end
      local n = #layout.lines
      if n <= 0 then
        return
      end
      local ms = 0
      pcall(function()
        ms = tonumber(S.ctx.clock:millis()) or 0
      end)
      if n == progress_lines then
        return
      end
      if n - progress_lines < 48 and ms - progress_ms < 250 then
        return
      end
      local first = progress_lines == 0
      progress_lines, progress_ms = n, ms
      if first then
        collect_gc()
      end
      advance_progress(math.min(88, 38 + math.floor(n / 6)))
      local partial = layout:snapshot()
      partial.url = base
      partial.title = layout.title ~= '' and layout.title or S.title
      S.doc = partial
      S.base = base
      S.url = base
      S.title = partial.title ~= '' and partial.title or base
      LOG.debug('page', 'progress ' .. tostring(n) .. ' lines')
      if first then
        LOG.flush()
      end
      invalidate()
    end
    local progress_cb = on_progress
    if ran and page then
      progress_cb = nil
    end
    local parsed_ok, doc = pcall(Parser.parse, S.ctx, temp, base, layout, {
      max_images = text_only and 0 or 12,
      text_only = text_only,
      adblock = Adblock.enabled(S.settings),
      adblock_settings = S.settings,
      charset = charset,
      stylesheets = stylesheets,
      viewport_h = S.height or 800,
      on_progress = progress_cb,
    })
    if Async.cancelled() or mygen ~= gen then
      cleanup()
      return
    end
    cleanup()
    if not parsed_ok then
      collect_gc()
      LOG.warn('page', 'parse failed: ' .. tostring(doc))
      if #layout.lines == 0 then
        return fail('crash')
      end
      doc = layout:snapshot()
      doc.title = layout.title ~= '' and layout.title or base
      doc.url = base
      doc.partial = true
    end
    if #doc.lines == 0 then
      return fail('empty')
    end
    S.doc = doc
    S.base = base
    S.url = base
    S.title = doc.title ~= '' and doc.title or base
    S.load_progress = 100
    stop_loading_anim()
    S.loading = false
    S.error = nil
    S.scroll = math.max(0, math.min(max_scroll(), tonumber(opts.restore) or 0))
    S.scroll_x = math.max(0, math.min(max_scroll_x(), tonumber(opts.restore_x) or 0))
    History.record(S.ctx, base, S.title)
    if page then
      page.ready = true
      S.js_page = page
      if page.dom.dirty then
        schedule_rerender(page)
      end
    end
    job = nil
    LOG.info('page', 'ready ' .. base .. ' ' .. #doc.lines .. ' lines')
    if page then
      note_settled(page)
      if not page_busy(page) then
        release_script_page(page)
        drop_lazy()
      end
    else
      LOG.info('page', 'settled ' .. base .. ' 0 rerenders')
      LOG.flush()
    end
    invalidate()
    Images.start()
  end, {
    on_error = function(e)
      LOG.error('page', 'task error ' .. tostring(e))
      LOG.flush()
      cleanup()
      cancel_js()
      if mygen == gen then
        job = nil
        S.doc = nil
        stop_loading_anim()
        S.loading = false
        S.load_progress = 0
        S.error = 'crash'
        S.error_url = target
        invalidate()
      end
    end,
  })
  if not task.done then
    job = task
  end
end

local function home_url()
  return (S.settings and S.settings.home) or Browser.HOME
end

local function start_url()
  if S.settings and S.settings.startup == 'last' then
    History.load(S.ctx)
    local entries = History.entries()
    local top = entries and entries[1]
    local last = top and URL.normalize_url(top.url)
    if last then
      return last
    end
  end
  return home_url()
end

function Browser.start()
  Browser.load(start_url(), { record = false })
end

function Browser.home()
  Browser.load(home_url(), { record = true })
end

function Browser.follow(href, download)
  if not href or href == '' then
    return
  end
  if download ~= nil then
    local target = URL.absolute(S.base or S.url or '', href) or href
    Downloads.start(target, { suggested = download })
    return
  end
  Browser.load(href, { record = true })
end

function Browser.back()
  if S.share then
    Browser.close_share()
    return true
  end
  if S.link_menu then
    Browser.close_link_menu()
    return true
  end
  if S.history_open then
    Browser.close_history()
    return true
  end
  if S.bookmarks_open then
    Browser.close_bookmarks()
    return true
  end
  if S.engines_open then
    Browser.close_engines()
    return true
  end
  if S.diag_open then
    Browser.close_diag()
    return true
  end
  if S.adblock_open then
    Browser.close_adblock()
    return true
  end
  if S.settings_open then
    Browser.close_settings()
    return true
  end
  if #S.history == 0 then
    return false
  end
  local entry = table.remove(S.history)
  if S.url ~= '' then
    S.forward[#S.forward + 1] = {
      url = S.url,
      title = S.title or '',
      scroll = S.scroll or 0,
      scroll_x = S.scroll_x or 0,
    }
    if #S.forward > Browser.MAX_HISTORY then
      table.remove(S.forward, 1)
    end
  end
  Browser.load(entry.url, { record = false, restore = entry.scroll, restore_x = entry.scroll_x })
  return true
end

function Browser.forward()
  if #S.forward == 0 then
    return false
  end
  local entry = table.remove(S.forward)
  if S.url ~= '' then
    S.history[#S.history + 1] = {
      url = S.url,
      title = S.title or '',
      scroll = S.scroll or 0,
      scroll_x = S.scroll_x or 0,
    }
  end
  Browser.load(entry.url, { record = false, restore = entry.scroll, restore_x = entry.scroll_x })
  return true
end

function Browser.stop()
  if not S.loading then
    return
  end
  local url = S.loading_url or S.url
  Browser.cancel()
  S.loading = false
  S.load_progress = 0
  S.error = 'stopped'
  S.error_url = url
  S.download = nil
  LOG.info('page', 'stopped ' .. tostring(url))
  LOG.flush()
  invalidate()
end

function Browser.reload()
  local url = S.loading and S.loading_url or S.url
  if S.error and S.error_url then
    url = S.error_url
  end
  if url and url ~= '' then
    Browser.load(url, {
      record = false,
      reload = true,
      restore = S.scroll or 0,
      restore_x = S.scroll_x or 0,
    })
  end
end

function Browser.edit_url()
  local current = S.loading and S.loading_url or S.url
  edit_text(T('browser.address_title'), current, function(value)
    local next_url = URL.normalize_input(value, function(query)
      return Settings.search_url(S.settings, query)
    end)
    if next_url then
      Browser.load(next_url, { record = true })
    end
  end)
end

function Browser.submit_form(field, value)
  local form = field and field.form
  local fields = {}
  if form then
    for _, pair in ipairs(form.hidden or {}) do
      fields[#fields + 1] = pair
    end
    for k, v in pairs(form.defaults or {}) do
      fields[#fields + 1] = { k, v }
    end
  end
  if field and field.name and field.name ~= '' then
    fields[#fields + 1] = { field.name, value }
  end
  local action = (form and form.action) or S.url
  if not action or action == '' then
    return
  end
  local query = URL.query(fields)
  if form and form.method == 'POST' then
    Browser.load(action, { record = true, method = 'POST', body = query })
    return
  end
  local sep = action:find('?', 1, true) and '&' or '?'
  local target = action .. (query ~= '' and (sep .. query) or '')
  Browser.load(target, { record = true })
end

function Browser.edit_field(field)
  edit_text(field.label or T(field.label_key or 'browser.enter_text'), field.value or '', function(value)
    if URL.trim(value) ~= '' then
      Browser.submit_form(field, value)
    end
  end)
end

function Browser.scroll_by(delta)
  if not S.doc then
    return
  end
  S.scroll = math.max(0, math.min(max_scroll(), (S.scroll or 0) + delta))
  invalidate()
end

function Browser.scroll_by_xy(dx, dy)
  if not S.doc then
    return
  end
  local changed = false
  if dx and dx ~= 0 then
    local next_x = math.max(0, math.min(max_scroll_x(), (S.scroll_x or 0) + dx))
    if next_x ~= (S.scroll_x or 0) then
      S.scroll_x = next_x
      changed = true
    end
  end
  if dy and dy ~= 0 then
    local next_y = math.max(0, math.min(max_scroll(), (S.scroll or 0) + dy))
    if next_y ~= (S.scroll or 0) then
      S.scroll = next_y
      changed = true
    end
  end
  if changed then
    invalidate()
  end
end

function Browser.page(direction)
  local step = math.max(120, (S.content_h or 736) - 80)
  Browser.scroll_by(direction * step)
end

function Browser.save_page()
  if S.loading or S.settings_open or not S.doc or not S.url or S.url == '' then
    return
  end
  S.menu = false
  local opts = { default_ext = 'html' }
  if S.title and S.title ~= '' then
    opts.suggested = S.title
  end
  Downloads.start(S.url, opts)
  invalidate()
end

function Browser.dismiss_download()
  if S.download and S.download.state ~= 'saving' then
    S.download = nil
    invalidate()
  end
end

function Browser.cancel_download()
  if S.download and S.download.state == 'saving' then
    Downloads.cancel()
    S.download = { state = 'error', err = 'cancelled' }
    invalidate()
  end
end

function Browser.toggle_menu()
  S.menu = not S.menu
  invalidate()
end

function Browser.close_menu()
  if S.menu then
    S.menu = false
    invalidate()
  end
end

function Browser.js_mode()
  if S.js_off then
    return 'off'
  elseif S.js_step then
    return 'step'
  end
  return 'on'
end

function Browser.set_js_mode(mode)
  local was_off = S.js_off == true
  S.js_off = mode == 'off'
  S.js_step = mode == 'step'
  S.menu = false
  if was_off ~= (S.js_off == true) then
    local url = (S.loading and S.loading_url) or (S.error and S.error_url) or S.url or ''
    if url ~= '' then
      Browser.reload()
    end
  elseif S.js_gate and not S.js_step then
    local resume = S.js_gate
    S.js_gate = nil
    resume()
  end
  invalidate()
end

function Browser.toggle_js_step()
  local mode = Browser.js_mode()
  if mode == 'on' then
    Browser.set_js_mode('step')
  elseif mode == 'step' then
    Browser.set_js_mode('off')
  else
    Browser.set_js_mode('on')
  end
end

local function current_url()
  return (S.loading and S.loading_url) or (S.error and S.error_url) or S.url or ''
end

function Browser.current_host()
  return URL.host(current_url())
end

function Browser.current_zoom()
  return Settings.zoom_for(S.settings, Browser.current_host())
end

function Browser.site_mode()
  return Settings.mode_for(S.settings, Browser.current_host())
end

function Browser.desktop_enabled()
  return Browser.site_mode() == 'desktop'
end

function Browser.text_only_enabled()
  return Browser.site_mode() == 'text'
end

function Browser.cycle_zoom()
  local host = Browser.current_host()
  if not host then
    return
  end
  S.settings = S.settings or Settings.default()
  local next_zoom = Settings.next_zoom(Settings.zoom_for(S.settings, host))
  if not Settings.set_zoom(S.settings, host, next_zoom) then
    return
  end
  Settings.save(S.ctx, S.settings)
  S.menu = false
  Browser.reload()
  invalidate()
end

function Browser.set_site_mode(mode)
  local host = Browser.current_host()
  if not host then
    return
  end
  S.settings = S.settings or Settings.default()
  if not Settings.set_mode(S.settings, host, mode) then
    return
  end
  Settings.save(S.ctx, S.settings)
  S.menu = false
  Browser.reload()
  invalidate()
end

function Browser.toggle_desktop()
  Browser.set_site_mode(Browser.site_mode() == 'desktop' and 'mobile' or 'desktop')
end

function Browser.open_settings()
  S.menu = false
  S.history_open = false
  S.bookmarks_open = false
  S.settings_open = true
  S.diag_open = false
  S.engines_open = false
  S.adblock_open = false
  S.settings_scroll = 0
  S.adblock_scroll = 0
  invalidate()
end

function Browser.open_diag()
  S.settings_open = true
  S.diag_open = true
  S.engines_open = false
  S.adblock_open = false
  S.diag_notice = nil
  invalidate()
end

function Browser.close_diag()
  if S.diag_open then
    S.diag_open = false
    invalidate()
  end
end

function Browser.open_engines()
  S.settings_open = true
  S.engines_open = true
  S.diag_open = false
  S.adblock_open = false
  S.engines_scroll = 0
  S.engines_scroll_max = 0
  invalidate()
end

function Browser.close_engines()
  if S.engines_open then
    S.engines_open = false
    invalidate()
  end
end

function Browser.scroll_engines(delta)
  local limit = S.engines_scroll_max or 0
  S.engines_scroll = math.max(0, math.min(limit, (S.engines_scroll or 0) + delta))
  invalidate()
end

function Browser.add_custom_engine()
  edit_text(T('settings.engine_name'), '', function(name)
    name = URL.trim(name or '')
    if name == '' then
      toast(T('settings.engine_name_invalid'))
      return
    end
    edit_text(T('settings.engine_url'), '', function(raw)
      S.settings = S.settings or Settings.default()
      local ok, err = Settings.add_custom_engine(S.settings, name, raw)
      if not ok then
        if err == 'name' then
          toast(T('settings.engine_name_invalid'))
        elseif err == 'limit' then
          toast(T('settings.engine_limit'))
        elseif err == 'duplicate' then
          toast(T('settings.engine_duplicate'))
        else
          toast(T('settings.engine_url_invalid'))
        end
        return
      end
      Settings.save(S.ctx, S.settings)
      S.engines_scroll = 0
      invalidate()
    end)
  end)
end

function Browser.clear_custom_engines()
  S.settings = S.settings or Settings.default()
  Settings.clear_custom_engines(S.settings)
  Settings.save(S.ctx, S.settings)
  S.engines_scroll = 0
  invalidate()
end

function Browser.open_adblock()
  S.settings_open = true
  S.adblock_open = true
  S.diag_open = false
  S.engines_open = false
  S.adblock_scroll = 0
  invalidate()
end

function Browser.close_adblock()
  if S.adblock_open then
    S.adblock_open = false
    invalidate()
  end
end

function Browser.scroll_settings(delta)
  local limit = S.settings_scroll_max or 0
  S.settings_scroll = math.max(0, math.min(limit, (S.settings_scroll or 0) + delta))
  invalidate()
end

function Browser.scroll_adblock(delta)
  local limit = S.adblock_scroll_max or 0
  S.adblock_scroll = math.max(0, math.min(limit, (S.adblock_scroll or 0) + delta))
  invalidate()
end

function Browser.cycle_theme()
  S.settings = S.settings or Settings.default()
  S.settings.theme = THEME.next(S.settings.theme)
  Settings.save(S.ctx, S.settings)
  invalidate()
end

function Browser.cycle_language()
  S.settings = S.settings or Settings.default()
  local list = I18N.languages
  local at = 1
  for i, entry in ipairs(list) do
    if entry[1] == S.settings.lang then
      at = i
    end
  end
  S.settings.lang = list[at % #list + 1][1]
  Settings.save(S.ctx, S.settings)
  local locale = I18N.locale_of(S.ctx)
  S.t = I18N.new({ setting = S.settings.lang, locale = locale, ctx = S.ctx })
  S.rtl = I18N.rtl_of(S.settings.lang ~= 'auto' and S.settings.lang or locale)
  invalidate()
end

function Browser.cycle_log()
  S.settings = S.settings or Settings.default()
  S.settings.log = LOG.next_level()
  LOG.set_level(S.settings.log)
  LOG.info('log', 'level ' .. S.settings.log)
  LOG.flush()
  Settings.save(S.ctx, S.settings)
  invalidate()
end

function Browser.export_logs()
  local name = LOG.export()
  if name then
    local message = T('diag.exported', { name = name })
    S.diag_notice = message
    toast(message)
  else
    local message = T('diag.export_failed')
    S.diag_notice = message
    toast(message)
  end
  invalidate()
end

function Browser.clear_logs()
  LOG.clear()
  S.diag_notice = T('diag.cleared')
  invalidate()
end

function Browser.clear_http_cache()
  Cache.clear(S.ctx)
  S.diag_notice = T('diag.cache_cleared')
  LOG.info('cache', 'cleared')
  LOG.flush()
  invalidate()
end

function Browser.diag_stats()
  local cache = Cache.stats(S.ctx)
  local images = Images.stats()
  local perf = nil
  if S.ctx and S.ctx.perf and S.ctx.perf.info then
    local ok, info = pcall(function()
      return S.ctx.perf:info()
    end)
    if ok and type(info) == 'table' then
      perf = {
        draw = tonumber(info.draw_us) or 0,
        frames = tonumber(info.draw_frame) or 0,
        images = tonumber(info.image_count) or 0,
      }
    end
  end
  return {
    cache_count = cache.count,
    cache_total = cache.total,
    images = images.count,
    images_max = images.max,
    perf = perf,
  }
end

function Browser.open_history()
  S.menu = false
  S.bookmarks_open = false
  S.settings_open = false
  S.diag_open = false
  S.engines_open = false
  S.adblock_open = false
  S.history_open = true
  S.history_scroll = 0
  S.history_scroll_max = 0
  History.load(S.ctx)
  invalidate()
end

function Browser.close_history()
  if S.history_open then
    S.history_open = false
    invalidate()
  end
end

function Browser.open_history_entry(url)
  if not url or url == '' then
    return
  end
  S.history_open = false
  Browser.load(url, { record = true })
end

function Browser.clear_history()
  History.clear(S.ctx)
  S.history_scroll = 0
  S.history_scroll_max = 0
  invalidate()
end

function Browser.scroll_history(delta)
  local limit = S.history_scroll_max or 0
  S.history_scroll = math.max(0, math.min(limit, (S.history_scroll or 0) + delta))
  invalidate()
end

function Browser.add_bookmark()
  S.menu = false
  local url = S.url or ''
  if S.loading or S.error or not S.doc or url == '' then
    toast(T('bookmarks.unavailable'))
    invalidate()
    return
  end
  local title = S.title ~= '' and S.title or url
  local ok, err = Bookmarks.add(S.ctx, url, title)
  if ok then
    toast(T('bookmarks.added'))
  elseif err == 'exists' then
    toast(T('bookmarks.exists'))
  elseif err == 'limit' then
    toast(T('bookmarks.limit'))
  else
    toast(T('bookmarks.unavailable'))
  end
  invalidate()
end

function Browser.open_bookmarks()
  S.menu = false
  S.history_open = false
  S.settings_open = false
  S.diag_open = false
  S.engines_open = false
  S.adblock_open = false
  S.bookmarks_open = true
  S.bookmarks_scroll = 0
  S.bookmarks_scroll_max = 0
  Bookmarks.load(S.ctx)
  invalidate()
end

function Browser.close_bookmarks()
  if S.bookmarks_open then
    S.bookmarks_open = false
    invalidate()
  end
end

function Browser.open_bookmark_entry(url)
  if not url or url == '' then
    return
  end
  S.bookmarks_open = false
  Browser.load(url, { record = true })
end

function Browser.remove_bookmark(url)
  local ok = Bookmarks.remove(S.ctx, url)
  if ok then
    toast(T('bookmarks.removed'))
  end
  if #Bookmarks.entries() == 0 then
    S.bookmarks_scroll = 0
    S.bookmarks_scroll_max = 0
  end
  invalidate()
end

function Browser.scroll_bookmarks(delta)
  local limit = S.bookmarks_scroll_max or 0
  S.bookmarks_scroll = math.max(0, math.min(limit, (S.bookmarks_scroll or 0) + delta))
  invalidate()
end

local function qr_encode(text)
  local ui = Lazy.ui()
  if ui and ui.qr then
    return ui.qr.encode(text)
  end
  return nil, 'empty'
end

function Browser.open_share()
  local url = current_url()
  local qr, err
  if url ~= '' then
    qr, err = qr_encode(url)
  else
    err = 'empty'
  end
  S.menu = false
  S.share = { url = url, qr = qr, err = err }
  invalidate()
end

function Browser.close_share()
  if S.share then
    S.share = nil
    invalidate()
  end
end

function Browser.open_link_menu(href)
  if not href or href == '' then
    return
  end
  S.menu = false
  S.link_menu = { href = href }
  invalidate()
end

function Browser.close_link_menu()
  if S.link_menu then
    S.link_menu = nil
    invalidate()
  end
end

function Browser.open_link_share(href)
  if not href or href == '' then
    return
  end
  local qr, err = qr_encode(href)
  S.link_menu = nil
  S.menu = false
  S.share = {
    url = href,
    qr = qr,
    err = err,
    title_key = 'share.link_title',
    caption_key = 'share.caption_link',
  }
  invalidate()
end

function Browser.close_settings()
  if S.settings_open then
    S.settings_open = false
    S.diag_open = false
    S.engines_open = false
    S.adblock_open = false
    S.adblock_scroll = 0
    invalidate()
  end
end

function Browser.set_home(url)
  local target = URL.normalize_url(url)
  if not target then
    return
  end
  S.settings = S.settings or Settings.default()
  S.settings.home = target
  Settings.save(S.ctx, S.settings)
  invalidate()
end

function Browser.edit_home()
  local current = (S.settings and S.settings.home) or Settings.DEFAULT_HOME
  edit_text(T('settings.home'), current, function(value)
    if URL.trim(value) == '' then
      Browser.set_home(Settings.DEFAULT_HOME)
      return
    end
    local target = URL.normalize_url(value)
    if target then
      Browser.set_home(target)
    end
  end)
end

function Browser.toggle_startup()
  S.settings = S.settings or Settings.default()
  S.settings.startup = Settings.next_startup(S.settings.startup)
  Settings.save(S.ctx, S.settings)
  invalidate()
end

function Browser.toggle_adblock()
  S.settings = S.settings or Settings.default()
  S.settings.adblock = not Settings.adblock_enabled(S.settings)
  Settings.save(S.ctx, S.settings)
  invalidate()
end

function Browser.set_engine(id)
  S.settings = S.settings or Settings.default()
  if not Settings.engine_by_id(id, S.settings) then
    return
  end
  S.settings.engine = id
  Settings.save(S.ctx, S.settings)
  invalidate()
end

function Browser.edit_adblock_url()
  local current = (S.settings and S.settings.adblock_url) or ''
  edit_text(T('settings.adblock_url'), current, function(value)
    S.settings = S.settings or Settings.default()
    if URL.trim(value) == '' then
      Settings.set_adblock_url(S.settings, '')
      Settings.save(S.ctx, S.settings)
      invalidate()
      return
    end
    if Settings.set_adblock_url(S.settings, value) then
      Settings.save(S.ctx, S.settings)
      invalidate()
    else
      toast(T('settings.adblock_url_invalid'))
    end
  end)
end

local function edit_adblock_entries(title, key, setter)
  local current = table.concat((S.settings and S.settings[key]) or {}, ', ')
  edit_text(title, current, function(value)
    S.settings = S.settings or Settings.default()
    local ok = setter(S.settings, value)
    if ok then
      Settings.save(S.ctx, S.settings)
      invalidate()
    else
      toast(T('settings.adblock_entries_invalid'))
    end
  end)
end

function Browser.edit_adblock_blacklist()
  edit_adblock_entries(T('settings.adblock_blacklist'), 'adblock_blacklist', Settings.set_adblock_blacklist)
end

function Browser.edit_adblock_whitelist()
  edit_adblock_entries(T('settings.adblock_whitelist'), 'adblock_whitelist', Settings.set_adblock_whitelist)
end

function Browser.update_adblock()
  Store.update()
  invalidate()
end

function Browser.clear_adblock()
  Store.clear()
end

function Browser.leave()
  Browser.cancel()
  stop_url_scroll()
  LOG.flush()
end

return Browser
