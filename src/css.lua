local Store = dofile('src/css_store.lua')
local Match = dofile('src/css_match.lua')
local CSS = {}

CSS.MAX_RULES = Store.MAX_RULES
CSS.MAX_DECLS = Store.MAX_DECLS
CSS.MAX_BYTES = Store.MAX_BYTES
CSS.MAX_PARTS = Store.MAX_PARTS
CSS.MAX_ITEMS = Store.MAX_ITEMS
CSS.PROPS = Store.PROPS
CSS.PROP_NAMES = Store.PROP_NAMES
CSS.new = Store.new
CSS.parse = Store.parse
CSS.inline = Store.inline
CSS.abort = Store.abort
CSS.new_style = Match.new_style
CSS.match = Match.match
CSS.push = Match.push
CSS.pop = Match.pop
CSS.decls = Match.decls

function CSS.merge(base, extra)
  if not base then
    return extra
  end
  if not extra then
    return base
  end
  local out = {}
  for k, v in pairs(base) do
    out[k] = v
  end
  for k, v in pairs(extra) do
    out[k] = v
  end
  return out
end

return CSS
