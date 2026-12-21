local Lazy = {}

local cache = {}
local SOURCES = {
  lazy_doc = 'src/dom_doc.lua',
  lazy_js_extra = 'src/js/builtins_extra.lua',
  lazy_webjs = 'src/web_js.lua',
  lazy_dom_attrs = 'src/js/dom_attrs.lua',
  lazy_dom_events = 'src/js/dom_events.lua',
  lazy_dom_forms = 'src/js/dom_forms.lua',
  lazy_dom_selectors = 'src/js/dom_selectors.lua',
  lazy_dom_tables = 'src/js/dom_tables.lua',
  lazy_dom_traversal = 'src/js/dom_traversal.lua',
}

local function load(name)
  if cache[name] ~= nil then
    return cache[name] or nil
  end
  local mod
  local req = require
  if type(req) == 'function' then
    local ok, result = pcall(req, name)
    if ok and type(result) == 'table' then
      mod = result
    end
  end
  if type(mod) ~= 'table' then
    local loader = dofile
    local path = SOURCES[name]
    if type(loader) == 'function' and path then
      local ok, result = pcall(loader, path)
      if ok and type(result) == 'table' then
        mod = result
      end
    end
  end
  if type(mod) ~= 'table' then
    cache[name] = false
    return nil
  end
  cache[name] = mod
  return mod
end

function Lazy.doc()
  return load('lazy_doc')
end

function Lazy.js()
  return load('lazy_js')
end

function Lazy.js_extra()
  return load('lazy_js_extra')
end

function Lazy.web_js()
  return load('lazy_webjs')
end

function Lazy.web()
  return load('lazy_web')
end

function Lazy.codec()
  return load('lazy_codec')
end

function Lazy.ui()
  return load('lazy_ui')
end

function Lazy.dom_attrs()
  return load('lazy_dom_attrs')
end

function Lazy.dom_events()
  return load('lazy_dom_events')
end

function Lazy.dom_forms()
  return load('lazy_dom_forms')
end

function Lazy.dom_selectors()
  return load('lazy_dom_selectors')
end

function Lazy.dom_tables()
  return load('lazy_dom_tables')
end

function Lazy.dom_traversal()
  return load('lazy_dom_traversal')
end

function Lazy.clear()
  cache = {}
  local shared = rawget(_ENV, '_INK_SHARED')
  if type(shared) == 'table' then
    rawset(shared, 'DOM_DOC', nil)
    rawset(shared, 'VALUES', nil)
  end
end

return Lazy
