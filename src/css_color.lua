local Color = {}

local function clamp(v, lo, hi)
  if v < lo then
    return lo
  elseif v > hi then
    return hi
  end
  return v
end

local NAMED = {
  black = { 0, 0, 0 },
  white = { 1, 1, 1 },
  red = { 1, 0, 0 },
  green = { 0, 0.502, 0 },
  lime = { 0, 1, 0 },
  blue = { 0, 0, 1 },
  yellow = { 1, 1, 0 },
  orange = { 1, 0.647, 0 },
  gray = { 0.502, 0.502, 0.502 },
  grey = { 0.502, 0.502, 0.502 },
  silver = { 0.753, 0.753, 0.753 },
  maroon = { 0.502, 0, 0 },
  purple = { 0.502, 0, 0.502 },
  teal = { 0, 0.502, 0.502 },
  navy = { 0, 0, 0.502 },
  olive = { 0.502, 0.502, 0 },
  aqua = { 0, 1, 1 },
  fuchsia = { 1, 0, 1 },
  magenta = { 1, 0, 1 },
}

local function trim(s)
  local out = tostring(s or '')
  out = out:gsub('^%s+', '')
  out = out:gsub('%s+$', '')
  return out
end

local function channel(value)
  value = trim(value):lower()
  local n = tonumber(value:match('^([+-]?%d*%.?%d+)%%?$'))
  if not n then
    return nil
  end
  if value:sub(-1) == '%' then
    n = n * 255 / 100
  end
  return clamp(n / 255, 0, 1)
end

function Color.parse(value)
  if type(value) == 'table' then
    return value
  end
  if type(value) ~= 'string' then
    return nil
  end
  local s = trim(value):lower()
  if s == '' then
    return nil
  end
  if s == 'transparent' then
    return { r = 0, g = 0, b = 0, a = 0 }
  end
  local hex = s:match('^#(%x%x%x%x%x%x)$') or s:match('^#(%x%x%x)$')
  if hex then
    if #hex == 3 then
      hex = hex:sub(1, 1):rep(2) .. hex:sub(2, 2):rep(2) .. hex:sub(3, 3):rep(2)
    end
    return {
      r = tonumber(hex:sub(1, 2), 16) / 255,
      g = tonumber(hex:sub(3, 4), 16) / 255,
      b = tonumber(hex:sub(5, 6), 16) / 255,
      a = 1,
    }
  end
  local fn, body = s:match('^([a-z]+)%s*%((.-)%)$')
  if fn == 'rgb' or fn == 'rgba' then
    local parts = {}
    for part in body:gmatch('[^,%s]+') do
      parts[#parts + 1] = part
    end
    if #parts >= 3 then
      local r, g, b = channel(parts[1]), channel(parts[2]), channel(parts[3])
      if r and g and b then
        local a = 1
        if #parts >= 4 then
          local raw = trim(parts[4]):lower()
          local n = tonumber(raw:match('^([+-]?%d*%.?%d+)%%?$'))
          if not n then
            return nil
          end
          if raw:sub(-1) == '%' then
            n = n / 100
          end
          a = clamp(n, 0, 1)
        end
        return { r = r, g = g, b = b, a = a }
      end
    end
    return nil
  end
  local named = NAMED[s]
  if named then
    return { r = named[1], g = named[2], b = named[3], a = 1 }
  end
  return nil
end

local function linear(v)
  v = clamp(tonumber(v) or 0, 0, 1)
  if v <= 0.04045 then
    return v / 12.92
  end
  return ((v + 0.055) / 1.055) ^ 2.4
end

function Color.luminance(color)
  if not color then
    return 1
  end
  local a = clamp(tonumber(color.a) or 1, 0, 1)
  if a <= 0 then
    return 1
  end
  local lum = 0.2126 * linear(color.r) + 0.7152 * linear(color.g) + 0.0722 * linear(color.b)
  if a < 1 then
    lum = lum * a + (1 - a)
  end
  return clamp(lum, 0, 1)
end

local function nibble(channel)
  local scaled = clamp(tonumber(channel) or 0, 0, 1) * 15
  local n = math.floor(scaled + 0.5)
  if math.abs(scaled - n) <= 0.06 then
    return n
  end
  return nil
end

function Color.is_4bit(color)
  if not color then
    return false
  end
  local r, g, b = nibble(color.r), nibble(color.g), nibble(color.b)
  return r ~= nil and g ~= nil and b ~= nil
end

function Color.gray_level(color)
  if not color then
    return 0
  end
  local level = math.floor((1 - Color.luminance(color)) * 15 + 0.5)
  return clamp(level, 0, 15)
end

function Color.density(color)
  if not color or (tonumber(color.a) or 1) <= 0 then
    return nil
  end
  local lum = Color.luminance(color)
  if Color.is_4bit(color) then
    local level = clamp(math.floor((1 - lum) * 15 + 0.5), 0, 15)
    return math.floor(level * 100 / 15 + 0.5)
  end
  return clamp(math.floor((1 - lum) * 100 + 0.5), 0, 100)
end

function Color.contrast_lum(a, b)
  if a < b then
    a, b = b, a
  end
  return (a + 0.05) / (b + 0.05)
end

function Color.contrast(a, b)
  return Color.contrast_lum(Color.luminance(a), Color.luminance(b))
end

function Color.is_light(color)
  return Color.luminance(color) >= 0.55
end

function Color.text_ink(color)
  if not color or (tonumber(color.a) or 1) <= 0 then
    return nil
  end
  if Color.is_light(color) then
    return 0
  end
  return nil
end

function Color.background_density(color, foreground, target)
  local d = Color.density(color)
  if not d or not foreground then
    return d
  end
  target = tonumber(target) or 4.5
  if Color.is_light(foreground) then
    local max_bg = 1.05 / target - 0.05
    local need = math.ceil((1 - clamp(max_bg, 0, 1)) * 100)
    if d < need then
      d = need
    end
  else
    local min_bg = 0.05 * target - 0.05
    local limit = math.floor((1 - clamp(min_bg, 0, 1)) * 100)
    if d > limit then
      d = limit
    end
  end
  return clamp(d, 0, 100)
end

return Color
