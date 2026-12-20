-- Byte sources for streaming decoders: anything with byte(pos), sub(a, b) and
-- size() works. Strings are wrapped lazily so existing callers stay valid.
local Source = {}

local StringSource = {}
StringSource.__index = StringSource

function StringSource:byte(pos)
  return self.data:byte(pos)
end

function StringSource:sub(a, b)
  return self.data:sub(a, b)
end

function StringSource:size()
  return #self.data
end

Source.string = function(data)
  return setmetatable({ data = data }, StringSource)
end

Source.of = function(input)
  if type(input) == 'string' then
    return Source.string(input)
  end
  return input
end

Source.is = function(input)
  return type(input) == 'table' and type(input.byte) == 'function' and type(input.size) == 'function'
end

local View = {}
View.__index = View

function View:byte(pos)
  return self.src:byte(self.start + pos - 1)
end

function View:sub(a, b)
  return self.src:sub(self.start + a - 1, self.start + b - 1)
end

function View:size()
  return self.len
end

Source.view = function(input, start, len)
  local src = Source.of(input)
  local size = src:size()
  start = math.max(1, tonumber(start) or 1)
  len = math.min(tonumber(len) or (size - start + 1), size - start + 1)
  return setmetatable({ src = src, start = start, len = len }, View)
end

return Source
