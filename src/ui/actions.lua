local S = dofile('src/state.lua')
local Browser = dofile('src/browser.lua')
local URL = dofile('src/url.lua')
local Settings = dofile('src/settings.lua')
local Zoom = dofile('src/zoom.lua')
local History = dofile('src/history.lua')
local Bookmarks = dofile('src/bookmarks.lua')
local Cache = dofile('src/http_cache.lua')
local LOG = dofile('src/log.lua')
local I18N = dofile('src/i18n.lua')
local THEME = dofile('src/theme.lua')
local Lazy = dofile('src/lazy.lua')

local Actions = {}

local function invalidate()
  if S.ctx then
    pcall(S.ctx.invalidate, S.ctx)
  end
end

local function T(key, vars)
  return S.t and S.t(key, vars) or key
end

local function toast(msg)
  pcall(function()
    S.ctx.dialog:toast(msg)
  end)
end

local function edit_text(title, text, cb)
  if not S.ctx then
    return
  end
  pcall(function()
    S.ctx.input:text({ title = title, text = text or '' }, function(_, value)
      if value == nil or value == false then
        return
      end
      cb(tostring(value))
    end)
  end)
end

local function current_url()
  return (S.loading and S.loading_url) or (S.error and S.error_url) or S.url or ''
end

local function qr_encode(text)
  local ui = Lazy.ui()
  if ui then
    return ui.qr.encode(text)
  end
  return nil, 'empty'
end

function Actions.cycle_zoom()
  local host = Browser.current_host()
  if not host then
    return
  end
  S.settings = S.settings or Settings.default()
  local next_zoom = Settings.next_zoom(Settings.zoom_for(S.settings, host))
  if not Settings.set_zoom(S.settings, host, next_zoom) then
    return
  end
  Settings.save(S.ctx, S.settings)
  S.menu = false
  Browser.reload()
  invalidate()
end

function Actions.set_site_mode(mode)
  local host = Browser.current_host()
  if not host then
    return
  end
  S.settings = S.settings or Settings.default()
  if not Settings.set_mode(S.settings, host, mode) then
    return
  end
  Settings.save(S.ctx, S.settings)
  S.menu = false
  Browser.reload()
  invalidate()
end

function Actions.toggle_desktop()
  Browser.set_site_mode(Browser.site_mode() == 'desktop' and 'mobile' or 'desktop')
end

function Actions.open_settings()
  S.menu = false
  S.history_open = false
  S.bookmarks_open = false
  S.settings_open = true
  S.diag_open = false
  S.engines_open = false
  S.adblock_open = false
  S.settings_scroll = 0
  S.adblock_scroll = 0
  invalidate()
end

function Actions.open_diag()
  S.settings_open = true
  S.diag_open = true
  S.engines_open = false
  S.adblock_open = false
  S.diag_notice = nil
  invalidate()
end

function Actions.close_diag()
  if S.diag_open then
    S.diag_open = false
    invalidate()
  end
end

function Actions.open_engines()
  S.settings_open = true
  S.engines_open = true
  S.diag_open = false
  S.adblock_open = false
  S.engines_scroll = 0
  S.engines_scroll_max = 0
  invalidate()
end

function Actions.close_engines()
  if S.engines_open then
    S.engines_open = false
    invalidate()
  end
end

function Actions.scroll_engines(delta)
  local limit = S.engines_scroll_max or 0
  S.engines_scroll = math.max(0, math.min(limit, (S.engines_scroll or 0) + delta))
  invalidate()
end

function Actions.add_custom_engine()
  edit_text(T('settings.engine_name'), '', function(name)
    name = URL.trim(name or '')
    if name == '' then
      toast(T('settings.engine_name_invalid'))
      return
    end
    edit_text(T('settings.engine_url'), '', function(raw)
      S.settings = S.settings or Settings.default()
      local ok, err = Settings.add_custom_engine(S.settings, name, raw)
      if not ok then
        if err == 'name' then
          toast(T('settings.engine_name_invalid'))
        elseif err == 'limit' then
          toast(T('settings.engine_limit'))
        elseif err == 'duplicate' then
          toast(T('settings.engine_duplicate'))
        else
          toast(T('settings.engine_url_invalid'))
        end
        return
      end
      Settings.save(S.ctx, S.settings)
      S.engines_scroll = 0
      invalidate()
    end)
  end)
end

function Actions.clear_custom_engines()
  S.settings = S.settings or Settings.default()
  Settings.clear_custom_engines(S.settings)
  Settings.save(S.ctx, S.settings)
  S.engines_scroll = 0
  invalidate()
end

