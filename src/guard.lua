local LOG = dofile('src/log.lua')

local Guard = {}

Guard.trace = function(err)
  if debug and debug.traceback then
    return debug.traceback(tostring(err), 2)
  end
  return tostring(err)
end

Guard.safe = function(fn, ...)
  local ok, first = xpcall(fn, Guard.trace, ...)
  if not ok then
    LOG.error('crash', first)
    LOG.flush()
    return nil
  end
  return first
end

Guard.run = function(fn, ...)
  local ok, first = xpcall(fn, Guard.trace, ...)
  if not ok then
    LOG.error('crash', first)
    LOG.flush()
    error(first, 0)
  end
  return first
end

return Guard
