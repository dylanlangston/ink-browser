local Zoom = {}

local SCALE = { [100] = 1, [125] = 1.25, [150] = 1.5 }
local CACHE = setmetatable({}, { __mode = 'k' })

function Zoom.scale(level)
  return SCALE[tonumber(level) or 100] or 1
end

local function scaled_font(fonts, base, scale)
  if not base or scale == 1 then
    return base
  end
  local px = tonumber(base.px) or tonumber(base.line_height)
  if not px or px <= 0 then
    return nil
  end
  local target = math.max(8, math.floor(px * scale + 0.5))
  local ok, font = pcall(function()
    return fonts:size(target)
  end)
  if not ok or not font then
    return nil
  end
  local ok_lh, lh = pcall(function()
    return tonumber(font.line_height)
  end)
  local ok_m, width = pcall(function()
    return font:measure('M')
  end)
  local base_lh = tonumber(base.line_height) or 0
  if not ok_lh or not lh or lh <= base_lh or not ok_m or not tonumber(width) then
    return nil
  end
  return font
end

local function fallback(base, level)
  if level >= 150 then
    return {
      small = base.medium or base.small,
      medium = base.large or base.medium,
      large = base.large or base.medium,
    }
  end
  return {
    small = base.small,
    medium = base.large or base.medium,
    large = base.large or base.medium,
  }
end

function Zoom.fonts(ctx, level)
  local base = ctx and ctx.fonts
  if not base then
    return nil
  end
  local num = tonumber(level) or 100
  if SCALE[num] == nil then
    num = 100
  end
  local by_level = CACHE[base]
  if not by_level then
    by_level = {}
    CACHE[base] = by_level
  end
  if by_level[num] then
    return by_level[num]
  end
  local out
  if num == 100 then
    out = base
  else
    local scale = SCALE[num]
    out = { small = base.small, medium = base.medium, large = base.large }
    local scaled = 0
    for _, name in ipairs({ 'small', 'medium', 'large' }) do
      local font = scaled_font(base, base[name], scale)
      if font then
        out[name] = font
        scaled = scaled + 1
      end
    end
    if scaled == 0 then
      out = fallback(base, num)
    end
  end
  by_level[num] = out
  return out
end

return Zoom
