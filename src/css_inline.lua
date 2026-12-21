local Text = dofile('src/ui/text.lua')
local Fonts = dofile('src/fonts.lua')
local Values = dofile('src/css_values.lua')
local Image = dofile('src/css_image.lua')

local Inline = {}

local MAX_LINES = 4096
local MAX_ITEMS = 8192
local MAX_FLOAT_STEPS = 128

local function font_name(style)
  local size = tonumber(style.font_size) or 16
  if size <= 14 then
    return 'small'
  elseif size >= 22 then
    return 'large'
  end
  return 'medium'
end

local function measure(fonts, name, s)
  local f = name
  if type(name) == 'string' then
    f = fonts[name] or fonts.medium or fonts.small
  end
  local ok, w = pcall(Text.width, f, s)
  return ok and tonumber(w) or (#s * 9)
end

local function style_line_height(style, fonts, scale, visible, font)
  local css = tonumber(style.line_height) or ((tonumber(style.font_size) or 16) * 1.2)
  if visible == false then
    return css
  end
  local f = font
  if type(f) ~= 'table' and type(f) ~= 'userdata' then
    f = fonts[font_name(style)] or fonts.medium or fonts.small
  end
  local host_lh = tonumber(f and f.line_height) or (tonumber(f and f.px) or css)
  local floor = host_lh / (scale or 1)
  if floor < css then
    return css
  end
  return floor
end

local function visible_text(text)
  if not text or text == '' then
    return false
  end
  text = text:gsub('\194\160', ' ')
  return text:match('%S') ~= nil
end

local function num(style, raw, base, allow_auto)
  if raw == nil then
    return nil
  end
  local v = Values.compute_length(raw, style.font_size, style.font_size, base, allow_auto)
  if v == 'auto' then
    return 'auto'
  end
  return v
end

local function border_width(style, side, base)
  local b = style.border[side]
  if not b or b.style == 'none' or b.style == 'hidden' then
    return 0
  end
  local w = tostring(b.width or '0'):lower():match('^%s*(.-)%s*$')
  if w == 'thin' then
    return 1
  elseif w == 'medium' then
    return 3
  elseif w == 'thick' then
    return 5
  end
  local v = num(style, w, base, false)
  return type(v) == 'number' and v or 0
end

local function inline_box_metrics(style, image)
  local pad, border = {}, {}
  for _, side in ipairs({ 'top', 'right', 'bottom', 'left' }) do
    pad[side] = num(style, style['padding_' .. side], 0, false) or 0
    border[side] = border_width(style, side, 0)
  end
  local cw = image.w
  local ch = image.h
  local sw = num(style, style.width, 0, true)
  local sh = num(style, style.height, 0, true)
  if type(sw) == 'number' then
    cw = sw
  end
  if type(sh) == 'number' then
    ch = sh
  end
  local width = border.left + pad.left + cw + pad.right + border.right
  local height = border.top + pad.top + ch + pad.bottom + border.bottom
  return {
    pad = pad,
    border = border,
    content_w = cw,
    content_h = ch,
    width = width,
    height = height,
  }
end

local function has_block_child(box)
  for _, c in ipairs(box.children or {}) do
    if c.kind == 'element' or c.kind == 'pseudo' then
      local cs = c.style
      if cs then
        if cs.position == 'absolute' or cs.position == 'fixed' or cs.float ~= 'none' then
          return true
        end
        local d = cs.display or 'inline'
        if d ~= 'inline' and d ~= 'none' then
          return true
        end
        if d == 'inline' and has_block_child(c) then
          return true
        end
      end
    end
  end
  return false
end

local function is_inline_box(child)
  if child.kind == 'text' then
    return true
  end
  if child.kind == 'pseudo' then
    local d = child.style and child.style.display or 'inline'
    return d == 'inline' and not has_block_child(child)
  end
  if child.kind == 'element' then
    local cs = child.style
    if not cs then
      return false
    end
    if cs.position == 'absolute' or cs.position == 'fixed' or cs.float ~= 'none' then
      return false
    end
    local d = cs.display or 'inline'
    if d == 'inline' then
      return not has_block_child(child)
    end
  end
  return false
end

local function collect_inline(box, inherited_link, items)
  if #items >= MAX_ITEMS then
    box.limited = true
    return
  end
  if box.kind == 'text' then
    items[#items + 1] = { kind = 'text', text = box.text or '', style = box.style, link = inherited_link }
  elseif box.kind == 'pseudo' then
    if box.style and box.style.display == 'inline' then
      items[#items + 1] = { kind = 'text', text = box.text or '', style = box.style, link = inherited_link }
    end
  elseif box.kind == 'element' then
    local node = box.node
    local tag = node and node.tag
    local link = box.link or inherited_link
    if tag == 'br' then
      items[#items + 1] = { kind = 'br', style = box.style }
    elseif tag == 'input' then
      local attrs = node.attrs or {}
      local typ = tostring(attrs.type or 'text'):lower()
      if typ ~= 'hidden' then
        local control = 'field'
        if typ == 'radio' then
          control = 'radio'
        elseif typ == 'checkbox' then
          control = 'checkbox'
        end
        items[#items + 1] = {
          kind = 'control',
          control = control,
          style = box.style,
          attrs = attrs,
          link = link,
        }
      end
    elseif tag == 'img' then
      local attrs = node.attrs or {}
      local image = attrs.src and Image.decode_data_uri(attrs.src) or nil
      if image then
        local metrics = inline_box_metrics(box.style, image)
        items[#items + 1] = {
          kind = 'replaced',
          style = box.style,
          link = link,
          attrs = attrs,
          image = image,
          metrics = metrics,
        }
      else
        local alt = tostring(attrs.alt or '')
        if alt ~= '' then
          items[#items + 1] = { kind = 'text', text = alt, style = box.style, link = link }
        end
      end
    elseif tag == 'object' then
      local attrs = node.attrs or {}
      local image = attrs.data and Image.decode_data_uri(attrs.data) or nil
      if image then
        local metrics = inline_box_metrics(box.style, image)
        items[#items + 1] = {
          kind = 'replaced',
          style = box.style,
          link = link,
          attrs = attrs,
          image = image,
          metrics = metrics,
        }
      else
        for _, c in ipairs(box.children or {}) do
          collect_inline(c, link, items)
        end
      end
    else
      for _, c in ipairs(box.children or {}) do
        collect_inline(c, link, items)
      end
    end
  end
end

local function make_space(style, link, fonts, scale)
  local fname = font_name(style)
  local font = Fonts.space_font(fonts, fname) or fonts[fname] or fonts.medium or fonts.small
  return {
    width = measure(fonts, font, ' ') / scale,
    style = style,
    font = font,
    lh = style_line_height(style, fonts, scale, false),
    href = link and link.href,
    download = link and link.download,
  }
end

local function make_runs(text, style, link, fonts, scale)
  local fname = font_name(style)
  local parts = Fonts.runs(fonts, fname, text)
  local runs = {}
  for _, part in ipairs(parts) do
    local font = part.font or fonts[fname] or fonts.medium or fonts.small
    runs[#runs + 1] = {
      text = part.text,
      style = style,
      font = font,
      width = measure(fonts, font, part.text) / scale,
      lh = style_line_height(style, fonts, scale, visible_text(part.text), font),
      href = link and link.href,
      download = link and link.download,
    }
  end
  return runs
end

local function build_tokens(items, fonts, scale)
  local tokens = {}
  local pending_space = nil
  local open_word = nil
  local function append_run(token, run)
    token.runs[#token.runs + 1] = run
    token.width = token.width + run.width
    if run.lh > token.lh then
      token.lh = run.lh
    end
  end
  for _, item in ipairs(items) do
    if item.kind == 'br' then
      tokens[#tokens + 1] = { kind = 'br', style = item.style }
      pending_space = nil
      open_word = nil
    elseif item.kind == 'control' then
      local style = item.style
      local cw = 12 / scale
      if item.control == 'field' then
        cw = 96 / scale
      end
      local ch = item.control == 'field' and 16 or 12
      local tok = {
        kind = 'control',
        control = item.control,
        style = style,
        link = item.link,
        width = cw,
        control_w = cw,
        control_h = ch,
        lh = math.max(style_line_height(style, fonts, scale, false), ch / scale),
        space = pending_space,
        runs = {},
        attrs = item.attrs,
      }
      pending_space = nil
      open_word = nil
      tokens[#tokens + 1] = tok
    elseif item.kind == 'replaced' then
      local style = item.style
      local m = item.metrics
      local scale_css = scale
      local w = m.width / scale_css
      local h = m.height / scale_css
      local tok = {
        kind = 'replaced',
        style = style,
        link = item.link,
        image = item.image,
        attrs = item.attrs,
        metrics = m,
        width = w,
        height = h,
        lh = math.max(style_line_height(style, fonts, scale, false), h),
        space = pending_space,
      }
      pending_space = nil
      open_word = nil
      tokens[#tokens + 1] = tok
    elseif item.kind == 'text' then
      local style = item.style
      local link = item.link
      local raw = tostring(item.text or ''):gsub('\r\n', '\n'):gsub('\r', '\n')
      if style.white_space == 'pre' or style.white_space == 'pre-wrap' then
        pending_space = nil
        open_word = nil
        local lines = {}
        for line in (raw .. '\n'):gmatch('(.-)\n') do
          lines[#lines + 1] = line
        end
        for idx, line in ipairs(lines) do
          if line ~= '' then
            local runs = make_runs(line, style, link, fonts, scale)
            local width, lh = 0, 0
            for _, run in ipairs(runs) do
              width = width + run.width
              if run.lh > lh then
                lh = run.lh
              end
            end
            tokens[#tokens + 1] = { kind = 'word', runs = runs, width = width, lh = lh, pre = true }
          end
          if idx < #lines then
            tokens[#tokens + 1] = { kind = 'br', style = style }
          end
        end
      else
        local i, n = 1, #raw
        while i <= n do
          local c = raw:sub(i, i)
          if c:match('%s') then
            if not pending_space then
              pending_space = make_space(style, link, fonts, scale)
            end
            open_word = nil
            i = i + 1
          else
            local j = i + 1
            while j <= n and not raw:sub(j, j):match('%s') do
              j = j + 1
            end
            local runs = make_runs(raw:sub(i, j - 1), style, link, fonts, scale)
            if open_word then
              for _, run in ipairs(runs) do
                append_run(open_word, run)
              end
            else
              local first = runs[1]
              local tok = {
                kind = 'word',
                runs = {},
                width = 0,
                lh = first and first.lh or style_line_height(style, fonts, scale, false),
                space = pending_space,
              }
              pending_space = nil
              for _, run in ipairs(runs) do
                append_run(tok, run)
              end
              tokens[#tokens + 1] = tok
              open_word = tok
            end
            i = j
          end
        end
      end
    end
  end
  return tokens
end

local function segment_at(fctx, y, h, left, right)
  local l, r = left, right
  for _, fl in ipairs(fctx.floats) do
    if fl.bottom > y + 0.01 and fl.top < y + h - 0.01 then
      if fl.side == 'left' then
        if fl.right > l then
          l = math.min(fl.right, right)
        end
      else
        if fl.left < r then
          r = math.max(fl.left, left)
        end
      end
    end
  end
  if l > r then
    return r, r
  end
  return l, r
end

local function next_float_bottom(fctx, y, h)
  local best
  for _, fl in ipairs(fctx.floats) do
    if fl.bottom > y + 0.01 and fl.top < y + h - 0.01 then
      if not best or fl.bottom < best then
        best = fl.bottom
      end
    end
  end
  return best
end

local function layout_inline(box, items, cx, box_w, fctx, fonts, ypos, scale)
  scale = scale or 1
  local tokens = build_tokens(items, fonts, scale)
  if #tokens == 0 then
    return ypos
  end
  local default_lh = style_line_height(box.style, fonts, scale, false)
  local i = 1
  local guard = 0
  while i <= #tokens and guard < MAX_LINES * 4 do
    guard = guard + 1
    local tok = tokens[i]
    if tok.kind == 'br' then
      local lh = style_line_height(tok.style or box.style, fonts, scale, false)
      ypos = ypos + lh
      i = i + 1
    else
      local lh = math.max(default_lh, tok.lh or default_lh)
      local left, right = segment_at(fctx, ypos, lh, cx, cx + box_w)
      local steps = 0
      while right - left < 1 and steps < MAX_FLOAT_STEPS do
        local nb = next_float_bottom(fctx, ypos, lh)
        if not nb or nb <= ypos then
          break
        end
        ypos = nb
        left, right = segment_at(fctx, ypos, lh, cx, cx + box_w)
        steps = steps + 1
      end
      local line_tokens = { tok }
      local line_w = tok.width
      i = i + 1
      while i <= #tokens and tokens[i].kind ~= 'br' do
        local nt = tokens[i]
        local sw = nt.space and nt.space.width or 0
        if line_w + sw + nt.width <= (right - left) + 0.05 then
          line_tokens[#line_tokens + 1] = nt
          line_w = line_w + sw + nt.width
          if nt.lh and nt.lh > lh then
            lh = nt.lh
          end
          i = i + 1
        else
          break
        end
      end
      left, right = segment_at(fctx, ypos, lh, cx, cx + box_w)
      local avail = right - left
      local start_x = left
      if avail > line_w then
        local align = box.style.text_align or 'left'
        if align == 'center' then
          start_x = left + (avail - line_w) / 2
        elseif align == 'right' then
          start_x = right - line_w
        end
      end
      local line = { x = start_x, y = ypos, w = line_w, h = lh, runs = {} }
      local cur = start_x
      for idx, t in ipairs(line_tokens) do
        local space_before = idx > 1 and t.space ~= nil
        if space_before then
          cur = cur + t.space.width
        end
        if t.kind == 'word' then
          local first_run = true
          for _, run in ipairs(t.runs) do
            local prev = line.runs[#line.runs]
            local sep = first_run and space_before or false
            first_run = false
            if
              prev
              and prev.kind == 'text'
              and prev.style == run.style
              and prev.font == run.font
              and prev.href == run.href
              and prev.download == run.download
            then
              prev.text = prev.text .. (sep and ' ' or '') .. run.text
              prev.w = measure(fonts, prev.font, prev.text) / scale
              cur = prev.x + prev.w
            else
              line.runs[#line.runs + 1] = {
                kind = 'text',
                text = run.text,
                style = run.style,
                font = run.font,
                x = cur,
                w = run.width,
                href = run.href,
                download = run.download,
              }
              cur = cur + run.width
            end
          end
        elseif t.kind == 'control' then
          line.runs[#line.runs + 1] = {
            kind = 'control',
            control = t.control,
            style = t.style,
            x = cur,
            w = t.control_w,
            h = t.control_h,
            href = t.link and t.link.href,
            download = t.link and t.link.download,
            attrs = t.attrs,
          }
          cur = cur + t.control_w
        elseif t.kind == 'replaced' then
          local va = t.style.vertical_align or 'baseline'
          local off
          if va == 'top' or va == 'text-top' then
            off = 0
          elseif va == 'middle' then
            off = (lh - t.height) / 2
          else
            off = lh - t.height
          end
          line.runs[#line.runs + 1] = {
            kind = 'replaced',
            style = t.style,
            image = t.image,
            metrics = t.metrics,
            x = cur,
            y_off = off,
            w = t.width,
            h = t.height,
            href = t.link and t.link.href,
            download = t.link and t.link.download,
            attrs = t.attrs,
          }
          cur = cur + t.width
        end
      end
      line.w = math.max(0, cur - start_x)
      if #box.lines < MAX_LINES then
        box.lines[#box.lines + 1] = line
      else
        box.limited = true
      end
      ypos = ypos + lh
    end
  end
  if i <= #tokens then
    box.limited = true
  end
  return ypos
end

local function preferred_width(box, fonts, scale)
  scale = scale or 1
  local items = {}
  for _, c in ipairs(box.children or {}) do
    if c.kind == 'text' then
      items[#items + 1] = { kind = 'text', text = c.text or '', style = c.style or box.style, link = nil }
    elseif c.kind == 'element' or c.kind == 'pseudo' then
      if is_inline_box(c) then
        collect_inline(c, nil, items)
      end
    end
  end
  if #items == 0 then
    return 0
  end
  local tokens = build_tokens(items, fonts, scale)
  local best, cur = 0, 0
  for _, tok in ipairs(tokens) do
    if tok.kind == 'br' then
      if cur > best then
        best = cur
      end
      cur = 0
    else
      if cur > 0 and tok.space then
        cur = cur + tok.space.width
      end
      cur = cur + tok.width
      if cur > best then
        best = cur
      end
    end
  end
  return best
end

Inline.is_inline = is_inline_box
Inline.preferred_width = preferred_width
Inline.collect = collect_inline
Inline.layout = layout_inline

return Inline
