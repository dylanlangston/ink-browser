import base64
import hashlib
import io
import os
import re
import urllib.error
import urllib.request
import zlib
from pathlib import Path

from lupa import lua54
from PIL import Image, ImageDraw, ImageFont, ImageOps

WIDTH, HEIGHT = 480, 800
ENTRY = os.environ.get('INKAPP_ENTRY', 'build/index.lua')
FONT = '/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf'
SIZES = {'small': 17, 'medium': 20, 'large': 26}

STUBS = r'''
calls = {}
local __ink_load = load
local __ink_require_cache = {}
function require(name)
  if py_cache_requires and py_cache_requires() then
    local hit = __ink_require_cache[name]
    if hit ~= nil then
      return hit
    end
  end
  local src = py_require(name)
  if type(src) ~= 'string' or src == '' then
    error("module '" .. tostring(name) .. "' not found")
  end
  local chunk, err = __ink_load(src, '@' .. tostring(name), 't')
  if not chunk then
    error(err)
  end
  local result = chunk()
  if py_cache_requires and py_cache_requires() then
    __ink_require_cache[name] = result
  end
  return result
end
function rec(kind, ...)
  calls[#calls + 1] = table.pack(kind, ...)
end

g = {}
function g:clear(v) rec('clear', v) end
function g:text(x, y, s, o) rec('text', x, y, tostring(s), o) end
function g:text_box(x, y, w, h, s, o) rec('text_box', x, y, w, h, tostring(s), o) end
function g:rect(x, y, w, h, o) rec('rect', x, y, w, h, o) end
function g:line(x1, y1, x2, y2, o) rec('line', x1, y1, x2, y2, o) end
function g:circle(x, y, r, o) rec('circle', x, y, r, o) end
function g:polyline(p, o) rec('polyline', p, o) end
function g:polygon(p, o) rec('polygon', p, o) end
function g:image(img, x, y, o) rec('image', img, x, y, o) end
function g:size() return py_width(), py_height() end
function g:measure(f, s) return py_measure(f and f.name or 'medium', s) end
function g:measure_text(f, s) return py_measure(f and f.name or 'medium', s) end
function g:pattern(x, y, w, h, o) rec('pattern', x, y, w, h, o) end
function g:fill_pattern(...) end
function g:pattern_rect(...) end
function g:arc(...) end

local function make_font(name, px, lh)
  return { name = name, px = px, line_height = lh,
           measure = function(self, s) return py_measure(name, s, px) end }
end

function make_image(key, w, h)
  return { key = key, width = w, height = h, release = function(self)
    if not self._released then
      self._released = true
      py_image_release(key)
    end
  end }
end

function make_response(status, body, headers, nbytes, err, saved, ok)
  return { ok = ok ~= false and status ~= nil, status = status, body = body, headers = headers,
           bytes = nbytes or #(body or ''), err = err, saved = saved }
end

function id(t) return t end

function make_event(kind, phase, x, y, gesture, key, state)
  return { type = kind, phase = phase, x = x, y = y, gesture = gesture, key = key, state = state }
end

function make_folder(prefix)
  return {
    exists = function(self, n) return py_folder_exists(prefix, n) end,
    write = function(self, n, d) return py_folder_write(prefix, n, d) end,
    append = function(self, n, d) return py_folder_append(prefix, n, d) end,
    read = function(self, n, offset, len) return py_folder_read(prefix, n, offset, len) end,
    size = function(self, n) return py_folder_size(prefix, n) end,
    remove = function(self, n) return py_folder_remove(prefix, n) end,
    list = function(self) return py_folder_list(prefix) end,
  }
end

ctx = {}
ctx.api = { major = 2, minor = 41 }
ctx.screen = {
  width = py_width(),
  height = py_height(),
  orientation = 'portrait',
  gray_levels = 2,
  gray_still = 2,
  occlusion = { top = 0, right = 0, bottom = 0, left = 0 },
}
ctx.capabilities = { pointer = true, dialog = true, image_decode = true, image_transform = true,
                     ui = true, reader = true, frontlight = true, pattern = false, ttf = false }
ctx.i18n = { locale = 'en' }
ctx.fonts = { small = make_font('small', 17, 20), medium = make_font('medium', 20, 24),
              large = make_font('large', 26, 30) }
local size_fonts = {}
function ctx.fonts.size(self, n, sample)
  n = tonumber(n)
  if not n or n < 8 or n > 96 then
    return nil, 'invalid_argument'
  end
  n = math.floor(n + 0.5)
  if py_font_size then
    local name, lh, wscale, px = py_font_size(n, tostring(sample or ''))
    if not name then
      return nil, 'invalid_argument'
    end
    local p = tonumber(px) or n
    local scale = tonumber(wscale) or 1
    local key = tostring(name) .. '|' .. tostring(p) .. '|' .. tostring(lh) .. '|' .. tostring(scale)
    local hit = size_fonts[key]
    if not hit then
      hit = {
        name = name,
        px = p,
        line_height = tonumber(lh) or math.floor(n * 1.2 + 0.5),
        measure = function(self, s)
          return math.floor(py_measure('medium', s, p) * scale + 0.5)
        end,
      }
      size_fonts[key] = hit
    end
    return hit
  end
  local key = tostring(n)
  local hit = size_fonts[key]
  if not hit then
    hit = make_font('size', n, math.floor(n * 1.2 + 0.5))
    size_fonts[key] = hit
  end
  return hit
end

ctx.gc = {
  collect = function(self) py_gc_collect() end,
  count = function(self) return py_gc_count() end,
}

ctx.storage = {
  read = function(self, n, offset, len) return py_storage_read(n, offset, len) end,
  write = function(self, n, d) return py_storage_write(n, d) end,
  append = function(self, n, d) return py_storage_append(n, d) end,
  exists = function(self, n) return py_storage_exists(n) end,
  remove = function(self, n) return py_storage_remove(n) end,
  list = function(self) return py_storage_list() end,
  size = function(self, n) return py_storage_size(n) end,
}
ctx.files = {
  path = '/AppFiles/inkbrowser',
  read = function(self, n, offset, len) return py_storage_read(n, offset, len) end,
  write = function(self, n, d) return py_storage_write(n, d) end,
  append = function(self, n, d) return py_storage_append(n, d) end,
  exists = function(self, n) return py_storage_exists(n) end,
  remove = function(self, n) return py_storage_remove(n) end,
  list = function(self) return py_storage_list() end,
  size = function(self, n) return py_storage_size(n) end,
  folder = function(self, name) return py_folder(name) end,
}
local function data_reader(text)
  local pos = 0
  return {
    read_line = function(self)
      if pos >= #text then return nil end
      local nl = text:find('\n', pos + 1, true)
      local line
      if nl then line, pos = text:sub(pos + 1, nl), nl else line, pos = text:sub(pos + 1), #text end
      return line
    end,
    tell = function(self) return pos end,
    seek = function(self, n) pos = math.max(0, math.min(#text, n or 0)); return pos end,
    close = function(self) end,
  }
end
ctx.package = {
  exists = function(self, n) return py_data_exists(n) end,
  size = function(self, n) return py_data_size(n) end,
  read = function(self, n) return py_data_read_text(n) end,
  open_text = function(self, n)
    local text, err = py_data_read_text(n)
    if text == nil then return nil, err end
    return data_reader(text)
  end,
}
ctx.net = {
  request = function(self, opts, fn)
    local status, body, blob, nbytes, err, saved, ok = py_net_request(opts)
    if err == 'busy' then
      return nil, 'busy'
    end
    local headers = {}
    if blob then
      local at = 1
      while at <= #blob do
        local z = blob:find('\0', at, true)
        if not z then
          break
        end
        local k = blob:sub(at, z - 1)
        at = z + 1
        z = blob:find('\0', at, true)
        if not z then
          break
        end
        headers[k] = blob:sub(at, z - 1)
        at = z + 1
      end
    end
    fn(ctx, make_response(status, body, headers, nbytes, err, saved, ok))
    return { cancel = function() end }
  end,
  keep_wifi = function(self, ms) end,
}
ctx.base64 = {
  encode = function(self, s) return py_b64_encode(s) end,
}
ctx.hash = {
  sha256 = function(self, s) return py_sha256(s) end,
  crc32 = function(self, s) return py_crc32(s) end,
}
ctx.input = {
  text = function(self, opts, fn) py_input_text(opts, fn) end,
}
ctx.dialog = {
  confirm = function(self, opts, fn) py_confirm(opts, fn) end,
  toast = function(self, s) py_toast(s) end,
}
ctx.clock = { millis = function(self) return py_millis() end }
ctx.device = { battery = function(self) return { percent = 80, charging = false } end,
               display = function(self) return { dark = py_dark() } end }
ctx.perf = {
  info = function(self)
    return { draw_us = 123, draw_frame = 7, image_count = 2,
             asset_hit = 0, asset_miss = 0, cmd_count = 0, tick_us = 0 }
  end,
}
ctx.image = {
  decode = function(self, data, opts)
    if opts ~= nil and type(opts) ~= 'table' then
      error("bad argument #2 to 'decode' (table expected, got " .. type(opts) .. ')')
    end
    local key, w, h = py_image_decode(data, opts)
    if key == nil then
      return nil, w
    end
    return make_image(key, w, h)
  end,
}
ctx.system = { can_open = function() return false end, open = function() end }
ctx.invalidate = function() end
ctx.save_state = function() end
ctx.set_tick = function(self, ms) end
ctx.defer_full_refresh = function(self, n) end
ctx.after = function(self, ms, fn) py_after(ms, fn) end
ctx.budget = { extend = function(self) end }
ctx.quit = function() end
ctx.log = function() end
'''


