-- RIFF/WEBP container walk.
-- Finds the VP8/VP8L payload or the VP8X canvas size. Chunks are padded to an
-- even length and every declared size is checked against the buffer.

local Source = dofile('src/image/source.lua')

local WebP = {}

local u32 = function(s, at)
  local a, b, c, d = s:byte(at), s:byte(at + 1), s:byte(at + 2), s:byte(at + 3)
  if not a or not b or not c or not d then
    return nil
  end
  return a + b * 256 + c * 65536 + d * 16777216
end

WebP.parse = function(data)
  local src = Source.of(data)
  if not Source.is(src) or src:sub(1, 4) ~= 'RIFF' or src:sub(9, 12) ~= 'WEBP' then
    return nil, 'not_webp'
  end
  local total = src:size()
  local at = 13
  local canvas_w, canvas_h, animated
  while at + 7 <= total do
    local kind = src:sub(at, at + 3)
    local size = u32(src, at + 4)
    if not size then
      return nil, 'truncated'
    end
    local body = at + 8
    if body + size - 1 > total then
      return nil, 'truncated'
    end
    if kind == 'VP8 ' then
      if size < 1 then
        return nil, 'truncated'
      end
      return {
        variant = 'vp8',
        data = src,
        start = body,
        size = size,
        width = canvas_w,
        height = canvas_h,
        animated = animated,
      }
    elseif kind == 'VP8L' then
      if size < 1 then
        return nil, 'truncated'
      end
      return {
        variant = 'vp8l',
        data = src,
        start = body,
        size = size,
        width = canvas_w,
        height = canvas_h,
        animated = animated,
      }
    elseif kind == 'VP8X' and size >= 10 then
      animated = src:byte(body) % 4 >= 2
      canvas_w = src:byte(body + 4) + src:byte(body + 5) * 256 + src:byte(body + 6) * 65536 + 1
      canvas_h = src:byte(body + 7) + src:byte(body + 8) * 256 + src:byte(body + 9) * 65536 + 1
    end
    at = body + size + (size % 2)
  end
  return nil, 'no_image'
end

return WebP
