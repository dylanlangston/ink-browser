local Data = {}

Data.MAX_BYTES = 32768
Data.MAX_LINES = 512
Data.MAX_KEY = 128
Data.MAX_VALUE = 4096

function Data.normalize_name(name)
  if type(name) ~= 'string' or #name < 1 or #name > 64 then
    return nil
  end
  if name:find('..', 1, true) or not name:match('^[a-z0-9_.-]+$') then
    return nil
  end
  if not (name:match('%.txt$') or name:match('%.tsv$')) then
    return nil
  end
  return name
end

local function package_text(ctx, name)
  local pkg = ctx and ctx.package
  if type(pkg) ~= 'table' or type(pkg.read) ~= 'function' then
    return nil, 'not_found'
  end
  local ok, text = pcall(pkg.read, pkg, name)
  if not ok then
    return nil, 'error'
  end
  if type(text) ~= 'string' or text == '' then
    return nil, 'not_found'
  end
  return text
end

local function data_text(ctx, name)
  local data = ctx and ctx.data
  if type(data) ~= 'table' or type(data.read_text) ~= 'function' then
    return nil, 'not_found'
  end
  local ok, text = pcall(data.read_text, data, name)
  if not ok then
    return nil, 'error'
  end
  if type(text) ~= 'string' or text == '' then
    return nil, 'not_found'
  end
  return text
end

function Data.read(ctx, name, max_bytes)
  name = Data.normalize_name(name)
  if not name then
    return nil, 'invalid_name'
  end
  local text, err = package_text(ctx, name)
  if text == nil then
    text, err = data_text(ctx, name)
  end
  if text == nil then
    return nil, err
  end
  if #text > (max_bytes or Data.MAX_BYTES) then
    return nil, 'too_large'
  end
  return text
end

function Data.override(ctx, name, max_bytes)
  name = Data.normalize_name(name)
  if not name then
    return nil, 'invalid_name'
  end
  local files = ctx and ctx.files
  if not files then
    return nil, 'not_found'
  end
  local ok_exists, exists = pcall(files.exists, files, name)
  if not (ok_exists and exists) then
    return nil, 'not_found'
  end
  local ok_size, size = pcall(files.size, files, name)
  size = ok_size and tonumber(size) or nil
  if not size or size <= 0 then
    return nil, 'empty'
  end
  if size > (max_bytes or Data.MAX_BYTES) then
    return nil, 'too_large'
  end
  local ok_read, chunk = pcall(files.read, files, name, 0, size)
  if not ok_read then
    return nil, 'error'
  end
  if type(chunk) ~= 'string' or #chunk ~= size then
    return nil, 'io_error'
  end
  return chunk
end

function Data.parse_catalog(text)
  local out = {}
  if type(text) ~= 'string' or text == '' or #text > Data.MAX_BYTES then
    return out
  end
  local start, count = 1, 0
  while start <= #text and count < Data.MAX_LINES do
    local nl = text:find('\n', start, true)
    local line, next_start
    if nl then
      line, next_start = text:sub(start, nl - 1), nl + 1
    else
      line, next_start = text:sub(start), #text + 1
    end
    start = next_start
    if line:sub(-1) == '\r' then
      line = line:sub(1, -2)
    end
    if #line > 0 and line:sub(1, 1) ~= '#' then
      local tab = line:find('\t', 1, true)
      if tab then
        local key, value = line:sub(1, tab - 1), line:sub(tab + 1)
        if #key > 0 and #key <= Data.MAX_KEY and #value <= Data.MAX_VALUE and key:match('^[%w_%.%-]+$') then
          out[key] = value
          count = count + 1
        end
      end
    end
  end
  return out
end

return Data
