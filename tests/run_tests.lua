local state

local function reset()
  state = { pass = 0, fail = 0, failures = {} }
  check = function(cond, msg)
    if cond then
      state.pass = state.pass + 1
    else
      state.fail = state.fail + 1
      state.failures[#state.failures + 1] = msg or 'check failed'
    end
  end
  eq = function(a, b, msg)
    check(a == b, (msg or 'eq') .. ': expected ' .. tostring(b) .. ', got ' .. tostring(a))
  end
  ne = function(a, b, msg)
    check(a ~= b, (msg or 'ne') .. ': both are ' .. tostring(a))
  end
  fail = function(msg)
    state.fail = state.fail + 1
    state.failures[#state.failures + 1] = msg or 'fail'
  end
end

local __ink_dofile = dofile
local __ink_cache = {}
local __ink_shared = {}
for _, path in ipairs({
  'src/adblock.lua',
  'src/dom_doc.lua',
  'src/async.lua',
  'src/fonts.lua',
  'src/state.lua',
  'src/js/lexer.lua',
  'src/js/compiler.lua',
  'src/js/regex.lua',
  'src/js/builtins.lua',
  'src/js/vm.lua',
  'src/js/url_builtins.lua',
  'src/js/opcodes.lua',
  'src/js/values.lua',
  'src/js/builtins_extra.lua',
}) do
  __ink_shared[path] = true
end
function dofile(path)
  if __ink_shared[path] and __ink_cache[path] ~= nil then
    return __ink_cache[path]
  end
  local value = __ink_dofile(path)
  if __ink_shared[path] then
    __ink_cache[path] = value
  end
  return value
end
package.preload['lazy_doc'] = function()
  return dofile('src/dom_doc.lua')
end
package.preload['lazy_js_extra'] = function()
  return dofile('src/js/builtins_extra.lua')
end
package.preload['lazy_webjs'] = function()
  return dofile('src/web_js.lua')
end
package.preload['lazy_dom_attrs'] = function()
  return dofile('src/js/dom_attrs.lua')
end
package.preload['lazy_dom_events'] = function()
  return dofile('src/js/dom_events.lua')
end
package.preload['lazy_dom_forms'] = function()
  return dofile('src/js/dom_forms.lua')
end
package.preload['lazy_dom_selectors'] = function()
  return dofile('src/js/dom_selectors.lua')
end
package.preload['lazy_dom_tables'] = function()
  return dofile('src/js/dom_tables.lua')
end
package.preload['lazy_dom_traversal'] = function()
  return dofile('src/js/dom_traversal.lua')
end
package.preload['lazy_en'] = function()
  return dofile('src/i18n_data/en.lua')
end
package.preload['lazy_download'] = function()
  return dofile('src/downloads.lua')
end
package.preload['lazy_images'] = function()
  return dofile('src/images.lua')
end
package.preload['lazy_store'] = function()
  return dofile('src/adblock/store.lua')
end
package.preload['lazy_actions'] = function()
  return dofile('src/ui/actions.lua')
end
package.preload['lazy_script'] = function()
  return dofile('src/script_host.lua')
end
package.preload['lazy_page_store'] = function()
  return dofile('src/page_store.lua')
end
package.preload['lazy_bytecode'] = function()
  return dofile('src/js/bytecode_cache.lua')
end

local function list_tests()
  local out = {}
  if arg and #arg > 0 then
    for i = 1, #arg do
      out[#out + 1] = arg[i]
    end
  else
    local p = io.popen('ls tests/test_*.lua 2>/dev/null')
    for line in p:lines() do
      out[#out + 1] = line
    end
    p:close()
  end
  return out
end

local total_pass, total_fail = 0, 0
for _, file in ipairs(list_tests()) do
  reset()
  local ok, err = pcall(dofile, file)
  if not ok then
    state.fail = state.fail + 1
    state.failures[#state.failures + 1] = tostring(err)
  end
  for _, f in ipairs(state.failures) do
    print('  FAIL ' .. f)
  end
  print(string.format('%s %s (%d checks)', state.fail == 0 and 'ok  ' or 'FAIL', file, state.pass))
  total_pass, total_fail = total_pass + state.pass, total_fail + state.fail
end
print(string.format('\n%d passed, %d failed', total_pass, total_fail))
os.exit(total_fail == 0 and 0 or 1)
