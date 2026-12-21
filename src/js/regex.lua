if package and package.loaded and package.loaded['src/js/regex.lua'] then
  return package.loaded['src/js/regex.lua']
end

local Regex = {}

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

local function parse_escape_common(p, i)
  local s = p.p
  local c = s:sub(i, i)
  if c == 'n' then
    return '\n', i + 1
  elseif c == 'r' then
    return '\r', i + 1
  elseif c == 't' then
    return '\t', i + 1
  elseif c == 'f' then
    return '\f', i + 1
  elseif c == 'v' then
    return '\v', i + 1
  elseif c == '0' then
    return '\0', i + 1
  elseif c == 'b' then
    return '\b', i + 1
  elseif c == 'x' then
    local h = s:sub(i + 1, i + 2)
    if not h:match('^%x%x$') then
      p:fail('bad hex escape')
    end
    return string.char(tonumber(h, 16)), i + 3
  elseif c == 'u' then
    if s:sub(i + 1, i + 1) == '{' then
      local close = s:find('}', i + 2, true)
      if not close then
        p:fail('bad unicode escape')
      end
      local cp = tonumber(s:sub(i + 2, close - 1), 16)
      if not cp then
        p:fail('bad unicode escape')
      end
      return utf8_char(cp), close + 1
    end
    local h = s:sub(i + 1, i + 4)
    if not h:match('^%x%x%x%x$') then
      p:fail('bad unicode escape')
    end
    return utf8_char(tonumber(h, 16)), i + 5
  elseif c == 'c' then
    local letter = s:sub(i + 1, i + 1)
    if not letter:match('^%a$') then
      p:fail('bad control escape')
    end
    return string.char(letter:upper():byte() % 32), i + 2
  end
  return c, i + 1
end

local Parser = {}
Parser.__index = Parser

local function new_parser(pattern, flags)
  return setmetatable({
    p = pattern,
    i = 1,
    n = #pattern,
    flags = flags,
    groups = 0,
    names = {},
    depth = 0,
  }, Parser)
end

function Parser:fail(msg)
  error('invalid regexp: ' .. msg, 0)
end

function Parser:peek(k)
  local at = self.i + (k or 0)
  if at > self.n then
    return ''
  end
  return self.p:sub(at, at)
end

local parse_atom
local parse_seq

