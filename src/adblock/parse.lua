local Pattern = dofile('src/adblock/pattern.lua')

local Parse = {}

Parse.MAX_BYTES = 262144
Parse.MAX_NETWORK = 512
Parse.MAX_COSMETIC = 256

local LOCAL_NAMES = {
  localhost = true,
  ['localhost.localdomain'] = true,
  broadcasthost = true,
  ['ip6-localhost'] = true,
  ['ip6-loopback'] = true,
  ['local'] = true,
}

function Parse.empty()
  return {
    hosts = {},
    rules = {},
    exception_hosts = {},
    exceptions = {},
    classes = {},
    ids = {},
    counts = {
      hosts = 0,
      network = 0,
      exceptions = 0,
      classes = 0,
      ids = 0,
      cosmetic = 0,
      total = 0,
      truncated = false,
    },
  }
end

local function is_ip(token)
  if token:match('^%d+%.%d+%.%d+%.%d+$') then
    return true
  end
  return token:find(':', 1, true) ~= nil and token:match('^[%x:]+$') ~= nil
end

function Parse.compile(text)
  if type(text) ~= 'string' then
    return nil, 'empty'
  end
  if #text > Parse.MAX_BYTES then
    return nil, 'too_large'
  end
  local out = Parse.empty()
  local counts = out.counts
  local net_count, cos_count = 0, 0

  local function add_host(host)
    if LOCAL_NAMES[host] or not Pattern.valid_host(host) then
      return
    end
    if out.hosts[host] then
      return
    end
    if net_count >= Parse.MAX_NETWORK then
      counts.truncated = true
      return
    end
    out.hosts[host] = true
    net_count = net_count + 1
    counts.hosts = counts.hosts + 1
  end

  local function add_network(raw, exception)
    local rule = Pattern.compile_network(raw)
    if not rule then
      return
    end
    if rule.kind == 'host' then
      local hosts = exception and out.exception_hosts or out.hosts
      if hosts[rule.host] then
        return
      end
      if net_count >= Parse.MAX_NETWORK then
        counts.truncated = true
        return
      end
      hosts[rule.host] = true
      net_count = net_count + 1
      if exception then
        counts.exceptions = counts.exceptions + 1
      else
        counts.hosts = counts.hosts + 1
      end
      return
    end
    if net_count >= Parse.MAX_NETWORK then
      counts.truncated = true
      return
    end
    local list = exception and out.exceptions or out.rules
    list[#list + 1] = rule
    net_count = net_count + 1
    if exception then
      counts.exceptions = counts.exceptions + 1
    else
      counts.network = counts.network + 1
    end
  end

  local function add_cosmetic(selector, is_id)
    if #selector > 128 or selector == '' or selector:find('[^%w_%-]') then
      return
    end
    selector = selector:lower()
    local set = is_id and out.ids or out.classes
    if set[selector] then
      return
    end
    if cos_count >= Parse.MAX_COSMETIC then
      counts.truncated = true
      return
    end
    set[selector] = true
    cos_count = cos_count + 1
    if is_id then
      counts.ids = counts.ids + 1
    else
      counts.classes = counts.classes + 1
    end
  end

  local function parse_line(line)
    if line:sub(1, 1) == '[' then
      return
    end
    if line:sub(1, 1) == '#' then
      if line:sub(1, 3) == '##.' then
        add_cosmetic(line:sub(4), false)
      elseif line:sub(1, 3) == '###' then
        add_cosmetic(line:sub(4), true)
      elseif line:sub(1, 2) == '##' then
        local selector = line:sub(3)
        if selector:match('^[%w_%-]+$') then
          add_cosmetic(selector, true)
        end
      end
      return
    end
    if line:find('#@#', 1, true) or line:find('##', 1, true) then
      return
    end
    local first, rest = line:match('^(%S+)%s*(.*)$')
    if not first then
      return
    end
    if is_ip(first) then
      rest = rest:gsub('%s*#.*$', '')
      for token in rest:gmatch('%S+') do
        add_host(token:gsub('^%.', ''):gsub('%.$', ''):lower())
      end
      return
    end
    if line:find('%s', 1) then
      line = line:gsub('%s+#.*$', '')
      if line:find('%s', 1) then
        return
      end
    end
    local exception = false
    if line:sub(1, 2) == '@@' then
      exception = true
      line = line:sub(3)
    end
    if line == '' then
      return
    end
    add_network(line, exception)
  end

  local first_line = true
  for raw in text:gmatch('[^\r\n]+') do
    local line = Pattern.trim(raw)
    if first_line then
      line = line:gsub('^\239\187\191', '')
      first_line = false
    end
    if line ~= '' and line:sub(1, 1) ~= '!' then
      parse_line(line)
    end
  end
  counts.cosmetic = counts.classes + counts.ids
  counts.total = net_count + cos_count
  return out
end

return Parse
