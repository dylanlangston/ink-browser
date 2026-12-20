local Async = dofile('src/async.lua')

local clock = { ms = 0, timers = {}, longtask = {}, budget_calls = 0 }
function clock:millis()
  return self.ms
end
function clock:after(delay, fn)
  self.timers[#self.timers + 1] = { at = self.ms + delay, fn = fn }
end
function clock:advance(to)
  local guard = 0
  while true do
    guard = guard + 1
    check(guard < 100000, 'advance made progress')
    local best
    for i, t in ipairs(self.timers) do
      if t.at <= to and (not best or t.at < self.timers[best].at) then
        best = i
      end
    end
    if not best then
      break
    end
    local t = table.remove(self.timers, best)
    self.ms = t.at
    t.fn(self)
  end
  self.ms = to
end
clock.longtask = {
  start = function(self)
    clock.longtask_calls[#clock.longtask_calls + 1] = 'start'
  end,
  feed = function(self)
    clock.longtask_calls[#clock.longtask_calls + 1] = 'feed'
  end,
  stop = function(self)
    clock.longtask_calls[#clock.longtask_calls + 1] = 'stop'
  end,
}
clock.longtask_calls = {}
clock.budget = {
  extend = function(self)
    clock.budget_calls = clock.budget_calls + 1
  end,
}
ctx = clock
Async.bind(clock)
local function tick(ms)
  clock:advance(clock.ms + (ms or 0))
end

local log = {}
local done = false
local task = Async.spawn(function()
  log[#log + 1] = 'a'
  Async.sleep(10)
  log[#log + 1] = 'b'
  Async.sleep(5)
  log[#log + 1] = 'c'
end, {
  on_done = function()
    done = true
  end,
})
check(not done, 'task does not run synchronously')
tick(1)
eq(table.concat(log), 'a', 'task runs on the next tick')
tick(9)
eq(table.concat(log), 'a', 'sleep holds the task until its delay')
tick(2)
eq(table.concat(log), 'ab', 'the task resumes after the sleep')
tick(6)
eq(table.concat(log), 'abc', 'and again after the second sleep')
check(done, 'on_done fires when the task finishes')
eq(clock.longtask_calls[1], 'start', 'the first task starts the longtask')
eq(clock.longtask_calls[#clock.longtask_calls], 'stop', 'and the last one stops it')
check(clock.budget_calls >= 3, 'every slice extends the budget')

local order = {}
local t1 = Async.spawn(function()
  for i = 1, 200 do
    order[#order + 1] = 1
    Async.checkpoint()
  end
end)
local t2 = Async.spawn(function()
  for i = 1, 100 do
    order[#order + 1] = 2
    Async.checkpoint()
  end
end)
tick(100)
eq(#order, 300, 'both sliced tasks complete')
local first_switch
for i = 2, #order do
  if order[i] ~= order[i - 1] then
    first_switch = i
    break
  end
end
check(first_switch ~= nil and first_switch <= Async.SLICE_STEPS + 1, 'tasks yield at a slice boundary')
check(t1.done and t2.done, 'both tasks are marked done')

local cancel_log = {}
local cancelled_flag = false
local ct = Async.spawn(function()
  for i = 1, 1000 do
    cancel_log[#cancel_log + 1] = i
    Async.checkpoint()
  end
end, {
  on_cancel = function()
    cancelled_flag = true
  end,
})
tick(1)
local before = #cancel_log
Async.cancel(ct)
tick(1)
check(cancelled_flag, 'on_cancel fires')
check(ct.cancelled and ct.done, 'task is cancelled and done')
check(#cancel_log <= before + Async.SLICE_STEPS, 'cancellation stops the loop at the next checkpoint')

local resolved = nil
local at = Async.spawn(function()
  local value = Async.await(function(resolve)
    clock:after(5, function()
      resolve('answer', 42)
    end)
    return function()
      resolved = 'cancelled-hook'
    end
  end)
  cancel_log[#cancel_log + 1] = value
end)
tick(8)
eq(cancel_log[#cancel_log], 'answer', 'await returns the first resolved value')

local hook_ran = false
local never = Async.spawn(function()
  Async.await(function()
    return function()
      hook_ran = true
    end
  end)
end)
tick(1)
Async.cancel(never)
tick(1)
check(hook_ran, 'cancelling an awaited task runs its cancel hook')
check(never.cancelled and never.done, 'the awaited task is cancelled')

local err_seen = nil
local et = Async.spawn(function()
  Async.sleep(1)
  error('boom')
end, {
  on_error = function(e)
    err_seen = tostring(e)
  end,
})
tick(3)
check(err_seen and err_seen:find('boom', 1, true), 'errors are reported to on_error')
check(et.done, 'a failed task is done')

local prog = {}
Async.spawn(function()
  Async.progress(0.5)
  Async.checkpoint()
  Async.progress(1)
end, {
  on_progress = function(v)
    prog[#prog + 1] = v
  end,
})
tick(2)
eq(#prog, 2, 'progress reports reach the callback')
eq(prog[2], 1, 'progress values pass through')
eq(Async.pending(), 0, 'no tasks are left pending')

local nested_value = nil
Async.spawn(function()
  nested_value = Async.await(function(resolve)
    Async.spawn(function()
      resolve('nested')
    end)
  end)
end)
eq(nested_value, 'nested', 'nested tasks and awaits resolve synchronously when callbacks are synchronous')

local cleaned = false
local ct2 = Async.spawn(function()
  Async.on_cancel(function()
    cleaned = true
  end)
  while true do
    Async.checkpoint()
  end
end)
tick(1)
Async.cancel(ct2)
tick(2)
check(cleaned, 'on_cancel cleanups run when a task is cancelled')
check(ct2.done and ct2.cancelled, 'the cancelled task is finished')

local spawn_outer = false
local spawn_value = nil
Async.spawn(function()
  Async.spawn(function() end)
  spawn_outer = true
  spawn_value = Async.await(function(resolve)
    clock:after(5, function()
      resolve('resumed')
    end)
    return nil
  end)
end)
tick(1)
check(spawn_outer, 'outer task continues after spawning an inner task')
eq(spawn_value, nil, 'outer task still suspends on await after an inner spawn')
tick(6)
eq(spawn_value, 'resumed', 'outer task resumes from await after an inner spawn')

local cancelled_cleanup = false
Async.spawn(function()
  Async.sleep(50)
end, {
  on_cancel = function()
    cancelled_cleanup = true
  end,
})
Async.cancel_all()
check(cancelled_cleanup, 'cancel_all runs task cancellation cleanup')
eq(Async.pending(), 0, 'cancel_all leaves no pending tasks')
