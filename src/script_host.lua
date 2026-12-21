local S = dofile('src/state.lua')
local Async = dofile('src/async.lua')
local NET = dofile('src/net.lua')
local URL = dofile('src/url.lua')
local Adblock = dofile('src/adblock.lua')
local Stream = dofile('src/stream.lua')
local Layout = dofile('src/layout.lua')
local Parser = dofile('src/html/parser.lua')
local Zoom = dofile('src/zoom.lua')
local Lazy = dofile('src/lazy.lua')
local LOG = dofile('src/log.lua')
local Charset = dofile('src/charset.lua')
local Browser = dofile('src/browser.lua')

local Script = {}

local DOM, JSVM, JSV
local env
local schedule_timer
local script_cache

local STREAM_CHUNK = 65536

local function now_ms()
  local ms = 0
  pcall(function()
    ms = tonumber(S.ctx.clock:millis()) or 0
  end)
  return ms
end

local function is_source_space(b)
  return b == 32 or b == 9 or b == 10 or b == 11 or b == 12 or b == 13
end

local function trim_text(text)
  local first = text:find('%S')
  if not first then
    return ''
  end
  local last = #text
  while last >= first and is_source_space(text:byte(last)) do
    last = last - 1
  end
  if first == 1 and last == #text then
    return text
  end
  return text:sub(first, last)
end

local function get_cache()
  if script_cache then
    return script_cache
  end
  local mod = Lazy.bytecode_cache()
  if not mod or type(mod.new) ~= 'function' then
    return nil
  end
  local ok, cache = pcall(mod.new, S.ctx)
  if not ok or type(cache) ~= 'table' then
    LOG.debug('js', 'script cache unavailable ' .. tostring(cache))
    return nil
  end
  script_cache = cache
  return cache
end

local function release_source(src)
  if type(src) == 'table' and src.kind == 'file' and src.name then
    local name = src.name
    src.name = nil
    env.remove(name)
  end
end

local function spill_text_source(text, prefix)
  if type(text) ~= 'string' or text == '' then
    return nil
  end
  local name = env.next_temp(prefix or 's')
  local writer = Stream.writer(S.ctx, name, { chunk = Stream.CHUNK })
  local ok, err = writer:write(text)
  if ok then
    ok, err = writer:close()
  else
    pcall(function()
      writer:close()
    end)
  end
  if not ok then
    env.remove(name)
    return nil
  end
  local size = 0
  pcall(function()
    size = tonumber(S.ctx.files:size(name) or 0)
  end)
  if size ~= #text then
    env.remove(name)
    return nil
  end
  return { kind = 'file', name = name, size = size }
end

local function spill_or_text(text, prefix)
  if type(text) ~= 'string' or text == '' then
    return text
  end
  return spill_text_source(text, prefix) or text
end

local function read_source_chunk(name, offset, len)
  local ok, data = pcall(function()
    return S.ctx.files:read(name, offset, len)
  end)
  if not ok then
    return nil
  end
  return data
end

local function scan_file_source(raw, module)
  local name, size = raw.name, raw.size
  local cache = get_cache()
  local hasher = nil
  if cache then
    local ok, h = pcall(cache.stream_hasher, cache, module == true)
    if ok then
      hasher = h
    end
  end
  local read_fn = function(offset, len)
    return read_source_chunk(name, offset, len)
  end
  local scan, serr = JSVM.scan_source(read_fn, size, {
    chunk = STREAM_CHUNK,
    on_chunk = function(chunk)
      if hasher then
        hasher:update(chunk)
      end
    end,
  })
  if not scan then
    release_source(raw)
    LOG.warn('js', 'script read failed ' .. tostring(serr))
    return nil
  end
  local len = 0
  if scan.first and scan.last and scan.last >= scan.first then
    len = scan.last - scan.first + 1
  end
  local key = nil
  if hasher and len > 0 then
    local ok, k = pcall(hasher.finish, hasher)
    if ok then
      key = k
    end
  end
  raw.first = scan.first or 1
  raw.last = scan.last or 0
  raw.len = len
  raw.key = key
  raw.needs_extra = scan.extra == true
  raw.module = module == true
  raw.url_hit = false
  return raw
