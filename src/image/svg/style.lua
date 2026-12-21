local S = {}

local function tr(s)
  return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', ''))
end

local function decl(text, o)
  for p in text:gmatch('[^;]+') do
    local k, v = p:match('^%s*([%w%-]+)%s*:%s*(.-)%s*$')
    if k and v ~= '' then
      o[k:lower()] = v
    end
  end
  return o
end

local function sel(raw)
  local p = tr(raw)
  local kind, name = p:match('^([#.]?)([%w_%-]+)$')
  if not name then
    return nil
  end
  if kind == '' then
    name = name:lower()
  end
  return {
    k = kind == '' and 't' or kind,
    n = name,
    sp = kind == '#' and 10000 or (kind == '.' and 100 or 1),
  }
end

function S.parse_svg(source)
  local rules = {}
  for block in source:gmatch('<[Ss][Tt][Yy][Ll][Ee][^>]*>(.-)</[Ss][Tt][Yy][Ll][Ee]%s*>') do
    local text = block:gsub('/%*.-%*/', '')
    for seltext, body in text:gmatch('([^{}]+){([^{}]*)}') do
      local d = decl(body, {})
      if next(d) then
        for part in seltext:gmatch('[^,]+') do
          local r = #rules < 64 and sel(part) or nil
          if r then
            r.d = d
            rules[#rules + 1] = r
          end
        end
      end
    end
  end
  return rules
end

local function has(cls, want)
  if cls then
    for p in cls:gmatch('%S+') do
      if p == want then
        return true
      end
    end
  end
  return false
end

function S.compute(tag, a, rules)
  local st, best = {}, {}
  for k, v in pairs(a) do
    st[k] = v
  end
  for i = 1, #rules do
    local r = rules[i]
    if (r.k ~= 't' or r.n == tag) and (r.k ~= '#' or r.n == a.id) and (r.k ~= '.' or has(a.class, r.n)) then
      for k, v in pairs(r.d) do
        local p = best[k]
        if not p or r.sp >= p then
          best[k], st[k] = r.sp, v
        end
      end
    end
  end
  if a.style and a.style ~= '' then
    for k, v in pairs(decl(a.style, {})) do
      st[k] = v
    end
  end
  st.style = nil
  return st
end

return S
