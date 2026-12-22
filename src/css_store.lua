local Selector = dofile('src/css_selector.lua')
local Media = dofile('src/css_media.lua')
local Async = dofile('src/async.lua')
local Store = {}

Store.MAX_RULES = 256
Store.MAX_DECLS = 1024
Store.MAX_BYTES = 65536
Store.MAX_PARTS = 2048
Store.MAX_ITEMS = 4096

local PROP_NAMES = {
  'display',
  'visibility',
  'font-size',
  'text-align',
  'white-space',
  'color',
  'background-color',
  'text-decoration',
}
local NP = #PROP_NAMES
local PROP_INDEX = {}
for i = 1, NP do
  PROP_INDEX[PROP_NAMES[i]] = i
end

Store.PROP_NAMES = PROP_NAMES
Store.NP = NP
Store.PROP_INDEX = PROP_INDEX
Store.PROPS = {}
for i = 1, NP do
  Store.PROPS[PROP_NAMES[i]] = true
end

local P_SEP = 0
local P_CHILD = 1
local P_DESC = 2
local P_ADJ = 3
local P_SIB = 4
Store.P_SEP = P_SEP
Store.P_CHILD = P_CHILD
Store.P_DESC = P_DESC
Store.P_ADJ = P_ADJ
Store.P_SIB = P_SIB

local function trim(s)
  return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', ''))
end

