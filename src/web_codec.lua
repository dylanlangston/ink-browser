local Codec = {}

function Codec.encode(s)
  s = tostring(s or '')
  return (s:gsub('[^%w%-%._~]', function(c)
    return string.format('%%%02X', c:byte())
  end))
end

function Codec.decode(s)
  s = tostring(s or '')
  return (s:gsub('%%(%x%x)', function(h)
    return string.char(tonumber(h, 16))
  end))
end

function Codec.field(s)
  s = tostring(s or '')
  return (s:gsub('[%%\t\r\n%z]', function(c)
    return string.format('%%%02X', c:byte())
  end))
end

function Codec.unfield(s)
  return Codec.decode(s)
end

function Codec.hash(s)
  s = tostring(s or '')
  local h1, h2 = 0, 0
  for i = 1, #s do
    local b = s:byte(i)
    h1 = (h1 * 31 + b) % 65521
    h2 = (h2 * 33 + b) % 65519
  end
  return string.format('%04x%04x', h1, h2)
end

return Codec
