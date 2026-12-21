-- Bounded DOM tree builder, serializer and shared node helpers.
local Tokenizer = dofile('src/html/tokenizer.lua')
local Entities = dofile('src/html/entities.lua')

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

function DOM.script_text(node)
  local children = node.children or {}
  if #children == 1 and children[1].type == 'text' then
    return children[1].data or ''
  end
  return text_of(node)
end

function DOM.release_script_text(doc)
  for _, node in ipairs(DOM.script_nodes(doc)) do
    node.children = {}
  end
end

function DOM.release_script_node(node)
  if node then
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

DOM.VOID = VOID
DOM.MAX_NODES = MAX_NODES
DOM.MAX_TEXT = MAX_TEXT
DOM.MAX_DEPTH = MAX_DEPTH
DOM.MAX_SERIALIZE = MAX_SERIALIZE
DOM.new_node = new_node
DOM.new_element = new_element
DOM.append_child = append_child
DOM.element_children = element_children
DOM.text_of = text_of
DOM.script_text = script_text
DOM.release_script_node = release_script_node
DOM.find_first = find_first
DOM.find_id = find_id
DOM.collect = collect
DOM.ensure_structure = ensure_structure
DOM.parse_fragment = parse_fragment
DOM.camel_to_css = camel_to_css
DOM.css_to_camel = css_to_camel
DOM.parse_style = parse_style
DOM.style_text = style_text

return DOM
