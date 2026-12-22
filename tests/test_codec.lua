local Codec = dofile('src/image/codec.lua')
local JPEG = dofile('src/image/jpeg.lua')
local VP8 = dofile('src/image/vp8/decoder.lua')
local GIF = dofile('src/image/gif.lua')
local BMP = dofile('src/image/bmp.lua')
local Stream = dofile('src/stream.lua')

local function read(path)
  local f = assert(io.open(path, 'rb'))
  local data = f:read('a')
  f:close()
  return data
end

local function collect(job)
  local rows = {}
  local ok, err = job:run(function(row, y)
    rows[y + 1] = row
  end)
  return ok and table.concat(rows) or nil, err
end

local function le16(n)
  return string.char(n % 256, math.floor(n / 256) % 256)
end
local function le32(n)
  return string.char(
    n % 256,
    math.floor(n / 256) % 256,
    math.floor(n / 65536) % 256,
    math.floor(n / 16777216) % 256
  )
end

local jpg = read('fixtures/bench_cover.jpg')
local full = assert(JPEG.decode(jpg))
local job = assert(Codec.open(jpg))
eq(job.format, 'jpeg', 'jpeg format detected')
eq(job.width, full.width, 'jpeg width')
eq(job.height, full.height, 'jpeg height')
local streamed, jerr = collect(job)
eq(jerr, nil, 'jpeg rows run cleanly')
eq(streamed, full.pixels, 'jpeg row streaming matches full decode')

