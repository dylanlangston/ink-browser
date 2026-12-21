local Name = {}

Name.MAX_NAME = 64

local EXTENSIONS = {
  ['application/pdf'] = 'pdf',
  ['application/zip'] = 'zip',
  ['application/octet-stream'] = 'bin',
  ['application/gzip'] = 'gz',
  ['application/x-tar'] = 'tar',
  ['application/json'] = 'json',
  ['application/xhtml+xml'] = 'html',
  ['application/xml'] = 'xml',
  ['text/html'] = 'html',
  ['text/plain'] = 'txt',
  ['text/css'] = 'css',
  ['text/javascript'] = 'js',
  ['application/javascript'] = 'js',
  ['image/jpeg'] = 'jpg',
  ['image/png'] = 'png',
  ['image/gif'] = 'gif',
  ['image/webp'] = 'webp',
  ['audio/mpeg'] = 'mp3',
  ['video/mp4'] = 'mp4',
}

local RESERVED = {
  CON = true,
  PRN = true,
  AUX = true,
  NUL = true,
  COM1 = true,
  COM2 = true,
  COM3 = true,
  COM4 = true,
  COM5 = true,
  COM6 = true,
  COM7 = true,
  COM8 = true,
  COM9 = true,
  LPT1 = true,
  LPT2 = true,
  LPT3 = true,
  LPT4 = true,
  LPT5 = true,
  LPT6 = true,
  LPT7 = true,
  LPT8 = true,
  LPT9 = true,
}

local function header(headers, name)
  if not headers then
    return nil
  end
  for k, v in pairs(headers) do
    if tostring(k):lower() == name then
      return tostring(v)
    end
  end
  return nil
end

function Name.content_type(headers)
  local value = header(headers, 'content-type')
  if not value then
    return ''
  end
  return ((value:match('^%s*([^;]+)') or ''):gsub('%s+$', '')):lower()
end

function Name.is_renderable(ctype)
  ctype = tostring(ctype or ''):lower()
  if ctype == '' then
    return true
  end
  if ctype:sub(1, 5) == 'text/' then
    return true
  end
  if ctype == 'application/xhtml+xml' or ctype == 'application/xml' or ctype == 'application/json' then
    return true
  end
  return ctype:match('^application/[%w%.%+%-]+%+xml$') ~= nil
end

local function parse_disposition(value)
  local kind, params = '', {}
  if type(value) ~= 'string' then
    return kind, params
  end
  kind = (value:match('^%s*([%w%-_]+)') or ''):lower()
  local n = #value
  local i = value:find(';', 1, true) or (n + 1)
  while i <= n do
    i = i + 1
    while i <= n and value:sub(i, i):match('%s') do
      i = i + 1
    end
    local name, at = value:match('^([%w%*%-_]+)%s*=%s*()', i)
    if not name then
      break
    end
    name = name:lower()
    local val
    local q = value:sub(at, at)
    if q == '"' or q == "'" then
      local j, buf = at + 1, {}
      while j <= n do
        local c = value:sub(j, j)
        if c == '\\' and j < n then
          j = j + 1
          buf[#buf + 1] = value:sub(j, j)
        elseif c == q then
          break
        else
          buf[#buf + 1] = c
        end
        j = j + 1
      end
      val = table.concat(buf)
      i = value:find(';', j, true) or (n + 1)
    else
      local stop = value:find(';', at, true)
      val = (value:sub(at, (stop and stop - 1) or n):gsub('%s+$', ''))
      i = stop or (n + 1)
    end
    if params[name] == nil and #val <= 2048 then
      params[name] = val
    end
  end
  return kind, params
end

function Name.disposition(headers)
  return parse_disposition(header(headers, 'content-disposition'))
end

local function percent_decode(s)
  return (tostring(s or ''):gsub('%%(%x%x)', function(h)
    return string.char(tonumber(h, 16))
  end))
end

function Name.filename_from_disposition(headers)
  local _, params = Name.disposition(headers)
  local extended = params['filename*']
  if extended then
    local rest = extended:match("^[^']*'[^']*'(.*)$")
    if rest then
      extended = percent_decode(rest)
    end
    if extended ~= '' then
      return extended
    end
  end
  if params.filename and params.filename ~= '' then
    return params.filename
  end
  return nil
end

function Name.url_filename(url)
  local text = tostring(url or '')
  local path = text:match('^%a[%w+.-]*://[^/?#]*([^?#]*)')
  if not path then
    path = text:gsub('[?#].*$', '')
  end
  local base = path:match('([^/]+)$') or ''
  if base == '' then
    return nil
  end
  return percent_decode(base)
end

function Name.sanitize(raw, fallback)
  local s = type(raw) == 'string' and raw or ''
  s = s:gsub('^.*[/\\]', '')
  s = s:gsub('[%z\1-\31\127]', '')
  s = s:gsub('[^%w%._%-%+ ]', '_')
  s = s:gsub('%s+', '_')
  s = s:gsub('_+', '_')
  s = s:gsub('%.%.+', '.')
  s = s:gsub('^[%.%_]+', '')
  s = s:gsub('[%.%_]+$', '')
  if s ~= '' then
    local base = s:match('^([^%.]+)') or s
    if RESERVED[base:upper()] then
      s = '_' .. s
    end
  end
  if #s > Name.MAX_NAME then
    local ext = s:match('(%.%w[%w%-]*)$')
    if ext and #ext < Name.MAX_NAME - 8 then
      local keep = Name.MAX_NAME - #ext
      s = s:sub(1, keep):gsub('[%.%_]+$', '') .. ext
    else
      s = s:sub(1, Name.MAX_NAME):gsub('[%.%_]+$', '')
    end
  end
  if s == '' then
    return fallback == nil and 'download' or fallback
  end
  return s
end

local function has_extension(s)
  return s:match('%.[%w%-]+$') ~= nil
end

function Name.choose(headers, url, opts)
  opts = opts or {}
  local base
  local function try(candidate)
    if not base and type(candidate) == 'string' and candidate ~= '' then
      local cleaned = Name.sanitize(candidate, '')
      if cleaned ~= '' then
        base = cleaned
      end
    end
  end
  try(Name.filename_from_disposition(headers))
  try(opts.suggested)
  try(Name.url_filename(url))
  base = base or 'download'
  if not has_extension(base) then
    local ctype = Name.content_type(headers)
    local ext = EXTENSIONS[ctype]
    if not ext and opts.default_ext and opts.default_ext ~= '' then
      ext = tostring(opts.default_ext):gsub('^%.', '')
    end
    if ext and ext ~= '' then
      base = Name.sanitize(base .. '.' .. ext)
    end
  end
  return base
end

function Name.should_save(headers, force)
  if force then
    return true
  end
  local kind = Name.disposition(headers)
  if kind == 'attachment' then
    return true
  end
  return not Name.is_renderable(Name.content_type(headers))
end

function Name.size_text(n)
  n = tonumber(n) or 0
  if n >= 1048576 then
    return string.format('%.1f MB', n / 1048576)
  end
  if n >= 1024 then
    return string.format('%.1f KB', n / 1024)
  end
  return tostring(math.floor(n)) .. ' B'
end

return Name
