local Source = dofile('src/image/source.lua')
local Async = dofile('src/async.lua')
local WebP = dofile('src/image/webp.lua')
local Bool = dofile('src/image/vp8/bool.lua')
local Header = dofile('src/image/vp8/header.lua')
local Modes = dofile('src/image/vp8/modes.lua')
local Tokens = dofile('src/image/vp8/tokens.lua')
local Recon = dofile('src/image/vp8/recon.lua')
local Plane = dofile('src/image/vp8/plane.lua')

local VP8 = {}

VP8.MAX_PIXELS = 262144

local get = Bool.get
local char, concat = string.char, table.concat
local unpack = rawget(table, 'unpack')

local segment_id = function(bool, tree)
  if get(bool, tree[1]) == 1 then
    return 2 + get(bool, tree[3])
  end
  return get(bool, tree[2])
end

VP8.open = function(value, opts)
  opts = opts or {}
  local src = Source.of(value)
  local webp, why = WebP.parse(src)
  if not webp then
    return nil, why
  end
  if webp.variant ~= 'vp8' then
    return nil, webp.variant
  end
  local view = Source.view(src, webp.start, webp.size)
  local h, err = Header.parse(view)
  if not h then
    return nil, err
  end
  local max_pixels = opts.max_pixels or VP8.MAX_PIXELS
  local padded = h.mb_cols * 16 * h.mb_rows * 16
  if h.width * h.height > max_pixels or padded > max_pixels then
    return nil, 'too_large'
  end
  local job = { width = h.width, height = h.height, format = 'webp' }
  job.run = function(self, emit)
    local pw = h.mb_cols * 16
    local R = Plane.stream(pw)
    local modes = Modes.new(h.mb_cols)
    local above = {}
    for c = 1, h.mb_cols do
      above[c] = { 0, 0, 0, 0, 0, 0, 0, 0, 0 }
    end
    local left = { 0, 0, 0, 0, 0, 0, 0, 0, 0 }
    local coeffs, tmp, out, y2, nz = {}, {}, {}, {}, {}
    local chars = {}
    local token = opts.token
    local hb = h.bool
    local tokens = h.tokens
    local ntokens = #tokens
    for row = 0, h.mb_rows - 1 do
      if token and token.cancelled then
        return nil, 'cancelled'
      end
      for i = 1, 9 do
        left[i] = 0
      end
      local token_bool = tokens[row % ntokens + 1]
      local top = row == 0
      for col = 0, h.mb_cols - 1 do
        if col % 4 == 0 then
          Async.checkpoint()
          if token and token.cancelled then
            return nil, 'cancelled'
          end
        end
        local seg = 0
        if h.segments.enabled and h.segments.update_map then
          seg = segment_id(hb, h.segments.tree)
        end
        local skip = h.skip.enabled and get(hb, h.skip.prob) or 0
        local ym, bm_tab, bm_off = Modes.decode(modes, hb, col + 1)
        local has = false
        if skip == 1 then
          Tokens.reset(left, above[col + 1], ym)
        else
          coeffs = Tokens.mb(token_bool, ym, h.coeff, left, above[col + 1], coeffs, nz)
          has = true
        end
        Recon.mb(
          R,
          col * 16,
          ym,
          bm_tab,
          bm_off,
          has and coeffs or nil,
          h.factors[seg + 1],
          top,
          nz,
          tmp,
          out,
          y2
        )
      end
      local row16 = R[16]
      local v = row16[pw + 1]
      row16[pw + 2], row16[pw + 3], row16[pw + 4], row16[pw + 5] = v, v, v, v
      local y0 = row * 16
      for r = 0, 15 do
        local y = y0 + r
        if y >= h.height then
          break
        end
        local rt = R[r + 1]
        local w = h.width
        local parts, np, x0 = chars, 0, 0
        while x0 < w do
          local x1 = x0 + 1024
          if x1 > w then
            x1 = w
          end
          np = np + 1
          parts[np] = char(unpack(rt, x0 + 2, x1 + 1))
          x0 = x1
        end
        local rowstr = np == 1 and parts[1] or concat(parts, '', 1, np)
        local ok, emit_err = emit(rowstr, y)
        if ok == false then
          return nil, emit_err
        end
        if token and token.cancelled then
          return nil, 'cancelled'
        end
      end
      Async.checkpoint()
      if opts.on_progress then
        pcall(opts.on_progress, (row + 1) / h.mb_rows)
      end
      if row < h.mb_rows - 1 then
        Plane.rotate(R)
        Modes.next_row(modes)
      end
    end
    return true
  end
  return job
end

VP8.decode = function(value, opts)
  opts = opts or {}
  local job, err = VP8.open(value, opts)
  if not job then
    return nil, err
  end
  local rows = {}
  local ok, run_err = job:run(function(row, y)
    rows[y + 1] = row
  end)
  if not ok then
    return nil, run_err
  end
  return { width = job.width, height = job.height, pixels = table.concat(rows) }
end

return VP8
