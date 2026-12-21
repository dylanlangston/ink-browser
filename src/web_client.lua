local V = dofile('src/js/values.lua')
local NET = dofile('src/net.lua')

local Client = {}

function Client.new(rt, doc, ctx, page)
  local self = { rt = rt, doc = doc, ctx = ctx, page = page, entries = {} }

  function self.schedule(fn)
    if page and page.schedule then
      local ok = pcall(page.schedule, fn)
      if ok then
        return
      end
    end
    if ctx and ctx.after then
      local ok = pcall(ctx.after, ctx, 1, fn)
      if ok then
        return
      end
    end
    pcall(fn)
  end

  local function remove(entry)
    for i = 1, #self.entries do
      if self.entries[i] == entry then
        table.remove(self.entries, i)
        break
      end
    end
  end

  local function finish(entry)
    if entry.finished then
      return
    end
    entry.finished = true
    remove(entry)
  end

  function self.request(url, opts, cb)
    if page and page.mark_active then
      page.mark_active()
    end
    local entry = { cancelled = false, finished = false }
    self.entries[#self.entries + 1] = entry
    entry.cancel = function()
      if entry.cancelled then
        return
      end
      entry.cancelled = true
      if entry.job then
        pcall(entry.job)
      end
      finish(entry)
    end
    if not (ctx and ctx.net) then
      self.schedule(function()
        if entry.cancelled then
          return
        end
        finish(entry)
        cb(nil, 'network')
      end)
      return entry
    end
    local called = false
    local function callback(body, err, headers, nbytes, status, final_url)
      if called then
        return
      end
      called = true
      if entry.cancelled or (page and page.cancelled) then
        finish(entry)
        return
      end
      self.schedule(function()
        entry.job = nil
        if entry.cancelled or (page and page.cancelled) then
          finish(entry)
          return
        end
        finish(entry)
        cb(body, err, headers, nbytes, status, final_url)
      end)
    end
    local ok, job = pcall(NET.get, ctx, url, opts, callback)
    if not ok then
      self.schedule(function()
        if entry.cancelled then
          return
        end
        finish(entry)
        cb(nil, 'network')
      end)
    else
      entry.job = job
      if entry.cancelled and job then
        pcall(job)
      end
    end
    return entry
  end

  function self.cancel_all()
    local list = {}
    for i = 1, #self.entries do
      list[i] = self.entries[i]
    end
    for _, entry in ipairs(list) do
      entry.cancel()
    end
    self.entries = {}
  end

  if page then
    page.cancel_web = function()
      self.cancel_all()
    end
  end
  return self
end

return Client