local webp = read('fixtures/vp8_64.webp')
local vfull = assert(VP8.decode(webp))
local vjob = assert(Codec.open(webp))
eq(vjob.format, 'webp', 'webp format detected')
eq(vjob.width, vfull.width, 'webp width')
eq(collect(vjob), vfull.pixels, 'webp row streaming matches full decode')
local WebP = dofile('src/image/webp.lua')
local vparsed = assert(WebP.parse(webp))
local vpayload = webp:sub(vparsed.start, vparsed.start + vparsed.size - 1)
local function riff_chunk(kind, body)
  return kind .. le32(#body) .. body .. ((#body % 2 == 1) and '\0' or '')
end
local vp8x_body = '\0\0\0\0' .. '\63\0\0' .. '\63\0\0'
local vp8x_wrapped = 'RIFF'
  .. le32(4 + #riff_chunk('VP8X', vp8x_body) + #riff_chunk('VP8 ', vpayload))
  .. 'WEBP'
  .. riff_chunk('VP8X', vp8x_body)
  .. riff_chunk('VP8 ', vpayload)
local wxjob = assert(Codec.open(vp8x_wrapped))
eq(wxjob.format, 'webp', 'vp8x container detected')
eq(collect(wxjob), vfull.pixels, 'vp8x wrapped vp8 decodes like plain webp')

local gif_bytes = 'GIF89a\1\0\1\0\128\0\0\0\0\0\255\255\255!\249\4\1\0\0\0\0,\0\0\0\0\1\0\1\0\0\2\2D\1\0;'
local gfull = assert(GIF.decode(gif_bytes))
local gjob = assert(Codec.open(gif_bytes))
eq(gjob.format, 'gif', 'gif format detected')
eq(collect(gjob), gfull.frames[1].pixels, 'gif row streaming matches first frame')

local row1 = '\0\0\255' .. '\0\255\0' .. '\0\0' -- BGR: red, green (bottom row)
local row2 = '\255\0\0' .. '\255\255\255' .. '\0\0' -- blue, white (top row)
local pixels = row1 .. row2
local bmp = 'BM'
  .. le32(54 + #pixels)
  .. le32(0)
  .. le32(54)
  .. le32(40)
  .. le32(2)
  .. le32(2)
  .. le16(1)
  .. le16(24)
  .. le32(0)
  .. le32(#pixels)
  .. le32(2835)
  .. le32(2835)
  .. le32(0)
  .. le32(0)
  .. pixels
local bfull = assert(BMP.decode(bmp))
eq(bfull.width, 2, 'bmp width')
eq(bfull.height, 2, 'bmp height')
local bidx = string.byte(bfull.pixels, 1, 4)
check(bidx == 29, 'bmp blue luma on top-left: got ' .. tostring(bidx))
eq(string.byte(bfull.pixels, 2), 255, 'bmp white luma on top-right')
eq(string.byte(bfull.pixels, 3), 76, 'bmp red luma on bottom-left')
eq(string.byte(bfull.pixels, 4), 150, 'bmp green luma on bottom-right')
local bjob = assert(Codec.open(bmp))
eq(bjob.format, 'bmp', 'bmp format detected')
eq(collect(bjob), bfull.pixels, 'bmp row streaming matches full decode')

local BMPWrite = dofile('src/image/bmp_write.lua')
local written = assert(BMP.decode(BMPWrite.gray(3, 2, { 'abc', 'def' })))
eq(written.width, 3, 'written bmp width')
eq(written.height, 2, 'written bmp height')
eq(written.pixels, 'abcdef', 'written bmp keeps row order and handles padding')

local png_sig = '\137PNG\r\n\26\n' .. string.rep('\0', 40)
local pjob, perr = Codec.open(png_sig)
eq(pjob, nil, 'png has no lua row decoder')
eq(perr, 'native', 'png says use the native decoder')
local ujob, uerr = Codec.open('hello world')
eq(ujob, nil, 'garbage is refused')
eq(uerr, 'unsupported', 'with unsupported')

local png, pw, ph = Codec.png_bytes(jpg, { max_pixels = 100000 })
assert(png, 'transcode returns png bytes')
eq(png:sub(1, 8), '\137PNG\r\n\26\n', 'png signature written')
check(pw > 0 and ph > 0, 'png dimensions reported')

local ctx = {
  files = {
    size = function(_, n)
      return #webp
    end,
    read = function(_, n, at, len)
      if len > 65536 then
        return nil
      end
      return webp:sub(at + 1, at + len)
    end,
  },
}
local src = Stream.bytes(ctx, 'vp8.webp')
local fjob = assert(Codec.open(src))
eq(fjob.format, 'webp', 'file source dispatch works')
eq(collect(fjob), vfull.pixels, 'file source rows match')

local function stops_mid_run(data, label)
  local token = Stream.token()
  local cjob = assert(Codec.open(data, { token = token }))
  local rows = 0
  local ok, err = cjob:run(function(row, y)
    rows = rows + 1
    if rows == 1 then
      Stream.cancel(token)
    end
    return true
  end)
  eq(ok, nil, label .. ' cancels mid run')
  eq(err, 'cancelled', label .. ' reports cancelled')
  eq(rows, 1, label .. ' stops at the next checkpoint')
end
stops_mid_run(jpg, 'jpeg')
stops_mid_run(webp, 'webp')
stops_mid_run(bmp, 'bmp')
local gif_token = Stream.token()
Stream.cancel(gif_token)
local gj, gerr = assert(Codec.open(gif_bytes, { token = gif_token })):run(function() end)
eq(gj, nil, 'gif cancellation before run')
eq(gerr, 'cancelled', 'gif reports cancelled')

local bad_off = bmp:sub(1, 10) .. le32(20) .. bmp:sub(15)
local bo_job, bo_err = BMP.open(bad_off)
eq(bo_job, nil, 'BMP offset inside the header is rejected')
eq(bo_err, 'bad_offset', 'bad_offset reported')
local bad_dib = bmp:sub(1, 14) .. le32(12) .. bmp:sub(19)
local bd_job, bd_err = BMP.open(bad_dib)
eq(bd_job, nil, 'BMP DIB header smaller than 40 bytes is rejected')
eq(bd_err, 'bad_header', 'bad_header reported')
