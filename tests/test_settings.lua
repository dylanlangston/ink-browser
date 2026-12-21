local Settings = dofile('src/settings.lua')

local files = {}
local ctx = {
  files = {
    size = function(_, name)
      return #(files[name] or '')
    end,
    read = function(_, name, offset, len)
      return (files[name] or ''):sub(offset + 1, offset + len)
    end,
    write = function(_, name, data)
      files[name] = data
      return true
    end,
  },
}

local cfg = Settings.load(ctx)
eq(cfg.home, Settings.DEFAULT_HOME, 'default home')
eq(cfg.engine, 'ddg', 'default engine is DuckDuckGo Lite')
eq(
  Settings.search_url(cfg, 'web browser'),
  'https://lite.duckduckgo.com/lite/?q=web%20browser',
  'duckduckgo lite search url'
)
eq(Settings.search_url(cfg, 'a&b'), 'https://lite.duckduckgo.com/lite/?q=a%26b', 'search query escaped')
cfg.home = 'https://example.org/'
cfg.engine = 'frogfind'
check(Settings.save(ctx, cfg), 'save settings')
local loaded = Settings.load(ctx)
eq(loaded.home, 'https://example.org/', 'saved home restored')
eq(loaded.engine, 'frogfind', 'saved engine restored')
eq(Settings.search_url(loaded, 'cats'), 'https://frogfind.com/?q=cats', 'frogfind search url')
eq(
  Settings.search_url({ engine = 'baidu' }, 'web browser'),
  'https://www.baidu.com/s?wd=web%20browser',
  'baidu search url'
)
eq(
  Settings.search_url({ engine = 'yandex' }, 'web browser'),
  'https://yandex.com/search/?text=web%20browser',
  'yandex search url'
)
eq(
  Settings.search_url({ engine = 'naver' }, 'web browser'),
  'https://search.naver.com/search.naver?query=web%20browser',
  'naver search url'
)
eq(
  Settings.search_url({ engine = 'seznam' }, 'web browser'),
  'https://search.seznam.cz/?q=web%20browser',
  'seznam search url'
)
eq(
  Settings.search_url({ engine = 'yahoojp' }, 'web browser'),
  'https://search.yahoo.co.jp/search?p=web%20browser',
  'yahoo japan search url'
)
files[Settings.FILE] = 'home=javascript:alert(1)\nengine=bogus\n'
local invalid = Settings.load(ctx)
eq(invalid.home, Settings.DEFAULT_HOME, 'invalid home ignored')
eq(invalid.engine, Settings.DEFAULT_ENGINE, 'invalid engine ignored')
