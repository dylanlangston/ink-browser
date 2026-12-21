local Tables = {}

local MAX_DEPTH = 64
local MAX_ROWS = 512

function Tables.install(env)
  local rt, V, fail_dom = env.rt, env.V, env.fail_dom
  local mark_dirty = env.mark_dirty
  local api = {}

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

  local function nearest_table(node)
    local cur, depth = node.parent, 0
    while cur and depth < MAX_DEPTH do
      if cur.type == 'element' and cur.tag == 'table' then
        return cur
      end
      cur = cur.parent
      depth = depth + 1
    end
    return nil
  end

  local function table_rows(table)
    local out = {}
    local function walk(node, depth)
      if depth > MAX_DEPTH then
        return
      end
      for _, c in ipairs(node.children or {}) do
        if c.type == 'element' then
          if c.tag == 'tr' then
            out[#out + 1] = c
            if #out >= MAX_ROWS then
              return
            end
          elseif c.tag ~= 'table' then
            walk(c, depth + 1)
          end
        end
      end
    end
    walk(table, 0)
    return out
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

  local function owner_doc(node)
    return node.owner_doc or (node.type == 'document' and node or env.doc)
  end

  local function new_owned(tag, node)
    local el = env.new_element(tag)
    el.owner_doc = owner_doc(node)
    return el
  end

  local function child_index(parent, child)
    for i, c in ipairs(parent.children or {}) do
      if c == child then
        return i
      end
    end
    return nil
  end

  local function insert_at(parent, child, index)
    child.parent = parent
    child.owner_doc = owner_doc(parent)
    local at = index or (#parent.children + 1)
    if at < 1 then
      at = 1
    end
    if at > #parent.children + 1 then
      at = #parent.children + 1
    end
    table.insert(parent.children, at, child)
    mark_dirty()
    return child
  end

  local function insert_before(parent, ref, child)
    local idx = child_index(parent, ref)
    return insert_at(parent, child, idx or (#parent.children + 1))
  end

  local function create_caption(table)
    local cap = direct_child(table, 'caption')
    if cap then
      return cap
    end
    cap = new_owned('caption', table)
    insert_at(table, cap, 1)
    return cap
  end

  local function create_thead(table)
    local head = direct_child(table, 'thead')
    if head then
      return head
    end
    head = new_owned('thead', table)
    local caption = direct_child(table, 'caption')
    local at = 1
    if caption then
      at = (child_index(table, caption) or 0) + 1
    end
    insert_at(table, head, at)
    return head
  end

  local function create_tfoot(table)
    local foot = direct_child(table, 'tfoot')
    if foot then
      return foot
    end
    foot = new_owned('tfoot', table)
    insert_at(table, foot, #table.children + 1)
    return foot
  end

  local function delete_section(table, tag)
    local hit = direct_child(table, tag)
    if hit then
      env.remove_node(hit)
    end
  end

  local function validate_index(index, min, max)
    if index < min or index > max then
      fail_dom('INDEX_SIZE_ERR', 1, 'index is out of range')
    end
  end

  local function insert_row(node, index)
    if index == nil or index ~= index then
      index = -1
    else
      index = math.floor(index)
    end
    if node.tag == 'table' then
      local rows = table_rows(node)
      validate_index(index, -1, #rows)
      local row = new_owned('tr', node)
      if #rows == 0 or index == -1 or index == #rows then
        local bodies = direct_children(node, 'tbody')
        local body = bodies[#bodies]
        if not body then
          body = new_owned('tbody', node)
          insert_at(node, body, #node.children + 1)
        end
        insert_at(body, row, #body.children + 1)
      else
        local ref = rows[index + 1]
        local parent = ref.parent or node
        local parent_index = child_index(parent, ref)
        if parent_index then
          insert_at(parent, row, parent_index)
        else
          insert_at(node, row, #node.children + 1)
        end
      end
      return row
    end
    local rows = section_rows(node)
    validate_index(index, -1, #rows)
    local row = new_owned('tr', node)
    if index == -1 or index >= #rows then
      insert_at(node, row, #node.children + 1)
    else
      insert_at(node, row, child_index(node, rows[index + 1]))
    end
    return row
  end

  local function delete_row(node, index)
    if index == nil or index ~= index then
      index = -1
    else
      index = math.floor(index)
    end
    local rows = node.tag == 'table' and table_rows(node) or section_rows(node)
    if index == -1 then
      index = #rows - 1
    end
    validate_index(index, 0, #rows - 1)
    local row = rows[index + 1]
    if row then
      env.remove_node(row)
    end
  end

  local function insert_cell(row, index)
    if index == nil or index ~= index then
      index = -1
    else
      index = math.floor(index)
    end
    local cells = row_cells(row)
    validate_index(index, -1, #cells)
    local cell = new_owned('td', row)
    if index == -1 or index >= #cells then
      insert_at(row, cell, #row.children + 1)
    else
      insert_at(row, cell, child_index(row, cells[index + 1]))
    end
    return cell
  end

  local function delete_cell(row, index)
    if index == nil or index ~= index then
      index = -1
    else
      index = math.floor(index)
    end
    local cells = row_cells(row)
    if index == -1 then
      index = #cells - 1
    end
    validate_index(index, 0, #cells - 1)
    local cell = cells[index + 1]
    if cell then
      env.remove_node(cell)
    end
  end

  local function get_span(node, key)
    local n = tonumber(node.attrs[key] or '')
    if n and n >= 1 then
      return math.min(65534, math.floor(n))
    end
    return 1
  end

  local function set_span(node, key, val)
    local n = math.floor(V.to_number(rt, val))
    if n ~= n or n < 1 then
      n = 1
    end
    if n > 65534 then
      n = 65534
    end
    node.attrs[key] = tostring(n)
    mark_dirty()
  end

  api.table_rows = table_rows
  api.section_rows = section_rows
  api.row_cells = row_cells
  api.direct_child = direct_child
  api.direct_children = direct_children
  api.nearest_table = nearest_table
  api.create_caption = create_caption
  api.create_thead = create_thead
  api.create_tfoot = create_tfoot
  api.delete_section = delete_section
  api.insert_row = insert_row
  api.delete_row = delete_row
  api.insert_cell = insert_cell
  api.delete_cell = delete_cell
  api.get_span = get_span
  api.set_span = set_span
  return api
end

return Tables
