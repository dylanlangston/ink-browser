local S = dofile('src/state.lua')
local Widgets = dofile('src/ui/widgets.lua')

local Loading = {}

local FONT_OPTS = setmetatable({}, { __mode = 'k' })

local function opts_for(font)
  local opts = FONT_OPTS[font]
  if not opts then
    opts = { font = font }
    FONT_OPTS[font] = opts
  end
  return opts
end

function Loading.dots(frame)
  local count = ((tonumber(frame) or 0) % 3) + 1
  return string.rep('.', count)
end

function Loading.label(base, frame)
  local s = tostring(base or '')
  s = s:gsub('\226\128\166$', ''):gsub('%.+$', '')
  return s .. Loading.dots(frame)
end

function Loading.progress(value)
  local n = tonumber(value) or 0
  if n ~= n then
    return 0
  end
  if n < 0 then
    return 0
  elseif n > 100 then
    return 100
  end
  return math.floor(n + 0.5)
end

function Loading.bar_width(track_w, value)
  local width = math.max(0, math.floor(tonumber(track_w) or 0))
  return math.floor(width * Loading.progress(value) / 100 + 0.5)
end

function Loading.draw_pill(g, fonts, frame)
  local small = fonts.small or fonts.medium
  local w, h = 68, 30
  local x = math.floor((S.w - w) / 2)
  local y = S.h - h - 10
  g:rect(x, y, w, h, { radius = 15, fill = true, color = 0 })
  g:rect(x, y, w, h, { radius = 15, line_width = Widgets.LINE })
  local active = (tonumber(frame) or 0) % 3
  local cy = y + math.floor(h / 2)
  for i = 0, 2 do
    local cx = x + math.floor(w / 2) + (i - 1) * 12
    g:circle(cx, cy, i == active and 3 or 2, { line_width = i == active and 2 or 1 })
  end
  return x, y, w, h
end

return Loading
