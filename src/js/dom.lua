-- Bounded DOM builder, serializer and JavaScript DOM bridge.
local Tokenizer = dofile('src/html/tokenizer.lua')
local URL = dofile('src/url.lua')
local Entities = dofile('src/html/entities.lua')
local V = dofile('src/js/values.lua')
local WebJS = dofile('src/web_js.lua')
local HTML_VOID = {
  area = true,
  base = true,
  br = true,
  col = true,
  embed = true,
  hr = true,
  img = true,
  input = true,
  link = true,
  meta = true,
  param = true,
  source = true,
  track = true,
  wbr = true,
}

local DOM = {}

local VOID = Tokenizer.VOID
local MAX_NODES = 3500
local MAX_TEXT = 131072
local MAX_SCRIPT_TEXT = 230400
local MAX_DEPTH = 64
local MAX_SERIALIZE = 1048576

local function new_node(kind, tag)
  return {
    type = kind,
    tag = tag or '',
    attrs = {},
    children = {},
    listeners = {},
  }
end

local function append_child(parent, child)
  child.parent = parent
  if not child.owner_doc then
    child.owner_doc = parent.owner_doc or (parent.type == 'document' and parent or nil)
  end
  parent.children[#parent.children + 1] = child
end

local function new_element(tag, attrs)
  local node = new_node('element', tag)
  if attrs then
    for k, v in pairs(attrs) do
      node.attrs[k] = v
    end
  end
  return node
end

local function element_children(node)
  local out = {}
  for _, c in ipairs(node.children or {}) do
    if c.type == 'element' then
      out[#out + 1] = c
    end
  end
  return out
end

local function text_of(node)
  local parts = {}
  local seen = {}
  local function walk(n)
    if seen[n] then
      return
    end
    seen[n] = true
    if n.type == 'text' then
      parts[#parts + 1] = n.data or ''
    elseif n.type == 'element' or n.type == 'document' or n.type == 'fragment' then
      for _, c in ipairs(n.children) do
        walk(c)
      end
    end
  end
  walk(node)
  return table.concat(parts)
end

local function find_first(node, tag)
  for _, c in ipairs(node.children or {}) do
    if c.type == 'element' then
      if c.tag == tag then
        return c
      end
      local hit = find_first(c, tag)
      if hit then
        return hit
      end
    end
  end
  return nil
end

local function find_id(node, id)
  if node.type == 'element' and node.attrs.id == id then
    return node
  end
  for _, c in ipairs(node.children or {}) do
    if c.type == 'element' then
      local hit = find_id(c, id)
      if hit then
        return hit
      end
    end
  end
  return nil
end

local function collect(node, predicate, out, seen)
  seen = seen or {}
  if seen[node] then
    return out
  end
  seen[node] = true
  for _, c in ipairs(node.children or {}) do
    if c.type == 'element' then
      if predicate(c) then
        out[#out + 1] = c
      end
      collect(c, predicate, out, seen)
    end
  end
  return out
end

local function ensure_structure(root)
  local html = nil
  for _, c in ipairs(root.children) do
    if c.type == 'element' and c.tag == 'html' then
      html = c
      break
    end
  end
  if not html then
    html = new_element('html')
    local old = root.children
    root.children = { html }
    html.parent = root
    for _, c in ipairs(old) do
      append_child(html, c)
    end
  end
  local head, body
  for _, c in ipairs(html.children) do
    if c.type == 'element' and c.tag == 'head' then
      head = c
    elseif c.type == 'element' and c.tag == 'body' then
      body = c
    end
  end
  if not head then
    head = new_element('head')
    head.parent = html
    table.insert(html.children, 1, head)
  end
  if not body then
    body = new_element('body')
    local keep = {}
    for _, c in ipairs(html.children) do
      if c == head or (c.type == 'text' and (c.data or ''):match('^%s*$')) then
        keep[#keep + 1] = c
      else
        append_child(body, c)
      end
    end
    keep[#keep + 1] = body
    html.children = keep
  end
  return html, head, body
end

local function parse_fragment(html, parent)
  local pos, len = 1, #html
  local stack = { parent }
  local function top()
    return stack[#stack]
  end
  while pos <= len do
    local lt = html:find('<', pos, true)
    if not lt then
      local text = Entities.decode(html:sub(pos))
      if text ~= '' then
        local t = new_node('text')
        t.data = text
        append_child(top(), t)
      end
      break
    end
    if lt > pos then
      local text = Entities.decode(html:sub(pos, lt - 1))
      if text ~= '' then
        local t = new_node('text')
        t.data = text
        append_child(top(), t)
      end
    end
    if html:sub(lt, lt + 3) == '<!--' then
      local close = html:find('-->', lt + 4, true)
      pos = close and (close + 3) or (len + 1)
    else
      local gt, qi, qc = nil, lt + 1, nil
      while qi <= len do
        local ch = html:sub(qi, qi)
        if qc then
          if ch == qc then
            qc = nil
          end
        elseif ch == '"' or ch == "'" then
          qc = ch
        elseif ch == '>' then
          gt = qi
          break
        end
        qi = qi + 1
      end
      if not gt then
        break
      end
      local inner = html:sub(lt + 1, gt - 1)
      if inner:sub(1, 1) == '/' then
        local name = inner:match('^/%s*([%w:_%-]+)') or ''
        name = name:lower()
        for i = #stack, 2, -1 do
          if stack[i].tag == name then
            for _ = #stack, i, -1 do
              table.remove(stack)
            end
            break
          end
        end
      elseif inner:sub(1, 1) ~= '!' and inner:sub(1, 1) ~= '?' then
        local tag = (inner:match('^([%w:_%-]+)') or ''):lower()
        if tag ~= '' then
          local attrs = {}
          local rest = inner:sub(#tag + 1)
          local ai, an = 1, #rest
          while ai <= an do
            while ai <= an and rest:sub(ai, ai):match('[%s/]') do
              ai = ai + 1
            end
            if ai > an then
              break
            end
            local ns, ne = rest:find('^[^%s=/>]+', ai)
            if not ns then
              break
            end
            local name = rest:sub(ns, ne):lower()
            ai = ne + 1
            while ai <= an and rest:sub(ai, ai):match('%s') do
              ai = ai + 1
            end
            local value = ''
            if rest:sub(ai, ai) == '=' then
              ai = ai + 1
              while ai <= an and rest:sub(ai, ai):match('%s') do
                ai = ai + 1
              end
              local q = rest:sub(ai, ai)
              if q == '"' or q == "'" then
                local e = rest:find(q, ai + 1, true)
                if e then
                  value = rest:sub(ai + 1, e - 1)
                  ai = e + 1
                else
                  ai = an + 1
                end
              else
                local vs, ve = rest:find('^[^%s>]+', ai)
                if vs then
                  value = rest:sub(vs, ve)
                  ai = ve + 1
                end
              end
            end
            attrs[name] = Entities.decode(value)
          end
          local selfclose = rest:match('/%s*$') ~= nil
          if tag == 'tr' and top().tag == 'table' then
            local tb = new_element('tbody')
            append_child(top(), tb)
            stack[#stack + 1] = tb
          end
          local el = new_element(tag, attrs)
          append_child(top(), el)
          if not selfclose and not HTML_VOID[tag] then
            stack[#stack + 1] = el
          end
        end
      end
      pos = gt + 1
    end
  end
  return parent
end

function DOM.build(ctx, filename, base, opts)
  opts = opts or {}
  local max_nodes = opts.max_nodes or MAX_NODES
  local root = new_node('document')
  root.base = base
  root.ctx = ctx
  root.parent = nil
  local stack = { root }
  local nodes, text_bytes, script_bytes = 1, 0, 0
  local keep_nbsp = opts.keep_nbsp == true
  local function current()
    return stack[#stack]
  end
  local function capped()
    return nodes >= max_nodes or #stack >= MAX_DEPTH
  end
  Tokenizer.run(ctx, filename, {
    doctype = function(raw)
      local lower = raw:lower()
      local name = lower:match('^<!doctype%s+([%w:_%-]+)') or 'html'
      local node = new_node('doctype')
      node.name = name
      nodes = nodes + 1
      append_child(root, node)
    end,
    open = function(tag, attrs, selfclose)
      if
        stack[#stack]
        and stack[#stack].tag == 'p'
        and (
          tag == 'p'
          or tag == 'table'
          or tag == 'div'
          or tag == 'blockquote'
          or tag == 'address'
          or tag == 'article'
          or tag == 'aside'
          or tag == 'dd'
          or tag == 'dl'
          or tag == 'dt'
          or tag == 'fieldset'
          or tag == 'figure'
          or tag == 'footer'
          or tag == 'form'
          or tag == 'h1'
          or tag == 'h2'
          or tag == 'h3'
          or tag == 'h4'
          or tag == 'h5'
          or tag == 'h6'
          or tag == 'header'
          or tag == 'hr'
          or tag == 'li'
          or tag == 'main'
          or tag == 'nav'
          or tag == 'ol'
          or tag == 'pre'
          or tag == 'section'
          or tag == 'ul'
        )
      then
        table.remove(stack)
      end
      local parent = current()
      if capped() then
        if not VOID[tag] and not selfclose then
          stack[#stack + 1] = { capped = true }
        end
        return
      end
      if tag == 'tr' and parent and parent.tag == 'table' then
        local tb = new_element('tbody')
        nodes = nodes + 1
        append_child(parent, tb)
        stack[#stack + 1] = tb
        parent = tb
      end
      local el = new_element(tag, attrs)
      nodes = nodes + 1
      append_child(parent, el)
      if not VOID[tag] and not selfclose and tag ~= 'svg' then
        stack[#stack + 1] = el
      elseif tag == 'svg' and not selfclose then
        stack[#stack + 1] = { capped = true }
      end
    end,
    close = function(tag)
      local idx
      for i = #stack, 1, -1 do
        if stack[i].tag == tag then
          idx = i
          break
        end
      end
      if idx then
        while #stack >= idx do
          table.remove(stack)
        end
      end
    end,
    keep_nbsp = keep_nbsp,
    text = function(text)
      if text == '' then
        return
      end
      local top = current()
      if not top or top.capped then
        return
      end
      if top.tag == 'script' or top.tag == 'style' then
        if script_bytes >= MAX_SCRIPT_TEXT then
          return
        end
        text = text:sub(1, MAX_SCRIPT_TEXT - script_bytes)
        script_bytes = script_bytes + #text
      else
        if text_bytes >= MAX_TEXT then
          return
        end
        text = text:sub(1, MAX_TEXT - text_bytes)
        text_bytes = text_bytes + #text
      end
      local node = new_node('text')
      node.data = text
      nodes = nodes + 1
      append_child(top, node)
    end,
  })
  ensure_structure(root)
  root.title = ''
  local t = find_first(root, 'title')
  if t then
    root.title = (text_of(t):gsub('%s+', ' '):gsub('^%s+', ''):gsub('%s+$', ''))
  end
  return root
end

local function escape_text(s)
  return (tostring(s or ''):gsub('&', '&amp;'):gsub('<', '&lt;'):gsub('>', '&gt;'))
end

local function escape_attr(s)
  return (tostring(s or ''):gsub('&', '&amp;'):gsub('"', '&quot;'):gsub('<', '&lt;'))
end

function DOM.serialize(doc)
  local out, size = {}, 0
  local seen = {}
  local function add(s)
    if size >= MAX_SERIALIZE then
      return
    end
    s = s:sub(1, MAX_SERIALIZE - size)
    out[#out + 1] = s
    size = size + #s
  end
  local function walk(node)
    if seen[node] then
      return
    end
    seen[node] = true
    if node.type == 'document' or node.type == 'fragment' then
      for _, c in ipairs(node.children) do
        walk(c)
      end
    elseif node.type == 'text' then
      add(escape_text(node.data))
    elseif node.type == 'comment' then
      add('<!--' .. tostring(node.data or ''):gsub('%-%-', '- -') .. '-->')
    elseif node.type == 'doctype' then
      add('<!DOCTYPE ' .. tostring(node.name or 'html') .. '>')
    elseif node.type == 'element' then
      if node.tag == 'script' then
        return
      end
      add('<' .. node.tag)
      local keys = {}
      for k in pairs(node.attrs) do
        keys[#keys + 1] = k
      end
      table.sort(keys)
      for _, k in ipairs(keys) do
        add(' ' .. k .. '="' .. escape_attr(node.attrs[k]) .. '"')
      end
      add('>')
      if not VOID[node.tag] then
        for _, c in ipairs(node.children) do
          walk(c)
        end
        add('</' .. node.tag .. '>')
      end
    end
  end
  walk(doc)
  return table.concat(out)
end

function DOM.script_nodes(doc)
  return collect(doc, function(n)
    return n.tag == 'script'
  end, {})
end

local function camel_to_css(name)
  return (name:gsub('(%u)', function(c)
    return '-' .. c:lower()
  end))
end

local function css_to_camel(name)
  return (name:gsub('%-(%l)', function(c)
    return c:upper()
  end))
end

local function parse_style(text)
  local map = {}
  for part in tostring(text or ''):gmatch('[^;]+') do
    local k, v = part:match('^%s*([%w%-]+)%s*:%s*(.-)%s*$')
    if k then
      map[k:lower()] = v
    end
  end
  return map
end

local function style_text(map)
  local keys = {}
  for k in pairs(map) do
    keys[#keys + 1] = k
  end
  table.sort(keys)
  local parts = {}
  for _, k in ipairs(keys) do
    parts[#parts + 1] = k .. ': ' .. tostring(map[k])
  end
  return table.concat(parts, '; ')
end

function DOM.install(rt, doc, install_opts)
  local methods = {}
  local wrappers = setmetatable({}, { __mode = 'k' })
  local style_objects = setmetatable({}, { __mode = 'k' })

  local function owner_of(node)
    return node.owner_doc or (node.type == 'document' and node or doc)
  end

  local function wrap(node)
    if not node then
      return V.NULL
    end
    local hit = wrappers[node]
    if hit then
      return hit
    end
    local cls = node.type == 'document' and 'Document'
      or (node.type == 'doctype' and 'DocumentType' or 'HTMLElement')
    local obj = V.new_host(rt, cls, {
      rt = rt,
      doc = owner_of(node),
      node = node,
      wrap = wrap,
    }, nil, nil)
    obj.host.get = function(data, key)
      return DOM.host_get(data, key, methods)
    end
    obj.host.set = function(data, key, val)
      return DOM.host_set(data, key, val, wrap)
    end
    wrappers[node] = obj
    return obj
  end

  local function native(name, fn, length)
    return V.native(rt, fn, name, length or 0)
  end
  local computed_style_for

  local function mark_dirty()
    doc.dirty = true
    doc._dom_css = nil
  end

  local function dom_error(name, code, msg)
    local err = V.make_error(rt, 'Error', msg)
    err.props.name = name
    err.props.code = code
    return err
  end

  local function fail_dom(name, code, msg)
    V.throw(rt, dom_error(name, code, msg))
  end

  local function check_node_name(name)
    if
      type(name) ~= 'string'
      or name == ''
      or name:find('%z', 1, true)
      or not name:match('^[%a_:][%w_:%.%-]*$')
    then
      fail_dom('INVALID_CHARACTER_ERR', 5, 'invalid character in name')
    end
  end

  local function check_ns_name(ns, qname)
    check_node_name(qname)
    if ns == V.NULL or ns == V.UNDEF then
      ns = nil
    end
    local prefix, localname = qname:match('^([^:]*):([^:]*)$')
    if qname:find(':', 1, true) and (not prefix or prefix == '' or localname == '') then
      fail_dom('NAMESPACE_ERR', 14, 'malformed qualified name')
    end
    if not ns then
      if prefix then
        fail_dom('NAMESPACE_ERR', 14, 'prefix without namespace')
      end
      return nil, nil, qname
    end
    if prefix then
      if prefix == 'xml' and ns ~= 'http://www.w3.org/XML/1998/namespace' then
        fail_dom('NAMESPACE_ERR', 14, 'xml prefix bound to wrong namespace')
      end
      if prefix == 'xmlns' and ns ~= 'http://www.w3.org/2000/xmlns/' then
        fail_dom('NAMESPACE_ERR', 14, 'xmlns prefix bound to wrong namespace')
      end
      if ns == 'http://www.w3.org/2000/xmlns/' and prefix ~= 'xmlns' then
        fail_dom('NAMESPACE_ERR', 14, 'xmlns namespace requires xmlns prefix')
      end
      return ns, prefix, localname
    end
    if ns == 'http://www.w3.org/2000/xmlns/' then
      fail_dom('NAMESPACE_ERR', 14, 'xmlns namespace requires xmlns prefix')
    end
    return ns, nil, qname
  end

  local function form_owner(node)
    local cur = node.parent
    while cur do
      if cur.type == 'element' and cur.tag == 'form' then
        return cur
      end
      cur = cur.parent
    end
    return nil
  end

  local function form_controls(form)
    local found = collect(form, function(n)
      return n.tag == 'input' or n.tag == 'select' or n.tag == 'textarea' or n.tag == 'button'
    end, {})
    return found
  end

  local function make_live_collection(getter, named_null)
    local obj = V.new_host(rt, 'HTMLCollection', {}, nil, nil)
    obj.host.get = function(_, key)
      local items = getter()
      if key == 'length' then
        return #items
      end
      local idx = tonumber(key)
      if idx and idx >= 0 and idx == math.floor(idx) then
        return items[idx + 1] and wrap(items[idx + 1]) or V.UNDEF
      end
      if key == 'item' then
        return native('item', function(_, _, args)
          local i = math.floor(V.to_number(rt, args[1] or 0))
          local list = getter()
          return list[i + 1] and wrap(list[i + 1]) or V.NULL
        end, 1)
      end
      if key == 'namedItem' then
        return native('namedItem', function(_, _, args)
          local want = V.to_string(rt, args[1])
          local list = getter()
          for _, n in ipairs(list) do
            if n.attrs.name == want or n.attrs.id == want then
              return wrap(n)
            end
          end
          return V.NULL
        end, 1)
      end
      for _, n in ipairs(items) do
        if n.attrs.name == key or n.attrs.id == key then
          return wrap(n)
        end
      end
      return named_null and V.NULL or V.UNDEF
    end
    return obj
  end

  local function form_controls_collection(form)
    return make_live_collection(function()
      return form_controls(form)
    end, true)
  end

  local function option_list(select)
    return collect(select, function(n)
      return n.tag == 'option'
    end, {})
  end

  local function direct_child(node, tag)
    for _, c in ipairs(node.children or {}) do
      if c.type == 'element' and c.tag == tag then
        return c
      end
    end
    return nil
  end

  local function direct_children(node, tag)
    local out = {}
    for _, c in ipairs(node.children or {}) do
      if c.type == 'element' and c.tag == tag then
        out[#out + 1] = c
      end
    end
    return out
  end

  local function table_rows(table)
    return collect(table, function(n)
      return n.tag == 'tr'
    end, {})
  end

  local function section_rows(section)
    return direct_children(section, 'tr')
  end

  local function row_cells(row)
    local out = {}
    for _, c in ipairs(row.children or {}) do
      if c.type == 'element' and (c.tag == 'td' or c.tag == 'th') then
        out[#out + 1] = c
      end
    end
    return out
  end

  local function nearest_table(node)
    local cur = node.parent
    while cur do
      if cur.type == 'element' and cur.tag == 'table' then
        return cur
      end
      cur = cur.parent
    end
    return nil
  end

  local function owner_of_node(node)
    return node.owner_doc or (node.type == 'document' and node or doc)
  end

  local function new_row_like(doc_node)
    local row = new_element('tr')
    row.owner_doc = doc_node
    return row
  end

  local function table_section_for_row(table, index)
    local rows = table_rows(table)
    if #rows == 0 then
      local tb = new_element('tbody')
      tb.owner_doc = owner_of_node(table)
      append_child(table, tb)
      return tb, 0
    end
    local head = direct_child(table, 'thead')
    if index == 0 and head then
      return head, 0
    end
    local bodies = direct_children(table, 'tbody')
    local sec = bodies[#bodies]
    if sec then
      local offset = #section_rows(sec)
      if head then
        offset = offset + #section_rows(head)
      end
      local local_index = math.max(0, index - offset)
      return sec, local_index
    end
    if head then
      return head, math.min(index, #section_rows(head))
    end
    local foot = direct_child(table, 'tfoot')
    if foot then
      return foot, math.min(index, #section_rows(foot))
    end
    local tb = new_element('tbody')
    tb.owner_doc = owner_of_node(table)
    append_child(table, tb)
    return tb, 0
  end

  local function insert_row_in_section(sec, index)
    local rows = section_rows(sec)
    local row = new_row_like(owner_of_node(sec))
    if index == nil or index < 0 or index >= #rows then
      append_child(sec, row)
    else
      local ref = rows[index + 1]
      local at = #sec.children + 1
      for i, c in ipairs(sec.children) do
        if c == ref then
          at = i
          break
        end
      end
      row.parent = sec
      row.owner_doc = owner_of_node(sec)
      table.insert(sec.children, at, row)
    end
    mark_dirty()
    return row
  end

  local function collection(nodes)
    local arr = V.new_array(rt)
    for _, n in ipairs(nodes) do
      V.array_push(arr, wrap(n))
    end
    return arr
  end

  local function matches_selector(node, sel)
    if type(sel) ~= 'string' or node.type ~= 'element' then
      return false
    end
    sel = sel:match('^%s*(.-)%s*$')
    if sel:sub(1, 1) == '#' then
      return node.attrs.id == sel:sub(2)
    elseif sel:sub(1, 1) == '.' then
      local want = sel:sub(2)
      for c in tostring(node.attrs.class or ''):gmatch('%S+') do
        if c == want then
          return true
        end
      end
      return false
    end
    local tag, cls = sel:match('^([%w%-]+)%.(.+)$')
    if tag then
      if node.tag ~= tag:lower() then
        return false
      end
      for c in tostring(node.attrs.class or ''):gmatch('%S+') do
        if c == cls then
          return true
        end
      end
      return false
    end
    return node.tag == sel:lower()
  end

  local function query_all(root, sel)
    return collect(root, function(n)
      return matches_selector(n, sel)
    end, {})
  end

  local function event_ensure_methods(ev)
    if not V.get(rt, ev, 'preventDefault') or V.get(rt, ev, 'preventDefault') == V.UNDEF then
      V.set(
        rt,
        ev,
        'preventDefault',
        native('preventDefault', function(_, this)
          if V.truthy(V.get(rt, this, 'cancelable')) then
            V.set(rt, this, 'defaultPrevented', true)
          end
          return V.UNDEF
        end, 0)
      )
      V.set(
        rt,
        ev,
        'stopPropagation',
        native('stopPropagation', function(_, this)
          V.set(rt, this, 'propagationStopped', true)
          return V.UNDEF
        end, 0)
      )
      V.set(
        rt,
        ev,
        'stopImmediatePropagation',
        native('stopImmediatePropagation', function(_, this)
          V.set(rt, this, 'propagationStopped', true)
          V.set(rt, this, 'immediateStopped', true)
          return V.UNDEF
        end, 0)
      )
    end
  end

  local function run_listeners(node, ev, event_type, capture, phase)
    local list = node.listeners[event_type] or {}
    V.set(rt, ev, 'currentTarget', wrap(node))
    V.set(rt, ev, 'eventPhase', phase)
    for _, rec in ipairs(list) do
      if rec.capture == capture or phase == 2 then
        if not V.truthy(V.get(rt, ev, 'immediateStopped')) then
          if V.is_function(rec.fn) then
            rt.call(rec.fn, wrap(node), { ev })
          end
        end
      end
    end
    if phase == 2 then
      local prop = V.get(rt, wrap(node), 'on' .. event_type)
      if V.is_function(prop) and not V.truthy(V.get(rt, ev, 'immediateStopped')) then
        rt.call(prop, wrap(node), { ev })
      end
      local inline = node.attrs['on' .. event_type]
      if type(inline) == 'string' and inline ~= '' and rt.eval_hook then
        pcall(rt.eval_hook, inline)
      end
    end
  end

  local function dispatch(node, ev, event_type)
    event_ensure_methods(ev)
    V.set(rt, ev, 'type', event_type)
    V.set(rt, ev, 'target', wrap(node))
    V.set(rt, ev, 'defaultPrevented', false)
    V.set(rt, ev, 'propagationStopped', false)
    V.set(rt, ev, 'immediateStopped', false)
    local path = {}
    local cur = node
    while cur do
      path[#path + 1] = cur
      cur = cur.parent
    end
    for i = #path, 2, -1 do
      run_listeners(path[i], ev, event_type, true, 1)
      if V.truthy(V.get(rt, ev, 'propagationStopped')) then
        return ev
      end
    end
    run_listeners(node, ev, event_type, false, 2)
    if V.truthy(V.get(rt, ev, 'bubbles')) and not V.truthy(V.get(rt, ev, 'propagationStopped')) then
      for i = 2, #path do
        run_listeners(path[i], ev, event_type, false, 3)
        if V.truthy(V.get(rt, ev, 'propagationStopped')) then
          break
        end
      end
    end
    return ev
  end

  local function make_event(kind)
    local ev = V.new_object(rt, rt.Object_proto, 'Event')
    V.set(rt, ev, 'type', kind or '')
    V.set(rt, ev, 'bubbles', false)
    V.set(rt, ev, 'cancelable', false)
    V.set(rt, ev, 'detail', 0)
    V.set(rt, ev, 'view', V.NULL)
    V.set(rt, ev, 'eventPhase', 0)
    V.set(rt, ev, 'defaultPrevented', false)
    event_ensure_methods(ev)
    V.set(
      rt,
      ev,
      'initEvent',
      native('initEvent', function(_, this, args)
        V.set(rt, this, 'type', V.to_string(rt, args[1] or ''))
        V.set(rt, this, 'bubbles', V.truthy(args[2]))
        V.set(rt, this, 'cancelable', V.truthy(args[3]))
        return V.UNDEF
      end, 3)
    )
    V.set(
      rt,
      ev,
      'initUIEvent',
      native('initUIEvent', function(_, this, args)
        V.set(rt, this, 'type', V.to_string(rt, args[1] or ''))
        V.set(rt, this, 'bubbles', V.truthy(args[2]))
        V.set(rt, this, 'cancelable', V.truthy(args[3]))
        V.set(rt, this, 'view', args[4] or V.NULL)
        V.set(rt, this, 'detail', args[5] or 0)
        return V.UNDEF
      end, 6)
    )
    V.set(rt, ev, 'initMouseEvent', ev.props.initUIEvent)
    return ev
  end

  local function set_attr(node, name, value)
    local key = name:lower()
    node.attrs[key] = V.to_string(rt, value)
    if key == 'style' then
      node._style_map = nil
      style_objects[node] = nil
    end
    mark_dirty()
  end

  local function remove_node(node)
    local parent = node.parent
    if not parent then
      return
    end
    for i, c in ipairs(parent.children) do
      if c == node then
        table.remove(parent.children, i)
        break
      end
    end
    node.parent = nil
    mark_dirty()
  end

  local function append(node, child)
    local check = node
    while check do
      if check == child then
        fail_dom('HIERARCHY_REQUEST_ERR', 3, 'cannot insert an ancestor into itself')
      end
      check = check.parent
    end
    if child.parent then
      remove_node(child)
    end
    append_child(node, child)
    mark_dirty()
    return child
  end

  methods.appendChild = native('appendChild', function(_, this, args)
    local data = this.host.data
    return wrap(append(data.node, args[1].host.data.node))
  end, 1)
  methods.removeChild = native('removeChild', function(_, this, args)
    local data = this.host.data
    local child = args[1].host and args[1].host.data.node
    if child and child.parent == data.node then
      remove_node(child)
      return args[1]
    end
    V.throw(rt, V.type_error(rt, 'node is not a child'))
  end, 1)
  methods.insertBefore = native('insertBefore', function(_, this, args)
    local node = this.host.data.node
    local child = args[1].host.data.node
    local ref = args[2] ~= nil and args[2] ~= V.NULL and args[2].host and args[2].host.data.node or nil
    if child.parent then
      remove_node(child)
    end
    if ref then
      for i, c in ipairs(node.children) do
        if c == ref then
          table.insert(node.children, i, child)
          child.parent = node
          if not child.owner_doc then
            child.owner_doc = node.owner_doc or (node.type == 'document' and node or doc)
          end
          mark_dirty()
          return args[1]
        end
      end
    end
    return wrap(append(node, child))
  end, 2)
  methods.replaceChild = native('replaceChild', function(_, this, args)
    methods.insertBefore.native(rt, this, { args[1], args[2] })
    methods.removeChild.native(rt, this, { args[2] })
    return args[2]
  end, 2)
  methods.remove = native('remove', function(_, this)
    remove_node(this.host.data.node)
    return V.UNDEF
  end, 0)
  methods.cloneNode = native('cloneNode', function(_, this, args)
    local deep = V.truthy(args[1])
    local function clone(n)
      local c
      if n.type == 'text' then
        c = new_node('text')
        c.data = n.data
      else
        c = new_element(n.tag, n.attrs)
        if deep then
          for _, ch in ipairs(n.children) do
            append_child(c, clone(ch))
          end
        end
      end
      return c
    end
    return wrap(clone(this.host.data.node))
  end, 1)
  methods.contains = native('contains', function(_, this, args)
    local node = this.host.data.node
    local other = args[1] and args[1].host and args[1].host.data.node
    while other do
      if other == node then
        return true
      end
      other = other.parent
    end
    return false
  end, 1)
  methods.getAttribute = native('getAttribute', function(_, this, args)
    local v = this.host.data.node.attrs[V.to_string(rt, args[1]):lower()]
    return v == nil and V.NULL or v
  end, 1)
  methods.setAttribute = native('setAttribute', function(_, this, args)
    set_attr(this.host.data.node, V.to_string(rt, args[1]), args[2] or '')
    return V.UNDEF
  end, 2)
  methods.removeAttribute = native('removeAttribute', function(_, this, args)
    this.host.data.node.attrs[V.to_string(rt, args[1]):lower()] = nil
    mark_dirty()
    return V.UNDEF
  end, 1)
  methods.hasAttribute = native('hasAttribute', function(_, this, args)
    return this.host.data.node.attrs[V.to_string(rt, args[1]):lower()] ~= nil
  end, 1)
  methods.getElementsByTagName = native('getElementsByTagName', function(_, this, args)
    local tag = V.to_string(rt, args[1]):lower()
    return collection(collect(this.host.data.node, function(n)
      return tag == '*' or n.tag == tag
    end, {}))
  end, 1)
  methods.getElementsByClassName = native('getElementsByClassName', function(_, this, args)
    local want = V.to_string(rt, args[1])
    return collection(collect(this.host.data.node, function(n)
      for c in tostring(n.attrs.class or ''):gmatch('%S+') do
        if c == want then
          return true
        end
      end
      return false
    end, {}))
  end, 1)
  methods.querySelector = native('querySelector', function(_, this, args)
    local list = query_all(this.host.data.node, V.to_string(rt, args[1]))
    return list[1] and wrap(list[1]) or V.NULL
  end, 1)
  methods.querySelectorAll = native('querySelectorAll', function(_, this, args)
    return collection(query_all(this.host.data.node, V.to_string(rt, args[1])))
  end, 1)
  methods.matches = native('matches', function(_, this, args)
    return matches_selector(this.host.data.node, V.to_string(rt, args[1]))
  end, 1)
  methods.addEventListener = native('addEventListener', function(_, this, args)
    local node = this.host.data.node
    local type = V.to_string(rt, args[1])
    node.listeners[type] = node.listeners[type] or {}
    table.insert(node.listeners[type], { fn = args[2], capture = V.truthy(args[3]) })
    return V.UNDEF
  end, 3)
  methods.removeEventListener = native('removeEventListener', function(_, this, args)
    local node = this.host.data.node
    local type = V.to_string(rt, args[1])
    local list = node.listeners[type]
    if list then
      local cap = V.truthy(args[3])
      for i, rec in ipairs(list) do
        if rec.fn == args[2] and rec.capture == cap then
          table.remove(list, i)
          break
        end
      end
    end
    return V.UNDEF
  end, 3)
  methods.dispatchEvent = native('dispatchEvent', function(_, this, args)
    local node = this.host.data.node
    local ev = args[1]
    if not V.is_object(ev) then
      ev = make_event('')
    end
    local type = V.to_string(rt, V.get(rt, ev, 'type'))
    dispatch(node, ev, type)
    return not V.truthy(V.get(rt, ev, 'defaultPrevented'))
  end, 1)
  methods.createEvent = native('createEvent', function(_, _, args)
    return make_event(V.to_string(rt, args[1] or ''))
  end, 1)
  methods.click = native('click', function(_, this)
    local node = this.host.data.node
    local ev = make_event('click')
    V.set(rt, ev, 'bubbles', true)
    V.set(rt, ev, 'cancelable', true)
    dispatch(node, ev, 'click')
    local typ = (node.attrs.type or (node.tag == 'button' and 'submit' or 'text')):lower()
    if not V.truthy(V.get(rt, ev, 'defaultPrevented')) then
      if (node.tag == 'input' or node.tag == 'button') and typ == 'submit' then
        local form = form_owner(node)
        if form then
          local sev = make_event('submit')
          V.set(rt, sev, 'bubbles', true)
          V.set(rt, sev, 'cancelable', true)
          dispatch(form, sev, 'submit')
        end
      elseif node.tag == 'input' and (typ == 'checkbox' or typ == 'radio') then
        local cur = V.truthy(DOM.host_get(this.host.data, 'checked', methods))
        DOM.host_set(this.host.data, 'checked', not cur, wrap)
      end
    end
    return V.UNDEF
  end, 0)
  methods.hasChildNodes = native('hasChildNodes', function(_, this)
    return #(this.host.data.node.children or {}) > 0
  end, 0)
  local function remove_child_node(node, child)
    if child and child.parent == node then
      remove_node(child)
      return true
    end
    return false
  end
  methods.createCaption = native('createCaption', function(_, this)
    local node = this.host.data.node
    local cap = direct_child(node, 'caption')
    if cap then
      return wrap(cap)
    end
    cap = new_element('caption')
    cap.owner_doc = owner_of_node(node)
    cap.parent = node
    table.insert(node.children, 1, cap)
    mark_dirty()
    return wrap(cap)
  end, 0)
  methods.createTHead = native('createTHead', function(_, this)
    local node = this.host.data.node
    local head = direct_child(node, 'thead')
    if head then
      return wrap(head)
    end
    head = new_element('thead')
    head.owner_doc = owner_of_node(node)
    head.parent = node
    local at = 1
    if node.children[1] and node.children[1].tag == 'caption' then
      at = 2
    end
    table.insert(node.children, at, head)
    mark_dirty()
    return wrap(head)
  end, 0)
  methods.createTFoot = native('createTFoot', function(_, this)
    local node = this.host.data.node
    local foot = direct_child(node, 'tfoot')
    if foot then
      return wrap(foot)
    end
    foot = new_element('tfoot')
    foot.owner_doc = owner_of_node(node)
    append_child(node, foot)
    mark_dirty()
    return wrap(foot)
  end, 0)
  for _, name in ipairs({ 'deleteCaption', 'deleteTHead', 'deleteTFoot' }) do
    local tag = name == 'deleteCaption' and 'caption' or (name == 'deleteTHead' and 'thead' or 'tfoot')
    methods[name] = native(name, function(_, this)
      local node = this.host.data.node
      remove_child_node(node, direct_child(node, tag))
      return V.UNDEF
    end, 0)
  end
  methods.insertRow = native('insertRow', function(_, this, args)
    local node = this.host.data.node
    local index = args[1] == nil and -1 or math.floor(V.to_number(rt, args[1]))
    local row
    if node.tag == 'table' then
      local sec, local_index = table_section_for_row(node, index)
      row = insert_row_in_section(sec, local_index)
    else
      row = insert_row_in_section(node, index)
    end
    return wrap(row)
  end, 1)
  methods.deleteRow = native('deleteRow', function(_, this, args)
    local node = this.host.data.node
    local index = math.floor(V.to_number(rt, args[1]))
    local rows = node.tag == 'table' and table_rows(node) or section_rows(node)
    local row = rows[index + 1]
    if row then
      remove_node(row)
    end
    return V.UNDEF
  end, 1)
  for _, noop in ipairs({ 'focus', 'blur', 'scrollIntoView' }) do
    methods[noop] = native(noop, function()
      return V.UNDEF
    end, 0)
  end
  methods.getElementById = native('getElementById', function(_, this, args)
    local id = V.to_string(rt, args[1])
    local hit = find_id(this.host.data.node, id)
    return hit and wrap(hit) or V.NULL
  end, 1)
  local function owner_from(this)
    local data = this.host.data
    return data.doc or owner_of(data.node)
  end

  methods.createElement = native('createElement', function(_, this, args)
    local name = V.to_string(rt, args[1])
    check_node_name(name)
    local owner = owner_from(this)
    local node = new_element(name:lower())
    node.owner_doc = owner
    return wrap(node)
  end, 1)
  methods.createElementNS = native('createElementNS', function(_, this, args)
    local ns = args[1]
    local qname = V.to_string(rt, args[2])
    local ns_ok, prefix, localname = check_ns_name(ns, qname)
    local owner = owner_from(this)
    local node = new_element(localname:lower())
    node.qname = qname
    node.prefix = prefix
    node.localname = localname
    node.ns = ns_ok
    node.owner_doc = owner
    return wrap(node)
  end, 2)
  methods.createTextNode = native('createTextNode', function(_, this, args)
    local node = new_node('text')
    node.data = V.to_string(rt, args[1] ~= nil and args[1] or '')
    node.owner_doc = owner_from(this)
    return wrap(node)
  end, 1)
  methods.createComment = native('createComment', function(_, this, args)
    local node = new_node('comment')
    node.data = V.to_string(rt, args[1] or '')
    node.owner_doc = owner_from(this)
    return wrap(node)
  end, 1)
  methods.createDocumentFragment = native('createDocumentFragment', function(_, this)
    local node = new_node('fragment')
    node.owner_doc = owner_from(this)
    return wrap(node)
  end, 0)
  methods.createAttribute = native('createAttribute', function(_, this, args)
    local node = new_node('attr')
    node.name = V.to_string(rt, args[1])
    node.value = ''
    node.owner_doc = owner_from(this)
    return wrap(node)
  end, 1)
  methods.createDocumentType = native('createDocumentType', function(_, _, args)
    local qname = V.to_string(rt, args[1] or '')
    check_node_name(qname)
    if qname:find(':', 1, true) then
      local prefix, localname = qname:match('^([^:]*):([^:]*)$')
      if not prefix or prefix == '' or localname == '' then
        fail_dom('NAMESPACE_ERR', 14, 'malformed qualified name')
      end
    end
    local node = new_node('doctype')
    node.name = qname:lower()
    node.publicId = V.to_string(rt, args[2] or '')
    node.systemId = V.to_string(rt, args[3] or '')
    return wrap(node)
  end, 3)
  methods.createDocument = native('createDocument', function(_, _, args)
    local ns, qname, doctype = args[1], args[2], args[3]
    local newdoc = new_node('document')
    newdoc.base = doc.base
    newdoc.owner_doc = newdoc
    if doctype ~= nil and doctype ~= V.NULL and V.is_object(doctype) and doctype.host then
      local dt = doctype.host.data.node
      dt.owner_doc = newdoc
      append_child(newdoc, dt)
    end
    if qname ~= nil and qname ~= V.NULL and V.to_string(rt, qname) ~= '' then
      local ns_ok, prefix, localname = check_ns_name(ns, V.to_string(rt, qname))
      local rootel = new_element(localname:lower())
      rootel.qname = V.to_string(rt, qname)
      rootel.prefix = prefix
      rootel.localname = localname
      rootel.ns = ns_ok
      rootel.owner_doc = newdoc
      append_child(newdoc, rootel)
    end
    return wrap(newdoc)
  end, 3)
  local impl_cache = setmetatable({}, { __mode = 'k' })
  local function implementation_for(docnode)
    local hit = impl_cache[docnode]
    if hit then
      return hit
    end
    local obj = V.new_object(rt, rt.Object_proto, 'DOMImplementation')
    V.set(
      rt,
      obj,
      'createDocumentType',
      native('createDocumentType', function(_, _, args)
        local qname = V.to_string(rt, args[1] or '')
        check_node_name(qname)
        if qname:find(':', 1, true) then
          local prefix, localname = qname:match('^([^:]*):([^:]*)$')
          if not prefix or prefix == '' or localname == '' then
            fail_dom('NAMESPACE_ERR', 14, 'malformed qualified name')
          end
        end
        local node = new_node('doctype')
        node.name = qname:lower()
        node.publicId = V.to_string(rt, args[2] or '')
        node.systemId = V.to_string(rt, args[3] or '')
        return wrap(node)
      end, 3)
    )
    V.set(
      rt,
      obj,
      'createDocument',
      native('createDocument', function(_, _, args)
        return methods.createDocument.native(rt, nil, args)
      end, 3)
    )
    impl_cache[docnode] = obj
    return obj
  end
  methods.write = native('write', function(_, this, args)
    local owner = owner_from(this)
    local body = find_first(owner, 'body')
    if body then
      local text = V.to_string(rt, args[1] or '')
      if text:find('<', 1, true) then
        parse_fragment(text, body)
      else
        local node = new_node('text')
        node.data = text
        append_child(body, node)
      end
      mark_dirty()
    end
    return V.UNDEF
  end, 1)
  methods.writeln = methods.write
  methods.getComputedStyle = native('getComputedStyle', function(_, _, args)
    local data = args[1] and args[1].host and args[1].host.data
    if data and data.node then
      return computed_style_for(data.node)
    end
    return make_style({}, nil)
  end, 2)

  function make_style(map, node)
    local key = node or map
    if node and style_objects[node] then
      return style_objects[node]
    end
    local function get(_, name)
      if name == 'cssText' then
        return style_text(map)
      elseif name == 'getPropertyValue' then
        return native('getPropertyValue', function(_, _, args)
          local prop = V.to_string(rt, args[1]):lower()
          return map[prop] or ''
        end, 1)
      elseif name == 'setProperty' then
        return native('setProperty', function(_, _, args)
          map[V.to_string(rt, args[1]):lower()] = V.to_string(rt, args[2] or '')
          if node then
            node.attrs.style = style_text(map)
            mark_dirty()
          end
          return V.UNDEF
        end, 2)
      elseif name == 'removeProperty' then
        return native('removeProperty', function(_, _, args)
          map[V.to_string(rt, args[1]):lower()] = nil
          if node then
            node.attrs.style = style_text(map)
            mark_dirty()
          end
          return V.UNDEF
        end, 1)
      end
      local css = name == 'cssFloat' and 'float' or camel_to_css(name)
      local defaults = { 'white-space', 'display', 'visibility', 'text-align', 'font-size' }
      for _, prop in ipairs(defaults) do
        if css == prop and map[css] == nil then
          return ''
        end
      end
      return map[css] or ''
    end
    local function set(_, name, val)
      if name == 'cssText' then
        local fresh = parse_style(V.to_string(rt, val))
        for k in pairs(map) do
          map[k] = nil
        end
        for k, v in pairs(fresh) do
          map[k] = v
        end
      elseif name == 'cssFloat' then
        map['float'] = V.to_string(rt, val)
      else
        map[camel_to_css(name)] = V.to_string(rt, val)
      end
      if node then
        node.attrs.style = style_text(map)
        mark_dirty()
      end
      return true
    end
    local obj = V.new_host(rt, 'CSSStyleDeclaration', { map = map }, get, set)
    if node then
      style_objects[node] = obj
    end
    return obj
  end

  local function style_for(node)
    if not node._style_map then
      node._style_map = parse_style(node.attrs.style or '')
    end
    return make_style(node._style_map, node)
  end

  local VALID_WS = {
    normal = true,
    pre = true,
    nowrap = true,
    ['pre-wrap'] = true,
    ['pre-line'] = true,
    ['break-spaces'] = true,
  }
  local VALID_FLOAT = { left = true, right = true, none = true }

  local function root_doc(node)
    local cur = node
    while cur do
      if cur.type == 'document' then
        return cur
      end
      cur = cur.owner_doc or cur.parent
    end
    return doc
  end

  local function parse_css_blocks(rules, text)
    text = text:gsub('/%*.-%*/', '')
    local i, n = 1, #text
    while i <= n do
      while i <= n and text:sub(i, i):match('%s') do
        i = i + 1
      end
      if i > n then
        break
      end
      local brace = text:find('{', i, true)
      if not brace then
        break
      end
      local sel = text:sub(i, brace - 1):match('^%s*(.-)%s*$')
      local depth, j = 1, brace + 1
      while j <= n and depth > 0 do
        local c = text:sub(j, j)
        if c == '{' then
          depth = depth + 1
        elseif c == '}' then
          depth = depth - 1
        end
        j = j + 1
      end
      local body = text:sub(brace + 1, j - 2)
      i = j
      if sel ~= '' and sel:sub(1, 1) ~= '@' then
        local props = {}
        for part in body:gmatch('[^;]+') do
          local k, v = part:match('^%s*([%w%-]+)%s*:%s*(.-)%s*$')
          if k then
            k = k:lower()
            v = v:lower():gsub('%s*!important$', '')
            if k == 'white-space' and VALID_WS[v] then
              props['white-space'] = v
            elseif k == 'float' and VALID_FLOAT[v] then
              props['float'] = v
            elseif k == 'z-index' then
              props['z-index'] = v
            end
          end
        end
        for one in sel:gmatch('[^,]+') do
          local sel2 = one:match('^%s*(.-)%s*$')
          if sel2 ~= '' then
            rules[#rules + 1] = { sel = sel2, props = props }
          end
        end
      end
    end
  end

  local function match_compound(node, sel)
    if node.type ~= 'element' then
      return false
    end
    local last_child = sel:find(':last-child', 1, true) ~= nil
    local first_child = sel:find(':first-child', 1, true) ~= nil
    sel = sel:gsub(':last%-child', ''):gsub(':first%-child', '')
    if sel == '' or sel:find('[%s>+~%[%]:]') then
      return false
    end
    if last_child or first_child then
      local p = node.parent
      if not p then
        return false
      end
      local sibs = element_children(p)
      if last_child and sibs[#sibs] ~= node then
        return false
      end
      if first_child and sibs[1] ~= node then
        return false
      end
    end
    local tag = sel:match('^([%a][%w%-]*)')
    if tag then
      if node.tag ~= tag:lower() then
        return false
      end
      sel = sel:sub(#tag + 1)
    end
    while #sel > 0 do
      local c = sel:sub(1, 1)
      if c == '#' then
        local id = sel:match('^#([%w%-_]+)')
        if not id or node.attrs.id ~= id then
          return false
        end
        sel = sel:sub(#id + 2)
      elseif c == '.' then
        local cls = sel:match('^%.([%w%-_]+)')
        if not cls then
          return false
        end
        local found = false
        for c2 in tostring(node.attrs.class or ''):gmatch('%S+') do
          if c2 == cls then
            found = true
            break
          end
        end
        if not found then
          return false
        end
        sel = sel:sub(#cls + 2)
      else
        return false
      end
    end
    return true
  end

  local function dom_css_rules(node)
    local root = root_doc(node)
    if root._dom_css then
      return root._dom_css
    end
    local rules = {}
    local styles = collect(root, function(x)
      return x.tag == 'style'
    end, {})
    for _, st in ipairs(styles) do
      parse_css_blocks(rules, text_of(st))
    end
    root._dom_css = rules
    return rules
  end

  local function computed_props(node)
    local props = { ['white-space'] = 'normal', ['float'] = 'none', ['z-index'] = 'auto' }
    for _, rule in ipairs(dom_css_rules(node)) do
      if match_compound(node, rule.sel) then
        for k, v in pairs(rule.props) do
          props[k] = v
        end
      end
    end
    local inline = parse_style(node.attrs.style or '')
    for k, v in pairs(inline) do
      v = tostring(v):lower()
      if (k == 'white-space' and VALID_WS[v]) or (k == 'float' and VALID_FLOAT[v]) or k == 'z-index' then
        props[k] = v
      end
    end
    return props
  end

  computed_style_for = function(node)
    local props = computed_props(node)
    local obj = V.new_host(rt, 'CSSStyleDeclaration', { props = props }, nil, nil)
    obj.host.get = function(data, name)
      if name == 'cssText' then
        return style_text(data.props)
      elseif name == 'getPropertyValue' then
        return native('getPropertyValue', function(_, _, args)
          local prop = V.to_string(rt, args[1]):lower()
          return data.props[prop] or ''
        end, 1)
      end
      local css = name == 'cssFloat' and 'float' or camel_to_css(name)
      return data.props[css] or ''
    end
    return obj
  end

  local NODE_CONST = {
    ELEMENT_NODE = 1,
    ATTRIBUTE_NODE = 2,
    TEXT_NODE = 3,
    CDATA_SECTION_NODE = 4,
    ENTITY_REFERENCE_NODE = 5,
    ENTITY_NODE = 6,
    PROCESSING_INSTRUCTION_NODE = 7,
    COMMENT_NODE = 8,
    DOCUMENT_NODE = 9,
    DOCUMENT_TYPE_NODE = 10,
    DOCUMENT_FRAGMENT_NODE = 11,
    NOTATION_NODE = 12,
  }

  function DOM.host_get(data, key, _)
    local node, rtd = data.node, data.rt
    if NODE_CONST[key] then
      return NODE_CONST[key]
    end
    if methods[key] then
      return methods[key]
    end
    if node.jsprops and rawget(node.jsprops, key) ~= nil then
      return node.jsprops[key]
    end
    if node.type == 'doctype' then
      if key == 'nodeType' then
        return 10
      elseif key == 'nodeName' or key == 'name' then
        return tostring(node.name or 'html'):upper()
      elseif key == 'publicId' then
        return node.publicId or ''
      elseif key == 'systemId' then
        return node.systemId or ''
      elseif key == 'ownerDocument' then
        return wrap(owner_of(node))
      elseif key == 'nodeValue' then
        return V.NULL
      elseif key == 'textContent' then
        return ''
      end
      return V.NOTFOUND
    end
    if node.type == 'text' then
      if key == 'nodeType' then
        return 3
      elseif key == 'nodeName' then
        return '#text'
      elseif key == 'nodeValue' or key == 'data' then
        return node.data or ''
      elseif key == 'parentNode' then
        return wrap(node.parent)
      elseif key == 'parentElement' then
        return node.parent and node.parent.type == 'element' and wrap(node.parent) or V.NULL
      elseif key == 'ownerDocument' then
        return wrap(owner_of(node))
      elseif key == 'textContent' then
        return node.data or ''
      elseif key == 'previousSibling' or key == 'nextSibling' then
        local p = node.parent
        if not p then
          return V.NULL
        end
        local idx
        for i, c in ipairs(p.children) do
          if c == node then
            idx = i
            break
          end
        end
        local at = key == 'previousSibling' and (idx and idx - 1) or (idx and idx + 1)
        local sib = at and p.children[at]
        return sib and wrap(sib) or V.NULL
      end
      return V.NOTFOUND
    end
    if key == 'nodeType' then
      if node.type == 'document' then
        return 9
      elseif node.type == 'comment' then
        return 8
      elseif node.type == 'fragment' then
        return 11
      elseif node.type == 'attr' then
        return 2
      end
      return 1
    elseif key == 'ownerDocument' then
      if node.type == 'document' then
        return V.NULL
      end
      return wrap(owner_of(node))
    elseif key == 'parentNode' then
      return wrap(node.parent)
    elseif key == 'parentElement' then
      return node.parent and node.parent.type == 'element' and wrap(node.parent) or V.NULL
    elseif key == 'childNodes' then
      return collection(node.children)
    elseif key == 'children' then
      return collection(element_children(node))
    elseif key == 'firstChild' then
      return node.children[1] and wrap(node.children[1]) or V.NULL
    elseif key == 'lastChild' then
      return node.children[#node.children] and wrap(node.children[#node.children]) or V.NULL
    elseif key == 'previousSibling' or key == 'nextSibling' then
      local p = node.parent
      if not p then
        return V.NULL
      end
      local idx
      for i, c in ipairs(p.children) do
        if c == node then
          idx = i
          break
        end
      end
      local at = key == 'previousSibling' and (idx and idx - 1) or (idx and idx + 1)
      local sib = at and p.children[at]
      return sib and wrap(sib) or V.NULL
    elseif key == 'textContent' then
      return text_of(node)
    elseif key == 'nodeValue' then
      return V.NULL
    elseif key == 'nodeName' or key == 'tagName' then
      if node.type == 'document' then
        return '#document'
      elseif node.type == 'fragment' then
        return '#document-fragment'
      end
      if node.qname then
        return node.qname
      end
      return node.tag:upper()
    elseif key == 'prefix' then
      if node.type ~= 'element' then
        return V.NULL
      end
      return node.prefix or V.NULL
    elseif key == 'localName' then
      if node.type ~= 'element' then
        return V.NULL
      end
      return node.localname or node.tag
    elseif key == 'namespaceURI' then
      if node.type ~= 'element' then
        return V.NULL
      end
      return node.ns or V.NULL
    elseif key == 'implementation' and node.type == 'document' then
      return implementation_for(node)
    elseif key == 'style' then
      return style_for(node)
    elseif key == 'className' then
      return node.attrs.class or ''
    elseif key == 'id' then
      return node.attrs.id or ''
    elseif key == 'htmlFor' then
      return node.attrs['for'] or ''
    elseif key == 'httpEquiv' then
      return node.attrs['http-equiv'] or ''
    elseif key == 'checked' then
      return node.attrs.checked ~= nil
    elseif key == 'disabled' then
      return node.attrs.disabled ~= nil
    elseif key == 'value' then
      if node.value_state ~= nil then
        return node.value_state
      end
      if node.attrs.value ~= nil then
        return node.attrs.value
      end
      if node.tag == 'option' then
        return text_of(node)
      end
      return ''
    elseif key == 'type' then
      local t = node.attrs.type
      if t == nil or t == '' then
        if node.tag == 'input' then
          return 'text'
        elseif node.tag == 'button' then
          return 'submit'
        end
        return ''
      end
      return tostring(t):lower()
    elseif key == 'defaultSelected' or key == 'selected' then
      if node.tag == 'option' then
        return node.attrs.selected ~= nil
      end
      return false
    elseif key == 'title' and node.type == 'document' then
      local t = find_first(node, 'title')
      return t and text_of(t) or ''
    elseif key == 'documentElement' then
      local html = ensure_structure(node)
      return wrap(html)
    elseif key == 'head' then
      local _, head = ensure_structure(node)
      return wrap(head)
    elseif key == 'body' then
      local _, _, body = ensure_structure(node)
      return wrap(body)
    elseif key == 'defaultView' then
      return rtd.global
    elseif key == 'readyState' then
      return 'complete'
    elseif key == 'forms' then
      return collection(collect(node, function(n)
        return n.tag == 'form'
      end, {}))
    elseif key == 'images' then
      return collection(collect(node, function(n)
        return n.tag == 'img'
      end, {}))
    elseif key == 'links' then
      return collection(collect(node, function(n)
        return n.tag == 'a' and n.attrs.href
      end, {}))
    elseif key == 'elements' and node.tag == 'form' then
      return form_controls_collection(node)
    elseif key == 'length' and node.tag == 'form' then
      return #form_controls(node)
    elseif key == 'form' then
      local f = form_owner(node)
      return f and wrap(f) or V.NULL
    elseif key == 'options' and node.tag == 'select' then
      return make_live_collection(function()
        return option_list(node)
      end, false)
    elseif key == 'selectedIndex' and node.tag == 'select' then
      local opts = option_list(node)
      for i, o in ipairs(opts) do
        if o.attrs.selected ~= nil then
          return i - 1
        end
      end
      return #opts > 0 and 0 or -1
    elseif key == 'add' and node.tag == 'select' then
      return native('add', function(_, _, args)
        local opt = args[1] and args[1].host and args[1].host.data.node
        if not opt then
          return V.UNDEF
        end
        local ref = args[2] ~= nil and args[2] ~= V.NULL and args[2].host and args[2].host.data.node or nil
        if ref and ref.parent == node then
          return methods.insertBefore.native(rt, wrap(node), { args[1], args[2] })
        end
        return wrap(append(node, opt))
      end, 2)
    elseif node.tag == 'table' and (key == 'caption' or key == 'tHead' or key == 'tFoot') then
      local tagname = key == 'caption' and 'caption' or (key == 'tHead' and 'thead' or 'tfoot')
      local hit = direct_child(node, tagname)
      return hit and wrap(hit) or V.NULL
    elseif node.tag == 'table' and key == 'tBodies' then
      return make_live_collection(function()
        return direct_children(node, 'tbody')
      end, false)
    elseif node.tag == 'table' and key == 'rows' then
      return make_live_collection(function()
        return table_rows(node)
      end, false)
    elseif (node.tag == 'thead' or node.tag == 'tbody' or node.tag == 'tfoot') and key == 'rows' then
      return make_live_collection(function()
        return section_rows(node)
      end, false)
    elseif node.tag == 'tr' and key == 'cells' then
      return make_live_collection(function()
        return row_cells(node)
      end, false)
    elseif node.tag == 'tr' and key == 'rowIndex' then
      local table_node = nearest_table(node)
      if not table_node then
        return -1
      end
      for i, r in ipairs(table_rows(table_node)) do
        if r == node then
          return i - 1
        end
      end
      return -1
    elseif node.tag == 'tr' and key == 'sectionRowIndex' then
      local p = node.parent
      if not p then
        return -1
      end
      for i, r in ipairs(section_rows(p)) do
        if r == node then
          return i - 1
        end
      end
      return -1
    elseif (node.tag == 'td' or node.tag == 'th') and key == 'cellIndex' then
      local p = node.parent
      if not p then
        return -1
      end
      for i, c in ipairs(row_cells(p)) do
        if c == node then
          return i - 1
        end
      end
      return -1
    elseif key == 'href' or key == 'src' or key == 'action' or key == 'data' then
      local v = node.attrs[key]
      if v and (key ~= 'data' or node.tag == 'object') then
        return URL.resolve(rtd.doc and rtd.doc.base or doc.base or '', v)
      end
      return v or ''
    elseif key == 'contentDocument' then
      if (node.tag == 'iframe' or node.tag == 'object') and node._iframe_doc then
        return wrap(node._iframe_doc)
      end
      return V.NULL
    end
    local attr = node.attrs[key]
    if attr ~= nil then
      return attr
    end
    return V.NOTFOUND
  end

  function DOM.host_set(data, key, val, wrapfn)
    local node = data.node
    local function str(v)
      return V.to_string(data.rt, v)
    end
    if node.type == 'text' then
      if key == 'data' or key == 'nodeValue' or key == 'textContent' then
        node.data = str(val)
        mark_dirty()
        return true
      end
      return false
    end
    if key == 'textContent' then
      node.children = {}
      if val ~= V.NULL and val ~= V.UNDEF then
        local txt = new_node('text')
        txt.data = str(val)
        append_child(node, txt)
      end
      mark_dirty()
      return true
    elseif key == 'innerHTML' then
      node.children = {}
      parse_fragment(str(val), node)
      mark_dirty()
      return true
    elseif key == 'className' then
      node.attrs.class = str(val)
      mark_dirty()
      return true
    elseif key == 'id' then
      node.attrs.id = str(val)
      mark_dirty()
      return true
    elseif key == 'htmlFor' then
      node.attrs['for'] = str(val)
      mark_dirty()
      return true
    elseif key == 'httpEquiv' then
      node.attrs['http-equiv'] = str(val)
      mark_dirty()
      return true
    elseif key == 'value' then
      node.value_state = str(val)
      mark_dirty()
      return true
    elseif key == 'checked' then
      local on = V.truthy(val)
      if on and node.tag == 'input' and tostring(node.attrs.type or ''):lower() == 'radio' then
        local form = form_owner(node)
        local root = form or root_doc(node)
        local name = node.attrs.name
        if name then
          for _, other in
            ipairs(collect(root, function(n)
              return n.tag == 'input' and (n.attrs.type or ''):lower() == 'radio' and n.attrs.name == name
            end, {}))
          do
            if other ~= node then
              other.attrs.checked = nil
            end
          end
        end
      end
      if on then
        node.attrs.checked = ''
      else
        node.attrs.checked = nil
      end
      mark_dirty()
      return true
    elseif key == 'defaultSelected' or key == 'selected' then
      if node.tag == 'option' then
        if V.truthy(val) then
          local sel = form_owner(node)
          if not sel then
            local p = node.parent
            sel = p
          end
          if key == 'selected' and sel and sel.tag == 'select' then
            for _, o in ipairs(option_list(sel)) do
              if o ~= node then
                o.attrs.selected = nil
              end
            end
          end
          node.attrs.selected = ''
        else
          node.attrs.selected = nil
        end
        mark_dirty()
      end
      return true
    elseif key == 'selectedIndex' and node.tag == 'select' then
      local idx = math.floor(V.to_number(rt, val))
      for i, o in ipairs(option_list(node)) do
        if i - 1 == idx then
          o.attrs.selected = ''
        else
          o.attrs.selected = nil
        end
      end
      mark_dirty()
      return true
    elseif key == 'title' and node.type == 'document' then
      local t = find_first(node, 'title')
      if not t then
        local _, head = ensure_structure(node)
        t = new_element('title')
        append_child(head, t)
      end
      t.children = {}
      local txt = new_node('text')
      txt.data = str(val)
      append_child(t, txt)
      mark_dirty()
      return true
    elseif key == 'disabled' or key == 'multiple' or key == 'readOnly' then
      if V.truthy(val) then
        node.attrs[key:lower()] = ''
      else
        node.attrs[key:lower()] = nil
      end
      mark_dirty()
      return true
    elseif
      key == 'href'
      or key == 'src'
      or key == 'action'
      or key == 'name'
      or key == 'type'
      or key == 'placeholder'
      or key == 'alt'
      or key == 'width'
      or key == 'height'
      or key == 'title'
      or key == 'rel'
      or key == 'target'
      or key == 'data'
    then
      node.attrs[key] = str(val)
      mark_dirty()
      if (node.tag == 'iframe' and key == 'src') or (node.tag == 'object' and key == 'data') then
        local ev = make_event('load')
        dispatch(node, ev, 'load')
      end
      return true
    elseif key == 'style' then
      node.attrs.style = str(val)
      node._style_map = nil
      style_objects[node] = nil
      mark_dirty()
      return true
    elseif (key == 'caption' or key == 'tHead' or key == 'tFoot') and node.tag == 'table' then
      return true
    elseif key == 'cookie' or key == 'location' then
      return false
    end
    local _ = wrapfn
    return false
  end

  local docjs = wrap(doc)
  V.set(rt, rt.global, 'document', docjs)
  V.set(rt, rt.global, 'getComputedStyle', methods.getComputedStyle)
  rt.document = doc
  rt.document_js = docjs
  doc.js_root = docjs
  doc.wrap = wrap
  doc.mark_dirty = mark_dirty
  WebJS.install(rt, doc, doc.ctx or (install_opts and install_opts.ctx), install_opts)
  return docjs
end

DOM.text_of = text_of
DOM.find_first = find_first
DOM.find_id = find_id
DOM.ensure_structure = ensure_structure
DOM.new_element = new_element
DOM.new_node = new_node
DOM.append_child = append_child
DOM.parse_style = parse_style
DOM.style_text = style_text

return DOM
