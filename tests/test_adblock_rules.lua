local Rules = dofile('src/adblock/rules.lua')
local Pattern = dofile('src/adblock/pattern.lua')
local Parse = dofile('src/adblock/parse.lua')
local Lists = dofile('src/adblock/lists.lua')
local Adblock = dofile('src/adblock.lua')
local Fixture = dofile('tests/data_fixture.lua')
local builtin = Rules.load(Fixture.ctx())
Adblock.set_builtin(builtin)

Adblock.set_rules(nil)
eq(#builtin.hosts, 73, '73 built-in host suffixes kept')
eq(#builtin.paths, 30, '30 built-in path patterns kept')
eq(#builtin.query, 26, '26 built-in query keys kept')
eq(#builtin.query_prefixes, 1, 'utm query prefix kept')
eq(builtin.query_prefixes[1], 'utm_', 'utm query prefix value kept')
eq(#builtin.classes, 24, '24 built-in class rules kept')
eq(#builtin.ids, 14, '14 built-in id rules kept')
eq(#builtin.attrs, 5, '5 built-in data attributes kept')
eq(#Rules.load(Fixture.ctx({ data = {} })).hosts, 0, 'missing data file falls back empty')
eq(#Rules.load({ package = {
  read = function()
    return string.rep('x', Rules.MAX_BYTES + 1)
  end,
} }).hosts, 0, 'oversized rules ignored')

local text = table.concat({
  '! comment',
  '# hosts comment',
  '[Adblock Plus 2.0]',
  '||ads.example.com^',
  '||path.example.com/ads/*',
  '@@||except.example.com^',
  '||except.example.com^',
  '|https://cdn.example.com/prefix/',
  '/banner/',
  '*/beacon-custom/*',
  '0.0.0.0 hosts.example.com # tracked host',
  '127.0.0.1 localhost',
  'plain.example.org',
  'example.com##.domain-scoped',
  '##.download-ad',
  '###download-id',
  '||option.example.com^',
  '@@||option.example.com^$script',
  '||skip.example.com^$third-party',
}, '\n')
local compiled = Parse.compile(text)
check(compiled ~= nil, 'filter text compiles')
eq(compiled.counts.hosts, 5, 'parsed host rules include hosts lines and plain domains')
eq(compiled.counts.network, 4, 'parsed network patterns')
eq(compiled.counts.exceptions, 1, 'parsed exception rules')
eq(compiled.counts.classes, 1, 'parsed class cosmetic rule')
eq(compiled.counts.ids, 1, 'parsed id cosmetic rule')
eq(compiled.counts.cosmetic, 2, 'cosmetic total')
eq(compiled.counts.total, 12, 'total parsed rules')
check(compiled.classes['domain-scoped'] == nil, 'domain-scoped cosmetic skipped')

Adblock.set_rules(compiled)
local page = 'https://example.org/article'
check(
  Adblock.match('https://sub.ads.example.com/a.js', { page_url = page }),
  'domain block covers subdomains'
)
check(
  not Adblock.match('https://notads.example.com/a.js', { page_url = page }),
  'domain block label boundary'
)
check(Adblock.match('https://path.example.com/ads/x.js', { page_url = page }), 'domain path block')
check(not Adblock.match('https://path.example.com/other/x.js', { page_url = page }), 'domain path mismatch')
check(Adblock.match('https://cdn.example.com/prefix/a', { page_url = page }), 'start-anchored URL prefix')
check(
  not Adblock.match('https://cdn.example.com/a/prefix/x', { page_url = page }),
  'start-anchored URL not mid-path'
)
check(Adblock.match('https://example.org/banner/x', { page_url = page }), 'path rule')
check(
  not Adblock.match('https://example.org/x?next=/banner/', { page_url = page }),
  'path rule ignores query'
)
check(Adblock.match('https://example.org/x/beacon-custom/a.js', { page_url = page }), 'wildcard rule matches')
check(not Adblock.match('https://example.org/x/other/a.js', { page_url = page }), 'wildcard rule mismatch')
check(Adblock.match('https://hosts.example.com/x', { page_url = page }), 'hosts line parsed')
check(Adblock.match('https://plain.example.org/x', { page_url = page }), 'plain domain parsed')
check(
  Adblock.match('https://option.example.com/a.js', { page_url = page }),
  'exception with $ option skipped'
)
check(not Adblock.match('https://skip.example.com/a.js', { page_url = page }), 'block with $ option skipped')
check(
  not Adblock.match('https://except.example.com/x', { page_url = page }),
  'exception host overrides host block'
)
check(Adblock.hidden('div', {}, { 'download-ad' }, { page_url = page }), 'downloaded class hidden')
check(Adblock.hidden('div', { id = 'download-id' }, {}, { page_url = page }), 'downloaded id hidden')
check(not Adblock.hidden('div', {}, { 'domain-scoped' }, { page_url = page }), 'skipped cosmetic not hidden')

local parts = {}
for i = 1, 600 do
  parts[#parts + 1] = '||h' .. i .. '.example.com^'
end
for i = 1, 300 do
  parts[#parts + 1] = '##.c' .. i
end
local capped = Parse.compile(table.concat(parts, '\n'))
eq(capped.counts.hosts, Parse.MAX_NETWORK, 'network rule cap enforced')
eq(capped.counts.cosmetic, Parse.MAX_COSMETIC, 'cosmetic rule cap enforced')
eq(capped.counts.total, Parse.MAX_NETWORK + Parse.MAX_COSMETIC, 'total cap enforced')
check(capped.counts.truncated, 'truncation flagged')
local too_big, big_err = Parse.compile(string.rep('x', Parse.MAX_BYTES + 1))
eq(too_big, nil, 'oversized list rejected')
eq(big_err, 'too_large', 'oversized list error')
check(
  Pattern.compile_network('||long.example.com/' .. string.rep('a', Pattern.MAX_RULE_LEN)) == nil,
  'overlong filter skipped'
)

local parsed_entries, parse_err = Lists.parse(
  'Example.COM, .sub.example.org\nhttps://path.example/ads/*\nhttps://exact.example/x?y=1',
  32,
  true
)
eq(parse_err, nil, 'valid entries parse')
eq(#parsed_entries, 4, 'comma and newline entries parsed')
eq(parsed_entries[1], 'example.com', 'host normalized lowercase')
eq(parsed_entries[2], 'sub.example.org', 'leading dot stripped')
eq(parsed_entries[3], 'https://path.example/ads/*', 'prefix entry kept')
eq(parsed_entries[4], 'https://exact.example/x?y=1', 'exact URL entry kept')
local invalid_entries, invalid_err = Lists.parse('example.com, bad entry', 32, true)
eq(invalid_entries, nil, 'invalid entry rejected')
eq(invalid_err, 'invalid', 'invalid entry error')
local many = {}
for i = 1, 33 do
  many[#many + 1] = 'h' .. i .. '.example.com'
end
local too_many, many_err = Lists.parse(table.concat(many, ','), 32, true)
eq(too_many, nil, 'too many entries rejected')
eq(many_err, 'too_many', 'too many entries error')
eq(#Lists.parse('example.com, EXAMPLE.COM, example.com', 32, true), 1, 'duplicate entries collapsed')
check(
  Lists.match({ 'example.com' }, Pattern.context('https://ads.example.com/x')),
  'host entry matches subdomain'
)
check(
  not Lists.match({ 'example.com' }, Pattern.context('https://notexample.com/x')),
  'host entry requires label boundary'
)
check(
  Lists.match({ 'https://path.example/ads/*' }, Pattern.context('https://path.example/ads/a.js')),
  'url prefix entry matches'
)
check(
  not Lists.match({ 'https://path.example/ads/*' }, Pattern.context('https://path.example/other/a.js')),
  'url prefix entry mismatch'
)
check(
  Lists.match({ 'https://exact.example/x' }, Pattern.context('https://exact.example/x#frag')),
  'exact url entry ignores fragment'
)

local downloaded = Parse.compile(table.concat({
  '||dlblock.example^',
  '||safe.example^',
  '||both.example^',
  '@@||exception.example^',
  '##.dl-hidden',
  '###dl-id',
}, '\n'))
Adblock.set_rules(downloaded)
local settings = {
  adblock_blacklist = {
    'blocked.example',
    'both.example',
    'exception.example',
    'https://exact.example/a.js',
    'https://pfx.example/ads/*',
  },
  adblock_whitelist = { 'both.example', 'safe.example', 'doubleclick.net', 'https://cdn.example/ads/*' },
}
local function blocked(url, page_url)
  return Adblock.match(url, { page_url = page_url or page, settings = settings })
end
check(blocked('https://blocked.example/x'), 'explicit blacklist blocks host')
check(blocked('https://sub.blocked.example/x'), 'explicit blacklist covers subdomains')
check(blocked('https://exact.example/a.js'), 'explicit blacklist exact url')
check(not blocked('https://exact.example/a.js?1'), 'explicit exact url does not prefix')
check(blocked('https://pfx.example/ads/b'), 'explicit blacklist url prefix')
check(not blocked('https://pfx.example/other'), 'explicit blacklist prefix mismatch')
check(not blocked('https://both.example/x'), 'whitelist overrides blacklist and downloaded')
check(not blocked('https://safe.example/x'), 'whitelist overrides downloaded')
check(not blocked('https://doubleclick.net/x'), 'whitelist overrides built-in')
check(not blocked('https://cdn.example/ads/ok.png'), 'whitelist url prefix override')
check(not blocked('https://exception.example/x'), 'exception overrides blacklist and downloaded')
check(blocked('https://dlblock.example/x'), 'downloaded rule blocks new host')
check(blocked('https://sub.dlblock.example/x'), 'downloaded host suffix')
check(blocked('https://site.example/ads/x'), 'built-in fallback still active')
check(not blocked('https://site.example/photo.png'), 'normal asset allowed')
check(
  Adblock.hidden('div', {}, { 'dl-hidden' }, { page_url = 'https://site.example/' }),
  'downloaded class hidden'
)
check(
  Adblock.hidden('div', { id = 'dl-id' }, {}, { page_url = 'https://site.example/' }),
  'downloaded id hidden'
)
check(
  not Adblock.hidden(
    'div',
    {},
    { 'dl-hidden' },
    { page_url = 'https://safe.example/page', settings = settings }
  ),
  'whitelisted page skips element hiding'
)
check(
  not Adblock.hidden(
    'div',
    {},
    { 'dl-hidden' },
    { page_url = 'https://exception.example/page', settings = settings }
  ),
  'exception page skips element hiding'
)
check(
  not blocked('https://dlblock.example/x', 'https://dlblock.example/page'),
  'downloaded host keeps same-host first-party behavior'
)
check(
  not blocked(
    'https://thumb.wikimedia.org/wikipedia/x.png?utm_source=en.wikipedia.org',
    'https://en.wikipedia.org/wiki/Web_browser'
  ),
  'wikimedia utm exemption preserved'
)
Adblock.set_rules(nil)
