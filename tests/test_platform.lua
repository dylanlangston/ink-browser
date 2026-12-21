local Platform = dofile('src/platform.lua')
local Checksum = dofile('src/image/checksum.lua')

local calls = { json = 0, gc = 0, budget = 0, files_read = 0, files_write = 0, pkg = 0, data = 0 }
local store = {}
local files = {}
function files:size(name)
  return store[name] and #store[name] or 0
end
function files:exists(name)
  return store[name] ~= nil
end
function files:list()
  local out = {}
  for name in pairs(store) do
    out[#out + 1] = name
  end
  return out
end
function files:read(name, offset, len)
  calls.files_read = calls.files_read + 1
  if len > 65536 then
    return nil, 'invalid_argument'
  end
  local data = store[name]
  if not data then
    return nil, 'not_found'
  end
  return data:sub(offset + 1, offset + len)
end
function files:write(name, data)
  calls.files_write = calls.files_write + 1
  if #data > 262144 then
    return false
  end
  store[name] = data
  return true
end
function files:append(name, data)
  calls.files_write = calls.files_write + 1
  if #data > 262144 then
    return false
  end
  store[name] = (store[name] or '') .. data
  return true
end
function files:remove(name)
  store[name] = nil
  return true
end

local zlib_calls = 0
local ctx = {
  files = files,
  json = {
    decode = function(self, text)
      calls.json = calls.json + 1
      if text == 'boom' then
        error('json exploded')
      elseif text == 'bad' then
        return nil, 'invalid_argument'
      end
      return { text = text }
    end,
    encode = function(self, value)
      return '{"v":' .. tostring(value) .. '}'
    end,
    null = {},
  },
  base64 = {
    encode = function(self, s)
      return 'B64:' .. s
    end,
    decode = function(self, s)
      if s == 'bad' then
        return nil, 'invalid_argument'
      end
      return 'DEC:' .. s
    end,
  },
  hex = {
    encode = function(self, s)
      return 'HEX'
    end,
    decode = function(self, s)
      return 'UNHEX'
    end,
  },
  url = {
    encode = function(self, s)
      return 'URL:' .. s
    end,
    decode = function(self, s)
      return 'UNURL:' .. s
    end,
    query = function(self, t)
      return 'Q'
    end,
  },
  zlib = {
    decompress = function(self, s)
      zlib_calls = zlib_calls + 1
      if s == 'bad' then
        return nil, 'invalid_argument'
      end
      return 'UNZ:' .. s
    end,
  },
  hash = {
    sha256 = function(self, s)
      if s == 'boom' then
        error('hash exploded')
      end
      return string.rep('h', 32)
    end,
    crc32 = function(self, s)
      if s == 'neg' then
        return -1
      elseif s == 'err' then
        error('crc exploded')
      end
      return 891568578
    end,
  },
  gc = {
    collect = function(self)
      calls.gc = calls.gc + 1
      return true
    end,
    count = function(self)
      return 1234
    end,
  },
  budget = {
    extend = function(self)
      calls.budget = calls.budget + 1
      return true
    end,
  },
  perf = {
    info = function(self)
      return { draw_us = 7 }
    end,
  },
  package = {
    read = function(self, name)
      calls.pkg = calls.pkg + 1
      if name == 'boom.txt' then
        error('package exploded')
      elseif name == 'a.txt' then
        return 'PKG'
      end
      return nil, 'not_found'
    end,
    exists = function(self, name)
      return name == 'a.txt'
    end,
    size = function(self, name)
      return name == 'a.txt' and 3 or 0
    end,
  },
}
local platform = Platform.new(ctx)
local decoded = platform:json_decode('{"a":1}')
eq(decoded.text, '{"a":1}', 'json decode delegates')
eq(select(2, platform:json_decode('bad')), 'invalid_argument', 'json invalid result propagated')
local bad_json, json_err = platform:json_decode('boom')
eq(bad_json, nil, 'json error is pcall guarded')
check(json_err:find('json exploded', 1, true) ~= nil, 'json error text includes cause')
eq(platform:zlib_decompress('xyz'), 'UNZ:xyz', 'zlib decompress delegates')
eq(zlib_calls, 1, 'zlib stub called once')
local bad_z, zerr = platform:zlib_decompress('bad')
eq(bad_z, nil, 'zlib invalid returns nil')
eq(zerr, 'invalid_argument', 'zlib invalid reason')
check(platform:gc_collect(), 'gc collect delegates')
eq(calls.gc, 1, 'gc collect call count')
eq(platform:gc_count(), 1234, 'gc count delegates')
check(platform:extend_budget(), 'budget extend delegates')
eq(calls.budget, 1, 'budget extend call count')
local info = platform:perf_info()
eq(info.draw_us, 7, 'perf info delegates')
eq(platform:hash_sha256('abc'), string.rep('h', 32), 'sha256 delegates')
local hashed, hasherr = platform:hash_sha256('boom')
eq(hashed, nil, 'sha256 error guarded')
check(hasherr:find('hash exploded', 1, true) ~= nil, 'sha256 error text')
eq(platform:checksum('abc'), Checksum.crc('abc', ''), 'native crc32 converts to checksum bytes')
eq(platform:checksum('neg'), '\255\255\255\255', 'signed crc32 converts to checksum bytes')
eq(platform:checksum('err'), Checksum.crc('err', ''), 'crc error falls back to Lua')
eq(platform:base64_encode('x'), 'B64:x', 'base64 encode delegates')
eq(platform:base64_decode('x'), 'DEC:x', 'base64 decode delegates')
eq(platform:hex_encode('x'), 'HEX', 'hex encode delegates')
eq(platform:url_query({ a = 1 }), 'Q', 'url query delegates')

local bare = Platform.new({})
local digest, derr = bare:hash_sha256('abc')
eq(digest, nil, 'missing native sha256 degrades to nil')
check(type(derr) == 'string' and #derr > 0, 'missing native sha256 reports runtime error')
eq(bare:checksum('abc'), Checksum.crc('abc', ''), 'missing crc32 falls back to Lua')
local absent, aerr = bare:json_decode('{}')
eq(absent, nil, 'missing native json degrades to nil')
check(type(aerr) == 'string' and #aerr > 0, 'missing native json reports runtime error')
eq(bare:gc_collect(), false, 'missing gc returns false')
eq(bare:extend_budget(), false, 'missing budget returns false')

local throwing = Platform.new({
  gc = {
    collect = function()
      error('gc exploded')
    end,
  },
  budget = {
    extend = function()
      error('budget exploded')
    end,
  },
  json = {
    decode = function()
      return nil, 'explicit_reason'
    end,
  },
})
eq(throwing:gc_collect(), false, 'gc errors are swallowed')
eq(throwing:extend_budget(), false, 'budget errors are swallowed')
local explicit, explicit_err = throwing:json_decode('x')
eq(explicit, nil, 'explicit nil reason returned')
eq(explicit_err, 'explicit_reason', 'explicit reason preserved')

local payload = string.rep('Z', 300000)
assert(platform:files_write('big.bin', payload))
eq(#store['big.bin'], 300000, 'large write stored')
eq(calls.files_write, 2, 'large write split into write plus append')
eq(platform:files_size('big.bin'), 300000, 'files size delegates')
check(platform:files_exists('big.bin'), 'files exists delegates')
eq(platform:files_read('big.bin', 10, 5), payload:sub(11, 15), 'files read delegates offset')
local big_read, big_err = platform:files_read('big.bin', 0, 70000)
eq(big_read, nil, 'read above 64 KB rejected')
eq(big_err, 'invalid_length', 'oversized read reason')
check(calls.files_read <= 4, 'oversized read does not call host')
assert(platform:files_write('big.bin', 'TAIL', true))
eq(#store['big.bin'], 300004, 'append flag appends')
assert(platform:files_write('empty.bin', ''))
eq(store['empty.bin'], '', 'empty write creates file')
assert(platform:files_remove('empty.bin'))
check(not platform:files_exists('empty.bin'), 'files remove delegates')
local missing, merr = platform:files_read('missing.bin', 0, 1)
eq(missing, nil, 'missing read returns nil')
eq(merr, 'not_found', 'missing read reason')
local names = platform:files_list()
check(#names >= 1 and names[1] == 'big.bin', 'files list delegates')

local raising_files = Platform.new({
  files = {
    read = function()
      error('read exploded')
    end,
    write = function()
      error('write exploded')
    end,
    size = function()
      error('size exploded')
    end,
  },
})
eq(raising_files:files_read('a', 0, 1), nil, 'files read errors guarded')
eq(select(2, raising_files:files_read('a', 0, 1)), 'io_error', 'files read error reason')
eq(raising_files:files_write('a', 'x'), false, 'files write errors guarded')
eq(raising_files:files_size('a'), 0, 'files size errors guarded')

local pkg, pkg_err = platform:package_read('a.txt')
eq(pkg, 'PKG', 'package read delegates')
eq(pkg_err, nil, 'package read no error')
local legacy_ctx = {
  data = {
    read_text = function(self, name)
      calls.data = calls.data + 1
      return 'DATA:' .. name
    end,
  },
}
local legacy_platform = Platform.new(legacy_ctx)
eq(legacy_platform:package_read('only.txt'), nil, 'legacy ctx.data path is not used')
eq(calls.data, 0, 'legacy data reader never called')
local none, none_err = platform:package_read('missing.txt')
eq(none, nil, 'missing package file returns nil')
eq(none_err, 'not_found', 'missing package file reason')
local boom, boom_err = platform:package_read('boom.txt')
eq(boom, nil, 'package error returns nil')
eq(boom_err, 'error', 'package error reason')
