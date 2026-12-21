local S = dofile('src/state.lua')
local Browser = dofile('src/browser.lua')
local Alert = dofile('src/ui/alert.lua')
local Text = dofile('src/ui/text.lua')

local Share = {}

local function T(key, vars)
  return S.t and S.t(key, vars) or key
end

local function draw_grid(g, qr, x, y, w, h)
  local total = qr.size + 8
  local scale = math.floor(math.min(w / total, h / total))
  if scale < 1 then
    return
  end
  local side = total * scale
  local ox = x + math.floor((w - side) / 2)
  local oy = y + math.floor((h - side) / 2)
  local gx, gy = ox + 4 * scale, oy + 4 * scale
  local paper = S.dark and { fill = true } or { fill = true, color = 0 }
  local ink = S.dark and { fill = true, color = 0 } or { fill = true }
  g:rect(ox, oy, side, side, paper)
  for r = 1, qr.size do
    local row = qr.rows[r]
    local run = nil
    for c = 1, qr.size do
      if row:byte(c) == 49 then
        if not run then
          run = c
        end
      elseif run then
        g:rect(gx + (run - 1) * scale, gy + (r - 1) * scale, (c - run) * scale, scale, ink)
        run = nil
      end
    end
    if run then
      g:rect(gx + (run - 1) * scale, gy + (r - 1) * scale, (qr.size - run + 1) * scale, scale, ink)
    end
  end
end

local function share_body(qr, caption)
  return function(g, fonts, x, y, w, h)
    local small = fonts.small
    local lh = small.line_height or 20
    if qr then
      caption = caption or T('share.caption_page')
      local cw = Text.width(small, caption)
      g:text(x + math.floor((w - cw) / 2), y, caption, Alert.opts(small))
      draw_grid(g, qr, x, y + lh + 6, w, h - lh - 6)
      return
    end
    local message = T('share.no_url')
    if S.share and S.share.err == 'too_long' then
      message = T('share.too_long')
    end
    local mw = Text.width(small, message)
    g:text(x + math.floor((w - mw) / 2), y + 8, message, Alert.opts(small))
  end
end

function Share.draw(g, fonts)
  local share = S.share
  if not share then
    return
  end
  local title = share.title_key and T(share.title_key) or share.title or T('share.title')
  local caption = share.caption_key and T(share.caption_key) or share.caption
  Alert.draw(g, fonts, {
    title = title,
    message = share.url ~= '' and share.url or T('share.no_page_open'),
    button = T('alert.close'),
    body = share_body(share.qr, caption),
    on_close = function()
      Browser.close_share()
    end,
  })
end

return Share
