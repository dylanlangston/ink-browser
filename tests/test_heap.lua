local Heap = dofile('src/heap.lua')

check(not Heap.count({}), 'heap count needs ctx.gc')
check(Heap.allows({}, 9999999), 'no heap counter allows work')
eq(Heap.headroom({}), nil, 'no heap counter has no headroom')

local collected = 0
local ctx = {
  gc = {
    collect = function()
      collected = collected + 1
    end,
    count = function()
      return 700 * 1024
    end,
  },
}
eq(Heap.count(ctx), 700 * 1024, 'heap count reads ctx.gc:count')
check(collected >= 1, 'heap count collects before reading ctx.gc:count')
check(Heap.allows(ctx, 200 * 1024), 'reserve within budget is allowed')
check(not Heap.allows(ctx, 300 * 1024), 'reserve beyond budget is rejected')
eq(Heap.headroom(ctx), 260 * 1024, 'headroom is budget minus current heap')

local broken = {
  gc = {
    collect = function() end,
    count = function()
      error('no count')
    end,
  },
}
eq(Heap.count(broken), nil, 'broken heap probe is ignored')
check(Heap.allows(broken, 9999999), 'broken heap probe falls back to allowing work')
