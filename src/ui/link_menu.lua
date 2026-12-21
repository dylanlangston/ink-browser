local S = dofile('src/state.lua')
local Browser = dofile('src/browser.lua')
local Text = dofile('src/ui/text.lua')
local Widgets = dofile('src/ui/widgets.lua')

local LinkMenu = {}

local FONT_OPTS = setmetatable({}, { __mode = 'k' })

local function opts_for(font)
  local options = FONT_OPTS[font]
  if not options then
    options = { font = font }
    FONT_OPTS[font] = options
  end
  return options
end

local function T(key, vars)
  return S.t and S.t(key, vars) or key
end

local function text_x(font, s, x, w)
  return S.rtl and (x + w - Text.width(font, s)) or x
end

function LinkMenu.draw(g, fonts)
  local menu = S.link_menu
  if not menu then
    return
  end
  local small = fonts.small
  local medium = fonts.medium
  local w, h = S.w, S.h
  local margin = 12
  local card_w = math.min(380, w - 2 * margin)
  local row_h = 42
  local title_lh = medium.line_height or 24
  local sub_lh = small.line_height or 20
  local card_h = 12 + title_lh + 4 + sub_lh + 8 + row_h * 2 + 4
  local x = math.floor((w - card_w) / 2)
  local y = math.floor((h - card_h) / 2)
  S.hits[#S.hits + 1] = {
    x = 0,
    y = 0,
    w = w,
    h = h,
    action = function()
      Browser.close_link_menu()
    end,
  }
  Widgets.shade(g, 0, 0, w, h, 6)
  g:rect(x, y, card_w, card_h, { radius = 12, fill = true, color = 0 })
  g:rect(x, y, card_w, card_h, { radius = 12, line_width = Widgets.PRIMARY })
  local ty = y + 12
  local label = T('link.title')
  g:text(text_x(medium, label, x + 14, card_w - 28), ty, label, opts_for(medium))
  ty = ty + title_lh + 4
  local href = Text.short(small, menu.href or '', card_w - 28)
  g:text(text_x(small, href, x + 14, card_w - 28), ty, href, opts_for(small))
  local rule_y = ty + sub_lh + 8
  g:line(x + 10, rule_y, x + card_w - 10, rule_y, { line_width = 1 })
  local share_y = rule_y + 4
  local share_label = T('link.share_qr')
  g:text(text_x(medium, share_label, x + 14, card_w - 28), share_y + 10, share_label, opts_for(medium))
  S.hits[#S.hits + 1] = {
    x = x,
    y = share_y,
    w = card_w,
    h = row_h,
    action = function()
      Browser.open_link_share(menu.href)
    end,
  }
  local cancel_y = share_y + row_h
  g:line(x + 10, cancel_y, x + card_w - 10, cancel_y, { line_width = 1 })
  local cancel_label = T('alert.cancel')
  g:text(text_x(medium, cancel_label, x + 14, card_w - 28), cancel_y + 10, cancel_label, opts_for(medium))
  S.hits[#S.hits + 1] = {
    x = x,
    y = cancel_y,
    w = card_w,
    h = row_h,
    action = function()
      Browser.close_link_menu()
    end,
  }
end

return LinkMenu
