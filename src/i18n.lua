local I18N = {}

local Catalogs = {
  ar = dofile('src/i18n_data/ar.lua'),
  bo = dofile('src/i18n_data/bo.lua'),
  cs = dofile('src/i18n_data/cs.lua'),
  de = dofile('src/i18n_data/de.lua'),
  el = dofile('src/i18n_data/el.lua'),
  en = dofile('src/i18n_data/en.lua'),
  es = dofile('src/i18n_data/es.lua'),
  fr = dofile('src/i18n_data/fr.lua'),
  hu = dofile('src/i18n_data/hu.lua'),
  id = dofile('src/i18n_data/id.lua'),
  it = dofile('src/i18n_data/it.lua'),
  ja = dofile('src/i18n_data/ja.lua'),
  ko = dofile('src/i18n_data/ko.lua'),
  ms = dofile('src/i18n_data/ms.lua'),
  nl = dofile('src/i18n_data/nl.lua'),
  pl = dofile('src/i18n_data/pl.lua'),
  pt = dofile('src/i18n_data/pt.lua'),
  ru = dofile('src/i18n_data/ru.lua'),
  sv = dofile('src/i18n_data/sv.lua'),
  th = dofile('src/i18n_data/th.lua'),
  tr = dofile('src/i18n_data/tr.lua'),
  vi = dofile('src/i18n_data/vi.lua'),
  zh = dofile('src/i18n_data/zh.lua'),
  ['zh-TW'] = dofile('src/i18n_data/zh_TW.lua'),
}

local AUTO = { 'auto', 'Automatic' }
I18N.languages = {
  AUTO,
  { 'en', 'English' },
  { 'zh', '中文' },
  { 'zh-TW', '繁體中文' },
  { 'ja', '日本語' },
  { 'ko', '한국어' },
  { 'tr', 'Türkçe' },
  { 'de', 'Deutsch' },
  { 'fr', 'Français' },
  { 'es', 'Español' },
  { 'it', 'Italiano' },
  { 'pt', 'Português' },
  { 'nl', 'Nederlands' },
  { 'ru', 'Русский' },
  { 'pl', 'Polski' },
  { 'cs', 'Čeština' },
  { 'hu', 'Magyar' },
  { 'vi', 'Tiếng Việt' },
  { 'ms', 'Bahasa Melayu' },
  { 'id', 'Bahasa Indonesia' },
  { 'th', 'ไทย' },
  { 'el', 'Ελληνικά' },
  { 'bo', 'བོད་ཡིག' },
  { 'sv', 'Svenska' },
  { 'ar', 'العربية' },
}

local lookup = function(catalog, key)
  local node = catalog
  for part in key:gmatch('[^.]+') do
    if type(node) ~= 'table' then
      return nil
    end
    node = node[part]
  end
  return node
end

local interpolate = function(s, vars)
  if not s:find('{', 1, true) then
    return s
  end
  return (
    s:gsub('{([%w_]+)}', function(k)
      return vars[k] ~= nil and tostring(vars[k]) or '{' .. k .. '}'
    end)
  )
end

I18N.RTL = { ar = true }

function I18N.rtl_of(locale)
  return I18N.RTL[tostring(locale or ''):match('^(%a%a)') or ''] == true
end

function I18N.locale_of(ctx)
  local ok, loc = pcall(function()
    return ctx.i18n.locale
  end)
  if not (ok and type(loc) == 'string') then
    return 'en'
  end
  local base = loc:match('^(%a%a)') or 'en'
  if base == 'zh' and (loc:find('TW', 1, true) or loc:find('HK', 1, true) or loc:find('Hant', 1, true)) then
    return 'zh-TW'
  end
  return base
end

local activate = function(t)
  I18N.current = t
  AUTO[2] = t('settings.language_auto')
end

function I18N.new(opts)
  opts = opts or {}
  local setting = opts.setting
  local locale = setting and setting ~= 'auto' and setting or opts.locale or 'en'
  local primary = Catalogs[locale] or Catalogs.en
  local cache = {}
  local t = function(key, vars)
    local s = cache[key]
    if s == nil then
      s = lookup(primary, key) or lookup(Catalogs.en, key) or key
      cache[key] = s
    end
    return vars and interpolate(s, vars) or s
  end
  activate(t)
  return t
end

I18N.new({ locale = 'en' })

return I18N
