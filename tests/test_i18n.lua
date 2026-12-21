local I18N = dofile('src/i18n.lua')

local en = I18N.new({ locale = 'en' })
eq(en('app.title'), 'Ink Browser', 'english title')
eq(en('menu.zoom', { percent = 125 }), 'Zoom: 125%', 'menu interpolation')
eq(en('settings.delete_confirm', {}), 'Delete {name}?', 'missing interpolation value stays')
eq(en('nav.loading'), 'Loading…', 'nested key')

local tr = I18N.new({ locale = 'tr' })
eq(tr('app.title'), 'Ink Tarayıcı', 'turkish title')
eq(tr('settings.theme'), 'Tema', 'turkish theme label preserved')
eq(tr('settings.title'), 'Ayarlar', 'turkish settings title preserved')
eq(tr('diag.title'), 'Tanılama', 'turkish diag title preserved')
eq(tr('alert.cancel'), 'İptal', 'turkish alert cancel preserved')
eq(tr('menu.share'), 'Share', 'new browser key can fall back to english')

local de = I18N.new({ locale = 'de' })
eq(de('app.title'), 'Ink-Browser', 'german title')
eq(de('settings.theme_light'), 'Hell', 'german theme light preserved')

local xx = I18N.new({ locale = 'xx' })
eq(xx('app.title'), 'Ink Browser', 'unknown locale falls back to english')
eq(en('no.such.key'), 'no.such.key', 'missing key returns the key')

local auto = I18N.new({ setting = 'auto', locale = 'de' })
eq(auto('app.title'), 'Ink-Browser', 'auto uses the device locale')
local forced = I18N.new({ setting = 'tr', locale = 'de' })
eq(forced('app.title'), 'Ink Tarayıcı', 'explicit setting wins')

local ar = I18N.new({ locale = 'ar' })
eq(ar('settings.language'), 'اللغة', 'arabic language label preserved')
eq(ar('settings.theme'), 'السمة', 'arabic theme label preserved')
eq(ar('settings.diagnostics'), 'التشخيص', 'arabic diagnostics label preserved')
eq(ar('alert.cancel'), 'إلغاء', 'arabic cancel preserved')

I18N.new({ locale = 'tr' })
eq(I18N.languages[1][2], 'Otomatik', 'automatic language entry follows the locale')

eq(I18N.locale_of({ i18n = { locale = 'tr_TR' } }), 'tr', 'locale normalized')
eq(I18N.locale_of({ i18n = { locale = 'zh_TW' } }), 'zh-TW', 'traditional chinese detected')
eq(I18N.locale_of({ i18n = { locale = 'zh_Hant' } }), 'zh-TW', 'Hant traditional chinese detected')
eq(I18N.locale_of({ i18n = { locale = 'ar_EG' } }), 'ar', 'arabic base locale')
eq(I18N.locale_of({}), 'en', 'no firmware locale means english')
local broken = setmetatable({}, {
  __index = function()
    error('no i18n')
  end,
})
eq(I18N.locale_of(broken), 'en', 'broken i18n member falls back to english')

check(I18N.rtl_of('ar'), 'arabic is rtl')
check(I18N.rtl_of('ar_EG'), 'arabic variant is rtl')
check(not I18N.rtl_of('en'), 'english is ltr')
check(not I18N.rtl_of(nil), 'missing locale is ltr')

local function flatten(node, prefix, out)
  out = out or {}
  for k, v in pairs(node) do
    local key = prefix and (prefix .. '.' .. k) or k
    if type(v) == 'table' then
      flatten(v, key, out)
    else
      out[key] = true
    end
  end
  return out
end

local en_keys = flatten(dofile('src/i18n_data/en.lua'))
local catalogs = 0
for _, entry in ipairs(I18N.languages) do
  if entry[1] ~= 'auto' then
    catalogs = catalogs + 1
    local path = 'src/i18n_data/' .. entry[1]:gsub('%-', '_') .. '.lua'
    local catalog = dofile(path)
    local keys = flatten(catalog)
    for key in pairs(en_keys) do
      check(keys[key], entry[1] .. ' is missing ' .. key)
    end
    for key in pairs(keys) do
      check(en_keys[key], entry[1] .. ' has extra key ' .. key)
    end
    check(tostring(catalog.app.title) ~= '', entry[1] .. ' has a title')
    check(not tostring(catalog.app.title):find('OPDS', 1, true), entry[1] .. ' title adapted to Ink')
    local t = I18N.new({ locale = entry[1] })
    ne(t('settings.theme'), 'settings.theme', 'theme label for ' .. entry[1])
    ne(t('settings.diagnostics'), 'settings.diagnostics', 'diagnostics label for ' .. entry[1])
    ne(t('diag.title'), 'diag.title', 'diagnostics title for ' .. entry[1])
    ne(t('alert.cancel'), 'alert.cancel', 'cancel label for ' .. entry[1])
  end
end
eq(catalogs, 24, 'all 24 locale catalogs present')

I18N.new({ locale = 'en' })
