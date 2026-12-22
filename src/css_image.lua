local Chars = dofile('src/image/chars.lua')
local Svg = dofile('src/image/svg.lua')

local Image = {}

local BYTE = Chars.byte
local MAX_PIXELS = 8192
local MAX_DECODED = 262144
local CACHE = {}
local CACHE_BYTES = 0
local CACHE_LIMIT = 8
local CACHE_MAX_BYTES = 131072

function Image.clear()
  CACHE, CACHE_BYTES = {}, 0
end

local function cache_put(uri, result)
  local bytes = type(result) == 'table' and #(result.pixels or '') + 64 or 32
  if bytes > CACHE_MAX_BYTES then
    return
  end
  local count = 0
  for _ in pairs(CACHE) do
    count = count + 1
  end
  if count >= CACHE_LIMIT or CACHE_BYTES + bytes > CACHE_MAX_BYTES then
    Image.clear()
  end
  CACHE[uri] = result
  CACHE_BYTES = CACHE_BYTES + bytes
end

local LEN_BASE = {
  3,
  4,
  5,
  6,
  7,
  8,
  9,
  10,
  11,
  13,
  15,
  17,
  19,
  23,
  27,
  31,
  35,
  43,
  51,
  59,
  67,
  83,
  99,
  115,
  131,
  163,
  195,
  227,
  258,
}
local LEN_EXTRA = {
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  0,
  1,
  1,
  1,
  1,
  2,
  2,
  2,
  2,
  3,
  3,
  3,
  3,
  4,
  4,
  4,
  4,
  5,
  5,
  5,
  5,
  0,
}
local DIST_BASE = {
  1,
  2,
  3,
  4,
  5,
  7,
  9,
  13,
  17,
  25,
  33,
  49,
  65,
  97,
  129,
  193,
  257,
  385,
  513,
  769,
  1025,
  1537,
  2049,
  3073,
  4097,
  6145,
  8193,
  12289,
  16385,
  24577,
}
local DIST_EXTRA = {
  0,
  0,
  0,
  0,
  1,
  1,
  2,
  2,
  3,
  3,
  4,
  4,
  5,
  5,
  6,
  6,
  7,
  7,
  8,
  8,
  9,
  9,
  10,
  10,
  11,
  11,
  12,
  12,
  13,
  13,
}
local CL_ORDER = { 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15 }

local function build_huffman(lengths, n)
  local max_len = 0
  local counts = {}
  for i = 1, n do
    local len = lengths[i] or 0
    if len > max_len then
      max_len = len
    end
    if len > 0 then
      counts[len] = (counts[len] or 0) + 1
    end
  end
  if max_len == 0 then
    return nil, 0
  end
  local next_code = {}
  local code = 0
  for bits = 1, max_len do
    code = (code + (counts[bits - 1] or 0)) * 2
    next_code[bits] = code
  end
  local table_ = {}
  for i = 1, n do
    local len = lengths[i] or 0
    if len > 0 then
      local c = next_code[len]
      next_code[len] = c + 1
      table_[len] = table_[len] or {}
      table_[len][c] = i - 1
    end
  end
  return table_, max_len
end

