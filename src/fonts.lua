if package and package.loaded and package.loaded['src/fonts.lua'] then
  return package.loaded['src/fonts.lua']
end

local Fonts = {}

local META = setmetatable({}, { __mode = 'k' })
local CACHE = setmetatable({}, { __mode = 'k' })
local FACES = setmetatable({}, { __mode = 'k' })
local MIN_PX = 8
local MAX_PX = 96
local MAX_SAMPLE = 256
local MAX_CACHE = 64

function Fonts.clear()
  for key in pairs(CACHE) do
    CACHE[key] = nil
  end
  for key in pairs(FACES) do
    FACES[key] = nil
  end
end

local function clamp_px(px)
  local n = math.floor(tonumber(px) + 0.5)
  if not n then
    return nil
  end
  if n < MIN_PX then
    return MIN_PX
  elseif n > MAX_PX then
    return MAX_PX
  end
  return n
end

local function valid_font(font)
  return font ~= nil and (type(font) == 'table' or type(font) == 'userdata')
end

local function host_sample(s)
  if type(s) ~= 'string' or s == '' then
    return nil
  end
  local out, bytes = {}, 0
  local ok = pcall(function()
    for _, cp in utf8.codes(s) do
      if cp >= 32 and cp ~= 127 and cp ~= 0x200D and cp ~= 0xFE0E and cp ~= 0xFE0F then
        local ch = utf8.char(cp)
        if bytes + #ch > MAX_SAMPLE then
          break
        end
        out[#out + 1] = ch
        bytes = bytes + #ch
      end
    end
  end)
  if not ok or #out == 0 then
    return nil
  end
  return table.concat(out)
end

function Fonts.bind(roles, host, px)
  if roles then
    META[roles] = { host = host, px = px or {} }
  end
  return roles
end

function Fonts.px(fonts, role)
  local meta = fonts and META[fonts]
  local px = meta and meta.px and (meta.px[role] or meta.px.medium)
  if px == nil and fonts then
    local base = fonts[role] or fonts.medium or fonts.small
    if base then
      px = tonumber(base.px) or tonumber(base.line_height)
    end
  end
  if px == nil then
    return nil
  end
  return clamp_px(px)
end

function Fonts.resolve(fonts, role, sample)
  local base = fonts and (fonts[role] or fonts.medium or fonts.small)
  if not base then
    return nil
  end
  local meta = fonts and META[fonts]
  local host = meta and meta.host or (type(fonts.size) == 'function' and fonts or nil)
  if not host or type(host.size) ~= 'function' then
    return base
  end
  local px = Fonts.px(fonts, role)
  local text = host_sample(sample)
  if not px or not text then
    return base
  end
  local cache = CACHE[fonts]
  if not cache then
    cache = { n = 0 }
    CACHE[fonts] = cache
  end
  local key = tostring(role) .. '\0' .. text
  local hit = cache[key]
  if hit then
    return hit
  end
  local ok, font = pcall(function()
    return host:size(px, text)
  end)
  if not ok or not valid_font(font) then
    font = base
  end
  local face_key
  if ok and valid_font(font) then
    local fields_ok, name, fpx, lh = pcall(function()
      return font.name, font.px, font.line_height
    end)
    if fields_ok and name ~= nil then
      face_key = tostring(role)
        .. '\0'
        .. tostring(px)
        .. '\0'
        .. tostring(name)
        .. '\0'
        .. tostring(fpx)
        .. '\0'
        .. tostring(lh)
    end
  end
  if face_key then
    local faces = FACES[fonts]
    if not faces then
      faces = {}
      FACES[fonts] = faces
    end
    local canonical = faces[face_key]
    if canonical ~= nil then
      font = canonical
    else
      faces[face_key] = font
    end
  end
  if cache.n >= MAX_CACHE then
    cache = { n = 0 }
    CACHE[fonts] = cache
  end
  cache[key] = font
  cache.n = cache.n + 1
  return font
end

function Fonts.space_font(fonts, role)
  return Fonts.resolve(fonts, role, 'A')
end

local function join_cp(cp)
  return cp == 0x200D
    or cp == 0xFE0E
    or cp == 0xFE0F
    or (cp >= 0x0300 and cp <= 0x036F)
    or (cp >= 0x1AB0 and cp <= 0x1AFF)
    or (cp >= 0x1DC0 and cp <= 0x1DFF)
    or (cp >= 0x20D0 and cp <= 0x20FF)
    or (cp >= 0xFE20 and cp <= 0xFE2F)
    or (cp >= 0x1F3FB and cp <= 0x1F3FF)
    or (cp >= 0xE0020 and cp <= 0xE007F)
end

local function cp_class(cp)
  if cp >= 0x1F000 and cp <= 0x1FAFF then
    return 'emoji'
  end
  if
    (cp >= 0x2190 and cp <= 0x23FF)
    or (cp >= 0x25A0 and cp <= 0x27BF)
    or (cp >= 0x2B00 and cp <= 0x2BFF)
  then
    return 'symbol'
  end
  if
    (cp >= 0x2E80 and cp <= 0x9FFF)
    or (cp >= 0xF900 and cp <= 0xFAFF)
    or (cp >= 0x20000 and cp <= 0x2FA1F)
    or (cp >= 0xAC00 and cp <= 0xD7AF)
    or (cp >= 0x1100 and cp <= 0x11FF)
  then
    return 'cjk'
  end
  if cp >= 0x0E00 and cp <= 0x0E7F then
    return 'thai'
  end
  if cp >= 0x0F00 and cp <= 0x0FFF then
    return 'tibetan'
  end
  if cp >= 0x0590 and cp <= 0x05FF then
    return 'hebrew'
  end
  if cp >= 0x0600 and cp <= 0x08FF then
    return 'arabic'
  end
  if cp >= 0x0370 and cp <= 0x03FF then
    return 'greek'
  end
  if cp >= 0x0400 and cp <= 0x052F then
    return 'cyrillic'
  end
  return 'text'
end

function Fonts.runs(fonts, role, text)
  text = tostring(text or '')
  if text == '' then
    return {}
  end
  local runs = {}
  local buf, bytes = {}, 0
  local current_class = nil
  local joining = false
  local regional = false
  local function flush()
    if #buf == 0 then
      return
    end
    local chunk = table.concat(buf)
    runs[#runs + 1] = { text = chunk, font = Fonts.resolve(fonts, role, chunk) }
    buf = {}
    bytes = 0
    current_class = nil
    joining = false
    regional = false
  end
  local function push(cp, ch)
    if cp == 0x200D then
      buf[#buf + 1] = ch
      bytes = bytes + #ch
      joining = true
      return
    end
    if join_cp(cp) then
      if #buf == 0 then
        current_class = 'text'
      end
      buf[#buf + 1] = ch
      bytes = bytes + #ch
      return
    end
    if joining then
      buf[#buf + 1] = ch
      bytes = bytes + #ch
      joining = false
      return
    end
    local class = cp_class(cp)
    local is_regional = class == 'emoji' and cp >= 0x1F1E6 and cp <= 0x1F1FF
    if is_regional and current_class == 'emoji' and regional then
      buf[#buf + 1] = ch
      bytes = bytes + #ch
      regional = false
      return
    end
    if current_class then
      local cluster = class == 'emoji' or class == 'symbol'
      local prev_cluster = current_class == 'emoji' or current_class == 'symbol'
      if class ~= current_class or cluster or prev_cluster then
        flush()
      end
    end
    if bytes + #ch > MAX_SAMPLE then
      flush()
    end
    if not current_class then
      current_class = class
    end
    regional = is_regional
    buf[#buf + 1] = ch
    bytes = bytes + #ch
  end
  local ok = pcall(function()
    for _, cp in utf8.codes(text) do
      push(cp, utf8.char(cp))
    end
  end)
  if not ok then
    return { { text = text, font = Fonts.resolve(fonts, role, text) } }
  end
  flush()
  return runs
end

if package and package.loaded then
  package.loaded['src/fonts.lua'] = Fonts
end

return Fonts
