local Files = dofile('src/web_files.lua')
local Codec = dofile('src/web_codec.lua')
local Parse = dofile('src/cookies/parse.lua')

local Store = {}

Store.FILE = 'cookies.txt'
Store.MAX_COOKIES = 48
Store.MAX_PER_HOST = 24
Store.MAX_NAME = 128
Store.MAX_VALUE = 1024
Store.MAX_PATH = 256
Store.MAX_DOMAIN = 255
Store.MAX_HEADER = 4096
Store.MAX_FILE = 131072
Store.FALLBACK_EPOCH = 1767225600

local states = setmetatable({}, { __mode = 'k' })
local fallback_ctx = {}

function Store.state_for(ctx)
  if type(ctx) ~= 'table' then
    ctx = fallback_ctx
  end
  local state = states[ctx]
  if not state then
    state = { loaded = false, entries = {}, seq = 0, wall_offset = nil }
    states[ctx] = state
  end
  return state
end

function Store.clock_ms(ctx)
  local ms = 0
  if ctx and ctx.clock then
    pcall(function()
      ms = tonumber(ctx.clock:millis()) or 0
    end)
  end
  return ms
end

function Store.now_epoch(state, ctx)
  local ms = Store.clock_ms(ctx)
  if state.wall_offset then
    return state.wall_offset + ms / 1000
  end
  if ms > 1000000000000 then
    return ms / 1000
  end
  return Store.FALLBACK_EPOCH
end

function Store.observe_date(state, ctx, value)
  local epoch = Parse.date(value)
  if epoch then
    state.wall_offset = epoch - Store.clock_ms(ctx) / 1000
  end
end

function Store.expired(state, ctx, entry)
  local ms = Store.clock_ms(ctx)
  if entry.expires_mono and ms >= entry.expires_mono then
    return true
  end
  if entry.expires then
    return entry.expires <= Store.now_epoch(state, ctx)
  end
  return false
end

function Store.persist(ctx, state)
  if not (ctx and ctx.files) then
    return true
  end
  if #state.entries == 0 then
    Files.remove(ctx, Store.FILE)
    return true
  end
  local sorted = {}
  for i, entry in ipairs(state.entries) do
    sorted[i] = entry
  end
  table.sort(sorted, function(a, b)
    return a.seq < b.seq
  end)
  local lines = {}
  for _, e in ipairs(sorted) do
    lines[#lines + 1] = table.concat({
      Codec.field(e.domain),
      e.host_only and '1' or '0',
      Codec.field(e.path),
      e.http_only and '1' or '0',
      e.secure and '1' or '0',
      tostring(e.expires or 0),
      tostring(e.expires_mono or 0),
      tostring(e.seq),
      Codec.field(e.name),
      Codec.field(e.value),
    }, '\t')
  end
  return Files.write(ctx, Store.FILE, table.concat(lines, '\n') .. '\n', Store.MAX_FILE) == true
end

function Store.load(ctx, state)
  if not (ctx and ctx.files) then
    return
  end
  local text, err = Files.read(ctx, Store.FILE, Store.MAX_FILE)
  if type(text) ~= 'string' then
    if err == 'too_large' then
      Files.remove(ctx, Store.FILE)
    end
    return
  end
  local loaded = {}
  for line in text:gmatch('[^\n]+') do
    local f = Parse.split_fields(line)
    if #f >= 10 then
      local entry = {
        domain = Codec.unfield(f[1]),
        host_only = f[2] == '1',
        path = Codec.unfield(f[3]),
        http_only = f[4] == '1',
        secure = f[5] == '1',
        expires = tonumber(f[6]),
        expires_mono = tonumber(f[7]),
        seq = tonumber(f[8]) or 0,
        name = Codec.unfield(f[9]),
        value = Codec.unfield(f[10]),
      }
      if entry.expires == 0 then
        entry.expires = nil
      end
      if entry.expires_mono == 0 then
        entry.expires_mono = nil
      end
      if
        entry.domain ~= ''
        and #entry.domain <= Store.MAX_DOMAIN
        and entry.path:sub(1, 1) == '/'
        and #entry.path <= Store.MAX_PATH
        and entry.name ~= ''
        and #entry.name <= Store.MAX_NAME
        and #entry.value <= Store.MAX_VALUE
        and not Store.expired(state, ctx, entry)
      then
        if #loaded < Store.MAX_COOKIES then
          loaded[#loaded + 1] = entry
        end
        if entry.seq > state.seq then
          state.seq = entry.seq
        end
      end
    end
  end
  state.entries = loaded
end

function Store.ensure(ctx)
  local state = Store.state_for(ctx)
  if not state.loaded then
    state.loaded = true
    Store.load(ctx, state)
  end
  return state
end

function Store.remove_matching(state, name, domain, path)
  local removed = false
  for i = #state.entries, 1, -1 do
    local e = state.entries[i]
    if e.name == name and e.domain == domain and e.path == path then
      table.remove(state.entries, i)
      removed = true
    end
  end
  return removed
end

function Store.find_oldest(state, domain)
  local best, best_i
  for i, e in ipairs(state.entries) do
    if (not domain or e.domain == domain) and (not best or e.seq < best.seq) then
      best, best_i = e, i
    end
  end
  if best_i then
    table.remove(state.entries, best_i)
  end
end

return Store
