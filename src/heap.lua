local Heap = {}

Heap.MAX_BYTES = 960 * 1024

function Heap.count(ctx)
  local ok, n = pcall(function()
    ctx.gc:collect()
    return tonumber(ctx.gc:count())
  end)
  if ok and n then
    return n
  end
  return nil
end

function Heap.allows(ctx, reserve)
  local n = Heap.count(ctx)
  if not n then
    return true
  end
  return n + (tonumber(reserve) or 0) <= Heap.MAX_BYTES
end

function Heap.headroom(ctx)
  local n = Heap.count(ctx)
  if not n then
    return nil
  end
  return math.max(0, Heap.MAX_BYTES - n)
end

return Heap