local function parse_alt(p)
  local opts = {}
  opts[1] = parse_seq(p)
  while p:peek() == '|' do
    p.i = p.i + 1
    opts[#opts + 1] = parse_seq(p)
  end
  if #opts == 1 then
    return opts[1]
  end
  return { t = 'alt', opts = opts }
end

local function parse_quant(p, atom)
  local c = p:peek()
  local min, max = nil, nil
  if c == '*' then
    min, max = 0, 1000
    p.i = p.i + 1
  elseif c == '+' then
    min, max = 1, 1000
    p.i = p.i + 1
  elseif c == '?' then
    min, max = 0, 1
    p.i = p.i + 1
  elseif c == '{' then
    local rest = p.p:sub(p.i)
    local a = rest:match('^{(%d+)}')
    local lo = rest:match('^{(%d+),}')
    local lo2, hi2 = rest:match('^{(%d+),(%d+)}')
    if a then
      min, max = tonumber(a), tonumber(a)
      p.i = p.i + #a + 2
    elseif lo2 then
      min, max = tonumber(lo2), tonumber(hi2)
      p.i = p.i + #lo2 + #hi2 + 3
    elseif lo then
      min, max = tonumber(lo), 1000
      p.i = p.i + #lo + 2
    end
    if min then
      if max < min then
        p:fail('quantifier range out of order')
      end
      min = math.min(min, 1000)
      max = math.min(max, 1000)
    end
  end
  if not min then
    return atom
  end
  local greedy = true
  if p:peek() == '?' then
    greedy = false
    p.i = p.i + 1
  end
  return { t = 'rep', atom = atom, min = min, max = max, greedy = greedy }
end

local function parse_class(p)
  p.i = p.i + 1
  local neg = false
  if p:peek() == '^' then
    neg = true
    p.i = p.i + 1
  end
  local tokens = {}
  while p.i <= p.n and p:peek() ~= ']' do
    local c = p:peek()
    if c == '\\' then
      p.i = p.i + 1
      local e = p:peek()
      if e == 'd' or e == 'D' or e == 's' or e == 'S' or e == 'w' or e == 'W' then
        tokens[#tokens + 1] = { k = 'set', kind = e }
        p.i = p.i + 1
      else
        local ch
        ch, p.i = parse_escape_common(p, p.i)
        tokens[#tokens + 1] = { k = 'char', c = ch }
      end
    else
      tokens[#tokens + 1] = { k = 'char', c = c }
      p.i = p.i + 1
    end
  end
  if p:peek() ~= ']' then
    p:fail('unterminated character class')
  end
  p.i = p.i + 1
  local items = {}
  local j = 1
  while j <= #tokens do
    local tok = tokens[j]
    local dash = tokens[j + 1]
    local hi = tokens[j + 2]
    if tok.k == 'char' and dash and dash.k == 'char' and dash.c == '-' and hi and hi.k == 'char' then
      items[#items + 1] = { t = 'range', lo = tok.c, hi = hi.c }
      j = j + 3
    else
      if tok.k == 'char' then
        items[#items + 1] = { t = 'char', c = tok.c }
      else
        items[#items + 1] = { t = 'set', kind = tok.kind }
      end
      j = j + 1
    end
  end
  return { t = 'class', neg = neg, items = items }
end

function parse_seq(p)
  local items = {}
  while p.i <= p.n do
    local c = p:peek()
    if c == ')' or c == '|' then
      break
    end
    local atom = parse_atom(p)
    atom = parse_quant(p, atom)
    items[#items + 1] = atom
  end
  return { t = 'seq', items = items }
end

local function parse_group_body(p)
  p.depth = p.depth + 1
  if p.depth > 32 then
    p:fail('regexp nesting too deep')
  end
  local body = parse_alt(p)
  p.depth = p.depth - 1
  if p:peek() ~= ')' then
    p:fail('unmatched parenthesis')
  end
  p.i = p.i + 1
  return body
end

function parse_atom(p)
  local c = p:peek()
  if c == '' then
    p:fail('unexpected end')
  elseif c == '(' then
    p.i = p.i + 1
    if p:peek() == '?' then
      p.i = p.i + 1
      local kind = p:peek()
      if kind == ':' then
        p.i = p.i + 1
        return { t = 'group', idx = nil, body = parse_group_body(p) }
      elseif kind == '=' or kind == '!' then
        p.i = p.i + 1
        return { t = 'look', neg = kind == '!', body = parse_group_body(p) }
      elseif kind == '<' then
        p.i = p.i + 1
        if p:peek() == '=' or p:peek() == '!' then
          p:fail('lookbehind is not supported')
        end
        local close = p.p:find('>', p.i, true)
        if not close then
          p:fail('bad group name')
        end
        local name = p.p:sub(p.i, close - 1)
        if not name:match('^[%a_$][%w_$]*$') then
          p:fail('bad group name')
        end
        p.i = close + 1
        p.groups = p.groups + 1
        if p.groups > 64 then
          p:fail('too many groups')
        end
        local idx = p.groups
        if p.names[name] then
          p:fail('duplicate group name')
        end
        p.names[name] = idx
        return { t = 'group', idx = idx, body = parse_group_body(p) }
      else
        p:fail('unsupported group syntax')
      end
    end
    p.groups = p.groups + 1
    if p.groups > 64 then
      p:fail('too many groups')
    end
    local idx = p.groups
    return { t = 'group', idx = idx, body = parse_group_body(p) }
  elseif c == '[' then
    return parse_class(p)
  elseif c == '.' then
    p.i = p.i + 1
    return { t = 'dot' }
  elseif c == '^' or c == '$' then
    p.i = p.i + 1
    return { t = 'anchor', kind = c }
  elseif c == '\\' then
    p.i = p.i + 1
    local e = p:peek()
    if e == 'd' or e == 'D' or e == 's' or e == 'S' or e == 'w' or e == 'W' then
      p.i = p.i + 1
      return { t = 'class', neg = false, items = { { t = 'set', kind = e } } }
    elseif e == 'b' or e == 'B' then
      p.i = p.i + 1
      return { t = 'boundary', neg = e == 'B' }
    elseif e == 'k' and p.p:sub(p.i + 1, p.i + 1) == '<' then
      local close = p.p:find('>', p.i + 2, true)
      if not close then
        p:fail('bad backreference')
      end
      local name = p.p:sub(p.i + 2, close - 1)
      p.i = close + 1
      return { t = 'namedref', name = name }
    elseif e:match('^[1-9]$') then
      local j = p.i
      while p.p:sub(j, j):match('^%d$') do
        j = j + 1
      end
      local idx = tonumber(p.p:sub(p.i, j - 1))
      p.i = j
      return { t = 'backref', idx = idx }
    elseif e == '' then
      p:fail('trailing backslash')
    end
    local ch
    ch, p.i = parse_escape_common(p, p.i)
    return { t = 'lit', c = ch, raw = ch == e }
  elseif c == '*' or c == '+' or c == '?' then
    p:fail('nothing to repeat')
  end
  p.i = p.i + 1
  return { t = 'lit', c = c }
end

local function is_word(c)
  return c ~= '' and c:match('^[%w_]$') ~= nil
end

local function class_set_match(kind, c)
  if kind == 'd' then
    return c:match('^%d$') ~= nil
  elseif kind == 'D' then
    return c:match('^%d$') == nil
  elseif kind == 's' then
    return c:match('^%s$') ~= nil or c == '\f' or c == '\v'
  elseif kind == 'S' then
    return not (c:match('^%s$') ~= nil or c == '\f' or c == '\v')
  elseif kind == 'w' then
    return c:match('^[%w_]$') ~= nil
  end
  return c:match('^[%w_]$') == nil
end

local function char_eq(a, b, ic)
  if ic then
    return a:lower() == b:lower()
  end
  return a == b
end

local function class_match(node, c, ic)
  if node.neg and #node.items == 0 then
    return true
  end
  local hit = false
  for _, it in ipairs(node.items) do
    if it.t == 'set' then
      if class_set_match(it.kind, c) then
        hit = true
        break
      end
    elseif it.t == 'range' then
      local cc = ic and c:lower() or c
      local lo = ic and it.lo:lower() or it.lo
      local hi = ic and it.hi:lower() or it.hi
      if cc >= lo and cc <= hi then
        hit = true
        break
      end
    elseif char_eq(it.c, c, ic) then
      hit = true
      break
    end
  end
  if node.neg then
    return not hit
  end
  return hit
end

local function copy_caps(caps, count)
  local out = {}
  for i = 1, count or #caps do
    local e = caps[i]
    if e then
      out[i] = { e[1], e[2] }
    end
  end
  return out
end

local function make_matcher(s, flags, compiled, steps_ref)
  local match_node
  local function match_seq(items, idx, pos, caps, cont)
    if idx > #items then
      return cont(pos)
    end
    return match_node(items[idx], pos, caps, function(np)
      return match_seq(items, idx + 1, np, caps, cont)
    end)
  end
  function match_node(node, pos, caps, cont)
    steps_ref.n = steps_ref.n + 1
    if steps_ref.n > steps_ref.limit then
      return nil
    end
    local t = node.t
    if t == 'seq' then
      return match_seq(node.items, 1, pos, caps, cont)
    elseif t == 'alt' then
      for _, opt in ipairs(node.opts) do
        local r = match_node(opt, pos, caps, cont)
        if r then
          return r
        end
      end
      return nil
    elseif t == 'lit' then
      if pos > #s then
        return nil
      end
      if not char_eq(s:sub(pos, pos), node.c, flags.i) then
        return nil
      end
      return cont(pos + 1)
    elseif t == 'dot' then
      if pos > #s then
        return nil
      end
      local c = s:sub(pos, pos)
      if not flags.s and (c == '\n' or c == '\r') then
        return nil
      end
      return cont(pos + 1)
    elseif t == 'class' then
      if pos > #s then
        return nil
      end
      if not class_match(node, s:sub(pos, pos), flags.i) then
        return nil
      end
      return cont(pos + 1)
    elseif t == 'anchor' then
      if node.kind == '^' then
        if not (pos == 1 or (flags.m and s:sub(pos - 1, pos - 1) == '\n')) then
          return nil
        end
      else
        if not (pos > #s or (flags.m and s:sub(pos, pos) == '\n')) then
          return nil
        end
      end
      return cont(pos)
    elseif t == 'boundary' then
      local before = pos > 1 and s:sub(pos - 1, pos - 1) or ''
      local after = pos <= #s and s:sub(pos, pos) or ''
      local hit = is_word(before) ~= is_word(after)
      if node.neg then
        hit = not hit
      end
      if not hit then
        return nil
      end
      return cont(pos)
    elseif t == 'backref' or t == 'namedref' then
      local idx = node.idx
      if node.t == 'namedref' then
        idx = compiled.names[node.name]
        if not idx then
          return nil
        end
      end
      local e = caps[idx]
      if not e then
        return cont(pos)
      end
      local len = e[2] - e[1]
      if len <= 0 then
        return cont(pos)
      end
      if pos + len - 1 > #s then
        return nil
      end
      local a = s:sub(pos, pos + len - 1)
      local b = s:sub(e[1], e[2] - 1)
      if flags.i then
        a, b = a:lower(), b:lower()
      end
      if a ~= b then
        return nil
      end
      return cont(pos + len)
    elseif t == 'group' then
      if not node.idx then
        return match_node(node.body, pos, caps, cont)
      end
      local old = caps[node.idx]
      local start_pos = pos
      local r = match_node(node.body, pos, caps, function(np)
        caps[node.idx] = { start_pos, np }
        return cont(np)
      end)
      if not r then
        caps[node.idx] = old
      end
      return r
    elseif t == 'look' then
      local saved = copy_caps(caps, compiled.groups)
      local matched = match_node(node.body, pos, caps, function(np)
        return np
      end)
      for i = 1, compiled.groups do
        caps[i] = saved[i]
      end
      if node.neg then
        if matched then
          return nil
        end
        return cont(pos)
      end
      if not matched then
        return nil
      end
      local r = cont(pos)
      if r then
        return r
      end
      return nil
    elseif t == 'rep' then
      local atom, min, max, greedy = node.atom, node.min, node.max, node.greedy
      local function rep(pos2, count)
        steps_ref.n = steps_ref.n + 1
        if steps_ref.n > steps_ref.limit then
          return nil
        end
        local function more()
          return match_node(atom, pos2, caps, function(np)
            if np == pos2 and count >= min then
              return nil
            end
            return rep(np, count + 1)
          end)
        end
        if greedy then
          if count < max then
            local r = more()
            if r then
              return r
            end
          end
          if count >= min then
            return cont(pos2)
          end
          return nil
        else
          if count >= min then
            local r = cont(pos2)
            if r then
              return r
            end
          end
          if count < max then
            return more()
          end
          return nil
        end
      end
      return rep(pos, 0)
    end
    return nil
  end
  return match_node
end

local function parse_flags(flagstr)
  local flags = { g = false, i = false, m = false, s = false, y = false, u = false }
  for j = 1, #flagstr do
    local f = flagstr:sub(j, j)
    if flags[f] == nil or flags[f] == true then
      return nil, 'bad regexp flag ' .. f
    end
    flags[f] = true
  end
  return flags
end

function Regex.compile(pattern, flagstr)
  flagstr = flagstr or ''
  if #pattern > 4096 then
    return nil, 'regexp too large'
  end
  local flags, ferr = parse_flags(flagstr)
  if not flags then
    return nil, ferr
  end
  local ok, res = pcall(function()
    local p = new_parser(pattern, flags)
    local ast = parse_alt(p)
    if p.i <= p.n then
      p:fail('unexpected ' .. p:peek())
    end
    return {
      ast = ast,
      groups = p.groups,
      names = p.names,
      flags = flags,
      pattern = pattern,
      flagstr = flagstr,
    }
  end)
  if not ok then
    return nil, tostring(res)
  end
  return res
end

function Regex.exec(compiled, s, start, limit)
  start = math.max(1, math.min(math.floor(start or 1), #s + 1))
  local steps_ref = { n = 0, limit = limit or 200000 }
  local match_node = make_matcher(s, compiled.flags, compiled, steps_ref)
  if compiled.flags.y then
    if steps_ref.n > steps_ref.limit then
      return nil
    end
    local caps = {}
    local e = match_node(compiled.ast, start, caps, function(np)
      return np
    end)
    if e then
      return { a = start, b = e, caps = copy_caps(caps, compiled.groups) }
    end
    return nil
  end
  local max_start = #s + 1
  for pos = start, max_start do
    if steps_ref.n > steps_ref.limit then
      break
    end
    local caps = {}
    local e = match_node(compiled.ast, pos, caps, function(np)
      return np
    end)
    if e then
      return { a = pos, b = e, caps = copy_caps(caps, compiled.groups) }
    end
  end
  return nil
end

if package and package.loaded then
  package.loaded['src/js/regex.lua'] = Regex
end

return Regex
