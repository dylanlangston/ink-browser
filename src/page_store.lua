local Stream = dofile('src/stream.lua')
local Layout = dofile('src/layout.lua')
local Async = dofile('src/async.lua')

local PageStore = {}

PageStore.CHECKPOINT_EVERY = 64

local function put_s(out, s)
  s = tostring(s or '')
  out[#out + 1] = 's' .. #s .. ':' .. s
end

local function put_n(out, n)
  out[#out + 1] = 'n' .. tostring(tonumber(n) or 0) .. ';'
end

local function put_b(out, v)
  out[#out + 1] = v and 't' or 'f'
end

local function put_opt_s(out, s)
  if s == nil then
    out[#out + 1] = 'z'
  else
    put_s(out, s)
  end
end

local function put_opt_n(out, n)
  if n == nil then
    out[#out + 1] = 'z'
  else
    put_n(out, n)
  end
end

local function get_s(rec, pos)
  if rec:sub(pos, pos) ~= 's' then
    error('bad string tag')
  end
  pos = pos + 1
  local colon = rec:find(':', pos, true)
  if not colon then
    error('bad string length')
  end
  local len = tonumber(rec:sub(pos, colon - 1))
  if not len or len < 0 then
    error('bad string size')
  end
  return rec:sub(colon + 1, colon + len), colon + len + 1
end

local function get_n(rec, pos)
  if rec:sub(pos, pos) ~= 'n' then
    error('bad number tag')
  end
  pos = pos + 1
  local semi = rec:find(';', pos, true)
  if not semi then
    error('bad number end')
  end
  return tonumber(rec:sub(pos, semi - 1)) or 0, semi + 1
end

local function get_b(rec, pos)
  local c = rec:sub(pos, pos)
  if c ~= 't' and c ~= 'f' then
    error('bad bool tag')
  end
  return c == 't', pos + 1
end

local function get_opt_s(rec, pos)
  local c = rec:sub(pos, pos)
  if c == 'z' then
    return nil, pos + 1
  end
  return get_s(rec, pos)
end

local function get_opt_n(rec, pos)
  local c = rec:sub(pos, pos)
  if c == 'z' then
    return nil, pos + 1
  end
  return get_n(rec, pos)
end

local function put_font(out, layout, font)
  if font == nil then
    out[#out + 1] = 'Z'
  elseif type(font) == 'string' then
    out[#out + 1] = 'S'
    put_s(out, font)
  else
    out[#out + 1] = 'F'
    put_n(out, layout:font_ref(font))
  end
end

local function get_font(rec, pos, font_refs)
  local c = rec:sub(pos, pos)
  if c == 'Z' then
    return nil, pos + 1
  elseif c == 'S' then
    return get_s(rec, pos + 1)
  elseif c == 'F' then
    local id
    id, pos = get_n(rec, pos + 1)
    return font_refs[id], pos
  end
  error('bad font tag')
end

local function form_id(self, form)
  if not form then
    return 0
  end
  local id = form._lid
  if not id then
    self.forms[#self.forms + 1] = form
    id = #self.forms
    form._lid = id
  end
  return id
end

local function put_submit(self, out, submit)
  if not submit then
    out[#out + 1] = 'z'
    return
  end
  out[#out + 1] = 'o'
  put_n(out, form_id(self, submit.form))
  put_opt_s(out, submit.name)
  put_opt_s(out, submit.value)
end

local function get_submit(self, rec, pos)
  if rec:sub(pos, pos) == 'z' then
    return nil, pos + 1
  end
  if rec:sub(pos, pos) ~= 'o' then
    error('bad submit tag')
  end
  pos = pos + 1
  local id, name, value
  id, pos = get_n(rec, pos)
  name, pos = get_opt_s(rec, pos)
  value, pos = get_opt_s(rec, pos)
  return { form = id > 0 and self.forms[id] or nil, name = name, value = value }, pos
end

local function put_links(self, out, links)
  if not links then
    out[#out + 1] = 'z'
    return
  end
  out[#out + 1] = 'l'
  put_n(out, #links)
  for _, link in ipairs(links) do
    put_n(out, link.x or 0)
    put_n(out, link.w or 0)
    put_opt_s(out, link.href)
    put_opt_s(out, link.download)
    put_submit(self, out, link.submit)
    put_b(out, link.underline ~= false)
  end
end

local function get_links(self, rec, pos)
  if rec:sub(pos, pos) == 'z' then
    return nil, pos + 1
  end
  if rec:sub(pos, pos) ~= 'l' then
    error('bad links tag')
  end
  pos = pos + 1
  local count, links = nil, {}
  count, pos = get_n(rec, pos)
  for i = 1, count do
    local x, w, href, download, submit, underline
    x, pos = get_n(rec, pos)
    w, pos = get_n(rec, pos)
    href, pos = get_opt_s(rec, pos)
    download, pos = get_opt_s(rec, pos)
    submit, pos = get_submit(self, rec, pos)
    underline, pos = get_b(rec, pos)
    links[i] = Layout.make_link(x, w, href, download, submit, underline)
  end
  return links, pos
end

local function put_runs(out, layout, runs)
  if not runs then
    out[#out + 1] = 'z'
    return
  end
  out[#out + 1] = 'r'
  put_n(out, #runs)
  for _, run in ipairs(runs) do
    put_s(out, run.text)
    put_font(out, layout, run.font)
    put_n(out, run.dx or 0)
    put_n(out, run.w or 0)
  end
end

local function get_runs(rec, pos, layout, font_refs)
  if rec:sub(pos, pos) == 'z' then
    return nil, pos + 1
  end
  if rec:sub(pos, pos) ~= 'r' then
    error('bad runs tag')
  end
  pos = pos + 1
  local count, runs = nil, {}
  count, pos = get_n(rec, pos)
  for i = 1, count do
    local text, font, dx, w
    text, pos = get_s(rec, pos)
    font, pos = get_font(rec, pos, font_refs)
    dx, pos = get_n(rec, pos)
    w, pos = get_n(rec, pos)
    runs[i] = { text = text, font = font, dx = dx, w = w }
  end
  return runs, pos
end

local function put_box(out, box, fallback_x, fallback_y, fallback_w, fallback_h)
  box = box or {}
  put_n(out, box.x or fallback_x or 0)
  put_n(out, box.y or fallback_y or 0)
  put_n(out, box.w or fallback_w or 0)
  put_n(out, box.h or fallback_h or 0)
end

local function get_box(rec, pos)
  local x, y, w, h
  x, pos = get_n(rec, pos)
  y, pos = get_n(rec, pos)
  w, pos = get_n(rec, pos)
  h, pos = get_n(rec, pos)
  return { x = x, y = y, w = w, h = h }, pos
end

local function encode_line(line, self, layout)
  local out = {}
  local kind = line.kind
  if kind == 'text' then
    out[1] = 't'
    put_s(out, line.text)
    put_n(out, line.x)
    put_n(out, line.w)
    put_n(out, line.y)
    put_n(out, line.h)
    put_font(out, layout, line.font)
    put_n(out, line.line_height or 0)
    put_opt_n(out, line.bg)
    put_links(self, out, line.links)
    put_runs(out, layout, line.runs)
  elseif kind == 'image' then
    out[1] = 'i'
    put_n(out, line.x)
    put_n(out, line.w)
    put_n(out, line.y)
    put_n(out, line.h)
    put_opt_n(out, line.bg)
    put_n(out, line.rec and line.rec.index or 0)
  elseif kind == 'field' then
    local field = line.field or {}
    out[1] = 'f'
    put_n(out, line.x)
    put_n(out, line.w)
    put_n(out, line.y)
    put_n(out, line.h)
    put_opt_n(out, line.bg)
    put_opt_s(out, field.name)
    put_opt_s(out, field.label)
    put_opt_s(out, field.label_key)
    put_opt_s(out, field.value)
    put_n(out, form_id(self, field.form))
    put_box(out, field.box, line.x, line.y, line.w, math.max(0, (line.h or 0) - 12))
  elseif kind == 'button' then
    local rec = line.button or line.rec or {}
    out[1] = 'b'
    put_n(out, line.x)
    put_n(out, line.w)
    put_n(out, line.y)
    put_n(out, line.h)
    put_opt_n(out, line.bg)
    put_s(out, rec.label or '')
    put_opt_s(out, rec.href)
    put_opt_s(out, rec.download)
    put_submit(self, out, rec.submit)
    put_box(out, rec.box, line.x, line.y, line.w, line.h)
  elseif kind == 'placeholder' then
    local rec = line.rec or {}
    out[1] = 'p'
    put_n(out, line.x)
    put_n(out, line.w)
    put_n(out, line.y)
    put_n(out, line.h)
    put_opt_n(out, line.bg)
    put_opt_s(out, rec.text)
    put_opt_s(out, rec.key)
    put_opt_s(out, rec.source)
    put_box(out, rec.box, line.x, line.y, line.w, line.h)
  elseif kind == 'rule' then
    out[1] = 'r'
    put_n(out, line.x)
    put_n(out, line.w)
    put_n(out, line.y)
    put_n(out, line.h)
    put_opt_n(out, line.bg)
  else
    error('unknown line kind ' .. tostring(kind))
  end
  return table.concat(out)
end

local function decode_line(rec, self)
  local kind = rec:sub(1, 1)
  local pos = 2
  if kind == 't' then
    local text, x, w, y, h, font, lh, bg, links, runs
    text, pos = get_s(rec, pos)
    x, pos = get_n(rec, pos)
    w, pos = get_n(rec, pos)
    y, pos = get_n(rec, pos)
    h, pos = get_n(rec, pos)
    font, pos = get_font(rec, pos, self.font_refs)
    lh, pos = get_n(rec, pos)
    bg, pos = get_opt_n(rec, pos)
    links, pos = get_links(self, rec, pos)
    runs, pos = get_runs(rec, pos, self, self.font_refs)
    return Layout.make_text_line(text, x, w, y, h, font, lh, links, runs, bg)
  elseif kind == 'i' then
    local x, w, y, h, bg, index
    x, pos = get_n(rec, pos)
    w, pos = get_n(rec, pos)
    y, pos = get_n(rec, pos)
    h, pos = get_n(rec, pos)
    bg, pos = get_opt_n(rec, pos)
    index, pos = get_n(rec, pos)
    local image = self.images[index]
    if not image then
      image = { url = '', alt = '', box = { x = x, y = y, w = w, h = math.max(0, h - 12) } }
    end
    return Layout.make_line('image', nil, x, w, y, h, nil, nil, nil, nil, nil, bg, image)
  elseif kind == 'f' then
    local x, w, y, h, bg, name, label, label_key, value, fid, box
    x, pos = get_n(rec, pos)
    w, pos = get_n(rec, pos)
    y, pos = get_n(rec, pos)
    h, pos = get_n(rec, pos)
    bg, pos = get_opt_n(rec, pos)
    name, pos = get_opt_s(rec, pos)
    label, pos = get_opt_s(rec, pos)
    label_key, pos = get_opt_s(rec, pos)
    value, pos = get_opt_s(rec, pos)
    fid, pos = get_n(rec, pos)
    box, pos = get_box(rec, pos)
    local field = {
      name = name,
      label = label,
      label_key = label_key,
      value = value or '',
      form = fid > 0 and self.forms[fid] or nil,
      box = box,
    }
    return Layout.make_line('field', nil, x, w, y, h, nil, nil, nil, nil, nil, bg, nil, field)
  elseif kind == 'b' then
    local x, w, y, h, bg, label, href, download, submit, box
    x, pos = get_n(rec, pos)
    w, pos = get_n(rec, pos)
    y, pos = get_n(rec, pos)
    h, pos = get_n(rec, pos)
    bg, pos = get_opt_n(rec, pos)
    label, pos = get_s(rec, pos)
    href, pos = get_opt_s(rec, pos)
    download, pos = get_opt_s(rec, pos)
    submit, pos = get_submit(self, rec, pos)
    box, pos = get_box(rec, pos)
    local button = { label = label, href = href, download = download, submit = submit, box = box }
    return Layout.make_line('button', nil, x, w, y, h, nil, nil, nil, nil, nil, bg, button, nil, button)
  elseif kind == 'p' then
    local x, w, y, h, bg, text, key, source, box
    x, pos = get_n(rec, pos)
    w, pos = get_n(rec, pos)
    y, pos = get_n(rec, pos)
    h, pos = get_n(rec, pos)
    bg, pos = get_opt_n(rec, pos)
    text, pos = get_opt_s(rec, pos)
    key, pos = get_opt_s(rec, pos)
    source, pos = get_opt_s(rec, pos)
    box, pos = get_box(rec, pos)
    local item = { text = text, key = key, source = source, box = box }
    return Layout.make_line('placeholder', nil, x, w, y, h, nil, nil, nil, nil, nil, bg, item)
  elseif kind == 'r' then
    local x, w, y, h, bg
    x, pos = get_n(rec, pos)
    w, pos = get_n(rec, pos)
    y, pos = get_n(rec, pos)
    h, pos = get_n(rec, pos)
    bg, pos = get_opt_n(rec, pos)
    return Layout.make_line('rule', nil, x, w, y, h, nil, nil, nil, nil, nil, bg)
  end
  error('bad line kind')
end

local Framer = {}
Framer.__index = Framer

local function framer(reader)
  return setmetatable({ reader = reader, buf = '', pos = 1, eof = false }, Framer)
end

function Framer:fill()
  if self.pos <= #self.buf then
    return true
  end
  if self.eof then
    return false
  end
  local chunk = self.reader:read(32768)
  if not chunk or chunk == '' then
    self.eof = true
    return false
  end
  self.buf, self.pos = chunk, 1
  return true
end

function Framer:read_line()
  local parts = {}
  while true do
    if self.pos > #self.buf then
      if not self:fill() then
        return nil
      end
    end
    local nl = self.buf:find('\n', self.pos, true)
    if nl then
      parts[#parts + 1] = self.buf:sub(self.pos, nl - 1)
      self.pos = nl + 1
      return table.concat(parts)
    end
    parts[#parts + 1] = self.buf:sub(self.pos)
    self.pos = #self.buf + 1
  end
end

function Framer:read_bytes(n)
  local parts, got = {}, 0
  while got < n do
    if self.pos > #self.buf then
      if not self:fill() then
        return nil
      end
    end
    local take = math.min(n - got, #self.buf - self.pos + 1)
    parts[#parts + 1] = self.buf:sub(self.pos, self.pos + take - 1)
    self.pos = self.pos + take
    got = got + take
  end
  return table.concat(parts)
end

function PageStore.new(ctx, name, layout, opts)
  if not (ctx and ctx.files and type(name) == 'string' and name ~= '') then
    return nil
  end
  opts = opts or {}
  local writer = Stream.writer(ctx, name, { chunk = Stream.CHUNK })
  if not writer then
    return nil
  end
  local store = {
    ctx = ctx,
    name = name,
    writer = writer,
    closed = false,
    removed = false,
    bytes = 0,
    line_count = 0,
    checkpoints = {},
    forms = layout.forms,
    images = layout.images,
    font_refs = layout.font_refs,
    window_lines = math.max(1, tonumber(opts.window_lines) or Layout.WINDOW_LINES),
    overscan_px = math.max(0, tonumber(opts.overscan_px) or Layout.OVERSCAN_PX),
  }
  return setmetatable(store, { __index = PageStore })
end

function PageStore:append(line, layout)
  if self.closed or self.removed or not self.writer then
    return false
  end
  local line_no = self.line_count + 1
  if (line_no - 1) % PageStore.CHECKPOINT_EVERY == 0 then
    self.checkpoints[#self.checkpoints + 1] = {
      line = line_no,
      offset = self.bytes,
      y = tonumber(line.y) or 0,
    }
  end
  local ok, rec = pcall(encode_line, line, self, layout)
  if not ok or type(rec) ~= 'string' then
    return false
  end
  local framed = tostring(#rec) .. '\n' .. rec
  local wrote = self.writer:write(framed)
  if not wrote then
    return false
  end
  self.bytes = self.bytes + #framed
  self.line_count = line_no
  return true
end

function PageStore:flush()
  if self.closed or self.removed or not self.writer then
    return true
  end
  return self.writer:flush() ~= nil
end

function PageStore:finish()
  if self.closed then
    return not self.removed
  end
  local ok = false
  if self.writer then
    ok = self.writer:close() ~= nil
    self.writer = nil
  end
  self.closed = true
  if not ok then
    self:remove()
    return false
  end
  return true
end

function PageStore:discard()
  self.writer = nil
  self:remove()
end

function PageStore:remove()
  if self.removed then
    return
  end
  self.removed = true
  self.writer = nil
  self.closed = true
  if self.ctx and self.ctx.files and self.name then
    pcall(function()
      self.ctx.files:remove(self.name)
    end)
  end
end

function PageStore:find_line_for_y(y)
  local list = self.checkpoints
  if #list == 0 then
    return 1
  end
  y = tonumber(y) or 0
  local lo, hi = 1, #list
  while lo < hi do
    local mid = math.floor((lo + hi + 1) / 2)
    if (list[mid].y or 0) <= y then
      lo = mid
    else
      hi = mid - 1
    end
  end
  if (list[lo].y or 0) > y then
    return 1
  end
  return tonumber(list[lo].line) or 1
end

function PageStore:read_window(start_line, stop_line)
  if self.removed then
    return {}
  end
  if not self.closed then
    self:flush()
  end
  local total = self.line_count
  start_line = math.max(1, math.floor(tonumber(start_line) or 1))
  stop_line = math.min(total, math.floor(tonumber(stop_line) or total))
  if start_line > stop_line or total <= 0 then
    return {}
  end
  local cp = { line = 1, offset = 0 }
  local list = self.checkpoints
  local lo, hi = 1, #list
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    if (list[mid].line or 0) <= start_line then
      cp = list[mid]
      lo = mid + 1
    else
      hi = mid - 1
    end
  end
  local reader = Stream.reader(self.ctx, self.name, { chunk = Stream.CHUNK })
  reader:seek(cp.offset or 0)
  local f = framer(reader)
  local line_no = cp.line or 1
  local out = {}
  while line_no <= stop_line do
    local len_line = f:read_line()
    if not len_line then
      break
    end
    local len = tonumber(len_line)
    if not len or len < 0 or len > 1048576 then
      break
    end
    local rec = f:read_bytes(len)
    if not rec then
      break
    end
    if line_no % 16 == 0 then
      Async.checkpoint()
    end
    if line_no >= start_line then
      local ok, line = pcall(decode_line, rec, self)
      if not ok or not line then
        break
      end
      out[#out + 1] = line
    end
    line_no = line_no + 1
  end
  return out
end

function PageStore:window_for(scroll, total_lines)
  local total = math.max(0, tonumber(total_lines) or self.line_count)
  if total <= 0 then
    return {}, 1, 0
  end
  local target = math.max(0, (tonumber(scroll) or 0) - (self.overscan_px or 0))
  local start_line = math.max(1, math.min(total, self:find_line_for_y(target)))
  local stop_line = math.min(total, start_line + (self.window_lines or Layout.WINDOW_LINES) - 1)
  if stop_line - start_line + 1 < self.window_lines and start_line > 1 then
    start_line = math.max(1, stop_line - self.window_lines + 1)
  end
  return self:read_window(start_line, stop_line), start_line, stop_line
end

return PageStore
