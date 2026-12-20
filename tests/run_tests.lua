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
