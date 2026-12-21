local Forms = {}

local MAX_CONTROLS = 512
local MAX_OPTIONS = 256
local MAX_ENTRIES = 512
local MAX_DEPTH = 128

function Forms.install(env)
  local rt, V, wrap, native, fail_dom = env.rt, env.V, env.wrap, env.native, env.fail_dom
  local mark_dirty = env.mark_dirty
  local UNDEF, NULL = V.UNDEF, V.NULL
  local defaults = setmetatable({}, { __mode = 'k' })
  local validity_cache = setmetatable({}, { __mode = 'k' })
  local api = {}

  local VALID_INPUT = {
    hidden = true,
    text = true,
    search = true,
    tel = true,
    url = true,
    email = true,
    password = true,
    date = true,
    month = true,
    week = true,
    time = true,
    ['datetime-local'] = true,
    number = true,
    range = true,
    color = true,
    checkbox = true,
    radio = true,
    file = true,
    submit = true,
    image = true,
    reset = true,
    button = true,
  }

  local function ndef(node)
    local d = defaults[node]
    if not d then
      d = {}
      defaults[node] = d
    end
    return d
  end

  local function doc_of(node)
    local cur, guard = node, 0
    while cur and guard < MAX_DEPTH do
      if cur.type == 'document' then
        return cur
      end
      cur = cur.parent
      guard = guard + 1
    end
    return node.owner_doc or env.doc
  end

  local function text_of(node)
    return env.text_of(node)
  end

  local function form_owner_of(node)
    if node.attrs and node.attrs.form then
      local doc = doc_of(node)
      local hit = doc and env.find_id(doc, node.attrs.form)
      if hit and hit.tag == 'form' then
        return hit
      end
      return nil
    end
    local cur, guard = node.parent, 0
    while cur and guard < MAX_DEPTH do
      if cur.type == 'element' and cur.tag == 'form' then
        return cur
      end
      cur = cur.parent
      guard = guard + 1
    end
    return nil
  end

  api.form_owner_of = form_owner_of

  local function option_list(select)
    local out = {}
    if not select then
      return out
    end
    local function walk(node, depth)
      if depth > MAX_DEPTH then
        return
      end
      for _, c in ipairs(node.children or {}) do
        if c.type == 'element' then
          if c.tag == 'option' then
            out[#out + 1] = c
            if #out >= MAX_OPTIONS then
              return
            end
          end
          if c.tag == 'optgroup' then
            walk(c, depth + 1)
          end
        end
      end
    end
    walk(select, 0)
    return out
  end

  api.option_list = option_list

  local function option_value(option)
    if option.attrs.value ~= nil then
      return option.attrs.value
    end
    local s = text_of(option):gsub('%s+', ' '):gsub('^%s+', ''):gsub('%s+$', '')
    return s
  end

  api.option_value = option_value

  local function closest_select(node)
    local cur, guard = node.parent, 0
    while cur and guard < MAX_DEPTH do
      if cur.type == 'element' and cur.tag == 'select' then
        return cur
      end
      cur = cur.parent
      guard = guard + 1
    end
    return nil
  end

  local function selected_flags(select)
    local opts = option_list(select)
    local flags, explicit = {}, false
    for i, o in ipairs(opts) do
      flags[i] = o.attrs.selected ~= nil
      if flags[i] then
        explicit = true
      end
    end
    if not explicit and #opts > 0 and select.attrs.multiple == nil and not select.select_cleared then
      flags[1] = true
    end
    return opts, flags
  end

  local function option_selected(option)
    local select = closest_select(option)
    if select then
      local opts, flags = selected_flags(select)
      for i, o in ipairs(opts) do
        if o == option then
          return flags[i]
        end
      end
    end
    return option.attrs.selected ~= nil
  end

  api.option_selected = option_selected

  local function capture_option_default(option)
    local d = ndef(option)
    if not d.sel_init then
      d.sel_init = true
      d.sel_default = option.attrs.selected ~= nil
    end
  end

  local function set_option_selected(option, val)
    capture_option_default(option)
    local on = V.truthy(val)
    local select = closest_select(option)
    if select then
      if on then
        if select.attrs.multiple == nil then
          for _, o in ipairs(option_list(select)) do
            if o ~= option then
              capture_option_default(o)
              o.attrs.selected = nil
            end
          end
        end
        select.select_cleared = false
        option.attrs.selected = ''
      else
        option.attrs.selected = nil
        if select.attrs.multiple == nil then
          select.select_cleared = true
        end
      end
    elseif on then
      option.attrs.selected = ''
    else
      option.attrs.selected = nil
    end
    ndef(option).sel_dirty = true
    mark_dirty()
  end

  api.set_option_selected = set_option_selected

  local function set_default_selected(option, val)
    local on = V.truthy(val)
    local d = ndef(option)
    d.sel_init = true
    d.sel_default = on
    if not d.sel_dirty then
      option.attrs.selected = on and '' or nil
    end
    mark_dirty()
  end

  api.set_default_selected = set_default_selected

  local function option_default_selected(option)
    local d = defaults[option]
    if d and d.sel_init then
      return d.sel_default
    end
    return option.attrs.selected ~= nil
  end

  api.option_default_selected = option_default_selected

  local function select_index(select)
    local opts, flags = selected_flags(select)
    for i = 1, #opts do
      if flags[i] then
        return i - 1
      end
    end
    return -1
  end

  api.select_index = select_index

  local function selected_options(select)
    local opts, flags = selected_flags(select)
    local out = {}
    for i, o in ipairs(opts) do
      if flags[i] then
        out[#out + 1] = o
      end
    end
    return out
  end

  api.selected_options = selected_options

  local function select_value(select)
    local opts = selected_options(select)
    if #opts == 0 then
      return ''
    end
    return option_value(opts[1])
  end

  api.select_value = select_value

  local function set_select_index(select, val)
    local idx = math.floor(V.to_number(rt, val))
    local opts = option_list(select)
    for i, o in ipairs(opts) do
      capture_option_default(o)
      if i - 1 == idx then
        o.attrs.selected = ''
      else
        o.attrs.selected = nil
      end
      ndef(o).sel_dirty = true
    end
    select.select_cleared = idx < 0 or idx >= #opts
    mark_dirty()
  end

  api.set_select_index = set_select_index

  local function set_select_value(select, val)
    local want = V.to_string(rt, val)
    local opts = option_list(select)
    local hit
    for _, o in ipairs(opts) do
      if option_value(o) == want then
        hit = o
        break
      end
    end
    for i, o in ipairs(opts) do
      capture_option_default(o)
      if o == hit then
        o.attrs.selected = ''
      else
        o.attrs.selected = nil
      end
      ndef(o).sel_dirty = true
    end
    select.select_cleared = hit == nil
    mark_dirty()
  end

  local function input_type(node)
    if node.tag == 'input' then
      local t = tostring(node.attrs.type or 'text'):lower()
      if not VALID_INPUT[t] then
        return 'text'
      end
      return t
    elseif node.tag == 'button' then
      local t = tostring(node.attrs.type or 'submit'):lower()
      if t ~= 'button' and t ~= 'reset' and t ~= 'submit' then
        return 'submit'
      end
      return t
    elseif node.tag == 'select' then
      return node.attrs.multiple ~= nil and 'select-multiple' or 'select-one'
    elseif node.tag == 'textarea' then
      return 'textarea'
    end
    return tostring(node.attrs.type or ''):lower()
  end

  api.input_type = input_type

  local function get_value(node)
    if node.tag == 'select' then
      return select_value(node)
    elseif node.tag == 'textarea' then
      if node.value_state ~= nil then
        return node.value_state
      end
      return text_of(node)
    elseif node.tag == 'option' then
      if node.attrs.value ~= nil then
        return node.attrs.value
      end
      return text_of(node)
    end
    if node.value_state ~= nil then
      return node.value_state
    end
    if node.attrs.value ~= nil then
      return node.attrs.value
    end
    return ''
  end

  api.get_value = get_value

  local function set_value(node, val)
    if node.tag == 'select' then
      set_select_value(node, val)
      return true
    end
    node.value_state = V.to_string(rt, val)
    mark_dirty()
    return true
  end

  api.set_value = set_value

  local function checked(node)
    return node.attrs.checked ~= nil
  end

  api.checked = checked

  local function radio_group(node)
    local form = form_owner_of(node)
    local name = node.attrs.name
    if name == nil or name == '' then
      return { node }
    end
    local root = form or doc_of(node) or node
    local out = {}
    local function walk(n, depth)
      if depth > MAX_DEPTH then
        return
      end
      for _, c in ipairs(n.children or {}) do
        if c.type == 'element' then
          if
            c.tag == 'input'
            and tostring(c.attrs.type or ''):lower() == 'radio'
            and c.attrs.name == name
            and form_owner_of(c) == form
          then
            out[#out + 1] = c
            if #out >= MAX_OPTIONS then
              return
            end
          end
          walk(c, depth + 1)
        end
      end
    end
    if root.type == 'document' or root.tag == 'form' then
      walk(root, 0)
    else
      out[1] = node
    end
    local seen, uniq = {}, {}
    for _, n in ipairs(out) do
      if not seen[n] then
        seen[n] = true
        uniq[#uniq + 1] = n
      end
    end
    if #uniq == 0 then
      uniq[1] = node
    end
    return uniq
  end

  local function set_checked(node, val)
    local d = ndef(node)
    if not d.checked_init then
      d.checked_init = true
      d.checked_default = node.attrs.checked ~= nil
    end
    local on = V.truthy(val)
    if on and node.tag == 'input' and tostring(node.attrs.type or ''):lower() == 'radio' then
      for _, other in ipairs(radio_group(node)) do
        if other ~= node then
          local od = ndef(other)
          if not od.checked_init then
            od.checked_init = true
            od.checked_default = other.attrs.checked ~= nil
          end
          other.attrs.checked = nil
          od.checked_dirty = true
        end
      end
    end
    if on then
      node.attrs.checked = ''
    else
      node.attrs.checked = nil
    end
    d.checked_dirty = true
    mark_dirty()
  end

  api.set_checked = set_checked

  local function set_default_checked(node, val)
    local on = V.truthy(val)
    local d = ndef(node)
    d.checked_init = true
    d.checked_default = on
    if not d.checked_dirty then
      node.attrs.checked = on and '' or nil
    end
    mark_dirty()
  end

  api.set_default_checked = set_default_checked

  local function default_checked(node)
    local d = defaults[node]
    if d and d.checked_init then
      return d.checked_default
    end
    return node.attrs.checked ~= nil
  end

  api.default_checked = default_checked

  local function is_disabled(node)
    local cur, guard = node, 0
    while cur and guard < MAX_DEPTH do
      if cur.type == 'element' and cur.attrs.disabled ~= nil then
        return true
      end
      if cur.tag == 'form' then
        break
      end
      cur = cur.parent
      guard = guard + 1
    end
    return false
  end

  local function will_validate(node)
    if node.tag == 'input' then
      local t = input_type(node)
      if t == 'hidden' or t == 'reset' or t == 'button' then
        return false
      end
    elseif node.tag ~= 'select' and node.tag ~= 'textarea' and node.tag ~= 'button' then
      return false
    end
    return not is_disabled(node)
  end

  api.will_validate = will_validate

  local function text_length(s)
    if utf8 and utf8.len then
      local ok, n = pcall(utf8.len, s)
      if ok and n then
        return n
      end
    end
    return #s
  end

  local function trim(s)
    return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', ''))
  end

  local function valid_number(s)
    s = trim(s)
    if s:match('^[+-]?%d+%.?%d*$') or s:match('^[+-]?%.%d+$') then
      return true
    end
    return s:match('^[+-]?%d+%.?%d*[eE][+-]?%d+$') ~= nil or s:match('^[+-]?%.%d+[eE][+-]?%d+$') ~= nil
  end

  local function valid_email_one(part)
    part = trim(part)
    if part == '' then
      return false
    end
    local user, host = part:match('^([^%s@]+)@([^%s@]+)$')
    if not user or host == '' or host:sub(1, 1) == '.' or host:sub(-1) == '.' or host:find('..', 1, true) then
      return false
    end
    return true
  end

  local function valid_email(s, multiple)
    if not multiple then
      if s:find(',', 1, true) then
        return false
      end
      return valid_email_one(s)
    end
    local count = 0
    local start = 1
    while start <= #s + 1 do
      local comma = s:find(',', start, true)
      local part = s:sub(start, comma and comma - 1 or #s)
      if not valid_email_one(part) then
        return false
      end
      count = count + 1
      if count > 16 or not comma then
        break
      end
      start = comma + 1
    end
    return true
  end

  local function valid_url(s)
    s = trim(s)
    if s:find('%s') then
      return false
    end
    local scheme, rest = s:match('^(%a[%w+.-]*):(.*)$')
    if not scheme or rest == '' then
      return false
    end
    if rest:sub(1, 2) == '//' then
      local host = rest:sub(3):match('^([^/?#]+)')
      return host ~= nil and host ~= ''
    end
    return scheme:lower() == 'mailto'
  end

  local function convert_pattern_branch(pat)
    local out, i, n = {}, 1, #pat
    local function push_atom(atom)
      out[#out + 1] = atom
    end
    while i <= n do
      local c = pat:sub(i, i)
      if c == '\\' then
        local e = pat:sub(i + 1, i + 1)
        i = i + 2
        if e == 'n' then
          push_atom('\n')
        elseif e == 't' then
          push_atom('\t')
        elseif e == 'r' then
          push_atom('\r')
        elseif e == '' or e == 'b' or e == 'B' or e:match('%d') then
          return nil
        else
          push_atom('%' .. e)
        end
      elseif c == '[' then
        local close = pat:find(']', i + 1, true)
        if not close then
          return nil
        end
        local body = pat:sub(i + 1, close - 1)
        if body:sub(1, 1) == '^' then
          body = '^' .. body:sub(2)
        end
        body = body:gsub('\\d', '0-9'):gsub('\\w', 'A-Za-z0-9_'):gsub('\\s', ' \t\r\n')
        push_atom('[' .. body .. ']')
        i = close + 1
      elseif c == '(' then
        if pat:sub(i + 1, i + 2) == '?:' then
          i = i + 2
        end
        push_atom('(')
        i = i + 1
      elseif c == ')' then
        push_atom(')')
        i = i + 1
      elseif c == '{' then
        local close = pat:find('}', i + 1, true)
        if not close then
          return nil
        end
        local spec = pat:sub(i + 1, close - 1)
        local min, max = spec:match('^(%d+)$'), nil
        local unbounded = false
        if min then
          max = min
        else
          min, max = spec:match('^(%d+),$')
          if min then
            max = nil
            unbounded = true
          else
            min, max = spec:match('^(%d+),(%d+)$')
          end
        end
        if not min or tonumber(min) > 32 then
          return nil
        end
        local lo, hi = tonumber(min), max and math.min(32, tonumber(max)) or tonumber(min)
        local atom = table.remove(out)
        if not atom or atom:sub(1, 1) == '(' then
          return nil
        end
        for _ = 1, lo do
          out[#out + 1] = atom
        end
        if unbounded then
          out[#out + 1] = atom .. '*'
        else
          for _ = lo + 1, hi do
            out[#out + 1] = atom .. '?'
          end
        end
        i = close + 1
      elseif c == '|' then
        return nil
      elseif c == '^' or c == '$' then
        i = i + 1
      elseif c == '-' then
        push_atom('%-')
        i = i + 1
      elseif c == '?' or c == '*' or c == '+' or c == '.' then
        push_atom(c)
        i = i + 1
      else
        if c:match('[%(%)%[%]%%%.%^%$%*%+%-%?]') then
          push_atom('%' .. c)
        else
          push_atom(c)
        end
        i = i + 1
      end
      if #out > 512 then
        return nil
      end
    end
    return table.concat(out)
  end

  local function pattern_matches(pattern, value)
    pattern = tostring(pattern or '')
    if pattern == '' then
      return true
    end
    local branches, start, depth, quote = {}, 1, 0, nil
    for i = 1, #pattern do
      local c = pattern:sub(i, i)
      if quote then
        if c == quote and pattern:sub(i - 1, i - 1) ~= '\\' then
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
      elseif c == '|' and depth == 0 then
        branches[#branches + 1] = pattern:sub(start, i - 1)
        start = i + 1
      end
    end
    branches[#branches + 1] = pattern:sub(start)
    for _, branch in ipairs(branches) do
      local lua = convert_pattern_branch(branch)
      if lua then
        local ok, a, b = pcall(string.find, value, '^' .. lua .. '$')
        if ok and a ~= nil and b ~= nil then
          return true
        end
      end
    end
    return false
  end

  local function validity_flags(node)
    local flags = {
      valueMissing = false,
      typeMismatch = false,
      patternMismatch = false,
      tooLong = false,
      tooShort = false,
      rangeUnderflow = false,
      rangeOverflow = false,
      stepMismatch = false,
      badInput = false,
      customError = false,
      valid = true,
    }
    local d = defaults[node]
    local custom = node.custom_validity
    if custom and custom ~= '' then
      flags.customError = true
    end
    local barred = not will_validate(node)
    if not barred then
      if node.tag == 'input' then
        local t = input_type(node)
        local value = get_value(node)
        local required = node.attrs.required ~= nil
        if t == 'checkbox' then
          if required and not checked(node) then
            flags.valueMissing = true
          end
        elseif t == 'radio' then
          if required then
            local any = false
            for _, other in ipairs(radio_group(node)) do
              if checked(other) then
                any = true
                break
              end
            end
            if not any then
              flags.valueMissing = true
            end
          end
        elseif t == 'number' or t == 'range' then
          if required and value == '' then
            flags.valueMissing = true
          elseif value ~= '' then
            if not valid_number(value) then
              flags.badInput = true
            else
              local n = tonumber(trim(value))
              if n then
                local min = tonumber(trim(node.attrs.min or ''))
                local max = tonumber(trim(node.attrs.max or ''))
                if min and n < min then
                  flags.rangeUnderflow = true
                end
                if max and n > max then
                  flags.rangeOverflow = true
                end
                local step = node.attrs.step
                if step and step ~= 'any' and valid_number(step) then
                  local sv = tonumber(trim(step))
                  if sv and sv > 0 then
                    local base = min or 0
                    local q = (n - base) / sv
                    if math.abs(q - math.floor(q + 0.5)) > 1e-7 then
                      flags.stepMismatch = true
                    end
                  end
                end
              end
            end
          end
        else
          if required and value == '' then
            flags.valueMissing = true
          elseif value ~= '' then
            if
              (t == 'email' and not valid_email(value, node.attrs.multiple ~= nil))
              or (t == 'url' and not valid_url(value))
            then
              flags.typeMismatch = true
            end
            if
              node.attrs.pattern
              and (t == 'text' or t == 'search' or t == 'tel' or t == 'url' or t == 'email' or t == 'password')
              and not pattern_matches(node.attrs.pattern, value)
            then
              flags.patternMismatch = true
            end
          end
        end
        if t ~= 'checkbox' and t ~= 'radio' and t ~= 'number' and t ~= 'range' and t ~= 'file' then
          if value ~= '' then
            local len = text_length(value)
            local minlen = tonumber(node.attrs.minlength or '')
            local maxlen = tonumber(node.attrs.maxlength or '')
            if minlen and minlen > 0 and len < minlen then
              flags.tooShort = true
            end
            if maxlen and maxlen >= 0 and len > maxlen then
              flags.tooLong = true
            end
          end
        end
      elseif node.tag == 'textarea' then
        local value = get_value(node)
        if node.attrs.required ~= nil and value == '' then
          flags.valueMissing = true
        end
        if value ~= '' then
          local len = text_length(value)
          local minlen = tonumber(node.attrs.minlength or '')
          local maxlen = tonumber(node.attrs.maxlength or '')
          if minlen and minlen > 0 and len < minlen then
            flags.tooShort = true
          end
          if maxlen and maxlen >= 0 and len > maxlen then
            flags.tooLong = true
          end
        end
      elseif node.tag == 'select' then
        local opts = selected_options(node)
        if node.attrs.required ~= nil then
          if #opts == 0 or (#opts == 1 and option_value(opts[1]) == '' and node.attrs.multiple == nil) then
            flags.valueMissing = true
          end
        end
      end
    end
    local any = flags.valueMissing
      or flags.typeMismatch
      or flags.patternMismatch
      or flags.tooLong
      or flags.tooShort
      or flags.rangeUnderflow
      or flags.rangeOverflow
      or flags.stepMismatch
      or flags.badInput
      or flags.customError
    flags.valid = barred and true or not any
    local _ = d
    return flags
  end

  api.validity_flags = validity_flags

  local function fire(node, kind, bubbles, cancelable)
    local ev = env.events.make_event(kind)
    V.set(rt, ev, 'bubbles', bubbles)
    V.set(rt, ev, 'cancelable', cancelable)
    env.events.dispatch(node, ev, kind)
    return ev
  end

  local function validity_object(node)
    local hit = validity_cache[node]
    if hit then
      return hit
    end
    local obj = V.new_host(rt, 'ValidityState', { node = node }, nil, nil)
    obj.host.get = function(_, key)
      local flags = validity_flags(node)
      if flags[key] ~= nil then
        return flags[key]
      end
      return UNDEF
    end
    validity_cache[node] = obj
    return obj
  end

  api.validity_object = validity_object

  local function validation_message(node)
    local flags = validity_flags(node)
    if flags.customError and node.custom_validity and node.custom_validity ~= '' then
      return node.custom_validity
    end
    if flags.valueMissing then
      return 'Please fill out this field.'
    elseif flags.typeMismatch then
      return 'Please enter a valid value.'
    elseif flags.patternMismatch then
      return 'Please match the requested format.'
    elseif flags.tooShort then
      return 'Please lengthen this text.'
    elseif flags.tooLong then
      return 'Please shorten this text.'
    elseif flags.rangeUnderflow or flags.rangeOverflow then
      return 'Value out of range.'
    elseif flags.stepMismatch then
      return 'Please enter a valid value.'
    elseif flags.badInput then
      return 'Please enter a number.'
    end
    return ''
  end

  api.validation_message = validation_message

  local function check_validity(node)
    if node.tag == 'form' then
      return api.form_check_validity(node)
    end
    local flags = validity_flags(node)
    if not flags.valid then
      fire(node, 'invalid', false, true)
      return false
    end
    return true
  end

  api.check_validity = check_validity

  local function form_controls(form)
    local out = {}
    local seen = {}
    local function add(n)
      if #out >= MAX_CONTROLS or seen[n] then
        return
      end
      if n.tag == 'input' or n.tag == 'select' or n.tag == 'textarea' or n.tag == 'button' then
        if form_owner_of(n) == form then
          seen[n] = true
          out[#out + 1] = n
        end
      end
    end
    local function walk(n, depth)
      if depth > MAX_DEPTH or #out >= MAX_CONTROLS then
        return
      end
      for _, c in ipairs(n.children or {}) do
        if c.type == 'element' then
          add(c)
          walk(c, depth + 1)
        end
      end
    end
    walk(form, 0)
    local fid = form.attrs.id
    if fid and fid ~= '' and #out < MAX_CONTROLS then
      local doc = doc_of(form)
      local function scan(n, depth)
        if depth > MAX_DEPTH or #out >= MAX_CONTROLS then
          return
        end
        for _, c in ipairs(n.children or {}) do
          if c.type == 'element' then
            if c.attrs.form == fid then
              add(c)
            end
            scan(c, depth + 1)
          end
        end
      end
      if doc then
        scan(doc, 0)
      end
    end
    return out
  end

  api.form_controls = form_controls

  local function form_check_validity(form)
    local ok = true
    for _, control in ipairs(form_controls(form)) do
      if will_validate(control) then
        local flags = validity_flags(control)
        if not flags.valid then
          ok = false
          fire(control, 'invalid', false, true)
        end
      end
    end
    return ok
  end

  api.form_check_validity = form_check_validity

  local function collect_entries(form, submitter)
    local entries = {}
    if not form then
      return entries
    end
    local function add(name, value)
      if name and name ~= '' and #entries < MAX_ENTRIES then
        entries[#entries + 1] = { name = name, value = value }
      end
    end
    for _, control in ipairs(form_controls(form)) do
      if not is_disabled(control) then
        local name = control.attrs.name
        if name and name ~= '' then
          if control.tag == 'input' then
            local t = input_type(control)
            if t == 'checkbox' or t == 'radio' then
              if checked(control) then
                add(name, control.attrs.value ~= nil and control.attrs.value or 'on')
              end
            elseif t == 'submit' or t == 'image' then
              if submitter == control then
                add(name, control.attrs.value ~= nil and control.attrs.value or '')
              end
            elseif t ~= 'button' and t ~= 'reset' and t ~= 'file' then
              add(name, get_value(control))
            end
          elseif control.tag == 'select' then
            local selected = selected_options(control)
            if control.attrs.multiple ~= nil then
              for _, o in ipairs(selected) do
                add(name, option_value(o))
              end
            elseif #selected > 0 then
              add(name, option_value(selected[1]))
            end
          elseif control.tag == 'textarea' then
            add(name, get_value(control))
          end
        end
      end
    end
    return entries
  end

  api.collect_entries = collect_entries

  local function form_action(node)
    local v = node.attrs.formaction
    if v == nil or v == '' then
      return ''
    end
    local doc = doc_of(node)
    local base = doc and doc.base or ''
    return env.URL.resolve(base, v)
  end

  api.form_action = form_action

  local function form_method(node, fallback)
    local v = node.attrs.formmethod or node.attrs.method
    if v == nil or v == '' then
      return fallback
    end
    v = tostring(v):lower()
    if v ~= 'get' and v ~= 'post' then
      return fallback
    end
    return v
  end

  api.form_method = form_method

  local function request_submit(form, submitter)
    if submitter then
      local ok_tag = submitter.tag == 'button' or submitter.tag == 'input'
      if not ok_tag then
        V.throw(rt, V.type_error(rt, 'submitter is not a submit button'))
      end
    end
    local novalidate = form.attrs.novalidate ~= nil or (submitter and submitter.attrs.formnovalidate ~= nil)
    if not novalidate and not form_check_validity(form) then
      return UNDEF
    end
    local ev = env.events.make_event('submit')
    V.set(rt, ev, 'bubbles', true)
    V.set(rt, ev, 'cancelable', true)
    if submitter then
      V.set(rt, ev, 'submitter', wrap(submitter))
    end
    env.events.dispatch(form, ev, 'submit')
    return UNDEF
  end

  api.request_submit = request_submit

  local function reset_form(form)
    local ev = env.events.make_event('reset')
    V.set(rt, ev, 'bubbles', true)
    V.set(rt, ev, 'cancelable', true)
    env.events.dispatch(form, ev, 'reset')
    if V.truthy(V.get(rt, ev, 'defaultPrevented')) then
      return UNDEF
    end
    for _, control in ipairs(form_controls(form)) do
      control.value_state = nil
      local d = defaults[control]
      if d then
        if d.checked_init then
          control.attrs.checked = d.checked_default and '' or nil
          d.checked_dirty = false
        end
      end
      if control.tag == 'select' then
        control.select_cleared = false
        for _, o in ipairs(option_list(control)) do
          local od = defaults[o]
          if od and od.sel_init then
            o.attrs.selected = od.sel_default and '' or nil
            od.sel_dirty = false
          end
        end
      end
    end
    mark_dirty()
    return UNDEF
  end

  api.reset_form = reset_form

  local function install_form_data()
    local fd_proto = V.new_object(rt, rt.Object_proto, 'FormData')
    local methods = {}
    local function entries_of(this)
      return this.host.data.entries
    end
    methods.append = native('append', function(_, this, args)
      local entries = entries_of(this)
      if #entries < MAX_ENTRIES then
        entries[#entries + 1] = { name = V.to_string(rt, args[1]), value = V.to_string(rt, args[2]) }
      end
      return UNDEF
    end, 2)
    methods.set = native('set', function(_, this, args)
      local name = V.to_string(rt, args[1])
      local value = V.to_string(rt, args[2])
      local entries = entries_of(this)
      local first = nil
      local out = {}
      for _, e in ipairs(entries) do
        if e.name == name then
          if not first then
            first = true
            out[#out + 1] = { name = name, value = value }
          end
        else
          out[#out + 1] = e
        end
      end
      if not first and #out < MAX_ENTRIES then
        out[#out + 1] = { name = name, value = value }
      end
      this.host.data.entries = out
      return UNDEF
    end, 2)
    methods.delete = native('delete', function(_, this, args)
      local name = V.to_string(rt, args[1])
      local out = {}
      for _, e in ipairs(entries_of(this)) do
        if e.name ~= name then
          out[#out + 1] = e
        end
      end
      this.host.data.entries = out
      return UNDEF
    end, 1)
    methods.get = native('get', function(_, this, args)
      local name = V.to_string(rt, args[1])
      for _, e in ipairs(entries_of(this)) do
        if e.name == name then
          return e.value
        end
      end
      return NULL
    end, 1)
    methods.getAll = native('getAll', function(_, this, args)
      local name = V.to_string(rt, args[1])
      local out = V.new_array(rt)
      for _, e in ipairs(entries_of(this)) do
        if e.name == name then
          V.array_push(out, e.value)
        end
      end
      return out
    end, 1)
    methods.has = native('has', function(_, this, args)
      local name = V.to_string(rt, args[1])
      for _, e in ipairs(entries_of(this)) do
        if e.name == name then
          return true
        end
      end
      return false
    end, 1)
    methods.forEach = native('forEach', function(_, this, args)
      local cb = args[1]
      if not V.is_function(cb) then
        V.throw(rt, V.type_error(rt, 'callback is not a function'))
      end
      local snapshot = {}
      for i, e in ipairs(entries_of(this)) do
        snapshot[i] = e
      end
      for _, e in ipairs(snapshot) do
        rt.call(cb, args[2] or UNDEF, { e.value, e.name, this })
      end
      return UNDEF
    end, 1)
    methods.entries = native('entries', function(_, this)
      local out = V.new_array(rt)
      for _, e in ipairs(entries_of(this)) do
        V.array_push(out, V.new_array(rt, { e.name, e.value }))
      end
      return out
    end, 0)
    methods.keys = native('keys', function(_, this)
      local out = V.new_array(rt)
      for _, e in ipairs(entries_of(this)) do
        V.array_push(out, e.name)
      end
      return out
    end, 0)
    methods.values = native('values', function(_, this)
      local out = V.new_array(rt)
      for _, e in ipairs(entries_of(this)) do
        V.array_push(out, e.value)
      end
      return out
    end, 0)
    V.set(
      rt,
      fd_proto,
      'toString',
      native('toString', function()
        return '[object FormData]'
      end, 0)
    )
    for name, fn in pairs(methods) do
      V.set(rt, fd_proto, name, fn)
    end
    local FormData_fn = native('FormData', function(_, _, args)
      local form = args[1]
      local form_node = nil
      if form ~= nil and form ~= NULL and form ~= UNDEF then
        form_node = env.node_of(form)
        if not form_node or form_node.tag ~= 'form' then
          V.throw(rt, V.type_error(rt, 'FormData requires a form element'))
        end
      end
      local submitter = nil
      if args[2] ~= nil and args[2] ~= NULL and args[2] ~= UNDEF then
        submitter = env.node_of(args[2])
      end
      local entries = form_node and collect_entries(form_node, submitter) or {}
      local obj = V.new_host(rt, 'FormData', { entries = entries }, nil, nil)
      obj.proto = fd_proto
      obj.host.get = function(_, key)
        if methods[key] then
          return methods[key]
        end
        return V.NOTFOUND
      end
      return obj
    end, 0)
    V.set(rt, FormData_fn, 'prototype', fd_proto)
    V.set(rt, fd_proto, 'constructor', FormData_fn)
    V.set(rt, rt.global, 'FormData', FormData_fn)
  end

  install_form_data()
  return api
end

return Forms
