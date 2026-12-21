-- Single browser state table shared by the app modules.
if package and package.loaded and package.loaded['src/state.lua'] then
  return package.loaded['src/state.lua']
end

local S = {
  hits = {},
  history = {},
  forward = {},
  loading = false,
  loading_frame = 0,
  load_progress = 0,
  scroll = 0,
  scroll_x = 0,
  url = '',
  title = '',
  width = 480,
  height = 800,
  content_h = 736,
  menu = false,
  download = nil,
  js_step = false,
  js_off = false,
  settings_open = false,
  diag_open = false,
  engines_open = false,
  adblock_open = false,
  icons = {},
  url_scroll = nil,
  settings_scroll = 0,
  settings_scroll_max = 0,
  adblock_scroll = 0,
  adblock_scroll_max = 0,
  engines_scroll = 0,
  engines_scroll_max = 0,
  link_menu = nil,
  diag_notice = nil,
  history_open = false,
  history_scroll = 0,
  history_scroll_max = 0,
  bookmarks_open = false,
  bookmarks_scroll = 0,
  bookmarks_scroll_max = 0,
  page_fonts = nil,
  zoom = 100,
  adblock_status = {
    state = 'idle',
    counts = {
      hosts = 0,
      network = 0,
      exceptions = 0,
      classes = 0,
      ids = 0,
      cosmetic = 0,
      total = 0,
      truncated = false,
    },
    cached = false,
  },
  settings = {
    home = 'https://m.wikipedia.com/',
    engine = 'ddg',
    adblock = true,
    adblock_url = '',
    adblock_blacklist = {},
    adblock_whitelist = {},
    lang = 'auto',
    theme = 'auto',
    log = 'info',
    startup = 'home',
    sites = {},
  },
}

if package and package.loaded then
  package.loaded['src/state.lua'] = S
end

return S
