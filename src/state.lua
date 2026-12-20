-- Single browser state table shared by the app modules.
if package and package.loaded and package.loaded['src/state.lua'] then
  return package.loaded['src/state.lua']
end

local S = {
  hits = {},
  history = {},
  loading = false,
  scroll = 0,
  url = '',
  title = '',
  width = 480,
  height = 800,
  content_h = 692,
}

if package and package.loaded then
  package.loaded['src/state.lua'] = S
end

return S
