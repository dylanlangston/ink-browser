-- Baseline JPEG entropy scan: 1/8-scale DC pixels, AC tokens dropped.
-- Reads raw chunks, unstuffs 0xFF00, keeps a <=27-bit local reservoir and
-- decodes Huffman symbols directly from 8-bit lookup tables. Hot state stays
-- in locals; only rare long codes and chunk boundaries touch helper functions.

local Bits = dofile('src/image/jpeg/bits.lua')
local Async = dofile('src/async.lua')
local POW = Bits.POW
local load_chunk, refill_slow, slow_symbol = Bits.load_chunk, Bits.refill_slow, Bits.slow_symbol
local byte, floor = string.byte, math.floor
local char, concat = string.char, table.concat
local unpack = rawget(table, 'unpack')

local R16, S16 = {}, {}
for i = 0, 255 do
  R16[i], S16[i] = floor(i / 16), i % 16
end

local Scan = {}

Scan.run = function(src, start, plan, emit)
  local out_w, out_h = plan.out_w, plan.out_h
  local single, mcu_w, mcu_h, rows_per_mcu = plan.single, plan.mcu_w, plan.mcu_h, plan.rows_per_mcu
  local tbls, nt = plan.tables, #plan.tables
  local restart, max_blocks = plan.restart, plan.max_blocks
  local token, on_progress = plan.token, plan.on_progress
  local pow = POW
  local size = src:size()

  local chunk, cpos, clen = '', 1, 0
  local load_pos, marker_at, eof = start, nil, false
  local buf, count = 0, 0
  local S = { src = src, eof = false }

  local preds = {}
  for i = 1, nt do
    preds[i] = 0
  end
  local rowbuf = {}
  for r = 0, rows_per_mcu - 1 do
    local row = {}
    for x = 1, out_w do
      row[x] = 128
    end
    rowbuf[r + 1] = row
  end

  local blocks, ck, mcus = 0, 32, 0
  for my = 0, mcu_h - 1 do
    if token and token.cancelled then
      return nil, 'cancelled'
    end
    for r = 0, rows_per_mcu - 1 do
      local row = rowbuf[r + 1]
      for x = 1, out_w do
        row[x] = 128
      end
    end
    for mx = 0, mcu_w - 1 do
      if restart > 0 and mcus > 0 and mcus >= restart then
        mcus = 0
        buf, count = 0, 0
        chunk, cpos, clen = '', 1, 0
        local p = marker_at or load_pos
        local np
        while p <= size do
          if src:byte(p) == 0xFF then
            local n = src:byte(p + 1)
            if n and n >= 0xD0 and n <= 0xD7 then
              np = p + 2
              break
            end
          end
          p = p + 1
        end
        marker_at, eof = nil, false
        if np then
          load_pos = np
        else
          load_pos, eof = size + 1, true
        end
        for i = 1, nt do
          preds[i] = 0
        end
      end
      mcus = mcus + 1
      for ti = 1, nt do
        local t = tbls[ti]
        local comp = t.comp
        local bh = single and 1 or comp.h
        local bv = single and 1 or comp.v
        local dc_sym, dc_len, dc_t = t.dc_sym, t.dc_len, t.dc_t
        local ac_sym, ac_len, ac_t = t.ac_sym, t.ac_len, t.ac_t
        local q0 = t.q0
        for by = 0, bv - 1 do
          for bx = 0, bh - 1 do
            blocks = blocks + 1
            if blocks > max_blocks then
              return nil, 'too_large'
            end
            ck = ck - 1
            if ck == 0 then
              ck = 32
              Async.checkpoint()
              if token and token.cancelled then
                return nil, 'cancelled'
              end
            end
            if count < 20 then
              local need = 20 - count
              if need <= 8 and cpos <= clen then
                buf = buf * 256 + byte(chunk, cpos)
                cpos, count = cpos + 1, count + 8
              elseif need <= 16 and need > 8 and cpos + 1 <= clen then
                local b1, b2 = byte(chunk, cpos, cpos + 1)
                buf = (buf * 256 + b1) * 256 + b2
                cpos, count = cpos + 2, count + 16
              elseif need > 16 and cpos + 2 <= clen then
                local b1, b2, b3 = byte(chunk, cpos, cpos + 2)
                buf = ((buf * 256 + b1) * 256 + b2) * 256 + b3
                cpos, count = cpos + 3, count + 24
              else
                S.buf, S.count, S.chunk, S.cpos, S.clen = buf, count, chunk, cpos, clen
                S.load_pos, S.marker_at, S.eof = load_pos, marker_at, eof
                refill_slow(S)
                buf, count, chunk, cpos, clen = S.buf, S.count, S.chunk, S.cpos, S.clen
                load_pos, marker_at, eof = S.load_pos, S.marker_at, S.eof
              end
            end
            local s
            if count >= 8 then
              local at = floor(buf / pow[count - 8])
              local l = dc_len[at]
              if l then
                s = dc_sym[at]
                count = count - l
                buf = buf % pow[count]
              else
                S.buf, S.count, S.chunk, S.cpos, S.clen = buf, count, chunk, cpos, clen
                S.load_pos, S.marker_at, S.eof = load_pos, marker_at, eof
                s = slow_symbol(S, dc_t)
                buf, count, chunk, cpos, clen = S.buf, S.count, S.chunk, S.cpos, S.clen
                load_pos, marker_at, eof = S.load_pos, S.marker_at, S.eof
              end
            else
              local at = buf * pow[8 - count]
              local l = dc_len[at]
              if l then
                s = dc_sym[at]
                if count >= l then
                  count = count - l
                  buf = buf % pow[count]
                else
                  count, buf = 0, 0
                end
              else
                S.buf, S.count, S.chunk, S.cpos, S.clen = buf, count, chunk, cpos, clen
                S.load_pos, S.marker_at, S.eof = load_pos, marker_at, eof
                s = slow_symbol(S, dc_t)
                buf, count, chunk, cpos, clen = S.buf, S.count, S.chunk, S.cpos, S.clen
                load_pos, marker_at, eof = S.load_pos, S.marker_at, S.eof
              end
            end
            if s > 11 then
              return nil, 'bad_huffman'
            end
            local diff = 0
            if s > 0 then
              local v
              if count >= s then
                count = count - s
                v = floor(buf / pow[count])
                buf = buf % pow[count]
              else
                v = buf * pow[s - count]
                count, buf = 0, 0
              end
              local half = pow[s - 1]
              diff = v < half and v - 2 * half + 1 or v
            end
            local pv = (preds[ti] or 0) + diff
            preds[ti] = pv
            if t.is_y then
              local px = single and mx or mx * comp.h + bx
              local py = single and my or my * comp.v + by
              local rel = py - my * rows_per_mcu
              local row = rowbuf[rel + 1]
              if px < out_w and py < out_h and row then
                local v = floor(pv * q0 / 8 + 128.5)
                if v < 0 then
                  v = 0
                elseif v > 255 then
                  v = 255
                end
                row[px + 1] = v
              end
            end
            local k = 1
            while k < 64 do
              if count < 20 then
                local need = 20 - count
                if need <= 8 and cpos <= clen then
                  buf = buf * 256 + byte(chunk, cpos)
                  cpos, count = cpos + 1, count + 8
                elseif need <= 16 and need > 8 and cpos + 1 <= clen then
                  local b1, b2 = byte(chunk, cpos, cpos + 1)
                  buf = (buf * 256 + b1) * 256 + b2
                  cpos, count = cpos + 2, count + 16
                elseif need > 16 and cpos + 2 <= clen then
                  local b1, b2, b3 = byte(chunk, cpos, cpos + 2)
                  buf = ((buf * 256 + b1) * 256 + b2) * 256 + b3
                  cpos, count = cpos + 3, count + 24
                else
                  S.buf, S.count, S.chunk, S.cpos, S.clen = buf, count, chunk, cpos, clen
                  S.load_pos, S.marker_at, S.eof = load_pos, marker_at, eof
                  refill_slow(S)
                  buf, count, chunk, cpos, clen = S.buf, S.count, S.chunk, S.cpos, S.clen
                  load_pos, marker_at, eof = S.load_pos, S.marker_at, S.eof
                end
              end
              local rs
              if count >= 8 then
                local at = floor(buf / pow[count - 8])
                local l = ac_len[at]
                if l then
                  rs = ac_sym[at]
                  count = count - l
                  buf = buf % pow[count]
                else
                  S.buf, S.count, S.chunk, S.cpos, S.clen = buf, count, chunk, cpos, clen
                  S.load_pos, S.marker_at, S.eof = load_pos, marker_at, eof
                  rs = slow_symbol(S, ac_t)
                  buf, count, chunk, cpos, clen = S.buf, S.count, S.chunk, S.cpos, S.clen
                  load_pos, marker_at, eof = S.load_pos, S.marker_at, S.eof
                end
              else
                local at = buf * pow[8 - count]
                local l = ac_len[at]
                if l then
                  rs = ac_sym[at]
                  if count >= l then
                    count = count - l
                    buf = buf % pow[count]
                  else
                    count, buf = 0, 0
                  end
                else
                  S.buf, S.count, S.chunk, S.cpos, S.clen = buf, count, chunk, cpos, clen
                  S.load_pos, S.marker_at, S.eof = load_pos, marker_at, eof
                  rs = slow_symbol(S, ac_t)
                  buf, count, chunk, cpos, clen = S.buf, S.count, S.chunk, S.cpos, S.clen
                  load_pos, marker_at, eof = S.load_pos, S.marker_at, S.eof
                end
              end
              local r = R16[rs]
              local sz = S16[rs]
              if sz == 0 then
                if r == 15 then
                  k = k + 16
                else
                  break
                end
              else
                if count >= sz then
                  count = count - sz
                  buf = buf % pow[count]
                else
                  count, buf = 0, 0
                end
                k = k + r + 1
              end
            end
          end
        end
      end
    end
    for r = 0, rows_per_mcu - 1 do
      local py = my * rows_per_mcu + r
      if py < out_h then
        local row = rowbuf[r + 1]
        local parts, np, x0 = {}, 0, 0
        while x0 < out_w do
          local x1 = x0 + 1024
          if x1 > out_w then
            x1 = out_w
          end
          np = np + 1
          parts[np] = char(unpack(row, x0 + 1, x1))
          x0 = x1
        end
        local rowstr = np == 1 and parts[1] or concat(parts, '', 1, np)
        local ok, emit_err = emit(rowstr, py)
        if ok == false then
          return nil, emit_err
        end
        if token and token.cancelled then
          return nil, 'cancelled'
        end
      end
    end
    Async.checkpoint()
    if on_progress then
      pcall(on_progress, (my + 1) / mcu_h)
    end
  end
  return true
end

return Scan
