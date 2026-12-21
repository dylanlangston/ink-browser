local Adblock = dofile('src/adblock.lua')
local Rules = dofile('src/adblock/rules.lua')
local Fixture = dofile('tests/data_fixture.lua')
local builtin = Rules.load(Fixture.ctx())
Adblock.set_builtin(builtin)

local page = 'https://example.org/article/1'
check(Adblock.enabled(nil), 'adblock defaults on without settings')
check(Adblock.enabled({}), 'adblock defaults on for empty settings')
check(Adblock.enabled({ adblock = true }), 'adblock enabled setting')
check(not Adblock.enabled({ adblock = false }), 'adblock disabled setting')

check(Adblock.match('https://doubleclick.net/pixel.png', { page_url = page }), 'host blocked')
check(
  Adblock.match('https://ad.doubleclick.net/ddm/track.gif', { page_url = page }),
  'host subdomain blocked'
)
check(
  Adblock.match('https://DOUBLECLICK.NET:443/pixel.png', { page_url = page }),
  'host case and port ignored'
)
check(Adblock.match('https://doubleclick.net./pixel.png', { page_url = page }), 'host trailing dot ignored')
check(
  Adblock.match('https://www.google-analytics.com/collect?v=1', { page_url = page }),
  'analytics host blocked'
)
check(
  Adblock.match('https://pagead2.googlesyndication.com/pagead/js/adsbygoogle.js', { page_url = page }),
  'ad script host blocked'
)
check(
  not Adblock.match('https://notdoubleclick.net/news/image.png', { page_url = page }),
  'host suffix requires a label boundary'
)
check(
  not Adblock.match('https://doubleclick.net.evil.example/news/image.png', { page_url = page }),
  'host suffix must end the hostname'
)

check(Adblock.match('https://cdn.example.org/ads/banner.png', { page_url = page }), 'ads path blocked')
check(Adblock.match('https://cdn.example.org/adserver/show.js', { page_url = page }), 'adserver path blocked')
check(
  Adblock.match('https://cdn.example.org/analytics/collect', { page_url = page }),
  'analytics path blocked'
)
check(
  Adblock.match('https://cdn.example.org/pixel.gif?id=1', { page_url = page }),
  'tracking pixel path blocked'
)
check(Adblock.match('https://cdn.example.org/static/ads.js', { page_url = page }), 'ads.js path blocked')
check(
  Adblock.match('https://cdn.example.org/items?utm_source=news&utm_medium=email', { page_url = page }),
  'utm query parameter blocked'
)
check(
  Adblock.match('https://cdn.example.org/collect?gclid=abc', { page_url = page }),
  'gclid query parameter blocked'
)
check(
  Adblock.match('https://cdn.example.org/collect?ad_id=7&size=large', { page_url = page }),
  'ad_id query parameter blocked'
)

check(
  not Adblock.match('https://example.org/images/photo.png', { page_url = page }),
  'first-party image allowed'
)
check(
  not Adblock.match(
    'https://thumb.wikimedia.org/wikipedia/commons/x.png?utm_source=en.wikipedia.org',
    { page_url = 'https://en.wikipedia.org/wiki/Web_browser' }
  ),
  'wikimedia content images with utm params allowed'
)
check(
  not Adblock.match('https://example.org/assets/app.js', { page_url = page }),
  'first-party script allowed'
)
check(
  not Adblock.match('https://cdn.example.org/static/photo.jpg?w=640&h=480', { page_url = page }),
  'normal third-party asset with ordinary query allowed'
)
check(
  not Adblock.match('https://example.org/api/widget?id=42', { page_url = page }),
  'normal id query allowed'
)
check(
  not Adblock.match('https://doubleclick.net/asset.js', { page_url = 'https://doubleclick.net/page' }),
  'same-host subresource allowed even on a listed host'
)
check(
  not Adblock.match('https://cdn.example.org/safe.js', { page_url = page, enabled = false }),
  'match respects enabled false'
)

check(Adblock.hidden('div', { class = 'ad' }, { 'ad' }), 'ad class hidden')
check(Adblock.hidden('div', {}, { 'sponsored', 'card' }), 'sponsored class token hidden')
check(Adblock.hidden('ins', { id = 'ad-banner' }, {}), 'ad id hidden')
check(Adblock.hidden('div', { ['data-ad-slot'] = '123' }, {}), 'data-ad-slot hidden')
check(not Adblock.hidden('div', {}, { 'header', 'content' }), 'normal classes kept')
check(not Adblock.hidden('main', { class = 'ad' }, { 'ad' }), 'structural main never hidden')
check(not Adblock.hidden('div', { id = 'header' }, {}), 'normal id kept')

check(#builtin.hosts <= 80, 'host rules bounded')
check(#builtin.paths <= 32, 'path rules bounded')
check(#builtin.query <= 32, 'query rules bounded')
check(#builtin.classes <= 32, 'class rules bounded')
check(#builtin.ids <= 24, 'id rules bounded')
check(#builtin.attrs <= 8, 'attribute rules bounded')
