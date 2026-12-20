-- Shared one-byte strings so codecs avoid allocating string.char per pixel.
local Chars = {}

local byte_chars = {}
for i = 0, 255 do
  byte_chars[i] = string.char(i)
end
Chars.byte = byte_chars

return Chars
