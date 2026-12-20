-- Magic-byte image sniffing.
-- The firmware decodes JPEG, PNG and BMP. GIF and WebP are routed through the
-- app's own decoders or fallbacks.

local Image = {}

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
  local head = data:sub(1, 512):gsub('^%s+', ''):lower()
  if head:match('^<svg') or (head:match('^<%?xml') and head:find('<svg', 1, true)) then
    return 'svg'
  end
  if head:match('^<!doctype') or head:match('^<html') then
    return 'html'
  end
end

return Image
