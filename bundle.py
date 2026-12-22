import re
from pathlib import Path

ROOT = Path(__file__).resolve().parent
ORDER = [
    'log', 'guard', 'heap', 'ui/text', 'async', 'lazy', 'stream',
    'image/chars', 'image', 'image/bmp_write',
    'data', 'i18n', 'theme', 'fonts',
    'url', 'css_color', 'web_files', 'web_codec', 'charset', 'http_cache/index', 'http_cache/body', 'http_cache',
    'cookies/parse', 'cookies/store', 'cookies',
    'adblock/pattern', 'adblock/lists', 'adblock/rules', 'adblock/parse', 'adblock', 'settings', 'zoom', 'net', 'download_type', 'history', 'bookmarks', 'html/entities', 'html/tokenizer', 'css_selector', 'css_media', 'css_store', 'css_match', 'css', 'external_css', 'layout', 'html/parser',
    'state', 'browser', 'ui/widgets', 'ui/loading', 'ui/placeholder', 'ui/icons', 'view', 'ui/canvas', 'main',
]
LAZY_WEB = [
    'css_media', 'image/chars', 'css_values', 'image/svg/path', 'image/svg/style',
    'image/svg/gradient', 'image/svg/font', 'image/svg/parse',
    'image/svg/raster', 'image/svg', 'css_image', 'css_style',
    'css_inline', 'css_flex', 'css_grid', 'css_box', 'css_paint', 'css_layout', 'ui/rich',
]
LAZY_JS = [
    'js/values', 'js/regex', 'js/builtins',
    'js/dom',
    'js/opcodes', 'js/lexer', 'js/compiler', 'js/vm',
]
LAZY_JS_EXTRA = ['js/url_builtins', 'js/builtins_extra']
LAZY_DOC = ['dom_doc']
LAZY_WEBJS = [
    'web_storage', 'web_client',
    'web_xhr', 'web_fetch', 'web_window', 'web_js',
]
LAZY_DOM_OPTIONAL = {
    'lazy_dom_attrs': 'js/dom_attrs',
    'lazy_dom_events': 'js/dom_events',
    'lazy_dom_forms': 'js/dom_forms',
    'lazy_dom_selectors': 'js/dom_selectors',
    'lazy_dom_tables': 'js/dom_tables',
    'lazy_dom_traversal': 'js/dom_traversal',
}
LAZY_CODEC = [
    'image/source', 'image/checksum',
    'image/jpeg/meta', 'image/jpeg/bits', 'image/jpeg/scan', 'image/jpeg',
    'image/png',
    'image/gif/lzw', 'image/gif/blocks', 'image/gif/rows', 'image/gif/walk', 'image/gif',
    'image/webp',
    'image/vp8/bool', 'image/vp8/data', 'image/vp8/plane', 'image/vp8/submodes',
    'image/vp8/predict', 'image/vp8/transform', 'image/vp8/recon', 'image/vp8/header',
    'image/vp8/modes', 'image/vp8/tokens', 'image/vp8/decoder',
    'image/bmp', 'image/codec',
]
LAZY_UI = [
    'ui/alert', 'ui/share', 'ui/link_menu', 'ui/settings', 'ui/diag',
    'ui/engines', 'ui/history', 'ui/bookmarks',
    'qr/tables', 'qr/reedsolomon', 'qr/encode', 'qr/pattern', 'qr/data',
    'qr/penalty', 'qr/matrix', 'qr',
]
LAZY_SPECS = {
    'lazy_ui': {
        'modules': LAZY_UI,
        'external': [
            ('state', 'S', 'STATE'),
            ('browser', 'Browser', 'BROWSER'),
            ('ui/text', 'Text', 'TEXT'),
            ('ui/widgets', 'Widgets', 'UI_WIDGETS'),
            ('ui/icons', 'Icons', 'UI_ICONS'),
            ('i18n', 'I18N', 'I18N'),
            ('theme', 'THEME', 'THEME'),
            ('log', 'LOG', 'LOG'),
            ('settings', 'Settings', 'SETTINGS'),
            ('history', 'History', 'HISTORY'),
            ('bookmarks', 'Bookmarks', 'BOOKMARKS'),
        ],
        'return': 'return { share = UI_SHARE, link_menu = UI_LINK_MENU, settings = UI_SETTINGS, diag = UI_DIAG, engines = UI_ENGINES, history = UI_HISTORY, bookmarks = UI_BOOKMARKS, qr = QR }',
    },
    'lazy_codec': {
        'modules': LAZY_CODEC,
        'external': [
            ('image', 'Image', 'IMAGE'),
            ('image/chars', 'Chars', 'IMAGE_CHARS'),
            ('async', 'Async', 'ASYNC'),
        ],
        'return': 'return IMAGE_CODEC',
    },
    'lazy_web': {
        'modules': LAZY_WEB,
        'external': [
            ('ui/text', 'Text', 'TEXT'),
            ('css_store', 'Store', 'CSS_STORE'),
            ('css_match', 'Match', 'CSS_MATCH'),
            ('url', 'URL', 'URL'),
            ('css_color', 'Color', 'CSS_COLOR'),
            ('async', 'Async', 'ASYNC'),
            ('fonts', 'Fonts', 'FONTS'),
            ('state', 'S', 'STATE'),
            ('browser', 'Browser', 'BROWSER'),
            ('image', 'Image', 'IMAGE'),
            ('image/bmp_write', 'BMPWrite', 'IMAGE_BMP_WRITE'),
        ],
        'return': 'return { css_layout = CSS_LAYOUT, svg = IMAGE_SVG, rich = UI_RICH, release_memory = CSS_IMAGE.clear }',
    },
    'lazy_doc': {
        'modules': LAZY_DOC,
        'external': [
            ('html/tokenizer', 'Tokenizer', 'TOKENIZER'),
            ('html/entities', 'Entities', 'ENTITIES'),
        ],
        'publish': {'DOM_DOC': 'DOM_DOC'},
        'return': 'return DOM_DOC',
    },
    'lazy_js': {
        'modules': LAZY_JS,
        'external': [
            ('dom_doc', 'Doc', 'DOM_DOC'),
            ('lazy', 'Lazy', 'LAZY'),
            ('url', 'URL', 'URL'),
            ('cookies', 'Cookies', 'COOKIES'),
        ],
        'publish': {'VALUES': 'JS_VALUES'},
        'return': 'return { values = JS_VALUES, dom = JS_DOM, vm = JS_VM }',
    },
    'lazy_js_extra': {
        'modules': LAZY_JS_EXTRA,
        'external': [('js/values', 'V', 'VALUES')],
        'return': 'return JS_BUILTINS_EXTRA',
    },
    'lazy_webjs': {
        'modules': LAZY_WEBJS,
        'external': [
            ('js/values', 'V', 'VALUES'),
            ('url', 'URL', 'URL'),
            ('cookies', 'Cookies', 'COOKIES'),
            ('net', 'NET', 'NET'),
            ('web_files', 'Files', 'WEB_FILES'),
            ('web_codec', 'Codec', 'WEB_CODEC'),
        ],
        'return': 'return WEB_JS',
    },
    'lazy_en': {
        'modules': ['i18n_data/en'],
        'external': [],
        'return': 'return I18N_DATA_EN',
    },
    'lazy_download': {
        'modules': ['download_name', 'downloads'],
        'external': [
            ('download_type', 'Type', 'DOWNLOAD_TYPE'),
            ('state', 'S', 'STATE'),
            ('async', 'Async', 'ASYNC'),
            ('url', 'URL', 'URL'),
            ('settings', 'Settings', 'SETTINGS'),
            ('net', 'NET', 'NET'),
            ('stream', 'Stream', 'STREAM'),
            ('log', 'LOG', 'LOG'),
        ],
        'return': 'return DOWNLOADS',
    },
    'lazy_images': {
        'modules': ['image/raster_cache', 'images'],
        'external': [
            ('state', 'S', 'STATE'),
            ('heap', 'Heap', 'HEAP'),
            ('adblock', 'Adblock', 'ADBLOCK'),
            ('url', 'URL', 'URL'),
            ('settings', 'Settings', 'SETTINGS'),
            ('net', 'NET', 'NET'),
            ('async', 'Async', 'ASYNC'),
            ('stream', 'Stream', 'STREAM'),
            ('image', 'Image', 'IMAGE'),
            ('image/bmp_write', 'BMPWrite', 'IMAGE_BMP_WRITE'),
            ('web_files', 'Files', 'WEB_FILES'),
            ('web_codec', 'Codec', 'WEB_CODEC'),
            ('lazy', 'Lazy', 'LAZY'),
            ('log', 'LOG', 'LOG'),
        ],
        'return': 'return IMAGES',
    },
    'lazy_store': {
        'modules': ['adblock/store'],
        'external': [
            ('state', 'S', 'STATE'),
            ('async', 'Async', 'ASYNC'),
            ('net', 'NET', 'NET'),
            ('stream', 'Stream', 'STREAM'),
            ('adblock', 'Adblock', 'ADBLOCK'),
            ('adblock/parse', 'Parse', 'ADBLOCK_PARSE'),
            ('settings', 'Settings', 'SETTINGS'),
            ('log', 'LOG', 'LOG'),
        ],
        'return': 'return ADBLOCK_STORE',
    },
    'lazy_actions': {
        'modules': ['ui/actions'],
        'external': [
            ('state', 'S', 'STATE'),
            ('browser', 'Browser', 'BROWSER'),
            ('url', 'URL', 'URL'),
            ('settings', 'Settings', 'SETTINGS'),
            ('zoom', 'Zoom', 'ZOOM'),
            ('history', 'History', 'HISTORY'),
            ('bookmarks', 'Bookmarks', 'BOOKMARKS'),
            ('http_cache', 'Cache', 'CACHE'),
            ('log', 'LOG', 'LOG'),
            ('i18n', 'I18N', 'I18N'),
            ('theme', 'THEME', 'THEME'),
            ('lazy', 'Lazy', 'LAZY'),
        ],
        'return': 'return UI_ACTIONS',
    },
    'lazy_page_store': {
        'modules': ['page_store'],
        'external': [
            ('stream', 'Stream', 'STREAM'),
            ('layout', 'Layout', 'LAYOUT'),
            ('async', 'Async', 'ASYNC'),
        ],
        'return': 'return PAGE_STORE',
    },
    'lazy_bytecode': {
        'modules': [
            'js/opcodes',
            'js/bytecode_io',
            'js/bytecode',
            'js/bytecode_cache',
        ],
        'external': [],
        'return': 'return JS_BYTECODE_CACHE',
    },
    'lazy_script': {
        'modules': ['script_host'],
        'external': [
            ('state', 'S', 'STATE'),
            ('async', 'Async', 'ASYNC'),
            ('net', 'NET', 'NET'),
            ('url', 'URL', 'URL'),
            ('adblock', 'Adblock', 'ADBLOCK'),
            ('stream', 'Stream', 'STREAM'),
            ('layout', 'Layout', 'LAYOUT'),
            ('html/parser', 'Parser', 'HTML_PARSER'),
            ('zoom', 'Zoom', 'ZOOM'),
            ('lazy', 'Lazy', 'LAZY'),
            ('log', 'LOG', 'LOG'),
            ('charset', 'Charset', 'CHARSET'),
            ('browser', 'Browser', 'BROWSER'),
        ],
        'return': 'return SCRIPT_HOST',
    },
}
for _lazy_name, _lazy_mod in LAZY_DOM_OPTIONAL.items():
    LAZY_SPECS[_lazy_name] = {
        'modules': [_lazy_mod],
        'external': [],
        'return': 'return ' + _lazy_mod.upper().replace('/', '_'),
    }
