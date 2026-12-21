local Lazy = {}

local cache = {}

local function load(name)
  if cache[name] ~= nil then
    return cache[name] or nil
  end
  local req = require
  if type(req) ~= 'function' then
    cache[name] = false
    return nil
  end
  local ok, mod = pcall(req, name)
  if not ok or type(mod) ~= 'table' then
    cache[name] = false
    return nil
  end
  cache[name] = mod
  return mod
end

function Lazy.web()
  return load('lazy_web')
end

function Lazy.js()
  return load('lazy_js')
end

function Lazy.codec()
  return load('lazy_codec')
end

function Lazy.ui()
  return load('lazy_ui')
end

return Lazy
