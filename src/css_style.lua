local Values = dofile('src/css_values.lua')
local Store = dofile('src/css_store.lua')
local Match = dofile('src/css_match.lua')
local Media = dofile('src/css_media.lua')
local URL = dofile('src/url.lua')
local Async = dofile('src/async.lua')

local Style = {}

local MAX_RULES = 192
local MAX_STYLE_BYTES = 65536
local SIDES = { 'top', 'right', 'bottom', 'left' }
local INHERITED = {
  font_size = true,
  font_family = true,
  font_weight = true,
  font_style = true,
  line_height = true,
  color = true,
  text_align = true,
  white_space = true,
  visibility = true,
  border_spacing = true,
  list_style = true,
}

local UA = [[
html,body,div,p,h1,h2,h3,h4,h5,h6,ul,ol,li,dl,dt,dd,blockquote,address,form,fieldset,center,hr,pre,section,article,main,nav,header,footer,aside,figure,figcaption { display:block; }
head,script,style,title,meta,link { display:none; }
span,a,em,strong,b,i,object,img,input,button,select,textarea { display:inline; }
body { margin:8px; }
p { margin:1em 0; }
h1 { font-size:2em; font-weight:bold; margin:0.67em 0; }
h2 { font-size:1.5em; font-weight:bold; margin:0.83em 0; }
h3 { font-size:1.17em; font-weight:bold; margin:1em 0; }
ul,ol { margin:1em 0; padding-left:40px; }
li { display:list-item; }
blockquote { margin:1em 40px; }
address { font-style:italic; }
table { display:table; border-collapse:separate; border-spacing:2px; }
tr { display:table-row; }
tbody,thead,tfoot { display:table-row-group; }
td,th { display:table-cell; padding:1px; }
]]

local function trim(s)
  return Values.trim(s)
end

local function new_sheet()
  local sheet = Store.new({ rich = true, max_rules = MAX_RULES, decl_parser = Values.parse_decls })
  return sheet
end

function Style.parse_sheet(text, rules, order, opts)
  local sheet = new_sheet()
  Store.parse(sheet, text, opts)
  if type(rules) == 'table' then
    for i = 1, sheet.count do
      rules[#rules + 1] = {
        order = sheet.rorder[i],
        spec = sheet.rspec[i],
        block = sheet.rblock[i],
        pseudo = sheet.rpseudo[i],
      }
    end
  end
  return (tonumber(order) or 0) + sheet.count
end

local function base_style(parent)
  local s = {
    display = 'inline',
    position = 'static',
    float = 'none',
    clear = 'none',
    width = 'auto',
    height = 'auto',
    min_width = 'auto',
    max_width = 'none',
    min_height = 'auto',
    max_height = 'none',
    top = 'auto',
    right = 'auto',
    bottom = 'auto',
    left = 'auto',
    margin_top = '0',
    margin_right = '0',
    margin_bottom = '0',
    margin_left = '0',
    padding_top = '0',
    padding_right = '0',
    padding_bottom = '0',
    padding_left = '0',
    border = {},
    background_color = nil,
    background_image = nil,
    background_repeat = 'repeat',
    background_attachment = 'scroll',
    background_position_x = '0',
    background_position_y = '0',
    text_align = 'left',
    white_space = 'normal',
    overflow = 'visible',
    visibility = 'visible',
    z_index = 'auto',
    border_spacing = '0',
    border_top_left_radius = '0',
    border_top_right_radius = '0',
    border_bottom_right_radius = '0',
    border_bottom_left_radius = '0',
    list_style = 'disc',
    content = nil,
    flex_direction = 'row',
    flex_wrap = 'nowrap',
    justify_content = 'flex-start',
    align_items = 'stretch',
    align_content = 'stretch',
    align_self = 'auto',
    justify_items = 'stretch',
    justify_self = 'auto',
    flex_grow = '0',
    flex_shrink = '1',
    flex_basis = 'auto',
    order = '0',
    row_gap = 'normal',
    column_gap = 'normal',
    grid_template_columns = 'none',
    grid_template_rows = 'none',
    grid_auto_flow = 'row',
    grid_auto_rows = 'auto',
    grid_auto_columns = 'auto',
    grid_column = 'auto',
    grid_row = 'auto',
    color = { r = 0, g = 0, b = 0, a = 1 },
    font_size = 16,
    font_family = 'sans-serif',
    font_weight = 'normal',
    font_style = 'normal',
    line_height = 19.2,
  }
  for _, side in ipairs(SIDES) do
    s.border[side] = { width = '0', style = 'none', color = 'currentcolor' }
  end
  if parent then
    for key in pairs(INHERITED) do
      if parent[key] ~= nil then
        if type(parent[key]) == 'table' then
          local copy = {}
          for k, v in pairs(parent[key]) do
            copy[k] = v
          end
          s[key] = copy
        else
          s[key] = parent[key]
        end
      end
    end
  end
  return s
end

