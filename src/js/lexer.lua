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
}

local PUNC4 = { '>>>=' }
local PUNC3 = { '===', '!==', '>>>', '<<=', '>>=', '**=', '...' }
local PUNC2 = {
  '==',
  '!=',
  '<=',
  '>=',
  '&&',
  '||',
  '++',
  '--',
  '+=',
  '-=',
  '*=',
  '/=',
  '%=',
  '&=',
  '|=',
  '^=',
  '<<',
  '>>',
  '**',
  '=>',
  '??',
  '?.',
}
local PUNC1 = '+-*/%=<>!&|^~?:.,;()[]{}'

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

local function is_ident_start(b)
  return b and ((b >= 65 and b <= 90) or (b >= 97 and b <= 122) or b == 95 or b == 36 or b >= 128)
end

local function is_ident_part(b)
  return b and (is_ident_start(b) or (b >= 48 and b <= 57))
end

local function is_space(b)
  return b == 32 or b == 9 or b == 10 or b == 13 or b == 11 or b == 12 or b == 160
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
  while self.pos <= n do
    local b = s:byte(self.pos)
    if is_space(b) then
      if b == 10 then
        self.line = self.line + 1
      end
      self.pos = self.pos + 1
    elseif b == 47 and s:byte(self.pos + 1) == 47 then
      local nl = s:find('\n', self.pos + 2, true)
      self.pos = nl or (n + 1)
    elseif b == 47 and s:byte(self.pos + 1) == 42 then
      local close = s:find('*/', self.pos + 2, true)
      if not close then
        self:fail('unterminated comment')
      end
      for _ in s:sub(self.pos, close):gmatch('\n') do
        self.line = self.line + 1
      end
      self.pos = close + 2
    else
      break
    end
  end
end

local function scan_string(self)
  local s, quote = self.src, self.src:sub(self.pos, self.pos)
  local i = self.pos + 1
  local out = {}
  while i <= self.len do
    local c = s:sub(i, i)
    if c == quote then
      self.pos = i + 1
      return table.concat(out)
    elseif c == '\n' or c == '\r' then
      self:fail('newline in string')
    elseif c == '\\' then
      i = i + 1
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
      elseif e >= '0' and e <= '7' then
        local digits = e
        local j = i + 1
        while #digits < 3 do
          local d = s:sub(j, j)
          if d >= '0' and d <= '7' then
            digits = digits .. d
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
        i = i + #digits - 1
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
      i = i + 1
    else
      out[#out + 1] = c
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
  local s = self.src
  local i, in_class, out = self.pos + 1, false, {}
  while i <= self.len do
    local c = s:sub(i, i)
    if c == '\n' or c == '\r' then
      self:fail('unterminated regexp')
    elseif c == '\\' then
      out[#out + 1] = c .. s:sub(i + 1, i + 1)
      i = i + 2
    elseif c == '[' then
      in_class = true
      out[#out + 1] = c
      i = i + 1
    elseif c == ']' then
      in_class = false
      out[#out + 1] = c
      i = i + 1
    elseif c == '/' and not in_class then
      local flags = s:match('^[%a]*', i + 1)
      self.pos = i + 1 + #flags
      return table.concat(out), flags
    else
      out[#out + 1] = c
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
  if self.pos > self.len then
    self.type, self.value, self.flags = 'eof', nil, nil
    return self.type
  end
  local s = self.src
  local b = s:byte(self.pos)
  local prev_type, prev_value, regex_ok = self.type, self.value, self.regex_ok
  local function finish(kind, value, flags)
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
  if is_ident_start(b) then
    local start = self.pos
    self.pos = self.pos + 1
    while is_ident_part(s:byte(self.pos)) do
      self.pos = self.pos + 1
    end
    local word = s:sub(start, self.pos - 1)
    if KEYWORDS[word] then
      return finish('kw', word)
    end
    return finish('ident', word)
  end
  if
    (b >= 48 and b <= 57)
    or (b == 46 and s:byte(self.pos + 1) and s:byte(self.pos + 1) >= 48 and s:byte(self.pos + 1) <= 57)
  then
    local start = self.pos
    local hex = s:match('^0[xX](%x+)', self.pos)
    if hex then
      self.pos = self.pos + 2 + #hex
      return finish('num', tonumber(hex, 16))
    end
    while self.pos <= self.len do
      local c = s:sub(self.pos, self.pos)
      if
        c:match('[%d%.eE]') or ((c == '+' or c == '-') and s:sub(self.pos - 1, self.pos - 1):match('[eE]'))
      then
        self.pos = self.pos + 1
      else
        break
      end
    end
    local text = s:sub(start, self.pos - 1)
    local num = tonumber(text)
    if not num then
      self:fail('bad number ' .. text)
    end
    return finish('num', num)
  end
  if b == 34 or b == 39 then
    return finish('str', scan_string(self))
  end
  if b == 96 then
    self.pos = self.pos + 1
    return finish('tmpl', '`')
  end
  if b == 47 and regex_ok and s:byte(self.pos + 1) ~= 47 and s:byte(self.pos + 1) ~= 42 then
    local pattern, flags = scan_regex(self)
    return finish('regex', pattern, flags)
  end
  local rest = s:sub(self.pos, self.pos + 3)
  for _, p in ipairs(PUNC4) do
    if rest == p then
      self.pos = self.pos + 4
      return finish('punc', p)
    end
  end
  for _, p in ipairs(PUNC3) do
    if rest:sub(1, 3) == p then
      self.pos = self.pos + 3
      return finish('punc', p)
    end
  end
  for _, p in ipairs(PUNC2) do
    if rest:sub(1, 2) == p then
      self.pos = self.pos + 2
      return finish('punc', p)
    end
  end
  local c = s:sub(self.pos, self.pos)
  if PUNC1:find(c, 1, true) then
    self.pos = self.pos + 1
    return finish('punc', c)
  end
  local _ = prev_type
  local __ = prev_value
  self:fail('unexpected character ' .. string.format('%q', c))
end

if package and package.loaded then
  package.loaded['src/js/lexer.lua'] = Lexer
end

return Lexer