IMPORT = re.compile(r"^local (\w+) = dofile\('src/([\w/]+)\.lua'\)\n?", re.M)
IMPORT_EXPR = re.compile(r"dofile\('src/([\w/]+)\.lua'\)")


def read(name):
    return (ROOT / 'src' / f'{name}.lua').read_text()


def module_name(name):
    return name.upper().replace('/', '_')


def rewrite(body, external=None):
    external = external or {}

    def target(name):
        if name in external:
            return external[name]
        return module_name(name)

    def import_alias(m):
        alias, name = m.group(1), m.group(2)
        return '' if alias == target(name) else f'local {alias} = {target(name)}\n'

    body = IMPORT.sub(import_alias, body)
    return IMPORT_EXPR.sub(lambda m: target(m.group(1)), body)


def bundle_entry():
    parts = []
    for name in ORDER:
        body = rewrite(read(name))
        parts.append(f'local {module_name(name)} = (function()\n{body}\nend)()')
    parts.append(
        'rawset(_G, \'_INK_SHARED\', { LAZY = LAZY, TEXT = UI_TEXT, CSS_SELECTOR = CSS_SELECTOR, CSS_STORE = CSS_STORE, CSS_MATCH = CSS_MATCH,'
        ' CSS_COLOR = CSS_COLOR, URL = URL, ASYNC = ASYNC, TOKENIZER = HTML_TOKENIZER, ENTITIES = HTML_ENTITIES,'
        ' NET = NET, WEB_FILES = WEB_FILES, WEB_CODEC = WEB_CODEC, COOKIES = COOKIES, FONTS = FONTS,'
        ' IMAGE = IMAGE, IMAGE_CHARS = IMAGE_CHARS, IMAGE_BMP_WRITE = IMAGE_BMP_WRITE, STATE = STATE,'
        ' BROWSER = BROWSER, STREAM = STREAM, ADBLOCK = ADBLOCK, ADBLOCK_PARSE = ADBLOCK_PARSE,'
        ' DOWNLOAD_TYPE = DOWNLOAD_TYPE, CACHE = HTTP_CACHE, ZOOM = ZOOM, LAYOUT = LAYOUT, HTML_PARSER = HTML_PARSER, CHARSET = CHARSET,'
        ' UI_WIDGETS = UI_WIDGETS, UI_ICONS = UI_ICONS, I18N = I18N, THEME = THEME,'
        ' HEAP = HEAP, LOG = LOG, SETTINGS = SETTINGS, HISTORY = HISTORY, BOOKMARKS = BOOKMARKS })'
    )
    return '\n\n'.join(parts) + '\n'


def bundle_lazy(name, spec):
    modules = spec['modules']
    external = [(mod, alias) for mod, alias, _ in spec['external']]
    shared = {mod: alias for mod, alias in external}
    parts = []
    if spec['external']:
        parts.append("local DEPS = _G._INK_SHARED")
        for _, alias, key in spec['external']:
            parts.append(f'local {alias} = DEPS.{key}')
    parts = ['\n'.join(parts)]
    for mod in modules:
        body = rewrite(read(mod), shared)
        parts.append(f'local {module_name(mod)} = (function()\n{body}\nend)()')
    for key, local_name in spec.get('publish', {}).items():
        parts.append(f"rawset(DEPS, '{key}', {local_name})")
    parts.append(spec['return'])
    return '\n\n'.join(parts) + '\n'


def main():
    out = ROOT / 'build' / 'index.lua'
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(bundle_entry())
    print('wrote', out.relative_to(ROOT))
    for name, spec in LAZY_SPECS.items():
        lazy = ROOT / 'build' / f'{name}.lua'
        lazy.write_text(bundle_lazy(name, spec))
        print('wrote', lazy.relative_to(ROOT))


if __name__ == '__main__':
    main()
