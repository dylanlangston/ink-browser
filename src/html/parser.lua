-- Streaming HTML to document layout, with a small CSS cascade and forms.
local Tokenizer = dofile('src/html/tokenizer.lua')
local CSS = dofile('src/css.lua')
local Color = dofile('src/css_color.lua')
local Media = dofile('src/css_media.lua')
local ExternalCSS = dofile('src/external_css.lua')
local URL = dofile('src/url.lua')
local Adblock = dofile('src/adblock.lua')
local Stream = dofile('src/stream.lua')
local Async = dofile('src/async.lua')
local LOG = dofile('src/log.lua')
local Charset = dofile('src/charset.lua')

local Parser = {}

local MAX_DEPTH = 256
local MAX_IMAGES = 16
local MAX_PRE = 16384
local MAX_STYLE = 65536
local UNSUPPORTED = {
  iframe = { key = 'placeholder.iframe', text = 'Embedded frame not supported' },
  object = { key = 'placeholder.object', text = 'Embedded object not supported' },
  embed = { key = 'placeholder.object', text = 'Embedded object not supported' },
  video = { key = 'placeholder.video', text = 'Video not supported' },
  audio = { key = 'placeholder.audio', text = 'Audio not supported' },
  canvas = { key = 'placeholder.canvas', text = 'Canvas not supported' },
  math = { key = 'placeholder.math', text = 'Math not supported' },
}
local SKIP_TAGS = {
  script = true,
  noscript = true,
  template = true,
  head = true,
  svg = true,
  iframe = true,
  object = true,
  embed = true,
  canvas = true,
  audio = true,
  video = true,
  map = true,
  math = true,
}
local CONTAINERS = {
  html = true,
  body = true,
  div = true,
  section = true,
  article = true,
  main = true,
  header = true,
  footer = true,
  nav = true,
  aside = true,
  figure = true,
  blockquote = true,
  form = true,
  fieldset = true,
  details = true,
  dl = true,
  ul = true,
  ol = true,
  table = true,
  tbody = true,
  thead = true,
  tfoot = true,
  tr = true,
  li = true,
  p = true,
  h1 = true,
  h2 = true,
  h3 = true,
  h4 = true,
  h5 = true,
  h6 = true,
  pre = true,
  figcaption = true,
  dt = true,
  dd = true,
  summary = true,
  caption = true,
}
local VOID = {
  area = true,
  base = true,
  br = true,
  col = true,
  embed = true,
  hr = true,
  img = true,
  input = true,
  link = true,
  meta = true,
  param = true,
  source = true,
  track = true,
  wbr = true,
}
local BLOCK_TAGS = {
  p = true,
  h1 = true,
  h2 = true,
  h3 = true,
  h4 = true,
  h5 = true,
  h6 = true,
  dt = true,
  dd = true,
  figcaption = true,
  summary = true,
  caption = true,
  tr = true,
  li = true,
}
local TEXT_INPUTS = {
  text = true,
  search = true,
  email = true,
  url = true,
  number = true,
  tel = true,
}

local function trim(s)
  return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', ''))
end

local function font_from_css(value)
  if not value then
    return nil
  end
  local px = tonumber(value:match('([%d%.]+)px'))
  if px then
    if px <= 15 then
      return 'small'
    elseif px >= 24 then
      return 'large'
    end
    return 'medium'
  end
  local pt = tonumber(value:match('([%d%.]+)pt'))
  if pt then
    return font_from_css(tostring(pt * 96 / 72) .. 'px')
  end
  local pct = tonumber(value:match('([%d%.]+)%%'))
  if pct then
    if pct <= 115 then
      return 'small'
    elseif pct >= 150 then
      return 'large'
    end
    return 'medium'
  end
  local em = tonumber(value:match('([%d%.]+)r?em'))
  if em then
    if em <= 0.84 then
      return 'small'
    elseif em >= 1.5 then
      return 'large'
    end
    return 'medium'
  end
  if value:find('small', 1, true) then
    return 'small'
  end
  if value == 'large' or value == 'x-large' or value == 'xx-large' then
    return 'large'
  end
  return nil
end

local function parse_number(value)
  local n = tonumber(tostring(value or ''):match('([%d%.]+)'))
  return n or 0
end

