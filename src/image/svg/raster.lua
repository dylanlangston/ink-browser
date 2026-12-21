-- Bounded scanline SVG rasterizer: renders row bands into compact strings/BMP rows.
local Chars = dofile('src/image/chars.lua')
local Async = dofile('src/async.lua')
local BMPWrite = dofile('src/image/bmp_write.lua')
local Font = dofile('src/image/svg/font.lua')
local Gradient = dofile('src/image/svg/gradient.lua')
local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min

local Raster = {}
local BYTE = Chars.byte
local BAND_ROWS = 4

local function step()
  Async.checkpoint()
  if Async.cancelled() then
    Async.checkpoint()
  end
end

local function put(r, g, b, a, idx, cr, cg, cb, al)
  if al >= 1 then
    r[idx] = floor(cr + 0.5)
    g[idx] = floor(cg + 0.5)
    b[idx] = floor(cb + 0.5)
    a[idx] = 255
  else
    local old_a = a[idx] / 255
    local out_a = al + old_a * (1 - al)
    if out_a > 0 then
      r[idx] = floor((cr * al + r[idx] * old_a * (1 - al)) / out_a + 0.5)
      g[idx] = floor((cg * al + g[idx] * old_a * (1 - al)) / out_a + 0.5)
      b[idx] = floor((cb * al + b[idx] * old_a * (1 - al)) / out_a + 0.5)
      a[idx] = floor(out_a * 255 + 0.5)
    end
  end
end

local POW2 = { 1, 2, 4, 8, 16 }

local function render_text(shape, y0, y1, r, g, b, a, w)
  local fill = shape.fill
  if not fill then
    return
  end
  local text = shape.text or ''
  local font_px = shape.fp or 1
  local cell = font_px / Font.ROWS
  local top = shape.y - font_px
  local gx = shape.x
  local advance = cell * Font.ADVANCE
  local solid = not fill.k
  local fcr, fcg, fcb, fal = 0, 0, 0, 1
  if solid then
    fcr, fcg, fcb, fal = fill[1], fill[2], fill[3], fill[4] or 1
  end
  for ci = 1, #text do
    local cols = Font.glyph(text:byte(ci))
    for row = 0, Font.ROWS - 1 do
      local py = top + row * cell
      local ya = max(y0, floor(py))
      local yb = min(y1, ceil(py + cell) - 1)
      if ya <= yb then
        local mask = POW2[row + 1]
        for col = 0, Font.COLS - 1 do
          if floor(cols[col + 1] / mask) % 2 == 1 then
            local px = gx + col * cell
            local xa = max(0, floor(px))
            local xb = min(w - 1, ceil(px + cell) - 1)
            for yy = ya, yb do
              local off = (yy - y0) * w
              for xx = xa, xb do
                local idx = off + xx + 1
                if solid then
                  put(r, g, b, a, idx, fcr, fcg, fcb, fal)
                else
                  local cr, cg, cb, ca = Gradient.sample(fill, xx + 0.5, yy + 0.5)
                  put(r, g, b, a, idx, cr, cg, cb, ca)
                end
              end
            end
          end
        end
      end
    end
    gx = gx + advance
  end
end

