local Traversal = {}

local SHOW_ALL = 4294967295
local MAX_VISITS = 8192
local MAX_DEPTH = 128
local MAX_TEXT = 8192
local ACCEPT, REJECT, SKIP = 1, 2, 3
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
local FILTER_CONST = {
  FILTER_ACCEPT = 1,
  FILTER_REJECT = 2,
  FILTER_SKIP = 3,
  SHOW_ALL = SHOW_ALL,
  SHOW_ELEMENT = 1,
  SHOW_ATTRIBUTE = 2,
  SHOW_TEXT = 4,
  SHOW_CDATA_SECTION = 8,
  SHOW_ENTITY_REFERENCE = 16,
  SHOW_ENTITY = 32,
  SHOW_PROCESSING_INSTRUCTION = 64,
  SHOW_COMMENT = 128,
  SHOW_DOCUMENT = 256,
  SHOW_DOCUMENT_TYPE = 512,
  SHOW_DOCUMENT_FRAGMENT = 1024,
  SHOW_NOTATION = 2048,
}
local RANGE_CONST = { START_TO_START = 0, START_TO_END = 1, END_TO_START = 2, END_TO_END = 3 }

function Traversal.install(env)
  local rt, V, wrap, native, fail_dom = env.rt, env.V, env.wrap, env.native, env.fail_dom
  local mark_dirty = env.mark_dirty
  local node_of = env.node_of
  local UNDEF, NULL, NOTFOUND = V.UNDEF, V.NULL, V.NOTFOUND
  local active_ranges = setmetatable({}, { __mode = 'k' })
  local api = {}

  local function node_type(node)
    if node.type == 'element' then
      return 1
    elseif node.type == 'attr' then
      return 2
    elseif node.type == 'text' then
      return 3
    elseif node.type == 'comment' then
      return 8
    elseif node.type == 'document' then
      return 9
    elseif node.type == 'doctype' then
      return 10
    elseif node.type == 'fragment' then
      return 11
    end
    return 0
  end

  local function children_of(node)
    return node.children or {}
  end

  local function index_in_parent(node)
    local p = node.parent
    if not p then
      return nil
    end
    local children = children_of(p)
    for i = 1, #children do
      if children[i] == node then
        return i
      end
    end
    return nil
  end

  local function node_length(node)
    if node.type == 'text' or node.type == 'comment' then
      return #(node.data or '')
    elseif node.type == 'attr' then
      return #(node.value or '')
    end
    return #children_of(node)
  end

  local function is_ancestor(ancestor, node)
    local cur, depth = node, 0
    while cur and depth <= MAX_DEPTH do
      if cur == ancestor then
        return true
      end
      cur = cur.parent
      depth = depth + 1
    end
    return false
  end

  local function next_sibling_or_ancestor(node, stop)
    local cur = node
    local guard = 0
    while cur and cur ~= stop and guard <= MAX_DEPTH do
      local p = cur.parent
      if not p then
        return nil
      end
      local idx = index_in_parent(cur)
      if not idx then
        return nil
      end
      local children = children_of(p)
      if idx < #children then
        return children[idx + 1]
      end
      cur = p
      guard = guard + 1
    end
    return nil
  end

  local function prev_sibling_or_ancestor(node, stop)
    local cur = node
    local guard = 0
    while cur and cur ~= stop and guard <= MAX_DEPTH do
      local p = cur.parent
      if not p then
        return nil
      end
      local idx = index_in_parent(cur)
      if not idx then
        return nil
      end
      if idx > 1 then
        return children_of(p)[idx - 1]
      end
      cur = p
      guard = guard + 1
    end
    return nil
  end

  local function deepest_last(node)
    local cur, guard = node, 0
    while guard < MAX_DEPTH do
      local children = children_of(cur)
      if not children[#children] then
        break
      end
      cur = children[#children]
      guard = guard + 1
    end
    return cur
  end

  local function following_in_tree(node, root)
    if node == root then
      return children_of(root)[1]
    end
    local child = children_of(node)[1]
    if child then
      return child
    end
    local cur, guard = node, 0
    while cur and cur ~= root and guard <= MAX_DEPTH do
      local p = cur.parent
      if not p then
        return nil
      end
      local idx = index_in_parent(cur)
      if not idx then
        return nil
      end
      local children = children_of(p)
      if idx < #children then
        return children[idx + 1]
      end
      cur = p
      guard = guard + 1
    end
    return nil
  end

  local function preceding_in_tree(node, root)
    if node == root then
      return nil
    end
    local p = node.parent
    if not p then
      return nil
    end
    local idx = index_in_parent(node)
    if not idx then
      return nil
    end
    if idx > 1 then
      return deepest_last(children_of(p)[idx - 1])
    end
    return p
  end

  local function normalize_what(arg)
    if arg == nil or arg == UNDEF or arg == NULL then
      return SHOW_ALL
    end
    local n = V.to_number(rt, arg)
    if n ~= n then
      return 0
    end
    if n < 0 then
      n = n % 4294967296
    end
    return math.floor(n)
  end

  local function make_filter(arg)
    if arg == nil or arg == UNDEF or arg == NULL then
      return nil
    end
    if V.is_function(arg) then
      return function(node)
        return rt.call(arg, UNDEF, { wrap(node) })
      end
    end
    if V.is_object(arg) then
      local fn = V.get(rt, arg, 'acceptNode')
      if V.is_function(fn) then
        return function(node)
          return rt.call(fn, arg, { wrap(node) })
        end
      end
    end
    return nil
  end

  local function allowed_type(node, what)
    if what == SHOW_ALL then
      return true
    end
    local nt = node_type(node)
    if nt < 1 or nt > 32 then
      return false
    end
    local bit = 2 ^ (nt - 1)
    return what % (bit * 2) >= bit
  end

  local function filter_node(data, node)
    if not allowed_type(node, data.what) then
      return SKIP
    end
    if not data.filter_fn then
      return ACCEPT
    end
    local n = V.to_number(rt, data.filter_fn(node))
    if n == 1 then
      return ACCEPT
    elseif n == 2 then
      return REJECT
    end
    return SKIP
  end

  local function host_with_get(class, data, getter)
    local obj = V.new_host(rt, class, data, nil, nil)
    obj.host.get = getter
    return obj
  end

  local function iterator_traverse(data, direction)
    local node, before = data.reference, data.before
    local steps = 0
    while steps < MAX_VISITS do
      steps = steps + 1
      if direction == 'next' then
        if not before then
          node = following_in_tree(node, data.root)
          if not node then
            return NULL
          end
        end
        before = false
      else
        if before then
          node = preceding_in_tree(node, data.root)
          if not node then
            return NULL
          end
        end
        before = true
      end
      local res = filter_node(data, node)
      if res == ACCEPT then
        data.reference = node
        data.before = before
        return wrap(node)
      end
    end
    return NULL
  end

  local function create_node_iterator(root, what_arg, filter_arg)
    local data = {
      root = root,
      what = normalize_what(what_arg),
      raw_filter = filter_arg,
      filter_fn = make_filter(filter_arg),
      reference = root,
      before = true,
    }
    local methods = {}
    methods.nextNode = native('nextNode', function(_, this)
      return iterator_traverse(this.host.data, 'next')
    end, 0)
    methods.previousNode = native('previousNode', function(_, this)
      return iterator_traverse(this.host.data, 'previous')
    end, 0)
    methods.detach = native('detach', function()
      return UNDEF
    end, 0)
    local obj = host_with_get('NodeIterator', data, function(d, key)
      if key == 'root' then
        return wrap(d.root)
      elseif key == 'whatToShow' then
        return d.what
      elseif key == 'filter' then
        if d.raw_filter == nil then
          return NULL
        end
        return d.raw_filter
      elseif key == 'referenceNode' then
        return wrap(d.reference)
      elseif key == 'pointerBeforeReferenceNode' then
        return d.before
      elseif methods[key] then
        return methods[key]
      end
      return NOTFOUND
    end)
    return obj
  end

  local function create_tree_walker(root, what_arg, filter_arg)
    local data = {
      root = root,
      what = normalize_what(what_arg),
      raw_filter = filter_arg,
      filter_fn = make_filter(filter_arg),
      current = root,
    }
    local methods = {}

    local function check_visit(steps)
      return steps < MAX_VISITS
    end

    methods.parentNode = native('parentNode', function(_, this)
      local d = this.host.data
      if d.current == d.root then
        return NULL
      end
      local node = d.current.parent
      local steps = 0
      while node and check_visit(steps) do
        steps = steps + 1
        local res = filter_node(d, node)
        if res == ACCEPT then
          d.current = node
          return wrap(node)
        end
        if res == REJECT then
          return NULL
        end
        if node == d.root then
          return NULL
        end
        node = node.parent
      end
      return NULL
    end, 0)

    methods.firstChild = native('firstChild', function(_, this)
      local d = this.host.data
      local start = d.current
      local node = children_of(start)[1]
      local steps = 0
      while node and check_visit(steps) do
        steps = steps + 1
        local res = filter_node(d, node)
        if res == ACCEPT then
          d.current = node
          return wrap(node)
        end
        if res == SKIP then
          local child = children_of(node)[1]
          if child then
            node = child
          else
            node = next_sibling_or_ancestor(node, start)
          end
        else
          node = next_sibling_or_ancestor(node, start)
        end
      end
      return NULL
    end, 0)

    methods.lastChild = native('lastChild', function(_, this)
      local d = this.host.data
      local start = d.current
      local children = children_of(start)
      local node = children[#children]
      local steps = 0
      while node and check_visit(steps) do
        steps = steps + 1
        local res = filter_node(d, node)
        if res == ACCEPT then
          d.current = node
          return wrap(node)
        end
        if res == SKIP then
          local child = children_of(node)
          if child[#child] then
            node = child[#child]
          else
            node = prev_sibling_or_ancestor(node, start)
          end
        else
          node = prev_sibling_or_ancestor(node, start)
        end
      end
      return NULL
    end, 0)

    methods.nextSibling = native('nextSibling', function(_, this)
      local d = this.host.data
      local start = d.current
      if start == d.root then
        return NULL
      end
      local parent = start.parent
      if not parent then
        return NULL
      end
      local node = next_sibling_or_ancestor(start, parent)
      local steps = 0
      while node and check_visit(steps) do
        steps = steps + 1
        local res = filter_node(d, node)
        if res == ACCEPT then
          d.current = node
          return wrap(node)
        end
        if res == SKIP then
          local child = children_of(node)[1]
          if child then
            node = child
          else
            node = next_sibling_or_ancestor(node, parent)
          end
        else
          node = next_sibling_or_ancestor(node, parent)
        end
      end
      return NULL
    end, 0)

    methods.previousSibling = native('previousSibling', function(_, this)
      local d = this.host.data
      local start = d.current
      if start == d.root then
        return NULL
      end
      local parent = start.parent
      if not parent then
        return NULL
      end
      local node = prev_sibling_or_ancestor(start, parent)
      local steps = 0
      while node and check_visit(steps) do
        steps = steps + 1
        local res = filter_node(d, node)
        if res == ACCEPT then
          d.current = node
          return wrap(node)
        end
        if res == SKIP then
          local children = children_of(node)
          local child = children[#children]
          if child then
            node = child
          else
            node = prev_sibling_or_ancestor(node, parent)
          end
        else
          node = prev_sibling_or_ancestor(node, parent)
        end
      end
      return NULL
    end, 0)

    methods.nextNode = native('nextNode', function(_, this)
      local d = this.host.data
      local node = children_of(d.current)[1] or next_sibling_or_ancestor(d.current, d.root)
      local steps = 0
      while node and check_visit(steps) do
        steps = steps + 1
        local res = filter_node(d, node)
        if res == ACCEPT then
          d.current = node
          return wrap(node)
        end
        if res == SKIP then
          local child = children_of(node)[1]
          if child then
            node = child
          else
            node = next_sibling_or_ancestor(node, d.root)
          end
        else
          node = next_sibling_or_ancestor(node, d.root)
        end
      end
      return NULL
    end, 0)

    methods.previousNode = native('previousNode', function(_, this)
      local d = this.host.data
      local current = d.current
      if current == d.root then
        return NULL
      end
      local rroot = d.root
      if not is_ancestor(rroot, current) then
        return NULL
      end
      local last = nil
      local steps = 0
      local res = filter_node(d, rroot)
      if res == REJECT then
        return NULL
      end
      if res == ACCEPT then
        last = rroot
      end
      local node = children_of(rroot)[1]
      while node and check_visit(steps) do
        if node == current then
          if last then
            d.current = last
            return wrap(last)
          end
          return NULL
        end
        steps = steps + 1
        local r = filter_node(d, node)
        if r == ACCEPT then
          last = node
        end
        if r == REJECT then
          node = next_sibling_or_ancestor(node, rroot)
        else
          local child = children_of(node)[1]
          if child then
            node = child
          else
            node = next_sibling_or_ancestor(node, rroot)
          end
        end
      end
      return NULL
    end, 0)

    local obj = host_with_get('TreeWalker', data, function(d, key)
      if key == 'root' then
        return wrap(d.root)
      elseif key == 'whatToShow' then
        return d.what
      elseif key == 'filter' then
        if d.raw_filter == nil then
          return NULL
        end
        return d.raw_filter
      elseif key == 'currentNode' then
        return wrap(d.current)
      elseif methods[key] then
        return methods[key]
      end
      return NOTFOUND
    end)
    obj.host.set = function(_, key, val)
      if key == 'currentNode' then
        local node = node_of(val)
        if node then
          obj.host.data.current = node
        end
        return true
      end
      return false
    end
    return obj
  end

  local function compare_boundaries(c1, o1, c2, o2)
    if c1 == c2 then
      if o1 < o2 then
        return -1
      elseif o1 > o2 then
        return 1
      end
      return 0
    end
    local p1, p2 = {}, {}
    local cur, guard = c1, 0
    while cur and guard <= MAX_DEPTH do
      p1[#p1 + 1] = cur
      cur = cur.parent
      guard = guard + 1
    end
    cur, guard = c2, 0
    while cur and guard <= MAX_DEPTH do
      p2[#p2 + 1] = cur
      cur = cur.parent
      guard = guard + 1
    end
    local n1, n2 = #p1, #p2
    local i = 1
    while i <= n1 and i <= n2 and p1[n1 - i + 1] == p2[n2 - i + 1] do
      i = i + 1
    end
    local common = i - 1
    if common == 0 then
      return 0
    end
    if common == n1 then
      local child = p2[n2 - common]
      local idx = index_in_parent(child)
      if not idx then
        return 0
      end
      if o1 < idx then
        return -1
      end
      return 1
    elseif common == n2 then
      local child = p1[n1 - common]
      local idx = index_in_parent(child)
      if not idx then
        return 0
      end
      if o2 < idx then
        return 1
      end
      return -1
    end
    local parent = p1[n1 - common + 1]
    local child1 = p1[n1 - common]
    local child2 = p2[n2 - common]
    local i1 = index_in_parent(child1)
    local i2 = index_in_parent(child2)
    local _ = parent
    if not i1 or not i2 then
      return 0
    end
    if i1 < i2 then
      return -1
    end
    return 1
  end

  local function validate_point(node, offset)
    if not node or node.type == 'attr' then
      fail_dom('INVALID_NODE_TYPE_ERR', 24, 'invalid node type')
    end
    local allowed = node.type == 'document'
      or node.type == 'fragment'
      or node.type == 'element'
      or node.type == 'text'
      or node.type == 'comment'
      or node.type == 'doctype'
    if not allowed then
      fail_dom('INVALID_NODE_TYPE_ERR', 24, 'invalid node type')
    end
    local off = math.floor(tonumber(offset) or 0)
    if off < 0 or off > node_length(node) then
      fail_dom('INDEX_SIZE_ERR', 1, 'offset is out of range')
    end
    return off
  end

  local function register_range(data)
    local doc = data.doc or env.doc
    local set = active_ranges[doc]
    if not set then
      set = setmetatable({}, { __mode = 'k' })
      active_ranges[doc] = set
    end
    set[data] = true
  end

  local function range_get(data, key)
    if key == 'startContainer' then
      return wrap(data.start_container)
    elseif key == 'endContainer' then
      return wrap(data.end_container)
    elseif key == 'startOffset' then
      return data.start_offset
    elseif key == 'endOffset' then
      return data.end_offset
    elseif key == 'collapsed' then
      return data.start_container == data.end_container and data.start_offset == data.end_offset
    elseif key == 'commonAncestorContainer' then
      local p1, p2 = {}, {}
      local cur, guard = data.start_container, 0
      while cur and guard <= MAX_DEPTH do
        p1[#p1 + 1] = cur
        cur = cur.parent
        guard = guard + 1
      end
      cur, guard = data.end_container, 0
      while cur and guard <= MAX_DEPTH do
        p2[#p2 + 1] = cur
        cur = cur.parent
        guard = guard + 1
      end
      local result = data.start_container
      local n1, n2 = #p1, #p2
      local i = 1
      while i <= n1 and i <= n2 and p1[n1 - i + 1] == p2[n2 - i + 1] do
        result = p1[n1 - i + 1]
        i = i + 1
      end
      return wrap(result)
    elseif RANGE_CONST[key] ~= nil then
      return RANGE_CONST[key]
    end
    return NOTFOUND
  end

  local function set_start(data, node, offset)
    offset = validate_point(node, offset)
    data.start_container = node
    data.start_offset = offset
    if
      compare_boundaries(data.start_container, data.start_offset, data.end_container, data.end_offset) > 0
    then
      data.end_container = data.start_container
      data.end_offset = data.start_offset
    end
    return UNDEF
  end

  local function set_end(data, node, offset)
    offset = validate_point(node, offset)
    data.end_container = node
    data.end_offset = offset
    if
      compare_boundaries(data.start_container, data.start_offset, data.end_container, data.end_offset) > 0
    then
      data.start_container = data.end_container
      data.start_offset = data.end_offset
    end
    return UNDEF
  end

  local function require_parent(node)
    if not node or node.type == 'document' then
      fail_dom('INVALID_NODE_TYPE_ERR', 24, 'invalid node type')
    end
    local parent = node.parent
    local idx = index_in_parent(node)
    if not parent or not idx then
      fail_dom('INVALID_NODE_TYPE_ERR', 24, 'node has no parent')
    end
    return parent, idx
  end

  local function set_start_before(data, node)
    local parent, idx = require_parent(node)
    return set_start(data, parent, idx - 1)
  end

  local function set_start_after(data, node)
    local parent, idx = require_parent(node)
    return set_start(data, parent, idx)
  end

  local function set_end_before(data, node)
    local parent, idx = require_parent(node)
    return set_end(data, parent, idx - 1)
  end

  local function set_end_after(data, node)
    local parent, idx = require_parent(node)
    return set_end(data, parent, idx)
  end

  local function select_node_contents(data, node)
    validate_point(node, 0)
    data.start_container = node
    data.start_offset = 0
    data.end_container = node
    data.end_offset = node_length(node)
    return UNDEF
  end

  local function select_node(data, node)
    local parent, idx = require_parent(node)
    data.end_container = parent
    data.end_offset = idx
    data.start_container = parent
    data.start_offset = idx - 1
    return UNDEF
  end

  local function make_range(docnode)
    local data = {
      doc = docnode or env.doc,
      start_container = docnode or env.doc,
      start_offset = 0,
      end_container = docnode or env.doc,
      end_offset = 0,
    }
    register_range(data)
    local obj = host_with_get('Range', data, function(d, key)
      if
        key == 'startContainer'
        or key == 'endContainer'
        or key == 'startOffset'
        or key == 'endOffset'
        or key == 'collapsed'
        or key == 'commonAncestorContainer'
        or RANGE_CONST[key] ~= nil
      then
        return range_get(d, key)
      end
      return NOTFOUND
    end)
    return obj, data
  end

  local function range_common_ancestor(data)
    local p1, p2 = {}, {}
    local cur, guard = data.start_container, 0
    while cur and guard <= MAX_DEPTH do
      p1[#p1 + 1] = cur
      cur = cur.parent
      guard = guard + 1
    end
    cur, guard = data.end_container, 0
    while cur and guard <= MAX_DEPTH do
      p2[#p2 + 1] = cur
      cur = cur.parent
      guard = guard + 1
    end
    local result = data.start_container
    local n1, n2 = #p1, #p2
    local i = 1
    while i <= n1 and i <= n2 and p1[n1 - i + 1] == p2[n2 - i + 1] do
      result = p1[n1 - i + 1]
      i = i + 1
    end
    return result
  end

  local function range_to_string(data)
    if
      compare_boundaries(data.start_container, data.start_offset, data.end_container, data.end_offset) >= 0
    then
      return ''
    end
    local sc, so, ec, eo = data.start_container, data.start_offset, data.end_container, data.end_offset
    if sc == ec and sc.type == 'comment' then
      return ''
    end
    if sc == ec and sc.type == 'text' then
      return (sc.data or ''):sub(so + 1, eo)
    end
    local out, len = {}, 0
    local walk_node
    local function append(s)
      if not s or s == '' or len >= MAX_TEXT then
        return
      end
      s = s:sub(1, MAX_TEXT - len)
      out[#out + 1] = s
      len = len + #s
    end
    local function walk_children(container, depth)
      if depth > MAX_DEPTH or len >= MAX_TEXT then
        return
      end
      local children = children_of(container)
      for idx0 = 0, #children - 1 do
        if len >= MAX_TEXT then
          break
        end
        local child = children[idx0 + 1]
        local after_gt_start = compare_boundaries(container, idx0 + 1, sc, so) > 0
        local before_lt_end = compare_boundaries(container, idx0, ec, eo) < 0
        if after_gt_start and before_lt_end then
          local before_ge_start = compare_boundaries(container, idx0, sc, so) >= 0
          local after_le_end = compare_boundaries(container, idx0 + 1, ec, eo) <= 0
          if before_ge_start and after_le_end then
            append(env.text_of(child))
          else
            walk_node(child, depth + 1)
          end
        end
      end
    end
    walk_node = function(node, depth)
      if depth > MAX_DEPTH or len >= MAX_TEXT then
        return
      end
      if node.type == 'text' then
        local s = node.data or ''
        local from, to = 1, #s
        if node == sc then
          from = math.max(1, so + 1)
        end
        if node == ec then
          to = math.min(#s, eo)
        end
        if to >= from then
          append(s:sub(from, to))
        end
      elseif node.type == 'element' or node.type == 'document' or node.type == 'fragment' then
        walk_children(node, depth + 1)
      end
    end
    local ca = range_common_ancestor(data)
    if ca.type == 'text' then
      return ''
    end
    walk_children(ca, 0)
    return table.concat(out)
  end

  local function detach_raw(node)
    local p = node.parent
    if not p then
      return
    end
    local children = children_of(p)
    for i = 1, #children do
      if children[i] == node then
        table.remove(children, i)
        break
      end
    end
    node.parent = nil
  end

  local function insert_raw(parent, node, at)
    local cur, guard = parent, 0
    while cur and guard <= MAX_DEPTH do
      if cur == node then
        fail_dom('HIERARCHY_REQUEST_ERR', 3, 'cannot insert an ancestor into itself')
      end
      cur = cur.parent
      guard = guard + 1
    end
    if node.type == 'document' then
      fail_dom('HIERARCHY_REQUEST_ERR', 3, 'cannot insert a document')
    end
    if parent.type == 'document' and node.type == 'element' then
      for _, c in ipairs(children_of(parent)) do
        if c.type == 'element' then
          fail_dom('HIERARCHY_REQUEST_ERR', 3, 'document already has an element child')
        end
      end
    end
    if node.type == 'fragment' then
      local move = {}
      for i, c in ipairs(children_of(node)) do
        move[i] = c
      end
      node.children = {}
      local pos = at
      for _, c in ipairs(move) do
        c.parent = nil
        insert_raw(parent, c, pos)
        if pos then
          pos = pos + 1
        end
      end
      return
    end
    detach_raw(node)
    node.parent = parent
    node.owner_doc = node.owner_doc or parent.owner_doc or (parent.type == 'document' and parent or env.doc)
    table.insert(parent.children, at or (#parent.children + 1), node)
    mark_dirty()
  end

  local function shallow_clone(node)
    return env.clone_node(node, false)
  end

  local function deep_clone(node)
    return env.clone_node(node, true)
  end

  local function create_fragment(data)
    local frag = env.new_node('fragment')
    frag.owner_doc = data.doc or env.doc
    return frag
  end

  local function process_range(data, mode, out_parent, depth, steps)
    depth = depth or 0
    steps = steps or { n = 0 }
    if depth > MAX_DEPTH or steps.n > MAX_VISITS then
      return
    end
    local sc, so, ec, eo = data.start_container, data.start_offset, data.end_container, data.end_offset
    if sc == ec then
      local node = sc
      if node.type == 'text' or node.type == 'comment' then
        local s = node.data or ''
        if eo > so and (node.type == 'text' or mode ~= 'delete') then
          local piece = s:sub(so + 1, eo)
          if mode == 'extract' or mode == 'delete' then
            node.data = s:sub(1, so) .. s:sub(eo + 1)
          end
          if out_parent and piece ~= '' then
            local c = env.new_node(node.type)
            c.data = piece
            c.owner_doc = node.owner_doc
            env.append_child(out_parent, c)
          end
        end
        return
      end
      local children = children_of(node)
      local list = {}
      for i = so + 1, eo do
        if children[i] then
          list[#list + 1] = children[i]
        end
      end
      for _, child in ipairs(list) do
        steps.n = steps.n + 1
        if mode == 'clone' then
          if out_parent then
            env.append_child(out_parent, deep_clone(child))
          end
        elseif mode == 'extract' then
          detach_raw(child)
          if out_parent then
            env.append_child(out_parent, child)
          end
        else
          detach_raw(child)
        end
      end
      if mode ~= 'clone' then
        mark_dirty()
      end
      return
    end
    local ca = range_common_ancestor(data)
    if ca.type == 'text' or ca.type == 'comment' then
      return
    end
    local function process_children(container, parent_out)
      local children = {}
      for i, c in ipairs(children_of(container)) do
        children[i] = c
      end
      for idx0 = 0, #children - 1 do
        if steps.n > MAX_VISITS then
          break
        end
        local child = children[idx0 + 1]
        local after_gt_start = compare_boundaries(container, idx0 + 1, sc, so) > 0
        local before_lt_end = compare_boundaries(container, idx0, ec, eo) < 0
        if after_gt_start and before_lt_end then
          steps.n = steps.n + 1
          local before_ge_start = compare_boundaries(container, idx0, sc, so) >= 0
          local after_le_end = compare_boundaries(container, idx0 + 1, ec, eo) <= 0
          if before_ge_start and after_le_end then
            if mode == 'clone' then
              if parent_out then
                env.append_child(parent_out, deep_clone(child))
              end
            elseif mode == 'extract' then
              detach_raw(child)
              if parent_out then
                env.append_child(parent_out, child)
              end
            else
              detach_raw(child)
            end
          elseif child.type == 'text' then
            local s = child.data or ''
            local from, to = 1, #s
            if child == sc then
              from = math.max(1, so + 1)
            end
            if child == ec then
              to = math.min(#s, eo)
            end
            if to >= from then
              if parent_out then
                local c = env.new_node('text')
                c.data = s:sub(from, to)
                c.owner_doc = child.owner_doc
                env.append_child(parent_out, c)
              end
              if mode == 'extract' or mode == 'delete' then
                child.data = s:sub(1, from - 1) .. s:sub(to + 1)
              end
            end
          elseif child.type == 'comment' then
            local s = child.data or ''
            local from, to = 1, #s
            if child == sc then
              from = math.max(1, so + 1)
            end
            if child == ec then
              to = math.min(#s, eo)
            end
            if to >= from then
              if parent_out and mode ~= 'delete' then
                local c = env.new_node('comment')
                c.data = s:sub(from, to)
                c.owner_doc = child.owner_doc
                env.append_child(parent_out, c)
              end
              if mode == 'extract' or mode == 'delete' then
                child.data = s:sub(1, from - 1) .. s:sub(to + 1)
              end
            end
          elseif child.type == 'element' or child.type == 'document' or child.type == 'fragment' then
            if mode == 'clone' or mode == 'extract' then
              local c = shallow_clone(child)
              process_children(child, c)
              if parent_out then
                env.append_child(parent_out, c)
              end
            else
              process_children(child, nil)
            end
          end
        end
      end
    end
    process_children(ca, out_parent)
    if mode ~= 'clone' then
      mark_dirty()
    end
  end

  local function clone_contents(data)
    local frag = create_fragment(data)
    process_range(data, 'clone', frag)
    return frag
  end

  local function extract_contents(data)
    local frag = create_fragment(data)
    process_range(data, 'extract', frag)
    data.end_container = data.start_container
    data.end_offset = data.start_offset
    return frag
  end

  local function delete_contents(data)
    process_range(data, 'delete', nil)
    data.end_container = data.start_container
    data.end_offset = data.start_offset
    return UNDEF
  end

  local function insert_range_node(data, node)
    if not node or node.type == 'document' then
      fail_dom('HIERARCHY_REQUEST_ERR', 3, 'invalid node for insertion')
    end
    local sc, so = data.start_container, data.start_offset
    if sc.type == 'text' then
      local s = sc.data or ''
      local parent = sc.parent
      if not parent then
        fail_dom('INVALID_STATE_ERR', 11, 'text node has no parent')
      end
      local idx = index_in_parent(sc)
      local right = env.new_node('text')
      right.data = s:sub(so + 1)
      right.owner_doc = sc.owner_doc
      sc.data = s:sub(1, so)
      insert_raw(parent, right, idx + 1)
      local count = node.type == 'fragment' and #children_of(node) or 1
      insert_raw(parent, node, idx + 1)
      data.start_container = parent
      data.start_offset = idx
      data.end_container = parent
      data.end_offset = idx + count
    elseif sc.type == 'comment' then
      local parent = sc.parent
      if not parent then
        fail_dom('INVALID_STATE_ERR', 11, 'comment node has no parent')
      end
      local idx = index_in_parent(sc)
      insert_raw(parent, node, idx)
    else
      insert_raw(sc, node, so + 1)
    end
    mark_dirty()
    return UNDEF
  end

  local function surround_contents(data, new_parent)
    if not new_parent or new_parent.type ~= 'element' then
      fail_dom('INVALID_NODE_TYPE_ERR', 24, 'new parent must be an element')
    end
    if data.start_container.type == 'text' or data.start_container.type == 'comment' then
      if data.start_offset > 0 then
        fail_dom('INVALID_STATE_ERR', 11, 'range partially contains a non-text node')
      end
    end
    if data.end_container.type == 'text' or data.end_container.type == 'comment' then
      if data.end_offset < node_length(data.end_container) then
        fail_dom('INVALID_STATE_ERR', 11, 'range partially contains a non-text node')
      end
    end
    local keep_container, keep_offset = data.start_container, data.start_offset
    local frag = create_fragment(data)
    process_range(data, 'extract', frag)
    local moved = {}
    for _, c in ipairs(frag.children) do
      moved[#moved + 1] = c
    end
    frag.children = {}
    for _, c in ipairs(moved) do
      insert_raw(new_parent, c, nil)
    end
    local parent, at
    if keep_container.type == 'text' or keep_container.type == 'comment' then
      parent = keep_container.parent
      at = parent and index_in_parent(keep_container) or 1
    else
      parent = keep_container
      at = keep_offset + 1
    end
    if not parent then
      fail_dom('INVALID_STATE_ERR', 11, 'range is detached')
    end
    if parent.type == 'document' and new_parent.type == 'element' then
      for _, c in ipairs(children_of(parent)) do
        if c.type == 'element' then
          fail_dom('HIERARCHY_REQUEST_ERR', 3, 'document already has an element child')
        end
      end
    end
    insert_raw(parent, new_parent, at)
    select_node(data, new_parent)
    mark_dirty()
    return UNDEF
  end

  local function method(name, fn, length)
    return native(name, fn, length or 0)
  end

  local function range_methods(data)
    local m = {}
    m.setStart = method('setStart', function(_, _, args)
      return set_start(data, node_of(args[1]), V.to_number(rt, args[2] or 0))
    end, 2)
    m.setEnd = method('setEnd', function(_, _, args)
      return set_end(data, node_of(args[1]), V.to_number(rt, args[2] or 0))
    end, 2)
    m.setStartBefore = method('setStartBefore', function(_, _, args)
      return set_start_before(data, node_of(args[1]))
    end, 1)
    m.setStartAfter = method('setStartAfter', function(_, _, args)
      return set_start_after(data, node_of(args[1]))
    end, 1)
    m.setEndBefore = method('setEndBefore', function(_, _, args)
      return set_end_before(data, node_of(args[1]))
    end, 1)
    m.setEndAfter = method('setEndAfter', function(_, _, args)
      return set_end_after(data, node_of(args[1]))
    end, 1)
    m.selectNode = method('selectNode', function(_, _, args)
      return select_node(data, node_of(args[1]))
    end, 1)
    m.selectNodeContents = method('selectNodeContents', function(_, _, args)
      return select_node_contents(data, node_of(args[1]))
    end, 1)
    m.collapse = method('collapse', function(_, _, args)
      if V.truthy(args[1]) then
        data.end_container = data.start_container
        data.end_offset = data.start_offset
      else
        data.start_container = data.end_container
        data.start_offset = data.end_offset
      end
      return UNDEF
    end, 1)
    m.comparePoint = method('comparePoint', function(_, _, args)
      local node = node_of(args[1])
      local off = validate_point(node, V.to_number(rt, args[2] or 0))
      if compare_boundaries(node, off, data.start_container, data.start_offset) < 0 then
        return -1
      end
      if compare_boundaries(node, off, data.end_container, data.end_offset) > 0 then
        return 1
      end
      return 0
    end, 2)
    m.compareBoundaryPoints = method('compareBoundaryPoints', function(_, _, args)
      local how = math.floor(V.to_number(rt, args[1] or 0))
      local other = args[2]
      local od = other and other.host and other.host.data
      if not od or not od.start_container then
        V.throw(rt, V.type_error(rt, 'parameter is not a Range'))
      end
      local c1, o1, c2, o2
      if how == 0 then
        c1, o1, c2, o2 = data.start_container, data.start_offset, od.start_container, od.start_offset
      elseif how == 1 then
        c1, o1, c2, o2 = data.start_container, data.start_offset, od.end_container, od.end_offset
      elseif how == 2 then
        c1, o1, c2, o2 = data.end_container, data.end_offset, od.start_container, od.start_offset
      elseif how == 3 then
        c1, o1, c2, o2 = data.end_container, data.end_offset, od.end_container, od.end_offset
      else
        fail_dom('NOT_SUPPORTED_ERR', 9, 'invalid compare mode')
      end
      return compare_boundaries(c1, o1, c2, o2)
    end, 2)
    m.cloneRange = method('cloneRange', function()
      local obj, nd = make_range(data.doc)
      nd.start_container, nd.start_offset = data.start_container, data.start_offset
      nd.end_container, nd.end_offset = data.end_container, data.end_offset
      return obj
    end, 0)
    m.cloneContents = method('cloneContents', function()
      return wrap(clone_contents(data))
    end, 0)
    m.extractContents = method('extractContents', function()
      return wrap(extract_contents(data))
    end, 0)
    m.deleteContents = method('deleteContents', function()
      return delete_contents(data)
    end, 0)
    m.insertNode = method('insertNode', function(_, _, args)
      return insert_range_node(data, node_of(args[1]))
    end, 1)
    m.surroundContents = method('surroundContents', function(_, _, args)
      return surround_contents(data, node_of(args[1]))
    end, 1)
    m.createContextualFragment = method('createContextualFragment', function(_, _, args)
      local frag = create_fragment(data)
      if env.parse_fragment then
        env.parse_fragment(V.to_string(rt, args[1] or ''), frag)
      end
      return wrap(frag)
    end, 1)
    m.toString = method('toString', function()
      return range_to_string(data)
    end, 0)
    m.detach = method('detach', function()
      return UNDEF
    end, 0)
    return m
  end

  local function setup_range_object(docnode)
    local obj, data = make_range(docnode)
    local methods = range_methods(data)
    local base_get = obj.host.get
    obj.host.get = function(d, key)
      if methods[key] then
        return methods[key]
      end
      return base_get(d, key)
    end
    return obj
  end

  for name, value in pairs(FILTER_CONST) do
    V.set(rt, rt.global, name, value)
  end
  local NodeFilter = V.new_object(rt, rt.Object_proto, 'NodeFilter')
  for name, value in pairs(FILTER_CONST) do
    V.set(rt, NodeFilter, name, value)
  end
  V.set(rt, rt.global, 'NodeFilter', NodeFilter)

  local Range_proto = V.new_object(rt, rt.Object_proto, 'Range')
  for name, value in pairs(RANGE_CONST) do
    V.set(rt, Range_proto, name, value)
  end
  local Range_fn = native('Range', function()
    local obj = setup_range_object(env.doc)
    obj.proto = Range_proto
    return obj
  end, 0)
  V.set(rt, Range_fn, 'prototype', Range_proto)
  V.set(rt, Range_proto, 'constructor', Range_fn)
  V.set(rt, rt.global, 'Range', Range_fn)

  api.create_node_iterator = function(root, what_arg, filter_arg)
    return create_node_iterator(root, what_arg, filter_arg)
  end
  api.create_tree_walker = function(root, what_arg, filter_arg)
    return create_tree_walker(root, what_arg, filter_arg)
  end
  api.create_range = function(docnode)
    return setup_range_object(docnode)
  end

  api.on_node_removed = function(node, parent, index0)
    for _, set in pairs(active_ranges) do
      for data in pairs(set) do
        local function adjust(container, offset)
          if container == node or is_ancestor(node, container) then
            return parent, index0
          elseif container == parent and offset > index0 then
            return parent, offset - 1
          end
          return container, offset
        end
        data.start_container, data.start_offset = adjust(data.start_container, data.start_offset)
        data.end_container, data.end_offset = adjust(data.end_container, data.end_offset)
        if
          compare_boundaries(data.start_container, data.start_offset, data.end_container, data.end_offset) > 0
        then
          data.end_container, data.end_offset = data.start_container, data.start_offset
        end
      end
    end
  end

  return api
end

return Traversal