local function strip_comments(s)
  local out, at = {}, 1
  while true do
    local a = s:find('/*', at, true)
    if not a then
      out[#out + 1] = s:sub(at)
      break
    end
    out[#out + 1] = s:sub(at, a - 1)
    local b = s:find('*/', a + 2, true)
    if not b then
      break
    end
    at = b + 2
  end
  return table.concat(out)
end

local function valid_color(value)
  if value == 'transparent' or value == 'currentcolor' or value == 'inherit' then
    return true
  end
  if
    value:match('^#%x%x%x$')
    or value:match('^#%x%x%x%x$')
    or value:match('^#%x%x%x%x%x%x$')
    or value:match('^#%x%x%x%x%x%x%x%x$')
    or value:match('^[a-z]+$')
  then
    return true
  end
  local fn, body = value:match('^([a-z]+)%((.-)%)$')
  if not fn then
    return false
  end
  local args = {}
  for part in body:gmatch('[^,]+') do
    args[#args + 1] = trim(part)
  end
  local function number(s)
    return s:match('^[+-]?%d*%.?%d+$') ~= nil
  end
  local function percent(s)
    return s:match('^[+-]?%d*%.?%d+%%$') ~= nil
  end
  local function alpha(s)
    return number(s) or percent(s)
  end
  if fn == 'rgb' or fn == 'rgba' then
    if #args ~= (fn == 'rgb' and 3 or 4) then
      return false
    end
    for i = 1, 3 do
      if not number(args[i]) and not percent(args[i]) then
        return false
      end
    end
    if #args == 4 and not alpha(args[4]) then
      return false
    end
    return true
  elseif fn == 'hsl' or fn == 'hsla' then
    if #args ~= (fn == 'hsl' and 3 or 4) then
      return false
    end
    if not number(args[1]) or not percent(args[2]) or not percent(args[3]) then
      return false
    end
    if #args == 4 and not alpha(args[4]) then
      return false
    end
    return true
  end
  return false
end

local function parse_decls(text, out)
  for i = 1, NP do
    out[i] = nil
  end
  local any = false
  for part in (text or ''):gmatch('[^;]+') do
    local name, value = part:match('^%s*([%w%-]+)%s*:%s*(.-)%s*$')
    if name then
      name = name:lower()
      value = trim(value:gsub('%s*!important%s*$', '')):lower()
      local prop
      if name == 'background' then
        local color = nil
        for tok in value:gmatch('%S+') do
          if valid_color(tok) then
            color = tok
          end
        end
        if color then
          prop = PROP_INDEX['background-color']
          value = color
        end
      elseif Store.PROPS[name] then
        if name ~= 'color' and name ~= 'background-color' or valid_color(value) then
          prop = PROP_INDEX[name]
        end
      end
      if prop then
        out[prop] = value
        any = true
      end
    end
  end
  return any
end

Store.parse_decls = parse_decls

function Store.inline(text)
  local vals = {}
  if not parse_decls(text, vals) then
    return nil
  end
  local props = {}
  for i = 1, NP do
    if vals[i] then
      props[PROP_NAMES[i]] = vals[i]
    end
  end
  return props
end

function Store.new(opts)
  opts = opts or {}
  return {
    rich = opts.rich == true,
    max_rules = opts.max_rules or Store.MAX_RULES,
    decl_parser = opts.decl_parser,
    count = 0,
    rspec = {},
    rorder = {},
    rstart = {},
    rn = {},
    dstart = {},
    dn = {},
    p_tag = {},
    p_id = {},
    p_comb = {},
    p_pseudo = {},
    p_cls_start = {},
    p_cls_n = {},
    p_attr_start = {},
    p_attr_n = {},
    cls = {},
    attr_name = {},
    attr_op = {},
    attr_val = {},
    dprop = {},
    dval = {},
    rblock = {},
    rpseudo = {},
    blocks = {},
    block_count = 0,
    by_tag = {},
    by_id = {},
    by_class = {},
    general = {},
    bytes = 0,
    decl_count = 0,
    part_count = 0,
    item_count = 0,
    disabled = false,
    overflow = false,
    reason = nil,
    uses_siblings = false,
    attr_names = {},
    seen = {},
    gen = 0,
    cache = {},
    caches = 0,
  }
end

local function abort_sheet(sheet, reason)
  sheet.disabled = true
  sheet.overflow = true
  sheet.reason = reason
  sheet.count = 0
  sheet.rspec = {}
  sheet.rorder = {}
  sheet.rstart = {}
  sheet.rn = {}
  sheet.dstart = {}
  sheet.dn = {}
  sheet.p_tag = {}
  sheet.p_id = {}
  sheet.p_comb = {}
  sheet.p_pseudo = {}
  sheet.p_cls_start = {}
  sheet.p_cls_n = {}
  sheet.p_attr_start = {}
  sheet.p_attr_n = {}
  sheet.cls = {}
  sheet.attr_name = {}
  sheet.attr_op = {}
  sheet.attr_val = {}
  sheet.dprop = {}
  sheet.dval = {}
  sheet.rblock = {}
  sheet.rpseudo = {}
  sheet.blocks = {}
  sheet.block_count = 0
  sheet.by_tag = {}
  sheet.by_id = {}
  sheet.by_class = {}
  sheet.general = {}
  sheet.seen = {}
  sheet.decl_count = 0
  sheet.part_count = 0
  sheet.item_count = 0
  sheet.uses_siblings = false
  sheet.attr_names = {}
end

Store.abort = abort_sheet

local function skip_block(s, at)
  local depth, i, quote = 1, at + 1, nil
  while i <= #s do
    local c = s:sub(i, i)
    if quote then
      if c == '\\' then
        i = i + 1
      elseif c == quote then
        quote = nil
      end
    elseif c == '"' or c == "'" then
      quote = c
    elseif c == '{' then
      depth = depth + 1
    elseif c == '}' then
      depth = depth - 1
      if depth == 0 then
        return i + 1
      end
    end
    i = i + 1
  end
  return #s + 1
end

local function add_bucket(map, key, r)
  local list = map[key]
  if not list then
    list = {}
    map[key] = list
  end
  list[#list + 1] = r
end

local function comb_code(c)
  if c == '>' then
    return P_CHILD
  elseif c == ' ' then
    return P_DESC
  elseif c == '+' then
    return P_ADJ
  elseif c == '~' then
    return P_SIB
  end
  return P_SEP
end

local function flatten_selector(sheet, parsed)
  if parsed.pseudo and not sheet.rich then
    return nil
  end
  local parts = parsed.parts
  local nparts = #parts
  local ncls, nattr, sibs = 0, 0, false
  local masks = {}
  for i = 1, nparts do
    local comp = parts[i]
    local link, first, last, root = false, false, false, false
    for j = 1, #comp.pseudos do
      local name = comp.pseudos[j]
      if name == 'link' then
        link = true
      elseif name == 'first-child' then
        first = true
      elseif name == 'last-child' then
        last = true
      elseif name == 'root' then
        root = true
      else
        return nil
      end
    end
    masks[i] = (link and 1 or 0) + (first and 2 or 0) + (last and 4 or 0) + (root and 8 or 0)
    if link then
      sheet.attr_names.href = true
    end
    ncls = ncls + #comp.classes
    nattr = nattr + #comp.attrs
    for j = 1, #comp.attrs do
      sheet.attr_names[comp.attrs[j].name] = true
    end
  end
  for i = 1, #parsed.combs do
    if parsed.combs[i] == '+' or parsed.combs[i] == '~' then
      sibs = true
      break
    end
  end
  if sheet.part_count + nparts > Store.MAX_PARTS or sheet.item_count + ncls + nattr > Store.MAX_ITEMS then
    abort_sheet(sheet, 'parts')
    return nil
  end
  local start = sheet.part_count + 1
  for i = 1, nparts do
    local comp = parts[i]
    local pi = start + i - 1
    sheet.p_tag[pi] = comp.tag
    sheet.p_id[pi] = comp.id
    sheet.p_pseudo[pi] = masks[i]
    if i > 1 then
      sheet.p_comb[pi] = comb_code(parsed.combs[i - 1])
    else
      sheet.p_comb[pi] = P_SEP
    end
    local cs = #sheet.cls + 1
    for j = 1, #comp.classes do
      sheet.cls[cs + j - 1] = comp.classes[j]
    end
    sheet.p_cls_start[pi] = cs
    sheet.p_cls_n[pi] = #comp.classes
    local as = #sheet.attr_name + 1
    for j = 1, #comp.attrs do
      local attr = comp.attrs[j]
      sheet.attr_name[as + j - 1] = attr.name
      sheet.attr_op[as + j - 1] = attr.op
      sheet.attr_val[as + j - 1] = attr.val
    end
    sheet.p_attr_start[pi] = as
    sheet.p_attr_n[pi] = #comp.attrs
  end
  sheet.part_count = sheet.part_count + nparts
  sheet.item_count = sheet.item_count + ncls + nattr
  if sibs then
    sheet.uses_siblings = true
  end
  return start, nparts
end

local function append_rule(sheet, parsed, block_id)
  local limit = sheet.max_rules or Store.MAX_RULES
  if sheet.count >= limit then
    if sheet.rich then
      return false
    end
    abort_sheet(sheet, 'rules')
    return false
  end
  local start, nparts = flatten_selector(sheet, parsed)
  if sheet.disabled or not start then
    return false
  end
  local r = sheet.count + 1
  sheet.count = r
  sheet.rspec[r] = parsed.spec
  sheet.rorder[r] = r
  sheet.rstart[r] = start
  sheet.rn[r] = nparts
  if sheet.rich then
    sheet.rblock[r] = block_id
    sheet.rpseudo[r] = parsed.pseudo
  end
  local last = parsed.parts[nparts]
  if last.id then
    add_bucket(sheet.by_id, last.id, r)
  elseif last.tag then
    add_bucket(sheet.by_tag, last.tag, r)
  elseif last.classes and #last.classes > 0 then
    add_bucket(sheet.by_class, last.classes[1], r)
  else
    local list = sheet.general.all
    if not list then
      list = {}
      sheet.general.all = list
    end
    list[#list + 1] = r
  end
  return r
end

local function parse_simple_selector(text)
  local s = trim(text)
  if s == '' or #s > 512 then
    return nil
  end
  if s:find('[%s%[%]:>+~,]') then
    return nil
  end
  local pos, n = 1, #s
  local comp = { classes = {}, attrs = {}, pseudos = {} }
  local spec_id, spec_class, spec_tag = 0, 0, 0
  local function ident()
    local a, b = s:find('^[%w_%-]+', pos)
    if not a or a ~= pos or b < a then
      return nil
    end
    pos = b + 1
    return s:sub(a, b)
  end
  local c = s:sub(pos, pos)
  if c ~= '.' and c ~= '#' then
    local tag = ident()
    if not tag then
      return nil
    end
    comp.tag = tag:lower()
    spec_tag = 1
    c = s:sub(pos, pos)
  end
  while pos <= n do
    c = s:sub(pos, pos)
    if c ~= '.' and c ~= '#' then
      return nil
    end
    pos = pos + 1
    local name = ident()
    if not name then
      return nil
    end
    if c == '.' then
      comp.classes[#comp.classes + 1] = name
      spec_class = spec_class + 1
    else
      if comp.id then
        return nil
      end
      comp.id = name
      spec_id = spec_id + 1
    end
  end
  if not comp.tag and not comp.id and #comp.classes == 0 then
    return nil
  end
  return {
    parts = { comp },
    combs = {},
    spec = spec_id * 10000 + spec_class * 100 + spec_tag,
    pseudo = nil,
  }
end

local parse_into

parse_into = function(sheet, text, opts, depth)
  local i, n = 1, #text
  local block_vals = {}
  local steps = 0
  local limit = sheet.max_rules or Store.MAX_RULES
  local skip = sheet.rich and '[%s}]' or '[%s;}]'
  while i <= n do
    if sheet.disabled or (sheet.rich and sheet.count >= limit) then
      return
    end
    steps = steps + 1
    if steps >= 16 then
      steps = 0
      Async.checkpoint()
      if sheet.disabled then
        return
      end
    end
    while i <= n and text:sub(i, i):match(skip) do
      i = i + 1
    end
    if i > n then
      break
    end
    if text:sub(i, i) == '@' then
      local j, quote, kind = i + 1, nil, nil
      while j <= n do
        local c = text:sub(j, j)
        if quote then
          if c == quote then
            quote = nil
          end
        elseif c == '"' or c == "'" then
          quote = c
        elseif c == '{' then
          local prelude = text:sub(i + 1, j - 1)
          local after = skip_block(text, j)
          local inner_end = after <= n and after - 2 or n
          if depth < 6 and prelude:lower():match('^%s*media%s+') then
            local query = prelude:match('^%s*[Mm][Ee][Dd][Ii][Aa]%s+(.*)$')
            if Media.matches(query, opts) then
              parse_into(sheet, text:sub(j + 1, inner_end), opts, depth + 1)
            end
          end
          i = after
          kind = 'block'
          break
        elseif c == ';' then
          i = j + 1
          kind = 'semi'
          break
        end
        j = j + 1
      end
      if j > n and not kind then
        break
      end
    else
      local brace = text:find('{', i, true)
      if not brace then
        break
      end
      local j, quote, level = brace + 1, nil, 1
      while j <= n and level > 0 do
        local c = text:sub(j, j)
        if quote then
          if c == '\\' then
            j = j + 1
          elseif c == quote then
            quote = nil
          end
        elseif c == '"' or c == "'" then
          quote = c
        elseif c == '\\' then
          j = j + 1
        elseif c == '{' then
          level = level + 1
        elseif c == '}' then
          level = level - 1
        end
        j = j + 1
      end
      local close = j - 1
      local selectors = text:sub(i, brace - 1)
      if sheet.rich then
        local decls = sheet.decl_parser and sheet.decl_parser(text:sub(brace + 1, close - 1)) or {}
        if #decls > 0 then
          local block_id = nil
          for _, part in ipairs(Selector.split(selectors) or {}) do
            if sheet.disabled or sheet.count >= limit then
              break
            end
            local parsed = parse_simple_selector(part) or Selector.parse(part)
            if parsed then
              if not block_id then
                block_id = sheet.block_count + 1
                sheet.block_count = block_id
                sheet.blocks[block_id] = decls
              end
              append_rule(sheet, parsed, block_id)
              if sheet.disabled then
                return
              end
            end
          end
        end
      elseif parse_decls(text:sub(brace + 1, close - 1), block_vals) then
        local dstart, dn
        for _, part in ipairs(Selector.split(selectors) or {}) do
          if sheet.disabled then
            return
          end
          local parsed = parse_simple_selector(part) or Selector.parse(part)
          if parsed then
            local r = append_rule(sheet, parsed)
            if sheet.disabled then
              return
            end
            if r then
              if not dstart then
                local count = 0
                for p = 1, NP do
                  if block_vals[p] then
                    count = count + 1
                  end
                end
                if sheet.decl_count + count > Store.MAX_DECLS then
                  abort_sheet(sheet, 'decls')
                  return
                end
                dstart = #sheet.dprop + 1
                dn = count
                for p = 1, NP do
                  if block_vals[p] then
                    local k = #sheet.dprop + 1
                    sheet.dprop[k] = p
                    sheet.dval[k] = block_vals[p]
                  end
                end
                sheet.decl_count = sheet.decl_count + count
              end
              sheet.dstart[r] = dstart
              sheet.dn[r] = dn
            end
          end
        end
      end
      i = close + 1
    end
  end
end

function Store.parse(sheet, text, opts)
  if sheet.disabled then
    return
  end
  local raw = text or ''
  sheet.bytes = sheet.bytes + #raw
  if sheet.bytes > Store.MAX_BYTES then
    abort_sheet(sheet, 'bytes')
    return
  end
  raw = strip_comments(raw)
  if raw == '' then
    return
  end
  parse_into(sheet, raw, opts, 0)
end

return Store
