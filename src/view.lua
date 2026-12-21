-- Drawing the browser page, minimal top bar and hit regions.
local S = dofile('src/state.lua')
local Browser = dofile('src/browser.lua')
local Text = dofile('src/ui/text.lua')
local Icons = dofile('src/ui/icons.lua')
local Widgets = dofile('src/ui/widgets.lua')
local Loading = dofile('src/ui/loading.lua')
local Placeholder = dofile('src/ui/placeholder.lua')
local Name = dofile('src/download_name.lua')
local Lazy = dofile('src/lazy.lua')

local function ui_panel(name)
  local ui = Lazy.ui()
  return ui and ui[name] or nil
end

local View = {}
View.TOP = 64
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

local function pick_font(page_fonts, fonts, ref)
  if type(ref) == 'string' then
    return page_fonts[ref] or page_fonts.medium or fonts.medium or fonts.small
  end
  if ref ~= nil then
    return ref
  end
  return page_fonts.medium or fonts.medium or fonts.small
end

local function T(key, vars)
  return S.t and S.t(key, vars) or key
end

local function error_text(err)
  if err == 'network' or err == 'too_many_redirects' then
    return T('view.error_network')
  elseif err == 'too_large' then
    return T('view.error_too_large')
  elseif err == 'empty' then
    return T('view.error_empty')
  elseif err == 'not_html' then
    return T('view.error_not_html')
  elseif err == 'auth' then
    return T('view.error_auth')
  elseif err == 'io_error' then
    return T('view.error_io')
  elseif err == 'stopped' then
    return T('view.error_stopped')
  end
  local code = tostring(err or ''):match('^http_(%d+)$')
  if code then
    return T('view.error_http', { code = code })
  end
  return T('view.error_other', { err = tostring(err) })
end

local function download_error(err)
  if err == 'too_large' then
    return T('download.error_too_large')
  elseif err == 'network' then
    return T('download.error_network')
  elseif err == 'auth' then
    return T('download.error_auth')
  elseif err == 'io_error' then
    return T('download.error_io')
  elseif err == 'too_many_redirects' then
    return T('download.error_redirects')
  elseif err == 'cancelled' or err == 'stopped' then
    return T('download.error_cancelled')
  end
  local code = tostring(err or ''):match('^http_(%d+)$')
  if code then
    return T('download.error_http', { code = code })
  end
  return T('download.error_other', { err = tostring(err) })
end

local function download_message(dl)
  if dl.state == 'saving' then
    return T('download.progress', { name = tostring(dl.name or T('download.file')) })
  elseif dl.state == 'done' then
    return T('download.done', {
      name = tostring(dl.name or T('download.file')),
      size = Name.size_text(dl.size),
    })
  elseif dl.err == 'cancelled' then
    return T('download.error_cancelled')
  end
  return T('download.failed_status', { error = download_error(dl.err) })
end

local function chevron(g, x, cy, dir, enabled)
  local w = enabled and Widgets.CHEVRON or 1
  local dx = dir == 'back' and 6 or -6
  g:line(x + dx, cy - 10, x - dx, cy, { line_width = w })
  g:line(x - dx, cy, x + dx, cy + 10, { line_width = w })
end

