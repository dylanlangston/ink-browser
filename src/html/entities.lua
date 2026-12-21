-- HTML character references for text and attributes.
local Entities = {}

local NAMED = {
  amp = '&',
  lt = '<',
  gt = '>',
  quot = '"',
  apos = "'",
  nbsp = ' ',
  ndash = '\226\128\147',
  mdash = '\226\128\148',
  hellip = '\226\128\166',
  lsquo = '\226\128\152',
  rsquo = '\226\128\153',
  ldquo = '\226\128\156',
  rdquo = '\226\128\157',
  sbquo = '\226\128\154',
  bdquo = '\226\128\158',
  laquo = '\194\171',
  raquo = '\194\187',
  lsaquo = '\226\128\185',
  rsaquo = '\226\128\186',
  middot = '\194\183',
  bull = '\226\128\162',
  times = '\195\151',
  divide = '\195\183',
  minus = '\226\136\146',
  plusmn = '\194\177',
  deg = '\194\176',
  micro = '\194\181',
  para = '\194\182',
  sect = '\194\167',
  copy = '\194\169',
  reg = '\194\174',
  trade = '\226\132\162',
  euro = '\226\130\172',
  pound = '\194\163',
  yen = '\194\165',
  cent = '\194\162',
  curren = '\194\164',
  frac12 = '\194\189',
  frac14 = '\194\188',
  frac34 = '\194\190',
  sup2 = '\194\178',
  sup3 = '\194\179',
  shy = '',
  zwj = '',
  zwnj = '',
  thinsp = ' ',
  ensp = ' ',
  emsp = ' ',
  larr = '\226\134\144',
  rarr = '\226\134\146',
  uarr = '\226\134\145',
  darr = '\226\134\147',
  harr = '\226\134\148',
  le = '\226\137\164',
  ge = '\226\137\165',
  ne = '\226\137\160',
  asymp = '\226\137\136',
  infin = '\226\136\158',
  sum = '\226\136\145',
  prod = '\226\136\143',
  radic = '\226\136\154',
  part = '\226\136\130',
  nabla = '\226\136\135',
  isin = '\226\136\136',
  alpha = '\206\177',
  beta = '\206\178',
  gamma = '\206\179',
  delta = '\206\180',
  epsilon = '\206\181',
  theta = '\206\184',
  lambda = '\206\187',
  mu = '\206\188',
  pi = '\207\128',
  sigma = '\207\131',
  tau = '\207\132',
  phi = '\207\134',
  omega = '\207\137',
  Delta = '\206\148',
  Omega = '\206\169',
  spades = '\226\153\160',
  clubs = '\226\153\163',
  hearts = '\226\153\165',
  diams = '\226\153\166',
  check = '\226\156\147',
  cross = '\226\156\151',
  star = '\226\152\134',
  ensp_ = ' ',
  emsp_ = ' ',
}

local function encode(cp)
  if cp <= 0 or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) then
    return ''
  end
  if cp < 0x80 then
    return string.char(cp)
  elseif cp < 0x800 then
    return string.char(0xC0 + math.floor(cp / 0x40), 0x80 + cp % 0x40)
  elseif cp < 0x10000 then
    return string.char(0xE0 + math.floor(cp / 0x1000), 0x80 + math.floor(cp / 0x40) % 0x40, 0x80 + cp % 0x40)
  end
  return string.char(
    0xF0 + math.floor(cp / 0x40000),
    0x80 + math.floor(cp / 0x1000) % 0x40,
    0x80 + math.floor(cp / 0x40) % 0x40,
    0x80 + cp % 0x40
  )
end

function Entities.decode(text, keep_nbsp)
  if type(text) ~= 'string' or not text:find('&', 1, true) then
    return text or ''
  end
  return (
    text:gsub('&(#?[xX]?[%w]+);', function(body)
      if body:sub(1, 1) == '#' then
        local hex = body:match('^#[xX](%x+)$')
        if hex then
          return encode(tonumber(hex, 16) or 0)
        end
        local dec = body:match('^#(%d+)$')
        if dec then
          return encode(tonumber(dec, 10) or 0)
        end
        return '&' .. body .. ';'
      end
      local hit = NAMED[body]
      if hit ~= nil then
        if keep_nbsp and body == 'nbsp' then
          return '\194\160'
        end
        return hit
      end
      return '&' .. body .. ';'
    end)
  )
end

return Entities
