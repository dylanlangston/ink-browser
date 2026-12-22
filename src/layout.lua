-- Reflowing text layout into positioned lines, link spans and image boxes.
local Text = dofile('src/ui/text.lua')
local Fonts = dofile('src/fonts.lua')
local Lazy = dofile('src/lazy.lua')

local Layout = {}
Layout.__index = Layout

local MARGIN = 16
local LINE_GAP = 6
local SMALL_GAP = 4
local LARGE_GAP = 6
local MAX_IMAGE_W = 400
local MAX_IMAGE_H = 280
Layout.WINDOW_LINES = 120
Layout.OVERSCAN_PX = 360

local LINE_FIELDS = {
  'kind',
  'text',
  'x',
  'w',
  'y',
  'h',
  'font',
  'line_height',
  'links',
  'runs',
  'block',
  'bg',
  'rec',
  'field',
  'button',
}
local LINK_FIELDS = { 'x', 'w', 'href' }

local function field_meta(names)
  local index = {}
  for i, name in ipairs(names) do
    index[name] = i
  end
  return {
    __index = function(t, key)
      local i = index[key]
      if i then
        return rawget(t, i)
      end
    end,
    __newindex = function(t, key, value)
      local i = index[key]
      if i then
        rawset(t, i, value)
      else
        rawset(t, key, value)
      end
    end,
  }
end

local LINE_MT = field_meta(LINE_FIELDS)
local LINK_MT = field_meta(LINK_FIELDS)
local TEXT_FIELDS = { 'text', 'x', 'w', 'y', 'h', 'font', 'line_height' }
local TEXT_INDEX = {}
for i, name in ipairs(TEXT_FIELDS) do
  TEXT_INDEX[name] = i
end
local TEXT_MT = {
  __index = function(t, key)
    if key == 'kind' then
      return 'text'
    end
    local i = TEXT_INDEX[key]
    if i then
      return rawget(t, i)
    end
    return rawget(t, key)
  end,
  __newindex = function(t, key, value)
    local i = TEXT_INDEX[key]
    if i then
      rawset(t, i, value)
    else
      rawset(t, key, value)
    end
  end,
}

local function make_text_line(text, x, w, y, h, font, line_height, links, runs, bg)
  local line = setmetatable({ text, x, w, y, h, font, line_height }, TEXT_MT)
  if links then
    rawset(line, 'links', links)
  end
  if runs then
    rawset(line, 'runs', runs)
  end
  if bg then
    rawset(line, 'bg', bg)
  end
  return line
end

local function make_line(
  kind,
  text,
  x,
  w,
  y,
  h,
  font,
  line_height,
  links,
  runs,
  block,
  bg,
  rec,
  field,
  button
)
  return setmetatable({
    kind,
    text,
    x,
    w,
    y,
    h,
    font,
    line_height,
    links,
    runs,
    block,
    bg,
    rec,
    field,
    button,
  }, LINE_MT)
end

local function make_link(x, w, href, download, submit, underline)
  local link = setmetatable({ x, w, href }, LINK_MT)
  if download ~= nil then
    rawset(link, 'download', download)
  end
  if submit ~= nil then
    rawset(link, 'submit', submit)
  end
  if underline == false then
    rawset(link, 'underline', false)
  end
  return link
end

local BEFORE = {
  p = 8,
  h1 = 18,
  h2 = 16,
  h3 = 12,
  h4 = 10,
  h5 = 10,
  h6 = 10,
  li = 4,
  pre = 10,
  tr = 4,
  field = 6,
}

local function default_font(kind)
  if kind == 'h1' or kind == 'h2' then
    return 'large'
  elseif kind == 'pre' or kind == 'small' then
    return 'small'
  end
  return 'medium'
end

function Layout.new(fonts, opts)
  opts = opts or {}
  local screen_w = opts.width or 480
  local ctx = opts.ctx
  local spill_name = nil
  if ctx and ctx.files and type(opts.spill_name) == 'string' and opts.spill_name ~= '' then
    spill_name = opts.spill_name
  end
  local L = setmetatable({
    fonts = fonts,
    screen_w = screen_w,
    margin = opts.margin or MARGIN,
    inner = screen_w - 2 * (opts.margin or MARGIN),
    ctx = ctx,
    spill_name = spill_name,
    window_lines = math.max(1, tonumber(opts.window_lines) or Layout.WINDOW_LINES),
    overscan_px = math.max(0, tonumber(opts.overscan_px) or Layout.OVERSCAN_PX),
    lines = {},
    images = {},
    forms = {},
    font_refs = {},
    font_ids = {},
    line_count = 0,
    pending_line = nil,
    last_line = nil,
    store = nil,
    store_failed = false,
    y = 0,
    segs = {},
    width = 0,
    pending_space = false,
    after_break = false,
    title = '',
    url = '',
  }, Layout)
  return L