local function draw_top(g, fonts)
  local w, h = S.w, View.TOP
  g:rect(0, 0, w, h, { fill = true, color = 0 })
  Widgets.shade(g, 0, 0, w, h - 2, 8)
  local cy = math.floor(h / 2)
  local can_back = #S.history > 0
  local can_forward = #S.forward > 0
  chevron(g, 24, cy, 'back', can_back)
  chevron(g, 72, cy, 'forward', can_forward)
  if can_back then
    S.hits[#S.hits + 1] = {
      x = 2,
      y = 4,
      w = 44,
      h = h - 8,
      action = function()
        Browser.back()
      end,
    }
  end
  if can_forward then
    S.hits[#S.hits + 1] = {
      x = 50,
      y = 4,
      w = 44,
      h = h - 8,
      action = function()
        Browser.forward()
      end,
    }
  end
  local px, py, pw, ph = 96, 9, w - 96 - 46, 46
  local radius = math.floor(ph / 2)
  g:rect(px, py, pw, ph, { radius = radius, fill = true, color = 0 })
  g:rect(px, py, pw, ph, { radius = radius, line_width = Widgets.LINE })
  local loading = S.loading == true
  local url = (loading and S.loading_url) or (S.error and S.error_url) or S.url or ''
  local small = fonts.small
  local btn_x = px + pw - 42
  local text_x = px + 16
  local text_w = math.max(40, btn_x - text_x - 8)
  local shown = Text.short(small, url, text_w)
  if S.url_scroll and Text.width(small, url) > text_w then
    shown = Text.scrolled(small, url, text_w, S.url_scroll.offset)
  end
  g:text(text_x, py + math.floor((ph - (small.line_height or 20)) / 2) + 1, shown, opts_for(small))
  Icons.refresh(g, btn_x + 21, py + radius, loading)
  if loading then
    local track_x = px + 16
    local track_w = pw - 32
    local track_y = py + ph - 7
    g:line(track_x, track_y, track_x + track_w, track_y, { line_width = 1 })
    local fill_w = Loading.bar_width(track_w, S.load_progress)
    if fill_w > 0 then
      g:line(track_x, track_y, track_x + fill_w, track_y, { line_width = 3 })
    end
  end
  S.hits[#S.hits + 1] = {
    x = px,
    y = 6,
    w = pw - 42,
    h = h - 12,
    action = function()
      Browser.edit_url()
    end,
    long = function()
      Browser.start_url_scroll()
    end,
  }
  S.hits[#S.hits + 1] = {
    x = btn_x,
    y = py,
    w = 42,
    h = ph,
    action = function()
      if S.loading then
        Browser.stop()
      else
        Browser.reload()
      end
    end,
  }
  local mx = w - 46
  for i = -1, 1 do
    g:circle(w - 24, cy + i * 10, 2, { line_width = Widgets.CHEVRON })
  end
  S.hits[#S.hits + 1] = {
    x = mx,
    y = 6,
    w = 44,
    h = h - 12,
    action = function()
      Browser.toggle_menu()
    end,
  }
  g:line(0, h - 2, w, h - 2, { line_width = 1 })
  g:line(0, h - 1, w, h - 1, { line_width = 1 })
end

local function segment_widths(small, segments)
  local widths, total = {}, 0
  for i, segment in ipairs(segments) do
    local width = Text.width(small, segment.label) + 20
    widths[i] = width
    total = total + width
  end
  return widths, total
end

