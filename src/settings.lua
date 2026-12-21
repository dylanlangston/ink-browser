local URL = dofile('src/url.lua')
local I18N = dofile('src/i18n.lua')
local LOG = dofile('src/log.lua')
local Lists = dofile('src/adblock/lists.lua')

local Settings = {}

Settings.FILE = 'settings.cfg'
Settings.DEFAULT_HOME = 'https://m.wikipedia.com/'
Settings.DEFAULT_ENGINE = 'ddg'
Settings.DEFAULT_LANG = 'auto'
Settings.DEFAULT_THEME = 'auto'
Settings.DEFAULT_LOG = 'info'
Settings.DEFAULT_STARTUP = 'home'
Settings.DEFAULT_ZOOM = 100
Settings.ZOOMS = { 100, 125, 150 }
Settings.ENGINES = {
  { id = 'ddg', label = 'DuckDuckGo Lite', prefix = 'https://lite.duckduckgo.com/lite/?q=' },
  { id = 'frogfind', label = 'FrogFind', prefix = 'https://frogfind.com/?q=' },
  { id = 'wikipedia', label = 'Wikipedia', prefix = 'https://en.wikipedia.org/w/index.php?search=' },
  { id = 'bing', label = 'Bing', prefix = 'https://www.bing.com/search?q=' },
  { id = 'yandex', label = 'Yandex', prefix = 'https://yandex.com/search/?text=' },
  { id = 'baidu', label = 'Baidu', prefix = 'https://www.baidu.com/s?wd=' },
  { id = 'naver', label = 'Naver', prefix = 'https://search.naver.com/search.naver?query=' },
  { id = 'seznam', label = 'Seznam', prefix = 'https://search.seznam.cz/?q=' },
  { id = 'yahoojp', label = 'Yahoo Japan', prefix = 'https://search.yahoo.co.jp/search?p=' },
}

Settings.MAX_FILE_BYTES = 49152
Settings.MAX_ADBLOCK_ENTRIES = 32
Settings.MAX_ADBLOCK_URL = 512
Settings.MAX_CUSTOM_ENGINES = 8
Settings.MAX_ENGINE_NAME = 64
Settings.MAX_ENGINE_URL = 1024

local MAX_SITES = 32
local MAX_FILE_BYTES = Settings.MAX_FILE_BYTES

local function valid_language(value)
  for _, entry in ipairs(I18N.languages) do
    if entry[1] == value then
      return true
    end
  end
  return false
end

local function valid_theme(value)
  return value == 'auto' or value == 'light' or value == 'dark'
end

local function valid_log(value)
  return type(value) == 'string' and LOG.RANK[value] ~= nil
end

local function valid_startup(value)
  return value == 'home' or value == 'last'
end

function Settings.next_startup(value)
  return value == 'last' and 'home' or 'last'
end

function Settings.custom_engines(cfg)
  local list = cfg and cfg.custom_engines
  if type(list) == 'table' then
    return list
  end
  return {}
end

function Settings.engine_by_id(id, cfg)
  for _, engine in ipairs(Settings.ENGINES) do
    if engine.id == id then
      return engine
    end
  end
  for _, engine in ipairs(Settings.custom_engines(cfg)) do
    if engine.id == id then
      return engine
    end
  end
  return nil
end

local function valid_engine_label(name)
  name = URL.trim(name)
  if #name < 1 or #name > Settings.MAX_ENGINE_NAME then
    return false
  end
  if name:find('[%c\t\r\n]') then
    return false
  end
  return true
end

local function valid_engine_template(raw)
  local template = URL.trim(raw)
  if #template < 1 or #template > Settings.MAX_ENGINE_URL then
    return nil
  end
  if template:find('[%s%c]') then
    return nil
  end
  if template:sub(1, 7) ~= 'http://' and template:sub(1, 8) ~= 'https://' then
    return nil
  end
  local marker = template:find('{query}', 1, true)
  local sample
  if marker then
    sample = template:sub(1, marker - 1) .. 'test' .. template:sub(marker + 7)
  else
    marker = template:find('%s', 1, true)
    if not marker then
      return nil
    end
    sample = template:sub(1, marker - 1) .. 'test' .. template:sub(marker + 2)
  end
  local normalized = URL.normalize_url(sample)
  if not normalized then
    return nil
  end
  return template