end

function Layout:count()
  return self.line_count
end

function Layout:register_form(form)
  if form and form._lid == nil then
    self.forms[#self.forms + 1] = form
    form._lid = #self.forms
  end
  return form
end

function Layout:font_ref(font)
  if type(font) == 'string' then
    return font
  end
  local id = self.font_ids[font]
  if not id then
    self.font_refs[#self.font_refs + 1] = font
    id = #self.font_refs
    self.font_ids[font] = id
  end
  return id
end

local function start_spill(self)
  if self.store or self.store_failed or not self.ctx or not self.spill_name then
    return
  end
  local PageStore = Lazy.page_store and Lazy.page_store()
  if not PageStore then
    self.store_failed = true
    return
  end
  local store = PageStore.new(self.ctx, self.spill_name, self, {
    window_lines = self.window_lines,
    overscan_px = self.overscan_px,
  })
  if not store then
    self.store_failed = true
    return
  end
  for i = 1, #self.lines do
    if not store:append(self.lines[i], self) then
      store:discard()
      self.store_failed = true
      return
    end
  end
  self.store = store
end

function Layout:push_line(line)
  local previous = self.pending_line
  if
    not self.store
    and not self.store_failed
    and self.ctx
    and self.spill_name
    and self.line_count >= self.window_lines
  then
    start_spill(self)
    if self.store then
      previous = nil
    end
  end
  if self.store and previous then
    if not self.store:append(previous, self) then
      self.store_failed = true
      self.store:discard()
      self.store = nil
    end
  end
  self.line_count = self.line_count + 1
  self.pending_line = line
  self.last_line = line
  if not self.store then
    self.lines[#self.lines + 1] = line
  end
end

local function width_of(font, s)
  if s == '' then
    return 0
  end
  local ok, w = pcall(Text.width, font, s)
  if ok and tonumber(w) then
    return tonumber(w)
  end
  return #s * 9
end

function Layout:measure(font_name, s)
  local font = self.fonts[font_name] or self.fonts.medium
  return width_of(font, s)
end

function Layout:runs_for(font_name, s)
  local font = self.fonts[font_name] or self.fonts.medium
  if s == '' then
    return {}
  end
  local ok, runs = pcall(Fonts.runs, self.fonts, font_name, s)
  if not ok or type(runs) ~= 'table' or #runs == 0 then
    return { { text = s, font = font } }
  end
  return runs
end

function Layout:token_runs(font_name, prefix, token)
  local raw = {}
  if prefix ~= '' then
    local space_font = Fonts.space_font(self.fonts, font_name) or self.fonts[font_name] or self.fonts.medium
    raw[#raw + 1] = { text = prefix, font = space_font }
  end
  for _, run in ipairs(self:runs_for(font_name, token)) do
    raw[#raw + 1] = { text = run.text, font = run.font }
  end
  local runs = {}
  for _, run in ipairs(raw) do
    local last = runs[#runs]
    if last and last.font == run.font then
      last.text = last.text .. run.text
    else
      runs[#runs + 1] = { text = run.text, font = run.font }
    end
  end
  local total = 0
  for _, run in ipairs(runs) do
    run.w = width_of(run.font, run.text)
    total = total + run.w
  end
  return runs, total
end

function Layout:measure_text(font_name, s)
  if s == '' then
    return 0
  end
  local _, total = self:token_runs(font_name, '', s)
  return total
end

function Layout:line_height(font_name)
  local font = self.fonts[font_name] or self.fonts.medium
  return tonumber(font.line_height) or 24
end

function Layout:line_step(font_name)
  local lh = self:line_height(font_name)
  if font_name == 'large' then
    return lh + LARGE_GAP
  elseif font_name == 'small' then
    return lh + SMALL_GAP
  end
  return lh + LINE_GAP
end

function Layout:has_block()
  return self.block ~= nil
end

function Layout:set_font(font_name)
  if self.block then
    self.block.font = font_name or default_font(self.block.kind)
  end
end

function Layout:set_background(density)
  if self.block then
    self.block.bg = density
  end
end

function Layout:space()
  if self.width > 0 then
    self.pending_space = true
  end
end

function Layout:begin_block(kind, opts, owner)
  if self.block then
    self:end_block()
  end
  opts = opts or {}
  kind = kind or 'p'
  local before = opts.before or BEFORE[kind] or 8
  if self.line_count > 0 and before > 0 then
    self.y = self.y + before
  end
  local indent = math.max(0, tonumber(opts.indent) or 0)
  indent = math.min(indent, math.max(0, self.inner - 120))
  self.block = {
    kind = kind,
    font = opts.font or default_font(kind),
    align = opts.align or 'left',
    indent = indent,
    bullet = opts.bullet,
    owner = owner,
    bg = opts.bg,
    first = true,
  }
  self.segs = {}
  self.width = 0
  self.pending_space = false
  self.after_break = false
end

function Layout:end_block()
  if not self.block then
    return
  end
  self:flush_line()
  self.block = nil
  self.segs = {}
  self.width = 0
  self.pending_space = false
  self.after_break = false
end

local function push_seg(self, text, href, width, download, submit, underline, runs)
  if text == '' then
    return
  end
  if underline == nil then
    underline = true
  end
  if not runs then
    local font_name = self.block and self.block.font or 'medium'
    runs, width = self:token_runs(font_name, '', text)
  end
  local segs = self.segs
  local last = segs[#segs]
  if
    last
    and last.href == href
    and last.download == download
    and last.submit == submit
    and last.underline == underline
  then
    last.text = last.text .. text
    last.w = last.w + width
    for _, run in ipairs(runs) do
      last.runs[#last.runs + 1] = run
    end
  else
    segs[#segs + 1] = {
      text = text,
      href = href,
      w = width,
      download = download,
      submit = submit,
      underline = underline,
      runs = runs,
    }
  end
  self.width = self.width + width
end

function Layout:flush_line()
  local block = self.block
  if not block or #self.segs == 0 then
    return
  end
  local font_name = block.font
  local font = self.fonts[font_name] or self.fonts.medium
  local avail = self.screen_w - 2 * self.margin - block.indent
  local x = self.margin + block.indent
  if block.align == 'center' and self.width < avail then
    x = x + math.floor((avail - self.width) / 2)
  elseif block.align == 'right' and self.width < avail then
    x = x + (avail - self.width)
  end
  local parts, links, line_runs = {}, nil, {}
  local at = x
  local max_lh = tonumber(font.line_height) or 24
  for i, seg in ipairs(self.segs) do
    parts[i] = seg.text
    local seg_x = at
    if seg.href or seg.submit then
      links = links or {}
      links[#links + 1] = make_link(at, seg.w, seg.href, seg.download, seg.submit, seg.underline)
    end
    local run_at = seg_x
    for _, run in ipairs(seg.runs or {}) do
      local lh = tonumber(run.font and run.font.line_height) or 0
      if lh > max_lh then
        max_lh = lh
      end
      local w = tonumber(run.w) or width_of(run.font, run.text)
      local last_run = line_runs[#line_runs]
      local dx = run_at - x
      if last_run and last_run.font == run.font and last_run.dx + last_run.w == dx then
        last_run.text = last_run.text .. run.text
        last_run.w = last_run.w + w
      else
        line_runs[#line_runs + 1] = { text = run.text, font = run.font, dx = dx, w = w }
      end
      run_at = run_at + w
    end
    at = at + seg.w
  end
  local lh = tonumber(font.line_height) or 24
  local gap = LINE_GAP
  if font_name == 'large' then
    gap = LARGE_GAP
  elseif font_name == 'small' then
    gap = SMALL_GAP
  end
  local step = math.max(self:line_step(font_name), max_lh + gap)
  local text = table.concat(parts)
  local line_font = font_name
  local line_runs_out = line_runs
  if #line_runs == 1 and line_runs[1].dx == 0 and line_runs[1].text == text then
    local resolved = line_runs[1].font
    if resolved ~= nil and resolved ~= font then
      line_font = resolved
    end
    line_runs_out = nil
  end
  block.first = false
  self:push_line(
    make_text_line(
      text,
      x,
      self.width,
      self.y,
      step,
      line_font,
      math.max(lh, max_lh),
      links,
      line_runs_out,
      block.bg
    )
  )
  self.y = self.y + step
  self.segs = {}
  self.width = 0
  self.pending_space = false
  self.after_break = false
end

function Layout:add_token(token, href, download, submit, underline)
  if token == '' then
    return
  end
  if not self.block then
    self:begin_block('p', {}, nil)
  end
  local block = self.block
  local font_name = block.font
  local avail = self.screen_w - 2 * self.margin - block.indent
  if block.first and block.bullet then
    block.first = false
    local bullet = block.bullet .. ' '
    local runs, bw = self:token_runs(font_name, '', bullet)
    push_seg(self, bullet, nil, bw, nil, nil, nil, runs)
  end
  local prefix = ''
  if self.width > 0 then
    prefix = self.pending_space and ' ' or ''
  end
  self.pending_space = false
  local runs, tw = self:token_runs(font_name, prefix, token)
  if self.width > 0 and self.width + tw > avail then
    self:flush_line()
    prefix = ''
    runs, tw = self:token_runs(font_name, '', token)
  end
  if self.width + tw <= avail then
    push_seg(self, prefix .. token, href, tw, download, submit, underline, runs)
    return
  end
  local function emit(text, w, chunk_runs)
    if text == '' then
      return
    end
    if not chunk_runs then
      chunk_runs, w = self:token_runs(font_name, '', text)
    end
    push_seg(self, text, href, w, download, submit, underline, chunk_runs)
  end
  local chunk, chunk_w, chunk_runs = '', 0, nil
  local function each_char(s)
    if utf8 and utf8.codes then
      local out = {}
      for _, cp in utf8.codes(s) do
        out[#out + 1] = utf8.char(cp)
      end
      return out
    end
    local out = {}
    for i = 1, #s do
      out[#out + 1] = s:sub(i, i)
    end
    return out
  end
  for _, ch in ipairs(each_char(token)) do
    local next_chunk = chunk .. ch
    local next_runs, nw = self:token_runs(font_name, '', next_chunk)
    if chunk ~= '' and self.width + nw > avail then
      emit(chunk, chunk_w, chunk_runs)
      self:flush_line()
      chunk = ch
      chunk_runs, chunk_w = self:token_runs(font_name, '', ch)
    else
      chunk, chunk_w, chunk_runs = next_chunk, nw, next_runs
    end
  end
  if chunk ~= '' then
    if self.width > 0 and self.width + chunk_w > avail then
      self:flush_line()
    end
    emit(chunk, chunk_w, chunk_runs)
  end
end

function Layout:add_text(text, href, download, submit, underline)
  if type(text) ~= 'string' or text == '' then
    return
  end
  local at, n = 1, #text
  while at <= n do
    local ts, te = text:find('%S+', at)
    if not ts then
      self.pending_space = true
      break
    end
    if ts > at then
      self.pending_space = true
    end
    self:add_token(text:sub(ts, te), href, download, submit, underline)
    at = te + 1
  end
end

function Layout:break_line()
  if not self.block then
    self:begin_block('p', {}, nil)
  end
  if #self.segs > 0 then
    self:flush_line()
  else
    self.y = self.y + self:line_step(self.block.font)
  end
  self.pending_space = false
end

function Layout:image(rec)
  if not self.block then
    self:begin_block('p', {}, nil)
  end
  self:flush_line()
  local block = self.block
  local avail = self.screen_w - 2 * self.margin - block.indent
  local hw, hh = tonumber(rec.w) or 0, tonumber(rec.h) or 0
  local max_w = math.min(avail, MAX_IMAGE_W)
  local w, h
  if hw > 1 and hh > 1 then
    w = math.min(max_w, math.max(48, hw))
    h = math.floor(w * hh / hw)
    if h > MAX_IMAGE_H then
      h = MAX_IMAGE_H
      w = math.max(24, math.floor(h * hw / hh))
    end
    if h < 32 then
      h = 32
    end
  else
    w = math.min(max_w, 280)
    h = 180
  end
  local bx = self.margin + block.indent + math.floor((avail - w) / 2)
  if block.align == 'left' then
    bx = self.margin + block.indent
  end
  rec.box = { x = bx, y = self.y, w = w, h = h }
  self.images[#self.images + 1] = rec
  rec.index = #self.images
  self:push_line(make_line('image', nil, bx, w, self.y, h + 12, nil, nil, nil, nil, nil, block.bg, rec))
  self.y = self.y + h + 12
  self.pending_space = false
  self.after_break = true
  block.first = false
end

function Layout:pre_line(line)
  if not self.block then
    self:begin_block('pre', {}, nil)
  end
  if line == '' then
    self.y = self.y + self:line_step(self.block.font)
    return
  end
  local font_name = self.block.font
  local avail = self.screen_w - 2 * self.margin - self.block.indent
  local chunk = ''
  local chars = {}
  if utf8 and utf8.codes then
    for _, cp in utf8.codes(line) do
      chars[#chars + 1] = utf8.char(cp)
    end
  else
    for i = 1, #line do
      chars[#chars + 1] = line:sub(i, i)
    end
  end
  for _, ch in ipairs(chars) do
    local trial = chunk .. ch
    if chunk ~= '' and self:measure_text(font_name, trial) > avail then
      local chunk_runs, cw = self:token_runs(font_name, '', chunk)
      push_seg(self, chunk, nil, cw, nil, nil, nil, chunk_runs)
      self:flush_line()
      chunk = ch
    else
      chunk = trial
    end
  end
  if chunk ~= '' then
    local chunk_runs, cw = self:token_runs(font_name, '', chunk)
    push_seg(self, chunk, nil, cw, nil, nil, nil, chunk_runs)
    self:flush_line()
  end
end

function Layout:field(field)
  if not self.block then
    self:begin_block('p', {}, nil)
  end
  self:flush_line()
  local block = self.block
  local avail = self.screen_w - 2 * self.margin - block.indent
  local w = math.min(avail, 340)
  local x = self.margin + block.indent
  local h = 44
  field.box = { x = x, y = self.y, w = w, h = h }
  self:push_line(make_line('field', nil, x, w, self.y, h + 12, nil, nil, nil, nil, nil, block.bg, nil, field))
  self.y = self.y + h + 12
  self.pending_space = false
  block.first = false
end

function Layout:button(rec)
  if not self.block then
    self:begin_block('p', {}, nil)
  end
  self:flush_line()
  local block = self.block
  local avail = self.screen_w - 2 * self.margin - block.indent
  local label = rec.label or ''
  local bw = math.min(avail, math.max(64, math.floor(self:measure('small', label)) + 32))
  local last = self.last_line
  if
    last
    and last.kind == 'field'
    and last.field
    and last.field.box
    and self.y == last.y + last.h
    and avail >= 180
  then
    local gap = 10
    local fw = math.max(80, math.min(last.field.box.w, avail - bw - gap))
    local button_w = math.min(bw, avail - fw - gap)
    last.field.box.w = fw
    last.w = fw
    local bx = last.field.box.x + fw + gap
    rec.box = { x = bx, y = last.field.box.y, w = button_w, h = last.field.box.h }
    self:push_line(
      make_line('button', nil, bx, button_w, last.y, last.h, nil, nil, nil, nil, nil, block.bg, rec, nil, rec)
    )
    self.pending_space = false
    block.first = false
    return
  end
  local x = self.margin + block.indent
  local h = 40
  rec.box = { x = x, y = self.y, w = bw, h = h }
  self:push_line(
    make_line('button', nil, x, bw, self.y, h + 10, nil, nil, nil, nil, nil, block.bg, rec, nil, rec)
  )
  self.y = self.y + h + 10
  self.pending_space = false
  block.first = false
end

function Layout:placeholder(text, key, source)
  if not self.block then
    self:begin_block('p', {}, nil)
  end
  self:flush_line()
  local block = self.block
  local x = self.margin + block.indent
  local w = self.screen_w - self.margin - x
  local h = 40
  local rec = { text = text, key = key, source = source, box = { x = x, y = self.y, w = w, h = h } }
  self:push_line(make_line('placeholder', nil, x, w, self.y, h + 10, nil, nil, nil, nil, nil, block.bg, rec))
  self.y = self.y + h + 10
  self.pending_space = false
  block.first = false
end

function Layout:rule()
  if self.block then
    self:flush_line()
  end
  self:push_line(
    make_line(
      'rule',
      nil,
      self.margin,
      self.inner,
      self.y + 6,
      12,
      nil,
      nil,
      nil,
      nil,
      nil,
      self.block and self.block.bg
    )
  )
  self.y = self.y + 18
  self.pending_space = false
end

function Layout:seal()
  if self.store then
    if self.pending_line then
      self.store:append(self.pending_line, self)
      self.pending_line = nil
    end
    self.store:finish()
  end
end

function Layout:snapshot()
  return {
    lines = self.lines,
    images = self.images,
    forms = self.forms,
    font_refs = self.font_refs,
    total_lines = self.line_count,
    window_start = 1,
    window_stop = #self.lines,
    store = self.store,
    height = self.y,
    width = self.inner,
    viewport_w = self.screen_w,
    title = self.title,
    url = self.url,
    partial = true,
  }
end

function Layout:finish()
  if self.block then
    self:end_block()
  end
  if self.store then
    if self.pending_line then
      self.store:append(self.pending_line, self)
      self.pending_line = nil
    end
    self.store:finish()
  end
  self.height = self.y
  return {
    lines = self.lines,
    images = self.images,
    forms = self.forms,
    font_refs = self.font_refs,
    total_lines = self.line_count,
    window_start = 1,
    window_stop = #self.lines,
    store = self.store,
    height = self.y,
    width = self.inner,
    viewport_w = self.screen_w,
    title = self.title,
    url = self.url,
  }
end

Layout.make_text_line = make_text_line
Layout.make_line = make_line
Layout.make_link = make_link

return Layout