local function draw_menu(g, fonts)
  if not S.menu then
    return
  end
  S.hits[#S.hits + 1] = {
    x = 0,
    y = View.TOP,
    w = S.w,
    h = S.h - View.TOP,
    action = function()
      Browser.close_menu()
    end,
  }
  local items = {
    {
      icon = 'home',
      label = T('menu.home'),
      fn = function()
        Browser.home()
      end,
    },
    {
      icon = 'history',
      label = T('menu.history'),
      fn = function()
        Browser.open_history()
      end,
    },
    {
      icon = 'bookmarks',
      label = T('menu.bookmarks'),
      fn = function()
        Browser.open_bookmarks()
      end,
    },
    {
      icon = 'bookmark_add',
      label = T('menu.add_bookmark'),
      fn = function()
        Browser.add_bookmark()
      end,
    },
    {
      icon = 'reload',
      label = T('menu.reload'),
      fn = function()
        Browser.reload()
      end,
    },
    {
      icon = 'zoom',
      label = T('menu.zoom', { percent = tostring(Browser.current_zoom()) }),
      fn = function()
        Browser.cycle_zoom()
      end,
    },
    {
      icon = 'desktop',
      active = Browser.site_mode(),
      segments = {
        {
          value = 'mobile',
          label = T('menu.mobile'),
          fn = function()
            Browser.set_site_mode('mobile')
          end,
        },
        {
          value = 'desktop',
          label = T('menu.desktop'),
          fn = function()
            Browser.set_site_mode('desktop')
          end,
        },
        {
          value = 'text',
          label = T('menu.text_only'),
          fn = function()
            Browser.set_site_mode('text')
          end,
        },
      },
    },
    {
      icon = 'share',
      label = T('menu.share'),
      fn = function()
        Browser.open_share()
      end,
    },
    {
      icon = 'settings',
      label = S.settings_open and T('menu.close_settings') or T('home.settings'),
      fn = function()
        if S.settings_open then
          Browser.close_settings()
        else
          Browser.open_settings()
        end
      end,
    },
    {
      icon = 'js',
      active = Browser.js_mode(),
      segments = {
        {
          value = 'on',
          label = T('menu.js_on'),
          fn = function()
            Browser.set_js_mode('on')
          end,
        },
        {
          value = 'step',
          label = T('menu.js_step'),
          fn = function()
            Browser.set_js_mode('step')
          end,
        },
        {
          value = 'off',
          label = T('menu.js_off'),
          fn = function()
            Browser.set_js_mode('off')
          end,
        },
      },
    },
  }
  if S.doc and not S.loading and not S.settings_open and S.url and S.url ~= '' then
    table.insert(items, 6, {
      icon = 'save',
      label = T('menu.save_page'),
      fn = function()
        Browser.save_page()
      end,
    })
  end
  local small = fonts.small
  local row_h, max_w = 42, 208
  local icon_inset, right_pad = 42, 14
  for _, item in ipairs(items) do
    local width
    if item.segments then
      local _, total = segment_widths(small, item.segments)
      width = icon_inset + total + right_pad
    else
      width = Text.width(small, item.label) + icon_inset + right_pad
    end
    if width > max_w then
      max_w = width
    end
  end
  local pw = math.min(S.w - 2 * View.M, max_w)
  local px, py = S.rtl and View.M or (S.w - pw - View.M), View.TOP + 4
  local ph = #items * row_h + 8
  g:rect(px, py, pw, ph, { radius = 8, fill = true, color = 0 })
  g:rect(px, py, pw, ph, { radius = 8, line_width = Widgets.LINE })
  for i, item in ipairs(items) do
    local y = py + 4 + (i - 1) * row_h
    local icon = item.icon and type(S.icons) == 'table' and S.icons[item.icon] or nil
    if icon then
      local ix = S.rtl and (px + pw - 12 - Icons.SIZE) or (px + 12)
      Icons.draw(g, icon, ix, y + math.floor((row_h - Icons.SIZE) / 2))
    end
    if item.segments then
      local widths, total = segment_widths(small, item.segments)
      local area_x = S.rtl and (px + right_pad) or (px + icon_inset)
      local area_w = pw - icon_inset - right_pad
      local sx = area_x + math.max(0, math.floor((area_w - total) / 2))
      local seg_h = 30
      local sy = y + math.floor((row_h - seg_h) / 2)
      local seg_lh = small.line_height or 20
      g:rect(sx, sy, total, seg_h, { radius = 6, line_width = 1 })
      local cx = sx
      for j, segment in ipairs(item.segments) do
        local sw = widths[j]
        local active = segment.value == item.active
        if active then
          Widgets.shade(g, cx + 2, sy + 2, sw - 4, seg_h - 4, 20)
          g:rect(cx + 1, sy + 1, sw - 2, seg_h - 2, { radius = 5, line_width = 2 })
        elseif j > 1 then
          g:line(cx, sy + 4, cx, sy + seg_h - 4, { line_width = 1 })
        end
        local tw = Text.width(small, segment.label)
        local tx = cx + math.floor((sw - tw) / 2)
        local ty = sy + math.floor((seg_h - seg_lh) / 2) + 1
        if active then
          g:rect(tx - 3, ty - 2, tw + 6, seg_lh + 4, { radius = 3, fill = true, color = 0 })
        end
        g:text(tx, ty, segment.label, opts_for(small))
        S.hits[#S.hits + 1] = {
          x = cx,
          y = sy,
          w = sw,
          h = seg_h,
          action = segment.fn,
        }
        cx = cx + sw
      end
    else
      local label = Text.short(small, item.label, math.max(40, pw - icon_inset - right_pad))
      local tx = S.rtl and (px + pw - icon_inset - Text.width(small, label)) or (px + icon_inset)
      g:text(tx, y + 10, label, opts_for(small))
      S.hits[#S.hits + 1] = {
        x = px,
        y = y,
        w = pw,
        h = row_h,
        action = item.fn,
      }
    end
    if i < #items then
      g:line(px + 10, y + row_h, px + pw - 10, y + row_h, { line_width = 1 })
    end
  end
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

