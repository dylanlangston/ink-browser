#!/usr/bin/env python3
import glob
import os
import sys

from lupa import lua54

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

PROLOGUE = r"""
local T = { pass = 0, fail = 0, failures = {} }
function check(cond, msg)
  if cond then T.pass = T.pass + 1
  else T.fail = T.fail + 1; T.failures[#T.failures + 1] = msg or 'check failed' end
end
function eq(a, b, msg)
  check(a == b, (msg or 'eq') .. ': expected ' .. tostring(b) .. ', got ' .. tostring(a))
end
function ne(a, b, msg)
  check(a ~= b, (msg or 'ne') .. ': both are ' .. tostring(a))
end
function fail(msg) T.fail = T.fail + 1; T.failures[#T.failures + 1] = msg or 'fail' end
function done()
  for _, f in ipairs(T.failures) do io.stderr:write('  FAIL ' .. f .. '\n') end
  return T.pass, T.fail
end
local __ink_dofile = dofile
local __ink_cache = {}
local __ink_shared = {}
for _, path in ipairs({
  'src/adblock.lua', 'src/dom_doc.lua', 'src/async.lua', 'src/fonts.lua', 'src/state.lua',
  'src/js/lexer.lua', 'src/js/compiler.lua', 'src/js/regex.lua', 'src/js/builtins.lua',
  'src/js/vm.lua', 'src/js/url_builtins.lua', 'src/js/opcodes.lua', 'src/js/values.lua',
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
package.preload['lazy_doc'] = function() return dofile('src/dom_doc.lua') end
package.preload['lazy_js_extra'] = function() return dofile('src/js/builtins_extra.lua') end
package.preload['lazy_webjs'] = function() return dofile('src/web_js.lua') end
package.preload['lazy_dom_attrs'] = function() return dofile('src/js/dom_attrs.lua') end
package.preload['lazy_dom_events'] = function() return dofile('src/js/dom_events.lua') end
package.preload['lazy_dom_forms'] = function() return dofile('src/js/dom_forms.lua') end
package.preload['lazy_dom_selectors'] = function() return dofile('src/js/dom_selectors.lua') end
package.preload['lazy_dom_tables'] = function() return dofile('src/js/dom_tables.lua') end
package.preload['lazy_dom_traversal'] = function() return dofile('src/js/dom_traversal.lua') end
package.preload['lazy_en'] = function() return dofile('src/i18n_data/en.lua') end
package.preload['lazy_download'] = function() return dofile('src/downloads.lua') end
package.preload['lazy_images'] = function() return dofile('src/images.lua') end
package.preload['lazy_store'] = function() return dofile('src/adblock/store.lua') end
package.preload['lazy_actions'] = function() return dofile('src/ui/actions.lua') end
package.preload['lazy_script'] = function() return dofile('src/script_host.lua') end
package.preload['lazy_page_store'] = function() return dofile('src/page_store.lua') end
"""


def main(files):
    total_pass = total_fail = 0
    for path in files:
        rel = os.path.relpath(path, ROOT)
        L = lua54.LuaRuntime(unpack_returned_tuples=True, encoding='utf-8')
        L.execute(PROLOGUE)
        L.execute(f"package.path = package.path .. [[;{ROOT}/?.lua]]")
        L.globals().ROOT = ROOT
        old = os.getcwd()
        os.chdir(ROOT)
        try:
            L.execute(f'dofile([[{path}]])')
            passed, failed = L.eval('done()')
        finally:
            os.chdir(old)
        passed, failed = int(passed), int(failed)
        total_pass += passed
        total_fail += failed
        status = 'ok  ' if failed == 0 else 'FAIL'
        print(f'{status} {rel} ({passed} checks)')
    print(f'\n{total_pass} passed, {total_fail} failed')
    return 1 if total_fail else 0


if __name__ == '__main__':
    files = sys.argv[1:] or sorted(glob.glob(os.path.join(ROOT, 'tests', 'test_*.lua')))
    sys.exit(main(files))