local function inflate(data)
  local pos = 1
  local bit_buf, bit_cnt = 0, 0
  local out = {}
  local out_n = 0
  local function read_byte()
    local b = data:byte(pos)
    if not b then
      return nil
    end
    pos = pos + 1
    return b
  end
  local function bits(n)
    local v = 0
    for i = 0, n - 1 do
      if bit_cnt == 0 then
        local b = read_byte()
        if not b then
          return nil
        end
        bit_buf = b
        bit_cnt = 8
      end
      local bit = bit_buf % 2
      bit_buf = math.floor(bit_buf / 2)
      bit_cnt = bit_cnt - 1
      v = v + bit * (2 ^ i)
    end
    return v
  end
  local function align()
    bit_buf, bit_cnt = 0, 0
  end
  local function write_byte(b)
    out_n = out_n + 1
    if out_n > MAX_DECODED then
      return false
    end
    out[out_n] = b
    return true
  end
  local function decode(table_, max_len)
    local code = 0
    for len = 1, max_len do
      local b = bits(1)
      if not b then
        return nil
      end
      code = code * 2 + b
      local row = table_[len]
      if row then
        local sym = row[code]
        if sym ~= nil then
          return sym
        end
      end
    end
    return nil
  end
  if pos + 1 > #data then
    return nil
  end
  local cmf, flg = data:byte(1), data:byte(2)
  if not cmf or not flg or (cmf * 256 + flg) % 31 ~= 0 or cmf % 16 ~= 8 then
    return nil
  end
  pos = 3
  local fixed_lit, fixed_lit_max, fixed_dist, fixed_dist_max
  local function ensure_fixed()
    if fixed_lit then
      return
    end
    local lit = {}
    for i = 1, 144 do
      lit[i] = 8
    end
    for i = 145, 256 do
      lit[i] = 9
    end
    for i = 257, 280 do
      lit[i] = 7
    end
    for i = 281, 288 do
      lit[i] = 8
    end
    fixed_lit, fixed_lit_max = build_huffman(lit, 288)
    local dist = {}
    for i = 1, 32 do
      dist[i] = 5
    end
    fixed_dist, fixed_dist_max = build_huffman(dist, 32)
  end
  while true do
    local final = bits(1)
    if final == nil then
      return nil
    end
    local btype = bits(2)
    if btype == nil then
      return nil
    end
    if btype == 0 then
      align()
      local len_lo, len_hi = data:byte(pos), data:byte(pos + 1)
      local nlen_lo, nlen_hi = data:byte(pos + 2), data:byte(pos + 3)
      if not (len_hi and nlen_lo and nlen_hi) then
        return nil
      end
      local len = len_lo + len_hi * 256
      local nlen = nlen_lo + nlen_hi * 256
      if (len + nlen) % 65536 ~= 65535 then
        return nil
      end
      pos = pos + 4
      if pos + len - 1 > #data then
        return nil
      end
      for i = pos, pos + len - 1 do
        if not write_byte(data:byte(i)) then
          return nil
        end
      end
      pos = pos + len
    elseif btype == 1 or btype == 2 then
      local lit, lit_max, dist, dist_max
      if btype == 1 then
        ensure_fixed()
        lit, lit_max, dist, dist_max = fixed_lit, fixed_lit_max, fixed_dist, fixed_dist_max
      else
        local hlit = bits(5)
        local hdist = bits(5)
        local hclen = bits(4)
        if not (hlit and hdist and hclen) then
          return nil
        end
        hlit, hdist, hclen = hlit + 257, hdist + 1, hclen + 4
        if hlit > 286 or hdist > 30 then
          return nil
        end
        local cl_lengths = {}
        for i = 1, hclen do
          local v = bits(3)
          if v == nil then
            return nil
          end
          cl_lengths[CL_ORDER[i] + 1] = v
        end
        local cl_table, cl_max = build_huffman(cl_lengths, 19)
        if not cl_table then
          return nil
        end
        local lengths = {}
        local total = hlit + hdist
        local i = 1
        while i <= total do
          local sym = decode(cl_table, cl_max)
          if sym == nil then
            return nil
          end
          if sym < 16 then
            lengths[i] = sym
            i = i + 1
          elseif sym == 16 then
            local prev = lengths[i - 1]
            if prev == nil then
              return nil
            end
            local rep = bits(2)
            if rep == nil then
              return nil
            end
            rep = rep + 3
            for _ = 1, rep do
              lengths[i] = prev
              i = i + 1
            end
          elseif sym == 17 then
            local rep = bits(3)
            if rep == nil then
              return nil
            end
            rep = rep + 3
            for _ = 1, rep do
              lengths[i] = 0
              i = i + 1
            end
          else
            local rep = bits(7)
            if rep == nil then
              return nil
            end
            rep = rep + 11
            for _ = 1, rep do
              lengths[i] = 0
              i = i + 1
            end
          end
          if i > total + 1 then
            return nil
          end
        end
        local lit_lengths, dist_lengths = {}, {}
        for k = 1, hlit do
          lit_lengths[k] = lengths[k] or 0
        end
        for k = 1, hdist do
          dist_lengths[k] = lengths[hlit + k] or 0
        end
        lit, lit_max = build_huffman(lit_lengths, hlit)
        dist, dist_max = build_huffman(dist_lengths, hdist)
        if not lit then
          return nil
        end
      end
      while true do
        local sym = decode(lit, lit_max)
        if sym == nil then
          return nil
        end
        if sym < 256 then
          if not write_byte(sym) then
            return nil
          end
        elseif sym == 256 then
          break
        else
          local idx = sym - 256
          if idx < 1 or idx > #LEN_BASE then
            return nil
          end
          local extra = LEN_EXTRA[idx]
          local len = LEN_BASE[idx]
          if extra > 0 then
            local e = bits(extra)
            if e == nil then
              return nil
            end
            len = len + e
          end
          local dsym = decode(dist, dist_max or 0)
          if dsym == nil then
            return nil
          end
          local didx = dsym + 1
          if didx < 1 or didx > #DIST_BASE then
            return nil
          end
          local dextra = DIST_EXTRA[didx]
          local distance = DIST_BASE[didx]
          if dextra > 0 then
            local e = bits(dextra)
            if e == nil then
              return nil
            end
            distance = distance + e
          end
          if distance > out_n then
            return nil
          end
          for _ = 1, len do
            if not write_byte(out[out_n - distance + 1]) then
              return nil
            end
          end
        end
      end
    else
      return nil
    end
    if final == 1 then
      break
    end
  end
  local chars = {}
  for i = 1, out_n do
    chars[i] = BYTE[out[i]]
  end
  return table.concat(chars)
