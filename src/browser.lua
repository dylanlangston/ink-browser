-- Navigation, page loading, JavaScript execution and document lifetime.
local S = dofile('src/state.lua')
local Heap = dofile('src/heap.lua')
local Async = dofile('src/async.lua')
local NET = dofile('src/net.lua')
local URL = dofile('src/url.lua')
local Adblock = dofile('src/adblock.lua')
local Settings = dofile('src/settings.lua')
local Zoom = dofile('src/zoom.lua')
local Stream = dofile('src/stream.lua')
local Layout = dofile('src/layout.lua')
local Parser = dofile('src/html/parser.lua')
local Lazy = dofile('src/lazy.lua')
local History = dofile('src/history.lua')
local Bookmarks = dofile('src/bookmarks.lua')
local Images, Downloads, Store
local DownloadType = dofile('src/download_type.lua')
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
Browser.SCRIPT_HEAP_RESERVE = 400 * 1024
Browser.RICH_HEAP_RESERVE = 360 * 1024
Browser.DESKTOP_WIDTH = 1024
Browser.DESKTOP_MAX_WIDTH = 2048

local job, gen, counter = nil, 0, 0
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
  pcall(function()
    S.ctx.dialog:toast(msg)
  end)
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

local function next_temp(prefix)
  counter = counter + 1
  return prefix .. tostring(counter % 1000) .. '.tmp'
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
    S.ctx.gc:collect()
  end)
end

local function drop_lazy()
  Lazy.clear()
  Images, Downloads, Store, Script = nil, nil, nil, nil
  collect_gc()
end

local function images_module()
  if not Images then
    Images = Lazy.images()
  end
  return Images
end

local function downloads_module()
  if not Downloads then
    Downloads = Lazy.downloads()
  end
  return Downloads
end

local function store_module()
  if not Store then
    Store = Lazy.store()
  end
  return Store
end

function Browser.downloads_module()
  return downloads_module()
end

function Browser.store_module()
  return store_module()
end

local function start_images()
  local doc = S.doc
  if not doc or not doc.images or #doc.images == 0 then
    return
  end
  local mod = images_module()
  if mod then
    mod.start()
    return
  end
  for _, rec in ipairs(doc.images) do
    rec.loading = false
    rec.failed = true
  end
  invalidate()
end

local function release_doc(doc)
  if doc and doc.store and doc.store.remove then
    pcall(doc.store.remove, doc.store)
  end
end

local function next_spill_name()
  counter = counter + 1
  return 'w' .. tostring(counter % 1000) .. '.lay'
end

