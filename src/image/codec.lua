-- Format-sniffing dispatcher over the streaming decoders and the PNG encoder.
local Source = dofile('src/image/source.lua')
local Image = dofile('src/image.lua')
local JPEG = dofile('src/image/jpeg.lua')
local GIF = dofile('src/image/gif.lua')
local BMP = dofile('src/image/bmp.lua')
local VP8 = dofile('src/image/vp8/decoder.lua')
local PNG = dofile('src/image/png.lua')

local Codec = {}

Codec.open = function(value, opts)
  opts = opts or {}
  local src = Source.of(value)
  if not Source.is(src) then
    return nil, 'not_source'
  end
  local fmt = Image.format(src:sub(1, 512))
  if fmt == 'jpeg' then
    local job, err = JPEG.open(src, opts)
    if job then
      job.format = 'jpeg'
    end
    return job, err
  elseif fmt == 'gif' then
    return GIF.open(src, opts)
  elseif fmt == 'bmp' then
    return BMP.open(src, opts)
  elseif fmt == 'webp' then
    local job, err = VP8.open(src, opts)
    if job then
      job.format = 'webp'
    end
    return job, err
  elseif fmt == 'png' then
    return nil, 'native'
  end
  return nil, 'unsupported'
end

Codec.to_png = function(value, sink, opts)
  opts = opts or {}
  local job, err = Codec.open(value, opts)
  if not job then
    return nil, err
  end
  local enc = PNG.encoder(sink, job.width, job.height)
  local ok, run_err = job:run(function(row, y)
    local rok, e = enc:row(row)
    if not rok then
      return false, e
    end
    if opts.on_row then
      pcall(opts.on_row, row, y)
    end
    return true
  end)
  if not ok then
    return nil, run_err
  end
  ok, run_err = enc:finish()
  if not ok then
    return nil, run_err
  end
  return job.width, job.height
end

Codec.png_bytes = function(value, opts)
  local parts = {}
  local sink = {
    write = function(_, data)
      parts[#parts + 1] = data
      return true
    end,
  }
  local w, h, err = Codec.to_png(value, sink, opts)
  if not w then
    return nil, h
  end
  return table.concat(parts), w, h
end

return Codec
