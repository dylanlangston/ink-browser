-- GIF87a/89a decoder: frames are 8-bit grayscale. Streaming jobs emit each
-- row top-to-bottom as soon as the frame has been composited.

local Source = dofile('src/image/source.lua')
local Async = dofile('src/async.lua')
local Walk = dofile('src/image/gif/walk.lua')
local Blocks = dofile('src/image/gif/blocks.lua')

local GIF = {}

GIF.MAX_PIXELS = Walk.MAX_PIXELS
GIF.MAX_FRAMES = Walk.MAX_FRAMES

local u16 = Blocks.u16

GIF.decode = function(value, opts)
  opts = opts or {}
  local img, err = Walk.walk(Source.of(value), {
    max_pixels = opts.max_pixels,
    max_frames = opts.max_frames,
    token = opts.token,
  })
  if not img then
    return nil, err
  end
  return { width = img.width, height = img.height, frames = img.frames }
end

GIF.open = function(value, opts)
  opts = opts or {}
  local src = Source.of(value)
  if not Source.is(src) or src:sub(1, 3) ~= 'GIF' then
    return nil, 'not_gif'
  end
  local w, h = u16(src, 7), u16(src, 9)
  if w < 1 or h < 1 then
    return nil, 'bad_size'
  end
  if w * h > (opts.max_pixels or GIF.MAX_PIXELS) then
    return nil, 'too_large'
  end
  local job = { width = w, height = h, format = 'gif' }
  job.run = function(self, emit)
    local token = opts.token
    local img, err = Walk.walk(src, {
      max_pixels = opts.max_pixels,
      max_frames = opts.max_frames or 1,
      token = token,
      emit_rows = function(rows, f, delay, gw, gh)
        if opts.on_frame then
          opts.on_frame(f, delay)
        end
        for y = 0, gh - 1 do
          if token and token.cancelled then
            return false, 'cancelled'
          end
          local ok, e = emit(rows[y + 1], y, f)
          if ok == false then
            return false, e
          end
          if y % 16 == 0 then
            Async.checkpoint()
          end
        end
        Async.checkpoint()
        return true
      end,
    })
    if not img then
      return nil, err or 'bad_gif'
    end
    if opts.on_progress then
      pcall(opts.on_progress, 1)
    end
    return true
  end
  return job
end

return GIF
