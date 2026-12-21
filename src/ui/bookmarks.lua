local S = dofile('src/state.lua')
local Browser = dofile('src/browser.lua')
local Text = dofile('src/ui/text.lua')
local Widgets = dofile('src/ui/widgets.lua')
local Bookmarks = dofile('src/bookmarks.lua')

local BookmarksView = {}

local FONT_OPTS = setmetatable({}, { __mode = 'k' })

local function opts_for(font)
  local opts = FONT_OPTS[font]
  if not opts then
    opts = { font = font }
    FONT_OPTS[font] = opts
  end
  return opts
end

local function T(key, vars)
  return S.t and S.t(key, vars) or key
end

local function draw_text(g, font, x, y, text, right, width)
  local shown = Text.short(font, text, width)
  if right then
    x = x - Text.width(font, shown)
  end
  g:text(x, y, shown, opts_for(font))
  return shown
end

BookmarksView.draw = function(g, fonts, top, margin)
  local small, medium = fonts.small, fonts.medium
  local large = fonts.large or medium
  local tw = S.w - 2 * margin
  local edge = S.rtl and (S.w - margin) or margin
  local entries = Bookmarks.entries()
  draw_text(g, large, edge, top + 20, T('bookmarks.title'), S.rtl, tw)
  local footer_h = 64
  local footer_y = S.h - footer_h
  local list_top = top + 64
  local view_h = math.max(0, footer_y - list_top)
  local row_h = 68
  local content_h = #entries * row_h + 16
  local max_scroll = math.max(0, content_h - view_h)
  S.bookmarks_scroll_max = max_scroll
  local scroll = math.max(0, math.min(S.bookmarks_scroll or 0, max_scroll))
  S.bookmarks_scroll = scroll
  S.hits[#S.hits + 1] = {
    x = 0,
    y = list_top,
    w = S.w,
    h = view_h,
    scroll = function(delta)
      Browser.scroll_bookmarks(delta)
    end,
  }
  if #entries == 0 then
    draw_text(g, medium, edge, list_top + 32, T('bookmarks.empty'), S.rtl, tw)
  else
    local remove_label = T('bookmarks.remove')
    local remove_w = math.min(math.max(72, Text.width(small, remove_label) + 20), math.floor(tw * 0.45))
    local text_w = math.max(60, tw - remove_w - 12)
    local y = list_top + 8 - scroll
    for _, entry in ipairs(entries) do
      if y + row_h > list_top and y < footer_y then
        draw_text(g, medium, edge, y + 4, entry.title, S.rtl, text_w)
        draw_text(g, small, edge, y + 30, entry.url, S.rtl, text_w)
        local bx = S.rtl and margin or (S.w - margin - remove_w)
        local by = y + 18
        g:rect(bx, by, remove_w, 32, { radius = 16, line_width = Widgets.LINE })
        local label_x = bx + math.floor((remove_w - Text.width(small, remove_label)) / 2)
        g:text(
          label_x,
          by + math.floor((32 - (small.line_height or 20)) / 2) + 1,
          remove_label,
          opts_for(small)
        )
        g:line(margin, y + 60, S.w - margin, y + 60)
        local hit_top = math.max(y, list_top)
        local hit_bottom = math.min(y + row_h, footer_y)
        if hit_bottom > hit_top then
          local url = entry.url
          S.hits[#S.hits + 1] = {
            x = 0,
            y = hit_top,
            w = S.w,
            h = hit_bottom - hit_top,
            action = function()
              Browser.open_bookmark_entry(url)
            end,
          }
          local btn_top = math.max(by, list_top)
          local btn_bottom = math.min(by + 32, footer_y)
          if btn_bottom > btn_top then
            S.hits[#S.hits + 1] = {
              x = bx,
              y = btn_top,
              w = remove_w,
              h = btn_bottom - btn_top,
              action = function()
                Browser.remove_bookmark(url)
              end,
            }
          end
        end
      end
      y = y + row_h
    end
  end
  g:rect(0, footer_y, S.w, footer_h, { fill = true, color = 0 })
  g:line(0, footer_y, S.w, footer_y, { line_width = 1 })
  local bw, bh = 160, 44
  local bx = math.floor((S.w - bw) / 2)
  local by = footer_y + math.floor((footer_h - bh) / 2)
  g:rect(bx, by, bw, bh, { radius = 10, line_width = Widgets.LINE })
  local label = T('nav.back')
  local lw = Text.width(medium, label)
  g:text(
    bx + math.floor((bw - lw) / 2),
    by + math.floor((bh - (medium.line_height or 24)) / 2) + 1,
    label,
    opts_for(medium)
  )
  S.hits[#S.hits + 1] = {
    x = bx,
    y = by,
    w = bw,
    h = bh,
    action = function()
      Browser.close_bookmarks()
    end,
  }
end

return BookmarksView