end

local function paeth(a, b, c)
  local p = a + b - c
  local pa, pb, pc = math.abs(p - a), math.abs(p - b), math.abs(p - c)
  if pa <= pb and pa <= pc then
    return a
  elseif pb <= pc then
    return b
  end
  return c
end

local function unfilter(raw, offset, width, height, bpp, channels)
  local stride = width * channels
  local rows = {}
  local prev = {}
  for i = 1, stride do
    prev[i] = 0
  end
  local pos = offset
  for y = 1, height do
    local ft = raw:byte(pos)
    pos = pos + 1
    if not ft then
      return nil
    end
    local row = {}
    for i = 1, stride do
      local x = raw:byte(pos)
      pos = pos + 1
      if not x then
        return nil
      end
      local a = i > bpp and row[i - bpp] or 0
      local b = prev[i] or 0
      local c = i > bpp and prev[i - bpp] or 0
      if ft == 1 then
        x = (x + a) % 256
      elseif ft == 2 then
        x = (x + b) % 256
      elseif ft == 3 then
        x = (x + math.floor((a + b) / 2)) % 256
      elseif ft == 4 then
        x = (x + paeth(a, b, c)) % 256
      elseif ft ~= 0 then
        return nil
      end
      row[i] = x
    end
    rows[y] = row
    prev = row
  end
  return rows, pos
end