function Actions.open_adblock()
  S.settings_open = true
  S.adblock_open = true
  S.diag_open = false
  S.engines_open = false
  S.adblock_scroll = 0
  invalidate()
end

function Actions.close_adblock()
  if S.adblock_open then
    S.adblock_open = false
    invalidate()
  end
end

function Actions.scroll_settings(delta)
  local limit = S.settings_scroll_max or 0
  S.settings_scroll = math.max(0, math.min(limit, (S.settings_scroll or 0) + delta))
  invalidate()
end

function Actions.scroll_adblock(delta)
  local limit = S.adblock_scroll_max or 0
  S.adblock_scroll = math.max(0, math.min(limit, (S.adblock_scroll or 0) + delta))
  invalidate()
end

function Actions.cycle_theme()
  S.settings = S.settings or Settings.default()
  S.settings.theme = THEME.next(S.settings.theme)
  Settings.save(S.ctx, S.settings)
  invalidate()
end

function Actions.cycle_language()
  S.settings = S.settings or Settings.default()
  local list = I18N.languages
  local at = 1
  for i, entry in ipairs(list) do
    if entry[1] == S.settings.lang then
      at = i
    end
  end
  S.settings.lang = list[at % #list + 1][1]
  Settings.save(S.ctx, S.settings)
  local locale = I18N.locale_of(S.ctx)
  S.t = I18N.new({ setting = S.settings.lang, locale = locale, ctx = S.ctx })
  S.rtl = I18N.rtl_of(S.settings.lang ~= 'auto' and S.settings.lang or locale)
  invalidate()
end

function Actions.cycle_log()
  S.settings = S.settings or Settings.default()
  S.settings.log = LOG.next_level()
  LOG.set_level(S.settings.log)
  LOG.info('log', 'level ' .. S.settings.log)
  LOG.flush()
  Settings.save(S.ctx, S.settings)
  invalidate()
end

function Actions.export_logs()
  local name = LOG.export()
  if name then
    local message = T('diag.exported', { name = name })
    S.diag_notice = message
    toast(message)
  else
    local message = T('diag.export_failed')
    S.diag_notice = message
    toast(message)
  end
  invalidate()
end

function Actions.clear_logs()
  LOG.clear()
  S.diag_notice = T('diag.cleared')
  invalidate()
end

function Actions.clear_http_cache()
  Cache.clear(S.ctx)
  S.diag_notice = T('diag.cache_cleared')
  LOG.info('cache', 'cleared')
  LOG.flush()
  invalidate()
end

function Actions.open_history()
  S.menu = false
  S.bookmarks_open = false
  S.settings_open = false
  S.diag_open = false
  S.engines_open = false
  S.adblock_open = false
  S.history_open = true
  S.history_scroll = 0
  S.history_scroll_max = 0
  History.load(S.ctx)
  invalidate()
end

function Actions.close_history()
  if S.history_open then
    S.history_open = false
    invalidate()
  end
end

function Actions.open_history_entry(url)
  if not url or url == '' then
    return
  end
  S.history_open = false
  Browser.load(url, { record = true })
end

function Actions.clear_history()
  History.clear(S.ctx)
  S.history_scroll = 0
  S.history_scroll_max = 0
  invalidate()
end

function Actions.scroll_history(delta)
  local limit = S.history_scroll_max or 0
  S.history_scroll = math.max(0, math.min(limit, (S.history_scroll or 0) + delta))
  invalidate()
end

function Actions.add_bookmark()
  S.menu = false
  local url = S.url or ''
  if S.loading or S.error or not S.doc or url == '' then
    toast(T('bookmarks.unavailable'))
    invalidate()
    return
  end
  local title = S.title ~= '' and S.title or url
  local ok, err = Bookmarks.add(S.ctx, url, title)
  if ok then
    toast(T('bookmarks.added'))
  elseif err == 'exists' then
    toast(T('bookmarks.exists'))
  elseif err == 'limit' then
    toast(T('bookmarks.limit'))
  else
    toast(T('bookmarks.unavailable'))
  end
  invalidate()
end

function Actions.open_bookmarks()
  S.menu = false
  S.history_open = false
  S.settings_open = false
  S.diag_open = false
  S.engines_open = false
  S.adblock_open = false
  S.bookmarks_open = true
  S.bookmarks_scroll = 0
  S.bookmarks_scroll_max = 0
  Bookmarks.load(S.ctx)
  invalidate()
end

function Actions.close_bookmarks()
  if S.bookmarks_open then
    S.bookmarks_open = false
    invalidate()
  end
end

function Actions.open_bookmark_entry(url)
  if not url or url == '' then
    return
  end
  S.bookmarks_open = false
  Browser.load(url, { record = true })
end

function Actions.remove_bookmark(url)
  local ok = Bookmarks.remove(S.ctx, url)
  if ok then
    toast(T('bookmarks.removed'))
  end
  if #Bookmarks.entries() == 0 then
    S.bookmarks_scroll = 0
    S.bookmarks_scroll_max = 0
  end
  invalidate()
end

function Actions.scroll_bookmarks(delta)
  local limit = S.bookmarks_scroll_max or 0
  S.bookmarks_scroll = math.max(0, math.min(limit, (S.bookmarks_scroll or 0) + delta))
  invalidate()
end

function Actions.open_share()
  local url = current_url()
  local qr, err
  if url ~= '' then
    qr, err = qr_encode(url)
  else
    err = 'empty'
  end
  S.menu = false
  S.share = { url = url, qr = qr, err = err }
  invalidate()
end

function Actions.close_share()
  if S.share then
    S.share = nil
    invalidate()
  end
end

function Actions.open_link_menu(href)
  if not href or href == '' then
    return
  end
  S.menu = false
  S.link_menu = { href = href }
  invalidate()
end

function Actions.close_link_menu()
  if S.link_menu then
    S.link_menu = nil
    invalidate()
  end
end

function Actions.open_link_share(href)
  if not href or href == '' then
    return
  end
  local qr, err = qr_encode(href)
  S.link_menu = nil
  S.menu = false
  S.share = {
    url = href,
    qr = qr,
    err = err,
    title_key = 'share.link_title',
    caption_key = 'share.caption_link',
  }
  invalidate()
end

function Actions.close_settings()
  if S.settings_open then
    S.settings_open = false
    S.diag_open = false
    S.engines_open = false
    S.adblock_open = false
    S.adblock_scroll = 0
    invalidate()
  end
end

function Actions.set_home(url)
  local target = URL.normalize_url(url)
  if not target then
    return
  end
  S.settings = S.settings or Settings.default()
  S.settings.home = target
  Settings.save(S.ctx, S.settings)
  invalidate()
end

function Actions.edit_home()
  local current = (S.settings and S.settings.home) or Settings.DEFAULT_HOME
  edit_text(T('settings.home'), current, function(value)
    if URL.trim(value) == '' then
      Browser.set_home(Settings.DEFAULT_HOME)
      return
    end
    local target = URL.normalize_url(value)
    if target then
      Browser.set_home(target)
    end
  end)
end

function Actions.toggle_startup()
  S.settings = S.settings or Settings.default()
  S.settings.startup = Settings.next_startup(S.settings.startup)
  Settings.save(S.ctx, S.settings)
  invalidate()
end

function Actions.toggle_adblock()
  S.settings = S.settings or Settings.default()
  S.settings.adblock = not Settings.adblock_enabled(S.settings)
  Settings.save(S.ctx, S.settings)
  invalidate()
end

function Actions.set_engine(id)
  S.settings = S.settings or Settings.default()
  if not Settings.engine_by_id(id, S.settings) then
    return
  end
  S.settings.engine = id
  Settings.save(S.ctx, S.settings)
  invalidate()
end

function Actions.edit_adblock_url()
  local current = (S.settings and S.settings.adblock_url) or ''
  edit_text(T('settings.adblock_url'), current, function(value)
    S.settings = S.settings or Settings.default()
    if URL.trim(value) == '' then
      Settings.set_adblock_url(S.settings, '')
      Settings.save(S.ctx, S.settings)
      invalidate()
      return
    end
    if Settings.set_adblock_url(S.settings, value) then
      Settings.save(S.ctx, S.settings)
      invalidate()
    else
      toast(T('settings.adblock_url_invalid'))
    end
  end)
end

local function edit_adblock_entries(title, key, setter)
  local current = table.concat((S.settings and S.settings[key]) or {}, ', ')
  edit_text(title, current, function(value)
    S.settings = S.settings or Settings.default()
    local ok = setter(S.settings, value)
    if ok then
      Settings.save(S.ctx, S.settings)
      invalidate()
    else
      toast(T('settings.adblock_entries_invalid'))
    end
  end)
end

function Actions.edit_adblock_blacklist()
  edit_adblock_entries(T('settings.adblock_blacklist'), 'adblock_blacklist', Settings.set_adblock_blacklist)
end

function Actions.edit_adblock_whitelist()
  edit_adblock_entries(T('settings.adblock_whitelist'), 'adblock_whitelist', Settings.set_adblock_whitelist)
end

function Actions.update_adblock()
  local mod = Browser.store_module()
  if mod then
    mod.update()
  end
  invalidate()
end

function Actions.clear_adblock()
  local mod = Browser.store_module()
  if mod then
    mod.clear()
  end
end

return Actions
