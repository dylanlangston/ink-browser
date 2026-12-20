-- Baseline JPEG to 1/8-scale grayscale.
-- Only DC coefficients become pixels: one per 8x8 block. AC and chroma tokens
-- are still parsed, but only to keep the entropy stream in sync. No IDCT.
-- Rows stream out of JPEG.open(...):run(emit) with checkpoints for async tasks.

local Source = dofile('src/image/source.lua')
local Meta = dofile('src/image/jpeg/meta.lua')
local Bits = dofile('src/image/jpeg/bits.lua')
local Scan = dofile('src/image/jpeg/scan.lua')

local JPEG = {}

JPEG.MAX_PIXELS = 1048576
JPEG.MAX_BLOCKS = 4 * JPEG.MAX_PIXELS

JPEG.open = function(value, opts)
  opts = opts or {}
  local src = Source.of(value)
  local meta, err = Meta.parse(src)
  if not meta then
    return nil, err or 'bad_jpeg'
  end
  local frame, scan = meta.frame, meta.scan
  local y_id, max_h, max_v, y_v = frame.comps[1].id, 1, 1, 1
  local best = 0
  for _, c in ipairs(frame.comps) do
    max_h, max_v = math.max(max_h, c.h), math.max(max_v, c.v)
    if c.h * c.v > best then
      best, y_id, y_v = c.h * c.v, c.id, c.v
    end
  end
  local cache = {}
  local fast = function(t)
    local f = cache[t]
    if not f then
      local sym, len = Bits.fast_table(t)
      f = { sym, len }
      cache[t] = f
    end
    return f[1], f[2]
  end
  local tables = {}
  for i, sc in ipairs(scan.comps) do
    for _, c in ipairs(frame.comps) do
      if c.id == sc.id then
        tables[i] = { comp = c, dc_t = meta.dc[sc.td], ac_t = meta.ac[sc.ta] }
      end
    end
  end
  for _, t in ipairs(tables) do
    if not t.dc_t or not t.ac_t or not meta.qt[t.comp.tq] then
      return nil, 'bad_tables'
    end
    t.dc_sym, t.dc_len = fast(t.dc_t)
    t.ac_sym, t.ac_len = fast(t.ac_t)
    t.is_y = t.comp.id == y_id
    t.q0 = meta.qt[t.comp.tq][1]
  end
  local out_w, out_h = math.ceil(frame.w / 8), math.ceil(frame.h / 8)
  if out_w * out_h > (opts.max_pixels or JPEG.MAX_PIXELS) then
    return nil, 'too_large'
  end
  local single = #tables == 1
  local mcu_w = single and math.ceil(frame.w * tables[1].comp.h / (8 * max_h))
    or math.ceil(frame.w / (8 * max_h))
  local mcu_h = single and math.ceil(frame.h * tables[1].comp.v / (8 * max_v))
    or math.ceil(frame.h / (8 * max_v))
  local plan = {
    out_w = out_w,
    out_h = out_h,
    single = single,
    mcu_w = mcu_w,
    mcu_h = mcu_h,
    rows_per_mcu = single and 1 or y_v,
    tables = tables,
    restart = meta.restart,
    max_blocks = opts.max_blocks or JPEG.MAX_BLOCKS,
    token = opts.token,
    on_progress = opts.on_progress,
  }
  local job = { width = out_w, height = out_h, format = 'jpeg' }
  job.run = function(self, emit)
    return Scan.run(src, scan.start, plan, emit)
  end
  return job
end

JPEG.decode = function(value, opts)
  opts = opts or {}
  local job, err = JPEG.open(value, opts)
  if not job then
    return nil, err
  end
  local rows = {}
  local ok, run_err = job:run(function(row, y)
    rows[y] = row
  end)
  if not ok then
    return nil, run_err
  end
  local pixels = {}
  for y = 0, job.height - 1 do
    pixels[#pixels + 1] = rows[y] or string.rep('\128', job.width)
  end
  return { width = job.width, height = job.height, pixels = table.concat(pixels) }
end

return JPEG
