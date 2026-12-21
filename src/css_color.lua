local Color = {}

local function clamp(v, lo, hi)
  if v < lo then
    return lo
  elseif v > hi then
    return hi
  end
  return v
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
