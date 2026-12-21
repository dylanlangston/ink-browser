local Data = dofile('src/data.lua')
local Lazy = dofile('src/lazy.lua')

local I18N = {}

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

local function flatten(node, prefix, out)
  for key, value in pairs(node) do
    local full = prefix and (prefix .. '.' .. key) or key
    if type(value) == 'table' then
      flatten(value, full, out)
    elseif type(value) == 'string' then
      out[full] = value
    end
  end
  return out
end

local EnglishFlat

local function english_flat()
  if not EnglishFlat then
    local ok, mod = pcall(Lazy.en)
    EnglishFlat = ok and type(mod) == 'table' and flatten(mod, nil, {}) or {}
  end
  return EnglishFlat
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
I18N.parse_catalog = Data.parse_catalog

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

function I18N.catalog_file(locale)
  locale = tostring(locale or ''):lower():gsub('%-', '_')
  if locale:match('^[a-z][a-z0-9_]*$') then
    return 'locale_' .. locale .. '.txt'
  end
  return nil
end

local function load_catalog(ctx, name)
  local override = Data.override(ctx, name)
  local packaged = Data.read(ctx, name)
  override = override and Data.parse_catalog(override) or nil
  packaged = packaged and Data.parse_catalog(packaged) or nil
  if override and next(override) == nil then
    override = nil
  end
  if packaged and next(packaged) == nil then
    packaged = nil
  end
  return override, packaged
end

local activate = function(t)
  I18N.current = t
  AUTO[2] = t('settings.language_auto')
end

function I18N.new(opts)
  opts = opts or {}
  local setting = opts.setting
  local locale = setting and setting ~= 'auto' and setting or opts.locale or 'en'
  local name = I18N.catalog_file(locale)
  local override, packaged = nil, nil
  if name then
    override, packaged = load_catalog(opts.ctx, name)
  end
  local chain = {}
  if override then
    chain[#chain + 1] = override
  end
  if packaged then
    chain[#chain + 1] = packaged
  end
  local cache = {}
  local t = function(key, vars)
    local s = cache[key]
    if s == nil then
      for i = 1, #chain do
        local value = chain[i][key]
        if value ~= nil then
          s = value
          break
        end
      end
      if s == nil then
        s = english_flat()[key]
      end
      s = s or key
      cache[key] = s
    end
    return vars and interpolate(s, vars) or s
  end
  activate(t)
  return t
end

I18N.current = function(key)
  local s = english_flat()[key]
  return s or key
end

return I18N
