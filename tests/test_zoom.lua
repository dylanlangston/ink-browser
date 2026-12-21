local Zoom = dofile('src/zoom.lua')
local Fonts = dofile('src/fonts.lua')

local function font(name, px, lh)
  return {
    name = name,
    px = px,
    line_height = lh,
    measure = function(self, s)
      return #s * self.px
    end,
  }
end

local fonts = {
  small = font('small', 17, 20),
  medium = font('medium', 20, 24),
  large = font('large', 26, 30),
}
function fonts:size(px)
  return font('size', px, math.floor(px * 1.2 + 0.5))
end
local ctx = { fonts = fonts }

eq(Zoom.scale(100), 1, '100 percent scale')
eq(Zoom.scale(125), 1.25, '125 percent scale')
eq(Zoom.scale(150), 1.5, '150 percent scale')
eq(Zoom.fonts(ctx, 100), fonts, '100 percent uses base fonts')
local f125 = Zoom.fonts(ctx, 125)
eq(f125.medium.px, 25, '125 percent scales medium px')
eq(f125.medium.line_height, 30, '125 percent scales medium line height')
check(f125.medium:measure('abc') > fonts.medium:measure('abc'), '125 percent text measures wider')
local f150 = Zoom.fonts(ctx, 150)
eq(f150.medium.px, 30, '150 percent scales medium px')
eq(f150.medium.line_height, 36, '150 percent scales medium line height')
check(f150.medium:measure('abc') > f125.medium:measure('abc'), '150 percent text wider than 125')
eq(Zoom.fonts(ctx, 175), fonts, 'invalid level falls back to 100 percent')
eq(Zoom.fonts(ctx, 125), f125, 'scaled fonts cached per level')

local no_size =
  { small = font('small', 17, 20), medium = font('medium', 20, 24), large = font('large', 26, 30) }
local fallback = Zoom.fonts({ fonts = no_size }, 125)
eq(fallback.medium, no_size.large, 'fallback maps medium to large')
eq(fallback.small, no_size.small, 'fallback keeps small at 125')
local fallback150 = Zoom.fonts({ fonts = no_size }, 150)
eq(fallback150.small, no_size.medium, 'fallback maps small to medium at 150')
eq(fallback150.medium, no_size.large, 'fallback maps medium to large at 150')

local detail_calls = {}
local detail_fonts = {
  small = font('small', 17, 20),
  medium = font('medium', 20, 24),
  large = font('large', 26, 30),
}
function detail_fonts:size(px, sample)
  detail_calls[#detail_calls + 1] = { px = px, sample = sample }
  return font('detail', px, math.floor(px * 1.3 + 0.5))
end
local detail_ctx = { fonts = detail_fonts }
local d100 = Zoom.fonts(detail_ctx, 100)
eq(d100, detail_fonts, '100 percent keeps base fonts identity')
local base_resolved = Fonts.resolve(d100, 'medium', 'Hello')
eq(base_resolved.name, 'detail', 'sample resolution works at 100 percent')
eq(detail_calls[#detail_calls].px, 20, '100 percent resolves at base role px')
eq(detail_calls[#detail_calls].sample, 'Hello', '100 percent samples run text')
local d125_detail = Zoom.fonts(detail_ctx, 125)
eq(Fonts.px(d125_detail, 'small'), 21, '125 percent small target px')
eq(Fonts.px(d125_detail, 'medium'), 25, '125 percent medium target px')
eq(Fonts.px(d125_detail, 'large'), 33, '125 percent large target px')
local symbol_resolved = Fonts.resolve(d125_detail, 'medium', '❤️')
eq(symbol_resolved.name, 'detail', 'zoom sample resolution returns host font')
eq(detail_calls[#detail_calls].px, 25, 'zoom sample resolution uses scaled px')
eq(detail_calls[#detail_calls].sample, '❤', 'zoom sample resolution strips variation selectors')
local d150_detail = Zoom.fonts(detail_ctx, 150)
eq(Fonts.px(d150_detail, 'medium'), 30, '150 percent medium target px')
eq(Fonts.resolve(d150_detail, 'medium', 'A').name, 'detail', '150 percent sample resolution works')
eq(detail_calls[#detail_calls].px, 30, '150 percent resolution uses scaled px')
eq(Fonts.resolve(fallback, 'medium', 'A'), no_size.large, 'fallback font sets resolve to mapped base')
