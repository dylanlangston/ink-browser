local Net = dofile('src/net.lua')

local function host(answer)
  local seen = {}
  local ctx = {
    base64 = {
      encode = function(self, s)
        return 'B64(' .. s .. ')'
      end,
    },
    net = {
      request = function(self, opts, fn)
        local copy = {}
        for k, v in pairs(opts) do
          copy[k] = v
        end
        copy.headers = {}
        for k, v in pairs(opts.headers or {}) do
          copy.headers[k] = v
        end
        seen[#seen + 1] = copy
        local resp = type(answer) == 'function' and answer(opts) or answer
        if resp == 'busy' then
          return nil, 'busy'
        end
        fn(ctx, resp)
        return {
          cancel = function()
            self.cancelled = true
          end,
        }
      end,
    },
  }
  return ctx, seen
end

local function fetch(ctx, url, opts)
  local body, err, headers, nbytes, status, final_url
  Net.get(ctx, url, opts, function(b, e, h, n, s, f)
    body, err, headers, nbytes, status, final_url = b, e, h, n, s, f
  end)
  return body, err, headers, nbytes, status, final_url
end

local ctx, sent = host({ ok = true, status = 200, body = '<html>ok</html>', headers = {} })
local body, err, _, _, status, final = fetch(ctx, 'https://x.org/', { user = 'u', pass = 'p' })
eq(body, '<html>ok</html>', 'body returned')
eq(err, nil, 'no error')
eq(status, 200, 'status returned')
eq(final, 'https://x.org/', 'final url defaults to request url')
eq(sent[1].headers.Authorization, 'Basic B64(u:p)', 'auth header set')
eq(sent[1].headers.Accept, Net.ACCEPT, 'browser accept header used')
eq(sent[1].headers['User-Agent'], Net.USER_AGENT, 'mobile Opera Mini user agent sent')
check(sent[1].timeout_ms > 0, 'timeout set')

local desktop_ctx, desktop_sent = host({ ok = true, status = 200, body = 'x', headers = {} })
fetch(desktop_ctx, 'https://x.org/', { user_agent = Net.DESKTOP_USER_AGENT })
eq(desktop_sent[1].headers['User-Agent'], Net.DESKTOP_USER_AGENT, 'desktop user agent override sent')

local ua_routes = {
  ['https://x.org/a'] = { ok = true, status = 302, headers = { Location = 'https://y.org/b' }, body = '' },
  ['https://y.org/b'] = { ok = true, status = 200, body = 'real', headers = {} },
}
local ua_ctx, ua_sent = host(function(opts)
  return ua_routes[opts.url]
end)
fetch(ua_ctx, 'https://x.org/a', {
  user_agent_for = function(target)
    if target:find('y.org', 1, true) then
      return Net.DESKTOP_USER_AGENT
    end
    return Net.USER_AGENT
  end,
})
eq(ua_sent[1].headers['User-Agent'], Net.USER_AGENT, 'first hop uses mobile user agent')
eq(ua_sent[2].headers['User-Agent'], Net.DESKTOP_USER_AGENT, 'redirect host uses its own user agent')

local noauth_ctx, noauth_sent = host({ ok = true, status = 200, body = 'x', headers = {} })
fetch(noauth_ctx, 'https://x.org/')
local saw_auth = false
for _, o in ipairs(noauth_sent) do
  if o.headers.Authorization then
    saw_auth = true
  end
end
eq(saw_auth, false, 'no auth without user')

local b4, e4 = fetch(host({ ok = true, status = 401, body = '', headers = {} }), 'https://x.org/')
eq(b4, nil, '401 body dropped')
eq(e4, 'auth', '401 is auth')
eq(
  select(2, fetch(host({ ok = true, status = 403, body = '', headers = {} }), 'https://x.org/')),
  'auth',
  '403 is auth'
)
local b5, e5 = fetch(host({ ok = true, status = 500, body = 'boom', headers = {} }), 'https://x.org/')
eq(b5, nil, '500 body dropped')
eq(e5, 'http_500', 'status code kept')

local routes = {
  ['https://x.org/a'] = { ok = true, status = 302, headers = { Location = '/b' }, body = '' },
  ['https://x.org/b'] = { ok = true, status = 200, body = 'real', headers = {} },
}
local rctx, rseen = host(function(opts)
  return routes[opts.url] or { status = 404, headers = {} }
end)
local rbody, rerr, _, _, _, rfinal = fetch(rctx, 'https://x.org/a')
eq(rbody, 'real', 'redirect followed')
eq(rerr, nil, 'redirect no error')
eq(rseen[2].url, 'https://x.org/b', 'relative redirect resolved')
eq(rfinal, 'https://x.org/b', 'final url reported after redirect')

local cross_routes = {
  ['https://x.org/a'] = { ok = true, status = 301, headers = { Location = 'https://y.org/b' }, body = '' },
  ['https://y.org/b'] = { ok = true, status = 200, body = 'other', headers = {} },
}
local cctx, cseen = host(function(opts)
  return cross_routes[opts.url]
end)
fetch(cctx, 'https://x.org/a', { user = 'u', pass = 'p' })
eq(cseen[1].headers.Authorization, 'Basic B64(u:p)', 'auth on first hop')
eq(cseen[2].headers.Authorization, nil, 'auth dropped across origins')

local post_ctx, post_seen = host({ ok = true, status = 200, body = 'ok', headers = {} })
local pb, pe = fetch(post_ctx, 'https://x.org/form', { method = 'POST', body = 'q=hi' })
eq(pb, 'ok', 'post response returned')
eq(pe, nil, 'post has no error')
eq(post_seen[1].method, 'POST', 'post method sent')
eq(post_seen[1].body, 'q=hi', 'post body sent')

local post_redirect = {
  ['https://x.org/p'] = { ok = true, status = 303, headers = { Location = '/done' }, body = '' },
  ['https://x.org/done'] = { ok = true, status = 200, body = 'done', headers = {} },
}
local prctx, prseen = host(function(opts)
  return post_redirect[opts.url]
end)
local prb = fetch(prctx, 'https://x.org/p', {
  method = 'POST',
  body = 'a=1',
  headers = { ['Content-Type'] = 'application/x-www-form-urlencoded' },
})
eq(prb, 'done', 'post redirect followed')
eq(prseen[1].method, 'POST', 'first post hop uses POST')
eq(prseen[2].method, nil, '303 redirect drops POST method')
eq(prseen[2].body, nil, '303 redirect drops POST body')
eq(prseen[2].headers['Content-Type'], nil, '303 redirect drops content type')

local keep_redirect = {
  ['https://x.org/p'] = { ok = true, status = 307, headers = { Location = '/done' }, body = '' },
  ['https://x.org/done'] = { ok = true, status = 200, body = 'done', headers = {} },
}
local krctx, krseen = host(function(opts)
  return keep_redirect[opts.url]
end)
fetch(krctx, 'https://x.org/p', { method = 'POST', body = 'a=1' })
eq(krseen[2].method, 'POST', '307 preserves POST method')
eq(krseen[2].body, 'a=1', '307 preserves POST body')

local loop = {}
for i = 1, 12 do
  loop['https://x.org/' .. i] =
    { ok = true, status = 302, headers = { Location = 'https://x.org/' .. (i + 1) }, body = '' }
end
local lctx = host(function(opts)
  return loop[opts.url]
end)
eq(select(2, fetch(lctx, 'https://x.org/1')), 'too_many_redirects', 'redirects bounded')

local timers, seen_n = {}, 0
local retry_ctx = {
  after = function(_, ms, fn)
    timers[#timers + 1] = { ms = ms, fn = fn }
  end,
  net = {
    request = function(self, opts, fn)
      seen_n = seen_n + 1
      if seen_n <= 2 then
        return nil, 'busy'
      end
      fn(retry_ctx, { ok = true, status = 200, body = 'ready', headers = {}, bytes = 5 })
      return { cancel = function() end }
    end,
  },
}
local rb, re
Net.get(retry_ctx, 'https://x.org/', {}, function(x, y)
  rb, re = x, y
end)
eq(rb, nil, 'busy schedules retry')
eq(#timers, 1, 'one retry scheduled')
while #timers > 0 do
  local t = table.remove(timers, 1)
  check(t.ms > 0, 'retry delay positive')
  t.fn()
end
eq(rb, 'ready', 'busy eventually succeeds')
eq(re, nil, 'no error after retry')
eq(seen_n, 3, 'two busy answers then success')

local fail = host({ ok = false, err = 'timeout', status = nil, headers = {} })
eq(select(2, fetch(fail, 'https://x.org/')), 'network', 'failed transport reports network')
local lim = host({ ok = true, err = 'limit_exceeded', status = 200, body = 'x', headers = {} })
eq(select(2, fetch(lim, 'https://x.org/')), 'too_large', 'truncated body is too_large')

local kept
local save_ctx = {
  files = {
    size = function()
      return 4
    end,
    read = function()
      return ''
    end,
    remove = function()
      error('must keep')
    end,
  },
  net = {
    request = function(self, opts, fn)
      fn(save_ctx, { ok = true, status = 200, headers = {}, bytes = 4, saved = true })
      return { cancel = function() end }
    end,
  },
}
Net.get(
  save_ctx,
  'https://x.org/',
  { save = { to = 'files', name = 'x.tmp', keep = true } },
  function(_, e, _, n)
    kept = { e = e, n = n }
  end
)
eq(kept.e, nil, 'kept save no error')
eq(kept.n, 4, 'kept save reports size')
local unsaved = host({ ok = true, status = 200, headers = {}, bytes = 4, saved = false })
local uerr
Net.get(unsaved, 'https://x.org/', { save = { to = 'files', name = 'x.tmp', keep = true } }, function(_, why)
  uerr = why
end)
eq(uerr, 'io_error', 'unsaved response is not read from a stale file')

local cancelled, pending = false, nil
local cancel_ctx = {
  net = {
    request = function(self, opts, fn)
      pending = fn
      return {
        cancel = function()
          cancelled = true
        end,
      }
    end,
  },
}
local got
local cancel = Net.get(cancel_ctx, 'https://x.org/', {}, function(x)
  got = x
end)
cancel()
pending(cancel_ctx, { ok = true, status = 200, body = 'late', headers = {} })
eq(cancelled, true, 'inflight job cancelled')
eq(got, nil, 'cancelled callback dropped')
