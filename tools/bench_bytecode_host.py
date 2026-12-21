#!/usr/bin/env python3
"""Measure packed JS bytecode heap with the host-stub harness lua_gc."""
import json
import re
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tools'))
from harness import Host  # noqa: E402

WORK = Path('/tmp/opencode/bytecode-arena-host')
FIXTURES = [
    'acid3.html',
    'wikipedia-portal.html',
    'wikipedia-article.html',
    'wikipedia-search.html',
    'wikipedia-desktop.html',
]


def extract_scripts(path):
    text = (ROOT / 'fixtures' / path).read_text(encoding='utf-8', errors='replace')
    return [s for s in re.findall(r'<script[^>]*>(.*?)</script>', text, re.S | re.I) if s.strip()]


def synthetic_source(n):
    out = []
    for i in range(1, n + 1):
        out.append(f'function f{i}(x){{var s=0; for(var j=0;j<8;j++){{s=s+x*j+{i};}} return s;}}')
    out.append('var total=0;')
    for i in range(1, n + 1):
        out.append(f'total+=f{i}({i});')
    out.append('result=total;')
    return '\n'.join(out)


def make_app():
    app = WORK / 'app'
    build = app / 'build'
    build.mkdir(parents=True, exist_ok=True)
    (app / 'data').mkdir(parents=True, exist_ok=True)
    src = ROOT / 'src'
    lua = f'''
local Compiler = dofile([[{src}/js/compiler.lua]])
local Bytecode = dofile([[{src}/js/bytecode.lua]])
function on_load(c) end
function on_draw(c, g) g:clear(0) end
function __compile(sources)
  local chunks = {{}}
  for i = 1, #sources do
    local ok, chunk = pcall(Compiler.compile, sources[i])
    if ok then chunks[#chunks + 1] = chunk end
  end
  return chunks
end
function __encode(chunks)
  local packed = {{}}
  local bytes = 0
  for i = 1, #chunks do
    packed[i] = Bytecode.encode(chunks[i])
    bytes = bytes + #packed[i]
  end
  return packed, bytes
end
local function count_code(chunk)
  local n = #chunk.code
  for _, c in ipairs(chunk.consts or {{}}) do
    if type(c) == 'table' and c.code and not c.__regex then
      n = n + count_code(c)
    end
  end
  return n
end
function __decode(packed)
  local elems = 0
  for i = 1, #packed do
    local chunk = Bytecode.decode(packed[i])
    elems = elems + count_code(chunk)
  end
  return elems
end
function __count(packed, idx)
  local n = 0
  for i = 1, #packed do n = n + #packed[i] end
  return n, #packed
end
'''
    (build / 'index.lua').write_text(lua, encoding='utf-8')


def main():
    sources = []
    for name in FIXTURES:
        sources.extend(extract_scripts(name))
    sources.append(synthetic_source(120))
    if WORK.exists():
        shutil.rmtree(WORK)
    WORK.mkdir(parents=True)
    make_app()
    host = Host(WORK / 'app', WORK / 'work')
    host.g[b'__sources'] = host.L.table_from([s.encode('utf-8') for s in sources])
    host._gc(b'collect')
    host._gc(b'collect')
    base = host.lua_gc()
    host.L.execute('__chunks = __compile(__sources)')
    table_heap = host.lua_gc() - base
    host.L.execute('__packed, __packed_bytes = __encode(__chunks)')
    both_heap = host.lua_gc() - base
    host.L.execute('__chunks = nil')
    host._gc(b'collect')
    host._gc(b'collect')
    packed_heap = host.lua_gc() - base
    packed_bytes, count = host.L.eval('__count(__packed)')
    host.L.execute('__chunks = nil; __decoded = nil')
    host._gc(b'collect')
    base2 = host.lua_gc()
    host.L.execute('__decoded = __decode(__packed)')
    # decode discards chunks inside the loop, so heap should return near base
    decoded_heap = host.lua_gc() - base2
    print(json.dumps({
        'sources': len(sources),
        'source_bytes': sum(len(s) for s in sources),
        'packed_count': int(count),
        'packed_bytes': int(packed_bytes),
        'table_heap_bytes': int(table_heap),
        'both_heap_bytes': int(both_heap),
        'packed_only_heap_bytes': int(packed_heap),
        'packed_to_table_ratio': round(packed_heap / table_heap, 4) if table_heap else None,
        'decoded_elems': int(host.L.eval('__decoded')),
        'decoded_temporary_heap_bytes': int(decoded_heap),
        'harness_lua_gc_base_bytes': int(base),
    }, indent=2))


if __name__ == '__main__':
    main()
