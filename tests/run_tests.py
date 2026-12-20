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
