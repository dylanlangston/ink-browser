local Lazy = dofile('src/lazy.lua')

Lazy.clear()
local shared = { DOM_DOC = {}, VALUES = {}, KEEP = {} }
rawset(_ENV, '_INK_SHARED', shared)
Lazy.clear()
check(shared.DOM_DOC == nil, 'lazy clear drops shared DOM builder')
check(shared.VALUES == nil, 'lazy clear drops shared JS values')
check(shared.KEEP ~= nil, 'lazy clear keeps shared entry modules')
rawset(_ENV, '_INK_SHARED', nil)
Lazy.clear()
check(true, 'lazy clear works without the bundle shared table')
