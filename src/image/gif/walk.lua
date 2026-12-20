-- GIF87a/89a block walker: composites frames into row strings, applies
-- disposal rules and optionally emits rows without concatenating frames.

local Source = dofile('src/image/source.lua')
local Async = dofile('src/async.lua')
local LZW = dofile('src/image/gif/lzw.lua')
local Blocks = dofile('src/image/gif/blocks.lua')
local Rows = dofile('src/image/gif/rows.lua')
local Chars = dofile('src/image/chars.lua')

local Walk = {}

Walk.MAX_PIXELS = 262144
Walk.MAX_FRAMES = 16
Walk.MAX_SIDE = 8192

local CHAR = Chars.byte
local u16, palette, sub_blocks = Blocks.u16, Blocks.palette, Blocks.sub_blocks
local sub, rep, concat = string.sub, string.rep, table.concat
local unpack = rawget(table, 'unpack')
local PASSES = { { 0, 8 }, { 4, 8 }, { 2, 4 }, { 1, 2 } }

Walk.walk = function(data, opts)
  if not Source.is(data) or data:sub(1, 3) ~= 'GIF' then
    return nil, 'not_gif'
  end
  local token = opts.token
  local total = data:size()
  local w, h = u16(data, 7), u16(data, 9)
  local max_pixels = opts.max_pixels or Walk.MAX_PIXELS
  if w < 1 or h < 1 then
    return nil, 'bad_size'
  end
  if w > Walk.MAX_SIDE or h > Walk.MAX_SIDE or w * h > max_pixels then
    return nil, 'too_large'
  end
  local packed = data:byte(11) or 0
  local at = 14
  local global
  if packed >= 128 then
    local n = 2 ^ (packed % 8 + 1)
    global = palette(data, at, n)
    at = at + 3 * n
  end
  local background = global and global[data:byte(12)] or 0
  local bgchar = CHAR[background]
  local blank = rep(bgchar, w)
  local rows = {}
  for y = 0, h - 1 do
    if y % 64 == 0 then
      Async.checkpoint()
      if token and token.cancelled then
        return nil, 'cancelled'
      end
    end
    rows[y + 1] = blank
  end
  local frames, frame_count = {}, 0
  local max_frames = opts.max_frames or Walk.MAX_FRAMES
  local delay, transparent, disposal = 0, nil, 0
  while at <= total and frame_count < max_frames do
    if token and token.cancelled then
      return nil, 'cancelled'
    end
    local block = data:byte(at)
    at = at + 1
    if block == 0x3B then
      break
    elseif block == 0x21 then
      local label = data:byte(at)
      at = at + 1
      if label == 0xF9 then
        local n = data:byte(at)
        if not n or at + n > total then
          break
        end
        local flags = data:byte(at + 1) or 0
        delay = u16(data, at + 2) * 10
        transparent = data:byte(at + 4)
        disposal = math.floor(flags / 4) % 8
        if flags % 2 == 0 then
          transparent = nil
        end
        at = at + n + 2
      else
        _, at = sub_blocks(data, at)
      end
    elseif block == 0x2C then
      local left, top = u16(data, at), u16(data, at + 2)
      local fw, fh = u16(data, at + 4), u16(data, at + 6)
      local fpacked = data:byte(at + 8) or 0
      at = at + 9
      local colors = global
      if fpacked >= 128 then
        local n = 2 ^ (fpacked % 8 + 1)
        colors = palette(data, at, n)
        at = at + 3 * n
      end
      if fw < 1 or fh < 1 then
        return nil, 'bad_frame'
      end
      if fw > Walk.MAX_SIDE or fh > Walk.MAX_SIDE or fw * fh > max_pixels then
        return nil, 'too_large'
      end
      if token and token.cancelled then
        return nil, 'cancelled'
      end
      local min_size = data:byte(at)
      local blob, next_at = sub_blocks(data, at + 1)
      at = next_at
      local indices, lerr = LZW.decode(blob, min_size, { max_out = fw * fh + 1024, token = token })
      if not indices then
        return nil, lerr or 'bad_lzw'
      end
      local saved
      if disposal == 3 then
        saved = { unpack(rows, 1, h) }
      end
      local map, bychar = Rows.palette_map(colors)
      local interlaced = math.floor(fpacked / 64) % 2 == 1
      local vis_w = math.max(0, math.min(fw, w - left))
      local vis_h = math.max(0, math.min(fh, h - top))
      local n, ck = 0, 16
      if not interlaced then
        for y = 0, fh - 1 do
          n = n + 1
          if n == ck then
            ck = ck + 16
            Async.checkpoint()
            if token and token.cancelled then
              return nil, 'cancelled'
            end
          end
          if y < vis_h and vis_w > 0 then
            local ty = top + y + 1
            rows[ty] = Rows.merge(indices, (n - 1) * fw, rows[ty], left, vis_w, map, bychar, transparent)
          end
        end
      else
        for pass = 1, 4 do
          local p = PASSES[pass]
          for y = p[1], fh - 1, p[2] do
            n = n + 1
            if n == ck then
              ck = ck + 16
              Async.checkpoint()
              if token and token.cancelled then
                return nil, 'cancelled'
              end
            end
            if y < vis_h and vis_w > 0 then
              local ty = top + y + 1
              rows[ty] = Rows.merge(indices, (n - 1) * fw, rows[ty], left, vis_w, map, bychar, transparent)
            end
          end
        end
      end
      frame_count = frame_count + 1
      if opts.emit_rows then
        local ok, err = opts.emit_rows(rows, frame_count, delay, w, h)
        if ok == false then
          return nil, err
        end
      end
      if not opts.emit_rows or opts.keep_frames then
        frames[#frames + 1] = { pixels = concat(rows), delay = delay }
      end
      if disposal == 2 then
        local clear_w = math.min(fw, w - left)
        if clear_w > 0 and top < h then
          local cy = math.min(top + fh - 1, h - 1)
          for y = top, cy do
            if y % 16 == 0 then
              Async.checkpoint()
              if token and token.cancelled then
                return nil, 'cancelled'
              end
            end
            local old = rows[y + 1]
            if left <= 0 and clear_w >= w then
              rows[y + 1] = blank
            else
              rows[y + 1] = sub(old, 1, left) .. rep(bgchar, clear_w) .. sub(old, left + clear_w + 1)
            end
          end
        end
      elseif disposal == 3 and saved then
        rows = saved
      end
      delay, transparent, disposal = 0, nil, 0
    else
      break
    end
  end
  return { width = w, height = h, frames = frames, count = frame_count }
end

return Walk
