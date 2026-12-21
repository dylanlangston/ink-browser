local I18N = dofile('src/i18n.lua')
local Fixture = dofile('tests/data_fixture.lua')

local ctx = Fixture.ctx()

local en = I18N.new({ locale = 'en', ctx = ctx })
eq(en('app.title'), 'Ink Browser', 'english title')
eq(en('menu.zoom', { percent = 125 }), 'Zoom: 125%', 'menu interpolation')
eq(en('settings.delete_confirm', {}), 'Delete {name}?', 'missing interpolation value stays')
eq(en('nav.loading'), 'Loading…', 'nested key')

local tr = I18N.new({ locale = 'tr', ctx = ctx })
eq(tr('app.title'), 'Ink Tarayıcı', 'turkish title')
eq(tr('settings.theme'), 'Tema', 'turkish theme label preserved')
eq(tr('settings.title'), 'Ayarlar', 'turkish settings title preserved')
eq(tr('diag.title'), 'Tanılama', 'turkish diag title preserved')
eq(tr('alert.cancel'), 'İptal', 'turkish alert cancel preserved')
eq(tr('menu.share'), 'Paylaş', 'turkish share label')

local de = I18N.new({ locale = 'de', ctx = ctx })
eq(de('app.title'), 'Ink-Browser', 'german title')
eq(de('settings.theme_light'), 'Hell', 'german theme light preserved')

local xx = I18N.new({ locale = 'xx', ctx = ctx })
eq(xx('app.title'), 'Ink Browser', 'unknown locale falls back to english')
eq(en('no.such.key'), 'no.such.key', 'missing key returns the key')

local auto = I18N.new({ setting = 'auto', locale = 'de', ctx = ctx })
eq(auto('app.title'), 'Ink-Browser', 'auto uses the device locale')
local forced = I18N.new({ setting = 'tr', locale = 'de', ctx = ctx })
eq(forced('app.title'), 'Ink Tarayıcı', 'explicit setting wins')

local ar = I18N.new({ locale = 'ar', ctx = ctx })
eq(ar('settings.language'), 'اللغة', 'arabic language label preserved')
eq(ar('settings.theme'), 'السمة', 'arabic theme label preserved')
eq(ar('settings.diagnostics'), 'التشخيص', 'arabic diagnostics label preserved')
eq(ar('alert.cancel'), 'إلغاء', 'arabic cancel preserved')

local no_data = I18N.new({ locale = 'tr', ctx = Fixture.ctx({ data = {} }) })
eq(no_data('app.title'), 'Ink Browser', 'missing data section falls back to english')
local without_ctx = I18N.new({ locale = 'de' })
eq(without_ctx('app.title'), 'Ink Browser', 'no ctx still has inline english')
local broken = I18N.new({
  locale = 'de',
  ctx = {
    data = {
      read_text = function()
        error('boom')
      end,
    },
    files = {
      exists = function()
        error('nope')
      end,
    },
  },
})
eq(broken('app.title'), 'Ink Browser', 'throwing host data calls fall back to english')

local override = I18N.new({
  locale = 'tr',
  ctx = Fixture.ctx({
    files = {
      ['locale_tr.txt'] = '# custom\r\n\r\napp.title\tÖzel Başlık\r\nsettings.theme\tTema X\r\nbad line\r\n',
    },
  }),
})
eq(override('app.title'), 'Özel Başlık', 'ctx.files override wins over packaged data')
eq(override('settings.theme'), 'Tema X', 'override line parsing')
eq(override('settings.title'), 'Ayarlar', 'unoverridden key falls back to packaged data')
local invalid = I18N.new({
  locale = 'tr',
  ctx = Fixture.ctx({ files = { ['locale_tr.txt'] = 'no tabs here\n' } }),
})
eq(invalid('app.title'), 'Ink Tarayıcı', 'invalid override ignored')

