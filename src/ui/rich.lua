local S = dofile('src/state.lua')
local Browser = dofile('src/browser.lua')
local Text = dofile('src/ui/text.lua')

local Rich = {}

local FONT_OPTS = setmetatable({}, { __mode = 'k' })

local function opts_for(font)
  local o = FONT_OPTS[font]
  if not o then
    o = { font = font }
    FONT_OPTS[font] = o
  end
  return o
end

local function pick_font(page_fonts, fonts, ref)
  if type(ref) == 'string' then
    return page_fonts[ref] or page_fonts.medium or fonts.medium or fonts.small
  end
  if ref ~= nil then
    return ref
  end
  return page_fonts.medium or fonts.medium or fonts.small
end

local function page_scroll_region(doc, top, content_h)
  local region = {
    x = 0,
    y = top,
    w = S.w,
    h = content_h,
    scroll = function(delta)
      Browser.scroll_by(delta)
    end,
  }
  if (tonumber(doc.viewport_w or doc.width) or S.w) > S.w then
    region.scroll_xy = function(dx, dy)
      Browser.scroll_by_xy(dx, dy)
    end
  end
  return region
end

function Rich.draw(g, fonts, doc, top)
  local scroll, scroll_x = S.scroll or 0, S.scroll_x or 0
  local content_h = S.content_h
  local scale = doc.scale or 1
  local page_fonts = S.page_fonts or fonts
  S.hits[#S.hits + 1] = page_scroll_region(doc, top, content_h)
  local function sx(v)
    return math.floor(v * scale + 0.5)
  end
  local function sy(v)
    return math.floor(v * scale + 0.5)
  end
  local function sw(v)
    return math.max(1, math.ceil(v * scale))
  end
  local function shifted(op)
    return op.fixed and 0 or scroll
  end
  local function op_x(op)
    return sx(op.x) - (op.fixed and 0 or scroll_x)
  end
  local function visible_text(font, x, text)
    if x >= S.w then
      return false
    end
    if x < 0 then
      return x + Text.width(font, text) > 0
    end
    return true
  end
  for _, op in ipairs(doc.ops or {}) do
    if op.kind == 'fill' then
      local x, y = op_x(op), top + sy(op.y) - shifted(op)
      local w, h = sw(op.w), sw(op.h)
      if y + h >= top and y <= top + content_h and x + w >= 0 and x <= S.w then
        local opts = { fill = true, color = op.color }
        if op.radius and op.radius > 0 then
          opts.radius = math.max(1, math.floor(op.radius * scale + 0.5))
        end
        g:rect(x, y, w, h, opts)
      end
    elseif op.kind == 'pattern' then
      local x, y = op_x(op), top + sy(op.y) - shifted(op)
      local w, h = sw(op.w), sw(op.h)
      if y + h >= top and y <= top + content_h and x + w >= 0 and x <= S.w then
        g:pattern(x, y, w, h, { density = op.density })
      end
    elseif op.kind == 'bgtile' then
      local ex, ey = op_x(op), top + sy(op.y) - scroll
      local ew, eh = sw(op.w), sw(op.h)
      local x0, y0 = math.max(ex, 0), math.max(ey, top)
      local x1, y1 = math.min(ex + ew, S.w), math.min(ey + eh, top + content_h)
      if x1 > x0 and y1 > y0 then
        local tw, th = sw(op.tile_w), sw(op.tile_h)
        local tile_x, tile_y
        if op.attachment == 'fixed' then
          tile_x, tile_y = sx(op.pos_x), top + sy(op.pos_y)
        else
          tile_x, tile_y = ex + sx(op.pos_x), ey + sy(op.pos_y)
        end
        local rep = op['repeat'] or 'repeat'
        local rx0, ry0, rx1, ry1
        if rep == 'no-repeat' then
          rx0, ry0, rx1, ry1 = tile_x, tile_y, tile_x + tw, tile_y + th
        elseif rep == 'repeat-x' then
          rx0, ry0, rx1, ry1 = x0, tile_y, x1, tile_y + th
        elseif rep == 'repeat-y' then
          rx0, ry0, rx1, ry1 = tile_x, y0, tile_x + tw, y1
        else
          rx0, ry0, rx1, ry1 = x0, y0, x1, y1
        end
        local px0, py0 = math.max(x0, rx0), math.max(y0, ry0)
        local px1, py1 = math.min(x1, rx1), math.min(y1, ry1)
        if px1 > px0 and py1 > py0 then
          local d = op.density or 0
          if d >= 5 and d <= 95 then
            g:rect(px0, py0, px1 - px0, py1 - py0, { fill = true, color = 0 })
            g:pattern(px0, py0, px1 - px0, py1 - py0, { density = d })
          else
            g:rect(px0, py0, px1 - px0, py1 - py0, { fill = true, color = d >= 96 and 15 or 0 })
          end
        end
      end
    elseif op.kind == 'text' then
      local y = top + sy(op.y) - shifted(op)
      local x = op_x(op)
      if y + 30 >= top and y <= top + content_h then
        local font = pick_font(page_fonts, fonts, op.font)
        if visible_text(font, x, op.text) then
          local opts
          if op.color ~= nil then
            opts = { font = font, color = op.color }
          else
            opts = opts_for(font)
          end
          g:text(x, y, op.text, opts)
        end
      end
    elseif op.kind == 'circle' then
      local y = top + sy(op.y) - shifted(op)
      local x = op_x(op)
      local r = math.max(1, math.floor(op.r * scale + 0.5))
      if y + r >= top and y - r <= top + content_h and x + r >= 0 and x - r <= S.w then
        local opts
        if op.color ~= nil then
          opts = { line_width = 1, color = op.color }
        else
          opts = { line_width = 1 }
        end
        g:circle(x, y, r, opts)
      end
    elseif op.kind == 'outline' then
      local x, y = op_x(op), top + sy(op.y) - shifted(op)
      local w, h = sw(op.w), sw(op.h)
      if y + h >= top and y <= top + content_h and x + w >= 0 and x <= S.w then
        local opts = { line_width = math.max(1, math.floor((op.line_width or 1) * scale + 0.5)) }
        if op.color ~= nil then
          opts.color = op.color
        end
        if op.radius and op.radius > 0 then
          opts.radius = math.max(1, math.floor(op.radius * scale + 0.5))
        end
        g:rect(x, y, w, h, opts)
      end
    elseif op.kind == 'link' then
      local y = top + sy(op.y) - shifted(op)
      local h = sw(op.h)
      local x, w = op_x(op), sw(op.w)
      if y + h >= top and y <= top + content_h and x + w >= 0 and x <= S.w then
        local ul_y = y + math.max(8, h - 3)
        g:line(x, ul_y, x + w, ul_y, { line_width = 1 })
        S.hits[#S.hits + 1] = {
          x = x,
          y = y,
          w = w,
          h = h,
          action = function()
            Browser.follow(op.href, op.download)
          end,
        }
      end
    end
  end
end

return Rich
