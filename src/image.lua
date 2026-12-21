-- Magic-byte image sniffing.
-- The firmware decodes JPEG, PNG and BMP. GIF and WebP are routed through the
-- app's own decoders or fallbacks.

local Image = {}

Image.SNIFF_BYTES = 65536

local function skip_decl(data, at, limit)
  local quote, depth = nil, 0
  local i = at + 2
  while i <= limit do
    local c = data:byte(i)
    if quote then
      if c == quote then
        quote = nil
      end
    elseif c == 34 or c == 39 then
      quote = c
    elseif c == 91 then
      depth = depth + 1
    elseif c == 93 and depth > 0 then
      depth = depth - 1
    elseif c == 62 and depth == 0 then
      return i + 1
    end
    i = i + 1
  end
  return nil
end

function Image.svg_root(data, limit)
  if type(data) ~= 'string' or data == '' then
    return nil
  end
  limit = math.min(#data, tonumber(limit) or #data)
  local i = 1
  if data:sub(1, 3) == '\239\187\191' then
    i = 4
  end
  while i <= limit do
    local c = data:byte(i)
    if c == 32 or c == 9 or c == 10 or c == 13 then
      i = i + 1
    elseif data:sub(i, i + 3) == '<!--' then
      local e = data:find('-->', i + 4, true)
      if not e or e + 2 > limit then
        return nil
      end
      i = e + 3
    elseif data:sub(i, i + 1) == '<?' then
      local e = data:find('?>', i + 2, true)
      if not e or e + 1 > limit then
        return nil
      end
      i = e + 2
    elseif data:sub(i, i + 1) == '<!' then
      i = skip_decl(data, i, limit)
      if not i then
        return nil
      end
    elseif c == 60 then
      local tag = data:match('^<([%w:_%-]+)', i)
      if not tag then
        return nil
      end
      tag = tag:lower():match('([^:]+)$')
      if tag ~= 'svg' then
        return nil
      end
      local gt = data:find('>', i + #tag + 1, true)
      if not gt or gt > limit then
        return nil
      end
      return i, gt
    else
      return nil
    end
  end
  return nil
end

Image.format = function(data)
  if type(data) ~= 'string' or data == '' then
    return nil
  end
  local b1, b2 = data:byte(1), data:byte(2)
  if b1 == 0xFF and b2 == 0xD8 then
    return 'jpeg'
  end
  if data:sub(1, 8) == '\137PNG\r\n\26\n' then
    return 'png'
  end
  if data:sub(1, 2) == 'BM' then
    return 'bmp'
  end
  if data:sub(1, 4) == 'RIFF' and data:sub(9, 12) == 'WEBP' then
    return 'webp'
  end
  if data:sub(1, 4) == 'GIF8' then
    return 'gif'
  end
  if Image.svg_root(data, Image.SNIFF_BYTES) then
    return 'svg'
  end
  local head = data:sub(1, 512):gsub('^%s+', ''):lower()
  if head:match('^<!doctype') or head:match('^<html') then
    return 'html'
  end
end

return Image
