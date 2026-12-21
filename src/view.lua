-- Drawing the browser page, minimal top bar and hit regions.
local S = dofile('src/state.lua')
local Browser = dofile('src/browser.lua')
local Text = dofile('src/ui/text.lua')
local Icons = dofile('src/ui/icons.lua')
local Name = dofile('src/download_name.lua')
local Share = dofile('src/ui/share.lua')
local LinkMenu = dofile('src/ui/link_menu.lua')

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
  elseif err == 'stopped' then
    return 'Loading stopped.'
  end
  local code = tostring(err or ''):match('^http_(%d+)$')
  if code then
    return 'Server returned HTTP ' .. code .. '.'
  end
  return 'Could not open this page (' .. tostring(err) .. ').'
end

local function download_error(err)
  if err == 'too_large' then
    return 'The file is too large.'
  elseif err == 'network' then
    return 'Network error. Check the connection.'
  elseif err == 'auth' then
    return 'The server needs a sign-in.'
  elseif err == 'io_error' then
    return 'Could not save the file.'
  elseif err == 'too_many_redirects' then
    return 'Too many redirects.'
  elseif err == 'cancelled' or err == 'stopped' then
    return 'Download cancelled.'
  end
  local code = tostring(err or ''):match('^http_(%d+)$')
  if code then
    return 'Server returned HTTP ' .. code .. '.'
  end
  return 'Could not download this file (' .. tostring(err) .. ').'
end

local function download_message(dl)
  if dl.state == 'saving' then
    return 'Downloading ' .. tostring(dl.name or 'file') .. '…'
  elseif dl.state == 'done' then
    return 'Saved ' .. tostring(dl.name or 'file') .. ' (' .. Name.size_text(dl.size) .. ')'
  elseif dl.err == 'cancelled' then
    return 'Download cancelled.'
  end
  return 'Download failed: ' .. download_error(dl.err)
end

local function chevron(g, x, cy, dir, enabled)
  local w = enabled and 3 or 1
  local dx = dir == 'back' and 6 or -6
  g:line(x + dx, cy - 10, x - dx, cy, { line_width = w })
  g:line(x - dx, cy, x + dx, cy + 10, { line_width = w })
end

local function draw_top(g, fonts)
  local w, h = S.w, View.TOP
  g:rect(0, 0, w, h, { fill = true, color = 0 })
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
  g:rect(px, py, pw, ph, { radius = radius, line_width = 2 })
  local loading = S.loading == true
  local url = (loading and S.loading_url) or (S.error and S.error_url) or S.url or ''
  local small = fonts.small
  local btn_x = px + pw - 42
  local text_x = px + 16
  local text_w = math.max(40, btn_x - text_x - 8)
  g:text(
    text_x,
    py + math.floor((ph - (small.line_height or 20)) / 2) + 1,
    Text.short(small, url, text_w),
    opts_for(small)
  )
  Icons.refresh(g, btn_x + 21, py + radius, loading)
  S.hits[#S.hits + 1] = {
    x = px,
    y = 6,
    w = pw - 42,
    h = h - 12,
    action = function()
      Browser.edit_url()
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
    g:circle(w - 24, cy + i * 10, 2, { line_width = 3 })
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
  g:line(0, h - 1, w, h - 1, { line_width = 1 })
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
      label = 'Home',
      fn = function()
        Browser.home()
      end,
    },
    {
      label = 'Reload',
      fn = function()
        Browser.reload()
      end,
    },
    {
      label = 'Zoom: ' .. tostring(Browser.current_zoom()) .. '%',
      fn = function()
        Browser.cycle_zoom()
      end,
    },
    {
      label = Browser.desktop_enabled() and 'Desktop site: on' or 'Desktop site: off',
      fn = function()
        Browser.toggle_desktop()
      end,
    },
    {
      label = 'Share',
      fn = function()
        Browser.open_share()
      end,
    },
    {
      label = S.settings_open and 'Close settings' or 'Settings',
      fn = function()
        if S.settings_open then
          Browser.close_settings()
        else
          Browser.open_settings()
        end
      end,
    },
    {
      label = S.js_step and 'Step JS: on' or 'Step JS: off',
      fn = function()
        Browser.toggle_js_step()
      end,
    },
  }
  if S.doc and not S.loading and not S.settings_open and S.url and S.url ~= '' then
    table.insert(items, 3, {
      label = 'Save page',
      fn = function()
        Browser.save_page()
      end,
    })
  end
  local pw, row_h = 208, 42
  local px, py = S.w - pw - View.M, View.TOP + 4
  local ph = #items * row_h + 8
  g:rect(px, py, pw, ph, { radius = 8, fill = true, color = 0 })
  g:rect(px, py, pw, ph, { radius = 8, line_width = 2 })
  local small = fonts.small
  for i, item in ipairs(items) do
    local y = py + 4 + (i - 1) * row_h
    g:text(px + 16, y + 10, item.label, opts_for(small))
    if i < #items then
      g:line(px + 10, y + row_h, px + pw - 10, y + row_h, { line_width = 1 })
    end
    S.hits[#S.hits + 1] = {
      x = px,
      y = y,
      w = pw,
      h = row_h,
      action = item.fn,
    }
  end
