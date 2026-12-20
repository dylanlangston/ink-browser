-- Navigation, page loading and document lifetime.
local S = dofile('src/state.lua')
local Async = dofile('src/async.lua')
local NET = dofile('src/net.lua')
local URL = dofile('src/url.lua')
local Layout = dofile('src/layout.lua')
local Parser = dofile('src/html/parser.lua')
local Images = dofile('src/images.lua')
local LOG = dofile('src/log.lua')

local Browser = {}

Browser.HOME = 'https://m.wikipedia.com/'
Browser.MAX_PAGE_BYTES = 2097152
Browser.MAX_HISTORY = 50

local job, gen, counter = nil, 0, 0

local function invalidate()
  if S.ctx then
    pcall(S.ctx.invalidate, S.ctx)
  end
end

local function remove(name)
  if name then
    pcall(function()
      S.ctx.files:remove(name)
    end)
  end
end

local function max_scroll()
  if not S.doc then
    return 0
  end
  return math.max(0, S.doc.height - (S.content_h or 692) + 16)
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

function Browser.cancel()
  gen = gen + 1
  if job then
    Async.cancel(job)
    job = nil
  end
  Images.cancel()
end

function Browser.load(url, opts)
  opts = opts or {}
  local target = URL.normalize_input(url)
  if not target then
    return
  end
  if opts.record ~= false and S.url ~= '' and S.url ~= target then
    S.history[#S.history + 1] = {
      url = S.url,
      title = S.title or '',
      scroll = S.scroll or 0,
    }
    if #S.history > Browser.MAX_HISTORY then
      table.remove(S.history, 1)
    end
  end
  if job then
    Async.cancel(job)
    job = nil
  end
  gen = gen + 1
  local mygen = gen
  Images.cancel()
  S.doc = nil
  S.url = target
  S.title = ''
  S.loading = true
  S.error = nil
  S.error_url = nil
  S.loading_url = target
  S.scroll = 0
  invalidate()
  LOG.info('page', 'open ' .. target)
  counter = counter + 1
  local temp = 'p' .. tostring(counter % 1000) .. '.tmp'
  local function cleanup()
    remove(temp)
  end
  local function fail(why)
    cleanup()
    if mygen ~= gen then
      return
    end
    S.loading = false
    S.error = why
    S.error_url = target
    S.title = ''
    LOG.warn('page', 'failed ' .. target .. ' ' .. tostring(why))
    LOG.flush()
    invalidate()
  end
  local task = Async.spawn(function()
    Async.on_cancel(cleanup)
    local result = Async.await(function(resolve)
      return NET.get(S.ctx, target, {
        headers = { ['Accept'] = NET.ACCEPT },
        save = { to = 'files', name = temp, keep = true, max_bytes = Browser.MAX_PAGE_BYTES },
        timeout_ms = 30000,
      }, function(body, err, headers, nbytes, status, final_url)
        resolve({ body, err, headers, nbytes, status, final_url })
      end)
    end)
    if Async.cancelled() or mygen ~= gen then
      cleanup()
      return
    end
    local err, headers, final_url = result[2], result[3], result[6]
    if err then
      return fail(err)
    end
    local base = final_url or target
    local ctype = (NET.header(headers, 'content-type') or ''):lower()
    if ctype:match('^image/') or ctype:find('pdf', 1, true) or ctype:find('octet%-stream', 1, true) then
      return fail('not_html')
    end
    local files = S.ctx.files
    local size = 0
    pcall(function()
      size = tonumber(files:size(temp) or 0)
    end)
    if size == 0 then
      return fail('empty')
    end
    local layout = Layout.new(S.fonts, { width = S.width or 480 })
    local doc = Parser.parse(S.ctx, temp, base, layout, { max_images = 12 })
    if Async.cancelled() or mygen ~= gen then
      cleanup()
      return
    end
    cleanup()
    if #doc.lines == 0 then
      return fail('empty')
    end
    S.doc = doc
    S.base = base
    S.url = base
    S.title = doc.title ~= '' and doc.title or base
    S.loading = false
    S.error = nil
    S.scroll = math.max(0, math.min(max_scroll(), tonumber(opts.restore) or 0))
    job = nil
    LOG.info('page', 'ready ' .. base .. ' ' .. #doc.lines .. ' lines')
    LOG.flush()
    invalidate()
    Images.start()
  end, {
    on_error = function(e)
      LOG.error('page', 'task error ' .. tostring(e))
      cleanup()
      if mygen == gen then
        job = nil
        S.loading = false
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

function Browser.start()
  Browser.load(Browser.HOME, { record = false })
end

function Browser.follow(href)
  if href and href ~= '' then
    Browser.load(href, { record = true })
  end
end

function Browser.back()
  if #S.history == 0 then
    return false
  end
  local entry = table.remove(S.history)
  Browser.load(entry.url, { record = false, restore = entry.scroll })
  return true
end

function Browser.reload()
  local url = S.loading and S.loading_url or S.url
  if S.error and S.error_url then
    url = S.error_url
  end
  if url and url ~= '' then
    Browser.load(url, { record = false, restore = S.scroll or 0 })
  end
end

function Browser.edit_url()
  edit_text('Open address or search', S.url, function(value)
    local next_url = URL.normalize_input(value)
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
  local sep = action:find('?', 1, true) and '&' or '?'
  local target = action .. (query ~= '' and (sep .. query) or '')
  Browser.load(target, { record = true })
end

function Browser.edit_field(field)
  edit_text(field.label or 'Enter text', field.value or '', function(value)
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

function Browser.page(direction)
  local step = math.max(120, (S.content_h or 692) - 80)
  Browser.scroll_by(direction * step)
end

function Browser.percent()
  if not S.doc then
    return 0
  end
  local max = max_scroll()
  if max <= 0 then
    return 100
  end
  return math.floor((S.scroll or 0) * 100 / max)
end

function Browser.leave()
  Browser.cancel()
  LOG.flush()
end

return Browser
