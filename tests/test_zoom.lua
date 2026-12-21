local Zoom = dofile('src/zoom.lua')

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
