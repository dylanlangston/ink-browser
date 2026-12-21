-- Single browser state table shared by the app modules.
if package and package.loaded and package.loaded['src/state.lua'] then
  return package.loaded['src/state.lua']
end

local S = {
  hits = {},
  history = {},
  forward = {},
  loading = false,
  scroll = 0,
  url = '',
  title = '',
  width = 480,
  height = 800,
  content_h = 736,
  menu = false,
  download = nil,
  js_step = false,
  settings_open = false,
  diag_open = false,
  engines_open = false,
  url_scroll = nil,
  settings_scroll = 0,
  settings_scroll_max = 0,
  link_menu = nil,
  page_fonts = nil,
  zoom = 100,
  settings = {
    home = 'https://m.wikipedia.com/',
    engine = 'ddg',
    adblock = true,
    lang = 'auto',
    theme = 'auto',
    log = 'info',
    sites = {},
  },
}

if package and package.loaded then
  package.loaded['src/state.lua'] = S
end

return S