local function window_covers(lines, scroll, content_h)
  if not lines or #lines == 0 then
    return true
  end
  local first, last = lines[1], lines[#lines]
  local top = tonumber(first.y) or 0
  local bottom = (tonumber(last.y) or 0) + (tonumber(last.h) or 0)
  return scroll + 16 >= top and scroll + content_h <= bottom + 16
end

local function maybe_prefetch()
  local doc = S.doc
  local store = doc and doc.store
  if not store or S.loading or doc.rich or doc.prefetch then
    return
  end
  local total = tonumber(doc.total_lines) or store.line_count or 0
  local stop = doc.window_stop or #(doc.lines or {})
  if stop >= total then
    return
  end
  local start_line = stop + 1
  local stop_line = math.min(total, start_line + (store.window_lines or Layout.WINDOW_LINES) - 1)
  local mygen = gen
  local doc_ref = doc
  Async.spawn(function()
    local lines = store:read_window(start_line, stop_line)
    if mygen == gen and S.doc == doc_ref and lines and #lines > 0 then
      doc_ref.prefetch = { start = start_line, stop = start_line + #lines - 1, lines = lines }
    end
  end)
end

function Browser.ensure_window()
  local doc = S.doc
  if not doc or not doc.store or doc.rich then
    return false
  end
  local lines = doc.lines or {}
  if #lines == 0 then
    return false
  end
  local first = lines[1]
  local scroll = tonumber(S.scroll) or 0
  local content_h = tonumber(S.content_h) or math.max(60, (tonumber(S.h) or 800) - 64)
  if window_covers(lines, scroll, content_h) then
    return false
  end
  local prefetched = doc.prefetch
  if prefetched and prefetched.lines and window_covers(prefetched.lines, scroll, content_h) then
    doc.lines = prefetched.lines
    doc.window_start = prefetched.start
    doc.window_stop = prefetched.stop
    doc.prefetch = nil
    return true
  end
  local total = tonumber(doc.total_lines) or doc.store.line_count or 0
  local loaded, start_line = doc.store:window_for(scroll, total)
  if loaded and #loaded > 0 then
    doc.lines = loaded
    doc.window_start = start_line
    doc.window_stop = start_line + #loaded - 1
    doc.prefetch = nil
    return true
  end
  return false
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

local function finish_scroll(y, x)
  if S.load_scrolled then
    y, x = S.scroll, S.scroll_x
  end
  S.scroll = math.max(0, math.min(max_scroll(), tonumber(y) or 0))
  S.scroll_x = math.max(0, math.min(max_scroll_x(), tonumber(x) or 0))
  S.load_scrolled = false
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

local function heap_reserve(base, size)
  return base + math.min(math.max(0, tonumber(size) or 0) * 6, 512 * 1024)
end

local function script_module()
  if not Script then
    local mod = Lazy.script()
    if mod then
      Script = mod
      Script.bind({
        gen = function()
          return gen
        end,
        next_temp = next_temp,
        collect_gc = collect_gc,
        drop_lazy = drop_lazy,
        invalidate = invalidate,
        remove = remove,
        ua_for = ua_for,
        read_file = read_file,
        max_scroll = max_scroll,
        max_scroll_x = max_scroll_x,
        layout_width = layout_width,
        next_spill = next_spill_name,
        release_doc = release_doc,
        ensure_window = function()
          return Browser.ensure_window()
        end,
        start_images = start_images,
        cancel_images = function()
          if Images then
            Images.cancel()
          end
        end,
      })
    end
  end
  return Script
end

local function release_script_page(page)
  if Script then
    Script.release(page)
  end
end

local function page_busy(page)
  return Script ~= nil and Script.busy(page) or false
end

local function note_settled(page)
  if Script then
    Script.note_settled(page)
  end
end

local function schedule_rerender(page)
  if Script then
    Script.schedule_rerender(page)
  end
end

local function cancel_js()
  if Script then
    Script.cancel()
  end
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
  Browser.ensure_window()
end

local function edit_text(title, text, cb)
  if not S.ctx then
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

function Browser.cancel()
  stop_loading_anim()
  gen = gen + 1
  if job then
    Async.cancel(job)
    job = nil
  end
  if Downloads then
    Downloads.cancel()
  end
  if Store then
    Store.cancel()
  end
  if Images then
    Images.cancel()
  end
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
    release_doc(previous.doc)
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
  if Downloads then
    Downloads.cancel()
  end
  gen = gen + 1
  local mygen = gen
  if Images then
    Images.cancel()
  end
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
  S.load_scrolled = false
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
  local active_layout = nil
  local function cleanup()
    remove(temp)
  end
  local function discard_layout()
    if active_layout and active_layout.store then
      active_layout.store:discard()
      active_layout.store = nil
    end
  end
  local function fail(why)
    cleanup()
    discard_layout()
    release_doc(previous.doc)
    previous.doc = nil
    if mygen ~= gen then
      return
    end
    cancel_js()
    S.doc = nil
    stop_loading_anim()
    S.loading = false
    job = nil
    S.error = why
    S.error_url = target
    S.title = ''
    S.load_progress = 0
    LOG.warn('page', 'failed ' .. target .. ' ' .. tostring(why))
    LOG.flush()
    invalidate()
  end
  local task = Async.spawn(function()
    Async.on_cancel(function()
      cleanup()
      discard_layout()
      release_doc(previous.doc)
      previous.doc = nil
    end)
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
          max_bytes = Browser.MAX_PAGE_BYTES,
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
      if err == 'too_large' and DownloadType.should_save(resp_headers) then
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
    if DownloadType.should_save(resp_headers) then
      local mod = downloads_module()
      S.download = { state = 'saving', name = mod and mod.choose_name(resp_headers, base, {}) or '' }
      invalidate()
      local name, saved = nil, 'io_error'
      if mod then
        name, saved = mod.save(S.ctx, temp, resp_headers, base, {})
      end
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
        start_images()
      end
      return
    end
    if size == 0 then
      return fail('empty')
    end
    if size > Browser.MAX_PAGE_BYTES then
      return fail('too_large')
    end
    release_doc(previous.doc)
    previous.doc = nil
    collect_gc()
    advance_progress(30)
    local zoom = Settings.zoom_for(S.settings, URL.host(base))
    local page_fonts = Zoom.fonts(S.ctx, zoom)
    S.zoom = zoom
    S.page_fonts = page_fonts
    local page = nil
    local script = nil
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
    local css_heap_ok = Heap.allows(S.ctx, 80 * 1024 + math.min(size * 4, 256 * 1024))
    if size <= Browser.MAX_RICH_BYTES and not text_only and css_heap_ok then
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
    if scripts and not Heap.allows(S.ctx, heap_reserve(Browser.SCRIPT_HEAP_RESERVE, size)) then
      scripts = false
      scripts_present = false
      LOG.debug('page', 'scripts skipped heap ' .. tostring(Heap.count(S.ctx)))
    end
    local script_failed = false
    if scripts then
      local function run_scripts()
        script = script_module()
        if not script then
          return false
        end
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
        if not script.load_js() then
          dom = nil
          collect_gc()
          return false
        end
        page = script.prepare(dom, base, mygen)
        page.stylesheets = stylesheets
        S.js_page = page
        collect_gc()
        ran = script.run(page)
        if Async.cancelled() or mygen ~= gen then
          return true
        end
        if ran then
          script.release_dom_text(dom)
          collect_gc()
          if page and page.dom and page.dom.dirty then
            local serialized = 'd' .. tostring(counter % 1000) .. '.tmp'
            remove(serialized)
            local written = script.write_dom(serialized, dom)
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
    local rich_planned = not scripts
      and not script_failed
      and not text_only
      and not (scripts_present and size > Browser.MAX_JS_PAGE_BYTES)
      and size <= Browser.MAX_RICH_BYTES
    if rich_planned and not Heap.allows(S.ctx, heap_reserve(Browser.RICH_HEAP_RESERVE, size)) then
      rich_planned = false
      LOG.debug('page', 'rich skipped heap ' .. tostring(Heap.count(S.ctx)))
    end
    if rich_planned and needs_rich_layout(temp) then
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
      if rich and rich.limited then
        LOG.debug('css', 'rich layout limited, falling back to streaming')
        rich = nil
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
        finish_scroll(opts.restore, opts.restore_x)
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
    local layout = Layout.new(page_fonts, { width = viewport_w, ctx = S.ctx, spill_name = next_spill_name() })
    active_layout = layout
    local progress_lines, progress_ms = 0, -1000
    local function on_progress()
      if Async.cancelled() or mygen ~= gen then
        return
      end
      local n = layout:count()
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
      css_enabled = css_heap_ok,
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
    if layout.store_failed then
      if layout.store then
        layout.store:discard()
      end
      collect_gc()
      local retry_layout = Layout.new(page_fonts, { width = viewport_w })
      local retry_ok, retry_doc = pcall(Parser.parse, S.ctx, temp, base, retry_layout, {
        max_images = text_only and 0 or 12,
        text_only = text_only,
        css_enabled = css_heap_ok,
        adblock = Adblock.enabled(S.settings),
        adblock_settings = S.settings,
        charset = charset,
        stylesheets = stylesheets,
        viewport_h = S.height or 800,
      })
      if retry_ok and retry_doc and (retry_doc.total_lines or #retry_doc.lines) > 0 then
        layout = retry_layout
        doc = retry_doc
        parsed_ok = true
        LOG.warn('page', 'layout spill failed; kept page in memory')
      end
    end
    cleanup()
    if not parsed_ok then
      collect_gc()
      LOG.warn('page', 'parse failed: ' .. tostring(doc))
      if layout:count() == 0 then
        return fail('crash')
      end
      layout:seal()
      doc = layout:snapshot()
      doc.title = layout.title ~= '' and layout.title or base
      doc.url = base
      doc.partial = true
    end
    if (doc.total_lines or #doc.lines) == 0 then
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
    finish_scroll(opts.restore, opts.restore_x)
    Browser.ensure_window()
    History.record(S.ctx, base, S.title)
    if page then
      page.ready = true
      S.js_page = page
      if page.dom.dirty then
        schedule_rerender(page)
      end
    end
    job = nil
    active_layout = nil
    LOG.info('page', 'ready ' .. base .. ' ' .. tostring(doc.total_lines or #doc.lines) .. ' lines')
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
    start_images()
    maybe_prefetch()
  end, {
    on_error = function(e)
      LOG.error('page', 'task error ' .. tostring(e))
      LOG.flush()
      cleanup()
      discard_layout()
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
    local mod = downloads_module()
    if mod then
      mod.start(target, { suggested = download })
    end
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
  local next_scroll = math.max(0, math.min(max_scroll(), (S.scroll or 0) + delta))
  if next_scroll ~= (S.scroll or 0) then
    S.scroll = next_scroll
    S.load_scrolled = S.loading
  end
  Browser.ensure_window()
  maybe_prefetch()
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
    S.load_scrolled = S.loading
    Browser.ensure_window()
    maybe_prefetch()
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
  local mod = downloads_module()
  if mod then
    mod.start(S.url, opts)
  else
    S.download = { state = 'error', err = 'io_error' }
  end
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
    if Downloads then
      Downloads.cancel()
    end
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

function Browser.diag_stats()
  local cache = Cache.stats(S.ctx)
  local images = Images and Images.stats() or { count = 0, max = 6 }
  local perf = nil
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
  return {
    cache_count = cache.count,
    cache_total = cache.total,
    images = images.count,
    images_max = images.max,
    perf = perf,
  }
end

local function actions_module()
  return Lazy.actions()
end

local ACTION_METHODS = {
  'cycle_zoom',
  'set_site_mode',
  'toggle_desktop',
  'open_settings',
  'open_diag',
  'close_diag',
  'open_engines',
  'close_engines',
  'scroll_engines',
  'add_custom_engine',
  'clear_custom_engines',
  'open_adblock',
  'close_adblock',
  'scroll_settings',
  'scroll_adblock',
  'cycle_theme',
  'cycle_language',
  'cycle_log',
  'export_logs',
  'clear_logs',
  'clear_http_cache',
  'open_history',
  'close_history',
  'open_history_entry',
  'clear_history',
  'scroll_history',
  'add_bookmark',
  'open_bookmarks',
  'close_bookmarks',
  'open_bookmark_entry',
  'remove_bookmark',
  'scroll_bookmarks',
  'open_share',
  'close_share',
  'open_link_menu',
  'close_link_menu',
  'open_link_share',
  'close_settings',
  'set_home',
  'edit_home',
  'toggle_startup',
  'toggle_adblock',
  'set_engine',
  'edit_adblock_url',
  'edit_adblock_blacklist',
  'edit_adblock_whitelist',
  'update_adblock',
  'clear_adblock',
}

for _, method in ipairs(ACTION_METHODS) do
  local name = method
  Browser[name] = function(...)
    local mod = actions_module()
    if mod then
      return mod[name](...)
    end
    return nil
  end
end

function Browser.leave()
  Browser.cancel()
  release_doc(S.doc)
  stop_url_scroll()
  LOG.flush()
end

return Browser