def text(v):
    if isinstance(v, bytes):
        return v.decode('utf-8', 'replace')
    return str(v)


def tget(t, key, default=None):
    if t is None:
        return default
    k = key.encode() if isinstance(key, str) else key
    try:
        v = t[k]
    except Exception:
        return default
    return default if v is None else v


def raw(v):
    if isinstance(v, bytes):
        return v
    if isinstance(v, str):
        return v.encode('latin-1', 'surrogateescape')
    return bytes(v)


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


class Host:
    def __init__(self, app_dir, workdir, net=None, locale='en', width=WIDTH, height=HEIGHT, dark=False, occlusion=None, pattern=True, data_dir=None, font_selector=None, fail_requires=None, cache_requires=False):
        self.app = Path(app_dir)
        self.fail_requires = set(fail_requires or ())
        self.cache_requires = cache_requires
        self.heap_bytes = 0
        self.data_dir = Path(data_dir) if data_dir is not None else self.app / 'data'
        self.workdir = Path(workdir)
        self.net = net
        self.dark = dark
        self.pattern = pattern
        self.font_selector = font_selector
        self.width, self.height = width, height
        self.sandbox = self.workdir / 'app'
        self.user_root = self.workdir / 'user'
        self.sandbox.mkdir(parents=True, exist_ok=True)
        self.user_root.mkdir(parents=True, exist_ok=True)
        self.images = {}
        self.live_images = set()
        self.toasts = []
        self.dialogs = []
        self.pending_input = None
        self.confirm_answer = True
        self.millis = 100000
        self.timers = []
        self.requires = []
        self._fonts = {}
        self.L = lua54.LuaRuntime(unpack_returned_tuples=True, encoding=None)
        self.g = self.L.globals()
        bridges = {
            'py_width': lambda: self.width,
            'py_height': lambda: self.height,
            'py_measure': self.measure,
            'py_storage_read': self.storage_read,
            'py_storage_write': self.storage_write,
            'py_storage_append': self.storage_append,
            'py_storage_exists': self.storage_exists,
            'py_storage_remove': self.storage_remove,
            'py_storage_list': self.storage_list,
            'py_storage_size': self.storage_size,
            'py_data_exists': self.data_exists,
            'py_data_size': self.data_size,
            'py_data_read_text': self.data_read_text,
            'py_folder': self.folder,
            'py_folder_exists': lambda p, n: self.folder_path(p, n).exists(),
            'py_folder_write': lambda p, n, d: self.folder_write(p, n, d, append=False),
            'py_folder_append': lambda p, n, d: self.folder_write(p, n, d, append=True),
            'py_folder_read': lambda p, n, offset, length: self.slice_read(self.folder_path(p, n), offset, length),
            'py_folder_size': lambda p, n: self.folder_path(p, n).stat().st_size if self.folder_path(p, n).exists() else 0,
            'py_folder_remove': lambda p, n: self.folder_path(p, n).unlink(missing_ok=True) or True,
            'py_folder_list': lambda p: self.L.table_from([x.encode() for x in sorted(x.name for x in (self.user_root / text(p)).iterdir())]),
            'py_net_request': self.net_request,
            'py_b64_encode': lambda s: base64.b64encode(raw(s)),
            'py_sha256': lambda s: hashlib.sha256(raw(s)).digest(),
            'py_crc32': lambda s: zlib.crc32(raw(s)) & 0xFFFFFFFF,
            'py_input_text': self.input_text,
            'py_confirm': self.confirm,
            'py_toast': lambda s: self.toasts.append(text(s)),
            'py_millis': lambda: self.millis,
            'py_dark': lambda: self.dark,
            'py_image_decode': self.image_decode,
            'py_image_release': self.image_release,
            'py_after': self.after,
            'py_require': self.require_source,
            'py_cache_requires': lambda: self.cache_requires,
            'py_gc_count': lambda: self.heap_bytes,
            'py_gc_collect': lambda: None,
        }
        for name, fn in bridges.items():
            setattr(self.g, name, fn)
        if self.font_selector is not None:
            self.g.py_font_size = lambda n, sample: self.font_selector(int(n), text(sample))
        self.L.execute(STUBS)
        self.g.ctx[b'capabilities'][b'pattern'] = self.pattern
        for side, value in (occlusion or {}).items():
            self.g.ctx[b'screen'][b'occlusion'][side.encode()] = value
        self.L.execute('package = nil; io = nil; os = nil')
        self.L.execute(f"ctx.i18n.locale = {locale!r}")
        self.L.execute(f"dofile([[{(self.app / ENTRY).as_posix()}]])")
        self._gc = self.L.eval('collectgarbage')
        self.L.execute('load = nil; loadstring = nil; collectgarbage = nil; debug = nil; dofile = nil')
        self.g.on_load(self.g.ctx)
        self._draw = self.L.eval('function() calls = {}; on_draw(ctx, g); return calls end')
        self._fire = self.L.eval('function(t) on_input(ctx, t) end')
        self._leave = self.L.eval('function() on_leave() end')
        self.draw()

    def lua_gc(self):
        self._gc(b'collect')
        return float(self._gc(b'count')) * 1024

    def require_source(self, name):
        name = text(name)
        if not re.fullmatch(r'[a-zA-Z0-9_]+', name):
            return None
        self.requires.append(name)
        if name in self.fail_requires:
            return None
        base = (self.app / ENTRY).parent
        suffix = '.min.lua' if ENTRY.endswith('.min.lua') else '.lua'
        path = base / (name + suffix)
        if not path.is_file():
            path = base / (name + '.lua')
        return path.read_bytes() if path.is_file() else None

    def font(self, name='medium', px=None):
        size = int(px or SIZES.get(text(name), 20))
        if size not in self._fonts:
            self._fonts[size] = ImageFont.truetype(FONT, size)
        return self._fonts[size]

    def measure(self, name, s, px=None):
        return int(round(self.font(name, px).getlength(text(s))))

    def sandbox_path(self, name):
        return self.sandbox / text(name)

    def slice_read(self, p, offset=None, length=None):
        if not p.exists():
            return (None, b'not_found')
        if length is not None and int(length) > 65536:
            return (None, b'too_large')
        data = p.read_bytes()
        at = int(offset or 0)
        n = int(length or 65536)
        return data[at:at + n]

    def storage_read(self, name, offset=None, length=None):
        return self.slice_read(self.sandbox_path(name), offset, length)

    def storage_write(self, name, data):
        self.sandbox_path(name).write_bytes(raw(data))
        return True

    def storage_append(self, name, data):
        p = self.sandbox_path(name)
        with open(p, 'ab') as f:
            f.write(raw(data))
        return True

    def storage_exists(self, name):
        return self.sandbox_path(name).exists()

    def storage_remove(self, name):
        self.sandbox_path(name).unlink(missing_ok=True)
        return True

    def storage_list(self):
        return self.L.table_from([x.name.encode() for x in sorted(self.sandbox.iterdir())])

    def storage_size(self, name):
        p = self.sandbox_path(name)
        return p.stat().st_size if p.exists() else 0

    def data_path(self, name):
        name = text(name)
        if not re.fullmatch(r'[a-z0-9_.-]{1,64}', name) or '..' in name or not name.endswith(('.txt', '.tsv')):
            return None
        return self.data_dir / name

    def data_exists(self, name):
        p = self.data_path(name)
        return bool(p and p.is_file())

    def data_size(self, name):
        p = self.data_path(name)
        return p.stat().st_size if p and p.is_file() else 0

    def data_read_text(self, name):
        p = self.data_path(name)
        if p is None:
            return None, b'invalid_name'
        if not p.is_file():
            return None, b'not_found'
        return p.read_bytes()

    def folder_path(self, prefix, name):
        return self.user_root / text(prefix) / text(name)

    def folder(self, name):
        (self.user_root / text(name)).mkdir(parents=True, exist_ok=True)
        return self.g.make_folder(name)

    def folder_write(self, prefix, name, data, append):
        p = self.folder_path(prefix, name)
        with open(p, 'ab' if append else 'wb') as f:
            f.write(raw(data))
        return True

    def net_request(self, opts):
        if getattr(self, 'net_busy', 0) > 0:
            self.net_busy -= 1
            return None, None, b'', 0, b'busy', False, False
        url = text(tget(opts, 'url'))
        headers = {}
        h = tget(opts, 'headers')
        if h is not None:
            for k, v in h.items():
                headers[text(k)] = text(v)
        method = text(tget(opts, 'method', 'GET'))
        payload = tget(opts, 'body')
        try:
            status, body, out_headers = self.fetch(url, headers, method, payload)
        except Exception:
            return None, None, b'', 0, b'io_error', False, False
        full = raw(body or b'')
        save = tget(opts, 'save')
        err, saved, ok = None, None, True
        if save is not None:
            saved = False
            if 200 <= int(status) < 300:
                self.sandbox_path(tget(save, 'name')).write_bytes(full)
                saved = True
                body = b''
            else:
                body = full[:131072]
        else:
            body = full[:131072]
            if len(full) > 131072:
                err = b'limit_exceeded'
        blob = bytearray()
        for k, v in out_headers.items():
            kb = k.encode() if isinstance(k, str) else k
            vb = v.encode() if isinstance(v, str) else v
            blob += raw(kb) + b'\0' + raw(vb) + b'\0'
        return status, body, bytes(blob), len(full), err, saved, ok

    def fetch(self, url, headers, method='GET', payload=None):
        if callable(self.net):
            if method != 'GET' or payload is not None:
                return self.net(url, headers, method, payload)
            return self.net(url, headers)
        req = urllib.request.Request(url, data=payload, headers=headers, method=method)
        opener = urllib.request.build_opener(NoRedirect)
        try:
            with opener.open(req, timeout=30) as r:
                return r.status, r.read(), dict(r.headers)
        except urllib.error.HTTPError as e:
            return e.code, e.read(), dict(e.headers)

    def input_text(self, opts, fn):
        self.pending_input = (opts, fn)

    def type_text(self, s):
        opts, fn = self.pending_input
        self.pending_input = None
        fn(self.g.ctx, s.encode('utf-8'))

    def cancel_text(self):
        opts, fn = self.pending_input
        self.pending_input = None
        fn(self.g.ctx, None)

    def initial_text(self):
        opts, _ = self.pending_input
        return text(tget(opts, 'text', ''))

    def confirm(self, opts, fn):
        self.dialogs.append(text(tget(opts, 'title', '')))
        fn(self.g.ctx, self.confirm_answer)

    def image_release(self, key):
        self.live_images.discard(text(key))

    def image_decode(self, data, opts):
        if len(self.live_images) >= 8:
            return None, 'limit_exceeded'
        try:
            im = Image.open(io.BytesIO(raw(data)))
        except Exception:
            return None, None
        if im.format not in ('JPEG', 'PNG', 'BMP'):
            return None, 'not_supported'
        if im.mode in ('LA', 'RGBA') or 'transparency' in im.info:
            im = im.convert('LA')
        else:
            im = im.convert('L')
        mw = tget(opts, 'max_w') if opts is not None else None
        mh = tget(opts, 'max_h') if opts is not None else None
        if mw is not None or mh is not None:
            box = (int(mw or im.width), int(mh or im.height))
            if box[0] > 0 and box[1] > 0 and (im.width > box[0] or im.height > box[1]):
                im.thumbnail(box, Image.LANCZOS)
        key = str(len(self.images))
        self.images[key] = im
        self.live_images.add(key)
        return key, im.width, im.height

    def fire(self, kind, phase=None, x=0, y=0, gesture=None, key=None, state=None):
        enc = lambda v: v.encode() if isinstance(v, str) else v
        return self._fire(self.g.make_event(enc(kind), enc(phase), x, y, enc(gesture), enc(key), enc(state)))

    def key(self, k):
        self.fire('key', 'down', key=k)
        result = self.fire('key', 'up', key=k)
        self.draw()
        return result

    def tap(self, x, y):
        self.fire('pointer', 'down', x, y)
        self.fire('pointer', 'up', x, y, 'tap')
        self.draw()

    def long_press(self, x, y):
        self.fire('pointer', 'down', x, y)
        self.fire('pointer', 'up', x, y, 'long')
        self.draw()

    def after(self, ms, fn):
        self.timers.append((self.millis + int(ms), fn))

    def leave(self):
        self._leave()

    def advance(self, ms):
        end = self.millis + int(ms)
        while True:
            due = sorted((t for t in self.timers if t[0] <= end), key=lambda t: t[0])
            if not due:
                break
            at, fn = due[0]
            self.timers.remove((at, fn))
            self.millis = at
            fn(self.g.ctx)
        self.millis = end

    def draw(self):
        self._calls = self._draw()
        return self.calls()

    def calls(self):
        def pack(p):
            n = int(p[b'n'])
            return [p[i] for i in range(1, n + 1)]
        return [pack(self._calls[i]) for i in range(1, len(self._calls) + 1)]

    def texts(self):
        self.draw()
        return [text(c[3]) for c in self.calls() if text(c[0]) == 'text']

    def find_text(self, label):
        for c in self.calls():
            if text(c[0]) == 'text':
                s = text(c[3])
                if s == label or label in s:
                    return int(c[1]), int(c[2])
        return None

    def tap_label(self, label):
        pos = self.find_text(label)
        assert pos, (label, self.texts())
        x, y = pos
        self.tap(x + 4, y + 8)

    def long_press_label(self, label):
        pos = self.find_text(label)
        assert pos, (label, self.texts())
        x, y = pos
        self.long_press(x + 4, y + 8)

    def screenshot(self, path):
        Path(path).parent.mkdir(parents=True, exist_ok=True)
        self.draw()
        paint(self, self.calls()).save(path)
        return path


