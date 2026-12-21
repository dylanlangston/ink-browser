local S = dofile('src/state.lua')
local Text = dofile('src/ui/text.lua')
local Widgets = dofile('src/ui/widgets.lua')

local Alert = {}

local FONT_OPTS = setmetatable({}, { __mode = 'k' })

local function opts_for(font)
  local opts = FONT_OPTS[font]
  if not opts then
    opts = { font = font }
    FONT_OPTS[font] = opts
  end
  return opts
end

Alert.opts = opts_for

local function T(key, vars)
  return S.t and S.t(key, vars) or key
end

local function wrap_chars(font, s, width)
  local lines = {}
  local total = utf8.len(s)
  if total then
    if total == 0 then
      return lines
    end
    local start_cp = 1
    while start_cp <= total do
      local start = utf8.offset(s, start_cp)
      local lo, hi, best = start_cp, total, start_cp
      while lo <= hi do
        local mid = math.floor((lo + hi) / 2)
        local cut = utf8.offset(s, mid + 1)
        local trial = s:sub(start, cut - 1)
        if Text.width(font, trial) <= width then
          best = mid
          lo = mid + 1
        else
          hi = mid - 1
        end
      end
      local cut = utf8.offset(s, best + 1)
      lines[#lines + 1] = s:sub(start, cut - 1)
      start_cp = best + 1
    end
    return lines
  end
  local start = 1
  while start <= #s do
    local lo, hi, best = start, #s, start
    while lo <= hi do
      local mid = math.floor((lo + hi) / 2)
      if Text.width(font, s:sub(start, mid)) <= width then
        best = mid
        lo = mid + 1
      else
        hi = mid - 1
      end
    end
    lines[#lines + 1] = s:sub(start, best)
    start = best + 1
  end
  return lines
end

function Alert.draw(g, fonts, options)
  local w, h = S.w, S.h
  local margin, pad = 10, 14
  local card_w, card_h = w - margin * 2, h - margin * 2
  g:rect(0, 0, w, h, { fill = true, color = 0 })
  Widgets.shade(g, 0, 0, w, h, 6)
  g:rect(margin, margin, card_w, card_h, { radius = 14, fill = true, color = 0 })
  g:rect(margin, margin, card_w, card_h, { radius = 14, line_width = Widgets.PRIMARY })
  local x, inner_w = margin + pad, card_w - pad * 2
  local large = fonts.large or fonts.medium
  local medium = fonts.medium
  local small = fonts.small
  local y = margin + pad + 2
  local title = options.title or T('alert.title')
  local title_shown = Text.short(large, title, inner_w)
  local title_x = S.rtl and (x + inner_w - Text.width(large, title_shown)) or x
  g:text(title_x, y, title_shown, opts_for(large))
  y = y + (large.line_height or 30) + 6
  local lines = {}
  if options.message and options.message ~= '' then
    lines = wrap_chars(small, tostring(options.message), inner_w)
  end
  local lh = small.line_height or 20
  for _, line in ipairs(lines) do
    local line_x = S.rtl and (x + inner_w - Text.width(small, line)) or x
    g:text(line_x, y, line, opts_for(small))
    y = y + lh + 4
  end
  local button = options.button or T('alert.close')
  local bh = 44
  local button_y = margin + card_h - pad - bh
  local body_top = y + 4
  local body_h = math.max(0, button_y - 8 - body_top)
  if options.body then
    options.body(g, fonts, x, body_top, inner_w, body_h)
  end
  local bw = math.min(180, inner_w)
  local bx = math.floor((w - bw) / 2)
  g:rect(bx, button_y, bw, bh, { radius = 10, line_width = Widgets.PRIMARY })
  local lw = Text.width(medium, button)
  g:text(bx + math.floor((bw - lw) / 2), button_y + 9, button, opts_for(medium))
  if options.on_close then
    S.hits[#S.hits + 1] = {
      x = 0,
      y = 0,
      w = w,
      h = h,
      action = function()
        options.on_close()
      end,
    }
    S.hits[#S.hits + 1] = {
      x = margin,
      y = margin,
      w = card_w,
      h = card_h,
    }
    S.hits[#S.hits + 1] = {
      x = bx,
      y = button_y,
      w = bw,
      h = bh,
      action = function()
        options.on_close()
      end,
    }
  end
end

return Alert