local function draw_rich(g, fonts, doc)
  local top, scroll, scroll_x = View.TOP, S.scroll or 0, S.scroll_x or 0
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

local function draw_content(g, fonts, doc)
  if doc.rich then
    return draw_rich(g, fonts, doc)
  end
  local top, scroll, scroll_x = View.TOP, S.scroll or 0, S.scroll_x or 0
  local content_h = S.content_h
  local bottom = top + content_h
  local page_fonts = S.page_fonts or fonts
  S.hits[#S.hits + 1] = page_scroll_region(doc, top, content_h)
  local function effective_bg(d)
    if not d then
      return nil
    end
    if S.dark then
      if d <= 12 then
        return nil
      end
      d = math.max(4, math.min(24, math.floor((100 - d) * 0.5)))
    elseif d > 82 then
      d = 82
    end
    if d < 10 then
      return nil
    end
    return d
  end
  local lines = doc.lines
  local bg_runs, bg_cur = {}, nil
  for i = 1, #lines do
    local l = lines[i]
    local d = l.bg
    if not bg_cur or bg_cur.density ~= d then
      if bg_cur then
        bg_cur.y1 = l.y
        bg_runs[#bg_runs + 1] = bg_cur
      end
      if d then
        bg_cur = { density = d, y0 = l.y }
      else
        bg_cur = nil
      end
    end
  end
  if bg_cur then
    local last = lines[#lines]
    bg_cur.y1 = math.max(bg_cur.y0, last.y + last.h, doc.height or 0)
    bg_runs[#bg_runs + 1] = bg_cur
  end
  for _, run in ipairs(bg_runs) do
    local d = effective_bg(run.density)
    if d then
      local y0 = math.max(top, top + run.y0 - scroll)
      local y1 = math.min(bottom, top + run.y1 - scroll)
      if y1 > y0 then
        if d >= 96 and not S.dark then
          g:rect(0, y0, S.w, y1 - y0, { fill = true, color = 15 })
        else
          g:pattern(0, y0, S.w, y1 - y0, { density = d })
        end
      end
    end
  end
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
    local lx = line.x - scroll_x
    local line_visible = lx < S.w and (line.w == nil or lx + line.w > 0)
    if sy >= top and sy + line.h <= bottom and line_visible then
      if line.kind == 'text' then
        if line.bg and effective_bg(line.bg) then
          local bh = math.max(12, (line.line_height or (line.h - 6)) + 4)
          g:rect(lx - 3, sy - 2, math.max(1, (line.w or 0) + 6), bh, {
            radius = 3,
            fill = true,
            color = 0,
          })
        end
        local font = pick_font(page_fonts, fonts, line.font)
        local runs = line.runs
        if runs and #runs > 0 then
          if #runs == 1 and (runs[1].dx or 0) == 0 and runs[1].text == line.text then
            g:text(lx, sy, line.text, opts_for(runs[1].font or font))
          else
            for _, run in ipairs(runs) do
              g:text(lx + (run.dx or 0), sy, run.text, opts_for(run.font or font))
            end
          end
        else
          g:text(lx, sy, line.text, opts_for(font))
        end
        if line.links then
          local uy = sy + math.max(12, (line.line_height or 24) - 4)
          for _, l in ipairs(line.links) do
            local link_x = l.x - scroll_x
            if l.underline ~= false then
              g:line(link_x, uy, link_x + math.max(2, l.w - 1), uy, { line_width = 1 })
            end
            local submit = l.submit
            S.hits[#S.hits + 1] = {
              x = math.floor(link_x),
              y = sy,
              w = math.max(8, math.ceil(l.w)),
              h = line.h,
              link = true,
              href = l.href,
              action = function()
                if submit then
                  Browser.submit_form({ form = submit.form, name = submit.name }, submit.value)
                else
                  Browser.follow(l.href, l.download)
                end
              end,
            }
          end
        end
      elseif line.kind == 'image' then
        local rec = line.rec
        local box = rec.box
        local by = top + box.y - scroll
        local box_x = box.x - scroll_x
        if rec.image and box then
          local iw, ih = rec.image.width, rec.image.height
          if iw > 0 and ih > 0 then
            local scale = math.min(box.w / iw, box.h / ih)
            local dw, dh = math.max(1, math.floor(iw * scale)), math.max(1, math.floor(ih * scale))
            local dx = box_x + math.floor((box.w - dw) / 2)
            local dy = by + math.floor((box.h - dh) / 2)
            g:image(rec.image, dx, dy, { w = dw, h = dh })
          end
        elseif box then
          local small = page_fonts.small or fonts.small
          local label = rec.alt ~= '' and rec.alt or T('view.image')
          if rec.failed then
            label = label .. ' ' .. T('view.image_unavailable')
          elseif rec.loading then
            label = label .. ' ' .. T('view.image_loading')
          end
          local art_h = box.h >= 90 and math.floor(box.h * 0.45) or 0
          if art_h > 0 then
            Placeholder.art(g, box_x, by, box.w, art_h, rec.alt ~= '' and rec.alt or rec.url)
            g:line(box_x, by + art_h, box_x + box.w, by + art_h, { line_width = 1 })
            g:rect(box_x, by, box.w, box.h, { radius = 4, line_width = 1 })
          else
            g:rect(box_x, by, box.w, box.h, { radius = 4, line_width = 1 })
          end
          local wrapped = Text.wrap(small, label, math.max(40, box.w - 20))
          local lh = small.line_height or 20
          local label_h = box.h - art_h
          local max_lines = math.max(1, math.floor((label_h - 8) / lh))
          local count = math.min(#wrapped, max_lines, 3)
          local start_y = by + art_h + math.floor((label_h - count * lh) / 2)
          for n = 1, count do
            local text = wrapped[n]
            local tw = Text.width(small, text)
            g:text(box_x + math.floor((box.w - tw) / 2), start_y + (n - 1) * lh, text, opts_for(small))
          end
        end
        if box and rec.href then
          S.hits[#S.hits + 1] = {
            x = box_x,
            y = by,
            w = box.w,
            h = box.h,
            link = true,
            href = rec.href,
            action = function()
              Browser.follow(rec.href, rec.download)
            end,
          }
        end
      elseif line.kind == 'field' then
        local field = line.field
        local box = field.box
        local by = top + box.y - scroll
        local box_x = box.x - scroll_x
        g:rect(box_x, by, box.w, box.h, { radius = 8, fill = true, color = 0 })
        g:rect(box_x, by, box.w, box.h, { radius = 8, line_width = Widgets.LINE })
        local small = page_fonts.small or fonts.small
        local shown = field.value
        if shown == nil or shown == '' then
          shown = field.label or T(field.label_key or 'form.search')
        end
        local label = Text.short(small, shown, box.w - 24)
        g:text(
          box_x + 12,
          by + math.floor((box.h - (small.line_height or 20)) / 2) + 1,
          label,
          opts_for(small)
        )
        S.hits[#S.hits + 1] = {
          x = box_x,
          y = by,
          w = box.w,
          h = box.h,
          action = function()
            Browser.edit_field(field)
          end,
        }
      elseif line.kind == 'button' then
        local rec = line.button or line.rec
        local box = rec and rec.box
        if box then
          local by = top + box.y - scroll
          local box_x = box.x - scroll_x
          g:rect(box_x, by, box.w, box.h, { radius = 8, fill = true, color = 0 })
          Widgets.shade(g, box_x, by, box.w, box.h, 6)
          g:rect(box_x, by, box.w, box.h, { radius = 8, line_width = Widgets.LINE })
          local small = page_fonts.small or fonts.small
          local label = Text.short(small, rec.label or '', box.w - 20)
          local tw = Text.width(small, label)
          local tx = box_x + math.max(8, math.floor((box.w - tw) / 2))
          local ty = by + math.floor((box.h - (small.line_height or 20)) / 2) + 1
          g:rect(tx - 3, ty - 2, tw + 6, (small.line_height or 20) + 4, {
            radius = 3,
            fill = true,
            color = 0,
          })
          g:text(tx, ty, label, opts_for(small))
          if (rec.submit and rec.submit.form) or rec.href then
            S.hits[#S.hits + 1] = {
              x = box_x,
              y = by,
              w = box.w,
              h = box.h,
              action = function()
                if rec.submit and rec.submit.form then
                  Browser.submit_form({ form = rec.submit.form, name = rec.submit.name }, rec.submit.value)
                elseif rec.href then
                  Browser.follow(rec.href, rec.download)
                end
              end,
            }
          end
        end
      elseif line.kind == 'placeholder' then
        local rec = line.rec
        local box = rec.box
        local box_x = box.x - scroll_x
        g:rect(box_x, sy, box.w, box.h, { radius = 6, fill = true, color = 0 })
        Widgets.shade(g, box_x, sy, box.w, box.h, 4)
        g:rect(box_x, sy, box.w, box.h, { radius = 6, line_width = Widgets.LINE })
        local small = page_fonts.small or fonts.small
        local text = rec.key and T(rec.key) or rec.text or T('placeholder.generic')
        if rec.source and rec.source ~= '' then
          text = text .. ': ' .. rec.source
        end
        local label = Text.short(small, text, box.w - 24)
        local tw = Text.width(small, label)
        local tx = box_x + math.floor((box.w - tw) / 2)
        local ty = sy + math.floor((box.h - (small.line_height or 20)) / 2) + 1
        g:rect(tx - 3, ty - 2, tw + 6, (small.line_height or 20) + 4, {
          radius = 3,
          fill = true,
          color = 0,
        })
        g:text(tx, ty, label, opts_for(small))
      elseif line.kind == 'rule' then
        g:line(lx, sy, lx + line.w, sy, { line_width = 1 })
      end
    end
  end
end

local function draw_center(g, fonts, title, subtitle, button_label, action)
  local large = fonts.large or fonts.medium
  local small = fonts.small
  local tw = S.w - 2 * View.M
  local y = View.TOP + 100
  local title_shown = Text.short(large, title, tw)
  local title_x = S.rtl and (S.w - View.M - Text.width(large, title_shown)) or View.M
  g:text(title_x, y, title_shown, opts_for(large))
  y = y + 48
  for line in tostring(subtitle or ''):gmatch('[^\n]+') do
    for _, wrapped in ipairs(Text.wrap(small, line, tw)) do
      local line_x = S.rtl and (S.w - View.M - Text.width(small, wrapped)) or View.M
      g:text(line_x, y, wrapped, opts_for(small))
      y = y + 24
    end
  end
  if button_label and action then
    local bw, bh = 160, 44
    local bx, by = math.floor((S.w - bw) / 2), math.min(y + 28, S.h - 80)
    g:rect(bx, by, bw, bh, { radius = 10, fill = true, color = 0 })
    g:rect(bx, by, bw, bh, { radius = 10, line_width = Widgets.LINE })
    local lw = Text.width(fonts.medium, button_label)
    g:text(bx + math.floor((bw - lw) / 2), by + 9, button_label, opts_for(fonts.medium))
    S.hits[#S.hits + 1] = { x = bx, y = by, w = bw, h = bh, action = action }
  end
end

local function draw_download(g, fonts, dl)
  if dl.state == 'saving' then
    draw_center(g, fonts, T('download.title_saving'), dl.name or '', nil, nil)
  elseif dl.state == 'done' then
    draw_center(
      g,
      fonts,
      T('download.title_done'),
      (dl.name or '') .. '\n' .. Name.size_text(dl.size),
      nil,
      nil
    )
  else
    draw_center(g, fonts, T('download.title_failed'), download_error(dl.err), nil, nil)
  end
end

local function draw_notice(g, fonts)
  local dl = S.download
  if not dl then
    return
  end
  local small = fonts.small
  local h = 40
  local y = S.h - h - 10 - ((S.js_gate and S.js_debug) and 36 or 0)
  g:rect(View.M, y, S.w - 2 * View.M, h, { radius = 10, fill = true, color = 0 })
  g:rect(View.M, y, S.w - 2 * View.M, h, { radius = 10, line_width = Widgets.LINE })
  local label = Text.short(small, download_message(dl), S.w - 2 * View.M - 24)
  local tx = S.rtl and (S.w - View.M - 12 - Text.width(small, label)) or (View.M + 12)
  g:text(tx, y + math.floor((h - (small.line_height or 20)) / 2) + 1, label, opts_for(small))
  S.hits[#S.hits + 1] = {
    x = View.M,
    y = y,
    w = S.w - 2 * View.M,
    h = h,
    action = function()
      if dl.state == 'saving' then
        Browser.cancel_download()
      else
        Browser.dismiss_download()
      end
    end,
  }
end

local function draw_step_overlay(g, fonts)
  if not (S.js_gate and S.js_debug) then
    return
  end
  local y = S.h - 36
  g:rect(0, y, S.w, 36, { fill = true, color = 0 })
  g:line(0, y, S.w, y, { line_width = 1 })
  local small = fonts.small
  local label = T('view.js_step', { steps = tostring(S.js_debug.steps or 0) })
  local tx = S.rtl and (S.w - View.M - Text.width(small, label)) or View.M
  g:text(tx, y + 8, label, opts_for(small))
end

function View.draw(g)
  local fonts = S.fonts
  S.hits = S.hits or {}
  S.content_h = math.max(60, S.h - View.TOP)
  if S.share then
    local share = ui_panel('share')
    if share then
      share.draw(g, fonts)
    end
    return
  end
  local panel = nil
  if S.settings_open then
    if S.diag_open then
      panel = ui_panel('diag')
    elseif S.engines_open then
      panel = ui_panel('engines')
    else
      panel = ui_panel('settings')
    end
  elseif S.history_open then
    panel = ui_panel('history')
  elseif S.bookmarks_open then
    panel = ui_panel('bookmarks')
  end
  if S.history_open or S.bookmarks_open then
    if panel then
      panel.draw(g, fonts, View.TOP, View.M)
    end
  elseif S.settings_open then
    if panel then
      if S.adblock_open then
        panel.draw_adblock(g, fonts, View.TOP, View.M)
      else
        panel.draw(g, fonts, View.TOP, View.M)
      end
    end
  elseif S.doc then
    draw_content(g, fonts, S.doc)
  elseif S.error then
    draw_center(g, fonts, T('view.could_not_open'), error_text(S.error), T('view.retry'), function()
      Browser.reload()
    end)
  elseif S.download then
    draw_download(g, fonts, S.download)
  else
    draw_center(
      g,
      fonts,
      Loading.label(T('nav.loading'), S.loading_frame),
      S.loading_url or S.url or '',
      nil,
      nil
    )
  end
  draw_top(g, fonts)
  draw_menu(g, fonts)
  if
    S.loading
    and S.doc
    and not S.settings_open
    and not S.history_open
    and not S.bookmarks_open
    and not S.menu
  then
    Loading.draw_pill(g, fonts, S.loading_frame)
  end
  if S.download and (S.doc or S.error) and not S.settings_open then
    draw_notice(g, fonts)
  end
  draw_step_overlay(g, fonts)
  if S.link_menu then
    local link_menu = ui_panel('link_menu')
    if link_menu then
      link_menu.draw(g, fonts)
    end
  end
end

return View
