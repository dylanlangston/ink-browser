local Attrs = {}

local MAX_TOKENS = 256

function Attrs.install(env)
  local rt, V, native, mark_dirty = env.rt, env.V, env.native, env.mark_dirty
  local UNDEF, NULL = V.UNDEF, V.NULL
  local token_lists = setmetatable({}, { __mode = 'k' })
  local datasets = setmetatable({}, { __mode = 'k' })
  local api = {}

  local function class_tokens(node)
    local out, seen = {}, {}
    local count = 0
    for token in tostring(node.attrs.class or ''):gmatch('%S+') do
      if not seen[token] then
        seen[token] = true
        out[#out + 1] = token
      end
      count = count + 1
      if count >= MAX_TOKENS then
        break
      end
    end
    return out, seen
  end

  local function write_tokens(node, tokens)
    node.attrs.class = table.concat(tokens, ' ')
    mark_dirty()
  end

  local function make_token_list(node)
    local obj = V.new_host(rt, 'DOMTokenList', { node = node }, nil, nil)
    local methods = {}
    methods.contains = native('contains', function(_, _, args)
      local want = V.to_string(rt, args[1])
      local tokens = class_tokens(node)
      for _, token in ipairs(tokens) do
        if token == want then
          return true
        end
      end
      return false
    end, 1)
    methods.add = native('add', function(_, _, args)
      local tokens, seen = class_tokens(node)
      local changed = false
      for i = 1, #args do
        local token = V.to_string(rt, args[i])
        if token ~= '' and not seen[token] and #tokens < MAX_TOKENS then
          seen[token] = true
          tokens[#tokens + 1] = token
          changed = true
        end
      end
      if changed then
        write_tokens(node, tokens)
      end
      return UNDEF
    end, 1)
    methods.remove = native('remove', function(_, _, args)
      local tokens = class_tokens(node)
      local remove, changed = {}, false
      for i = 1, #args do
        remove[V.to_string(rt, args[i])] = true
      end
      local out = {}
      for _, token in ipairs(tokens) do
        if remove[token] then
          changed = true
        else
          out[#out + 1] = token
        end
      end
      if changed then
        write_tokens(node, out)
      end
      return UNDEF
    end, 1)
    methods.toggle = native('toggle', function(_, _, args)
      local want = V.to_string(rt, args[1])
      local tokens, seen = class_tokens(node)
      local has = seen[want]
      if args[2] ~= nil and args[2] ~= UNDEF then
        local force = V.truthy(args[2])
        if force and not has and #tokens < MAX_TOKENS then
          tokens[#tokens + 1] = want
          write_tokens(node, tokens)
        elseif not force and has then
          local out = {}
          for _, token in ipairs(tokens) do
            if token ~= want then
              out[#out + 1] = token
            end
          end
          write_tokens(node, out)
        end
        return force
      end
      if has then
        local out = {}
        for _, token in ipairs(tokens) do
          if token ~= want then
            out[#out + 1] = token
          end
        end
        write_tokens(node, out)
        return false
      end
      if #tokens < MAX_TOKENS then
        tokens[#tokens + 1] = want
        write_tokens(node, tokens)
      end
      return true
    end, 1)
    methods.replace = native('replace', function(_, _, args)
      local old = V.to_string(rt, args[1])
      local new = V.to_string(rt, args[2])
      local tokens = class_tokens(node)
      local found = false
      for i, token in ipairs(tokens) do
        if token == old then
          tokens[i] = new
          found = true
          break
        end
      end
      if not found then
        return false
      end
      local out, seen = {}, {}
      for _, token in ipairs(tokens) do
        if not seen[token] then
          seen[token] = true
          out[#out + 1] = token
        end
      end
      write_tokens(node, out)
      return true
    end, 2)
    methods.item = native('item', function(_, _, args)
      local idx = math.floor(V.to_number(rt, args[1] or 0))
      return class_tokens(node)[idx + 1] or NULL
    end, 1)
    methods.supports = native('supports', function()
      return false
    end, 1)
    methods.toString = native('toString', function()
      return table.concat(class_tokens(node), ' ')
    end, 0)
    obj.host.get = function(_, key)
      if key == 'length' then
        return #class_tokens(node)
      elseif key == 'value' then
        return table.concat(class_tokens(node), ' ')
      end
      local idx = tonumber(key)
      if idx and idx >= 0 and idx == math.floor(idx) then
        return class_tokens(node)[idx + 1] or UNDEF
      end
      if methods[key] then
        return methods[key]
      end
      return UNDEF
    end
    obj.host.set = function(_, key, val)
      if key == 'value' then
        node.attrs.class = V.to_string(rt, val)
        mark_dirty()
        return true
      end
      return false
    end
    return obj
  end

  function api.class_list(node)
    local hit = token_lists[node]
    if not hit then
      hit = make_token_list(node)
      token_lists[node] = hit
    end
    return hit
  end

  local function attr_for_key(key)
    local k = tostring(key):gsub('(%u)', function(c)
      return '-' .. c:lower()
    end)
    return 'data-' .. k
  end

  local function key_for_attr(attr)
    local rest = tostring(attr):sub(6)
    return (rest:gsub('%-([%l%d])', function(c)
      return c:upper()
    end))
  end

  local function make_dataset(node)
    local obj = V.new_host(rt, 'DOMStringMap', { node = node }, nil, nil)
    obj.host.get = function(_, key)
      local value = node.attrs[attr_for_key(key)]
      if value == nil then
        return UNDEF
      end
      return value
    end
    obj.host.set = function(_, key, val)
      node.attrs[attr_for_key(key)] = V.to_string(rt, val)
      mark_dirty()
      return true
    end
    obj.host.del = function(_, key)
      node.attrs[attr_for_key(key)] = nil
      mark_dirty()
      return true
    end
    obj.props.toJSON = native('toJSON', function()
      local out = V.new_object(rt, rt.Object_proto, 'Object')
      for k, v in pairs(node.attrs) do
        if k:sub(1, 5) == 'data-' then
          V.set(rt, out, key_for_attr(k), v)
        end
      end
      return out
    end, 0)
    return obj
  end

  function api.dataset(node)
    local hit = datasets[node]
    if not hit then
      hit = make_dataset(node)
      datasets[node] = hit
    end
    return hit
  end

  return api
end

return Attrs