end

local function prepare_source(raw, module)
  if type(raw) == 'string' then
    local text = trim_text(raw)
    return { kind = 'text', text = text, len = #text, module = module == true }
  end
  if type(raw) ~= 'table' or raw.kind ~= 'file' or not raw.name then
    return nil
  end
  raw.module = module == true
  local cache = get_cache()
  if cache and raw.url and raw.validator and raw.raw_size then
    local ok, key, len = pcall(cache.lookup_url, cache, raw.url, module == true, raw.validator, raw.raw_size)
    if ok and type(key) == 'string' and type(len) == 'number' and len > 0 then
      raw.key = key
      raw.len = len
      raw.first = 1
      raw.last = len
      raw.needs_extra = false
      raw.url_hit = true
      return raw
    end
  end
  return scan_file_source(raw, module)
end

local function remember_url(cache, key, prepared)
  if cache and key and prepared.url and prepared.validator and cache.remember_url then
    pcall(
      cache.remember_url,
      cache,
      key,
      prepared.url,
      prepared.module,
      prepared.validator,
      prepared.raw_size,
      prepared.len
    )
  end
end

local function compile_prepared(prepared, label)
  local cache = get_cache()
  local key = prepared.key
  if cache and prepared.kind == 'text' then
    local ok, k = pcall(cache.source_key, cache, prepared.text, prepared.module)
    if ok then
      key = k
    end
  end
  if cache and key then
    local ok, chunk, reason = pcall(cache.get_key, cache, key, {
      max_instructions = Browser.MAX_SCRIPT_INSTRUCTIONS,
    })
    if ok and chunk then
      if prepared.url_hit then
        LOG.debug('js', 'script cache meta hit ' .. tostring(label))
      end
      remember_url(cache, key, prepared)
      LOG.debug('js', 'script cache hit ' .. tostring(label))
      return chunk, nil, true
    end
    LOG.debug('js', 'script cache miss ' .. tostring(label) .. ' ' .. tostring(reason))
    if prepared.url_hit then
      prepared.url_hit = false
      if not scan_file_source(prepared, prepared.module) then
        return nil, 'source read failed', false
      end
      key = prepared.key
    end
  end
  local chunk, cerr
  if prepared.kind == 'text' then
    chunk, cerr = JSVM.compile(prepared.text, {
      module = prepared.module,
      max_instructions = Browser.MAX_SCRIPT_INSTRUCTIONS,
    })
  else
    local read_fn = function(offset, len)
      return read_source_chunk(prepared.name, offset, len)
    end
    chunk, cerr = JSVM.compile_stream(read_fn, prepared.size, {
      module = prepared.module,
      first = prepared.first,
      last = prepared.last,
      needs_extra = prepared.needs_extra,
      max_instructions = Browser.MAX_SCRIPT_INSTRUCTIONS,
      chunk = STREAM_CHUNK,
    })
  end
  if chunk then
    if cache and key then
      local ok, stored, reason = pcall(cache.put_key, cache, key, chunk, {
        max_instructions = Browser.MAX_SCRIPT_INSTRUCTIONS,
      })
      if ok and stored then
        remember_url(cache, key, prepared)
        LOG.debug('js', 'script cache store ' .. tostring(label))
      else
        LOG.debug('js', 'script cache store skipped ' .. tostring(label) .. ' ' .. tostring(reason))
      end
    end
    return chunk, nil, false
  end
  return nil, cerr, false
end

local function write_dom(name, dom)
  local writer = Stream.writer(S.ctx, name, { chunk = Stream.CHUNK })
  local since_gc = 0
  local bytes, err = DOM.serialize(dom, function(chunk)
    local ok = writer:write(chunk)
    since_gc = since_gc + #chunk
    if since_gc >= 32768 then
      since_gc = 0
      env.collect_gc()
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
      if not page_busy(page) then
        release_script_page(page)
        env.drop_lazy()
      end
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
    if S.js_page ~= page or page.gen ~= env.gen() or page.cancelled then
      return
    end
    if not page.dom.dirty then
      note_settled(page)
      if not page_busy(page) then
        release_script_page(page)
        env.drop_lazy()
      end
      return
    end
    page.rerenders = page.rerenders + 1
    local rtmp = env.next_temp('r')
    env.collect_gc()
    local rerender_layout = nil
    local ok, result = pcall(function()
      local wrote, werr = write_dom(rtmp, page.dom)
      if not wrote then
        error(werr or 'serialize failed')
      end
      local page_fonts = S.page_fonts or Zoom.fonts(S.ctx, S.zoom)
      rerender_layout = Layout.new(page_fonts, {
        width = env.layout_width(page.base),
        ctx = S.ctx,
        spill_name = env.next_spill and env.next_spill() or nil,
      })
      local doc = Parser.parse(S.ctx, rtmp, page.base, rerender_layout, {
        max_images = 12,
        adblock = Adblock.enabled(S.settings),
        adblock_settings = S.settings,
        stylesheets = page.stylesheets,
        viewport_h = S.height or 800,
      })
      env.remove(rtmp)
      return doc
    end)
    env.remove(rtmp)
    if not ok then
      if rerender_layout and rerender_layout.store then
        rerender_layout.store:discard()
      end
      LOG.warn('js', 'rerender error ' .. tostring(result))
      page.dom.dirty = false
      note_settled(page)
      if not page_busy(page) then
        release_script_page(page)
        env.drop_lazy()
      end
      return
    end
    local doc = result
    if S.js_page ~= page or page.gen ~= env.gen() or page.cancelled then
      return
    end
    page.dom.dirty = false
    env.cancel_images()
    if env.release_doc then
      env.release_doc(S.doc)
    end
    S.doc = doc
    S.base = page.base
    S.url = page.base
    S.title = doc.title ~= '' and doc.title or page.base
    S.scroll = math.min(S.scroll or 0, env.max_scroll())
    S.scroll_x = math.min(S.scroll_x or 0, env.max_scroll_x())
    if env.ensure_window then
      env.ensure_window()
    end
    LOG.debug(
      'page',
      'rerender ' .. tostring(page.rerenders) .. ' ' .. tostring(doc.total_lines or #doc.lines) .. ' lines'
    )
    note_settled(page)
    if not page_busy(page) then
      release_script_page(page)
      env.drop_lazy()
    end
    env.invalidate()
    env.start_images()
  end)
end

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
      if page.cancelled or page.gen ~= env.gen() then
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
        env.drop_lazy()
      end
      env.invalidate()
    end)
    if not ok then
      page.pending_schedules = page.pending_schedules - 1
    end
  end
  schedule_timer = function(pg, timer)
    local delay = math.max(0, tonumber(timer.delay) or 0)
    pcall(S.ctx.after, S.ctx, delay, function()
      if S.js_page ~= pg or pg.gen ~= env.gen() or pg.cancelled then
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
        if not page_busy(pg) then
          release_script_page(pg)
          env.drop_lazy()
        end
        env.invalidate()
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
        env.drop_lazy()
      end
      env.invalidate()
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

local function transcode_file(src, size, charset, prefix)
  local name = Charset.normalize(charset)
  local bom = false
  if name == 'utf-8' and size >= 3 then
    pcall(function()
      local head = S.ctx.files:read(src, 0, 3)
      bom = type(head) == 'string' and head == '\239\187\191'
    end)
  end
  if name == 'utf-8' and not bom then
    return src
  end
  local dst = env.next_temp(prefix or 'c')
  local reader = Stream.reader(S.ctx, src, { chunk = STREAM_CHUNK })
  if bom then
    reader:seek(3)
  end
  local writer = Stream.writer(S.ctx, dst, { chunk = Stream.CHUNK })
  local ok = true
  while true do
    if Async.cancelled() then
      ok = false
      break
    end
    local chunk = reader:read(STREAM_CHUNK)
    if not chunk then
      break
    end
    if name == 'windows-1252' or name == 'iso-8859-1' then
      chunk = Charset.decode(chunk, name)
    end
    if not writer:write(chunk) then
      ok = false
      break
    end
  end
  if ok then
    local closed = writer:close()
    ok = closed == true
  else
    pcall(function()
      writer:close()
    end)
  end
  if not ok then
    env.remove(dst)
    return nil
  end
  local out_size = 0
  pcall(function()
    out_size = tonumber(S.ctx.files:size(dst) or 0)
  end)
  if out_size <= 0 then
    env.remove(dst)
    return nil
  end
  env.remove(src)
  return dst, out_size
end

local function fetch_script(url, page_url)
  if Adblock.enabled(S.settings) and Adblock.match(url, { page_url = page_url, settings = S.settings }) then
    LOG.debug('adblock', 'blocked script ' .. url)
    return nil
  end
  local tmp = env.next_temp('j')
  local result = Async.await(function(resolve)
    return NET.get(S.ctx, url, {
      headers = { ['Accept'] = 'application/javascript,text/javascript,*/*;q=0.5' },
      user_agent = env.ua_for(url),
      user_agent_for = env.ua_for,
      save = { to = 'files', name = tmp, keep = true, max_bytes = Browser.MAX_SCRIPT_BYTES + 1 },
      timeout_ms = 15000,
    }, function(body, err, headers, nbytes, status, final_url)
      resolve({ err = err, nbytes = nbytes, final = final_url, headers = headers })
    end)
  end)
  if Async.cancelled() then
    env.remove(tmp)
    return nil
  end
  if not result or result.err then
    env.remove(tmp)
    LOG.debug('js', 'script fetch failed ' .. url .. ' ' .. tostring(result and result.err))
    return nil
  end
  local size = 0
  pcall(function()
    size = tonumber(S.ctx.files:size(tmp) or 0)
  end)
  if size <= 0 or size > Browser.MAX_SCRIPT_BYTES then
    env.remove(tmp)
    return nil
  end
  local charset = Charset.from_headers(result.headers)
  local normalized = charset and Charset.normalize(charset) or nil
  local source, final_size = tmp, size
  if normalized == 'windows-1252' or normalized == 'iso-8859-1' or normalized == 'utf-8' then
    local converted, converted_size = transcode_file(tmp, size, charset or normalized, 'c')
    if converted ~= tmp then
      if not converted then
        env.remove(tmp)
        return nil
      end
      source, final_size = converted, converted_size
    end
  end
  local etag = NET.header(result.headers, 'etag')
  local modified = NET.header(result.headers, 'last-modified')
  local validator = nil
  if type(etag) == 'string' and etag ~= '' then
    validator = 'e:' .. etag
  end
  if type(modified) == 'string' and modified ~= '' then
    validator = (validator and (validator .. '|') or '') .. 'm:' .. modified
  end
  return {
    kind = 'file',
    name = source,
    size = final_size,
    url = url,
    validator = validator,
    raw_size = size,
  }
end

local function decode_base64(s)
  s = s:gsub('%s+', '')
  local ok, native = pcall(function()
    return S.ctx.base64:decode(s)
  end)
  if ok and type(native) == 'string' then
    return native
  end
  local b64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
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

local function data_uri_source(src, spill_prefix)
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
  local decoded
  if meta:find(';base64', 1, true) then
    decoded = decode_base64(payload)
  else
    decoded = payload
  end
  if decoded ~= nil and spill_prefix then
    return spill_or_text(decoded, spill_prefix)
  end
  return decoded
end

local function inline_script_source(node)
  local text = (DOM.script_text or DOM.text_of)(node)
  local source = spill_or_text(text, 's')
  if DOM.release_script_node then
    DOM.release_script_node(node)
  end
  return source
end

local function run_chunk(page, chunk, label)
  local state = JSVM.start(page.rt, chunk)
  while not state.done do
    if Async.cancelled() or page.gen ~= env.gen() then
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
      if Async.cancelled() or page.gen ~= env.gen() then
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
        env.invalidate()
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
      source = data_uri_source(attrs.src, 'd')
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
      source, label = inline_script_source(node), page.base .. '#module-' .. tostring(index)
      url = label
    end
    if not source then
      return false
    end
    local base = attrs.src and url or page.base
    return load_module(page_ref, mod, url or label, source, label or url or 'module', base)
  end
  load_module = function(page_ref, mod, url, source, label, base)
    if mod.registry[url] or mod.loading[url] then
      release_source(source)
      return true
    end
    if executed >= Browser.MAX_SCRIPTS or total >= Browser.MAX_TOTAL_SCRIPT_BYTES then
      release_source(source)
      LOG.debug('js', 'skip module ' .. tostring(label) .. ' script limit reached')
      return false
    end
    local prepared = prepare_source(source, true)
    if not prepared then
      return false
    end
    if prepared.len == 0 then
      release_source(prepared)
      return false
    end
    if prepared.len > Browser.MAX_SCRIPT_BYTES or total + prepared.len > Browser.MAX_TOTAL_SCRIPT_BYTES then
      LOG.debug('js', 'skip module ' .. tostring(label) .. ' ' .. prepared.len .. ' bytes')
      release_source(prepared)
      return false
    end
    mod.loading[url] = true
    mod.executed = mod.executed + 1
    executed = executed + 1
    total = total + prepared.len
    env.collect_gc()
    local chunk, cerr = compile_prepared(prepared, label)
    release_source(prepared)
    env.collect_gc()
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
      if Async.cancelled() or page.gen ~= env.gen() then
        mod.loading[url] = nil
        return false
      end
      local dep_url = resolve_module(entry.base, spec)
      if dep_url then
        if not mod.registry[dep_url] then
          local dep_source = fetch_script(dep_url, page.base)
          if dep_source then
            if Async.cancelled() or page.gen ~= env.gen() then
              release_source(dep_source)
              mod.loading[url] = nil
              return false
            end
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
    env.collect_gc()
    mod.current_base, mod.current_exports = prev_base, prev_exports
    evaluating[url] = nil
    entry.state = 'done'
    return entry.exports
  end
  for _, node in ipairs(scripts) do
    if Async.cancelled() or page.gen ~= env.gen() then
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
        source = data_uri_source(attrs.src, 'd')
        label = source and 'data:' or nil
        if not source then
          local url = URL.absolute(page.base, attrs.src)
          if url then
            source, label = fetch_script(url, page.base), url
          end
        end
      else
        source, label = inline_script_source(node), page.base
      end
      if source then
        local prepared = prepare_source(source, false)
        if prepared then
          if prepared.len > 0 then
            if
              prepared.len > Browser.MAX_SCRIPT_BYTES
              or total + prepared.len > Browser.MAX_TOTAL_SCRIPT_BYTES
            then
              LOG.debug('js', 'skip script ' .. tostring(label) .. ' ' .. prepared.len .. ' bytes')
            else
              total = total + prepared.len
              executed = executed + 1
              ran = true
              env.collect_gc()
              local chunk, cerr = compile_prepared(prepared, label)
              env.collect_gc()
              release_source(prepared)
              if not chunk then
                LOG.warn('js', 'compile error ' .. tostring(label) .. ' ' .. tostring(cerr))
              else
                run_chunk(page, chunk, label)
                env.collect_gc()
              end
            end
          end
          release_source(prepared)
        end
      end
    end
  end
  if #modules > 0 then
    local mod = module_runtime()
    for i, node in ipairs(modules) do
      if Async.cancelled() or page.gen ~= env.gen() then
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

function Script.bind(e)
  env = e
end

function Script.clear_runtime()
  DOM, JSVM, JSV = nil, nil, nil
  script_cache = nil
end

function Script.release(page)
  release_script_page(page)
end

function Script.release_dom_text(dom)
  if DOM then
    local ok = pcall(DOM.release_script_text, dom)
    return ok
  end
  return nil
end

function Script.cancel()
  release_script_page(S.js_page)
  S.js_gate = nil
  S.js_debug = nil
end

function Script.load_js()
  return load_js()
end

function Script.busy(page)
  return page_busy(page)
end

function Script.note_settled(page)
  return note_settled(page)
end

function Script.schedule_rerender(page)
  return schedule_rerender(page)
end

function Script.prepare(dom, base, page_gen)
  return prepare_js(dom, base, page_gen)
end

function Script.run(page)
  return run_page_scripts(page)
end

function Script.write_dom(name, dom)
  return write_dom(name, dom)
end

return Script
