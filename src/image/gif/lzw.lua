-- GIF LZW.
-- Codes are packed LSB-first and grow from min_size+1 up to 12 bits. A clear
-- code resets the dictionary; the "code == next" case is the KwKwK quirk.
-- The code size must be 2..8 (GIF89a) and the table stops at 4096 entries.
-- Entries live in prefix/suffix/first arrays rather than concatenated strings,
-- and output is flushed in 1 KB chunks so the heap grows with the image, not
-- with the square of the dictionary depth.

local Async = dofile('src/async.lua')

local LZW = {}

local MAX_CODE = 4096
local OUT_CHUNK = 1024
LZW.MAX_OUTPUT = 1048576
local POW2 = {}
for i = 0, 24 do
  POW2[i] = 2 ^ i
end

local unpack = rawget(table, 'unpack')

LZW.decode = function(data, min_size, opts)
  opts = opts or {}
  if
    type(data) ~= 'string'
    or type(min_size) ~= 'number'
    or min_size < 2
    or min_size > 8
    or min_size % 1 ~= 0
  then
    return ''
  end
  local max_out = opts.max_out or LZW.MAX_OUTPUT
  local token = opts.token
  local out_len = 0
  local clear = 2 ^ min_size
  local stop = clear + 1
  local prefix, suffix, first = {}, {}, {}
  for i = 0, clear - 1 do
    suffix[i], first[i] = i, i
  end
  local size = clear + 2
  local code_size = min_size + 1
  local pow = POW2[code_size]
  local prev
  local stack, top = {}, 0
  local parts, buf, blen = {}, {}, 0
  local byte, char = string.byte, string.char
  local total = #data
  local pos, bitbuf, bitcount = 1, 0, 0
  local ck = 512
  while true do
    if bitcount < code_size and pos > total then
      break
    end
    while bitcount < code_size do
      bitbuf = bitbuf + byte(data, pos) * POW2[bitcount]
      pos = pos + 1
      bitcount = bitcount + 8
    end
    local code = bitbuf % pow
    bitbuf = (bitbuf - code) / pow
    bitcount = bitcount - code_size
    ck = ck - 1
    if ck == 0 then
      ck = 512
      Async.checkpoint()
      if token and token.cancelled then
        return nil, 'cancelled'
      end
    end
    if code == stop then
      break
    elseif code == clear then
      size = clear + 2
      code_size = min_size + 1
      pow = POW2[code_size]
      prev = nil
    elseif code < clear then
      out_len = out_len + 1
      if out_len > max_out then
        return nil, 'too_large'
      end
      blen = blen + 1
      buf[blen] = code
      if blen == OUT_CHUNK then
        parts[#parts + 1] = char(unpack(buf, 1, OUT_CHUNK))
        blen = 0
      end
      if prev and size < MAX_CODE then
        prefix[size], suffix[size], first[size] = prev, code, first[prev]
        size = size + 1
        if size == pow and code_size < 12 then
          code_size = code_size + 1
          pow = POW2[code_size]
        end
      end
      prev = code
    elseif code < size then
      top = 0
      local c = code
      while c >= clear do
        top = top + 1
        stack[top] = suffix[c]
        c = prefix[c]
      end
      top = top + 1
      stack[top] = c
      out_len = out_len + top
      if out_len > max_out then
        return nil, 'too_large'
      end
      for i = top, 1, -1 do
        blen = blen + 1
        buf[blen] = stack[i]
        if blen == OUT_CHUNK then
          parts[#parts + 1] = char(unpack(buf, 1, OUT_CHUNK))
          blen = 0
        end
      end
      if prev and size < MAX_CODE then
        prefix[size], suffix[size], first[size] = prev, first[code], first[prev]
        size = size + 1
        if size == pow and code_size < 12 then
          code_size = code_size + 1
          pow = POW2[code_size]
        end
      end
      prev = code
    elseif code == size and prev then
      prefix[size], suffix[size], first[size] = prev, first[prev], first[prev]
      top = 0
      local c = size
      while c >= clear do
        top = top + 1
        stack[top] = suffix[c]
        c = prefix[c]
      end
      top = top + 1
      stack[top] = c
      out_len = out_len + top
      if out_len > max_out then
        return nil, 'too_large'
      end
      for i = top, 1, -1 do
        blen = blen + 1
        buf[blen] = stack[i]
        if blen == OUT_CHUNK then
          parts[#parts + 1] = char(unpack(buf, 1, OUT_CHUNK))
          blen = 0
        end
      end
      size = size + 1
      if size == pow and code_size < 12 then
        code_size = code_size + 1
        pow = POW2[code_size]
      end
      prev = code
    else
      break
    end
  end
  if blen > 0 then
    parts[#parts + 1] = char(unpack(buf, 1, blen))
  end
  return table.concat(parts)
end

return LZW