local function class_list(attrs)
  local list = {}
  if attrs.class then
    for c in attrs.class:gmatch('%S+') do
      if #list < 16 then
        list[#list + 1] = c
      end
    end
  end
  return list
end

local function prescan(ctx, filename, sheet, charset, base, css_opts, stylesheets, text_only)
  local reader = Stream.reader(ctx, filename, { chunk = 32768 })
  local buf, has_main = '', false
  local in_style, style_parts, style_len = false, {}, 0
  local function add_style(text)
    if text_only or sheet.disabled then
      return
    end
    local ok, err = pcall(CSS.parse, sheet, text, css_opts)
    if not ok then
      CSS.abort(sheet)
      LOG.warn('css', 'stylesheet parse failed, using unstyled streaming: ' .. tostring(err))
    elseif sheet.disabled then
      LOG.warn('css', 'stylesheet budget exceeded, using unstyled streaming: ' .. tostring(sheet.reason))
    end
  end
  while true do
    Async.checkpoint()
    Stream.collect(ctx)
    local chunk = reader:read(32768)
    if not chunk then
      break
    end
    if charset then
      chunk = Charset.decode(chunk, charset)
    end
    buf = buf .. chunk
    while true do
      if not in_style then
        local lower = buf:lower()
        if not has_main and lower:find('<main[%s>]') then
          has_main = true
        end
        local ss = lower:find('<style[%s>]')
        local ls = stylesheets and lower:find('<link[%s/]')
        if not ss and not ls then
          if #buf > 16 then
            buf = buf:sub(-16)
          end
          break
        end
        if ls and (not ss or ls < ss) then
          local open_end = buf:find('>', ls, true)
          if not open_end then
            if #buf - ls > 4096 then
              buf = buf:sub(ls + 6)
            else
              buf = buf:sub(ls)
            end
            break
          end
          local tag = buf:sub(ls, open_end)
          buf = buf:sub(open_end + 1)
          local attrs = ExternalCSS.parse_attrs(tag)
          local rel = tostring(attrs.rel or ''):lower()
          if attrs.href and rel:find('stylesheet', 1, true) and Media.attr_allows(attrs.media, css_opts) then
            local url = URL.absolute(base or '', attrs.href)
            local css = url and stylesheets[url]
            if css and css ~= '' then
              add_style(css)
            end
          end
        else
          local open_end = buf:find('>', ss, true)
          if not open_end then
            if #buf - ss > 4096 then
              buf = buf:sub(ss + 6)
            else
              buf = buf:sub(ss)
            end
            break
          end
          in_style, style_parts, style_len = true, {}, 0
          buf = buf:sub(open_end + 1)
        end
      else
        local se = buf:lower():find('</style', 1, true)
        if not se then
          if #buf > 8 then
            local keep = buf:sub(1, #buf - 8)
            if not text_only and style_len < MAX_STYLE then
              keep = keep:sub(1, MAX_STYLE - style_len)
              style_parts[#style_parts + 1] = keep
              style_len = style_len + #keep
            end
            buf = buf:sub(-7)
          end
          break
        end
        local piece = buf:sub(1, se - 1)
        if not text_only and style_len < MAX_STYLE then
          piece = piece:sub(1, MAX_STYLE - style_len)
          style_parts[#style_parts + 1] = piece
          style_len = style_len + #piece
        end
        local gt = buf:find('>', se, true)
        if not gt then
          buf = buf:sub(se)
          break
        end
        if not text_only then
          add_style(table.concat(style_parts))
        end
        in_style, style_parts, style_len = false, {}, 0
        buf = buf:sub(gt + 1)
      end
    end
  end
  if not text_only and in_style and style_len > 0 then
    add_style(table.concat(style_parts))
  end
  return has_main
end

function Parser.parse(ctx, filename, base, layout, opts)
  opts = opts or {}
  local adblock = opts.adblock ~= false
  local text_only = opts.text_only == true
  local sheet = CSS.new()
  local css_opts = {
    width = layout.screen_w or opts.viewport_w or 480,
    height = opts.viewport_h or 800,
  }
  local found_main = prescan(ctx, filename, sheet, opts.charset, base, css_opts, opts.stylesheets, text_only)
  local only_main = opts.main_only ~= false and found_main
  local in_main, after_main = not only_main, false
  local stack = {}
  local overflow = 0
  local st = {
    hidden = 0,
    href = nil,
    download = nil,
    align = 'left',
    font = nil,
    underline = true,
    bg = nil,
    quote = 0,
    list = {},
    transparent = false,
  }
  local css_active = not text_only and not sheet.disabled
  local style = css_active and CSS.new_style(sheet) or nil
  local frame_transparent, frame_align, frame_font, frame_underline, frame_bg = {}, {}, {}, {}, {}
  local function save_style_frame(depth)
    frame_transparent[depth] = st.transparent
    frame_align[depth] = st.align
    frame_font[depth] = st.font
    frame_underline[depth] = st.underline
    frame_bg[depth] = st.bg
  end
  local function restore_style_frame(depth)
    local parent = depth - 1
    if parent <= 0 then
      st.transparent = false
      st.align = 'left'
      st.font = nil
      st.underline = true
      st.bg = nil
    else
      st.transparent = frame_transparent[parent]
      st.align = frame_align[parent]
      st.font = frame_font[parent]
      st.underline = frame_underline[parent]
      st.bg = frame_bg[parent]
    end
  end
  local parser = { base = base, block_depth = 0, title = '' }
  local form = nil
  local sel = nil
  local sel_opt = nil
  local button_entry = nil
  local pre_current = nil
  local style_buf = nil
  local title_buf = {}
  local image_count = 0
  local progress_lines, progress_ms, progress_count = 0, -1000, 0
  local function progress()
    if not opts.on_progress or progress_count >= 64 then
      return
    end
    local n = layout:count()
    if n <= progress_lines then
      return
    end
    local ms = 0
    pcall(function()
      ms = tonumber(ctx.clock:millis()) or 0
    end)
    if n - progress_lines < 24 and ms - progress_ms < 200 then
      return
    end
    progress_lines, progress_ms = n, ms
    progress_count = progress_count + 1
    opts.on_progress(layout)
    Async.yield()
  end

  local function owner_depth()
    for i = #stack, 1, -1 do
      if CONTAINERS[stack[i].tag] or stack[i].css_block then
        return i
      end
    end
    return 0
  end

  local function current_indent()
    return math.min(80, st.quote * 16 + #st.list * 14)
  end

  local open_attrs

  local function push(tag, extra)
    if #stack >= MAX_DEPTH then
      overflow = overflow + 1
      return nil
    end
    local depth = #stack + 1
    local entry = { tag = tag, depth = depth }
    if extra then
      for k, v in pairs(extra) do
        entry[k] = v
      end
    end
    stack[depth] = entry
    save_style_frame(depth)
    if css_active then
      local ok, err = pcall(CSS.push, style, tag, open_attrs)
      if not ok then
        css_active = false
        CSS.abort(sheet, 'push')
        LOG.warn('css', 'streaming CSS stack push failed, using unstyled streaming: ' .. tostring(err))
      end
    end
    return entry
  end

  local function compute_props(tag, attrs)
    local classes = attrs.class and class_list(attrs) or nil
    if not css_active then
      return nil, classes
    end
    local ok, props = pcall(CSS.match, style, sheet, tag, attrs)
    if not ok then
      css_active = false
      CSS.abort(sheet, 'match')
      LOG.warn('css', 'streaming CSS match failed, using unstyled streaming: ' .. tostring(props))
      return nil, classes
    end
    return props, classes
  end

  local function block_options(indent, extra)
    local o = { indent = indent, align = st.align, font = st.font, bg = st.bg }
    if extra then
      for k, v in pairs(extra) do
        o[k] = v
      end
    end
    return o
  end

  local function ensure_block()
    if not layout:has_block() then
      local owner = owner_depth()
      layout:begin_block('p', block_options(current_indent()), owner)
      parser.block_depth = owner
    end
  end

  local function finish_entry(entry)
    if entry.option_entry then
      local opt = entry.option_entry
      local label = trim(table.concat(opt.text):gsub('%s+', ' '))
      if entry.select_entry then
        if entry.select_entry.select_first_text == nil and label ~= '' then
          entry.select_entry.select_first_text = label
        end
        if opt.selected and label ~= '' then
          entry.select_entry.select_selected_text = label
        end
      end
      if opt.selected then
        local value = opt.value
        if (value == nil or value == '') and #opt.text > 0 then
          value = label
        end
        if entry.select_entry and value and value ~= '' then
          entry.select_entry.select_selected = value
        end
      end
      if sel_opt == opt then
        sel_opt = nil
      end
    end
    if entry.select_entry then
      if form and entry.select_name and entry.select_selected then
        form.defaults[entry.select_name] = entry.select_selected
      end
      local label = entry.select_selected_text or entry.select_first_text
      if label and label ~= '' and not st.transparent then
        layout:add_text(label, nil, nil, nil, false)
        layout:space()
      end
      if sel == entry then
        sel = nil
      end
    end

    if entry.button_entry then
      local attrs = entry.button_attrs or {}
      local label = trim(table.concat(entry.button_label):gsub('%s+', ' '))
      if button_entry == entry then
        button_entry = nil
      end
      if label ~= '' then
        local kind = tostring(attrs.type or 'submit'):lower()
        local submit = nil
        if entry.button_form and kind == 'submit' then
          submit = { form = entry.button_form, name = attrs.name, value = attrs.value or label }
        end
        layout:button({
          label = label,
          submit = submit,
          href = entry.button_prev_href,
          download = entry.button_prev_download,
        })
      end
    end
    if entry.title_entry then
      parser.title = trim((table.concat(title_buf):gsub('%s+', ' ')))
      title_buf = {}
    end
    if entry.form_entry then
      form = entry.prev_form
    end
    if entry.list_pushed then
      table.remove(st.list)
    end
    if entry.hidden_added then
      st.hidden = st.hidden - 1
    end
    if entry.href_changed then
      st.href = entry.prev_href
    end
    if entry.download_changed then
      st.download = entry.prev_download
    end
    restore_style_frame(entry.depth)
    if entry.quote_changed then
      st.quote = st.quote - 1
    end
    if entry.pre_entry then
      local text = table.concat(entry.pre_buf)
      text = text:gsub('\r\n', '\n'):gsub('\r', '\n'):gsub('\t', '  '):gsub('^\n', '')
      if pre_current == entry then
        pre_current = nil
      end
      if text ~= '' then
        if layout:has_block() then
          layout:end_block()
        end
        parser.block_depth = entry.depth
        layout:begin_block('pre', {
          font = 'small',
          align = 'left',
          indent = entry.pre_indent or 0,
          before = 10,
          bg = st.bg,
        }, entry.depth)
        local lines = {}
        for line in text:gmatch('([^\n]*)\n?') do
          lines[#lines + 1] = line
        end
        if lines[#lines] == '' then
          lines[#lines] = nil
        end
        for _, line in ipairs(lines) do
          layout:pre_line(line)
        end
        progress()
        layout:end_block()
      end
    end
    if layout:has_block() and parser.block_depth >= entry.depth then
      layout:end_block()
      parser.block_depth = 0
    end
    if css_active then
      local ok, err = pcall(CSS.pop, style)
      if not ok then
        css_active = false
        CSS.abort(sheet, 'pop')
        LOG.warn('css', 'streaming CSS stack pop failed, using unstyled streaming: ' .. tostring(err))
      end
    end
  end

  local function close_tag(tag)
    local idx
    for i = #stack, 1, -1 do
      if stack[i].tag == tag then
        idx = i
        break
      end
    end
    if not idx then
      return
    end
    while #stack >= idx do
      local entry = table.remove(stack)
      finish_entry(entry)
    end
  end

  local handlers = {}

  function handlers.text(text, raw)
    if raw == 'script' or raw == 'style' or raw == 'svg' or raw == 'textarea' then
      return
    end
    if button_entry then
      if #button_entry.button_label < 64 then
        button_entry.button_label[#button_entry.button_label + 1] = text
      end
      return
    end
    if sel_opt then
      if #sel_opt.text < 64 then
        sel_opt.text[#sel_opt.text + 1] = text
      end
      return
    end
    if raw == 'style' then
      return
    end
    if raw == 'title' then
      if #title_buf < 32 then
        title_buf[#title_buf + 1] = text
      end
      return
    end
    if raw or after_main then
      return
    end
    if not in_main or st.hidden > 0 or st.transparent then
      return
    end
    local before_lines = layout:count()
    if pre_current then
      local used = pre_current.pre_len or 0
      if used < MAX_PRE then
        local take = text:sub(1, MAX_PRE - used)
        pre_current.pre_buf[#pre_current.pre_buf + 1] = take
        pre_current.pre_len = used + #take
      end
      return
    end
    if not layout:has_block() and not text:find('%S') then
      return
    end
    ensure_block()
    local pos, len = 1, #text
    while pos <= len do
      local stop = math.min(len, pos + 1023)
      if stop < len then
        local ws = text:find('%s', stop)
        if ws and ws - stop <= 512 then
          stop = ws
        end
      end
      layout:add_text(text:sub(pos, stop), st.href, st.download, nil, st.underline)
      if layout:count() > before_lines then
        progress()
      end
      pos = stop + 1
    end
  end

  local function apply_style(entry, props)
    if text_only or not props then
      return
    end
    if props.color ~= nil then
      local transparent = props.color == 'transparent'
      if transparent ~= st.transparent then
        st.transparent = transparent
      end
    end
    local align = props['text-align']
    if align == 'center' or align == 'right' or align == 'left' then
      st.align = align
    end
    local font = font_from_css(props['font-size'])
    if font then
      st.font = font
      layout:set_font(st.font)
    end
    local decoration = props['text-decoration']
    if decoration then
      local underline = not tostring(decoration):find('none', 1, true)
      if underline ~= st.underline then
        st.underline = underline
      end
    end
    local bg_raw = props['background-color']
    if bg_raw ~= nil then
      local color = Color.parse(bg_raw)
      local density = color and Color.density(color) or nil
      if density ~= st.bg then
        st.bg = density
        layout:set_background(density)
      end
    end
    save_style_frame(entry.depth)
  end

  local function add_image(attrs, props)
    if text_only or image_count >= (opts.max_images or MAX_IMAGES) then
      return
    end
    if attrs.hidden ~= nil or (props and (props.display == 'none' or props.visibility == 'hidden')) then
      return
    end
    local src = attrs.src or attrs['data-src']
    if not src and attrs.srcset then
      src = attrs.srcset:match('^%s*(%S+)')
    end
    local data_uri = type(src) == 'string' and src:sub(1, 5):lower() == 'data:'
    local url
    if data_uri then
      if #src > 262144 then
        return
      end
      url = src
    else
      url = URL.absolute(parser.base, src or '')
      if not url then
        return
      end
      if adblock and Adblock.match(url, { page_url = base, settings = opts.adblock_settings }) then
        LOG.debug('adblock', 'blocked image ' .. url)
        return
      end
    end
    local w, h = parse_number(attrs.width), parse_number(attrs.height)
    if (attrs.width ~= nil and w <= 2) or (attrs.height ~= nil and h <= 2) then
      return
    end
    if not data_uri and w > 0 and h > 0 and w <= 48 and h <= 48 then
      return
    end
    image_count = image_count + 1
    local rec = {
      url = url,
      alt = attrs.alt or attrs.title or '',
      w = w > 0 and w or nil,
      h = h > 0 and h or nil,
      href = st.href,
      download = st.download,
      loading = true,
    }
    ensure_block()
    layout:image(rec)
    progress()
  end

  local function add_field(attrs, fallback_key)
    ensure_block()
    local label = attrs.placeholder or attrs['aria-label'] or attrs.name
    layout:field({
      name = attrs.name,
      label = label,
      label_key = label == nil and fallback_key or nil,
      value = attrs.value or '',
      form = form,
    })
  end

  local function add_input(attrs)
    local kind = (attrs.type or 'text'):lower()
    if kind == 'hidden' then
      if form and attrs.name then
        form.hidden[#form.hidden + 1] = { attrs.name, attrs.value or '' }
      end
      return
    end
    if kind == 'submit' or kind == 'button' or kind == 'reset' or kind == 'image' then
      local label = attrs.value
      if (label == nil or label == '') and kind == 'image' then
        label = attrs.alt
      end
      if label and label ~= '' then
        ensure_block()
        local submit = nil
        if form and (kind == 'submit' or kind == 'image') then
          submit = { form = form, name = attrs.name, value = attrs.value or attrs.alt or '' }
        end
        layout:button({
          label = label,
          submit = submit,
          href = st.href,
          download = st.download,
        })
      end
      return
    end
    if kind == 'checkbox' or kind == 'radio' or kind == 'file' or kind == 'password' then
      return
    end
    if not TEXT_INPUTS[kind] then
      return
    end
    add_field(attrs, 'form.search')
  end

  function handlers.open(tag, attrs, selfclose)
    open_attrs = attrs
    if overflow > 0 then
      if not VOID[tag] and not selfclose then
        overflow = overflow + 1
      end
      return
    end
    if after_main then
      return
    end
    if only_main and not in_main then
      if tag == 'title' then
        if push(tag, { title_entry = true }) then
          title_buf = {}
        end
        return
      end
      if tag == 'style' then
        if not VOID[tag] and not selfclose then
          push(tag, { inert = true })
        end
        return
      end
      if tag == 'base' then
        local href = URL.absolute(parser.base, attrs.href or '')
        if href then
          parser.base = href
        end
        return
      end
      if tag == 'main' then
        if not VOID[tag] and not selfclose then
          local entry = push(tag, { main_entry = true })
          if entry then
            in_main = true
          end
        end
        return
      end
      if not VOID[tag] and not selfclose then
        push(tag, { inert = true })
      end
      return
    end
    if tag == 'title' then
      if push(tag, { title_entry = true }) then
        title_buf = {}
      end
      return
    end
    if tag == 'style' then
      if not VOID[tag] and not selfclose then
        push(tag, { inert = true })
      end
      return
    end
    if tag == 'select' and st.hidden == 0 then
      local entry = push(tag, {
        select_entry = true,
        select_name = attrs.name,
        hidden_added = true,
        select_first_text = nil,
        select_selected_text = nil,
      })
      if entry then
        st.hidden = st.hidden + 1
        sel = entry
      end
      return
    end
    if tag == 'option' and sel then
      local opt = { selected = attrs.selected ~= nil, value = attrs.value, text = {} }
      local entry = push(tag, { option_entry = opt, select_entry = sel })
      if entry then
        sel_opt = opt
      end
      return
    end
    if pre_current then
      if tag == 'br' then
        local used = pre_current.pre_len or 0
        if used < MAX_PRE then
          pre_current.pre_buf[#pre_current.pre_buf + 1] = '\n'
          pre_current.pre_len = used + 1
        end
      elseif not VOID[tag] and not selfclose then
        push(tag, { inert = true })
      end
      return
    end
    if tag == 'base' then
      local href = URL.absolute(parser.base, attrs.href or '')
      if href then
        parser.base = href
      end
      return
    end
    if st.hidden > 0 then
      if not VOID[tag] and not selfclose then
        push(tag, { inert = true })
      end
      return
    end
    if tag == 'meta' or tag == 'link' then
      return
    end
    if tag == 'br' then
      ensure_block()
      layout:break_line()
      return
    end
    if tag == 'hr' then
      if layout:has_block() then
        layout:end_block()
        parser.block_depth = 0
      end
      layout:rule()
      return
    end
    local props, classes = compute_props(tag, attrs)
    local display_hidden = props and (props.display == 'none' or props.visibility == 'hidden')
    local adblock_hidden = adblock
      and Adblock.hidden(tag, attrs, classes, { page_url = base, settings = opts.adblock_settings })
    if tag == 'img' then
      if not adblock_hidden then
        add_image(attrs, props)
      end
      return
    end
    if tag == 'input' then
      if attrs.hidden == nil and not display_hidden and not adblock_hidden then
        add_input(attrs)
      end
      return
    end
    if tag == 'textarea' then
      if attrs.hidden == nil and not display_hidden and not adblock_hidden then
        add_field(attrs, 'form.text')
      end
      local entry = push(tag, { hidden_added = true })
      if entry then
        st.hidden = st.hidden + 1
      end
      return
    end
    if tag == 'button' then
      if attrs.hidden == nil and not display_hidden and not adblock_hidden and not selfclose then
        local entry = push(tag, {
          button_entry = true,
          button_label = {},
          button_attrs = attrs,
          button_form = form,
          button_prev_href = st.href,
          button_prev_download = st.download,
          hidden_added = true,
        })
        if entry then
          st.hidden = st.hidden + 1
          button_entry = entry
        end
      elseif not VOID[tag] and not selfclose then
        local entry = push(tag, { hidden_added = true })
        if entry then
          st.hidden = st.hidden + 1
        end
      end
      return
    end
    if UNSUPPORTED[tag] and attrs.hidden == nil and not display_hidden and not adblock_hidden then
      local item = UNSUPPORTED[tag]
      local source = attrs.src or attrs.data
      ensure_block()
      layout:placeholder(item.text, item.key, source)
    end
    if VOID[tag] then
      return
    end
    if attrs.hidden ~= nil or display_hidden or adblock_hidden then
      local entry = push(tag, { hidden_added = true })
      if entry then
        st.hidden = st.hidden + 1
      end
      return
    end
    if SKIP_TAGS[tag] then
      local entry = push(tag, { hidden_added = true })
      if entry then
        st.hidden = st.hidden + 1
      end
      return
    end
    if tag == 'pre' then
      if layout:has_block() then
        layout:end_block()
        parser.block_depth = 0
      end
      local entry = push(tag, { pre_entry = true, pre_buf = {}, pre_len = 0, pre_indent = current_indent() })
      if entry then
        pre_current = entry
      end
      return
    end
    if tag == 'ul' or tag == 'ol' then
      local list_ref = { ordered = tag == 'ol', count = 0 }
      local entry = push(tag, { list_pushed = true, list_ref = list_ref })
      if entry then
        st.list[#st.list + 1] = list_ref
      end
      return
    end
    if tag == 'blockquote' then
      local entry = push(tag)
      if entry then
        st.quote = st.quote + 1
        entry.quote_changed = true
      end
      return
    end
    if tag == 'form' then
      local entry = push(tag)
      if entry then
        entry.form_entry = true
        entry.prev_form = form
        local action = attrs.action and URL.absolute(parser.base, attrs.action) or parser.base
        form = layout:register_form({
          action = action,
          method = (attrs.method or 'get'):upper(),
          hidden = {},
          defaults = {},
        })
      end
      return
    end
    if tag == 'a' then
      local entry = push(tag)
      if entry then
        entry.href_changed = true
        entry.prev_href = st.href
        entry.download_changed = true
        entry.prev_download = st.download
        st.href = attrs.href and URL.absolute(parser.base, attrs.href) or nil
        st.download = attrs.download
        apply_style(entry, props)
      end
      return
    end
    if tag == 'td' or tag == 'th' then
      ensure_block()
      local row
      for i = #stack, 1, -1 do
        if stack[i].tag == 'tr' then
          row = stack[i]
          break
        end
      end
      if row and row.cells and row.cells > 0 then
        layout:space()
      end
      if row then
        row.cells = (row.cells or 0) + 1
      end
      local entry = push(tag)
      if entry then
        apply_style(entry, props)
      end
      return
    end
    local css_block = props and props.display == 'block'
    if BLOCK_TAGS[tag] or css_block then
      if tag == 'p' or tag == 'li' or tag == 'dt' or tag == 'dd' or tag == 'tr' then
        while #stack > 0 and stack[#stack].tag == tag do
          close_tag(tag)
        end
      end
      if layout:has_block() then
        layout:end_block()
        parser.block_depth = 0
      end
      local entry = push(tag, css_block and not BLOCK_TAGS[tag] and { css_block = true } or nil)
      if not entry then
        return
      end
      apply_style(entry, props)
      local indent = current_indent()
      local extra = {}
      if entry.css_block then
        extra.before = 0
      end
      if tag == 'li' then
        local list = st.list[#st.list]
        local bullet = '•'
        if list then
          list.count = list.count + 1
          if list.ordered then
            bullet = tostring(list.count) .. '.'
          end
        end
        indent = math.min(80, st.quote * 16 + math.max(0, #st.list - 1) * 14)
        extra = { bullet = bullet, indent = indent }
      elseif tag == 'dd' then
        extra = { indent = indent + 16 }
      elseif tag == 'tr' then
        entry.cells = 0
      end
      layout:begin_block(tag, block_options(extra.indent or indent, extra), entry.depth)
      parser.block_depth = entry.depth
      return
    end
    local entry = push(tag)
    if entry then
      apply_style(entry, props)
    end
  end

  function handlers.close(tag)
    if overflow > 0 then
      overflow = overflow - 1
      return
    end
    if after_main then
      return
    end
    if only_main and not in_main then
      if tag == 'main' then
        return
      end
      close_tag(tag)
      return
    end
    if tag == 'main' and in_main then
      local found
      for i = #stack, 1, -1 do
        if stack[i].main_entry then
          found = i
          break
        end
      end
      if found then
        while #stack >= found do
          finish_entry(table.remove(stack))
        end
      end
      in_main = false
      after_main = true
      return
    end
    close_tag(tag)
  end

  Tokenizer.run(ctx, filename, handlers, opts)
  while #stack > 0 do
    local entry = table.remove(stack)
    finish_entry(entry)
  end
  if layout:has_block() then
    layout:end_block()
  end
  layout.title = parser.title
  layout.url = parser.base
  LOG.debug('html', 'layout ' .. layout:count() .. ' lines, ' .. #layout.images .. ' images')
  return layout:finish()
end

return Parser
