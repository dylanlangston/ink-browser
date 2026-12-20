local Canvas = {}

local unpack = rawget(table, 'unpack') or unpack

Canvas.COLOR_KEYS = {
  text = 4,
  text_box = 6,
  rect = 5,
  line = 5,
  circle = 4,
  polyline = 2,
  polygon = 2,
}

local SHIFT = {
  text = { 1, 2 },
  text_box = { 1, 2 },
  rect = { 1, 2 },
  line = { 1, 2, 3, 4 },
  circle = { 1, 2 },
  image = { 2, 3 },
  pattern = { 1, 2 },
}

local with_color = function(o, color)
  local out = {}
  if o then
    for k, v in pairs(o) do
      out[k] = v
    end
  end
  out.color = color
  return out
end

local with_flag = function(o, key)
  local out = {}
  if o then
    for k, v in pairs(o) do
      out[k] = v
    end
  end
  out[key] = true
  return out
end

local dark_color = function(name, o)
  if name == 'rect' and o and o.fill then
    return o.color == 0 and 15 or 0
  end
  return 0
end

local shifted = function(args, spec, inset)
  if not spec then
    return
  end
  for i, index in ipairs(spec) do
    local delta = i % 2 == 1 and inset.left or inset.top
    if delta ~= 0 and type(args[index]) == 'number' then
      args[index] = args[index] + delta
    end
  end
end

Canvas.proxy = function(g, dark, inset, host_dark)
  inset = inset or { left = 0, top = 0, right = 0, bottom = 0 }
  local plain = inset.left == 0 and inset.top == 0 and inset.right == 0 and inset.bottom == 0
  if not dark and not host_dark and plain then
    return g
  end
  local proxy = {}
  setmetatable(proxy, {
    __index = function(t, name)
      local fn
      if name == 'size' then
        fn = function()
          local w, h = g:size()
          return w - inset.left - inset.right, h - inset.top - inset.bottom
        end
      elseif name == 'image' then
        fn = function(_, ...)
          local args = { ... }
          shifted(args, SHIFT.image, inset)
          if host_dark then
            args[4] = with_flag(args[4], 'invert')
          end
          return g:image(args[1], args[2], args[3], args[4])
        end
      else
        local spec = SHIFT[name]
        local color = dark and Canvas.COLOR_KEYS[name] or nil
        fn = function(_, ...)
          if not spec and not color then
            return g[name](g, ...)
          end
          local n = select('#', ...)
          local args = { ... }
          shifted(args, spec, inset)
          if color then
            if n < color then
              n = color
            end
            args[color] = with_color(args[color], dark_color(name, args[color]))
          end
          return g[name](g, unpack(args, 1, n))
        end
      end
      t[name] = fn
      return fn
    end,
  })
  return proxy
end

return Canvas
