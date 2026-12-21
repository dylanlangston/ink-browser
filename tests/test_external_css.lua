local ExternalCSS = dofile('src/external_css.lua')

local html = [[
<html><head><link rel="icon" href="/favicon.ico">
<link rel="stylesheet" type="text/css" href="/css/base.css">
<link rel="stylesheet" href="/css/print.css" media="print">
<link rel=stylesheet href=//cdn.example.org/site.css media="handheld, all">
<link rel="alternate stylesheet" href="/css/alt.css" title="Alt"></head>
<body><link rel="stylesheet" href="/body.css"></body></html>
]]
local ctx = {
  files = {
    size = function()
      return #html
    end,
    read = function(_, _, offset, len)
      return html:sub(offset + 1, offset + len)
    end,
  },
}
local links =
  ExternalCSS.links(ctx, 'page.html', 'https://example.org/dir/page', { width = 480, height = 800 })
eq(#links, 4, 'stylesheet links found and print media skipped')
eq(links[1].url, 'https://example.org/css/base.css', 'relative stylesheet URL resolved')
eq(links[2].url, 'https://cdn.example.org/site.css', 'protocol-relative stylesheet URL resolved')
eq(links[3].url, 'https://example.org/css/alt.css', 'alternate stylesheet link kept')
eq(links[4].url, 'https://example.org/body.css', 'body stylesheet link found')
local attrs = ExternalCSS.parse_attrs('<link rel="stylesheet" href="/css/a.css?x=1&amp;y=2" media="all">')
eq(attrs.rel, 'stylesheet', 'link rel attribute parsed')
eq(attrs.href, '/css/a.css?x=1&y=2', 'quoted link attribute parsed and entities decoded')
eq(attrs.media, 'all', 'media attribute parsed')
local limited =
  ExternalCSS.links(ctx, 'page.html', 'https://example.org/', { width = 480, height = 800, max_links = 1 })
eq(#limited, 1, 'link count bounded')
