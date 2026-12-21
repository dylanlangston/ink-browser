local URL = dofile('src/url.lua')

local Settings = {}

Settings.FILE = 'settings.cfg'
Settings.DEFAULT_HOME = 'https://m.wikipedia.com/'
Settings.DEFAULT_ENGINE = 'ddg'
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

function Settings.engine_by_id(id)
  for _, engine in ipairs(Settings.ENGINES) do
    if engine.id == id then
      return engine
    end
  end
  return nil
end

function Settings.default()
  return { home = Settings.DEFAULT_HOME, engine = Settings.DEFAULT_ENGINE, adblock = true }
end

function Settings.adblock_enabled(cfg)
  return not (cfg and cfg.adblock == false)
end

function Settings.load(ctx)
  local cfg = Settings.default()
  if not (ctx and ctx.files) then
    return cfg
  end
  pcall(function()
    local files = ctx.files
    local size = tonumber(files:size(Settings.FILE) or 0)
    if size <= 0 or size > 4096 then
      return
    end
    local text = files:read(Settings.FILE, 0, size)
    if type(text) ~= 'string' then
      return
    end
    for key, value in text:gmatch('([%w_]+)=([^\r\n]*)') do
      if key == 'home' then
        local url = URL.normalize_url(value)
        if url then
          cfg.home = url
        end
      elseif key == 'engine' and Settings.engine_by_id(value) then
        cfg.engine = value
      elseif key == 'adblock' then
        if value == 'on' or value == 'true' or value == '1' then
          cfg.adblock = true
        elseif value == 'off' or value == 'false' or value == '0' then
          cfg.adblock = false
        end
      end
    end
  end)
  return cfg
end

function Settings.save(ctx, cfg)
  if not (ctx and ctx.files) or not cfg then
    return false
  end
  local home = URL.normalize_url(cfg.home) or Settings.DEFAULT_HOME
  local engine = Settings.engine_by_id(cfg.engine) and cfg.engine or Settings.DEFAULT_ENGINE
  local adblock = Settings.adblock_enabled(cfg)
  local ok = pcall(function()
    ctx.files:write(
      Settings.FILE,
      'home=' .. home .. '\nengine=' .. engine .. '\nadblock=' .. (adblock and 'on' or 'off') .. '\n'
    )
  end)
  return ok
end

function Settings.search_url(cfg, query)
  local id = cfg and cfg.engine or Settings.DEFAULT_ENGINE
  local engine = Settings.engine_by_id(id) or Settings.engine_by_id(Settings.DEFAULT_ENGINE)
  return engine.prefix .. URL.urlencode(query)
end

return Settings
