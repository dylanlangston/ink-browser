local Loading = dofile('src/ui/loading.lua')

eq(Loading.dots(0), '.', 'first loading dot')
eq(Loading.dots(1), '..', 'second loading dot')
eq(Loading.dots(2), '...', 'third loading dot')
eq(Loading.dots(3), '.', 'loading dots cycle')
eq(Loading.label('Loading…', 0), 'Loading.', 'loading label strips ellipsis')
eq(Loading.label('Loading…', 1), 'Loading..', 'loading label adds two dots')
eq(Loading.label('Loading…', 2), 'Loading...', 'loading label adds three dots')
eq(Loading.label('Cargando', 0), 'Cargando.', 'loading label works without ellipsis')
eq(Loading.progress(-5), 0, 'progress clamps low')
eq(Loading.progress(55.4), 55, 'progress rounds')
eq(Loading.progress(150), 100, 'progress clamps high')
eq(Loading.progress('bad'), 0, 'invalid progress is zero')
eq(Loading.bar_width(320, 50), 160, 'bar width is half at 50 percent')
eq(Loading.bar_width(320, 100), 320, 'bar width reaches track at 100 percent')
eq(Loading.bar_width(320, 0), 0, 'bar width is zero at 0 percent')

local calls = {}
local g = {
  rect = function(_, ...)
    calls[#calls + 1] = { 'rect', ... }
  end,
  circle = function(_, ...)
    calls[#calls + 1] = { 'circle', ... }
  end,
}
local state = dofile('src/state.lua')
state.w, state.h = 480, 800
local x, y, w, h = Loading.draw_pill(g, { small = {}, medium = {} }, 0)
eq(w, 68, 'loading pill width')
eq(h, 30, 'loading pill height')
check(x > 0 and y > 700, 'loading pill sits at bottom center')
local circles = {}
for _, c in ipairs(calls) do
  if c[1] == 'circle' then
    circles[#circles + 1] = c
  end
end
eq(#circles, 3, 'loading pill draws three dots')
eq(circles[1][4], 3, 'first dot active in frame zero')
eq(circles[1][5].line_width, 2, 'active dot bold')
eq(circles[2][4], 2, 'second dot inactive in frame zero')
calls = {}
Loading.draw_pill(g, { small = {}, medium = {} }, 1)
circles = {}
for _, c in ipairs(calls) do
  if c[1] == 'circle' then
    circles[#circles + 1] = c
  end
end
eq(circles[2][4], 3, 'middle dot active in frame one')
eq(circles[2][5].line_width, 2, 'middle dot bold in frame one')