def ink(o, default=0):
    c = tget(o, 'color')
    if c is None:
        return default
    v = text(c)
    if v in ('15', 'white'):
        return 255
    if v in ('0', 'black'):
        return 0
    return default


def paint(host, calls):
    im = Image.new('L', (host.width, host.height), 255)
    d = ImageDraw.Draw(im)
    bg, fg = (0, 255) if host.dark else (255, 0)

    def ink(o, default=None):
        if default is None:
            default = fg
        c = tget(o, 'color')
        if c is None:
            return default
        v = text(c)
        if v in ('15', 'white'):
            return fg
        if v in ('0', 'black'):
            return bg
        return default

    for c in calls:
        kind, a = text(c[0]), c[1:]
        if kind == 'clear':
            d.rectangle((0, 0, host.width, host.height), fill=bg)
        elif kind == 'text':
            x, y, s = int(a[0]), int(a[1]), text(a[2])
            f = host.font('medium', tget(tget(a[3], 'font'), 'px'))
            d.text((x, y), s, font=f, fill=ink(a[3] if len(a) > 3 else None))
        elif kind == 'text_box':
            x, y, w = int(a[0]), int(a[1]), int(a[2])
            s, o = text(a[4]), a[5]
            f = host.font('medium', tget(tget(o, 'font'), 'px'))
            words, line, cy = s.split(), '', y
            for word in words:
                trial = (line + ' ' + word).strip()
                if f.getlength(trial) > w and line:
                    d.text((x, cy), line, font=f, fill=ink(o))
                    line, cy = word, cy + f.size + 4
                else:
                    line = trial
            if line:
                d.text((x, cy), line, font=f, fill=ink(o))
        elif kind in ('rect', 'round_rect'):
            x, y, w, h = map(int, a[0:4])
            o = a[4]
            fill = bool(tget(o, 'fill', False))
            radius = int(tget(o, 'radius', 0))
            width = int(tget(o, 'line_width', 1))
            box = (x, y, x + w - 1, y + h - 1)
            if fill:
                paper = tget(o, 'color', None) == 0
                d.rounded_rectangle(box, radius=radius, fill=bg if paper else fg)
            else:
                d.rounded_rectangle(box, radius=radius, outline=ink(o), width=width)
        elif kind == 'pattern':
            x, y, w, h = map(int, a[0:4])
            density = int(tget(a[4] if len(a) > 4 else None, 'density', 50))
            bayer = ((0, 8, 2, 10), (12, 4, 14, 6), (3, 11, 1, 9), (15, 7, 13, 5))
            for yy in range(y, y + h):
                for xx in range(x, x + w):
                    if bayer[yy % 4][xx % 4] * 100 // 16 < density:
                        d.point((xx, yy), fill=fg)
        elif kind == 'line':
            x1, y1, x2, y2 = map(int, a[0:4])
            d.line((x1, y1, x2, y2), fill=ink(a[4]), width=int(tget(a[4], 'line_width', 1)))
        elif kind == 'circle':
            x, y, r = map(int, a[0:3])
            d.ellipse((x - r, y - r, x + r, y + r), outline=ink(a[3]), width=int(tget(a[3], 'line_width', 1)))
        elif kind in ('polyline', 'polygon'):
            p = a[0]
            pts = [(int(p[i]), int(p[i + 1])) for i in range(1, len(p), 2)]
            if kind == 'polygon':
                d.polygon(pts, outline=ink(a[1]))
            else:
                d.line(pts, fill=ink(a[1]), width=int(tget(a[1], 'line_width', 1)))
        elif kind == 'image':
            img, x, y, o = a[0], int(a[1]), int(a[2]), a[3]
            key = text(tget(img, 'key'))
            if key in host.images:
                src = host.images[key]
                w, h = tget(o, 'w'), tget(o, 'h')
                if w and h:
                    src = src.resize((int(w), int(h)))
                if bool(tget(o, 'invert', False)) != host.dark:
                    if src.mode == 'LA':
                        inverted = ImageOps.invert(src.getchannel('L'))
                        src = Image.merge('LA', (inverted, src.getchannel('A')))
                    else:
                        src = ImageOps.invert(src)
                if src.mode == 'LA':
                    im.paste(src.getchannel('L'), (x, y), src.getchannel('A'))
                else:
                    im.paste(src, (x, y))
    return im