end

local function draw_settings(g, fonts)
  local small = fonts.small
  local medium = fonts.medium
  local large = fonts.large or medium
  local left = View.M
  local tw = S.w - 2 * View.M
  local y = View.TOP + 20
  g:text(left, y, 'Settings', opts_for(large))
  y = y + 46
  g:text(left, y, 'Home page', opts_for(small))
  y = y + 26
  local home_h = 44
  g:rect(left, y, tw, home_h, { radius = 10, line_width = 2 })
  local home = (S.settings and S.settings.home) or 'https://m.wikipedia.com/'
  g:text(left + 14, y + 10, Text.short(small, home, tw - 28), opts_for(small))
  S.hits[#S.hits + 1] = {
    x = left,
    y = y,
    w = tw,
    h = home_h,
    action = function()
      Browser.edit_home()
    end,
  }
  y = y + home_h + 10
  g:text(left, y, 'Tap to change; leave blank to reset.', opts_for(small))
  y = y + 36
  local adblock_on = not (S.settings and S.settings.adblock == false)
  local toggle_h = 40
  g:rect(left, y, tw, toggle_h, { radius = 10, line_width = 2 })
  g:text(left + 14, y + 8, adblock_on and '• Adblock: on' or '  Adblock: off', opts_for(medium))
  S.hits[#S.hits + 1] = {
    x = left,
    y = y,
    w = tw,
    h = toggle_h,
    action = function()
      Browser.toggle_adblock()
    end,
  }
  y = y + toggle_h + 10
  g:text(left, y, 'Search engine', opts_for(small))
  y = y + 26
  local engines = S.settings_engines or {}
  local selected = (S.settings and S.settings.engine) or 'ddg'
  local row_h, gap = 40, 3
  for _, engine in ipairs(engines) do
    local active = engine.id == selected
    g:rect(left, y, tw, row_h, { radius = 10, line_width = active and 3 or 1 })
    local label = (active and '• ' or '  ') .. engine.label
    g:text(left + 14, y + 10, label, opts_for(medium))
    S.hits[#S.hits + 1] = {
      x = left,
      y = y,
      w = tw,
      h = row_h,
      action = function()
        Browser.set_engine(engine.id)
      end,
    }
    y = y + row_h + gap
  end
  local bw, bh = 160, 44
  local bx, by = math.floor((S.w - bw) / 2), math.min(y + 18, S.h - 76)
  g:rect(bx, by, bw, bh, { radius = 10, line_width = 2 })
  local lw = Text.width(medium, 'Done')
  g:text(bx + math.floor((bw - lw) / 2), by + 9, 'Done', opts_for(medium))
  S.hits[#S.hits + 1] = {
    x = bx,
    y = by,
    w = bw,
    h = bh,
    action = function()
      Browser.close_settings()
    end,
  }
