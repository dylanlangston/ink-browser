if package and package.loaded and package.loaded['src/js/lexer.lua'] then
  return package.loaded['src/js/lexer.lua']
end

-- JavaScript lexer: numbers, strings, identifiers, operators and regex literals.
local Lexer = {}
Lexer.__index = Lexer

local KEYWORDS = {
  ['break'] = true,
  ['case'] = true,
  ['catch'] = true,
  ['class'] = true,
  ['const'] = true,
  ['continue'] = true,
  ['debugger'] = true,
  ['default'] = true,
  ['delete'] = true,
  ['do'] = true,
  ['else'] = true,
  ['extends'] = true,
  ['finally'] = true,
  ['for'] = true,
  ['function'] = true,
  ['if'] = true,
  ['in'] = true,
  ['instanceof'] = true,
  ['let'] = true,
  ['new'] = true,
  ['of'] = true,
  ['return'] = true,
  ['super'] = true,
  ['switch'] = true,
  ['this'] = true,
  ['throw'] = true,
  ['try'] = true,
  ['typeof'] = true,
  ['var'] = true,
  ['void'] = true,
  ['while'] = true,
  ['with'] = true,
  ['await'] = true,
  ['true'] = true,
  ['false'] = true,
  ['null'] = true,
}

local REGEX_AFTER_KW = {
  ['return'] = true,
  ['throw'] = true,
  ['case'] = true,
  ['delete'] = true,
  ['typeof'] = true,
  ['void'] = true,
  ['in'] = true,
  ['instanceof'] = true,
  ['new'] = true,
  ['else'] = true,
  ['do'] = true,
  ['await'] = true,
}

local PUNC1 = '+-*/%=<>!&|^~?:.,;()[]{}'
local SINGLE_PUNC = {}
for i = 1, #PUNC1 do
  local b = PUNC1:byte(i)
  SINGLE_PUNC[b] = PUNC1:sub(i, i)
end

local function utf8_char(cp)
  if cp < 0 or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF) then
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
Lexer.utf8_char = utf8_char

local IDENT_START = {}
for b = 65, 90 do
  IDENT_START[b] = true
end
for b = 97, 122 do
  IDENT_START[b] = true
end
IDENT_START[95] = true
IDENT_START[36] = true
for b = 128, 255 do
  IDENT_START[b] = true
end
local IDENT_PART = {}
IDENT_PART[36] = true
for b = 48, 57 do
  IDENT_PART[b] = true
end
for b = 65, 90 do
  IDENT_PART[b] = true
end
IDENT_PART[95] = true
for b = 97, 122 do
  IDENT_PART[b] = true
end
for b = 128, 255 do
  IDENT_PART[b] = true
end

function Lexer.new(src)
  return setmetatable({
    src = src,
    pos = 1,
    len = #src,
    line = 1,
    type = nil,
    value = nil,
    flags = nil,
    regex_ok = true,
  }, Lexer)
end

function Lexer:fail(msg)
  error('SyntaxError: ' .. msg .. ' (line ' .. self.line .. ')', 0)
end

function Lexer:skip_space()
  local s, n = self.src, self.len
  local pos, line = self.pos, self.line
  while pos <= n do
    local b = s:byte(pos)
    if b == 32 or b == 9 or b == 10 or b == 13 or b == 11 or b == 12 or b == 160 then
      if b == 10 then
        line = line + 1
      end
      pos = pos + 1
    elseif b == 47 then
      local b2 = s:byte(pos + 1)
      if b2 == 47 then
        pos = s:find('\n', pos + 2, true) or (n + 1)
      elseif b2 == 42 then
        local close = s:find('*/', pos + 2, true)
        if not close then
          self.pos, self.line = pos, line
          self:fail('unterminated comment')
        end
        for _ in s:sub(pos, close):gmatch('\n') do
          line = line + 1
        end
        pos = close + 2
      else
        break
      end
    else
      break
    end
  end
  self.pos, self.line = pos, line
end

