local Lazy = {}

local cache = {}
local function load(name)
  if cache[name] ~= nil then
    return cache[name] or nil
  end
  local ok, result = pcall(require, name)
  if not ok or type(result) ~= 'table' then
    cache[name] = false
    return nil
  end
  cache[name] = result
  return result
end

local function shared_table()
  local shared = rawget(_ENV, '_INK_SHARED')
  return type(shared) == 'table' and shared or nil
end

function Lazy.doc()
  local mod = load('lazy_doc')
  if type(mod) == 'table' then
    local shared = shared_table()
    if shared then
      rawset(shared, 'DOM_DOC', mod)
    end
  end
  return mod
end

function Lazy.js()
  local mod = load('lazy_js')
  if type(mod) == 'table' and type(mod.values) == 'table' then
    local shared = shared_table()
    if shared then
      rawset(shared, 'VALUES', mod.values)
    end
  end
  return mod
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

function Lazy.en()
  return load('lazy_en')
end

function Lazy.downloads()
  return load('lazy_download')
end

function Lazy.images()
  return load('lazy_images')
end

function Lazy.store()
  return load('lazy_store')
end

function Lazy.actions()
  return load('lazy_actions')
end

function Lazy.script()
  return load('lazy_script')
end

function Lazy.page_store()
  return load('lazy_page_store')
end

function Lazy.bytecode_cache()
  return load('lazy_bytecode')
end

function Lazy.clear()
  for _, mod in pairs(cache) do
    if type(mod) == 'table' and mod.release_memory then
      pcall(mod.release_memory, mod)
    end
  end
  cache = {}
  local shared = rawget(_ENV, '_INK_SHARED')
  if type(shared) == 'table' then
    rawset(shared, 'DOM_DOC', nil)
    rawset(shared, 'VALUES', nil)
  end
end

return Lazy
