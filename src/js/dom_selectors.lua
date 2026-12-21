local S = {}

local MAX_SELECTOR = 4096
local MAX_GROUPS = 16
local MAX_PARTS = 16
local MAX_ANCESTORS = 128
local MAX_ATTRS = 32
local MAX_PSEUDOS = 16
local MAX_TOKENS = 256

local function decode_escape(s, pos)
  local c = s:sub(pos, pos)
  if c == '' then
    return nil, pos
  end
  if c == '\n' then
    return '', pos + 1
  end
  local hex = s:match('^%x%x?%x?%x?%x?%x?', pos)
  if hex then
    local code = tonumber(hex, 16) or 63
    local ch
    if utf8 and utf8.char then
      local ok, v = pcall(utf8.char, code)
      ch = ok and v or '?'
    else
      ch = string.char(code % 256)
    end
    local after = pos + #hex
    if s:sub(after, after):match('%s') then
      after = after + 1
    end
    return ch, after
  end
  return c, pos + 1
end

local function read_ident(s, pos)
  local out = {}
  while pos <= #s do
    local c = s:sub(pos, pos)
    if c == '\\' then
      local ch, np = decode_escape(s, pos + 1)
      if not ch then
        break
      end
      out[#out + 1] = ch
      pos = np
    elseif c:match('[%w_%-]') or c:byte() >= 128 then
      out[#out + 1] = c
      pos = pos + 1
    else
      break
    end
    if #out > 128 then
      break
    end
  end
  if #out == 0 then
    return nil, pos
  end
  return table.concat(out), pos
end

local function split_groups(sel)
  local out, start, depth, quote = {}, 1, 0, nil
  local i = 1
  while i <= #sel do
    local c = sel:sub(i, i)
    if quote then
      if c == quote and sel:sub(i - 1, i - 1) ~= '\\' then
        quote = nil
      end
    elseif c == '"' or c == "'" then
      quote = c
    elseif c == '[' or c == '(' then
      depth = depth + 1
    elseif c == ']' or c == ')' then
      if depth > 0 then
        depth = depth - 1
      end
    elseif c == ',' and depth == 0 then
      local part = sel:sub(start, i - 1):match('^%s*(.-)%s*$')
      if part == '' then
        return nil, 'empty selector'
      end
      out[#out + 1] = part
      if #out > MAX_GROUPS then
        return nil, 'selector too complex'
      end
      start = i + 1
    end
    i = i + 1
  end
  if quote or depth ~= 0 then
    return nil, 'unclosed selector token'
  end
  local last = sel:sub(start):match('^%s*(.-)%s*$')
  if last == '' then
    return nil, 'empty selector'
  end
  out[#out + 1] = last
  return out
end

local function parse_attr(s, pos)
  pos = pos + 1
  while pos <= #s and s:sub(pos, pos):match('%s') do
    pos = pos + 1
  end
  local name, np = read_ident(s, pos)
  if not name then
    return nil, pos, 'invalid attribute selector'
  end
  name = name:lower()
  pos = np
  while pos <= #s and s:sub(pos, pos):match('%s') do
    pos = pos + 1
  end
  if s:sub(pos, pos) == ']' then
    return { name = name }, pos + 1
  end
  local op
  local two = s:sub(pos, pos + 1)
  if two == '~=' or two == '|=' or two == '^=' or two == '$=' or two == '*=' then
    op = two
    pos = pos + 2
  elseif s:sub(pos, pos) == '=' then
    op = '='
    pos = pos + 1
  else
    return nil, pos, 'invalid attribute operator'
  end
  while pos <= #s and s:sub(pos, pos):match('%s') do
    pos = pos + 1
  end
  local value = {}
  local quote = s:sub(pos, pos)
  if quote == '"' or quote == "'" then
    pos = pos + 1
    while pos <= #s and s:sub(pos, pos) ~= quote do
      local c = s:sub(pos, pos)
      if c == '\\' then
        local ch, enext = decode_escape(s, pos + 1)
        if not ch then
          return nil, pos, 'bad escape'
        end
        value[#value + 1] = ch
        pos = enext
      else
        value[#value + 1] = c
        pos = pos + 1
      end
      if #value > 256 then
        return nil, pos, 'attribute value too long'
      end
    end
    if s:sub(pos, pos) ~= quote then
      return nil, pos, 'unclosed attribute value'
    end
    pos = pos + 1
  else
    while pos <= #s do
      local c = s:sub(pos, pos)
      if c:match('%s') or c == ']' then
        break
      end
      if c == '\\' then
        local ch, enext = decode_escape(s, pos + 1)
        if not ch then
          return nil, pos, 'bad escape'
        end
        value[#value + 1] = ch
        pos = enext
      else
        value[#value + 1] = c
        pos = pos + 1
      end
      if #value > 256 then
        return nil, pos, 'attribute value too long'
      end
    end
  end
  while pos <= #s and s:sub(pos, pos):match('%s') do
    pos = pos + 1
  end
  local ci = false
  local flag = s:sub(pos, pos):lower()
  if flag == 'i' or flag == 's' then
    ci = flag == 'i'
    pos = pos + 1
    while pos <= #s and s:sub(pos, pos):match('%s') do
      pos = pos + 1
    end
  end
  if s:sub(pos, pos) ~= ']' then
    return nil, pos, 'unclosed attribute selector'
  end
  return { name = name, op = op, value = table.concat(value), ci = ci }, pos + 1
end

local parse_compound

local function parse_pseudo(s, pos)
  pos = pos + 1
  if s:sub(pos, pos) == ':' then
    return nil, pos, 'pseudo-elements are not supported'
  end
  local name, np = read_ident(s, pos)
  if not name then
    return nil, pos, 'invalid pseudo-class'
  end
  name = name:lower()
  pos = np
  local arg
  if s:sub(pos, pos) == '(' then
    local depth, start = 1, pos + 1
    pos = pos + 1
    while pos <= #s and depth > 0 do
      local c = s:sub(pos, pos)
      if c == '(' then
        depth = depth + 1
      elseif c == ')' then
        depth = depth - 1
      end
      pos = pos + 1
    end
    if depth ~= 0 then
      return nil, pos, 'unclosed pseudo-class'
    end
    arg = s:sub(start, pos - 2):match('^%s*(.-)%s*$')
  end
  local p = { name = name, arg = arg }
  if name == 'not' or name == 'is' or name == 'where' then
    if not arg or arg == '' then
      return nil, pos, 'missing pseudo argument'
    end
    local inner, ipos = parse_compound(arg, 1, false)
    if not inner or ipos <= #arg then
      return nil, pos, 'invalid pseudo argument'
    end
    p.compiled = inner
  end
  return p, pos
end

parse_compound = function(s, pos, stop_early)
  local comp = { classes = {}, attrs = {}, pseudos = {}, ids = {} }
  while pos <= #s do
    local c = s:sub(pos, pos)
    if c:match('%s') or c == '>' or c == '+' or c == '~' then
      break
    elseif stop_early and c == ')' then
      break
    elseif c == '*' then
      if comp.tag or comp.universal then
        return nil
      end
      comp.universal = true
      pos = pos + 1
    elseif c == '#' then
      local id, np = read_ident(s, pos + 1)
      if not id then
        return nil
      end
      comp.ids[#comp.ids + 1] = id
      pos = np
    elseif c == '.' then
      local cls, np = read_ident(s, pos + 1)
      if not cls then
        return nil
      end
      if #comp.classes >= MAX_ATTRS then
        return nil
      end
      comp.classes[#comp.classes + 1] = cls
      pos = np
    elseif c == '[' then
      local a, np = parse_attr(s, pos)
      if not a then
        return nil
      end
      if #comp.attrs >= MAX_ATTRS then
        return nil
      end
      comp.attrs[#comp.attrs + 1] = a
      pos = np
    elseif c == ':' then
      local p, np = parse_pseudo(s, pos)
      if not p then
        return nil
      end
      if #comp.pseudos >= MAX_PSEUDOS then
        return nil
      end
      comp.pseudos[#comp.pseudos + 1] = p
      pos = np
    else
      local tag, np = read_ident(s, pos)
      if not tag or comp.tag or comp.universal then
        return nil
      end
      comp.tag = tag:lower()
      pos = np
    end
  end
  if stop_early then
    if pos > #s or s:sub(pos, pos) ~= ')' then
      return nil
    end
  end
  if
    not comp.tag
    and not comp.universal
    and #comp.ids == 0
    and #comp.classes == 0
    and #comp.attrs == 0
    and #comp.pseudos == 0
  then
    return nil
  end
  return comp, pos
end

local function parse_group(text)
  local parts = {}
  local pos, len = 1, #text
  while pos <= len do
    while pos <= len and text:sub(pos, pos):match('%s') do
      pos = pos + 1
    end
    if pos > len then
      break
    end
    local comp, np = parse_compound(text, pos, false)
    if not comp then
      return nil, 'invalid selector'
    end
    if #parts >= MAX_PARTS then
      return nil, 'selector too complex'
    end
    parts[#parts + 1] = { compound = comp }
    pos = np
    local had_space = false
    while pos <= len and text:sub(pos, pos):match('%s') do
      had_space = true
      pos = pos + 1
    end
    if pos <= len then
      local c = text:sub(pos, pos)
      local comb = ' '
      if c == '>' or c == '+' or c == '~' then
        comb = c
        pos = pos + 1
        while pos <= len and text:sub(pos, pos):match('%s') do
          pos = pos + 1
        end
      elseif not had_space then
        return nil, 'invalid selector combinator'
      end
      if pos > len then
        return nil, 'dangling combinator'
      end
      parts[#parts].next_comb = comb
    end
  end
  if #parts == 0 then
    return nil, 'empty selector'
  end
  return parts
end

function S.compile(sel)
  if type(sel) ~= 'string' then
    return nil, 'selector must be a string'
  end
  if #sel == 0 or #sel > MAX_SELECTOR then
    return nil, 'selector too long'
  end
  local list, err = split_groups(sel)
  if not list then
    return nil, err
  end
  local groups = {}
  for _, text in ipairs(list) do
    local parts, gerr = parse_group(text)
    if not parts then
      return nil, gerr
    end
    groups[#groups + 1] = parts
  end
  return groups
end

local function class_has(node, cls)
  local n = 0
  for token in tostring(node.attrs.class or ''):gmatch('%S+') do
    if token == cls then
      return true
    end
    n = n + 1
    if n >= MAX_TOKENS then
      break
    end
  end
  return false
end

local function elements_of(parent)
  local out = {}
  if not parent then
    return out
  end
  for _, c in ipairs(parent.children or {}) do
    if c.type == 'element' then
      out[#out + 1] = c
      if #out >= MAX_TOKENS then
        break
      end
    end
  end
  return out
end

local function parse_nth(expr)
  if not expr then
    return nil
  end
  local e = expr:lower():gsub('%s+', '')
  if e == 'odd' then
    return 2, 1
  elseif e == 'even' then
    return 2, 0
  end
  local a, b = e:match('^([+-]?%d*)n([+-]?%d+)$')
  if a then
    local av = a == '' or a == '+' and 1 or a == '-' and -1 or tonumber(a)
    return av, tonumber(b) or 0
  end
  local n = tonumber(e)
  if n then
    return 0, n
  end
  return nil
end

local function nth_match(index, a, b)
  if a == 0 then
    return index == b
  end
  local diff = index - b
  if diff % a ~= 0 then
    return false
  end
  return diff / a >= 0
end

local match_compound

local function match_pseudo(node, p)
  local name, arg = p.name, p.arg
  if name == 'first-child' or name == 'last-child' or name == 'only-child' then
    local sibs = elements_of(node.parent)
    if #sibs == 0 then
      return false
    end
    if name == 'first-child' then
      return sibs[1] == node
    elseif name == 'last-child' then
      return sibs[#sibs] == node
    end
    return #sibs == 1 and sibs[1] == node
  elseif name == 'first-of-type' or name == 'last-of-type' or name == 'only-of-type' then
    local same = {}
    for _, s in ipairs(elements_of(node.parent)) do
      if s.tag == node.tag then
        same[#same + 1] = s
      end
    end
    if #same == 0 then
      return false
    end
    if name == 'first-of-type' then
      return same[1] == node
    elseif name == 'last-of-type' then
      return same[#same] == node
    end
    return #same == 1 and same[1] == node
  elseif name == 'nth-child' or name == 'nth-last-child' then
    local a, b = parse_nth(arg)
    if not a then
      return false
    end
    local sibs = elements_of(node.parent)
    local idx
    for i, s in ipairs(sibs) do
      if s == node then
        idx = name == 'nth-child' and i or (#sibs - i + 1)
        break
      end
    end
    return idx ~= nil and nth_match(idx, a, b)
  elseif name == 'empty' then
    for _, c in ipairs(node.children or {}) do
      if c.type == 'element' then
        return false
      end
      if c.type == 'text' and (c.data or '') ~= '' then
        return false
      end
    end
    return true
  elseif name == 'root' then
    return node.parent ~= nil and node.parent.type == 'document'
  elseif name == 'checked' then
    return (node.tag == 'input' and node.attrs.checked ~= nil)
      or (node.tag == 'option' and node.attrs.selected ~= nil)
  elseif name == 'selected' then
    return node.tag == 'option' and node.attrs.selected ~= nil
  elseif name == 'disabled' then
    return node.attrs.disabled ~= nil
  elseif name == 'enabled' then
    return node.attrs.disabled == nil
  elseif name == 'required' then
    return node.attrs.required ~= nil
  elseif name == 'optional' then
    return node.attrs.required == nil
  elseif name == 'link' then
    return (node.tag == 'a' or node.tag == 'area' or node.tag == 'link') and node.attrs.href ~= nil
  elseif name == 'visited' then
    return false
  elseif name == 'lang' then
    if not arg or arg == '' then
      return false
    end
    local want = arg:lower()
    local cur, depth = node, 0
    while cur and depth < MAX_ANCESTORS do
      if cur.type == 'element' and cur.attrs.lang then
        local got = tostring(cur.attrs.lang):lower()
        return got == want or got:sub(1, #want + 1) == want .. '-'
      end
      cur = cur.parent
      depth = depth + 1
    end
    return false
  elseif name == 'not' then
    if not p.compiled then
      return false
    end
    return not match_compound(node, p.compiled)
  elseif name == 'is' or name == 'where' then
    if not p.compiled then
      return false
    end
    return match_compound(node, p.compiled)
  end
  return false
end

match_compound = function(node, comp)
  if not node or node.type ~= 'element' then
    return false
  end
  if comp.tag and node.tag ~= comp.tag then
    return false
  end
  for _, id in ipairs(comp.ids or {}) do
    if node.attrs.id ~= id then
      return false
    end
  end
  for _, cls in ipairs(comp.classes or {}) do
    if not class_has(node, cls) then
      return false
    end
  end
  for _, a in ipairs(comp.attrs or {}) do
    local v = node.attrs[a.name]
    if v == nil then
      return false
    end
    if a.op then
      local got, want = tostring(v), a.value or ''
      if a.ci then
        got, want = got:lower(), want:lower()
      end
      if a.op == '=' then
        if got ~= want then
          return false
        end
      elseif a.op == '~=' then
        local found = false
        if want ~= '' then
          for token in got:gmatch('%S+') do
            if token == want then
              found = true
              break
            end
          end
        end
        if not found then
          return false
        end
      elseif a.op == '|=' then
        if got ~= want and got:sub(1, #want + 1) ~= want .. '-' then
          return false
        end
      elseif a.op == '^=' then
        if want == '' or got:sub(1, #want) ~= want then
          return false
        end
      elseif a.op == '$=' then
        if want == '' or got:sub(-#want) ~= want then
          return false
        end
      elseif a.op == '*=' then
        if want == '' or not got:find(want, 1, true) then
          return false
        end
      end
    end
  end
  for _, p in ipairs(comp.pseudos or {}) do
    if not match_pseudo(node, p) then
      return false
    end
  end
  return true
end

local function previous_element(node)
  local p = node.parent
  if not p then
    return nil
  end
  local prev
  for _, c in ipairs(p.children or {}) do
    if c == node then
      return prev
    end
    if c.type == 'element' then
      prev = c
    end
  end
  return nil
end

local function match_parts(node, parts, idx, depth)
  if depth > MAX_ANCESTORS then
    return false
  end
  if not match_compound(node, parts[idx].compound) then
    return false
  end
  if idx == 1 then
    return true
  end
  local comb = parts[idx - 1].next_comb
  if comb == '>' then
    local p = node.parent
    return p ~= nil and p.type == 'element' and match_parts(p, parts, idx - 1, depth + 1)
  elseif comb == '+' then
    local p = previous_element(node)
    return p ~= nil and match_parts(p, parts, idx - 1, depth + 1)
  elseif comb == '~' then
    local p, steps = previous_element(node), 0
    while p and steps < MAX_ANCESTORS do
      if match_parts(p, parts, idx - 1, depth + 1) then
        return true
      end
      p = previous_element(p)
      steps = steps + 1
    end
    return false
  end
  local p, steps = node.parent, 0
  while p and steps < MAX_ANCESTORS do
    if p.type == 'element' and match_parts(p, parts, idx - 1, depth + 1) then
      return true
    end
    p = p.parent
    steps = steps + 1
  end
  return false
end

function S.matches(node, groups)
  if not groups or node == nil or node.type ~= 'element' then
    return false
  end
  for _, parts in ipairs(groups) do
    if match_parts(node, parts, #parts, 0) then
      return true
    end
  end
  return false
end

return S
