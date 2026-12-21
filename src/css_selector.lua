local Selector = {}

local MAX_PARTS = 12
local MAX_COMPOUND = 16

local function trim(s)
  s = tostring(s or ''):gsub('^%s+', '')
  while #s > 0 and s:sub(-1):match('%s') do
    local backslashes = 0
    local i = #s - 1
    while i >= 1 and s:sub(i, i) == '\\' do
      backslashes = backslashes + 1
      i = i - 1
    end
    if backslashes % 2 == 1 then
      break
    end
    s = s:sub(1, -2)
  end
  return s
end

local function decode_escape(s, i)
  local n = #s
  if i > n then
    return '', i
  end
  local hex = ''
  local j = i
  while j <= n and #hex < 6 and s:sub(j, j):match('%x') do
    hex = hex .. s:sub(j, j)
    j = j + 1
  end
  if #hex > 0 then
    if j <= n and s:sub(j, j):match('%s') then
      j = j + 1
    end
    local cp = tonumber(hex, 16) or 0
    if cp < 128 then
      return string.char(cp), j
    end
    return '?', j
  end
  return s:sub(i, i), i + 1
end

local function read_ident(s, i)
  local out = {}
  local n = #s
  while i <= n do
    local c = s:sub(i, i)
    if c:match('[%w%-_]') or c:byte() >= 128 then
      out[#out + 1] = c
      i = i + 1
    elseif c == '\\' and i < n then
      local ch
      ch, i = decode_escape(s, i + 1)
      out[#out + 1] = ch
    else
      break
    end
  end
  if #out == 0 then
    return nil, i
  end
  return table.concat(out), i
end

local function parse_compound(s, i)
  local n = #s
  local comp = { classes = {}, attrs = {}, pseudos = {}, any = false }
  if i > n then
    return nil, i
  end
  local c = s:sub(i, i)
  if c == '*' then
    comp.any = true
    i = i + 1
  elseif c:match('[%a_\\%-]') then
    local name
    name, i = read_ident(s, i)
    if not name then
      return nil, i
    end
    comp.tag = name:lower()
  end
  local count = 0
  while i <= n do
    c = s:sub(i, i)
    if c == '.' then
      local name
      name, i = read_ident(s, i + 1)
      if not name then
        return nil, i
      end
      count = count + 1
      if count > MAX_COMPOUND then
        return nil, i
      end
      comp.classes[#comp.classes + 1] = name
    elseif c == '#' then
      local name
      name, i = read_ident(s, i + 1)
      if not name then
        return nil, i
      end
      count = count + 1
      if count > MAX_COMPOUND then
        return nil, i
      end
      comp.id = name
    elseif c == '[' then
      i = i + 1
      while i <= n and s:sub(i, i):match('%s') do
        i = i + 1
      end
      local name
      name, i = read_ident(s, i)
      if not name then
        return nil, i
      end
      local op, val = nil, nil
      while i <= n and s:sub(i, i):match('%s') do
        i = i + 1
      end
      local cc = s:sub(i, i)
      if cc == ']' then
        i = i + 1
        count = count + 1
        if count > MAX_COMPOUND then
          return nil, i
        end
        comp.attrs[#comp.attrs + 1] = { name = name:lower(), op = nil, val = nil }
      else
        if cc == '~' or cc == '|' or cc == '^' or cc == '$' or cc == '*' then
          if s:sub(i + 1, i + 1) ~= '=' then
            return nil, i
          end
          op = cc .. '='
          i = i + 2
        elseif cc == '=' then
          op = '='
          i = i + 1
        else
          return nil, i
        end
        while i <= n and s:sub(i, i):match('%s') do
          i = i + 1
        end
        local q = s:sub(i, i)
        if q == '"' or q == "'" then
          local e = s:find(q, i + 1, true)
          if not e then
            return nil, i
          end
          val = s:sub(i + 1, e - 1)
          i = e + 1
        else
          local out = {}
          while i <= n do
            local ch = s:sub(i, i)
            if ch == ']' or ch:match('%s') then
              break
            elseif ch == '\\' and i < n then
              local esc
              esc, i = decode_escape(s, i + 1)
              out[#out + 1] = esc
            else
              out[#out + 1] = ch
              i = i + 1
            end
          end
          val = table.concat(out)
          if val == '' then
            return nil, i
          end
        end
        while i <= n and s:sub(i, i):match('%s') do
          i = i + 1
        end
        if s:sub(i, i) ~= ']' then
          return nil, i
        end
        i = i + 1
        count = count + 1
        if count > MAX_COMPOUND then
          return nil, i
        end
        comp.attrs[#comp.attrs + 1] = { name = name:lower(), op = op, val = val }
      end
    elseif c == ':' then
      i = i + 1
      if s:sub(i, i) == ':' then
        i = i + 1
      end
      local name
      name, i = read_ident(s, i)
      if not name then
        return nil, i
      end
      name = name:lower()
      if s:sub(i, i) == '(' then
        local depth = 1
        i = i + 1
        while i <= n and depth > 0 do
          local ch = s:sub(i, i)
          if ch == '(' then
            depth = depth + 1
          elseif ch == ')' then
            depth = depth - 1
          end
          i = i + 1
        end
      end
      count = count + 1
      if count > MAX_COMPOUND then
        return nil, i
      end
      if name == 'before' or name == 'after' then
        comp.pseudo_element = name
      else
        comp.pseudos[#comp.pseudos + 1] = name
      end
    else
      break
    end
  end
  if
    not comp.any
    and not comp.tag
    and #comp.classes == 0
    and not comp.id
    and #comp.attrs == 0
    and #comp.pseudos == 0
    and not comp.pseudo_element
  then
    return nil, i
  end
  return comp, i
end

function Selector.parse(text)
  local s = trim(text)
  if s == '' or s:sub(1, 1) == ';' or #s > 512 then
    return nil
  end
  local pos, n = 1, #s
  local parts, combs = {}, {}
  local spec_id, spec_class, spec_tag = 0, 0, 0
  local pseudo = nil
  while pos <= n do
    while pos <= n and s:sub(pos, pos):match('%s') do
      pos = pos + 1
    end
    if pos > n then
      break
    end
    local comp, next_pos = parse_compound(s, pos)
    if not comp or next_pos == pos then
      return nil
    end
    pos = next_pos
    parts[#parts + 1] = comp
    if #parts > MAX_PARTS then
      return nil
    end
    if comp.id then
      spec_id = spec_id + 1
    end
    spec_class = spec_class + #comp.classes + #comp.attrs + #comp.pseudos
    if comp.tag then
      spec_tag = spec_tag + 1
    end
    if comp.pseudo_element then
      spec_tag = spec_tag + 1
      pseudo = comp.pseudo_element
    end
    local had_space = false
    while pos <= n and s:sub(pos, pos):match('%s') do
      had_space = true
      pos = pos + 1
    end
    if pos > n then
      break
    end
    local c = s:sub(pos, pos)
    local comb
    if c == '>' or c == '+' or c == '~' then
      comb = c
      pos = pos + 1
      while pos <= n and s:sub(pos, pos):match('%s') do
        pos = pos + 1
      end
    elseif had_space then
      comb = ' '
    else
      return nil
    end
    combs[#combs + 1] = comb
  end
  if #parts == 0 then
    return nil
  end
  if pseudo then
    if parts[#parts].pseudo_element ~= pseudo then
      return nil
    end
    for i = 1, #parts - 1 do
      if parts[i].pseudo_element then
        return nil
      end
    end
  else
    for i = 1, #parts do
      if parts[i].pseudo_element then
        return nil
      end
    end
  end
  return {
    parts = parts,
    combs = combs,
    spec = spec_id * 10000 + spec_class * 100 + spec_tag,
    pseudo = pseudo,
  }
end

function Selector.split(text)
  local out, cur, depth, quote, i, n = {}, {}, 0, nil, 1, #text
  local limit = math.min(n, 8192)
  while i <= limit do
    local c = text:sub(i, i)
    if quote then
      cur[#cur + 1] = c
      if c == quote then
        quote = nil
      end
    elseif c == '"' or c == "'" then
      quote = c
      cur[#cur + 1] = c
    elseif c == '(' or c == '[' then
      depth = depth + 1
      cur[#cur + 1] = c
    elseif c == ')' or c == ']' then
      depth = depth - 1
      cur[#cur + 1] = c
    elseif c == ',' and depth == 0 then
      out[#out + 1] = table.concat(cur)
      cur = {}
    else
      cur[#cur + 1] = c
    end
    i = i + 1
  end
  out[#out + 1] = table.concat(cur)
  return out
end

local function attr_matches(attr, el)
  local have = el.attrs and el.attrs[attr.name]
  if have == nil then
    return false
  end
  if have == true then
    have = ''
  end
  if not attr.op then
    return true
  end
  local a, v = tostring(have), tostring(attr.val)
  if attr.op == '=' then
    return a == v
  elseif attr.op == '~=' then
    for part in a:gmatch('%S+') do
      if part == v then
        return true
      end
    end
    return false
  elseif attr.op == '|=' then
    return a == v or a:sub(1, #v + 1) == v .. '-'
  elseif attr.op == '^=' then
    return #v > 0 and a:sub(1, #v) == v
  elseif attr.op == '$=' then
    return #v > 0 and a:sub(-#v) == v
  elseif attr.op == '*=' then
    return #v > 0 and a:find(v, 1, true) ~= nil
  end
  return false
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
    elseif c.type == 'element' then
      prev = c
    end
  end
  return nil
end

local function first_last_element(node, last)
  local p = node.parent
  if not p then
    return true
  end
  local first, final
  for _, c in ipairs(p.children or {}) do
    if c.type == 'element' then
      first = first or c
      final = c
    end
  end
  return (last and final or first) == node
end

local function match_compound(el, comp, pseudo)
  if comp.pseudo_element then
    if comp.pseudo_element ~= pseudo then
      return false
    end
  elseif pseudo then
    return false
  end
  if comp.tag and comp.tag ~= el.tag then
    return false
  end
  if comp.id and (el.attrs.id or '') ~= comp.id then
    return false
  end
  if #comp.classes > 0 then
    local set = {}
    for c in tostring(el.attrs.class or ''):gmatch('%S+') do
      set[c] = true
    end
    for _, c in ipairs(comp.classes) do
      if not set[c] then
        return false
      end
    end
  end
  for _, attr in ipairs(comp.attrs) do
    if not attr_matches(attr, el) then
      return false
    end
  end
  for _, name in ipairs(comp.pseudos) do
    if name == 'link' then
      if el.tag ~= 'a' or not el.attrs.href then
        return false
      end
    elseif name == 'first-child' then
      if not first_last_element(el, false) then
        return false
      end
    elseif name == 'last-child' then
      if not first_last_element(el, true) then
        return false
      end
    elseif name == 'root' then
      if el.tag ~= 'html' then
        return false
      end
    elseif name == 'visited' or name == 'hover' or name == 'active' or name == 'focus' then
      return false
    else
      return false
    end
  end
  return true
end

local function match_at(el, sel, i, pseudo)
  local comp = sel.parts[i]
  if not match_compound(el, comp, i == #sel.parts and pseudo or nil) then
    return false
  end
  if i == 1 then
    return true
  end
  local comb = sel.combs[i - 1]
  if comb == '>' then
    return el.parent and el.parent.type == 'element' and match_at(el.parent, sel, i - 1, nil)
  elseif comb == ' ' then
    local p = el.parent
    while p and p.type == 'element' do
      if match_at(p, sel, i - 1, nil) then
        return true
      end
      p = p.parent
    end
    return false
  elseif comb == '+' then
    local prev = previous_element(el)
    return prev ~= nil and match_at(prev, sel, i - 1, nil)
  elseif comb == '~' then
    local prev = previous_element(el)
    while prev do
      if match_at(prev, sel, i - 1, nil) then
        return true
      end
      prev = previous_element(prev)
    end
    return false
  end
  return false
end

function Selector.match(el, sel, pseudo)
  return match_at(el, sel, #sel.parts, pseudo)
end

return Selector
