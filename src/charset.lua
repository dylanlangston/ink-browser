local Charset = {}

local CP1252 = {
  [0x80] = 0x20AC,
  [0x81] = 0x0081,
  [0x82] = 0x201A,
  [0x83] = 0x0192,
  [0x84] = 0x201E,
  [0x85] = 0x2026,
  [0x86] = 0x2020,
  [0x87] = 0x2021,
  [0x88] = 0x02C6,
  [0x89] = 0x2030,
  [0x8A] = 0x0160,
  [0x8B] = 0x2039,
  [0x8C] = 0x0152,
  [0x8D] = 0x008D,
  [0x8E] = 0x017D,
  [0x8F] = 0x008F,
  [0x90] = 0x0090,
  [0x91] = 0x2018,
  [0x92] = 0x2019,
  [0x93] = 0x201C,
  [0x94] = 0x201D,
  [0x95] = 0x2022,
  [0x96] = 0x2013,
  [0x97] = 0x2014,
  [0x98] = 0x02DC,
  [0x99] = 0x2122,
  [0x9A] = 0x0161,
  [0x9B] = 0x203A,
  [0x9C] = 0x0153,
  [0x9D] = 0x009D,
  [0x9E] = 0x017E,
  [0x9F] = 0x0178,
}

local function utf8_char(cp)
  if cp < 0x80 then
    return string.char(cp)
  elseif cp < 0x800 then
    return string.char(0xC0 + math.floor(cp / 64), 0x80 + cp % 64)
  elseif cp < 0x10000 then
    return string.char(0xE0 + math.floor(cp / 4096), 0x80 + math.floor(cp / 64) % 64, 0x80 + cp % 64)
  end
  return string.char(
    0xF0 + math.floor(cp / 262144),
    0x80 + math.floor(cp / 4096) % 64,
    0x80 + math.floor(cp / 64) % 64,
    0x80 + cp % 64
  )
end

local cp1252_map, latin1_map = {}, {}
for byte = 0x80, 0xFF do
  local ch = string.char(byte)
  cp1252_map[ch] = utf8_char(CP1252[byte] or byte)
  latin1_map[ch] = utf8_char(byte)
end

Charset.ALIASES = {
  ['utf-8'] = 'utf-8',
  utf8 = 'utf-8',
  ['windows-1252'] = 'windows-1252',
  ['cp1252'] = 'windows-1252',
  ['x-cp1252'] = 'windows-1252',
  ['iso-8859-1'] = 'iso-8859-1',
  ['iso8859-1'] = 'iso-8859-1',
  ['iso_8859-1'] = 'iso-8859-1',
  ['latin1'] = 'iso-8859-1',
  ['latin-1'] = 'iso-8859-1',
}

function Charset.normalize(name)
  if type(name) ~= 'string' then
    return nil
  end
  name = name:match('^%s*(.-)%s*$'):lower()
  local first = name:sub(1, 1)
  if first == '"' or first == "'" then
    name = name:sub(2)
  end
  local last = name:sub(-1)
  if last == '"' or last == "'" then
    name = name:sub(1, -2)
  end
  return Charset.ALIASES[name]
end

function Charset.sniff(html)
  if type(html) ~= 'string' then
    return nil
  end
  local head = html:sub(1, 2048):lower()
  local raw = head:match('<meta[^>]-charset%s*=%s*["\']?([%w%-_]+)')
  if not raw then
    raw = head:match('content%s*=%s*["\'][^"\']-charset%s*=%s*([%w%-_]+)')
  end
  return Charset.normalize(raw)
end

function Charset.from_headers(headers)
  if type(headers) ~= 'table' then
    return nil
  end
  local ctype
  for k, v in pairs(headers) do
    if tostring(k):lower() == 'content-type' and type(v) == 'string' then
      ctype = v
      break
    end
  end
  if not ctype then
    return nil
  end
  local raw = ctype:match('[;%s][Cc][Hh][Aa][Rr][Ss][Ee][Tt]%s*=%s*([^;%s]+)')
    or ctype:match('^[Cc][Hh][Aa][Rr][Ss][Ee][Tt]%s*=%s*([^;%s]+)')
  return Charset.normalize(raw)
end

function Charset.decode(text, charset)
  if type(text) ~= 'string' or text == '' then
    return text or ''
  end
  local name = Charset.normalize(charset)
  if name == 'windows-1252' then
    return (text:gsub('[\128-\255]', cp1252_map))
  elseif name == 'iso-8859-1' then
    return (text:gsub('[\128-\255]', latin1_map))
  end
  if name == 'utf-8' and text:sub(1, 3) == '\239\187\191' then
    return text:sub(4)
  end
  return text
end

return Charset
