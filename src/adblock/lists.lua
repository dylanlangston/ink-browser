local URL = dofile('src/url.lua')
local Pattern = dofile('src/adblock/pattern.lua')

local Lists = {}

Lists.MAX_ENTRY = 512

local function trim(s)
  return Pattern.trim(s)
end

function Lists.entry_kind(entry)
  entry = trim(entry)
  if entry == '' or #entry > Lists.MAX_ENTRY or entry:find('[%s%c]') then
    return nil
  end
  local scheme = entry:lower():match('^(https?)://')
  if scheme then
    local prefix = entry:sub(-1) == '*'
    local raw = prefix and entry:sub(1, -2) or entry
    if raw:find('*', 1, true) then
      return nil
    end
    local normalized = URL.normalize_url(raw)
    if not normalized then
      return nil
    end
    normalized = normalized:lower():gsub('#.*$', '')
    if prefix then
      return { kind = 'prefix', value = normalized }
    end
    return { kind = 'exact', value = normalized }
  end
  if entry:find('://', 1, true) or entry:find('/', 1, true) or entry:find('*', 1, true) then
    return nil
  end
  local host = entry:gsub('^%.', ''):gsub('%.$', ''):lower()
  if not Pattern.valid_host(host) then
    return nil
  end
  return { kind = 'host', host = host }
end

function Lists.canonical(entry)
  local kind = Lists.entry_kind(entry)
  if not kind then
    return nil
  end
  if kind.kind == 'host' then
    return kind.host
  end
  if kind.kind == 'prefix' then
    return kind.value .. '*'
  end
  return kind.value
end

function Lists.valid_entry(entry)
  return Lists.entry_kind(entry) ~= nil
end

function Lists.parse(text, max_entries, strict)
  local out, seen = {}, {}
  for raw in tostring(text or ''):gmatch('[^,\r\n]+') do
    local entry = trim(raw)
    if entry ~= '' then
      local canonical = Lists.canonical(entry)
      if canonical then
        if not seen[canonical] then
          if #out >= (max_entries or 32) then
            if strict then
              return nil, 'too_many'
            end
          else
            out[#out + 1] = canonical
            seen[canonical] = true
          end
        end
      elseif strict then
        return nil, 'invalid'
      end
    end
  end
  return out
end

function Lists.match(entries, ctx)
  if type(entries) ~= 'table' or not ctx then
    return false
  end
  for _, entry in ipairs(entries) do
    local kind = Lists.entry_kind(entry)
    if kind then
      if kind.kind == 'host' then
        if Pattern.host_suffix(ctx.host, kind.host) then
          return true
        end
      elseif kind.kind == 'exact' then
        if ctx.url == kind.value then
          return true
        end
      elseif kind.kind == 'prefix' then
        if ctx.url:sub(1, #kind.value) == kind.value then
          return true
        end
      end
    end
  end
  return false
end

return Lists