local parsed = I18N.parse_catalog('a.b\tone\na.c\tx\ty\r\n# comment\nd\\.e\tno\nempty\t\n')
eq(parsed['a.b'], 'one', 'parse catalog flat key')
eq(parsed['a.c'], 'x\ty', 'parse catalog preserves value tabs')
eq(parsed['empty'], '', 'parse catalog keeps empty values')
eq(parsed['# comment'], nil, 'parse catalog skips comments')
eq(parsed['d\\.e'], nil, 'parse catalog rejects invalid key')

I18N.new({ locale = 'tr', ctx = ctx })
eq(I18N.languages[1][2], 'Otomatik', 'automatic language entry follows the locale')

eq(I18N.locale_of({ i18n = { locale = 'tr_TR' } }), 'tr', 'locale normalized')
eq(I18N.locale_of({ i18n = { locale = 'zh_TW' } }), 'zh-TW', 'traditional chinese detected')
eq(I18N.locale_of({ i18n = { locale = 'zh_Hant' } }), 'zh-TW', 'Hant traditional chinese detected')
eq(I18N.locale_of({ i18n = { locale = 'ar_EG' } }), 'ar', 'arabic base locale')
eq(I18N.locale_of({}), 'en', 'no firmware locale means english')
local broken_locale = setmetatable({}, {
  __index = function()
    error('no i18n')
  end,
})
eq(I18N.locale_of(broken_locale), 'en', 'broken i18n member falls back to english')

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
    elseif type(v) == 'string' then
      out[key] = v
    end
  end
  return out
end

local en_inline = flatten(dofile('src/i18n_data/en.lua'))
local en_catalog = I18N.parse_catalog(Fixture.data['locale_en.txt'])
for key, value in pairs(en_inline) do
  eq(en_catalog[key], value, 'locale_en.txt matches inline fallback for ' .. key)
end
for key in pairs(en_catalog) do
  check(en_inline[key] ~= nil, 'inline fallback has extra key ' .. key)
end

local catalogs = 0
for _, entry in ipairs(I18N.languages) do
  if entry[1] ~= 'auto' then
    catalogs = catalogs + 1
    local name = I18N.catalog_file(entry[1])
    local raw = Fixture.data[name]
    check(raw ~= nil, entry[1] .. ' has data catalog ' .. tostring(name))
    local catalog = I18N.parse_catalog(raw)
    for key in pairs(en_catalog) do
      check(catalog[key] ~= nil, entry[1] .. ' is missing ' .. key)
    end
    for key in pairs(catalog) do
      check(en_catalog[key] ~= nil, entry[1] .. ' has extra key ' .. key)
    end
    check(tostring(catalog['app.title']) ~= '', entry[1] .. ' has a title')
    check(not tostring(catalog['app.title']):find('OPDS', 1, true), entry[1] .. ' title adapted to Ink')
    if entry[1] ~= 'en' then
      for _, key in ipairs({
        'menu.reload',
        'menu.share',
        'settings.done',
        'view.retry',
        'settings.home_hint',
        'menu.desktop_off',
        'settings.adblock_section',
        'view.error_network',
        'download.error_auth',
        'share.caption_page',
        'settings.search_engine',
      }) do
        ne(catalog[key], en_catalog[key], entry[1] .. ' translates ' .. key)
      end
    end
    local t = I18N.new({ locale = entry[1], ctx = ctx })
    ne(t('settings.theme'), 'settings.theme', 'theme label for ' .. entry[1])
    ne(t('settings.diagnostics'), 'settings.diagnostics', 'diagnostics label for ' .. entry[1])
    ne(t('diag.title'), 'diag.title', 'diagnostics title for ' .. entry[1])
    ne(t('alert.cancel'), 'alert.cancel', 'cancel label for ' .. entry[1])
  end
end
eq(catalogs, 24, 'all 24 locale catalogs present')
eq(#Fixture.names, 24, 'all 24 data catalogs present')

I18N.new({ locale = 'en' })
