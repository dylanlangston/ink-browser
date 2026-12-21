-- Bounded DOM builder, serializer and JavaScript DOM bridge.
local Tokenizer = dofile('src/html/tokenizer.lua')
local URL = dofile('src/url.lua')
local Entities = dofile('src/html/entities.lua')
local V = dofile('src/js/values.lua')
local WebJS = dofile('src/web_js.lua')
local Selectors = dofile('src/js/dom_selectors.lua')
local AttrsLib = dofile('src/js/dom_attrs.lua')
local EventsLib = dofile('src/js/dom_events.lua')
local FormsLib = dofile('src/js/dom_forms.lua')
local TablesLib = dofile('src/js/dom_tables.lua')
local TraversalLib = dofile('src/js/dom_traversal.lua')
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
        and not stack[#stack].capped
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
      if capped() or (parent and parent.capped) then
        if not VOID[tag] and not selfclose then
          stack[#stack + 1] = { tag = tag, capped = true }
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
      if not VOID[tag] and not selfclose then
        if tag == 'svg' then
          stack[#stack + 1] = { tag = 'svg', capped = true }
        else
          stack[#stack + 1] = el
        end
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

function DOM.serialize(doc, sink)
  local out, size = {}, 0
  local chunks, chunk_size, failed = {}, 0, false
  local seen = {}
  local function flush()
    if chunk_size == 0 then
      return
    end
    local chunk = table.concat(chunks)
    chunks, chunk_size = {}, 0
    if sink(chunk) == false then
      failed = true
    end
  end
  local function add(s)
    if failed or size >= MAX_SERIALIZE then
      return
    end
    s = s:sub(1, MAX_SERIALIZE - size)
    if s == '' then
      return
    end
    size = size + #s
    if sink then
      chunks[#chunks + 1] = s
      chunk_size = chunk_size + #s
      if chunk_size >= 16384 then
        flush()
      end
    else
      out[#out + 1] = s
    end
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
  if sink then
    flush()
    if failed then
      return nil, 'write_failed'
    end
    return size
  end
  return table.concat(out)
end

function DOM.script_nodes(doc)
  return collect(doc, function(n)
    return n.tag == 'script'
  end, {})
end

function DOM.release_script_text(doc)
  for _, node in ipairs(DOM.script_nodes(doc)) do
    node.children = {}
  end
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

  local function node_of(v)
    if V.is_object(v) and v.host and v.host.data and v.host.data.node then
      return v.host.data.node
    end
    return nil
  end

  local Attrs = AttrsLib.install({ rt = rt, V = V, native = native, mark_dirty = mark_dirty })
  local Events = EventsLib.install({
    rt = rt,
    V = V,
    wrap = wrap,
    native = native,
    fail_dom = fail_dom,
  })
  local selector_cache = {}
  local selector_cache_count = 0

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

  local function make_live_collection(getter, named_null, kind)
    local obj = V.new_host(rt, kind or 'HTMLCollection', {}, nil, nil)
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
      elseif key == 'namedItem' then
        return native('namedItem', function(_, _, args)
          local want = V.to_string(rt, args[1])
          local list = getter()
          for _, n in ipairs(list) do
            if n.attrs and (n.attrs.name == want or n.attrs.id == want) then
              return wrap(n)
            end
          end
          return V.NULL
        end, 1)
      elseif key == 'forEach' then
        return native('forEach', function(_, self, args)
          local cb = args[1]
          if not V.is_function(cb) then
            V.throw(rt, V.type_error(rt, 'callback is not a function'))
          end
          local list = getter()
          for i = 1, #list do
            rt.call(cb, args[2] or V.UNDEF, { wrap(list[i]), i - 1, self })
          end
          return V.UNDEF
        end, 1)
      elseif key == 'entries' or key == 'keys' or key == 'values' then
        return native(key, function(_, _, args)
          local list = getter()
          local out = V.new_array(rt)
          for i = 1, #list do
            if key == 'keys' then
              V.array_push(out, i - 1)
            elseif key == 'values' then
              V.array_push(out, wrap(list[i]))
            else
              V.array_push(out, V.new_array(rt, { i - 1, wrap(list[i]) }))
            end
          end
          return out
        end, 0)
      end
      if kind ~= 'NodeList' then
        for _, n in ipairs(items) do
          if n.attrs and (n.attrs.name == key or n.attrs.id == key) then
            return wrap(n)
          end
        end
      end
      return named_null and V.NULL or V.UNDEF
    end
    local _ = named_null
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

  local function collection(nodes)
    return make_live_collection(function()
      return nodes
    end, false, 'NodeList')
  end

  local function compile_selector(sel)
    local hit = selector_cache[sel]
    if hit then
      return hit
    end
    local parsed, err = Selectors.compile(sel)
    if not parsed then
      fail_dom('SYNTAX_ERR', 12, err or 'invalid selector')
    end
    if selector_cache_count < 64 then
      selector_cache[sel] = parsed
      selector_cache_count = selector_cache_count + 1
    end
    return parsed
  end

  local function matches_selector(node, sel)
    if node.type ~= 'element' then
      return false
    end
    return Selectors.matches(node, compile_selector(sel))
  end

  local function query_all(root, sel)
    local parsed = compile_selector(sel)
    return collect(root, function(n)
      return Selectors.matches(n, parsed)
    end, {})
  end

  local dispatch = Events.dispatch
  local make_event = Events.make_event

  local function set_attr(node, name, value)
    local key = name:lower()
    node.attrs[key] = V.to_string(rt, value)
    if key == 'style' then
      node._style_map = nil
      style_objects[node] = nil
    end
    mark_dirty()
  end

  local function clone_node_tree(node, deep, state, depth)
    state = state or { count = 0 }
    depth = depth or 0
    if state.count >= MAX_NODES or depth > MAX_DEPTH then
      return nil
    end
    state.count = state.count + 1
    local c
    if node.type == 'text' or node.type == 'comment' then
      c = new_node(node.type)
      c.data = node.data
    elseif node.type == 'doctype' then
      c = new_node('doctype')
      c.name = node.name
      c.publicId = node.publicId
      c.systemId = node.systemId
    elseif node.type == 'fragment' then
      c = new_node('fragment')
    elseif node.type == 'document' then
      c = new_node('document')
      c.base = node.base
    elseif node.type == 'attr' then
      c = new_node('attr')
      c.name = node.name
      c.value = node.value
    else
      c = new_element(node.tag, node.attrs)
      c.qname, c.prefix, c.localname, c.ns = node.qname, node.prefix, node.localname, node.ns
      c.value_state = node.value_state
      c.custom_validity = node.custom_validity
      c.indeterminate = node.indeterminate
    end
    c.owner_doc = node.owner_doc or (node.type == 'document' and node or doc)
    if deep and node.children then
      for _, ch in ipairs(node.children) do
        local cc = clone_node_tree(ch, true, state, depth + 1)
        if cc then
          append_child(c, cc)
        end
      end
    end
    return c
  end

  local on_node_removed
  local function remove_node(node)
    local parent = node.parent
    if not parent then
      return
    end
    for i, c in ipairs(parent.children) do
      if c == node then
        table.remove(parent.children, i)
        if on_node_removed then
          pcall(on_node_removed, node, parent, i - 1)
        end
        break
      end
    end
    node.parent = nil
    mark_dirty()
  end

  local function child_index_in(parent, child)
    for i, c in ipairs(parent.children or {}) do
      if c == child then
        return i
      end
    end
    return nil
  end

  local function check_hierarchy(parent, child)
    local cur, guard = parent, 0
    while cur and guard <= MAX_DEPTH do
      if cur == child then
        fail_dom('HIERARCHY_REQUEST_ERR', 3, 'cannot insert an ancestor into itself')
      end
      cur = cur.parent
      guard = guard + 1
    end
    if child.type == 'document' then
      fail_dom('HIERARCHY_REQUEST_ERR', 3, 'cannot insert a document')
    end
    if parent.type == 'document' and child.type == 'element' then
      for _, c in ipairs(parent.children or {}) do
        if c.type == 'element' and c ~= child then
          fail_dom('HIERARCHY_REQUEST_ERR', 3, 'document already has an element child')
        end
      end
    end
  end

  local function insert_raw_at(parent, child, at, skip_fragment)
    check_hierarchy(parent, child)
    if child.type == 'fragment' and not skip_fragment then
      local move = {}
      for i, c in ipairs(child.children) do
        move[i] = c
      end
      child.children = {}
      local pos = at
      for _, c in ipairs(move) do
        c.parent = nil
        insert_raw_at(parent, c, pos, false)
        if pos then
          pos = pos + 1
        end
      end
      mark_dirty()
      return
    end
    local old_idx = child.parent == parent and child_index_in(parent, child) or nil
    if old_idx and at and old_idx < at then
      at = at - 1
    end
    if child.parent then
      remove_node(child)
    end
    if not child.owner_doc then
      child.owner_doc = parent.owner_doc or (parent.type == 'document' and parent or doc)
    end
    child.parent = parent
    if at == nil or at > #parent.children + 1 then
      at = #parent.children + 1
    elseif at < 1 then
      at = 1
    end
    table.insert(parent.children, at, child)
    mark_dirty()
  end

  local function append(node, child)
    insert_raw_at(node, child, nil)
    return child
  end

  local function insert_arguments(parent, args, start_at)
    local at = start_at
    for i = 1, #args do
      local arg = args[i]
      if arg ~= nil and arg ~= V.UNDEF and arg ~= V.NULL then
        local node = node_of(arg)
        if not node then
          node = new_node('text')
          node.data = V.to_string(rt, arg)
          node.owner_doc = parent.owner_doc or (parent.type == 'document' and parent or doc)
        end
        local count = node.type == 'fragment' and #node.children or 1
        insert_raw_at(parent, node, at)
        if at then
          at = at + count
        end
      end
    end
    return at
  end

  local Forms = FormsLib.install({
    rt = rt,
    V = V,
    wrap = wrap,
    native = native,
    fail_dom = fail_dom,
    mark_dirty = mark_dirty,
    node_of = node_of,
    text_of = text_of,
    find_id = find_id,
    doc = doc,
    events = Events,
    URL = URL,
  })
  local Tables = TablesLib.install({
    rt = rt,
    V = V,
    fail_dom = fail_dom,
    mark_dirty = mark_dirty,
    new_element = new_element,
    remove_node = remove_node,
    doc = doc,
  })
  local Traversal = TraversalLib.install({
    rt = rt,
    V = V,
    wrap = wrap,
    native = native,
    fail_dom = fail_dom,
    mark_dirty = mark_dirty,
    node_of = node_of,
    text_of = text_of,
    clone_node = clone_node_tree,
    new_node = new_node,
    append_child = append_child,
    parse_fragment = parse_fragment,
    doc = doc,
  })
  on_node_removed = Traversal.on_node_removed
  form_controls = Forms.form_controls
  option_list = Forms.option_list

  methods.appendChild = native('appendChild', function(_, this, args)
    local node = this.host.data.node
    local child = node_of(args[1])
    if not child then
      V.throw(rt, V.type_error(rt, 'argument is not a node'))
    end
    append(node, child)
    return args[1]
  end, 1)
  methods.removeChild = native('removeChild', function(_, this, args)
    local data = this.host.data
    local child = node_of(args[1])
    if child and child.parent == data.node then
      remove_node(child)
      return args[1]
    end
    fail_dom('NOT_FOUND_ERR', 8, 'node is not a child')
  end, 1)
  methods.insertBefore = native('insertBefore', function(_, this, args)
    local node = this.host.data.node
    local child = node_of(args[1])
    if not child then
      V.throw(rt, V.type_error(rt, 'argument is not a node'))
    end
    local ref = nil
    if args[2] ~= nil and args[2] ~= V.NULL and args[2] ~= V.UNDEF then
      ref = node_of(args[2])
      if not ref or ref.parent ~= node then
        fail_dom('NOT_FOUND_ERR', 8, 'reference node is not a child')
      end
    end
    if ref then
      local idx = child_index_in(node, ref)
      local old_idx = child.parent == node and child_index_in(node, child) or nil
      if old_idx and old_idx < idx then
        idx = idx - 1
      end
      insert_raw_at(node, child, idx)
    else
      insert_raw_at(node, child, nil)
    end
    return args[1]
  end, 2)
  methods.replaceChild = native('replaceChild', function(_, this, args)
    local node = this.host.data.node
    local child = node_of(args[1])
    local old = node_of(args[2])
    if not child then
      V.throw(rt, V.type_error(rt, 'argument is not a node'))
    end
    if not old or old.parent ~= node then
      fail_dom('NOT_FOUND_ERR', 8, 'node is not a child')
    end
    local idx = child_index_in(node, old)
    local old_idx = child.parent == node and child_index_in(node, child) or nil
    if old_idx and old_idx < idx then
      idx = idx - 1
    end
    insert_raw_at(node, child, idx)
    remove_node(old)
    return args[2]
  end, 2)
  methods.append = native('append', function(_, this, args)
    insert_arguments(this.host.data.node, args, nil)
    return V.UNDEF
  end, 0)
  methods.prepend = native('prepend', function(_, this, args)
    insert_arguments(this.host.data.node, args, 1)
    return V.UNDEF
  end, 0)
  methods.before = native('before', function(_, this, args)
    local node = this.host.data.node
    local parent = node.parent
    if not parent then
      return V.UNDEF
    end
    local idx = child_index_in(parent, node)
    if idx then
      insert_arguments(parent, args, idx)
    end
    return V.UNDEF
  end, 0)
  methods.after = native('after', function(_, this, args)
    local node = this.host.data.node
    local parent = node.parent
    if not parent then
      return V.UNDEF
    end
    local idx = child_index_in(parent, node)
    if idx then
      insert_arguments(parent, args, idx + 1)
    end
    return V.UNDEF
  end, 0)
  methods.replaceWith = native('replaceWith', function(_, this, args)
    local node = this.host.data.node
    local parent = node.parent
    if not parent then
      return V.UNDEF
    end
    local idx = child_index_in(parent, node)
    if idx then
      insert_arguments(parent, args, idx)
      remove_node(node)
    end
    return V.UNDEF
  end, 0)
  methods.replaceChildren = native('replaceChildren', function(_, this, args)
    local node = this.host.data.node
    local old = node.children
    node.children = {}
    for _, c in ipairs(old) do
      c.parent = nil
    end
    insert_arguments(node, args, nil)
    mark_dirty()
    return V.UNDEF
  end, 0)
  methods.remove = native('remove', function(_, this)
    remove_node(this.host.data.node)
    return V.UNDEF
  end, 0)
  methods.cloneNode = native('cloneNode', function(_, this, args)
    local deep = V.truthy(args[1])
    return wrap(clone_node_tree(this.host.data.node, deep))
  end, 1)
  methods.contains = native('contains', function(_, this, args)
    local node = this.host.data.node
    local other = node_of(args[1])
    local guard = 0
    while other and guard <= MAX_DEPTH do
      if other == node then
        return true
      end
      other = other.parent
      guard = guard + 1
    end
    return false
  end, 1)
  methods.compareDocumentPosition = native('compareDocumentPosition', function(_, this, args)
    local node = this.host.data.node
    local other = node_of(args[1])
    if not other then
      V.throw(rt, V.type_error(rt, 'argument is not a node'))
    end
    if node == other then
      return 0
    end
    local function path_of(n)
      local out = {}
      local cur, guard = n, 0
      while cur and guard <= MAX_DEPTH do
        out[#out + 1] = cur
        cur = cur.parent
        guard = guard + 1
      end
      return out
    end
    local p1, p2 = path_of(node), path_of(other)
    local n1, n2 = #p1, #p2
    local i = 1
    while i <= n1 and i <= n2 and p1[n1 - i + 1] == p2[n2 - i + 1] do
      i = i + 1
    end
    local common = i - 1
    if common == 0 then
      return 1 + 32 + 4
    end
    if common == n1 then
      return 4 + 16
    elseif common == n2 then
      return 2 + 8
    end
    local child1 = p1[n1 - common]
    local child2 = p2[n2 - common]
    local parent = p1[n1 - common + 1]
    local i1, i2 = child_index_in(parent, child1), child_index_in(parent, child2)
    if i1 and i2 and i1 < i2 then
      return 4
    end
    return 2
  end, 1)
  methods.splitText = native('splitText', function(_, this, args)
    local node = this.host.data.node
    if node.type ~= 'text' then
      V.throw(rt, V.type_error(rt, 'not a text node'))
    end
    local s = node.data or ''
    local offset = math.floor(V.to_number(rt, args[1] or 0))
    if offset < 0 or offset > #s then
      fail_dom('INDEX_SIZE_ERR', 1, 'offset is out of range')
    end
    local right = new_node('text')
    right.data = s:sub(offset + 1)
    right.owner_doc = node.owner_doc
    node.data = s:sub(1, offset)
    local parent = node.parent
    if parent then
      local idx = child_index_in(parent, node)
      insert_raw_at(parent, right, idx and idx + 1 or nil)
    else
      mark_dirty()
    end
    return wrap(right)
  end, 1)
  methods.getRootNode = native('getRootNode', function(_, this)
    local node = this.host.data.node
    local guard = 0
    while node.parent and guard <= MAX_DEPTH do
      node = node.parent
      guard = guard + 1
    end
    return wrap(node)
  end, 0)
  methods.getAttribute = native('getAttribute', function(_, this, args)
    local v = this.host.data.node.attrs[V.to_string(rt, args[1]):lower()]
    return v == nil and V.NULL or v
  end, 1)
  methods.setAttribute = native('setAttribute', function(_, this, args)
    set_attr(this.host.data.node, V.to_string(rt, args[1]), args[2] or '')
    return V.UNDEF
  end, 2)
  methods.removeAttribute = native('removeAttribute', function(_, this, args)
    local node = this.host.data.node
    local key = V.to_string(rt, args[1]):lower()
    node.attrs[key] = nil
    if key == 'style' then
      node._style_map = nil
      style_objects[node] = nil
    end
    mark_dirty()
    return V.UNDEF
  end, 1)
  methods.hasAttribute = native('hasAttribute', function(_, this, args)
    return this.host.data.node.attrs[V.to_string(rt, args[1]):lower()] ~= nil
  end, 1)
  methods.getElementsByTagName = native('getElementsByTagName', function(_, this, args)
    local root = this.host.data.node
    local tag = V.to_string(rt, args[1]):lower()
    return make_live_collection(function()
      return collect(root, function(n)
        return tag == '*' or n.tag == tag
      end, {})
    end, false, 'HTMLCollection')
  end, 1)
  methods.getElementsByClassName = native('getElementsByClassName', function(_, this, args)
    local root = this.host.data.node
    local want = V.to_string(rt, args[1])
    local classes = {}
    for token in want:gmatch('%S+') do
      classes[#classes + 1] = token
      if #classes >= 16 then
        break
      end
    end
    local function getter()
      if #classes == 0 then
        return {}
      end
      return collect(root, function(n)
        for _, cls in ipairs(classes) do
          local found = false
          for c in tostring(n.attrs.class or ''):gmatch('%S+') do
            if c == cls then
              found = true
              break
            end
          end
          if not found then
            return false
          end
        end
        return true
      end, {})
    end
    return make_live_collection(getter, false, 'HTMLCollection')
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
  methods.webkitMatchesSelector = methods.matches
  methods.closest = native('closest', function(_, this, args)
    local node = this.host.data.node
    local parsed = compile_selector(V.to_string(rt, args[1]))
    local guard = 0
    while node and node.type == 'element' and guard <= MAX_DEPTH do
      if Selectors.matches(node, parsed) then
        return wrap(node)
      end
      node = node.parent
      guard = guard + 1
    end
    return V.NULL
  end, 1)
  methods.getElementsByName = native('getElementsByName', function(_, this, args)
    local want = V.to_string(rt, args[1])
    local root = this.host.data.node
    return make_live_collection(function()
      return collect(root, function(n)
        return n.attrs and n.attrs.name == want
      end, {})
    end, false, 'NodeList')
  end, 1)
  methods.addEventListener = native('addEventListener', function(_, this, args)
    Events.add_listener(this.host.data.node, V.to_string(rt, args[1]), args[2], args[3])
    return V.UNDEF
  end, 3)
  methods.removeEventListener = native('removeEventListener', function(_, this, args)
    Events.remove_listener(this.host.data.node, V.to_string(rt, args[1]), args[2], args[3])
    return V.UNDEF
  end, 3)
  methods.dispatchEvent = native('dispatchEvent', function(_, this, args)
    local node = this.host.data.node
    local ev = args[1]
    if not V.is_object(ev) then
      ev = make_event('')
    end
    local kind = V.to_string(rt, V.get(rt, ev, 'type'))
    dispatch(node, ev, kind)
    return not V.truthy(V.get(rt, ev, 'defaultPrevented'))
  end, 1)
  methods.createEvent = native('createEvent', function(_, _, args)
    return Events.create_interface(V.to_string(rt, args[1] or ''))
  end, 1)
  methods.click = native('click', function(_, this)
    local node = this.host.data.node
    if node.attrs.disabled ~= nil then
      return V.UNDEF
    end
    local ev = make_event('click')
    V.set(rt, ev, 'bubbles', true)
    V.set(rt, ev, 'cancelable', true)
    dispatch(node, ev, 'click')
    if V.truthy(V.get(rt, ev, 'defaultPrevented')) then
      return V.UNDEF
    end
    local typ = (node.tag == 'input' or node.tag == 'button') and Forms.input_type(node)
      or (node.tag == 'input' and 'text' or '')
    if node.tag == 'input' and (typ == 'checkbox' or typ == 'radio') then
      Forms.set_checked(node, not Forms.checked(node))
      for _, kind in ipairs({ 'input', 'change' }) do
        local change = make_event(kind)
        V.set(rt, change, 'bubbles', true)
        dispatch(node, change, kind)
      end
    elseif (node.tag == 'input' or node.tag == 'button') and (typ == 'submit' or typ == 'image') then
      local form = Forms.form_owner_of(node)
      if form then
        Forms.request_submit(form, node)
      end
    elseif (node.tag == 'input' or node.tag == 'button') and typ == 'reset' then
      local form = Forms.form_owner_of(node)
      if form then
        Forms.reset_form(form)
      end
    end
    return V.UNDEF
  end, 0)
  methods.hasChildNodes = native('hasChildNodes', function(_, this)
    return #(this.host.data.node.children or {}) > 0
  end, 0)
  methods.checkValidity = native('checkValidity', function(_, this)
    return Forms.check_validity(this.host.data.node)
  end, 0)
  methods.reportValidity = native('reportValidity', function(_, this)
    return Forms.check_validity(this.host.data.node)
  end, 0)
  methods.setCustomValidity = native('setCustomValidity', function(_, this, args)
    local node = this.host.data.node
    node.custom_validity = V.to_string(rt, args[1] ~= nil and args[1] or '')
    mark_dirty()
    return V.UNDEF
  end, 1)
  methods.submit = native('submit', function(_, this)
    local node = this.host.data.node
    if node.tag ~= 'form' then
      return V.UNDEF
    end
    node.submitted_state = true
    mark_dirty()
    return V.UNDEF
  end, 0)
  methods.requestSubmit = native('requestSubmit', function(_, this, args)
    local node = this.host.data.node
    if node.tag ~= 'form' then
      V.throw(rt, V.type_error(rt, 'not a form'))
    end
    local submitter = node_of(args[1])
    Forms.request_submit(node, submitter)
    return V.UNDEF
  end, 0)
  methods.reset = native('reset', function(_, this)
    local node = this.host.data.node
    if node.tag ~= 'form' then
      return V.UNDEF
    end
    return Forms.reset_form(node)
  end, 0)
  methods.createCaption = native('createCaption', function(_, this)
    return wrap(Tables.create_caption(this.host.data.node))
  end, 0)
  methods.createTHead = native('createTHead', function(_, this)
    return wrap(Tables.create_thead(this.host.data.node))
  end, 0)
  methods.createTFoot = native('createTFoot', function(_, this)
    return wrap(Tables.create_tfoot(this.host.data.node))
  end, 0)
  for _, item in ipairs({
    { 'deleteCaption', 'caption' },
    { 'deleteTHead', 'thead' },
    { 'deleteTFoot', 'tfoot' },
  }) do
    methods[item[1]] = native(item[1], function(_, this)
      Tables.delete_section(this.host.data.node, item[2])
      return V.UNDEF
    end, 0)
  end
  methods.insertRow = native('insertRow', function(_, this, args)
    local index = args[1] == nil and -1 or V.to_number(rt, args[1])
    return wrap(Tables.insert_row(this.host.data.node, index))
  end, 1)
  methods.deleteRow = native('deleteRow', function(_, this, args)
    local index = args[1] == nil and -1 or V.to_number(rt, args[1])
    Tables.delete_row(this.host.data.node, index)
    return V.UNDEF
  end, 1)
  methods.insertCell = native('insertCell', function(_, this, args)
    local index = args[1] == nil and -1 or V.to_number(rt, args[1])
    return wrap(Tables.insert_cell(this.host.data.node, index))
  end, 1)
  methods.deleteCell = native('deleteCell', function(_, this, args)
    local index = args[1] == nil and -1 or V.to_number(rt, args[1])
    Tables.delete_cell(this.host.data.node, index)
    return V.UNDEF
  end, 1)
  methods.createNodeIterator = native('createNodeIterator', function(_, this, args)
    local root = node_of(args[1]) or this.host.data.node
    return Traversal.create_node_iterator(root, args[2], args[3])
  end, 3)
  methods.createTreeWalker = native('createTreeWalker', function(_, this, args)
    local root = node_of(args[1]) or this.host.data.node
    return Traversal.create_tree_walker(root, args[2], args[3])
  end, 3)
  methods.createRange = native('createRange', function(_, this)
    local node = this.host.data.node
    return Traversal.create_range(node.type == 'document' and node or owner_of(node))
  end, 0)
  methods.getSVGDocument = native('getSVGDocument', function(_, this)
    local node = this.host.data.node
    if node._iframe_doc then
      return wrap(node._iframe_doc)
    end
    return V.NULL
  end, 0)
  methods.createSVGRect = native('createSVGRect', function()
    local rect = V.new_object(rt, rt.Object_proto, 'SVGRect')
    V.set(rt, rect, 'x', 0)
    V.set(rt, rect, 'y', 0)
    V.set(rt, rect, 'width', 0)
    V.set(rt, rect, 'height', 0)
    return rect
  end, 0)
  local function fire_focus(node, kind, bubbles)
    local ev = make_event(kind)
    V.set(rt, ev, 'bubbles', bubbles)
    dispatch(node, ev, kind)
  end
  methods.focus = native('focus', function(_, this)
    local node = this.host.data.node
    if node.type ~= 'element' or node.attrs.disabled ~= nil then
      return V.UNDEF
    end
    local owner = owner_of(node)
    if owner and owner.active_element == node then
      return V.UNDEF
    end
    if owner and owner.active_element and owner.active_element ~= node then
      local old = owner.active_element
      fire_focus(old, 'blur', false)
      fire_focus(old, 'focusout', true)
    end
    if owner then
      owner.active_element = node
    end
    fire_focus(node, 'focus', false)
    fire_focus(node, 'focusin', true)
    return V.UNDEF
  end, 0)
  methods.blur = native('blur', function(_, this)
    local node = this.host.data.node
    local owner = owner_of(node)
    if owner and owner.active_element == node then
      owner.active_element = nil
    end
    fire_focus(node, 'blur', false)
    fire_focus(node, 'focusout', true)
    return V.UNDEF
  end, 0)
  methods.scrollIntoView = native('scrollIntoView', function()
    return V.UNDEF
  end, 0)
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
            v = v:gsub('%s*!important%s*$', '')
            if #k <= 64 and #v <= 512 then
              props[k] = v
            end
          end
        end
        if next(props) then
          local compiled = Selectors.compile(sel)
          if compiled then
            rules[#rules + 1] = { sel = compiled, props = props }
          end
        end
      end
    end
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
    local props = {
      ['white-space'] = 'normal',
      ['float'] = 'none',
      ['position'] = 'static',
      ['display'] = 'inline',
      ['width'] = 'auto',
      ['height'] = 'auto',
      ['z-index'] = 'auto',
    }
    for _, rule in ipairs(dom_css_rules(node)) do
      if Selectors.matches(node, rule.sel) then
        for k, v in pairs(rule.props) do
          local value = tostring(v):lower()
          if (k == 'white-space' and not VALID_WS[value]) or (k == 'float' and not VALID_FLOAT[value]) then
            value = nil
          end
          if value then
            props[k] = value
          end
        end
      end
    end
    local inline = parse_style(node.attrs.style or '')
    for k, v in pairs(inline) do
      local value = tostring(v):lower()
      if (k == 'white-space' and not VALID_WS[value]) or (k == 'float' and not VALID_FLOAT[value]) then
        value = nil
      end
      if value then
        props[k] = value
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
    DOCUMENT_POSITION_DISCONNECTED = 1,
    DOCUMENT_POSITION_PRECEDING = 2,
    DOCUMENT_POSITION_FOLLOWING = 4,
    DOCUMENT_POSITION_CONTAINS = 8,
    DOCUMENT_POSITION_CONTAINED_BY = 16,
    DOCUMENT_POSITION_IMPLEMENTATION_SPECIFIC = 32,
  }
  local BOOL_ATTR = {
    disabled = 'disabled',
    readOnly = 'readonly',
    required = 'required',
    multiple = 'multiple',
    noValidate = 'novalidate',
    formNoValidate = 'formnovalidate',
    autofocus = 'autofocus',
    hidden = 'hidden',
    open = 'open',
    reversed = 'reversed',
    defer = 'defer',
    async = 'async',
    controls = 'controls',
    loop = 'loop',
    muted = 'muted',
    default = 'default',
    ismap = 'ismap',
    novalidate = 'novalidate',
    readonly = 'readonly',
    formnovalidate = 'formnovalidate',
  }
  local PROP_ATTR = {
    minLength = 'minlength',
    maxLength = 'maxlength',
    formAction = 'formaction',
    formMethod = 'formmethod',
    formTarget = 'formtarget',
    formNoValidate = 'formnovalidate',
    noValidate = 'novalidate',
    colSpan = 'colspan',
    rowSpan = 'rowspan',
    tabIndex = 'tabindex',
    htmlFor = 'for',
    httpEquiv = 'http-equiv',
    acceptCharset = 'accept-charset',
    cellPadding = 'cellpadding',
    cellSpacing = 'cellspacing',
    defaultValue = 'value',
  }

  local function canvas_context(node)
    if node._canvas_context then
      return node._canvas_context
    end
    local state = node._canvas_state or {}
    node._canvas_state = state
    local ctx_obj = V.new_host(rt, 'CanvasRenderingContext2D', { node = node }, nil, nil)
    local function noop(name, length)
      return native(name, function()
        return V.UNDEF
      end, length or 0)
    end
    ctx_obj.host.get = function(_, key)
      if key == 'canvas' then
        return wrap(node)
      elseif key == 'fillStyle' then
        return state.fillStyle or '#000000'
      elseif key == 'strokeStyle' then
        return state.strokeStyle or '#000000'
      elseif key == 'lineWidth' then
        return state.lineWidth or 1
      elseif key == 'font' then
        return state.font or '10px sans-serif'
      elseif key == 'globalAlpha' then
        return state.globalAlpha or 1
      elseif key == 'textAlign' then
        return state.textAlign or 'start'
      elseif key == 'textBaseline' then
        return state.textBaseline or 'alphabetic'
      elseif key == 'measureText' then
        return native('measureText', function(_, _, args)
          local text = V.to_string(rt, args[1] or '')
          local metrics = V.new_object(rt, rt.Object_proto, 'TextMetrics')
          V.set(rt, metrics, 'width', math.min(4096, #text * 8))
          return metrics
        end, 1)
      elseif key == 'getImageData' then
        return native('getImageData', function()
          local obj = V.new_object(rt, rt.Object_proto, 'ImageData')
          V.set(rt, obj, 'width', 0)
          V.set(rt, obj, 'height', 0)
          V.set(rt, obj, 'data', V.new_array(rt, {}))
          return obj
        end, 4)
      elseif
        key == 'fillRect'
        or key == 'clearRect'
        or key == 'strokeRect'
        or key == 'beginPath'
        or key == 'closePath'
        or key == 'moveTo'
        or key == 'lineTo'
        or key == 'arc'
        or key == 'fill'
        or key == 'stroke'
        or key == 'save'
        or key == 'restore'
        or key == 'translate'
        or key == 'scale'
        or key == 'rotate'
        or key == 'fillText'
        or key == 'strokeText'
        or key == 'drawImage'
        or key == 'setTransform'
      then
        return noop(key, key == 'fillRect' and 4 or 0)
      end
      return V.NOTFOUND
    end
    ctx_obj.host.set = function(_, key, val)
      if
        key == 'fillStyle'
        or key == 'strokeStyle'
        or key == 'font'
        or key == 'textAlign'
        or key == 'textBaseline'
      then
        state[key] = V.to_string(rt, val)
        return true
      elseif key == 'lineWidth' or key == 'globalAlpha' then
        state[key] = V.to_number(rt, val)
        return true
      end
      return false
    end
    node._canvas_context = ctx_obj
    return ctx_obj
  end

  local function sibling_element(node, direction)
    local p = node.parent
    if not p then
      return V.NULL
    end
    local prev
    for _, c in ipairs(p.children or {}) do
      if c == node then
        if direction < 0 then
          return prev and wrap(prev) or V.NULL
        end
        prev = true
      elseif prev and c.type == 'element' then
        if direction > 0 then
          return wrap(c)
        end
        prev = c
      elseif c.type == 'element' and direction < 0 then
        prev = c
      end
    end
    return V.NULL
  end

  function DOM.host_get(data, key, _)
    local node, rtd = data.node, data.rt
    if NODE_CONST[key] then
      return NODE_CONST[key]
    end
    if methods[key] then
      return methods[key]
    end
    if node.type == 'element' and node.tag == 'canvas' then
      if key == 'width' or key == 'height' then
        local n = tonumber(node.attrs[key] or '')
        if n and n >= 0 then
          return math.floor(n)
        end
        return key == 'width' and 300 or 150
      elseif key == 'getContext' then
        return native('getContext', function(_, _, args)
          if V.to_string(rt, args[1] or ''):lower() ~= '2d' then
            return V.NULL
          end
          return canvas_context(node)
        end, 1)
      end
    elseif node.type == 'element' and node.tag == 'video' then
      if key == 'play' then
        return native('play', function()
          local ctor = rawget(rt.global.props, 'Promise')
          if ctor then
            local resolve = V.get(rt, ctor, 'resolve')
            if V.is_function(resolve) then
              return rt.call(resolve, ctor, {})
            end
          end
          return V.UNDEF
        end, 0)
      elseif key == 'pause' or key == 'load' then
        return native(key, function()
          return V.UNDEF
        end, 0)
      elseif key == 'canPlayType' then
        return native('canPlayType', function(_, _, args)
          local typ = V.to_string(rt, args[1] or ''):lower()
          if typ ~= '' and typ:find('video/', 1, true) then
            return 'maybe'
          end
          return ''
        end, 1)
      elseif key == 'videoWidth' or key == 'videoHeight' or key == 'readyState' then
        return 0
      elseif key == 'paused' then
        return true
      elseif key == 'duration' then
        return V.NAN
      elseif key == 'currentTime' then
        return (node.jsprops and tonumber(rawget(node.jsprops, 'currentTime'))) or 0
      end
    end
    if node.jsprops and rawget(node.jsprops, key) ~= nil then
      return node.jsprops[key]
    end
    if key == 'classList' and node.type == 'element' then
      return Attrs.class_list(node)
    elseif key == 'dataset' and node.type == 'element' then
      return Attrs.dataset(node)
    elseif key == 'childNodes' then
      return make_live_collection(function()
        return node.children or {}
      end, false, 'NodeList')
    elseif key == 'children' then
      return make_live_collection(function()
        return element_children(node)
      end, false, 'HTMLCollection')
    elseif key == 'firstElementChild' then
      local list = element_children(node)
      return list[1] and wrap(list[1]) or V.NULL
    elseif key == 'lastElementChild' then
      local list = element_children(node)
      return list[#list] and wrap(list[#list]) or V.NULL
    elseif key == 'childElementCount' then
      return #element_children(node)
    elseif key == 'previousElementSibling' then
      return sibling_element(node, -1)
    elseif key == 'nextElementSibling' then
      return sibling_element(node, 1)
    elseif key == 'isConnected' then
      local cur, guard = node, 0
      while cur and guard <= MAX_DEPTH do
        if cur.type == 'document' then
          return true
        end
        cur = cur.parent
        guard = guard + 1
      end
      return false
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
    if node.type == 'text' or node.type == 'comment' then
      if key == 'nodeType' then
        return node.type == 'comment' and 8 or 3
      elseif key == 'nodeName' then
        return node.type == 'comment' and '#comment' or '#text'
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
      elseif key == 'firstChild' or key == 'lastChild' then
        return V.NULL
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
    elseif key == 'innerHTML' then
      return DOM.serialize({ type = 'fragment', children = node.children or {} })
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
    elseif key == 'activeElement' and node.type == 'document' then
      local active = node.active_element
      if not active then
        local _, _, body = ensure_structure(node)
        active = body
      end
      return active and wrap(active) or V.NULL
    elseif key == 'compatMode' then
      return 'CSS1Compat'
    elseif key == 'characterSet' or key == 'charset' then
      return 'UTF-8'
    elseif key == 'contentType' then
      return 'text/html'
    elseif key == 'checked' then
      return Forms.checked(node)
    elseif key == 'indeterminate' then
      return node.indeterminate == true
    elseif key == 'defaultChecked' then
      return Forms.default_checked(node)
    elseif BOOL_ATTR[key] then
      return node.attrs[BOOL_ATTR[key]] ~= nil
    elseif key == 'value' then
      return Forms.get_value(node)
    elseif key == 'defaultValue' then
      if node.tag == 'textarea' then
        return text_of(node)
      end
      return node.attrs.value or ''
    elseif key == 'type' then
      if node.tag == 'input' or node.tag == 'button' or node.tag == 'select' or node.tag == 'textarea' then
        return Forms.input_type(node)
      end
      local t = node.attrs.type
      if t == nil or t == '' then
        return ''
      end
      return tostring(t):lower()
    elseif key == 'selected' then
      if node.tag == 'option' then
        return Forms.option_selected(node)
      end
      return false
    elseif key == 'defaultSelected' then
      if node.tag == 'option' then
        return Forms.option_default_selected(node)
      end
      return false
    elseif key == 'validity' then
      if node.tag == 'input' or node.tag == 'select' or node.tag == 'textarea' or node.tag == 'button' then
        return Forms.validity_object(node)
      end
      return V.NULL
    elseif key == 'validationMessage' then
      return Forms.validation_message(node)
    elseif key == 'willValidate' then
      return Forms.will_validate(node)
    elseif key == 'formAction' then
      return Forms.form_action(node)
    elseif key == 'formMethod' then
      return Forms.form_method(node, '')
    elseif key == 'formTarget' then
      return node.attrs.formtarget or ''
    elseif key == 'method' and node.tag == 'form' then
      return Forms.form_method(node, 'get')
    elseif key == 'minLength' or key == 'maxLength' then
      local name = key == 'minLength' and 'minlength' or 'maxlength'
      local n = tonumber(node.attrs[name] or '')
      if n and n >= 0 then
        return math.floor(n)
      end
      return -1
    elseif (key == 'colSpan' or key == 'rowSpan') and (node.tag == 'td' or node.tag == 'th') then
      return Tables.get_span(node, key == 'colSpan' and 'colspan' or 'rowspan')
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
      return make_live_collection(function()
        return collect(node, function(n)
          return n.tag == 'form'
        end, {})
      end, false, 'HTMLCollection')
    elseif key == 'images' then
      return make_live_collection(function()
        return collect(node, function(n)
          return n.tag == 'img'
        end, {})
      end, false, 'HTMLCollection')
    elseif key == 'links' then
      return make_live_collection(function()
        return collect(node, function(n)
          return n.tag == 'a' and n.attrs.href
        end, {})
      end, false, 'HTMLCollection')
    elseif key == 'elements' and node.tag == 'form' then
      return form_controls_collection(node)
    elseif key == 'length' and node.tag == 'form' then
      return #form_controls(node)
    elseif key == 'form' then
      local f = Forms.form_owner_of(node)
      return f and wrap(f) or V.NULL
    elseif key == 'options' and node.tag == 'select' then
      return make_live_collection(function()
        return option_list(node)
      end, false, 'HTMLCollection')
    elseif key == 'selectedIndex' and node.tag == 'select' then
      return Forms.select_index(node)
    elseif key == 'selectedOptions' and node.tag == 'select' then
      return make_live_collection(function()
        return Forms.selected_options(node)
      end, false, 'HTMLCollection')
    elseif key == 'add' and node.tag == 'select' then
      return native('add', function(_, _, args)
        local opt = node_of(args[1])
        if not opt then
          return V.UNDEF
        end
        local ref = args[2] ~= nil and args[2] ~= V.NULL and args[2] ~= V.UNDEF and node_of(args[2]) or nil
        if ref and ref.parent == node then
          insert_raw_at(node, opt, child_index_in(node, ref))
        else
          append(node, opt)
        end
        return V.UNDEF
      end, 2)
    elseif node.tag == 'table' and (key == 'caption' or key == 'tHead' or key == 'tFoot') then
      local tagname = key == 'caption' and 'caption' or (key == 'tHead' and 'thead' or 'tfoot')
      local hit = direct_child(node, tagname)
      return hit and wrap(hit) or V.NULL
    elseif node.tag == 'table' and key == 'tBodies' then
      return make_live_collection(function()
        return direct_children(node, 'tbody')
      end, false, 'HTMLCollection')
    elseif node.tag == 'table' and key == 'rows' then
      return make_live_collection(function()
        return Tables.table_rows(node)
      end, false, 'HTMLCollection')
    elseif (node.tag == 'thead' or node.tag == 'tbody' or node.tag == 'tfoot') and key == 'rows' then
      return make_live_collection(function()
        return Tables.section_rows(node)
      end, false, 'HTMLCollection')
    elseif node.tag == 'tr' and key == 'cells' then
      return make_live_collection(function()
        return Tables.row_cells(node)
      end, false, 'HTMLCollection')
    elseif node.tag == 'tr' and key == 'rowIndex' then
      local table_node = Tables.nearest_table(node)
      if not table_node then
        return -1
      end
      for i, r in ipairs(Tables.table_rows(table_node)) do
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
      for i, r in ipairs(Tables.section_rows(p)) do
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
      for i, c in ipairs(Tables.row_cells(p)) do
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
    elseif PROP_ATTR[key] then
      local v = node.attrs[PROP_ATTR[key]]
      if v ~= nil then
        return v
      end
      if key == 'tabIndex' then
        return -1
      end
      if key == 'defaultValue' then
        return ''
      end
      return ''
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
    if node.type == 'text' or node.type == 'comment' then
      if key == 'data' or key == 'nodeValue' or key == 'textContent' then
        node.data = str(val)
        mark_dirty()
        return true
      end
      return false
    end
    if node.type == 'element' and node.tag == 'canvas' and (key == 'width' or key == 'height') then
      local n = math.floor(tonumber(str(val)) or 0)
      if n < 0 then
        n = 0
      elseif n > 4096 then
        n = 4096
      end
      node.attrs[key] = tostring(n)
      mark_dirty()
      return true
    end
    if node.type == 'element' and node.tag == 'video' and key == 'currentTime' then
      node.jsprops = node.jsprops or {}
      rawset(node.jsprops, 'currentTime', V.to_number(rt, val))
      return true
    end
    if key == 'textContent' then
      for _, c in ipairs(node.children or {}) do
        c.parent = nil
      end
      node.children = {}
      if val ~= V.NULL and val ~= V.UNDEF then
        local txt = new_node('text')
        txt.data = str(val)
        append_child(node, txt)
      end
      mark_dirty()
      return true
    elseif key == 'innerHTML' then
      for _, c in ipairs(node.children or {}) do
        c.parent = nil
      end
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
      Forms.set_value(node, val)
      return true
    elseif key == 'defaultValue' then
      if node.tag == 'textarea' then
        for _, c in ipairs(node.children or {}) do
          c.parent = nil
        end
        node.children = {}
        local txt = new_node('text')
        txt.data = str(val)
        append_child(node, txt)
      else
        node.attrs.value = str(val)
      end
      mark_dirty()
      return true
    elseif key == 'checked' then
      Forms.set_checked(node, val)
      return true
    elseif key == 'defaultChecked' then
      Forms.set_default_checked(node, val)
      return true
    elseif key == 'indeterminate' then
      node.indeterminate = V.truthy(val)
      mark_dirty()
      return true
    elseif key == 'selected' then
      if node.tag == 'option' then
        Forms.set_option_selected(node, val)
      end
      return true
    elseif key == 'defaultSelected' then
      if node.tag == 'option' then
        Forms.set_default_selected(node, val)
      else
        node.attrs.selected = V.truthy(val) and '' or nil
        mark_dirty()
      end
      return true
    elseif key == 'selectedIndex' and node.tag == 'select' then
      Forms.set_select_index(node, val)
      return true
    elseif key == 'title' and node.type == 'document' then
      local t = find_first(node, 'title')
      if not t then
        local _, head = ensure_structure(node)
        t = new_element('title')
        append_child(head, t)
      end
      for _, c in ipairs(t.children or {}) do
        c.parent = nil
      end
      t.children = {}
      local txt = new_node('text')
      txt.data = str(val)
      append_child(t, txt)
      mark_dirty()
      return true
    elseif BOOL_ATTR[key] then
      local attr = BOOL_ATTR[key]
      if V.truthy(val) then
        node.attrs[attr] = ''
      else
        node.attrs[attr] = nil
      end
      mark_dirty()
      return true
    elseif key == 'colSpan' or key == 'rowSpan' then
      Tables.set_span(node, key == 'colSpan' and 'colspan' or 'rowspan', val)
      return true
    elseif key == 'formAction' then
      node.attrs.formaction = str(val)
      mark_dirty()
      return true
    elseif key == 'formMethod' then
      node.attrs.formmethod = str(val):lower()
      mark_dirty()
      return true
    elseif key == 'formTarget' then
      node.attrs.formtarget = str(val)
      mark_dirty()
      return true
    elseif key == 'method' and node.tag == 'form' then
      node.attrs.method = str(val):lower()
      mark_dirty()
      return true
    elseif key == 'minLength' or key == 'maxLength' then
      node.attrs[key == 'minLength' and 'minlength' or 'maxlength'] = str(val)
      mark_dirty()
      return true
    elseif key == 'type' then
      node.attrs.type = str(val):lower()
      mark_dirty()
      return true
    elseif key == 'style' then
      node.attrs.style = str(val)
      node._style_map = nil
      style_objects[node] = nil
      mark_dirty()
      return true
    elseif type(key) == 'string' and key:sub(1, 2) == 'on' then
      node.jsprops = node.jsprops or {}
      rawset(node.jsprops, key, val)
      return true
    elseif (key == 'caption' or key == 'tHead' or key == 'tFoot') and node.tag == 'table' then
      return true
    elseif key == 'cookie' or key == 'location' then
      return false
    end
    local content = {
      href = true,
      src = true,
      action = true,
      name = true,
      placeholder = true,
      alt = true,
      width = true,
      height = true,
      title = true,
      rel = true,
      target = true,
      data = true,
      pattern = true,
      min = true,
      max = true,
      step = true,
      size = true,
      rows = true,
      cols = true,
      accept = true,
      autocomplete = true,
      wrap = true,
      dir = true,
      lang = true,
      contenteditable = true,
      role = true,
      enctype = true,
      encoding = true,
      summary = true,
      align = true,
    }
    if content[key] then
      node.attrs[key] = str(val)
      mark_dirty()
      if (node.tag == 'iframe' and key == 'src') or (node.tag == 'object' and key == 'data') then
        local ev = make_event('load')
        dispatch(node, ev, 'load')
      end
      return true
    end
    if PROP_ATTR[key] then
      node.attrs[PROP_ATTR[key]] = str(val)
      mark_dirty()
      return true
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