end

function Settings.valid_engine_url(value)
  return valid_engine_template(value) ~= nil
end

function Settings.add_custom_engine(cfg, name, raw_url)
  if not cfg then
    return false, 'invalid'
  end
  name = URL.trim(name)
  if not valid_engine_label(name) then
    return false, 'name'
  end
  local template = valid_engine_template(raw_url)
  if not template then
    return false, 'url'
  end
  cfg.custom_engines = cfg.custom_engines or {}
  if #cfg.custom_engines >= Settings.MAX_CUSTOM_ENGINES then
    return false, 'limit'
  end
  local lowered = name:lower()
  for _, engine in ipairs(cfg.custom_engines) do
    if engine.label:lower() == lowered then
      return false, 'duplicate'
    end
  end
  local n = 1
  while Settings.engine_by_id('custom_' .. n, cfg) do
    n = n + 1
  end
  local id = 'custom_' .. n
  cfg.custom_engines[#cfg.custom_engines + 1] = { id = id, label = name, template = template }
  cfg.engine = id
  return true, id
end

function Settings.clear_custom_engines(cfg)
  if not cfg then
    return false
  end
  cfg.custom_engines = {}
  if not Settings.engine_by_id(cfg.engine) then
    cfg.engine = Settings.DEFAULT_ENGINE
  end
  return true
end

function Settings.zoom_valid(level)
  level = tonumber(level)
  for _, value in ipairs(Settings.ZOOMS) do
    if value == level then
      return true
    end
  end
  return false
end

function Settings.next_zoom(level)
  level = tonumber(level) or Settings.DEFAULT_ZOOM
  for i, value in ipairs(Settings.ZOOMS) do
    if value == level then
      return Settings.ZOOMS[(i % #Settings.ZOOMS) + 1]
    end
  end
  return Settings.DEFAULT_ZOOM
end

local function valid_host(host)
  return type(host) == 'string' and #host > 0 and #host <= 255 and not host:find('[%s=]')
end

local function site_entry(cfg, host)
  local sites = cfg and cfg.sites
  if type(sites) ~= 'table' or not valid_host(host) then
    return nil
  end
  local entry = sites[host]
  return type(entry) == 'table' and entry or nil
end

function Settings.zoom_for(cfg, host)
  local entry = site_entry(cfg, host)
  local zoom = entry and tonumber(entry.zoom)
  if Settings.zoom_valid(zoom) then
    return zoom
  end
  return Settings.DEFAULT_ZOOM
end

function Settings.mode_for(cfg, host)
  local entry = site_entry(cfg, host)
  if not entry then
    return 'mobile'
  end
  if entry.mode == 'text' then
    return 'text'
  end
  if entry.desktop == true or entry.mode == 'desktop' then
    return 'desktop'
  end
  return 'mobile'
end

function Settings.desktop_for(cfg, host)
  return Settings.mode_for(cfg, host) == 'desktop'
end

function Settings.text_only_for(cfg, host)
  return Settings.mode_for(cfg, host) == 'text'
end

local function valid_mode(mode)
  return mode == 'mobile' or mode == 'desktop' or mode == 'text'
end

local function store_site(cfg, host, zoom, mode)
  mode = mode or 'mobile'
  if not cfg or not valid_host(host) or not valid_mode(mode) then
    return false
  end
  cfg.sites = cfg.sites or {}
  if zoom == Settings.DEFAULT_ZOOM and mode == 'mobile' then
    cfg.sites[host] = nil
    return true
  end
  if not cfg.sites[host] then
    local count = 0
    for _ in pairs(cfg.sites) do
      count = count + 1
    end
    if count >= MAX_SITES then
      return false
    end
  end
  local entry = { zoom = zoom, desktop = mode == 'desktop' }
  if mode == 'text' then
    entry.mode = 'text'
  end
  cfg.sites[host] = entry
  return true
end

function Settings.set_zoom(cfg, host, zoom)
  zoom = tonumber(zoom)
  if not cfg or not valid_host(host) or not Settings.zoom_valid(zoom) then
    return false
  end
  return store_site(cfg, host, zoom, Settings.mode_for(cfg, host))
end

function Settings.set_desktop(cfg, host, on)
  if not cfg or not valid_host(host) then
    return false
  end
  return store_site(cfg, host, Settings.zoom_for(cfg, host), on and 'desktop' or 'mobile')
end

function Settings.set_mode(cfg, host, mode)
  if not cfg or not valid_host(host) or not valid_mode(mode) then
    return false
  end
  return store_site(cfg, host, Settings.zoom_for(cfg, host), mode)
end

function Settings.default()
  return {
    home = Settings.DEFAULT_HOME,
    engine = Settings.DEFAULT_ENGINE,
    adblock = true,
    adblock_url = '',
    adblock_blacklist = {},
    adblock_whitelist = {},
    lang = Settings.DEFAULT_LANG,
    theme = Settings.DEFAULT_THEME,
    log = Settings.DEFAULT_LOG,
    startup = Settings.DEFAULT_STARTUP,
    sites = {},
    custom_engines = {},
  }
end

function Settings.adblock_enabled(cfg)
  return not (cfg and cfg.adblock == false)
end

function Settings.adblock_url(cfg)
  local value = cfg and cfg.adblock_url
  if type(value) == 'string' and Settings.valid_adblock_url(value) then
    return URL.normalize_url(value) or ''
  end
  return ''
end

function Settings.valid_adblock_url(value)
  if type(value) ~= 'string' then
    return false
  end
  local s = URL.trim(value)
  if s == '' or #s > Settings.MAX_ADBLOCK_URL or s:find('%s') or s:find('*', 1, true) then
    return false
  end
  local normalized = URL.normalize_url(s)
  return normalized ~= nil and #normalized <= Settings.MAX_ADBLOCK_URL
end

function Settings.set_adblock_url(cfg, value)
  if not cfg then
    return false
  end
  local s = URL.trim(value or '')
  if s == '' then
    cfg.adblock_url = ''
    return true
  end
  if not Settings.valid_adblock_url(s) then
    return false
  end
  cfg.adblock_url = URL.normalize_url(s)
  return true
end

local function entry_list(cfg, key)
  local list = cfg and cfg[key]
  if type(list) == 'table' then
    return list
  end
  return {}
end

function Settings.adblock_blacklist(cfg)
  return entry_list(cfg, 'adblock_blacklist')
end

function Settings.adblock_whitelist(cfg)
  return entry_list(cfg, 'adblock_whitelist')
end

local function set_entries(cfg, key, text)
  if not cfg then
    return false, 'invalid'
  end
  local entries, err = Lists.parse(text, Settings.MAX_ADBLOCK_ENTRIES, true)
  if not entries then
    return false, err
  end
  cfg[key] = entries
  return true
end

function Settings.set_adblock_blacklist(cfg, text)
  return set_entries(cfg, 'adblock_blacklist', text)
end

function Settings.set_adblock_whitelist(cfg, text)
  return set_entries(cfg, 'adblock_whitelist', text)
end

local function add_entries(dest, entries)
  local seen = {}
  for _, entry in ipairs(dest) do
    seen[entry] = true
  end
  for _, entry in ipairs(entries or {}) do
    if #dest >= Settings.MAX_ADBLOCK_ENTRIES then
      break
    end
    if not seen[entry] then
      dest[#dest + 1] = entry
      seen[entry] = true
    end
  end
end

local function parse_site(cfg, value)
  local host, rest = value:match('^([^%s]+)%s*(.*)$')
  if not valid_host(host) or cfg.sites[host] then
    return
  end
  local count = 0
  for _ in pairs(cfg.sites) do
    count = count + 1
  end
  if count >= MAX_SITES then
    return
  end
  local zoom, desktop, mode = Settings.DEFAULT_ZOOM, false, nil
  for key, raw in rest:gmatch('(%w+)=(%S+)') do
    if key == 'zoom' then
      local level = tonumber(raw)
      if Settings.zoom_valid(level) then
        zoom = level
      end
    elseif key == 'desktop' then
      local flag = raw:lower()
      if flag == 'on' or flag == 'true' or flag == '1' then
        desktop = true
      elseif flag == 'off' or flag == 'false' or flag == '0' then
        desktop = false
      end
    elseif key == 'mode' then
      local mode_value = raw:lower()
      if valid_mode(mode_value) then
        mode = mode_value
      end
    end
  end
  local site_mode = mode or (desktop and 'desktop' or 'mobile')
  if zoom ~= Settings.DEFAULT_ZOOM or site_mode ~= 'mobile' then
    local entry = { zoom = zoom, desktop = site_mode == 'desktop' }
    if site_mode == 'text' then
      entry.mode = 'text'
    end
    cfg.sites[host] = entry
  end
end

function Settings.load(ctx)
  local cfg = Settings.default()
  if not (ctx and ctx.files) then
    return cfg
  end
  pcall(function()
    local files = ctx.files
    local size = tonumber(files:size(Settings.FILE) or 0)
    if size <= 0 or size > MAX_FILE_BYTES then
      return
    end
    local text = files:read(Settings.FILE, 0, size)
    if type(text) ~= 'string' then
      return
    end
    local engine_value = nil
    for key, value in text:gmatch('([%w_]+)=([^\r\n]*)') do
      if key == 'home' then
        local url = URL.normalize_url(value)
        if url then
          cfg.home = url
        end
      elseif key == 'engine' then
        engine_value = value
      elseif key == 'custom_engine' then
        local id, label, template = value:match('^([^\t]+)\t([^\t]*)\t([^\t]+)$')
        local count = #cfg.custom_engines
        if
          id
          and count < Settings.MAX_CUSTOM_ENGINES
          and id:match('^custom_%d+$')
          and #id <= 32
          and valid_engine_label(label)
          and valid_engine_template(template)
        then
          local duplicate = false
          for _, entry in ipairs(cfg.custom_engines) do
            if entry.id == id or entry.label:lower() == URL.trim(label):lower() then
              duplicate = true
              break
            end
          end
          if not duplicate then
            cfg.custom_engines[#cfg.custom_engines + 1] = {
              id = id,
              label = URL.trim(label),
              template = valid_engine_template(template),
            }
          end
        end
      elseif key == 'adblock' then
        if value == 'on' or value == 'true' or value == '1' then
          cfg.adblock = true
        elseif value == 'off' or value == 'false' or value == '0' then
          cfg.adblock = false
        end
      elseif key == 'lang' then
        if valid_language(value) then
          cfg.lang = value
        end
      elseif key == 'theme' then
        if valid_theme(value) then
          cfg.theme = value
        end
      elseif key == 'log' then
        if valid_log(value) then
          cfg.log = value
        end
      elseif key == 'startup' then
        if valid_startup(value) then
          cfg.startup = value
        end
      elseif key == 'adblock_url' then
        if Settings.valid_adblock_url(value) then
          cfg.adblock_url = URL.normalize_url(value)
        end
      elseif key == 'adblock_blacklist' or key == 'adblock_whitelist' then
        local entries = Lists.parse(value, Settings.MAX_ADBLOCK_ENTRIES, false)
        add_entries(cfg[key], entries)
      elseif key == 'site' then
        parse_site(cfg, value)
      end
    end
    if engine_value and Settings.engine_by_id(engine_value, cfg) then
      cfg.engine = engine_value
    end
  end)
  return cfg
end

function Settings.save(ctx, cfg)
  if not (ctx and ctx.files) or not cfg then
    return false
  end
  local home = URL.normalize_url(cfg.home) or Settings.DEFAULT_HOME
  local engine = Settings.engine_by_id(cfg.engine, cfg) and cfg.engine or Settings.DEFAULT_ENGINE
  local adblock = Settings.adblock_enabled(cfg)
  local lang = valid_language(cfg.lang) and cfg.lang or Settings.DEFAULT_LANG
  local theme = valid_theme(cfg.theme) and cfg.theme or Settings.DEFAULT_THEME
  local log = valid_log(cfg.log) and cfg.log or Settings.DEFAULT_LOG
  local startup = valid_startup(cfg.startup) and cfg.startup or Settings.DEFAULT_STARTUP
  local lines = {
    'home=' .. home,
    'engine=' .. engine,
    'adblock=' .. (adblock and 'on' or 'off'),
    'lang=' .. lang,
    'theme=' .. theme,
    'log=' .. log,
    'startup=' .. startup,
  }
  local adblock_url = Settings.adblock_url(cfg)
  if adblock_url ~= '' then
    lines[#lines + 1] = 'adblock_url=' .. adblock_url
  end
  local size = 0
  for _, line in ipairs(lines) do
    size = size + #line + 1
  end
  local function append_entries(key, prefix)
    local seen = {}
    local saved = 0
    for _, entry in ipairs(entry_list(cfg, key)) do
      if saved >= Settings.MAX_ADBLOCK_ENTRIES then
        break
      end
      local canonical = Lists.canonical(entry)
      if canonical and not seen[canonical] then
        local line = prefix .. canonical
        if size + #line + 1 > MAX_FILE_BYTES then
          break
        end
        lines[#lines + 1] = line
        size = size + #line + 1
        seen[canonical] = true
        saved = saved + 1
      end
    end
  end
  append_entries('adblock_blacklist', 'adblock_blacklist=')
  append_entries('adblock_whitelist', 'adblock_whitelist=')
  local saved_engines = 0
  for _, entry in ipairs(Settings.custom_engines(cfg)) do
    if saved_engines >= Settings.MAX_CUSTOM_ENGINES then
      break
    end
    local template = valid_engine_template(entry.template)
    if entry.id and entry.id:match('^custom_%d+$') and valid_engine_label(entry.label) and template then
      local line = 'custom_engine=' .. entry.id .. '\t' .. URL.trim(entry.label) .. '\t' .. template
      if size + #line + 1 <= MAX_FILE_BYTES then
        lines[#lines + 1] = line
        size = size + #line + 1
        saved_engines = saved_engines + 1
      end
    end
  end
  local hosts = {}
  for host in pairs(cfg.sites or {}) do
    if valid_host(host) then
      hosts[#hosts + 1] = host
    end
  end
  table.sort(hosts)
  local saved = 0
  for _, host in ipairs(hosts) do
    if saved >= MAX_SITES then
      break
    end
    local entry = cfg.sites[host]
    if type(entry) == 'table' then
      local zoom = Settings.zoom_valid(tonumber(entry.zoom)) and tonumber(entry.zoom) or Settings.DEFAULT_ZOOM
      local mode = Settings.mode_for(cfg, host)
      if zoom ~= Settings.DEFAULT_ZOOM or mode ~= 'mobile' then
        local parts = { 'site=' .. host }
        if zoom ~= Settings.DEFAULT_ZOOM then
          parts[#parts + 1] = 'zoom=' .. zoom
        end
        if mode == 'desktop' then
          parts[#parts + 1] = 'desktop=on'
        elseif mode == 'text' then
          parts[#parts + 1] = 'mode=text'
        end
        local line = table.concat(parts, ' ')
        if size + #line + 1 > MAX_FILE_BYTES then
          break
        end
        lines[#lines + 1] = line
        size = size + #line + 1
        saved = saved + 1
      end
    end
  end
  local ok = pcall(function()
    ctx.files:write(Settings.FILE, table.concat(lines, '\n') .. '\n')
  end)
  return ok
end

function Settings.search_url(cfg, query)
  local id = cfg and cfg.engine or Settings.DEFAULT_ENGINE
  local engine = Settings.engine_by_id(id, cfg) or Settings.engine_by_id(Settings.DEFAULT_ENGINE)
  local encoded = URL.urlencode(query)
  if engine.prefix then
    return engine.prefix .. encoded
  end
  local template = engine.template
  local at = template:find('{query}', 1, true)
  if at then
    return template:sub(1, at - 1) .. encoded .. template:sub(at + 7)
  end
  at = template:find('%s', 1, true)
  if at then
    return template:sub(1, at - 1) .. encoded .. template:sub(at + 2)
  end
  return template .. encoded
end

return Settings