local function apply_one(style, d, parent)
  local name = d.name:gsub('%-', '_')
  local value = d.value
  local lower = trim(value):lower()
  if lower == 'inherit' and parent then
    local bside, bprop = name:match('^border_(%a+)_(%a+)$')
    if bside and style.border[bside] and bprop then
      style.border[bside][bprop] = parent.border[bside] and parent.border[bside][bprop]
        or style.border[bside][bprop]
    elseif parent[name] ~= nil then
      style[name] = parent[name]
    end
  elseif name == 'font_size' then
    style.font_size = Values.parse_size(value, parent and parent.font_size or 16)
  elseif name == 'line_height' then
    style.line_height = value
  elseif name == 'color' then
    if lower == 'transparent' then
      style.color = { r = 0, g = 0, b = 0, a = 0 }
    else
      style.color = Values.parse_color(value) or (parent and parent.color)
    end
  elseif name == 'font_weight' then
    style.font_weight = lower
  elseif name == 'font_style' then
    style.font_style = lower
  elseif name == 'font_family' then
    style.font_family = value
  elseif name == 'background_color' then
    if lower == 'transparent' then
      style.background_color = nil
    else
      style.background_color = Values.parse_color(value)
    end
  elseif name == 'background_image' then
    if lower == 'none' then
      style.background_image = nil
    else
      style.background_image = value
    end
  elseif name == 'background_repeat' then
    style.background_repeat = lower
  elseif name == 'background_attachment' then
    style.background_attachment = lower
  elseif name == 'background_position_x' then
    style.background_position_x = lower
  elseif name == 'background_position_y' then
    style.background_position_y = lower
  elseif name:match('^border_(%a+)_width$') then
    local side = name:match('^border_(%a+)_width$')
    if style.border[side] then
      style.border[side].width = lower
    end
  elseif name:match('^border_(%a+)_style$') then
    local side = name:match('^border_(%a+)_style$')
    if style.border[side] then
      style.border[side].style = lower
    end
  elseif name:match('^border_(%a+)_color$') then
    local side = name:match('^border_(%a+)_color$')
    if style.border[side] then
      style.border[side].color = lower
    end
  elseif name == 'content' then
    style.content = value:match('^raw:(.*)$')
  elseif name == 'list_style' then
    style.list_style = lower
  else
    style[name] = lower
  end
end

local function apply_decls(style, decls, parent, important)
  for i = 1, #decls do
    local d = decls[i]
    if (d.important == true) == important then
      apply_one(style, d, parent)
    end
  end
end

local function resolve_line_height(style)
  if type(style.line_height) ~= 'number' then
    style.line_height = Values.parse_line_height(style.line_height, style.font_size)
  end
end

function Style.compute_tree(doc, opts)
  opts = opts or {}
  local sheet = new_sheet()
  Store.parse(sheet, UA, opts)
  local style_bytes = 0
  local function add_sheet(text)
    if not text or text == '' or style_bytes >= MAX_STYLE_BYTES or sheet.count >= MAX_RULES then
      return
    end
    text = text:sub(1, MAX_STYLE_BYTES - style_bytes)
    style_bytes = style_bytes + #text
    Store.parse(sheet, text, opts)
  end
  local function walk_styles(node)
    if node.type == 'element' and node.tag == 'style' then
      local parts = {}
      for _, c in ipairs(node.children or {}) do
        if c.type == 'text' then
          parts[#parts + 1] = c.data or ''
        end
      end
      add_sheet(table.concat(parts))
    elseif node.type == 'element' and node.tag == 'link' then
      local href = node.attrs and node.attrs.href
      local rel = tostring(node.attrs and node.attrs.rel or ''):lower()
      local media = node.attrs and node.attrs.media
      if href and rel:find('stylesheet', 1, true) and Media.attr_allows(media, opts) then
        if href:sub(1, 14) == 'data:text/css,' then
          local css = href:sub(15):gsub('%%(%x%x)', function(h)
            return string.char(tonumber(h, 16))
          end)
          add_sheet(css)
        elseif opts.stylesheets then
          local abs = URL.absolute(doc.base or '', href)
          local css = (abs and opts.stylesheets[abs]) or opts.stylesheets[href]
          if css then
            add_sheet(css)
          end
        end
      end
    end
    for _, c in ipairs(node.children or {}) do
      walk_styles(c)
    end
  end
  walk_styles(doc)
  local styles = setmetatable({}, { __mode = 'k' })
  local pseudos = setmetatable({}, { __mode = 'k' })
  local matched = {}

  local function compute_for(el, parent_style, pseudo)
    local style = base_style(parent_style)
    Match.dom_rules(sheet, el, pseudo, matched)
    table.sort(matched, function(a, b)
      local sa, sb = sheet.rspec[a], sheet.rspec[b]
      if sa ~= sb then
        return sa < sb
      end
      return sheet.rorder[a] < sheet.rorder[b]
    end)
    local inline = nil
    if not pseudo and el.attrs and el.attrs.style then
      inline = Values.parse_decls(el.attrs.style)
    end
    for _, r in ipairs(matched) do
      apply_decls(style, sheet.blocks[sheet.rblock[r]], parent_style, false)
    end
    if inline then
      apply_decls(style, inline, parent_style, false)
    end
    for _, r in ipairs(matched) do
      apply_decls(style, sheet.blocks[sheet.rblock[r]], parent_style, true)
    end
    if inline then
      apply_decls(style, inline, parent_style, true)
    end
    resolve_line_height(style)
    return style
  end

  local visited = 0
  local function walk(node, parent_style)
    if node.type == 'element' then
      visited = visited + 1
      if visited % 128 == 0 then
        Async.checkpoint()
      end
      local style = compute_for(node, parent_style, nil)
      styles[node] = style
      if style.display ~= 'none' then
        local before = compute_for(node, style, 'before')
        local after = compute_for(node, style, 'after')
        if before.content ~= nil then
          pseudos[node] = pseudos[node] or {}
          pseudos[node].before = before
        end
        if after.content ~= nil then
          pseudos[node] = pseudos[node] or {}
          pseudos[node].after = after
        end
        for _, c in ipairs(node.children or {}) do
          walk(c, style)
        end
      end
    elseif node.type == 'document' or node.type == 'fragment' then
      for _, c in ipairs(node.children or {}) do
        walk(c, parent_style)
      end
    end
  end
  walk(doc, nil)
  return styles, pseudos
end

Style.compute_length = Values.compute_length
Style.trim = trim

return Style
