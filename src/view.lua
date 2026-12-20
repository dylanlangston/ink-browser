-- Drawing the browser page, chrome buttons and hit regions.
local S = dofile('src/state.lua')
local Browser = dofile('src/browser.lua')
local Text = dofile('src/ui/text.lua')

local View = {}
View.TOP = 64
View.BOTTOM = 40
View.M = 16

local FONT_OPTS = setmetatable({}, { __mode = 'k' })

local function opts_for(font)
  local o = FONT_OPTS[font]
  if not o then
    o = { font = font }
    FONT_OPTS[font] = o
  end
  return o
end

local function error_text(err)
  if err == 'network' or err == 'too_many_redirects' then
    return 'Network error. Check the address and connection.'
  elseif err == 'too_large' then
    return 'This page is too large to open.'
  elseif err == 'empty' then
    return 'No readable text was found on this page.'
  elseif err == 'not_html' then
    return 'This address is not a readable web page.'
  elseif err == 'auth' then
    return 'The server needs a sign-in.'
  elseif err == 'io_error' then
    return 'Could not read the downloaded page.'
  end
  local code = tostring(err or ''):match('^http_(%d+)$')
  if code then
    return 'Server returned HTTP ' .. code .. '.'
  end
  return 'Could not open this page (' .. tostring(err) .. ').'
end