local function decode_png(data)
  if data:sub(1, 8) ~= '\137PNG\r\n\26\n' then
    return nil
  end
  local pos = 9
  local w, h, depth, ctype, interlace
  local trns = nil
  local idat = {}
  while pos + 7 <= #data do
    local len = (data:byte(pos) or 0) * 16777216
      + (data:byte(pos + 1) or 0) * 65536
      + (data:byte(pos + 2) or 0) * 256
      + (data:byte(pos + 3) or 0)
    local kind = data:sub(pos + 4, pos + 7)
    local body = data:sub(pos + 8, pos + 7 + len)
    pos = pos + 12 + len
    if kind == 'IHDR' and #body >= 13 then
      w = (body:byte(1) or 0) * 16777216
        + (body:byte(2) or 0) * 65536
        + (body:byte(3) or 0) * 256
        + (body:byte(4) or 0)
      h = (body:byte(5) or 0) * 16777216
        + (body:byte(6) or 0) * 65536
        + (body:byte(7) or 0) * 256
        + (body:byte(8) or 0)
      depth, ctype, interlace = body:byte(9), body:byte(10), body:byte(13)
    elseif kind == 'tRNS' then
      trns = body
    elseif kind == 'IDAT' then
      idat[#idat + 1] = body
    elseif kind == 'IEND' then
      break
    end
  end
  if not w or not h or w < 1 or h < 1 or w * h > MAX_PIXELS or depth ~= 8 then
    return nil
  end
  local channels
  if ctype == 2 then
    channels = 3
  elseif ctype == 6 then
    channels = 4
  elseif ctype == 0 then
    channels = 1
  elseif ctype == 4 then
    channels = 2
  else
    return nil
  end
  local raw = inflate(table.concat(idat))
  if not raw then
    return nil
  end
  local pixels = {}
  local total = w * h
  for i = 1, total do
    local base = (i - 1) * 4
    pixels[base + 1] = 0
    pixels[base + 2] = 0
    pixels[base + 3] = 0
    pixels[base + 4] = 255
  end
  local trns_r, trns_g, trns_b, trns_gray
  if trns then
    if ctype == 2 and #trns >= 6 then
      trns_r = trns:byte(1) * 256 + trns:byte(2)
      trns_g = trns:byte(3) * 256 + trns:byte(4)
      trns_b = trns:byte(5) * 256 + trns:byte(6)
    elseif ctype == 0 and #trns >= 2 then
      trns_gray = trns:byte(1) * 256 + trns:byte(2)
    end
  end
  local function put(x, y, row, col)
    local r, g, b, a = 0, 0, 0, 255
    if channels == 3 then
      r, g, b = row[col], row[col + 1], row[col + 2]
      if trns_r and r == trns_r and g == trns_g and b == trns_b then
        a = 0
      end
    elseif channels == 4 then
      r, g, b, a = row[col], row[col + 1], row[col + 2], row[col + 3]
    elseif channels == 1 then
      r, g, b = row[col], row[col], row[col]
      if trns_gray and r == trns_gray then
        a = 0
      end
    else
      r, g, b, a = row[col], row[col], row[col], row[col + 1]
    end
    local base = (y * w + x) * 4
    pixels[base + 1], pixels[base + 2], pixels[base + 3], pixels[base + 4] = r, g, b, a
  end
  if interlace == 0 then
    local rows = unfilter(raw, 1, w, h, channels, channels)
    if not rows then
      return nil
    end
    for y = 0, h - 1 do
      local row = rows[y + 1]
      for x = 0, w - 1 do
        put(x, y, row, x * channels + 1)
      end
    end
  elseif interlace == 1 then
    local x0 = { 0, 4, 0, 2, 0, 1, 0 }
    local y0 = { 0, 0, 4, 0, 2, 0, 1 }
    local dx = { 8, 8, 4, 4, 2, 2, 1 }
    local dy = { 8, 8, 8, 4, 4, 2, 2 }
    local offset = 1
    for p = 1, 7 do
      local pw = math.floor((w - x0[p] + dx[p] - 1) / dx[p])
      local ph = math.floor((h - y0[p] + dy[p] - 1) / dy[p])
      if pw > 0 and ph > 0 then
        local rows, next_pos = unfilter(raw, offset, pw, ph, channels, channels)
        if not rows then
          return nil
        end
        offset = next_pos
        for y = 0, ph - 1 do
          local row = rows[y + 1]
          for x = 0, pw - 1 do
            put(x0[p] + x * dx[p], y0[p] + y * dy[p], row, x * channels + 1)
          end
        end
      end
    end
  else
    return nil
  end
  local out = {}
  for i = 1, #pixels do
    out[i] = BYTE[pixels[i]]
  end
  return { w = w, h = h, pixels = table.concat(out) }
end

local B64 = {}
do
  local chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
  for i = 1, #chars do
    B64[chars:byte(i)] = i - 1
  end
end

local function url_decode(s)
  return (s:gsub('%%(%x%x)', function(h)
    return string.char(tonumber(h, 16))
  end))
end

local function base64_decode(s)
  s = s:gsub('%s+', '')
  local host = rawget(_ENV, 'ctx')
  local api = type(host) == 'table' and host.base64
  if type(api) == 'table' and type(api.decode) == 'function' then
    local ok, native = pcall(api.decode, api, s)
    if ok and type(native) == 'string' then
      return native
    end
  end
  local out, n = {}, 0
  local i, len = 1, #s
  while i <= len do
    local a = B64[s:byte(i) or 0]
    local b = B64[s:byte(i + 1) or 0]
    local c = s:sub(i + 2, i + 2) ~= '=' and B64[s:byte(i + 2) or 0] or nil
    local d = s:sub(i + 3, i + 3) ~= '=' and B64[s:byte(i + 3) or 0] or nil
    if not a or not b then
      break
    end
    local v = a * 262144 + b * 4096 + (c or 0) * 64 + (d or 0)
    out[n + 1] = BYTE[math.floor(v / 65536) % 256]
    n = n + 1
    if c then
      out[n + 1] = BYTE[math.floor(v / 256) % 256]
      n = n + 1
    end
    if d then
      out[n + 1] = BYTE[v % 256]
      n = n + 1
    end
    i = i + 4
  end
  return table.concat(out)
end

local function decode_data_uri(uri)
  if type(uri) ~= 'string' then
    return nil
  end
  local hit = CACHE[uri]
  if hit ~= nil then
    return hit or nil
  end
  local result = false
  if uri:sub(1, 5):lower() == 'data:' then
    local comma = uri:find(',', 6, true)
    if comma then
      local meta = uri:sub(6, comma - 1):lower()
      local payload = uri:sub(comma + 1)
      local bytes
      if meta:find(';base64', 1, true) then
        bytes = base64_decode(url_decode(payload))
      else
        bytes = url_decode(payload)
      end
      if bytes and bytes:sub(1, 8) == '\137PNG\r\n\26\n' then
        result = decode_png(bytes) or false
      elseif bytes and Svg.is_svg(bytes) then
        result = Svg.decode(bytes, { max_w = 256, max_h = 256 }) or false
      end
    end
  end
  cache_put(uri, result)
  return result or nil
end

Image.decode_data_uri = decode_data_uri

return Image
