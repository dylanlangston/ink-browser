local Data = dofile('src/data.lua')

local Icons = {}

Icons.FILE = 'icons.tsv'
Icons.SIZE = 20
Icons.MAX_BYTES = 32768
Icons.MAX_ICONS = 32
Icons.MAX_GRID = 32
Icons.MAX_GLYPH = 2048
Icons.MAX_RUNS = 512

local REFRESH_RUNS = {
  { 5, 0, 6 },
  { 3, 1, 4 },
  { 9, 1, 4 },
  { 16, 1, 2 },
  { 2, 2, 3 },
  { 11, 2, 3 },
  { 16, 2, 2 },
  { 1, 3, 3 },
  { 12, 3, 6 },
  { 1, 4, 2 },
  { 14, 4, 4 },
  { 0, 5, 2 },
  { 15, 5, 3 },
  { 0, 6, 2 },
  { 12, 6, 6 },
  { 0, 7, 2 },
  { 12, 7, 5 },
  { 0, 8, 1 },
  { 0, 9, 2 },
  { 0, 10, 2 },
  { 14, 10, 2 },
  { 0, 11, 2 },
  { 14, 11, 2 },
  { 1, 12, 2 },
  { 13, 12, 3 },
  { 1, 13, 3 },
  { 12, 13, 3 },
  { 2, 14, 3 },
  { 11, 14, 3 },
  { 3, 15, 4 },
  { 9, 15, 4 },
  { 5, 16, 6 },
}

function Icons.refresh(g, cx, cy, loading)
  if loading then
    g:line(cx - 7, cy - 7, cx + 7, cy + 7, { line_width = 3 })
    g:line(cx + 7, cy - 7, cx - 7, cy + 7, { line_width = 3 })
    return
  end
  local x0, y0 = cx - 9, cy - 8
  for _, run in ipairs(REFRESH_RUNS) do
    local x, y = x0 + run[1], y0 + run[2]
    g:line(x, y, x + run[3] - 1, y, { line_width = 1 })
  end
end

local function parse_glyph(value)
  if type(value) ~= 'string' or value == '' or #value > Icons.MAX_GLYPH then
    return nil
  end
  local runs, width, height = {}, nil, 0
  local pos = 1
  while true do
    local slash = value:find('/', pos, true)
    local row = slash and value:sub(pos, slash - 1) or value:sub(pos)
    if #row < 1 or #row > Icons.MAX_GRID then
      return nil
    end
    width = width or #row
    if #row ~= width then
      return nil
    end
    height = height + 1
    if height > Icons.MAX_GRID then
      return nil
    end
    local x = 0
    while x < #row do
      local c = row:sub(x + 1, x + 1)
      if c == '#' then
        local start = x
        repeat
          x = x + 1
        until x >= #row or row:sub(x + 1, x + 1) ~= '#'
        runs[#runs + 1] = { x = start, y = height - 1, w = x - start }
        if #runs > Icons.MAX_RUNS then
          return nil
        end
      elseif c == '.' then
        x = x + 1
      else
        return nil
      end
    end
    if not slash then
      break
    end
    pos = slash + 1
  end
  return { w = width, h = height, runs = runs }
end

function Icons.parse(text)
  local out = {}
  if type(text) ~= 'string' or text == '' or #text > Icons.MAX_BYTES then
    return out
  end
  local catalog = Data.parse_catalog(text)
  local count = 0
  for name, value in pairs(catalog) do
    if count >= Icons.MAX_ICONS then
      break
    end
    if type(name) == 'string' and #name <= 32 and name:match('^[a-z][a-z0-9_]*$') then
      local icon = parse_glyph(value)
      if icon then
        out[name] = icon
        count = count + 1
      end
    end
  end
  return out
end

function Icons.load(ctx)
  local ok, text = pcall(Data.read, ctx, Icons.FILE, Icons.MAX_BYTES)
  if not ok or type(text) ~= 'string' then
    return {}
  end
  return Icons.parse(text)
end

function Icons.draw(g, icon, x, y)
  if not g or type(g.line) ~= 'function' or type(icon) ~= 'table' or type(icon.runs) ~= 'table' then
    return false
  end
  for _, run in ipairs(icon.runs) do
    g:line(x + run.x, y + run.y, x + run.x + run.w - 1, y + run.y, { line_width = 1 })
  end
  return true
end

return Icons
