-- Cooperative async runtime over ctx:after: coroutine tasks run in bounded
-- slices, yield through checkpoints, await callbacks, cancel cooperatively and
-- keep the host longtask/budget fed while any task runs.
if package and package.loaded and package.loaded['src/async.lua'] then
  return package.loaded['src/async.lua']
end

local Async = {}

Async.SLICE_STEPS = 64
Async.SLICE_MS = 50

local bound, current
local queue, scheduled, active = {}, false, 0
local tasks = {}

local function now()
  local clock = bound and bound.clock
  if not clock then
    return 0
  end
  local ok, ms = pcall(clock.millis, clock)
  return ok and tonumber(ms) or 0
end

local function watch(method)
  local task = bound and (bound.longtask or bound.watchdog)
  if not task then
    return
  end
  local fn = task[method]
  if fn then
    pcall(fn, task)
  end
end

local function extend()
  local budget = bound and bound.budget
  if budget and budget.extend then
    pcall(budget.extend, budget)
  end
end

local pump

local function schedule()
  if scheduled or #queue == 0 or not bound then
    return
  end
  scheduled = true
  bound:after(1, pump)
end

local function enqueue(task)
  if task.queued or task.done then
    return
  end
  task.queued = true
  queue[#queue + 1] = task
  schedule()
end

local function finish(task)
  if task.done then
    return
  end
  task.done = true
  tasks[task] = nil
  active = active - 1
  if (task.cancelled or task.error) and task.cleanups then
    for i = #task.cleanups, 1, -1 do
      pcall(task.cleanups[i])
    end
  end
  if task.cancel_hook then
    pcall(task.cancel_hook)
    task.cancel_hook = nil
  end
  if task.cancelled then
    if task.on_cancel then
      pcall(task.on_cancel)
    end
  elseif task.error then
    if task.on_error then
      pcall(task.on_error, task.error)
    end
  elseif task.on_done then
    pcall(task.on_done)
  end
  if active == 0 then
    watch('stop')
  end
end

local function resume_args(co, args, n)
  if n == 0 then
    return coroutine.resume(co)
  elseif n == 1 then
    return coroutine.resume(co, args[1])
  elseif n == 2 then
    return coroutine.resume(co, args[1], args[2])
  elseif n == 3 then
    return coroutine.resume(co, args[1], args[2], args[3])
  elseif n == 4 then
    return coroutine.resume(co, args[1], args[2], args[3], args[4])
  elseif n == 5 then
    return coroutine.resume(co, args[1], args[2], args[3], args[4], args[5])
  else
    return coroutine.resume(co, args[1], args[2], args[3], args[4], args[5], args[6])
  end
end

local resume
resume = function(task)
  local prev_current = current
  current = task
  task.steps = 0
  task.deadline = now() + (task.slice_ms or Async.SLICE_MS)
  extend()
  watch('feed')
  local n = task.nargs or 0
  local ok, signal = resume_args(task.co, task.args or {}, n)
  task.args, task.nargs = nil, nil
  current = prev_current
  if not ok then
    task.error = signal
    finish(task)
  elseif coroutine.status(task.co) == 'dead' then
    finish(task)
  elseif signal == 'cancel' or task.cancelled then
    task.cancelled = true
    finish(task)
  elseif type(signal) == 'table' and signal.await then
    local settled, waiting, pending = false, true, false
    local function resolve(...)
      if settled or task.done then
        return
      end
      settled = true
      task.args, task.nargs = { ... }, select('#', ...)
      if waiting then
        pending = true
      else
        enqueue(task)
      end
    end
    local okw, cancel = pcall(signal.await, resolve)
    waiting = false
    if not okw then
      task.error = cancel
      finish(task)
    elseif pending then
      resume(task)
    else
      task.cancel_hook = not settled and type(cancel) == 'function' and cancel or nil
    end
  elseif type(signal) == 'table' and signal.delay then
    bound:after(signal.delay, function()
      enqueue(task)
    end)
  else
    enqueue(task)
  end
end

pump = function()
  scheduled = false
  local task = table.remove(queue, 1)
  if task then
    task.queued = false
    if not task.done then
      resume(task)
    end
  end
  if #queue > 0 then
    schedule()
  elseif active == 0 then
    watch('stop')
  end
end

Async.bind = function(ctx)
  bound = ctx
end

Async.current = function()
  return current
end

Async.spawn = function(fn, opts, ...)
  opts = opts or {}
  local task = {
    on_done = opts.on_done,
    on_error = opts.on_error,
    on_cancel = opts.on_cancel,
    on_progress = opts.on_progress,
    slice_ms = opts.slice_ms,
    cleanups = {},
    args = { ... },
    nargs = select('#', ...),
    steps = 0,
    done = false,
    cancelled = false,
  }
  task.co = coroutine.create(fn)
  tasks[task] = true
  if active == 0 then
    watch('start')
  end
  active = active + 1
  if not bound then
    enqueue(task)
  else
    resume(task)
  end
  return task
end

Async.cancel = function(task)
  if not task or task.done or task.cancelled then
    return
  end
  task.cancelled = true
  if task.cancel_hook then
    pcall(task.cancel_hook)
    task.cancel_hook = nil
  end
  enqueue(task)
end

Async.cancel_all = function()
  local list = {}
  for task in pairs(tasks) do
    list[#list + 1] = task
  end
  for _, task in ipairs(list) do
    if not task.done then
      task.cancelled = true
      if task.cancel_hook then
        pcall(task.cancel_hook)
        task.cancel_hook = nil
      end
      finish(task)
    end
  end
  queue = {}
  scheduled = false
end

Async.checkpoint = function()
  local task = current
  if not task then
    return false
  end
  if task.cancelled then
    coroutine.yield('cancel')
    return false
  end
  task.steps = task.steps + 1
  if task.steps >= (task.slice_steps or Async.SLICE_STEPS) or (task.deadline and now() >= task.deadline) then
    coroutine.yield('slice')
  end
  return true
end

Async.yield = function()
  if current then
    coroutine.yield('yield')
  end
end

Async.sleep = function(ms)
  if not current then
    return
  end
  coroutine.yield({ delay = math.max(0, tonumber(ms) or 0) })
end

Async.await = function(register)
  if not current then
    return
  end
  return coroutine.yield({ await = register })
end

Async.progress = function(value)
  local task = current
  if task and task.on_progress then
    pcall(task.on_progress, value)
  end
end

Async.pending = function()
  return active
end

Async.cancelled = function()
  return current and current.cancelled or false
end

Async.on_cancel = function(fn)
  if current and type(fn) == 'function' then
    current.cleanups[#current.cleanups + 1] = fn
  end
end

if package and package.loaded then
  package.loaded['src/async.lua'] = Async
end

return Async
