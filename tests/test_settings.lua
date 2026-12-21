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
eq(cfg.startup, Settings.DEFAULT_STARTUP, 'startup defaults to home')
eq(Settings.DEFAULT_STARTUP, 'home', 'default startup mode is home')
eq(Settings.next_startup('home'), 'last', 'startup cycles home to last')
eq(Settings.next_startup('last'), 'home', 'startup cycles last to home')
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
cfg.startup = 'last'
check(Settings.save(ctx, cfg), 'save settings')
check(files[Settings.FILE]:find('adblock=off', 1, true) ~= nil, 'saved adblock off flag written')
check(files[Settings.FILE]:find('startup=last', 1, true) ~= nil, 'saved startup mode written')
local loaded = Settings.load(ctx)
eq(loaded.home, 'https://example.org/', 'saved home restored')
eq(loaded.engine, 'frogfind', 'saved engine restored')
eq(loaded.adblock, false, 'saved adblock restored')
eq(loaded.startup, 'last', 'saved startup mode restored')
check(not Settings.adblock_enabled(loaded), 'adblock helper reads off')
loaded.adblock = true
check(Settings.save(ctx, loaded), 'save adblock on')
eq(Settings.load(ctx).adblock, true, 'saved adblock on restored')
eq(Settings.search_url(loaded, 'cats'), 'https://frogfind.com/?q=cats', 'frogfind search url')
eq(
  Settings.search_url({ engine = 'mojeek' }, 'web browser'),
  'https://www.mojeek.com/search?q=web%20browser',
  'mojeek search url'
)
eq(
  Settings.search_url({ engine = 'yandex' }, 'web browser'),
  'https://lite.duckduckgo.com/lite/?q=web%20browser',
  'removed yandex engine falls back to the default'
)
eq(
  Settings.search_url({ engine = 'baidu' }, 'web browser'),
  'https://lite.duckduckgo.com/lite/?q=web%20browser',
  'removed baidu engine falls back to the default'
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
eq(Settings.mode_for(prefs, 'example.org'), 'mobile', 'mobile mode is default')
eq(Settings.desktop_for(prefs, 'example.org'), false, 'desktop is off by default')
eq(Settings.text_only_for(prefs, 'example.org'), false, 'text only is off by default')
eq(Settings.next_zoom(100), 125, 'zoom cycles 100 to 125')
eq(Settings.next_zoom(125), 150, 'zoom cycles 125 to 150')
eq(Settings.next_zoom(150), 100, 'zoom cycles 150 to 100')
check(not Settings.set_zoom(prefs, 'example.org', 175), 'invalid zoom rejected')
check(Settings.set_zoom(prefs, 'www.example.org', 125), 'site zoom stored')
check(Settings.set_desktop(prefs, 'www.example.org', true), 'site desktop stored')
check(Settings.set_mode(prefs, 'text.example', 'text'), 'site text-only stored')
check(Settings.set_zoom(prefs, 'other.example', 150), 'second site zoom stored')
eq(Settings.zoom_for(prefs, 'www.example.org'), 125, 'site zoom readable')
eq(Settings.desktop_for(prefs, 'www.example.org'), true, 'site desktop readable')
eq(Settings.mode_for(prefs, 'www.example.org'), 'desktop', 'site mode desktop')
eq(Settings.text_only_for(prefs, 'text.example'), true, 'site text-only readable')
eq(Settings.mode_for(prefs, 'other.example'), 'mobile', 'other site stays mobile')
eq(Settings.zoom_for(prefs, 'other.example'), 150, 'other site zoom separate')
eq(Settings.desktop_for(prefs, 'other.example'), false, 'other site desktop separate')
check(Settings.save(ctx, prefs), 'save site preferences')
local raw = files[Settings.FILE]
check(raw:find('site=other.example zoom=150', 1, true) ~= nil, 'site zoom written')
check(raw:find('site=text.example mode=text', 1, true) ~= nil, 'site text-only written')
check(raw:find('site=www.example.org zoom=125 desktop=on', 1, true) ~= nil, 'site desktop written')
local restored = Settings.load(ctx)
eq(Settings.zoom_for(restored, 'www.example.org'), 125, 'saved zoom restored')
eq(Settings.desktop_for(restored, 'www.example.org'), true, 'saved desktop restored')
eq(Settings.mode_for(restored, 'text.example'), 'text', 'saved text-only restored')
eq(Settings.text_only_for(restored, 'text.example'), true, 'saved text-only flag restored')
eq(Settings.zoom_for(restored, 'other.example'), 150, 'saved second zoom restored')
check(Settings.set_zoom(restored, 'www.example.org', 100), 'reset site zoom')
check(Settings.set_desktop(restored, 'www.example.org', false), 'reset site desktop')
check(restored.sites['www.example.org'] == nil, 'default site entry removed')
check(Settings.set_mode(restored, 'text.example', 'mobile'), 'reset site text-only')
check(restored.sites['text.example'] == nil, 'default text-only entry removed')
files[Settings.FILE] =
  'site= zoom=125\nsite=bad=host zoom=125\nsite=ok.example zoom=999 desktop=maybe\nsite=legacy.example desktop=on\nsite=text.example mode=text\n'
local bad_sites = Settings.load(ctx)
check(bad_sites.sites['bad=host'] == nil, 'malformed site host ignored')
eq(Settings.zoom_for(bad_sites, 'ok.example'), 100, 'invalid site zoom ignored')
eq(Settings.desktop_for(bad_sites, 'ok.example'), false, 'invalid site desktop flag ignored')
eq(Settings.mode_for(bad_sites, 'legacy.example'), 'desktop', 'legacy desktop line restores desktop mode')
eq(Settings.mode_for(bad_sites, 'text.example'), 'text', 'mode=text line restores text-only mode')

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

files[Settings.FILE] = 'home=javascript:alert(1)\nlang=zzz\ntheme=neon\nlog=loud\nstartup=bogus\n'
local invalid_prefs = Settings.load(ctx)
eq(invalid_prefs.lang, 'auto', 'invalid language ignored')
eq(invalid_prefs.theme, 'auto', 'invalid theme ignored')
eq(invalid_prefs.log, 'info', 'invalid log level ignored')
eq(invalid_prefs.startup, 'home', 'invalid startup mode ignored')

files[Settings.FILE] = ''
local adblock_cfg = Settings.default()
eq(adblock_cfg.adblock_url, '', 'default blocklist URL empty')
eq(#adblock_cfg.adblock_blacklist, 0, 'default blacklist empty')
eq(#adblock_cfg.adblock_whitelist, 0, 'default whitelist empty')
check(Settings.set_adblock_url(adblock_cfg, 'https://lists.example/abp.txt'), 'valid blocklist URL set')
eq(adblock_cfg.adblock_url, 'https://lists.example/abp.txt', 'blocklist URL stored')
check(not Settings.set_adblock_url(adblock_cfg, 'javascript:alert(1)'), 'javascript URL rejected')
check(
  not Settings.set_adblock_url(adblock_cfg, 'https://lists.example/' .. string.rep('a', 500)),
  'long URL rejected'
)
eq(adblock_cfg.adblock_url, 'https://lists.example/abp.txt', 'invalid URL leaves old value')
local ok_black, black_err = Settings.set_adblock_blacklist(
  adblock_cfg,
  'Blocked.Example, .sub.example.org\nhttps://exact.example/a.js?x=1, https://pfx.example/ads/*'
)
eq(ok_black, true, 'blacklist entries set')
eq(black_err, nil, 'blacklist no error')
eq(#adblock_cfg.adblock_blacklist, 4, 'blacklist comma/newline entries stored')
eq(adblock_cfg.adblock_blacklist[1], 'blocked.example', 'blacklist host canonical')
eq(adblock_cfg.adblock_blacklist[4], 'https://pfx.example/ads/*', 'blacklist prefix canonical')
local ok_white = Settings.set_adblock_whitelist(adblock_cfg, 'safe.example, https://whitelisted.example/page')
eq(ok_white, true, 'whitelist entries set')
eq(#adblock_cfg.adblock_whitelist, 2, 'whitelist entries stored')
local bad_entries, bad_err = Settings.set_adblock_blacklist(adblock_cfg, 'example.com, bad entry')
eq(bad_entries, false, 'invalid blacklist entry rejected')
eq(bad_err, 'invalid', 'invalid blacklist reason')
eq(#adblock_cfg.adblock_blacklist, 4, 'rejected blacklist leaves old entries')
local entries = {}
for i = 1, 33 do
  entries[#entries + 1] = 'h' .. i .. '.example.com'
end
local too_many, too_many_err = Settings.set_adblock_blacklist(adblock_cfg, table.concat(entries, ','))
eq(too_many, false, 'too many blacklist entries rejected')
eq(too_many_err, 'too_many', 'too many blacklist reason')
check(Settings.save(ctx, adblock_cfg), 'save adblock config')
local adblock_raw = files[Settings.FILE]
check(
  adblock_raw:find('adblock_url=https://lists.example/abp.txt', 1, true) ~= nil,
  'blocklist URL persisted'
)
check(adblock_raw:find('adblock_blacklist=blocked.example', 1, true) ~= nil, 'blacklist persisted')
check(adblock_raw:find('adblock_whitelist=safe.example', 1, true) ~= nil, 'whitelist persisted')
local adblock_loaded = Settings.load(ctx)
eq(adblock_loaded.adblock_url, 'https://lists.example/abp.txt', 'blocklist URL restored')
eq(#adblock_loaded.adblock_blacklist, 4, 'blacklist restored')
eq(adblock_loaded.adblock_blacklist[2], 'sub.example.org', 'blacklist host restored')
eq(#adblock_loaded.adblock_whitelist, 2, 'whitelist restored')
eq(adblock_loaded.adblock_whitelist[2], 'https://whitelisted.example/page', 'whitelist URL restored')
check(Settings.set_adblock_url(adblock_loaded, ''), 'empty URL clears setting')
check(Settings.save(ctx, adblock_loaded), 'save cleared URL')
check(not files[Settings.FILE]:find('adblock_url=', 1, true), 'cleared URL not written')
files[Settings.FILE] = table.concat({
  'adblock_url=javascript:alert(1)',
  'adblock_blacklist=good.example, bad entry',
  'adblock_blacklist=GOOD.example',
  'adblock_blacklist=h1.example.com',
  'adblock_blacklist=h2.example.com',
  'adblock_whitelist=allow.example',
}, '\n')
local loaded_mixed = Settings.load(ctx)
eq(loaded_mixed.adblock_url, '', 'invalid saved URL ignored')
eq(#loaded_mixed.adblock_blacklist, 3, 'saved invalid and duplicate list entries ignored')
eq(loaded_mixed.adblock_blacklist[1], 'good.example', 'valid saved entry kept')
eq(#loaded_mixed.adblock_whitelist, 1, 'saved whitelist kept')

files[Settings.FILE] = ''
local custom = Settings.default()
check(
  not Settings.add_custom_engine(custom, '', 'https://search.example/?q={query}'),
  'empty custom engine name rejected'
)
check(
  not Settings.add_custom_engine(custom, 'Bad', 'https://search.example/?q=plain'),
  'custom engine needs a query placeholder'
)
check(
  not Settings.add_custom_engine(custom, 'Bad', 'ftp://search.example/?q={query}'),
  'custom engine needs http or https'
)
local ok_custom, custom_id =
  Settings.add_custom_engine(custom, ' My Search ', 'https://search.example/find?q={query}&lang=en')
check(ok_custom, 'custom search engine added')
eq(custom_id, 'custom_1', 'custom engine id assigned')
eq(custom.engine, 'custom_1', 'new custom engine selected')
eq(
  Settings.search_url(custom, 'a&b'),
  'https://search.example/find?q=a%26b&lang=en',
  'custom {query} search url'
)
check(
  not Settings.add_custom_engine(custom, 'my search', 'https://other.example/?q=%s'),
  'duplicate custom engine name rejected'
)
local ok_percent, percent_id = Settings.add_custom_engine(custom, 'Percent', 'https://pct.example/?s=%s&x=1')
check(ok_percent, 'second custom engine added')
eq(percent_id, 'custom_2', 'second custom engine id assigned')
eq(Settings.search_url(custom, 'cats'), 'https://pct.example/?s=cats&x=1', 'custom %s search url')
check(Settings.save(ctx, custom), 'save custom engines')
raw = files[Settings.FILE]
check(
  raw:find('engine=custom_2', 1, true) ~= nil
    and raw:find(
        'custom_engine=custom_1\tMy Search\thttps://search.example/find?q={query}&lang=en',
        1,
        true
      )
      ~= nil,
  'custom engines written to settings'
)
local restored_custom = Settings.load(ctx)
eq(restored_custom.engine, 'custom_2', 'selected custom engine restored')
eq(#restored_custom.custom_engines, 2, 'custom engines restored')
eq(
  Settings.search_url(restored_custom, 'a&b'),
  'https://pct.example/?s=a%26b&x=1',
  'restored custom engine searches'
)
for i = 3, Settings.MAX_CUSTOM_ENGINES do
  check(
    Settings.add_custom_engine(restored_custom, 'Engine ' .. i, 'https://e' .. i .. '.example/?q={query}'),
    'fill custom engines'
  )
end
local ok_limit, limit_err =
  Settings.add_custom_engine(restored_custom, 'One Too Many', 'https://extra.example/?q={query}')
check(not ok_limit and limit_err == 'limit', 'custom engine limit enforced')
check(Settings.clear_custom_engines(restored_custom), 'custom engines cleared')
eq(#restored_custom.custom_engines, 0, 'custom engine list emptied')
eq(restored_custom.engine, Settings.DEFAULT_ENGINE, 'removed custom selection falls back to default')
check(Settings.save(ctx, restored_custom), 'save cleared custom engines')
check(
  not files[Settings.FILE]:find('custom_engine=', 1, true),
  'cleared custom engines removed from settings'
)
eq(
  Settings.search_url(restored_custom, 'dogs'),
  'https://lite.duckduckgo.com/lite/?q=dogs',
  'default engine after clearing'
)
