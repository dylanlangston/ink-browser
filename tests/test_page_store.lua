local Layout = dofile('src/layout.lua')
local PageStore = dofile('src/page_store.lua')

local store = {}
local files = {}
function files:exists(name)
  return store[name] ~= nil
end
function files:size(name)
  return store[name] and #store[name] or 0
end
function files:read(name, at, len)
  local data = store[name]
  if not data then
    return nil, 'not_found'
  end
  return data:sub(at + 1, at + len)
end
function files:write(name, data)
  store[name] = data
  return true
end
function files:append(name, data)
  store[name] = (store[name] or '') .. data
  return true
end
function files:remove(name)
  store[name] = nil
  return true
end

local function font(name, px, lh)
  return {
    name = name,
    px = px,
    line_height = lh,
    measure = function(self, s)
      return #s * 10
    end,
  }
end
local medium = font('medium', 20, 24)
local fonts = { small = font('small', 17, 20), medium = medium, large = font('large', 26, 30) }
local ctx = { files = files }

local L = Layout.new(fonts, { width = 220, ctx = ctx, spill_name = 'page.lay', window_lines = 5 })
local form = L:register_form({
  action = 'https://example.org/search',
  method = 'GET',
  hidden = { { 'site', 'en' } },
  defaults = { q = 'x' },
})
L:begin_block('p', { bg = 40 }, 1)
L:add_text('link', 'https://example.org/a', nil, { form = form, name = 'go', value = 'Go' }, false)
for i = 1, 12 do
  L:add_text('word' .. tostring(i))
end
L:end_block()
L:image({ url = 'https://example.org/i.png', alt = 'Photo', w = 60, h = 40, loading = false })
L:field({ name = 'q', label = 'Search', value = '', form = form })
L:button({ label = 'Submit', submit = { form = form, name = 'go', value = 'go' } })
L:placeholder('Frame not supported', 'placeholder.iframe', 'https://e/frame')
L:rule()
local total = L:count()
check(total > 5, 'line count covers lines spilled after the first window')
check(#L.lines <= 5, 'in-memory window stays bounded during parse')
local doc = L:finish()
eq(doc.total_lines, total, 'finished document keeps the full line count')
check(doc.lines and #doc.lines <= 5, 'finished document exposes a bounded window')
check(doc.store ~= nil, 'finished document keeps its spill store')
check(store['page.lay'] ~= nil, 'spill file exists on disk')
check(PageStore.CHECKPOINT_EVERY > 1, 'checkpoints are spaced apart')

local all = doc.store:read_window(1, doc.total_lines)
eq(#all, total, 'window reader restores every spilled line')
local first = all[1]
eq(first.kind, 'text', 'text line kind round trips')
eq(first.bg, 40, 'background field round trips')
eq(first.links[1].href, 'https://example.org/a', 'link href round trips')
eq(first.links[1].underline, false, 'link underline flag round trips')
eq(first.links[1].submit.form, form, 'submit form identity round trips')
eq(first.links[1].submit.name, 'go', 'submit name round trips')
eq(first.links[1].submit.value, 'Go', 'submit value round trips')
eq(first.font, 'medium', 'named font role round trips')
local image_line
local field_line
local button_line
local placeholder_line
local rule_line
for i = 2, #all do
  local line = all[i]
  if line.kind == 'image' then
    image_line = line
  elseif line.kind == 'field' then
    field_line = line
  elseif line.kind == 'button' then
    button_line = line
  elseif line.kind == 'placeholder' then
    placeholder_line = line
  elseif line.kind == 'rule' then
    rule_line = line
  end
end
check(image_line ~= nil and image_line.rec == doc.images[1], 'image line restores shared image record')
eq(image_line.rec.box.w, image_line.w, 'image box survives spill')
check(field_line ~= nil and field_line.field.form == form, 'field form identity round trips')
eq(field_line.field.label, 'Search', 'field label round trips')
eq(field_line.field.box.h, 44, 'field box round trips')
check(
  button_line ~= nil and button_line.button.submit.form == form,
  'button submit form identity round trips'
)
eq(button_line.button.label, 'Submit', 'button label round trips')
check(placeholder_line ~= nil, 'placeholder line round trips')
eq(placeholder_line.rec.key, 'placeholder.iframe', 'placeholder key round trips')
check(rule_line ~= nil and rule_line.kind == 'rule', 'rule line round trips')

local window, start_line, stop_line = doc.store:window_for(0, doc.total_lines)
check(#window > 0 and #window <= 5, 'window_for returns a small line window')
eq(start_line, 1, 'window starts at first line near top')
check(stop_line >= start_line, 'window stop covers start')
local cp_line = doc.store:find_line_for_y(first.y)
eq(cp_line, 1, 'checkpoint lookup finds the first line')

local L2 = Layout.new(fonts, { width = 220 })
L2:begin_block('p', {}, 1)
L2:add_text('kept in memory')
L2:end_block()
local doc2 = L2:finish()
check(doc2.store == nil, 'layouts without a ctx keep their lines in memory')
eq(doc2.total_lines, 1, 'in-memory document still reports total lines')
eq(#doc2.lines, 1, 'in-memory document has all lines')
doc.store:remove()
check(store['page.lay'] == nil, 'removing a document store deletes the spill file')