local function draw_top(g, fonts, title, subtitle, opts)
  g:rect(0, 0, S.w, View.TOP, { fill = true, color = 0 })
  if opts.back then
    local cx, cy = 16, 18
    g:line(cx + 12, cy, cx, cy + 12, { line_width = 3 })
    g:line(cx, cy + 12, cx + 12, cy + 24, { line_width = 3 })
    S.hits[#S.hits + 1] = {
      x = 4,
      y = 4,
      w = 42,
      h = View.TOP - 8,
      action = function()
        Browser.back()
      end,
    }
  end
  local left = opts.back and 46 or View.M
  local right = S.w - (opts.action_label and 90 or View.M)
  local tw = math.max(40, right - left)
  local title_font = fonts.medium or fonts.medium
  g:text(left, 8, Text.short(title_font, title or '', tw), opts_for(title_font))
  local small = fonts.small
  g:text(left, 36, Text.short(small, subtitle or '', tw), opts_for(small))
  if opts.action_label and opts.action then
    local bw, bh = 76, 36
    local bx, by = S.w - View.M - bw, 14
    g:rect(bx, by, bw, bh, { radius = 8, line_width = 2 })
    local label = opts.action_label
    local lw = Text.width(small, label)
    g:text(bx + math.floor((bw - lw) / 2), by + 8, label, opts_for(small))
    S.hits[#S.hits + 1] = { x = bx, y = by, w = bw, h = bh, action = opts.action }
  end
  g:line(0, View.TOP - 1, S.w, View.TOP - 1, { line_width = 1 })
end

local function draw_content(g, fonts, doc)
  local top, scroll = View.TOP, S.scroll or 0
  local content_h = S.content_h
  local bottom = top + content_h
  S.hits[#S.hits + 1] = {
    x = 0,
    y = top,
    w = S.w,
    h = content_h,
    scroll = function(delta)
      Browser.scroll_by(delta)
    end,
  }
  local lines = doc.lines
  local lo, hi = 1, #lines
  while lo < hi do
    local mid = math.floor((lo + hi) / 2)
    local l = lines[mid]
    if l.y + l.h < scroll then
      lo = mid + 1
    else
      hi = mid
    end
  end
  for i = lo, #lines do
    local line = lines[i]
    if line.y > scroll + content_h + 40 then
      break
    end
    local sy = top + line.y - scroll
    if sy >= top and sy + line.h <= bottom then
      if line.kind == 'text' then
        local font = fonts[line.font] or fonts.medium
        g:text(line.x, sy, line.text, opts_for(font))
        if line.links then
          local uy = sy + math.max(12, (line.line_height or 24) - 4)
          for _, l in ipairs(line.links) do
            g:line(l.x, uy, l.x + math.max(2, l.w - 1), uy, { line_width = 1 })
            S.hits[#S.hits + 1] = {
              x = math.floor(l.x),
              y = sy,
              w = math.max(8, math.ceil(l.w)),
              h = line.h,
              action = function()
                Browser.follow(l.href)
              end,
            }
          end
        end
      elseif line.kind == 'image' then
        local rec = line.rec
        local box = rec.box
        local by = top + box.y - scroll
        if rec.image and box then
          local iw, ih = rec.image.width, rec.image.height
          if iw > 0 and ih > 0 then
            local scale = math.min(box.w / iw, box.h / ih)
            local dw, dh = math.max(1, math.floor(iw * scale)), math.max(1, math.floor(ih * scale))
            local dx = box.x + math.floor((box.w - dw) / 2)
            local dy = by + math.floor((box.h - dh) / 2)
            g:image(rec.image, dx, dy, { w = dw, h = dh })
          end
        elseif box then
          g:rect(box.x, by, box.w, box.h, { radius = 4, line_width = 1 })
          local small = fonts.small
          local label = rec.alt ~= '' and rec.alt or 'Image'
          local wrapped = Text.wrap(small, label, math.max(40, box.w - 20))
          local lh = small.line_height or 20
          local max_lines = math.max(1, math.floor((box.h - 12) / lh))
          local count = math.min(#wrapped, max_lines, 3)
          local start_y = by + math.floor((box.h - count * lh) / 2)
          for n = 1, count do
            local text = wrapped[n]
            local tw = Text.width(small, text)
            g:text(box.x + math.floor((box.w - tw) / 2), start_y + (n - 1) * lh, text, opts_for(small))
          end
        end
        if box and rec.href then
          S.hits[#S.hits + 1] = {
            x = box.x,
            y = by,
            w = box.w,
            h = box.h,
            action = function()
              Browser.follow(rec.href)
            end,
          }
        end
      elseif line.kind == 'field' then
        local field = line.field
        local box = field.box
        local by = top + box.y - scroll
        g:rect(box.x, by, box.w, box.h, { radius = 8, line_width = 2 })
        local small = fonts.small
        local label = Text.short(small, field.label or 'Search', box.w - 24)
        g:text(
          box.x + 12,
          by + math.floor((box.h - (small.line_height or 20)) / 2) + 1,
          label,
          opts_for(small)
        )
        S.hits[#S.hits + 1] = {
          x = box.x,
          y = by,
          w = box.w,
          h = box.h,
          action = function()
            Browser.edit_field(field)
          end,
        }
      elseif line.kind == 'rule' then
        g:line(line.x, sy, line.x + line.w, sy, { line_width = 1 })
      end
    end
  end
end

local function draw_footer(g, fonts)
  local y = S.h - View.BOTTOM
  g:rect(0, y, S.w, View.BOTTOM, { fill = true, color = 0 })
  g:line(0, y, S.w, y, { line_width = 1 })
  local small = fonts.small
  local bw, bh = 84, 30
  local by = y + 5
  g:rect(View.M, by, bw, bh, { radius = 7, line_width = 2 })
  local prev = 'Prev'
  g:text(View.M + math.floor((bw - Text.width(small, prev)) / 2), by + 4, prev, opts_for(small))
  S.hits[#S.hits + 1] = {
    x = View.M,
    y = by,
    w = bw,
    h = bh,
    action = function()
      Browser.page(-1)
    end,
  }
  local nx = S.w - View.M - bw
  g:rect(nx, by, bw, bh, { radius = 7, line_width = 2 })
  local next_label = 'Next'
  g:text(nx + math.floor((bw - Text.width(small, next_label)) / 2), by + 4, next_label, opts_for(small))
  S.hits[#S.hits + 1] = {
    x = nx,
    y = by,
    w = bw,
    h = bh,
    action = function()
      Browser.page(1)
    end,
  }
  local pct = tostring(Browser.percent()) .. '%'
  g:text(math.floor((S.w - Text.width(small, pct)) / 2), by + 4, pct, opts_for(small))
end

local function draw_center(g, fonts, title, subtitle, button_label, action)
  local large = fonts.large or fonts.medium
  local small = fonts.small
  local tw = S.w - 2 * View.M
  local y = View.TOP + 100
  g:text(View.M, y, Text.short(large, title, tw), opts_for(large))
  y = y + 48
  for line in tostring(subtitle or ''):gmatch('[^\n]+') do
    for _, wrapped in ipairs(Text.wrap(small, line, tw)) do
      g:text(View.M, y, wrapped, opts_for(small))
      y = y + 24
    end
  end
  if button_label and action then
    local bw, bh = 160, 44
    local bx, by = math.floor((S.w - bw) / 2), math.min(y + 28, S.h - View.BOTTOM - 80)
    g:rect(bx, by, bw, bh, { radius = 10, line_width = 2 })
    local lw = Text.width(fonts.medium, button_label)
    g:text(bx + math.floor((bw - lw) / 2), by + 9, button_label, opts_for(fonts.medium))
    S.hits[#S.hits + 1] = { x = bx, y = by, w = bw, h = bh, action = action }
  end
end

function View.draw(g)
  local fonts = S.fonts
  S.hits = S.hits or {}
  S.content_h = math.max(60, S.h - View.TOP - View.BOTTOM)
  if S.doc then
    local title = S.doc.title ~= '' and S.doc.title or 'Ink Browser'
    local subtitle = (S.url or ''):gsub('^https?://', ''):gsub('/$', '')
    draw_content(g, fonts, S.doc)
    draw_top(g, fonts, title, subtitle, {
      back = #S.history > 0,
      action_label = 'Reload',
      action = function()
        Browser.reload()
      end,
    })
    S.hits[#S.hits + 1] = {
      x = 46,
      y = 4,
      w = math.max(40, S.w - 46 - 90),
      h = View.TOP - 8,
      action = function()
        Browser.edit_url()
      end,
    }
    draw_footer(g, fonts)
  elseif S.error then
    draw_top(g, fonts, 'Ink Browser', (S.error_url or S.url or ''):gsub('^https?://', ''), {
      back = #S.history > 0,
    })
    S.hits[#S.hits + 1] = {
      x = View.M,
      y = 4,
      w = S.w - 2 * View.M,
      h = View.TOP - 8,
      action = function()
        Browser.edit_url()
      end,
    }
    draw_center(g, fonts, 'Could not open page', error_text(S.error), 'Retry', function()
      Browser.reload()
    end)
  else
    draw_top(g, fonts, 'Ink Browser', (S.loading_url or S.url or ''):gsub('^https?://', ''), {
      back = #S.history > 0,
    })
    S.hits[#S.hits + 1] = {
      x = View.M,
      y = 4,
      w = S.w - 2 * View.M,
      h = View.TOP - 8,
      action = function()
        Browser.edit_url()
      end,
    }
    draw_center(g, fonts, 'Loading…', S.loading_url or S.url or '', nil, nil)
  end
end

return View
