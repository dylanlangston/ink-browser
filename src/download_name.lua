local Type = dofile('src/download_type.lua')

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

Name.content_type = Type.content_type
Name.is_renderable = Type.is_renderable
Name.disposition = Type.disposition
Name.should_save = Type.should_save
Name.size_text = Type.size_text

return Name
