-- Bounded SVG subset: compact shapes -> scanline rows / BMP bytes.
local Image = dofile('src/image.lua')
local Parse = dofile('src/image/svg/parse.lua')
local Raster = dofile('src/image/svg/raster.lua')

local Svg = {}

Svg.MAX_BYTES = 262144

local function prepare(source, opts)
  if type(source) ~= 'string' or #source == 0 or #source > Svg.MAX_BYTES then
    return nil
  end
  local root, gt = Image.svg_root(source, #source)
  if not root or not Parse.has_close(source, root, gt) then
    return nil
  end
  local ok, plan = pcall(Parse.compile, source, root, opts or {})
  if not ok or type(plan) ~= 'table' or not plan.w or not plan.h or plan.w <= 0 or plan.h <= 0 then
    return nil
  end
  if #plan.shapes == 0 then
    return nil
  end
  return plan
end

function Svg.is_svg(source)
  if type(source) ~= 'string' or source == '' then
    return false
  end
  return Image.svg_root(source, #source) ~= nil
end

function Svg.bmp(source, opts, emit)
  if type(emit) ~= 'function' then
    return nil
  end
  local plan = prepare(source, opts)
  if not plan then
    return nil
  end
  local ok, w, h = pcall(Raster.bmp, plan, emit)
  if not ok or not w or not h then
    return nil
  end
  return w, h
end

function Svg.decode_bmp(source, opts)
  local parts = {}
  local w, h = Svg.bmp(source, opts, function(chunk)
    parts[#parts + 1] = chunk
  end)
  if not w or not h then
    return nil
  end
  return table.concat(parts), w, h
end

function Svg.decode(source, opts)
  local plan = prepare(source, opts)
  if not plan then
    return nil
  end
  local ok, pixels = pcall(Raster.rgba, plan)
  if not ok or type(pixels) ~= 'string' or #pixels ~= plan.w * plan.h * 4 then
    return nil
  end
  return { w = plan.w, h = plan.h, pixels = pixels }
end

return Svg
