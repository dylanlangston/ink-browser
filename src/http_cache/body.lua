local Files = dofile('src/web_files.lua')
local Index = dofile('src/http_cache/index.lua')

local Body = {}

local function read_body(ctx, entry)
  if entry.body then
    return entry.body
  end
  if not (ctx and ctx.files and entry.file) or entry.size > Index.MAX_MEMORY_BYTES then
    return nil
  end
  local text = Files.read(ctx, entry.file, Index.MAX_MEMORY_BYTES)
  return type(text) == 'string' and text or nil
end

local function write_to_reader(reader, name, text)
  if not reader then
    return false
  end
  local at = 1
  while at <= #text do
    local part = text:sub(at, at + Files.CHUNK - 1)
    local ok, res
    if at == 1 then
      ok, res = pcall(function()
        return reader:write(name, part)
      end)
    else
      ok, res = pcall(function()
        return reader:append(name, part)
      end)
    end
    if not ok or res == false then
      return false
    end
    at = at + #part
  end
  return true
end

local function replay_save(ctx, entry, save)
  local reader = save.to == 'storage' and ctx.storage or ctx.files
  if not reader then
    return nil, 'io_error'
  end
  if entry.size > (save.max_bytes or 786432) then
    return nil, 'too_large'
  end
  if not save.keep then
    if entry.size > Index.MAX_MEMORY_BYTES then
      return nil, 'too_large'
    end
    local body = read_body(ctx, entry)
    if not body then
      return nil, 'io_error'
    end
    return body
  end
  pcall(function()
    if reader.remove then
      reader:remove(save.name)
    end
  end)
  if entry.body then
    if not write_to_reader(reader, save.name, entry.body) then
      return nil, 'io_error'
    end
    return nil, nil, entry.size
  end
  if not (ctx.files and entry.file) then
    return nil, 'io_error'
  end
  local at = 0
  while at < entry.size do
    local want = math.min(Files.CHUNK, entry.size - at)
    local ok, data = pcall(function()
      return ctx.files:read(entry.file, at, want)
    end)
    if not ok or type(data) ~= 'string' or data == '' then
      return nil, 'io_error'
    end
    local wok, res
    if at == 0 then
      wok, res = pcall(function()
        return reader:write(save.name, data)
      end)
    else
      wok, res = pcall(function()
        return reader:append(save.name, data)
      end)
    end
    if not wok or res == false then
      return nil, 'io_error'
    end
    at = at + #data
  end
  return nil, nil, entry.size
end

function Body.replay(ctx, entry, save)
  if not entry then
    return nil, 'io_error'
  end
  local headers = Index.full_headers(entry)
  if save then
    local data, err, size = replay_save(ctx, entry, save)
    if err then
      return nil, err, headers, entry.size
    end
    return data, nil, headers, size, entry.status or 200
  end
  local body = read_body(ctx, entry)
  if not body then
    return nil, 'io_error', headers, entry.size
  end
  return body, nil, headers, nil, entry.status or 200
end

return Body
