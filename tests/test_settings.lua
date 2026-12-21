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
eq(cfg.adblock, true, 'adblock is on by default')
eq(cfg.lang, 'auto', 'language defaults to auto')
eq(cfg.theme, 'auto', 'theme defaults to auto')
eq(cfg.log, 'info', 'log level defaults to info')
check(Settings.adblock_enabled(cfg), 'adblock helper defaults on')
eq(
  Settings.search_url(cfg, 'web browser'),
  'https://lite.duckduckgo.com/lite/?q=web%20browser',
  'duckduckgo lite search url'
)
eq(Settings.search_url(cfg, 'a&b'), 'https://lite.duckduckgo.com/lite/?q=a%26b', 'search query escaped')
cfg.home = 'https://example.org/'
cfg.engine = 'frogfind'
cfg.adblock = false
check(Settings.save(ctx, cfg), 'save settings')
check(files[Settings.FILE]:find('adblock=off', 1, true) ~= nil, 'saved adblock off flag written')
local loaded = Settings.load(ctx)
eq(loaded.home, 'https://example.org/', 'saved home restored')
eq(loaded.engine, 'frogfind', 'saved engine restored')
eq(loaded.adblock, false, 'saved adblock restored')
check(not Settings.adblock_enabled(loaded), 'adblock helper reads off')
loaded.adblock = true
check(Settings.save(ctx, loaded), 'save adblock on')
eq(Settings.load(ctx).adblock, true, 'saved adblock on restored')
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
files[Settings.FILE] = 'home=javascript:alert(1)\nengine=bogus\nadblock=maybe\n'
local invalid = Settings.load(ctx)
eq(invalid.home, Settings.DEFAULT_HOME, 'invalid home ignored')
eq(invalid.engine, Settings.DEFAULT_ENGINE, 'invalid engine ignored')
eq(invalid.adblock, true, 'invalid adblock value ignored')

local prefs = Settings.default()
eq(Settings.zoom_for(prefs, 'example.org'), 100, 'default zoom is 100')
eq(Settings.desktop_for(prefs, 'example.org'), false, 'desktop is off by default')
eq(Settings.next_zoom(100), 125, 'zoom cycles 100 to 125')
eq(Settings.next_zoom(125), 150, 'zoom cycles 125 to 150')
eq(Settings.next_zoom(150), 100, 'zoom cycles 150 to 100')
check(not Settings.set_zoom(prefs, 'example.org', 175), 'invalid zoom rejected')
check(Settings.set_zoom(prefs, 'www.example.org', 125), 'site zoom stored')
check(Settings.set_desktop(prefs, 'www.example.org', true), 'site desktop stored')
check(Settings.set_zoom(prefs, 'other.example', 150), 'second site zoom stored')
eq(Settings.zoom_for(prefs, 'www.example.org'), 125, 'site zoom readable')
eq(Settings.desktop_for(prefs, 'www.example.org'), true, 'site desktop readable')
eq(Settings.zoom_for(prefs, 'other.example'), 150, 'other site zoom separate')
eq(Settings.desktop_for(prefs, 'other.example'), false, 'other site desktop separate')
check(Settings.save(ctx, prefs), 'save site preferences')
local raw = files[Settings.FILE]
check(raw:find('site=other.example zoom=150', 1, true) ~= nil, 'site zoom written')
check(raw:find('site=www.example.org zoom=125 desktop=on', 1, true) ~= nil, 'site desktop written')
local restored = Settings.load(ctx)
eq(Settings.zoom_for(restored, 'www.example.org'), 125, 'saved zoom restored')
eq(Settings.desktop_for(restored, 'www.example.org'), true, 'saved desktop restored')
eq(Settings.zoom_for(restored, 'other.example'), 150, 'saved second zoom restored')
check(Settings.set_zoom(restored, 'www.example.org', 100), 'reset site zoom')
check(Settings.set_desktop(restored, 'www.example.org', false), 'reset site desktop')
check(restored.sites['www.example.org'] == nil, 'default site entry removed')
files[Settings.FILE] = 'site= zoom=125\nsite=bad=host zoom=125\nsite=ok.example zoom=999 desktop=maybe\n'
local bad_sites = Settings.load(ctx)
check(bad_sites.sites['bad=host'] == nil, 'malformed site host ignored')
eq(Settings.zoom_for(bad_sites, 'ok.example'), 100, 'invalid site zoom ignored')
eq(Settings.desktop_for(bad_sites, 'ok.example'), false, 'invalid site desktop flag ignored')

files[Settings.FILE] = ''
local stored_prefs = Settings.default()
eq(stored_prefs.lang, 'auto', 'default language is auto')
eq(stored_prefs.theme, 'auto', 'default theme is auto')
eq(stored_prefs.log, 'info', 'default log level is info')
stored_prefs.lang = 'tr'
stored_prefs.theme = 'dark'
stored_prefs.log = 'debug'
check(Settings.save(ctx, stored_prefs), 'save language theme and log')
local text = files[Settings.FILE]
check(text:find('lang=tr', 1, true) ~= nil, 'language written')
check(text:find('theme=dark', 1, true) ~= nil, 'theme written')
check(text:find('log=debug', 1, true) ~= nil, 'log level written')
local restored_prefs = Settings.load(ctx)
eq(restored_prefs.lang, 'tr', 'saved language restored')
eq(restored_prefs.theme, 'dark', 'saved theme restored')
eq(restored_prefs.log, 'debug', 'saved log level restored')

files[Settings.FILE] = 'home=javascript:alert(1)\nlang=zzz\ntheme=neon\nlog=loud\n'
local invalid_prefs = Settings.load(ctx)
eq(invalid_prefs.lang, 'auto', 'invalid language ignored')
eq(invalid_prefs.theme, 'auto', 'invalid theme ignored')
eq(invalid_prefs.log, 'info', 'invalid log level ignored')