end

local function draw_content(g, fonts, doc)
  local top, scroll = View.TOP, S.scroll or 0
  local content_h = S.content_h
  local bottom = top + content_h
  local page_fonts = S.page_fonts or fonts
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
        local font = page_fonts[line.font] or page_fonts.medium or fonts.medium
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
              link = true,
              href = l.href,
              action = function()
                Browser.follow(l.href, l.download)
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
          local small = page_fonts.small or fonts.small
          local label = rec.alt ~= '' and rec.alt or 'Image'
          if rec.failed then
            label = label .. ' (image unavailable)'
          elseif rec.loading then
            label = label .. ' (loading…)'
          end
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
        g:rect(box.x, by, box.w, box.h, { radius = 8, line_width = 2 })
        local small = page_fonts.small or fonts.small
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
      elseif line.kind == 'placeholder' then
        local rec = line.rec
        local box = rec.box
        g:rect(box.x, sy, box.w, box.h, { radius = 6, line_width = 1 })
        local small = page_fonts.small or fonts.small
        local label = Text.short(small, rec.text or 'Content not supported', box.w - 24)
        local tw = Text.width(small, label)
        g:text(
          box.x + math.floor((box.w - tw) / 2),
          sy + math.floor((box.h - (small.line_height or 20)) / 2) + 1,
          label,
          opts_for(small)
        )
      elseif line.kind == 'rule' then
        g:line(line.x, sy, line.x + line.w, sy, { line_width = 1 })
      end
    end
  end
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
    local bx, by = math.floor((S.w - bw) / 2), math.min(y + 28, S.h - 80)
    g:rect(bx, by, bw, bh, { radius = 10, line_width = 2 })
    local lw = Text.width(fonts.medium, button_label)
    g:text(bx + math.floor((bw - lw) / 2), by + 9, button_label, opts_for(fonts.medium))
    S.hits[#S.hits + 1] = { x = bx, y = by, w = bw, h = bh, action = action }
  end
end

local function draw_download(g, fonts, dl)
  if dl.state == 'saving' then
    draw_center(g, fonts, 'Downloading…', dl.name or '', nil, nil)
  elseif dl.state == 'done' then
    draw_center(g, fonts, 'Download saved', (dl.name or '') .. '\n' .. Name.size_text(dl.size), nil, nil)
  else
    draw_center(g, fonts, 'Download failed', download_error(dl.err), nil, nil)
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
  g:rect(View.M, y, S.w - 2 * View.M, h, { radius = 10, line_width = 2 })
  local label = Text.short(small, download_message(dl), S.w - 2 * View.M - 24)
  g:text(View.M + 12, y + math.floor((h - (small.line_height or 20)) / 2) + 1, label, opts_for(small))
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
  local label = 'JS step ' .. tostring(S.js_debug.steps or 0) .. ' — tap to step'
  g:text(View.M, y + 8, label, opts_for(small))
end

function View.draw(g)
  local fonts = S.fonts
  S.hits = S.hits or {}
  S.content_h = math.max(60, S.h - View.TOP)
  if S.share then
    Share.draw(g, fonts)
    return
  end
  if S.settings_open then
    draw_settings(g, fonts)
  elseif S.doc then
    draw_content(g, fonts, S.doc)
  elseif S.error then
    draw_center(g, fonts, 'Could not open page', error_text(S.error), 'Retry', function()
      Browser.reload()
    end)
  elseif S.download then
    draw_download(g, fonts, S.download)
  else
    draw_center(g, fonts, 'Loading…', S.loading_url or S.url or '', nil, nil)
  end
  draw_top(g, fonts)
  draw_menu(g, fonts)
  if S.download and (S.doc or S.error) then
    draw_notice(g, fonts)
  end
  draw_step_overlay(g, fonts)
  LinkMenu.draw(g, fonts)
end

return View
