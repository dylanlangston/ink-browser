local Text = {}

local function raw(font, s)
  return font:measure(s) or 0
end

local WIDTH, WCOUNT, WLIMIT = setmetatable({}, { __mode = 'k' }), 0, 512

Text.width = function(font, s)
  local bucket = WIDTH[font]
  if bucket and bucket[s] ~= nil then
    return bucket[s]
  end
  local w = raw(font, s)
  if not bucket or WCOUNT >= WLIMIT then
    if WCOUNT >= WLIMIT then
      WIDTH, WCOUNT = setmetatable({}, { __mode = 'k' }), 0
    end
    bucket = {}
    WIDTH[font] = bucket
  end
  bucket[s] = w
  WCOUNT = WCOUNT + 1
  return w
end

local WRAP, WRAP_COUNT, WRAP_LIMIT = setmetatable({}, { __mode = 'k' }), 0, 256
local SHORT, SHORT_COUNT, SHORT_LIMIT = setmetatable({}, { __mode = 'k' }), 0, 256

local function get3(store, font, width, s)
  local by_font = store[font]
  if not by_font then
    return nil
  end
  local by_width = by_font[width]
  return by_width and by_width[s]
end

local function put3(store, font, width, s, value, count, limit)
  if count >= limit then
    return count
  end
  local by_font = store[font]
  if not by_font then
    by_font = {}
    store[font] = by_font
  end
  local by_width = by_font[width]
  if not by_width then
    by_width = {}
    by_font[width] = by_width
  end
  by_width[s] = value
  return count + 1
end

Text.wrap = function(font, s, width)
  local hit = get3(WRAP, font, width, s)
  if hit then
    return hit
  end
  local lines, line = {}, ''
  for word in tostring(s or ''):gmatch('%S+') do
    local trial = line == '' and word or line .. ' ' .. word
    if line ~= '' and raw(font, trial) > width then
      lines[#lines + 1] = line
      line = word
    else
      line = trial
    end
  end
  if line ~= '' then
    lines[#lines + 1] = line
  end
  if WRAP_COUNT >= WRAP_LIMIT then
    WRAP, WRAP_COUNT = setmetatable({}, { __mode = 'k' }), 0
  end
  WRAP_COUNT = put3(WRAP, font, width, s, lines, WRAP_COUNT, WRAP_LIMIT)
  return lines
end

Text.short = function(font, s, width)
  s = tostring(s or '')
  if Text.width(font, s) <= width then
    return s
  end
  local hit = get3(SHORT, font, width, s)
  if hit then
    return hit
  end
  local ell = '…'
  local count = utf8.len(s) or #s
  local lo, hi, best = 1, count - 1, nil
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    local cut = utf8.offset(s, mid + 1)
    if cut then
      local trial = s:sub(1, cut - 1) .. ell
      if raw(font, trial) <= width then
        best = trial
        lo = mid + 1
      else
        hi = mid - 1
      end
    else
      hi = mid - 1
    end
  end
  local out = best or ell
  if SHORT_COUNT >= SHORT_LIMIT then
    SHORT, SHORT_COUNT = setmetatable({}, { __mode = 'k' }), 0
  end
  SHORT_COUNT = put3(SHORT, font, width, s, out, SHORT_COUNT, SHORT_LIMIT)
  return out
end

Text.scrolled = function(font, s, width, offset)
  s = tostring(s or '')
  if s == '' then
    return ''
  end
  local source = s .. '    ' .. s
  local start_cp = (offset or 0) + 1
  local total = utf8.len(source)
  local start = utf8.offset(source, start_cp)
  if not (total and start) then
    local lo, hi, stop = 1, #source, 0
    while lo <= hi do
      local mid = math.floor((lo + hi) / 2)
      if raw(font, source:sub(1, mid)) <= width then
        stop = mid
        lo = mid + 1
      else
        hi = mid - 1
      end
    end
    return source:sub(1, stop)
  end
  local maxk = total - start_cp + 1
  if maxk < 1 then
    start_cp, maxk = 1, total
  end
  start = utf8.offset(source, start_cp)
  local lo, hi, best = 1, maxk, 0
  while lo <= hi do
    local mid = math.floor((lo + hi) / 2)
    local cut = utf8.offset(source, start_cp + mid)
    local trial = source:sub(start, cut - 1)
    if raw(font, trial) <= width then
      best = mid
      lo = mid + 1
    else
      hi = mid - 1
    end
  end
  local cut = utf8.offset(source, start_cp + best)
  return source:sub(start, cut - 1)
end

return Text
