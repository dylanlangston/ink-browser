local Name = dofile('src/download_name.lua')
local Downloads = dofile('src/downloads.lua')

local function memory_ctx(initial, opts)
  opts = opts or {}
  local data, reads, writes, appends = {}, {}, 0, 0
  for k, v in pairs(initial or {}) do
    data[k] = v
  end
  local ctx = {
    files = {
      size = function(_, name)
        local d = data[name]
        return d and #d or 0
      end,
      read = function(_, name, offset, len)
        reads[#reads + 1] = len
        if len and len > 65536 then
          error('read too large')
        end
        local d = data[name]
        if not d then
          return nil, 'not_found'
        end
        return d:sub(offset + 1, offset + (len or 65536))
      end,
      write = function(_, name, text)
        writes = writes + 1
        if opts.fail_write then
          return false
        end
        data[name] = text
        return true
      end,
      append = function(_, name, text)
        appends = appends + 1
        if opts.fail_append then
          return false
        end
        data[name] = (data[name] or '') .. text
        return true
      end,
      remove = function(_, name)
        data[name] = nil
        return true
      end,
    },
  }
  return ctx, data, reads, function()
    return writes, appends
  end
end

eq(Name.sanitize('../../etc/passwd'), 'passwd', 'path traversal stripped to basename')
eq(Name.sanitize('..\\..\\evil.pdf'), 'evil.pdf', 'backslash traversal stripped')
eq(Name.sanitize('a\0b\nc.txt'), 'abc.txt', 'control characters stripped')
eq(Name.sanitize('  .hidden file.pdf  '), 'hidden_file.pdf', 'spaces and leading dots sanitized')
eq(Name.sanitize('CON.txt'), '_CON.txt', 'reserved device name prefixed')
eq(Name.sanitize('..'), 'download', 'empty result uses fallback')
eq(Name.sanitize('..', ''), '', 'explicit empty fallback allowed')
local long = Name.sanitize(string.rep('a', 100) .. '.pdf')
check(#long <= Name.MAX_NAME, 'sanitized name length capped')
check(long:sub(-4) == '.pdf', 'long name keeps extension')

local kind, params =
  Name.disposition({ ['Content-Disposition'] = 'Attachment; filename="a b;c.pdf"; size=12' })
eq(kind, 'attachment', 'disposition type parsed')
eq(params.filename, 'a b;c.pdf', 'quoted disposition filename keeps semicolon')
eq(params.size, '12', 'unquoted disposition parameter parsed')

eq(
  Name.choose(
    { ['content-disposition'] = 'attachment; filename="../evil name.zip"' },
    'https://example.org/a/b.pdf',
    {}
  ),
  'evil_name.zip',
  'content-disposition filename wins and is sanitized'
)
eq(
  Name.choose(
    { ['content-disposition'] = "attachment; filename*=UTF-8''My%20Report.pdf" },
    'https://example.org/a/b.pdf',
    {}
  ),
  'My_Report.pdf',
  'extended filename decoded and sanitized'
)
eq(
  Name.choose({}, 'https://example.org/files/Guide%20One.pdf?x=1#top', {}),
  'Guide_One.pdf',
  'URL basename decoded'
)
eq(
  Name.choose({ ['content-type'] = 'application/pdf' }, 'https://example.org/get', {}),
  'get.pdf',
  'extension added from content type'
)
eq(
  Name.choose({ ['content-type'] = 'text/html' }, 'https://example.org/', { default_ext = 'html' }),
  'download.html',
  'fallback name gets default extension'
)
eq(
  Name.choose({ ['content-type'] = 'application/pdf' }, 'https://example.org/', {}),
  'download.pdf',
  'fallback name gets content-type extension'
)
eq(
  Name.choose({}, 'https://example.org/a/file', { suggested = 'notes' }),
  'notes',
  'suggested name preferred over URL basename'
)

check(Name.should_save({ ['content-disposition'] = 'attachment' }, false), 'attachment saves response')
check(Name.should_save({ ['content-type'] = 'text/html' }, true), 'forced download saves HTML')
check(not Name.should_save({}, false), 'missing content type renders')
check(not Name.should_save({ ['content-type'] = 'text/html; charset=utf-8' }, false), 'HTML renders')
check(not Name.should_save({ ['content-type'] = 'application/xhtml+xml' }, false), 'XHTML renders')
check(not Name.should_save({ ['content-type'] = 'text/plain' }, false), 'plain text renders')
for _, ctype in ipairs({
  'application/pdf',
  'application/zip',
  'application/octet-stream',
  'image/png',
  'audio/mpeg',
  'application/vnd.ms-excel',
}) do
  check(Name.should_save({ ['content-type'] = ctype }, false), ctype .. ' saves as download')
end

eq(Name.size_text(512), '512 B', 'byte size formatted')
eq(Name.size_text(2048), '2.0 KB', 'kilobyte size formatted')
eq(Name.size_text(1048576), '1.0 MB', 'megabyte size formatted')

local payload = string.rep('0123456789abcdef', 15000)
local ctx, data, reads, counts = memory_ctx({ ['p.tmp'] = payload })
local saved_name, saved_size = Downloads.save(
  ctx,
  'p.tmp',
  { ['content-disposition'] = 'attachment; filename="big.bin"' },
  'https://example.org/other',
  {}
)
eq(saved_name, 'big.bin', 'saved file name chosen')
eq(saved_size, #payload, 'saved size reported')
eq(data['big.bin'], payload, 'file copied byte for byte')
check(data['p.tmp'] == payload, 'temp source left for caller cleanup')
local large_read = false
local wrote, appended = counts()
for _, len in ipairs(reads) do
  if len > 65536 then
    large_read = true
  end
end
check(not large_read, 'reads stay within host 64 KB cap')
check(wrote > 0 and appended > 0, 'large copy streams in multiple chunks')

local empty_ctx, empty_data = memory_ctx({ ['p.tmp'] = '' })
local empty_name, empty_size = Downloads.save(empty_ctx, 'p.tmp', {}, 'https://example.org/e.txt', {})
eq(empty_name, 'e.txt', 'empty file gets a name')
eq(empty_size, 0, 'empty file size is zero')
eq(empty_data['e.txt'], '', 'empty file created')

local cap_ctx, cap_data = memory_ctx({ ['p.tmp'] = string.rep('x', 101) })
local cap_name, cap_err = Downloads.save(
  cap_ctx,
  'p.tmp',
  {},
  'https://example.org/big.bin',
  { max_bytes = 100 }
)
eq(cap_name, nil, 'oversize file rejected')
eq(cap_err, 'too_large', 'oversize error reported')
eq(cap_data['big.bin'], nil, 'oversize destination removed')

local fail_ctx, fail_data = memory_ctx({ ['p.tmp'] = payload }, { fail_append = true })
local fail_name, fail_err = Downloads.save(fail_ctx, 'p.tmp', {}, 'https://example.org/big.bin', {})
eq(fail_name, nil, 'write failure reported')
eq(fail_err, 'io_error', 'write failure mapped to io_error')
eq(fail_data['big.bin'], nil, 'partial destination removed on write failure')

eq(
  Downloads.should_save({ ['content-type'] = 'application/pdf' }),
  true,
  'downloads module classifies binary'
)
eq(
  Downloads.choose_name({}, 'https://example.org/a.pdf', {}),
  'a.pdf',
  'downloads module exposes name helper'
)
