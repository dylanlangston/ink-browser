local Bool = dofile('src/image/vp8/bool.lua')
local Data = dofile('src/image/vp8/data.lua')

local Header = {}

Header.MAX_MB_SEGMENTS = 4

local get, bit, uint, maybe_int = Bool.get, Bool.bit, Bool.uint, Bool.maybe_int
local byte = string.byte

local clamp_q = function(q)
  return q < 0 and 0 or (q > 127 and 127 or q)
end

local dc = function(q)
  return Data.DC_Q[clamp_q(q) + 1]
end

local ac = function(q)
  return Data.AC_Q[clamp_q(q) + 1]
end

local factors = function(seg, q)
  local out = {}
  for i = 1, Header.MAX_MB_SEGMENTS do
    local index = seg.enabled and (seg.abs and seg.quant[i] or q.index + seg.quant[i]) or q.index
    out[i] = {
      y1 = { dc(index + q.y1_dc), ac(index) },
      uv = { math.min(dc(index + q.uv_dc), 132), ac(index + q.uv_ac) },
      y2 = { dc(index + q.y2_dc) * 2, math.max(math.floor(ac(index + q.y2_ac) * 155 / 100), 8) },
    }
  end
  return out
end

Header.parse = function(data)
  local size = data.size and data:size() or #data
  if size < 10 then
    return nil, 'short'
  end
  local raw = data:byte(1) + data:byte(2) * 256 + data:byte(3) * 65536
  if raw % 2 == 1 then
    return nil, 'not_keyframe'
  end
  local part0 = math.floor(raw / 32) % 524288
  if data:byte(4) ~= 0x9D or data:byte(5) ~= 0x01 or data:byte(6) ~= 0x2A then
    return nil, 'no_sync'
  end
  local w = data:byte(7) + (data:byte(8) % 64) * 256
  local h = data:byte(9) + (data:byte(10) % 64) * 256
  if w == 0 or h == 0 or size <= part0 + 10 then
    return nil, 'bad_size'
  end
  local bool = Bool.new(data, 11, part0)
  local color_space = bit(bool)
  local clamping_type = bit(bool)
  local seg =
    { enabled = bit(bool) == 1, quant = { 0, 0, 0, 0 }, lf = { 0, 0, 0, 0 }, tree = { 255, 255, 255 } }
  if seg.enabled then
    local update_map, update_data = bit(bool), bit(bool)
    seg.update_map, seg.update_data = update_map == 1, update_data == 1
    if update_data == 1 then
      seg.abs = bit(bool) == 1
      for i = 1, Header.MAX_MB_SEGMENTS do
        seg.quant[i] = maybe_int(bool, 7)
      end
      for i = 1, Header.MAX_MB_SEGMENTS do
        seg.lf[i] = maybe_int(bool, 6)
      end
    end
    if update_map == 1 then
      for i = 1, 3 do
        if bit(bool) == 1 then
          seg.tree[i] = uint(bool, 8)
        else
          seg.tree[i] = 255
        end
      end
    end
  end
  bit(bool)
  local lf = { level = uint(bool, 6) }
  uint(bool, 3)
  if bit(bool) == 1 and bit(bool) == 1 then
    for _ = 1, 8 do
      maybe_int(bool, 6)
    end
  end
  local parts = 2 ^ uint(bool, 2)
  local sizes_at = 11 + part0
  local available = size - sizes_at + 1
  if available < 3 * (parts - 1) then
    return nil, 'partitions'
  end
  local remain = available - 3 * (parts - 1)
  local sizes, at = {}, sizes_at
  for i = 1, parts - 1 do
    local part_size = data:byte(at) + data:byte(at + 1) * 256 + data:byte(at + 2) * 65536
    at = at + 3
    if part_size > remain then
      return nil, 'partition'
    end
    remain = remain - part_size
    sizes[i] = part_size
  end
  sizes[parts] = remain
  local tokens = {}
  at = sizes_at + 3 * (parts - 1)
  for i = 1, parts do
    tokens[i] = Bool.new(data, at, sizes[i])
    at = at + sizes[i]
  end
  local q = {
    index = uint(bool, 7),
    y1_dc = maybe_int(bool, 4),
    y2_dc = maybe_int(bool, 4),
    y2_ac = maybe_int(bool, 4),
    uv_dc = maybe_int(bool, 4),
    uv_ac = maybe_int(bool, 4),
  }
  bit(bool)
  local coeff = {}
  for i = 1, 1056 do
    coeff[i] = Data.COEFF_DEFAULT:byte(i)
  end
  for n = 1, 1056 do
    if get(bool, byte(Data.COEFF_UPDATE, n)) == 1 then
      coeff[n] = uint(bool, 8)
    end
  end
  local skip_enabled = bit(bool)
  return {
    width = w,
    height = h,
    color_space = color_space,
    clamping_type = clamping_type,
    mb_cols = math.ceil(w / 16),
    mb_rows = math.ceil(h / 16),
    bool = bool,
    tokens = tokens,
    segments = seg,
    factors = factors(seg, q),
    coeff = coeff,
    skip = { enabled = skip_enabled == 1, prob = skip_enabled == 1 and uint(bool, 8) or 0 },
    filter_level = lf.level,
  }
end

return Header
