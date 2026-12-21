local Files = {}

Files.CHUNK = 32768

local function remove_file(ctx, name)
  if ctx and ctx.files and name then
    pcall(function()
      ctx.files:remove(name)
    end)
  end
end

Files.remove = remove_file

function Files.size(ctx, name)
  if not (ctx and ctx.files and name) then
    return 0
  end
  local ok, size = pcall(function()
    return tonumber(ctx.files:size(name) or 0)
  end)
  if not ok then
    return 0
  end
  return size or 0
end

function Files.read(ctx, name, max_bytes)
  if not (ctx and ctx.files and type(name) == 'string') then
    return nil, 'io_error'
  end
  local size = Files.size(ctx, name)
  if size <= 0 then
    return nil, 'empty'
  end
  if max_bytes and size > max_bytes then
    return nil, 'too_large'
  end
  local parts, at = {}, 0
  while at < size do
    local want = math.min(Files.CHUNK, size - at)
    local ok, data = pcall(function()
      return ctx.files:read(name, at, want)
    end)
    if not ok or type(data) ~= 'string' or data == '' then
      return nil, 'io_error'
    end
    parts[#parts + 1] = data
    at = at + #data
  end
  return table.concat(parts), nil, size
end

local function write_chunks(ctx, name, data)
  local at = 1
  while at <= #data do
    local part = data:sub(at, at + Files.CHUNK - 1)
    local ok, res
    if at == 1 then
      ok, res = pcall(function()
        return ctx.files:write(name, part)
      end)
    else
      ok, res = pcall(function()
        return ctx.files:append(name, part)
      end)
    end
    if not ok or res == false then
      return false
    end
    at = at + #part
  end
  return true
end

function Files.write(ctx, name, data, max_bytes)
  if not (ctx and ctx.files and type(name) == 'string') then
    return false, 'io_error'
  end
  data = tostring(data or '')
  if max_bytes and #data > max_bytes then
    return false, 'too_large'
  end
  if data == '' then
    local ok, res = pcall(function()
      return ctx.files:write(name, '')
    end)
    if not ok or res == false then
      return false, 'io_error'
    end
    return true
  end
  local tmp = name .. '.tmp'
  if not write_chunks(ctx, tmp, data) then
    remove_file(ctx, tmp)
    return false, 'io_error'
  end
  if Files.size(ctx, tmp) ~= #data then
    remove_file(ctx, tmp)
    return false, 'io_error'
  end
  remove_file(ctx, name)
  if not write_chunks(ctx, name, data) then
    remove_file(ctx, name)
    remove_file(ctx, tmp)
    return false, 'io_error'
  end
  remove_file(ctx, tmp)
  return true
end

function Files.copy(ctx, src, dst, max_bytes)
  if not (ctx and ctx.files and src and dst) then
    return nil, 'io_error'
  end
  local size = Files.size(ctx, src)
  if size <= 0 then
    return nil, 'empty'
  end
  if max_bytes and size > max_bytes then
    return nil, 'too_large'
  end
  remove_file(ctx, dst)
  local at, wrote = 0, 0
  while at < size do
    local want = math.min(Files.CHUNK, size - at)
    local ok, data = pcall(function()
      return ctx.files:read(src, at, want)
    end)
    if not ok or type(data) ~= 'string' or data == '' then
      remove_file(ctx, dst)
      return nil, 'io_error'
    end
    local wok, res
    if at == 0 then
      wok, res = pcall(function()
        return ctx.files:write(dst, data)
      end)
    else
      wok, res = pcall(function()
        return ctx.files:append(dst, data)
      end)
    end
    if not wok or res == false then
      remove_file(ctx, dst)
      return nil, 'io_error'
    end
    at = at + #data
    wrote = wrote + #data
  end
  return wrote
end

return Files
