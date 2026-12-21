local Stream = dofile('src/stream.lua')
local Async = dofile('src/async.lua')
local URL = dofile('src/url.lua')
local Media = dofile('src/css_media.lua')
local Entities = dofile('src/html/entities.lua')

local ExternalCSS = {}

ExternalCSS.MAX_LINKS = 4
ExternalCSS.MAX_SHEET_BYTES = 131072
ExternalCSS.MAX_TOTAL_BYTES = 262144
ExternalCSS.MAX_SCAN_BYTES = 131072

local function parse_attrs(raw)
  local attrs = {}
  local i, n = 1, #raw
  local first = raw:match('^<%s*[%w%-]+()')
  if not first then
    return attrs
  end
  i = first
  while i <= n do
    local tail = raw:sub(i)
    local matched = tail:match('^%s*[%w_:%-]+')
    if not matched then
      break
    end
    local name = matched:match('([%w_:%-]+)'):lower()
    i = i + #matched
    local eq = raw:match('^%s*=%s*()', i)
    local value = ''
    if eq then
      i = eq
      local q = raw:sub(i, i)
      if q == '"' or q == "'" then
        local e = raw:find(q, i + 1, true)
        if not e then
          break
        end
        value = raw:sub(i + 1, e - 1)
        i = e + 1
      else
        local vs, ve = raw:find('^[^%s>]+', i)
        if vs then
          value = raw:sub(vs, ve)
          i = ve + 1
        end
      end
    end
    attrs[name] = value:find('&', 1, true) and Entities.decode(value) or value
  end
  return attrs
end

ExternalCSS.parse_attrs = parse_attrs

function ExternalCSS.links(ctx, filename, base, opts)
  opts = opts or {}
  local max_bytes = opts.max_bytes or ExternalCSS.MAX_SCAN_BYTES
  local max_links = opts.max_links or ExternalCSS.MAX_LINKS
  local reader = Stream.reader(ctx, filename, { chunk = 32768 })
  local links, seen = {}, {}
  local buf, scanned = '', 0
  while scanned < max_bytes and #links < max_links do
    Async.checkpoint()
    local chunk = reader:read(math.min(32768, max_bytes - scanned))
    if not chunk then
      break
    end
    scanned = scanned + #chunk
    buf = buf .. chunk
    while #links < max_links do
      local lower = buf:lower()
      local start = lower:find('<link', 1, true)
      if not start then
        buf = #buf > 8 and buf:sub(-8) or buf
        break
      end
      local open_end = buf:find('>', start, true)
      if not open_end then
        if open_end == nil and #buf - start > 2048 then
          buf = buf:sub(start + 6)
        else
          buf = buf:sub(start)
          break
        end
      else
        local tag = buf:sub(start, open_end)
        buf = buf:sub(open_end + 1)
        local attrs = parse_attrs(tag)
        local rel = tostring(attrs.rel or ''):lower()
        local href = attrs.href
        local media_opts = { width = opts.width or 480, height = opts.height or 800 }
        if href and rel:find('stylesheet', 1, true) and Media.attr_allows(attrs.media, media_opts) then
          local url = URL.absolute(base or '', href)
          if url and not seen[url] then
            seen[url] = true
            links[#links + 1] = { url = url, href = href, media = attrs.media }
          end
        end
      end
    end
  end
  return links
end

return ExternalCSS