local function scan_string(self)
  local s, n = self.src, self.len
  local start = self.pos
  local quote = s:byte(start)
  local i = start + 1
  local chunk = i
  local out
  while i <= n do
    local b = s:byte(i)
    if b == quote then
      if not out then
        self.pos = i + 1
        return s:sub(chunk, i - 1)
      end
      if i > chunk then
        out[#out + 1] = s:sub(chunk, i - 1)
      end
      self.pos = i + 1
      return table.concat(out)
    elseif b == 10 or b == 13 then
      self:fail('newline in string')
    elseif b == 92 then
      if not out then
        out = {}
      end
      if i > chunk then
        out[#out + 1] = s:sub(chunk, i - 1)
      end
      i = i + 1
      local e = s:byte(i)
      if e == 110 then
        out[#out + 1] = '\n'
        i = i + 1
      elseif e == 114 then
        out[#out + 1] = '\r'
        i = i + 1
      elseif e == 116 then
        out[#out + 1] = '\t'
        i = i + 1
      elseif e == 98 then
        out[#out + 1] = '\b'
        i = i + 1
      elseif e == 102 then
        out[#out + 1] = '\f'
        i = i + 1
      elseif e == 118 then
        out[#out + 1] = '\v'
        i = i + 1
      elseif e and e >= 48 and e <= 55 then
        local digits = s:sub(i, i)
        local j = i + 1
        while #digits < 3 do
          local d = s:byte(j)
          if d and d >= 48 and d <= 55 then
            digits = digits .. s:sub(j, j)
            j = j + 1
          else
            break
          end
        end
        local code = tonumber(digits, 8) or 0
        if code > 255 then
          code = code % 256
        end
        out[#out + 1] = string.char(code)
        i = i + #digits
      elseif e == 10 then
        self.line = self.line + 1
        i = i + 1
      elseif e == 13 then
        if s:byte(i + 1) == 10 then
          i = i + 1
        end
        self.line = self.line + 1
        i = i + 1
      elseif e == 120 then
        local hex = s:sub(i + 1, i + 2)
        if not hex:match('^%x%x$') then
          self:fail('bad hex escape')
        end
        out[#out + 1] = string.char(tonumber(hex, 16))
        i = i + 3
      elseif e == 117 then
        if s:byte(i + 1) == 123 then
          local close = s:find('}', i + 2, true)
          if not close then
            self:fail('bad unicode escape')
          end
          local cp = tonumber(s:sub(i + 2, close - 1), 16)
          if not cp then
            self:fail('bad unicode escape')
          end
          out[#out + 1] = utf8_char(cp)
          i = close + 1
        else
          local hex = s:sub(i + 1, i + 4)
          if not hex:match('^%x%x%x%x$') then
            self:fail('bad unicode escape')
          end
          out[#out + 1] = utf8_char(tonumber(hex, 16))
          i = i + 5
        end
      else
        if e then
          out[#out + 1] = string.char(e)
        end
        i = i + 1
      end
      chunk = i
    else
      i = i + 1
    end
  end
  self:fail('unterminated string')
end

local function append_escape(out, self, i)
  local s = self.src
  local e = s:sub(i, i)
  if e == 'n' then
    out[#out + 1] = '\n'
  elseif e == 'r' then
    out[#out + 1] = '\r'
  elseif e == 't' then
    out[#out + 1] = '\t'
  elseif e == 'b' then
    out[#out + 1] = '\b'
  elseif e == 'f' then
    out[#out + 1] = '\f'
  elseif e == 'v' then
    out[#out + 1] = '\v'
  elseif e == '0' then
    out[#out + 1] = '\0'
  elseif e == '\n' then
    self.line = self.line + 1
  elseif e == '\r' then
    if s:sub(i + 1, i + 1) == '\n' then
      i = i + 1
    end
    self.line = self.line + 1
  elseif e == 'x' then
    local hex = s:sub(i + 1, i + 2)
    if not hex:match('^%x%x$') then
      self:fail('bad hex escape')
    end
    out[#out + 1] = string.char(tonumber(hex, 16))
    i = i + 2
  elseif e == 'u' then
    if s:sub(i + 1, i + 1) == '{' then
      local close = s:find('}', i + 2, true)
      if not close then
        self:fail('bad unicode escape')
      end
      local cp = tonumber(s:sub(i + 2, close - 1), 16)
      if not cp then
        self:fail('bad unicode escape')
      end
      out[#out + 1] = utf8_char(cp)
      i = close
    else
      local hex = s:sub(i + 1, i + 4)
      if not hex:match('^%x%x%x%x$') then
        self:fail('bad unicode escape')
      end
      out[#out + 1] = utf8_char(tonumber(hex, 16))
      i = i + 4
    end
  else
    out[#out + 1] = e
  end
  return i + 1
end

local function scan_regex(self)
  local s, n = self.src, self.len
  local i = self.pos + 1
  local chunk = i
  local in_class = false
  local out = {}
  while i <= n do
    local b = s:byte(i)
    if b == 10 or b == 13 then
      self:fail('unterminated regexp')
    elseif b == 92 then
      if i > chunk then
        out[#out + 1] = s:sub(chunk, i - 1)
      end
      out[#out + 1] = s:sub(i, i + 1)
      i = i + 2
      chunk = i
    elseif b == 91 then
      in_class = true
      i = i + 1
    elseif b == 93 then
      in_class = false
      i = i + 1
    elseif b == 47 and not in_class then
      if i > chunk then
        out[#out + 1] = s:sub(chunk, i - 1)
      end
      local flags = s:match('^[%a]*', i + 1)
      self.pos = i + 1 + #flags
      return table.concat(out), flags
    else
      i = i + 1
    end
  end
  self:fail('unterminated regexp')
end

function Lexer:template_chunk()
  local s, out = self.src, {}
  while self.pos <= self.len do
    local c = s:sub(self.pos, self.pos)
    if c == '`' then
      self.pos = self.pos + 1
      return table.concat(out), false
    elseif c == '$' and s:sub(self.pos + 1, self.pos + 1) == '{' then
      self.pos = self.pos + 2
      return table.concat(out), true
    elseif c == '\\' then
      self.pos = append_escape(out, self, self.pos + 1)
    else
      if c == '\n' then
        self.line = self.line + 1
      elseif c == '\r' then
        if s:sub(self.pos + 1, self.pos + 1) == '\n' then
          self.pos = self.pos + 1
        end
        c = '\n'
        self.line = self.line + 1
      end
      out[#out + 1] = c
      self.pos = self.pos + 1
    end
  end
  self:fail('unterminated template')
end

function Lexer:next()
  self:skip_space()
  local pos = self.pos
  local s, n = self.src, self.len
  if pos > n then
    self.type, self.value, self.flags = 'eof', nil, nil
    return self.type
  end
  local b = s:byte(pos)
  local regex_ok = self.regex_ok
  local kind, value, flags
  local b2, b3, b4, tok, adv
  b2 = s:byte(pos + 1)
  if IDENT_START[b] then
    local start = pos
    local stop = start + 1
    while IDENT_PART[s:byte(stop)] do
      stop = stop + 1
    end
    self.pos = stop
    local word = s:sub(start, stop - 1)
    kind = KEYWORDS[word] and 'kw' or 'ident'
    value = word
  elseif (b >= 48 and b <= 57) or (b == 46 and b2 and b2 >= 48 and b2 <= 57) then
    local start = pos
    local hex = b == 48 and (b2 == 120 or b2 == 88) and s:match('^0[xX](%x+)', start) or nil
    if hex then
      self.pos = start + 2 + #hex
      kind = 'num'
      value = tonumber(hex, 16)
    else
      local i = start
      while i <= n do
        local c = s:byte(i)
        if (c >= 48 and c <= 57) or c == 46 or c == 101 or c == 69 then
          i = i + 1
        elseif c == 43 or c == 45 then
          local p = s:byte(i - 1)
          if p == 101 or p == 69 then
            i = i + 1
          else
            break
          end
        else
          break
        end
      end
      local text = s:sub(start, i - 1)
      local num = tonumber(text)
      if not num then
        self.pos = i
        self:fail('bad number ' .. text)
      end
      self.pos = i
      kind = 'num'
      value = num
    end
  elseif b == 34 or b == 39 then
    kind = 'str'
    value = scan_string(self)
  elseif b == 96 then
    self.pos = pos + 1
    kind = 'tmpl'
    value = '`'
  elseif b == 47 and regex_ok and b2 ~= 47 and b2 ~= 42 then
    local pattern
    pattern, flags = scan_regex(self)
    kind = 'regex'
    value = pattern
  else
    b3 = s:byte(pos + 2)
    b4 = s:byte(pos + 3)
    if b == 62 then
      if b2 == 62 then
        if b3 == 62 then
          if b4 == 61 then
            tok, adv = '>>>=', 4
          else
            tok, adv = '>>>', 3
          end
        elseif b3 == 61 then
          tok, adv = '>>=', 3
        else
          tok, adv = '>>', 2
        end
      elseif b2 == 61 then
        tok, adv = '>=', 2
      else
        tok, adv = '>', 1
      end
    elseif b == 60 then
      if b2 == 60 then
        if b3 == 61 then
          tok, adv = '<<=', 3
        else
          tok, adv = '<<', 2
        end
      elseif b2 == 61 then
        tok, adv = '<=', 2
      else
        tok, adv = '<', 1
      end
    elseif b == 61 then
      if b2 == 61 then
        if b3 == 61 then
          tok, adv = '===', 3
        else
          tok, adv = '==', 2
        end
      elseif b2 == 62 then
        tok, adv = '=>', 2
      else
        tok, adv = '=', 1
      end
    elseif b == 33 then
      if b2 == 61 then
        if b3 == 61 then
          tok, adv = '!==', 3
        else
          tok, adv = '!=', 2
        end
      else
        tok, adv = '!', 1
      end
    elseif b == 43 then
      if b2 == 43 then
        tok, adv = '++', 2
      elseif b2 == 61 then
        tok, adv = '+=', 2
      else
        tok, adv = '+', 1
      end
    elseif b == 45 then
      if b2 == 45 then
        tok, adv = '--', 2
      elseif b2 == 61 then
        tok, adv = '-=', 2
      else
        tok, adv = '-', 1
      end
    elseif b == 42 then
      if b2 == 42 then
        if b3 == 61 then
          tok, adv = '**=', 3
        else
          tok, adv = '**', 2
        end
      elseif b2 == 61 then
        tok, adv = '*=', 2
      else
        tok, adv = '*', 1
      end
    elseif b == 47 then
      if b2 == 61 then
        tok, adv = '/=', 2
      else
        tok, adv = '/', 1
      end
    elseif b == 37 then
      if b2 == 61 then
        tok, adv = '%=', 2
      else
        tok, adv = '%', 1
      end
    elseif b == 38 then
      if b2 == 38 then
        tok, adv = '&&', 2
      elseif b2 == 61 then
        tok, adv = '&=', 2
      else
        tok, adv = '&', 1
      end
    elseif b == 124 then
      if b2 == 124 then
        tok, adv = '||', 2
      elseif b2 == 61 then
        tok, adv = '|=', 2
      else
        tok, adv = '|', 1
      end
    elseif b == 94 then
      if b2 == 61 then
        tok, adv = '^=', 2
      else
        tok, adv = '^', 1
      end
    elseif b == 63 then
      if b2 == 63 then
        tok, adv = '??', 2
      elseif b2 == 46 then
        tok, adv = '?.', 2
      else
        tok, adv = '?', 1
      end
    elseif b == 46 then
      if b2 == 46 and b3 == 46 then
        tok, adv = '...', 3
      else
        tok, adv = '.', 1
      end
    else
      tok = SINGLE_PUNC[b]
      if tok then
        adv = 1
      end
    end
    if tok then
      self.pos = pos + adv
      kind = 'punc'
      value = tok
    else
      self:fail('unexpected character ' .. string.format('%q', s:sub(pos, pos)))
    end
  end
  self.type, self.value, self.flags = kind, value, flags
  if kind == 'num' or kind == 'str' or kind == 'regex' or kind == 'ident' then
    self.regex_ok = false
  elseif kind == 'kw' then
    self.regex_ok = REGEX_AFTER_KW[value] == true
  elseif kind == 'punc' then
    self.regex_ok = value ~= ')' and value ~= ']' and value ~= '}' and value ~= '++' and value ~= '--'
  else
    self.regex_ok = true
  end
  return kind
end

if package and package.loaded then
  package.loaded['src/js/lexer.lua'] = Lexer
end

return Lexer
