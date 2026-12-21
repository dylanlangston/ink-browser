local Store = dofile('src/css_store.lua')
local Match = {}

local PROP_NAMES = Store.PROP_NAMES
local NP = Store.NP
local P_SEP = Store.P_SEP
local P_CHILD = Store.P_CHILD
local P_DESC = Store.P_DESC
local P_ADJ = Store.P_ADJ
local P_SIB = Store.P_SIB

local function attr_matches(name, op, val, attrs, id, cls)
  local have
  if attrs then
    have = attrs[name]
  end
  if have == nil then
    if name == 'id' then
      have = id
    elseif name == 'class' then
      have = cls
    end
  end
  if have == nil then
    return false
  end
  if have == true then
    have = ''
  end
  if not op then
    return true
  end
  local a, v = tostring(have), tostring(val)
  if op == '=' then
    return a == v
  elseif op == '~=' then
    for part in a:gmatch('%S+') do
      if part == v then
        return true
      end
    end
    return false
  elseif op == '|=' then
    return a == v or a:sub(1, #v + 1) == v .. '-'
  elseif op == '^=' then
    return #v > 0 and a:sub(1, #v) == v
  elseif op == '$=' then
    return #v > 0 and a:sub(-#v) == v
  elseif op == '*=' then
    return #v > 0 and a:find(v, 1, true) ~= nil
  end
  return false
end

local function has_class(cls, want)
  if not cls then
    return false
  end
  for part in cls:gmatch('%S+') do
    if part == want then
      return true
    end
  end
  return false
end

local function has_pseudo(mask, bit)
  return math.floor(mask / bit) % 2 == 1
end

local function match_compound(sheet, pi, tag, id, cls, attrs, first, last)
  local ptag = sheet.p_tag[pi]
  if ptag and ptag ~= tag then
    return false
  end
  local pid = sheet.p_id[pi]
  if pid and (id or '') ~= pid then
    return false
  end
  local cs = sheet.p_cls_start[pi]
  local ce = cs + sheet.p_cls_n[pi] - 1
  for k = cs, ce do
    if not has_class(cls, sheet.cls[k]) then
      return false
    end
  end
  local as = sheet.p_attr_start[pi]
  local ae = as + sheet.p_attr_n[pi] - 1
  for k = as, ae do
    if not attr_matches(sheet.attr_name[k], sheet.attr_op[k], sheet.attr_val[k], attrs, id, cls) then
      return false
    end
  end
  local mask = sheet.p_pseudo[pi]
  if mask ~= 0 then
    if has_pseudo(mask, 1) then
      if tag ~= 'a' or not attrs or attrs.href == nil then
        return false
      end
    end
    if has_pseudo(mask, 2) and not first then
      return false
    end
    if has_pseudo(mask, 4) and not last then
      return false
    end
    if has_pseudo(mask, 8) and tag ~= 'html' then
      return false
    end
  end
  return true
end

local function match_here(sheet, style, pi, sel_start, depth, sib)
  if sib then
    if not match_compound(sheet, pi, sib.tag, sib.id, sib.cls, sib.attrs, sib.first, true) then
      return false
    end
  elseif
    not match_compound(
      sheet,
      pi,
      style.tag[depth],
      style.id[depth],
      style.cls[depth],
      style.attrs[depth],
      style.n_first[depth],
      style.n_last[depth]
    )
  then
    return false
  end
  if pi == sel_start then
    return true
  end
  local comb = sheet.p_comb[pi]
  local parent_depth = sib and sib.parent_depth or (depth - 1)
  local prev_sib = sib and sib.prev or style.prev[depth]
  if comb == P_CHILD then
    if parent_depth < 1 then
      return false
    end
    return match_here(sheet, style, pi - 1, sel_start, parent_depth, nil)
  elseif comb == P_DESC then
    local d = parent_depth
    while d >= 1 do
      if match_here(sheet, style, pi - 1, sel_start, d, nil) then
        return true
      end
      d = d - 1
    end
    return false
  elseif comb == P_ADJ then
    if not prev_sib then
      return false
    end
    return match_here(sheet, style, pi - 1, sel_start, nil, prev_sib)
  elseif comb == P_SIB then
    local s = prev_sib
    while s do
      if match_here(sheet, style, pi - 1, sel_start, nil, s) then
        return true
      end
      s = s.prev
    end
    return false
  end
  return false
end

local function consider(sheet, style, list, depth, gen)
  if not list then
    return
  end
  local seen = sheet.seen
  local win_spec, win_order, win_val = style.win_spec, style.win_order, style.win_val
  for i = 1, #list do
    local r = list[i]
    if seen[r] ~= gen then
      seen[r] = gen
      local rstart = sheet.rstart[r]
      if match_here(sheet, style, rstart + sheet.rn[r] - 1, rstart, depth, nil) then
        local spec = sheet.rspec[r]
        local order = sheet.rorder[r]
        local ds = sheet.dstart[r]
        local de = ds + sheet.dn[r] - 1
        for k = ds, de do
          local p = sheet.dprop[k]
          local ws = win_spec[p]
          if spec > ws or (spec == ws and order > win_order[p]) then
            win_spec[p] = spec
            win_order[p] = order
            win_val[p] = sheet.dval[k]
          end
        end
      end
    end
  end
end

function Match.new_style(sheet)
  return {
    sheet = sheet,
    depth = 0,
    tag = {},
    id = {},
    cls = {},
    attrs = {},
    n_first = {},
    n_last = {},
    prev = {},
    first_done = {},
    last_sib = {},
    res = {},
    inline_vals = {},
    win_spec = {},
    win_order = {},
    win_val = {},
  }
end

local function update_siblings(style, parent, tag, id, cls, attrs, first)
  local prev = style.last_sib[parent]
  local desc = {
    tag = tag,
    id = id,
    cls = cls,
    attrs = attrs,
    first = first,
    prev = prev,
    parent_depth = parent,
  }
  style.last_sib[parent] = desc
end

local function sync_current(style, sheet, tag, attrs)
  local d = style.depth + 1
  local parent = style.depth
  style.tag[d] = tag
  style.id[d] = attrs and attrs.id
  style.cls[d] = attrs and attrs.class
  style.attrs[d] = attrs
  style.n_first[d] = not style.first_done[parent]
  style.n_last[d] = true
  style.prev[d] = sheet.uses_siblings and style.last_sib[parent] or nil
  return d
end

function Match.match(style, sheet, tag, attrs)
  local res = style.res
  for i = 1, NP do
    res[PROP_NAMES[i]] = nil
  end
  if sheet.disabled then
    return res
  end
  local d = sync_current(style, sheet, tag, attrs)
  local win_spec, win_order, win_val = style.win_spec, style.win_order, style.win_val
  for p = 1, NP do
    win_spec[p] = -1
    win_order[p] = 0
    win_val[p] = nil
  end
  local gen = sheet.gen + 1
  sheet.gen = gen
  if sheet.count > 0 then
    consider(sheet, style, sheet.general.all, d, gen)
    consider(sheet, style, sheet.by_tag[tag], d, gen)
    if attrs then
      if attrs.id then
        consider(sheet, style, sheet.by_id[attrs.id], d, gen)
      end
      if attrs.class then
        for c in attrs.class:gmatch('%S+') do
          consider(sheet, style, sheet.by_class[c], d, gen)
        end
      end
    end
  end
  local inline = style.inline_vals
  if attrs and attrs.style and attrs.style ~= '' then
    Store.parse_decls(attrs.style, inline)
  else
    for p = 1, NP do
      inline[p] = nil
    end
  end
  for p = 1, NP do
    local val = inline[p]
    if val == nil then
      val = win_val[p]
    end
    if p == Store.PROP_INDEX['background-color'] and val == nil and attrs and attrs.bgcolor then
      val = attrs.bgcolor
    end
    if val ~= nil then
      res[PROP_NAMES[p]] = val
    end
  end
  return res
end

function Match.push(style, tag, attrs)
  local sheet = style.sheet
  local d = style.depth + 1
  local parent = style.depth
  local id = attrs and attrs.id
  local cls = attrs and attrs.class
  local first = not style.first_done[parent]
  style.tag[d] = tag
  style.id[d] = id
  style.cls[d] = cls
  style.attrs[d] = attrs
  style.n_first[d] = first
  style.n_last[d] = true
  if sheet.uses_siblings then
    local prev = style.last_sib[parent]
    style.prev[d] = prev
    update_siblings(style, parent, tag, id, cls, attrs, first)
  else
    style.prev[d] = nil
  end
  style.first_done[parent] = true
  style.first_done[d] = nil
  style.last_sib[d] = nil
  style.depth = d
end

function Match.pop(style)
  local d = style.depth
  if d <= 0 then
    return
  end
  style.tag[d] = nil
  style.id[d] = nil
  style.cls[d] = nil
  style.attrs[d] = nil
  style.n_first[d] = nil
  style.n_last[d] = nil
  style.prev[d] = nil
  style.first_done[d] = nil
  style.last_sib[d] = nil
  style.depth = d - 1
end

local function node_previous(el)
  local p = el.parent
  if not p then
    return nil
  end
  local prev
  for _, c in ipairs(p.children or {}) do
    if c == el then
      return prev
    elseif c.type == 'element' then
      prev = c
    end
  end
  return nil
end

local function node_first_last(el, last)
  local p = el.parent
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
  return (last and final or first) == el
end

local function node_fields(el)
  local attrs = el.attrs
  local id = el.id
  local cls
  if attrs then
    id = attrs.id or id
    cls = attrs.class
  end
  if cls == nil and el.classes and #el.classes > 0 then
    cls = table.concat(el.classes, ' ')
  end
  return el.tag, id, cls, attrs
end

local function previous_chain(node, parent_depth)
  local list = {}
  local p = node_previous(node)
  while p do
    list[#list + 1] = p
    p = node_previous(p)
  end
  local desc = nil
  for i = #list, 1, -1 do
    local sib = list[i]
    local tag, id, cls, attrs = node_fields(sib)
    desc = {
      tag = tag,
      id = id,
      cls = cls,
      attrs = attrs,
      first = node_first_last(sib, false),
      prev = desc,
      parent_depth = parent_depth,
    }
  end
  return desc
end

local function legacy_style(sheet, el)
  local style = Match.new_style(sheet)
  local chain = {}
  local cur = el
  while cur and #chain < 64 do
    chain[#chain + 1] = cur
    cur = cur.parent
  end
  local depth = #chain
  for i = 1, depth do
    local node = chain[depth - i + 1]
    local tag, id, cls, attrs = node_fields(node)
    style.tag[i] = tag
    style.id[i] = id
    style.cls[i] = cls
    style.attrs[i] = attrs
    style.n_first[i] = node_first_last(node, false)
    style.n_last[i] = node_first_last(node, true)
    style.prev[i] = previous_chain(node, i - 1)
  end
  return style, depth
end

local function dom_prev(node)
  local parent = node.parent
  if not parent then
    return nil
  end
  local prev = nil
  for _, child in ipairs(parent.children or {}) do
    if child == node then
      return prev
    elseif child.type == 'element' then
      prev = child
    end
  end
  return nil
end

local function dom_edge(node, want_last)
  local parent = node.parent
  if not parent then
    return true
  end
  local first, last = nil, nil
  for _, child in ipairs(parent.children or {}) do
    if child.type == 'element' then
      first = first or child
      last = child
    end
  end
  return (want_last and last or first) == node
end

local function match_dom_compound(sheet, pi, el)
  local attrs = el.attrs or {}
  local id = attrs.id or el.id
  local cls = attrs.class
  if cls == nil and el.classes and #el.classes > 0 then
    cls = table.concat(el.classes, ' ')
  end
  local mask = sheet.p_pseudo[pi]
  local first, last = nil, nil
  if mask and (has_pseudo(mask, 2) or has_pseudo(mask, 4)) then
    first = dom_edge(el, false)
    last = dom_edge(el, true)
  end
  return match_compound(sheet, pi, el.tag or '', id, cls, attrs, first, last)
end

local function match_dom_at(sheet, pi, sel_start, el)
  if not match_dom_compound(sheet, pi, el) then
    return false
  end
  if pi == sel_start then
    return true
  end
  local comb = sheet.p_comb[pi]
  if comb == P_CHILD then
    local parent = el.parent
    return parent ~= nil and parent.type == 'element' and match_dom_at(sheet, pi - 1, sel_start, parent)
  elseif comb == P_DESC then
    local parent = el.parent
    while parent and parent.type == 'element' do
      if match_dom_at(sheet, pi - 1, sel_start, parent) then
        return true
      end
      parent = parent.parent
    end
    return false
  elseif comb == P_ADJ then
    local prev = dom_prev(el)
    return prev ~= nil and match_dom_at(sheet, pi - 1, sel_start, prev)
  elseif comb == P_SIB then
    local prev = dom_prev(el)
    while prev do
      if match_dom_at(sheet, pi - 1, sel_start, prev) then
        return true
      end
      prev = dom_prev(prev)
    end
    return false
  end
  return false
end

function Match.dom_rules(sheet, el, pseudo, out)
  out = out or {}
  for i = #out, 1, -1 do
    out[i] = nil
  end
  if not sheet or sheet.disabled or sheet.count == 0 or not el then
    return out
  end
  local gen = sheet.gen + 1
  sheet.gen = gen
  local seen = sheet.seen
  local function consider(list)
    if not list then
      return
    end
    for i = 1, #list do
      local r = list[i]
      if seen[r] ~= gen then
        seen[r] = gen
        if sheet.rpseudo[r] == pseudo then
          local rs = sheet.rstart[r]
          if match_dom_at(sheet, rs + sheet.rn[r] - 1, rs, el) then
            out[#out + 1] = r
          end
        end
      end
    end
  end
  consider(sheet.general.all)
  consider(sheet.by_tag[el.tag])
  local attrs = el.attrs
  if attrs then
    if attrs.id then
      consider(sheet.by_id[attrs.id])
    end
    if attrs.class then
      for c in attrs.class:gmatch('%S+') do
        consider(sheet.by_class[c])
      end
    end
  end
  return out
end

function Match.decls(sheet, el)
  if sheet.disabled or sheet.count == 0 then
    return nil
  end
  local style, depth = legacy_style(sheet, el)
  local gen = sheet.gen + 1
  sheet.gen = gen
  local win_spec, win_order, win_val = style.win_spec, style.win_order, style.win_val
  for p = 1, NP do
    win_spec[p] = -1
    win_order[p] = 0
    win_val[p] = nil
  end
  local tag, id, cls = style.tag[depth], style.id[depth], style.cls[depth]
  consider(sheet, style, sheet.general.all, depth, gen)
  consider(sheet, style, sheet.by_tag[tag], depth, gen)
  if id then
    consider(sheet, style, sheet.by_id[id], depth, gen)
  end
  if cls then
    for c in cls:gmatch('%S+') do
      consider(sheet, style, sheet.by_class[c], depth, gen)
    end
  end
  local props = nil
  for p = 1, NP do
    if win_val[p] ~= nil then
      props = props or {}
      props[PROP_NAMES[p]] = win_val[p]
    end
  end
  return props
end

return Match
