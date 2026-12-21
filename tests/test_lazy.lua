local Lazy = dofile('src/lazy.lua')
local doc_preload = package.preload['lazy_doc']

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

local doc = Lazy.doc()
rawset(_ENV, '_INK_SHARED', shared)
Lazy.clear()
local reloaded = Lazy.doc()
check(reloaded ~= nil, 'lazy doc loads through require')
check(shared.DOM_DOC == reloaded, 'lazy doc republishes shared DOM builder after clear')
rawset(_ENV, '_INK_SHARED', nil)
Lazy.clear()

package.preload['lazy_doc'] = nil
package.loaded['lazy_doc'] = nil
Lazy.clear()
check(Lazy.doc() == nil, 'missing require module degrades to nil')
package.preload['lazy_doc'] = doc_preload
