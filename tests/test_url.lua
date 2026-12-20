local URL = dofile('src/url.lua')

eq(URL.resolve('https://x.org/a/b', 'c'), 'https://x.org/a/c', 'relative path')
eq(URL.resolve('https://x.org/a/b', '/c'), 'https://x.org/c', 'root path')
eq(URL.resolve('https://x.org/a/b', '//y.org/z'), 'https://y.org/z', 'protocol relative')
eq(URL.resolve('https://x.org/a/b?q=1', '?p=2'), 'https://x.org/a/b?p=2', 'query relative')
eq(URL.resolve('https://x.org/a/b', '../c'), 'https://x.org/c', 'parent segment')
eq(URL.resolve('https://x.org/a/b', 'https://y.org/'), 'https://y.org/', 'absolute')
eq(URL.origin('https://x.org:8080/a/b'), 'https://x.org:8080', 'origin includes port')
eq(URL.origin('http://x.org/a'), 'http://x.org', 'http origin')
eq(URL.without_fragment('https://x.org/a#b'), 'https://x.org/a', 'fragment stripped')
eq(URL.resolve('https://x.org/a', '#frag'), 'https://x.org/a#frag', 'hash-only resolution')

eq(URL.absolute('https://x.org/a/', 'b'), 'https://x.org/a/b', 'absolute link')
eq(URL.absolute('https://x.org/a/', '  '), nil, 'empty href rejected')
eq(URL.absolute('https://x.org/a/', '#top'), nil, 'fragment link rejected')
eq(URL.absolute('https://x.org/a/', 'javascript:alert(1)'), nil, 'javascript rejected')
eq(URL.absolute('https://x.org/a/', 'mailto:a@b'), nil, 'mailto rejected')
eq(URL.absolute('https://x.org/a/', 'data:text/plain,x'), nil, 'data rejected')
eq(URL.absolute('https://x.org/a/', '//cdn.org/i.png'), 'https://cdn.org/i.png', 'protocol-relative asset')
eq(URL.absolute('https://x.org/a/', 'http://other.org/'), 'http://other.org/', 'http allowed')

eq(URL.normalize_input('  m.wikipedia.com  '), 'https://m.wikipedia.com', 'host gets https')
eq(URL.normalize_input('https://x.org/a#top'), 'https://x.org/a', 'fragment removed from input')
eq(URL.normalize_input('//x.org/a'), 'https://x.org/a', 'scheme-relative input')
eq(
  URL.normalize_input('hello world'),
  'https://en.wikipedia.org/w/index.php?search=hello%20world',
  'plain words search'
)
eq(URL.normalize_input('   '), nil, 'blank input ignored')
eq(URL.urlencode('a b&c'), 'a%20b%26c', 'urlencode escapes')
eq(URL.query({ { 'a', '1' }, { 'b', 'x y' } }), 'a=1&b=x%20y', 'query builder')
eq(URL.query({ { '', 'ignored' }, { 'a', '' } }), 'a=', 'empty query name skipped')
eq(URL.is_web('https://x.org'), true, 'https is web')
eq(URL.is_web('ftp://x.org'), false, 'ftp is not web')
