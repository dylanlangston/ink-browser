-- Streaming HTML tokenizer: emits open/close/text callbacks from a saved file.
local Entities = dofile('src/html/entities.lua')
local Stream = dofile('src/stream.lua')
local Async = dofile('src/async.lua')
local Charset = dofile('src/charset.lua')

local Tokenizer = {}

Tokenizer.CHUNK = 8192
Tokenizer.TRIM = 16384
Tokenizer.MAX_TAG = 65536
Tokenizer.VOID = {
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
Tokenizer.RAW = { script = true, style = true, title = true, textarea = true, svg = true }

local function skip_space(s, i, stop)
  if i > stop then
    return i
  end
  local at = s:find('[^%s]', i)
  if not at or at > stop then
    return stop + 1
  end
  return at
end

local KEEP_ATTRS = {
  class = true,
  id = true,
  style = true,
  href = true,
  download = true,
  src = true,
  srcset = true,
  alt = true,
  width = true,
  height = true,
  action = true,
  method = true,
  name = true,
  value = true,
  type = true,
  placeholder = true,
  selected = true,
  hidden = true,
  title = true,
  disabled = true,
  checked = true,
  required = true,
  readonly = true,
  multiple = true,
  pattern = true,
  min = true,
  max = true,
  step = true,
  minlength = true,
  maxlength = true,
  novalidate = true,
  formaction = true,
  formmethod = true,
  formtarget = true,
  formnovalidate = true,
  autocomplete = true,
  autofocus = true,
  accept = true,
  size = true,
  rows = true,
  cols = true,
  enctype = true,
  colspan = true,
  rowspan = true,
  scope = true,
  headers = true,
  abbr = true,
  ['for'] = true,
  open = true,
  reversed = true,
  defer = true,
  async = true,
  controls = true,
  loop = true,
  muted = true,
  default = true,
  ismap = true,
  tabindex = true,
  ['http-equiv'] = true,
  ['accept-charset'] = true,
  lang = true,
  dir = true,
  role = true,
  ['aria-label'] = true,
  data = true,
  rel = true,
  media = true,
  bgcolor = true,
  align = true,
  valign = true,
  clear = true,
  ['data-ad'] = true,
  ['data-ad-client'] = true,
  ['data-ad-region'] = true,
  ['data-ad-slot'] = true,
  ['data-ad-unit'] = true,
  ['data-src'] = true,
  onload = true,
  onclick = true,
  onerror = true,
  onchange = true,
  oninput = true,
  onsubmit = true,
  onkeydown = true,
  onkeyup = true,
  onmousedown = true,
  onmouseup = true,
  onmouseover = true,
  onmouseout = true,
  onfocus = true,
  onblur = true,
}

local function parse_attrs(s, at, stop)
  local attrs, n = {}, 0
  local i = at
  while i <= stop do
    i = skip_space(s, i, stop)
    if i > stop or s:sub(i, i) == '/' then
      i = i + 1
    else
      local ns, ne = s:find('^[^%s=/>]+', i)
      if not ns then
        break
      end
      local name = s:sub(ns, ne):lower()
      i = skip_space(s, ne + 1, stop)
      local value = ''
      if s:sub(i, i) == '=' then
        i = skip_space(s, i + 1, stop)
        local q = s:sub(i, i)
        if q == '"' or q == "'" then
          local e = s:find(q, i + 1, true)
          if not e or e > stop then
            e = stop + 1
          end
          value = s:sub(i + 1, e - 1)
          i = e + 1
        else
          local vs, ve = s:find('^[^%s>]+', i)
          if vs then
            value = s:sub(vs, ve)
            i = ve + 1
          end
        end
      end
      local keep_data = name:sub(1, 5) == 'data-' and name:sub(1, 7) ~= 'data-mw'
      if n < 64 and #name <= 32 and (KEEP_ATTRS[name] or keep_data) then
        n = n + 1
        if #value > 8192 then
          value = value:sub(1, 8192)
        end
        attrs[name] = value:find('&', 1, true) and Entities.decode(value) or value
      end
    end
  end
  return attrs
end

local function find_tag_end(s, start)
  local i = start + 1
  local max_end = start + Tokenizer.MAX_TAG
  local limit = math.min(#s, max_end)
  while i <= limit do
    local q = s:find('["\']', i)
    local gt = s:find('>', i, true)
    if gt and (not q or gt < q) then
      if gt <= limit then
        return gt
      end
      i = limit + 1
      break
    end
    if not q or q > limit then
      i = limit + 1
      break
    end
    local quote = s:sub(q, q)
    local close = s:find(quote, q + 1, true)
    if not close or close > limit then
      i = limit + 1
      break
    end
    i = close + 1
  end
  if i > limit and #s >= max_end then
    return nil, 'too_long'
  end
  return nil, 'more'
end

function Tokenizer.run(ctx, name, h, opts)
  local reader = Stream.reader(ctx, name, { chunk = Tokenizer.CHUNK })
  local buf, pos, eof, raw_tag, discard_tag = '', 1, false, nil, false
  local charset = opts and opts.charset

  local function read_more()
    if eof then
      return false
    end
    Stream.collect(ctx)
    local chunk = reader:read(Tokenizer.CHUNK)
    Async.checkpoint()
    if not chunk then
      eof = true
      return false
    end
    if charset then
      chunk = Charset.decode(chunk, charset)
    end
    buf = buf .. chunk
    return true
  end

  local function emit(text, tag)
    if text ~= '' then
      if tag == 'script' or tag == 'style' or tag == 'svg' or not text:find('&', 1, true) then
        h.text(text, tag)
      else
        h.text(Entities.decode(text, h.keep_nbsp or nil), tag)
      end
    end
  end

  while true do
    if pos > Tokenizer.TRIM then
      buf = buf:sub(pos)
      pos = 1
    end
    if discard_tag then
      local gt = buf:find('>', pos, true)
      if gt then
        pos, discard_tag = gt + 1, false
      else
        buf, pos = '', 1
        if not read_more() then
          break
        end
      end
    elseif raw_tag then
      local close = '</' .. raw_tag
      local hay = buf:sub(pos):lower()
      local idx = hay:find(close, 1, true)
      if not idx then
        local keep = #close + 1
        local last = #buf - keep
        if last >= pos then
          emit(buf:sub(pos, last), raw_tag)
          pos = last + 1
        end
        if not read_more() then
          if pos <= #buf then
            emit(buf:sub(pos), raw_tag)
          end
          break
        end
      else
        local at = pos + idx - 1
        if at > pos then
          emit(buf:sub(pos, at - 1), raw_tag)
        end
        local gt = buf:find('>', at, true)
        if not gt then
          buf, pos = buf:sub(at), 1
          if not read_more() then
            break
          end
        else
          local tag = raw_tag
          raw_tag = nil
          pos = gt + 1
          h.close(tag)
        end
      end
    else
      local lt = buf:find('<', pos, true)
      if not lt then
        local text = buf:sub(pos)
        if eof then
          emit(text)
          break
        end
        local amp = text:match('&[^&%s<>;]*$')
        local keep = (amp and #amp <= 16) and #amp or 0
        if #text > keep then
          emit(text:sub(1, #text - keep))
        end
        buf, pos = keep > 0 and text:sub(#text - keep + 1) or '', 1
        read_more()
      else
        if lt > pos then
          emit(buf:sub(pos, lt - 1))
          pos = lt
        end
        if #buf - pos < 4 and not eof then
          read_more()
        elseif buf:sub(pos, pos + 3) == '<!--' then
          local e = buf:find('-->', pos + 4, true)
          if e then
            pos = e + 3
          elseif not eof then
            buf = buf:sub(math.max(pos, #buf - 1))
            pos = 1
            read_more()
          else
            break
          end
        elseif buf:sub(pos, pos + 1) == '<!' or buf:sub(pos, pos + 1) == '<?' then
          local gt = buf:find('>', pos + 2, true)
          if gt then
            local chunk = buf:sub(pos, gt)
            if h.doctype and chunk:lower():match('^<!doctype') then
              h.doctype(chunk)
            end
            pos = gt + 1
          elseif not eof then
            read_more()
          else
            break
          end
        else
          local gt, why = find_tag_end(buf, pos)
          if not gt then
            if why == 'too_long' then
              discard_tag = true
              pos = #buf + 1
              if not eof then
                read_more()
              else
                break
              end
            elseif not eof then
              read_more()
            else
              emit(buf:sub(pos))
              break
            end
          else
            local inner = buf:sub(pos + 1, gt - 1)
            if inner:sub(1, 1) == '/' then
              local cname = inner:match('^/%s*([%a][%w:_-]*)')
              if cname then
                h.close(cname:lower())
              end
              pos = gt + 1
            else
              local oname = inner:match('^([%a][%w:_-]*)')
              if not oname then
                emit('<')
                pos = pos + 1
              else
                local tag = oname:lower()
                local rest = inner:sub(#oname + 1)
                local selfclose = rest:match('/%s*$') ~= nil
                local attrs = parse_attrs(buf, pos + 1 + #oname, gt - 1)
                h.open(tag, attrs, selfclose)
                pos = gt + 1
                if Tokenizer.RAW[tag] and not selfclose then
                  raw_tag = tag
                end
              end
            end
          end
        end
      end
    end
  end
end

return Tokenizer