local function render_bands(plan, row_sink, bottom_up)
  local w, h = plan.w, plan.h
  local shapes = plan.shapes
  local nshapes = #shapes
  local cap = BAND_ROWS * w
  local r, g, b, a = {}, {}, {}, {}
  local xs = {}
  local xs_len = 0
  local bands = ceil(h / BAND_ROWS)
  for band = 0, bands - 1 do
    local y0, y1
    if bottom_up then
      y1 = h - 1 - band * BAND_ROWS
      y0 = max(0, y1 - BAND_ROWS + 1)
    else
      y0 = band * BAND_ROWS
      y1 = min(h - 1, y0 + BAND_ROWS - 1)
    end
    local rows = y1 - y0 + 1
    local total = rows * w
    for i = 1, total do
      r[i], g[i], b[i], a[i] = 0, 0, 0, 0
    end
    if total < cap then
      for i = total + 1, cap do
        r[i], g[i], b[i], a[i] = nil, nil, nil, nil
      end
    end
    for si = 1, nshapes do
      local shape = shapes[si]
      if shape.y1 >= y0 and shape.y0 <= y1 and shape.y1 >= shape.y0 then
        if shape.kind == 'text' then
          render_text(shape, y0, y1, r, g, b, a, w)
        else
          local pts = shape.pts
          local kind = shape.kind
          local fill, stroke = shape.fill, shape.stroke
          local fill_grad = fill and fill.k
          local stroke_grad = stroke and stroke.k
          local fcr, fcg, fcb, fal
          if fill and not fill_grad then
            fcr, fcg, fcb, fal = fill[1], fill[2], fill[3], fill[4] or 1
          end
          if fill and (kind == 'polygon' or kind == 'path') then
            for sub_i = 1, #shape.subs do
              local sub = shape.subs[sub_i]
              if sub.n >= 3 and sub.y1 >= y0 and sub.y0 <= y1 and sub.y0 <= sub.y1 then
                local fy0 = max(y0, sub.y0)
                local fy1 = min(y1, sub.y1)
                local p0, pn = sub.p0, sub.n
                for y = fy0, fy1 do
                  local row_off = (y - y0) * w
                  local yc = y + 0.5
                  local n_xs = 0
                  for i = 0, pn - 1 do
                    local ia = (p0 + i) * 2 - 1
                    local ib = (p0 + ((i + 1) % pn)) * 2 - 1
                    local ax, ay = pts[ia], pts[ia + 1]
                    local bx, by = pts[ib], pts[ib + 1]
                    if (ay <= yc and by > yc) or (by <= yc and ay > yc) then
                      n_xs = n_xs + 1
                      xs[n_xs] = ax + (yc - ay) * (bx - ax) / (by - ay)
                    end
                  end
                  for i = n_xs + 1, xs_len do
                    xs[i] = nil
                  end
                  xs_len = n_xs
                  table.sort(xs)
                  for i = 1, n_xs - 1, 2 do
                    local xa = max(0, floor(xs[i] + 0.5))
                    local xb = min(w - 1, floor(xs[i + 1] - 0.5))
                    if fill_grad then
                      for x = xa, xb do
                        local cr, cg, cb, ca = Gradient.sample(fill, x + 0.5, yc)
                        put(r, g, b, a, row_off + x + 1, cr, cg, cb, ca)
                      end
                    else
                      for x = xa, xb do
                        put(r, g, b, a, row_off + x + 1, fcr, fcg, fcb, fal)
                      end
                    end
                  end
                end
              end
            end
          end
          if stroke and (kind == 'polyline' or kind == 'polygon' or kind == 'path') then
            local scr, scg, scb, sal = 0, 0, 0, 1
            if not stroke_grad then
              scr, scg, scb, sal = stroke[1], stroke[2], stroke[3], stroke[4] or 1
            end
            local width = shape.width or max(0.65, shape.sw or 1)
            local half = max(0.5, width / 2)
            local half_sq = half * half
            for sub_i = 1, #shape.subs do
              local sub = shape.subs[sub_i]
              local pn = sub.n
              if pn >= 2 then
                local p0 = sub.p0
                local close = pn > 2 and (kind == 'polygon' or (kind == 'path' and sub.closed))
                local seg_count = pn - 1 + (close and 1 or 0)
                for seg = 0, seg_count - 1 do
                  local ia = (p0 + seg) * 2 - 1
                  local ib = (seg == pn - 1) and (p0 * 2 - 1) or ((p0 + seg + 1) * 2 - 1)
                  local ax, ay = pts[ia], pts[ia + 1]
                  local bx, by = pts[ib], pts[ib + 1]
                  local min_x = max(0, floor(min(ax, bx) - half - 1))
                  local max_x = min(w - 1, ceil(max(ax, bx) + half + 1))
                  local min_y = max(0, floor(min(ay, by) - half - 1))
                  local max_y = min(h - 1, ceil(max(ay, by) + half + 1))
                  if min_y <= max_y and max_y >= y0 and min_y <= y1 then
                    local sy0 = max(min_y, y0)
                    local sy1 = min(max_y, y1)
                    local dx, dy = bx - ax, by - ay
                    local len2 = dx * dx + dy * dy
                    for y = sy0, sy1 do
                      local row_off = (y - y0) * w
                      local py = y + 0.5
                      for x = min_x, max_x do
                        local px = x + 0.5
                        local t = len2 > 0 and ((px - ax) * dx + (py - ay) * dy) / len2 or 0
                        if t < 0 then
                          t = 0
                        elseif t > 1 then
                          t = 1
                        end
                        local cx, cy = ax + t * dx, ay + t * dy
                        local ddx, ddy = px - cx, py - cy
                        if ddx * ddx + ddy * ddy <= half_sq then
                          if stroke_grad then
                            local cr, cg, cb, ca = Gradient.sample(stroke, px, py)
                            put(r, g, b, a, row_off + x + 1, cr, cg, cb, ca)
                          else
                            put(r, g, b, a, row_off + x + 1, scr, scg, scb, sal)
                          end
                        end
                      end
                    end
                  end
                end
              end
            end
          end
        end
      end
    end
    if bottom_up then
      for y = y1, y0, -1 do
        step()
        row_sink(y, r, g, b, a, (y - y0) * w, w)
      end
    else
      for y = y0, y1 do
        step()
        row_sink(y, r, g, b, a, (y - y0) * w, w)
      end
    end
  end
end

function Raster.rgba(plan)
  local w = plan.w
  local row_chars = {}
  local parts = {}
  render_bands(plan, function(_, r, g, b, a, off, width)
    local base = 0
    for x = 0, width - 1 do
      local i = off + x + 1
      row_chars[base + 1] = BYTE[r[i]]
      row_chars[base + 2] = BYTE[g[i]]
      row_chars[base + 3] = BYTE[b[i]]
      row_chars[base + 4] = BYTE[a[i]]
      base = base + 4
    end
    parts[#parts + 1] = table.concat(row_chars)
  end, false)
  return table.concat(parts)
end

function Raster.bmp(plan, emit)
  local w, h = plan.w, plan.h
  step()
  emit(BMPWrite.header(w, h))
  local stride = BMPWrite.stride(w)
  local pad = stride > w and string.rep('\0', stride - w) or ''
  local row_chars = {}
  render_bands(plan, function(_, r, g, b, a, off, width)
    for x = 1, width do
      local i = off + x
      local alpha = a[i]
      if alpha < 128 then
        row_chars[x] = BYTE[255]
      else
        local lum = floor(0.299 * r[i] + 0.587 * g[i] + 0.114 * b[i] + 0.5)
        if lum < 0 then
          lum = 0
        elseif lum > 255 then
          lum = 255
        end
        row_chars[x] = BYTE[lum]
      end
    end
    local row = table.concat(row_chars)
    if pad ~= '' then
      row = row .. pad
    end
    emit(row)
  end, true)
  return w, h
end

return Raster
